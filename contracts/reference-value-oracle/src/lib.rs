#![no_std]
//! # ReferenceValueOracle
//!
//! The authoritative on-chain Reference Value feed for a Trakx tokenized
//! strategy product.
//!
//! The Reference Value is computed off-chain by the engine that prices Trakx's
//! indices today and published here as a signed submission. This contract is
//! the single on-chain pricing reference for mint and redeem, and — through its
//! SEP-40 interface — a composable price feed any other Soroban protocol can
//! read.
//!
//! The contract is deliberately small. Its safety properties are:
//!
//! - only the authorized publisher can move the price (`require_auth`);
//! - every privileged action — configuration, key rotation, the deviation
//!   override, upgrades — requires **both** governance signatures, so no single
//!   key can reach a price the circuit breaker would have rejected;
//! - ticks are strictly monotonic, never ahead of the ledger, and never older
//!   than the staleness window;
//! - a submission deviating beyond the configured bound is **rejected**,
//!   leaving state untouched and emitting nothing — the system pauses at the
//!   last valid price rather than settling at a wrong one;
//! - genuine extreme moves pass through a separate path, gated on the same two
//!   signatures and auditable in the event it emits;
//! - `is_stale()` fails safe: it reports stale both when the Reference Value is
//!   old and when no Reference Value exists at all.
//!
//! See `docs/ARCHITECTURE.md` §4.1 for the specification this implements.

mod types;

pub use types::*;

use scout_utils::scout_allow;
use soroban_sdk::{contract, contractimpl, Address, BytesN, ContractExecutable, Env, Vec};

/// Ledgers in a day, at Stellar's ~5 second close time.
const DAY_IN_LEDGERS: u32 = 17_280;
/// TTL floor below which an entry is bumped, and the target it is bumped to.
/// Rent maintenance is also driven from the backend via `extend_ttl`.
const TTL_THRESHOLD: u32 = 30 * DAY_IN_LEDGERS;
const TTL_EXTEND_TO: u32 = 90 * DAY_IN_LEDGERS;

const BPS_DENOMINATOR: i128 = 10_000;

/// Bounds on `OracleConfig`, enforced by the contract rather than left to
/// governance. A zero timelock would let an upgrade be announced and applied in
/// one transaction, defeating the announcement; an unbounded one would overflow
/// the deadline arithmetic. History is capped because the whole buffer is
/// deserialized and rewritten on every publication.
const MIN_UPGRADE_TIMELOCK: u64 = 24 * 60 * 60;
const MAX_UPGRADE_TIMELOCK: u64 = 90 * 24 * 60 * 60;
const MAX_HISTORY_SIZE: u32 = 100;

/// Bounds on the published Reference Value scale. 6 is USDC's own precision on
/// EVM chains and the lowest any price convention uses; 18 is the highest. The
/// scales in actual use sit inside that range — 7 for Stellar Classic assets, 8
/// for Chainlink feeds, 14 for Soroban price feeds — so a value outside it is a
/// typo rather than a choice, and a large enough one would leave no room in
/// `i128` for the Reference Value itself.
const MIN_DECIMALS: u32 = 6;
const MAX_DECIMALS: u32 = 18;

#[contract]
pub struct ReferenceValueOracle;

/// SEP-40 price feed interface. Implemented verbatim so that any SEP-40
/// consumer reads Trakx product Reference Values with no custom integration.
pub trait PriceFeedTrait {
    fn base(env: Env) -> Asset;
    fn assets(env: Env) -> Vec<Asset>;
    fn decimals(env: Env) -> u32;
    fn resolution(env: Env) -> u32;
    fn price(env: Env, asset: Asset, timestamp: u64) -> Option<PriceData>;
    fn prices(env: Env, asset: Asset, records: u32) -> Option<Vec<PriceData>>;
    fn lastprice(env: Env, asset: Asset) -> Option<PriceData>;
}

#[contractimpl]
impl ReferenceValueOracle {
    /// Runs once, atomically, in the deploy transaction — there is no separate
    /// `initialize` call and therefore no window in which an unconfigured
    /// contract exists on-chain.
    ///
    /// `admin` and `co_admin` are the two governance signers: every privileged
    /// action requires both. They must be distinct from each other and from the
    /// publisher: with one address as both signers, every governance call aborts
    /// and governance is lost.
    pub fn __constructor(
        env: Env,
        admin: Address,
        co_admin: Address,
        publisher: Address,
        feed: FeedDefinition,
        config: OracleConfig,
    ) -> Result<(), Error> {
        validate_feed(&feed)?;
        validate_roles(&admin, &co_admin, &publisher)?;
        validate_config(&config)?;

        let storage = env.storage().instance();
        storage.set(&DataKey::Admin, &admin);
        storage.set(&DataKey::CoAdmin, &co_admin);
        storage.set(&DataKey::Publisher, &publisher);
        storage.set(&DataKey::Feed, &feed);
        storage.set(&DataKey::Config, &config);
        storage.extend_ttl(TTL_THRESHOLD, TTL_EXTEND_TO);
        Ok(())
    }

    // --- Publication -------------------------------------------------------

    /// Publish a Reference Value. Gated on the authorized publisher, and
    /// subject to every validation rule including the deviation bound.
    ///
    /// `timestamp` is the effective time of the valuation, not the time of the
    /// call; it is trimmed to the feed's resolution before being stored.
    // Scout: `record_reference_value` publishes `ReferenceValueUpdated`.
    #[scout_allow(storage_change_events)]
    pub fn submit_reference_value(env: Env, price: i128, timestamp: u64) -> Result<(), Error> {
        publisher(&env).require_auth();
        record_reference_value(&env, price, timestamp, false)
    }

    /// Publish a Reference Value that legitimately breaches the deviation
    /// bound.
    ///
    /// Reserved for genuine extreme market moves. Requires both governance
    /// signatures, like every other privileged action.
    ///
    /// Bypasses the deviation bound *and* the rate limit: the override exists
    /// to unblock a feed the circuit breaker has stopped, and a rejected
    /// submission does not advance the last publication time, so the rate limit
    /// would otherwise keep the feed mispriced for the rest of the interval.
    /// The two signatures are the spam control here; the rate limit protects
    /// the single-key publisher path, which this is not. Monotonicity and the
    /// timestamp checks still apply.
    // Scout: `record_reference_value` publishes `ReferenceValueUpdated`, with
    // `overridden: true`.
    #[scout_allow(storage_change_events)]
    pub fn submit_reference_value_override(
        env: Env,
        price: i128,
        timestamp: u64,
    ) -> Result<(), Error> {
        require_governance(&env);
        record_reference_value(&env, price, timestamp, true)
    }

    // --- Reads -------------------------------------------------------------

    /// The latest accepted record, including `published_at` for forward
    /// pricing.
    pub fn latest_reference_value(env: Env) -> Option<ReferenceValueRecord> {
        latest(&env)
    }

    /// Seconds since the latest Reference Value was accepted.
    pub fn reference_value_age(env: Env) -> Result<u64, Error> {
        let latest = latest(&env).ok_or(Error::NoPriceAvailable)?;
        Ok(env.ledger().timestamp().saturating_sub(latest.published_at))
    }

    /// Whether dependent operations must pause. Fails safe: an unpublished feed
    /// is stale, not fresh.
    pub fn is_stale(env: Env) -> bool {
        match latest(&env) {
            None => true,
            Some(latest) => {
                let age = env.ledger().timestamp().saturating_sub(latest.published_at);
                age > config(&env).staleness_threshold
            }
        }
    }

    pub fn config(env: Env) -> OracleConfig {
        config(&env)
    }

    pub fn feed(env: Env) -> FeedDefinition {
        feed(&env)
    }

    pub fn admin(env: Env) -> Address {
        admin(&env)
    }

    pub fn co_admin(env: Env) -> Address {
        co_admin(&env)
    }

    pub fn publisher(env: Env) -> Address {
        publisher(&env)
    }

    pub fn pending_upgrade(env: Env) -> Option<PendingUpgrade> {
        env.storage().instance().get(&DataKey::PendingUpgrade)
    }

    // --- Administration ----------------------------------------------------

    /// Retune risk parameters without redeploying. Applies to subsequent
    /// submissions only; records already accepted are never revisited.
    // Scout: publishes `ConfigUpdated`.
    #[scout_allow(storage_change_events)]
    pub fn set_config(env: Env, config: OracleConfig) -> Result<(), Error> {
        require_governance(&env);
        validate_config(&config)?;
        let storage = env.storage().instance();
        storage.set(&DataKey::Config, &config);
        storage.extend_ttl(TTL_THRESHOLD, TTL_EXTEND_TO);
        ConfigUpdated { config }.publish(&env);
        Ok(())
    }

    /// Rotate the publishing key. The Reference Value service's signing key is
    /// operational and rotates on a schedule; the feed identity does not.
    ///
    /// This needs both governance signatures for the same reason `set_config`
    /// does: a single key able to install its own publisher could publish any
    /// value through `submit_reference_value`, reaching the outcome the
    /// override path is meant to gate. Rotation stays immediate rather than
    /// timelocked, because its urgent case is a suspected key compromise.
    // Scout: publishes `PublisherUpdated`.
    #[scout_allow(storage_change_events)]
    pub fn set_publisher(env: Env, publisher: Address) -> Result<(), Error> {
        require_governance(&env);
        validate_roles(&admin(&env), &co_admin(&env), &publisher)?;
        let storage = env.storage().instance();
        storage.set(&DataKey::Publisher, &publisher);
        storage.extend_ttl(TTL_THRESHOLD, TTL_EXTEND_TO);
        PublisherUpdated { publisher }.publish(&env);
        Ok(())
    }

    /// Rotate the governance keys themselves, signed by both outgoing ones and
    /// by every address that joins, so that a wrong address cannot take over
    /// and leave the contract without governance.
    ///
    /// Without this, a key known to be compromised could never be retired: it
    /// could not act alone, but it would remain one half of the pair forever.
    // Scout: publishes `GovernanceUpdated`. `admin` is the address to store, not
    // the caller: `require_governance` controls the access. A new admin must sign,
    // but the detector accepts only a signature on every path, which would abort
    // when the admin stays. The tests `set_governance_replaces_*` and
    // `set_governance_rejects_a_new_key_that_did_not_sign` prove the rule.
    #[scout_allow(
        storage_change_events,
        unnecessary_admin_parameter,
        missing_new_admin_auth
    )]
    pub fn set_governance(env: Env, admin: Address, co_admin: Address) -> Result<(), Error> {
        require_governance(&env);
        validate_roles(&admin, &co_admin, &publisher(&env))?;
        // A key that stays has already signed above, and `require_auth` aborts
        // when it is called twice for one address in the same call.
        let outgoing = [self::admin(&env), self::co_admin(&env)];
        for incoming in [&admin, &co_admin] {
            if !outgoing.contains(incoming) {
                incoming.require_auth();
            }
        }
        let storage = env.storage().instance();
        storage.set(&DataKey::Admin, &admin);
        storage.set(&DataKey::CoAdmin, &co_admin);
        storage.extend_ttl(TTL_THRESHOLD, TTL_EXTEND_TO);
        GovernanceUpdated { admin, co_admin }.publish(&env);
        Ok(())
    }

    // --- Upgrade under governance -----------------------------------------

    /// Announce an upgrade. It becomes applicable only after the configured
    /// timelock, and the announcement is on-chain, so holders can observe — and
    /// if they wish, exit — before any change activates.
    // Scout: publishes `UpgradeScheduled`.
    #[scout_allow(storage_change_events)]
    pub fn schedule_upgrade(env: Env, wasm_hash: BytesN<32>) -> Result<(), Error> {
        require_governance(&env);
        let storage = env.storage().instance();
        if storage.has(&DataKey::PendingUpgrade) {
            return Err(Error::UpgradeAlreadyScheduled);
        }
        // `upgrade_timelock` is bounded by `validate_config`, so this cannot
        // overflow; `saturating_add` keeps that independent of the bound.
        let available_at = env
            .ledger()
            .timestamp()
            .saturating_add(config(&env).upgrade_timelock);
        storage.set(
            &DataKey::PendingUpgrade,
            &PendingUpgrade {
                wasm_hash: wasm_hash.clone(),
                available_at,
            },
        );
        storage.extend_ttl(TTL_THRESHOLD, TTL_EXTEND_TO);
        UpgradeScheduled {
            wasm_hash,
            available_at,
        }
        .publish(&env);
        Ok(())
    }

    // Scout: publishes `UpgradeCancelled`.
    #[scout_allow(storage_change_events)]
    pub fn cancel_upgrade(env: Env) -> Result<(), Error> {
        require_governance(&env);
        let storage = env.storage().instance();
        let pending: PendingUpgrade = storage
            .get(&DataKey::PendingUpgrade)
            .ok_or(Error::UpgradeNotScheduled)?;
        storage.remove(&DataKey::PendingUpgrade);
        UpgradeCancelled {
            wasm_hash: pending.wasm_hash,
        }
        .publish(&env);
        Ok(())
    }

    // Scout: publishes `UpgradeApplied`.
    #[scout_allow(storage_change_events)]
    pub fn apply_upgrade(env: Env) -> Result<(), Error> {
        require_governance(&env);
        let storage = env.storage().instance();
        let pending: PendingUpgrade = storage
            .get(&DataKey::PendingUpgrade)
            .ok_or(Error::UpgradeNotScheduled)?;
        if env.ledger().timestamp() < pending.available_at {
            return Err(Error::UpgradeTimelockActive);
        }
        storage.remove(&DataKey::PendingUpgrade);
        UpgradeApplied {
            wasm_hash: pending.wasm_hash.clone(),
        }
        .publish(&env);
        env.deployer()
            .update_current_contract(ContractExecutable::Wasm(pending.wasm_hash));
        Ok(())
    }

    // --- State rent --------------------------------------------------------

    /// Permissionless TTL maintenance, called by the backend on a schedule.
    /// Keeping it callable by anyone means the feed cannot be archived by
    /// operator neglect.
    pub fn extend_ttl(env: Env) {
        env.storage()
            .instance()
            .extend_ttl(TTL_THRESHOLD, TTL_EXTEND_TO);
        // The Reference Value entries do not exist until the first publication,
        // and extending a missing entry traps. The maintenance job runs from
        // deployment, so it must tolerate that window rather than fail every
        // run — and take the instance entry with it.
        let persistent = env.storage().persistent();
        for key in [DataKey::Latest, DataKey::History] {
            if persistent.has(&key) {
                persistent.extend_ttl(&key, TTL_THRESHOLD, TTL_EXTEND_TO);
            }
        }
    }
}

#[contractimpl]
impl PriceFeedTrait for ReferenceValueOracle {
    /// The asset the Reference Value is denominated in — USDC for Trakx
    /// strategy products.
    fn base(env: Env) -> Asset {
        feed(&env).base
    }

    /// One feed, one quoted asset: the strategy token this oracle prices.
    fn assets(env: Env) -> Vec<Asset> {
        Vec::from_array(&env, [feed(&env).quote])
    }

    fn decimals(env: Env) -> u32 {
        feed(&env).decimals
    }

    fn resolution(env: Env) -> u32 {
        resolution(&env)
    }

    /// Price at an exact SEP-40 tick. Per SEP-40, an unknown asset or an
    /// unavailable tick returns `None` rather than an error, leaving the
    /// handling to the consumer.
    fn price(env: Env, asset: Asset, timestamp: u64) -> Option<PriceData> {
        if asset != quote(&env) {
            return None;
        }
        let tick = trim(timestamp, resolution(&env));
        let latest = latest(&env)?;
        if latest.timestamp == tick {
            return Some(to_price_data(&latest));
        }
        history(&env)
            .iter()
            .find(|record| record.timestamp == tick)
            .map(|record| to_price_data(&record))
    }

    /// The last `records` price points, most recent first.
    // Scout: `out` is a vector in memory, no longer than the stored history (at
    // most `MAX_HISTORY_SIZE`). The loop condition keeps `index` above zero before
    // the subtraction.
    #[scout_allow(dos_unexpected_revert_with_storage, integer_overflow_or_underflow)]
    fn prices(env: Env, asset: Asset, records: u32) -> Option<Vec<PriceData>> {
        if asset != quote(&env) || records == 0 {
            return None;
        }
        let history = history(&env);
        let mut out = Vec::new(&env);
        let mut index = history.len();
        while index > 0 && out.len() < records {
            index -= 1;
            out.push_back(to_price_data(&history.get_unchecked(index)));
        }
        if out.is_empty() {
            None
        } else {
            Some(out)
        }
    }

    fn lastprice(env: Env, asset: Asset) -> Option<PriceData> {
        if asset != quote(&env) {
            return None;
        }
        latest(&env).map(|record| to_price_data(&record))
    }
}

// --- Internals -------------------------------------------------------------

/// The single write path. Every rule is enforced here, and any violation
/// returns before a byte of state is written or an event is emitted.
// Scout: both callers require a signature first, and the history is trimmed to
// `history_size`, at most `MAX_HISTORY_SIZE`, before it is stored.
#[scout_allow(dos_unexpected_revert_with_storage, dynamic_storage)]
fn record_reference_value(
    env: &Env,
    price: i128,
    timestamp: u64,
    is_override: bool,
) -> Result<(), Error> {
    if price <= 0 {
        return Err(Error::InvalidPrice);
    }
    let now = env.ledger().timestamp();
    if timestamp > now {
        return Err(Error::TimestampInFuture);
    }

    let config = config(env);
    // A valuation already older than the staleness window is not publishable:
    // accepting one would stamp `published_at = now` on it, so the feed would
    // report itself fresh while serving an ancient price.
    if now.saturating_sub(timestamp) > config.staleness_threshold {
        return Err(Error::TimestampTooOld);
    }
    let tick = trim(timestamp, resolution(env));

    if let Some(last) = latest(env) {
        if tick <= last.timestamp {
            return Err(Error::TimestampNotMonotonic);
        }
        if !is_override && now.saturating_sub(last.published_at) < config.min_submission_interval {
            return Err(Error::SubmissionTooSoon);
        }
        if !is_override && !within_deviation_bound(last.price, price, config.max_deviation_bps) {
            return Err(Error::DeviationExceeded);
        }
    }

    let record = ReferenceValueRecord {
        price,
        timestamp: tick,
        published_at: now,
    };

    let persistent = env.storage().persistent();
    let mut history = history(env);
    history.push_back(record.clone());
    while history.len() > config.history_size {
        history.remove(0);
    }
    persistent.set(&DataKey::History, &history);
    persistent.set(&DataKey::Latest, &record);
    persistent.extend_ttl(&DataKey::History, TTL_THRESHOLD, TTL_EXTEND_TO);
    persistent.extend_ttl(&DataKey::Latest, TTL_THRESHOLD, TTL_EXTEND_TO);
    env.storage()
        .instance()
        .extend_ttl(TTL_THRESHOLD, TTL_EXTEND_TO);

    ReferenceValueUpdated {
        asset: quote(env),
        price: record.price,
        timestamp: record.timestamp,
        published_at: record.published_at,
        overridden: is_override,
    }
    .publish(env);

    Ok(())
}

/// Whether the move from `previous` to `current` is within `max_bps`.
///
/// Both values are strictly positive by construction, so the subtraction cannot
/// overflow; scaling to basis points can, for a Reference Value far beyond any
/// plausible value. That is treated as a breach rather than a panic — the
/// publisher's `price` is an unvalidated `i128`, and a typed rejection is the
/// correct response to a nonsensical one.
// Scout: `record_reference_value` accepts only positive prices, so the difference
// fits in `i128` and the divisor is never zero.
#[scout_allow(integer_overflow_or_underflow)]
fn within_deviation_bound(previous: i128, current: i128, max_bps: u32) -> bool {
    match (current - previous).abs().checked_mul(BPS_DENOMINATOR) {
        Some(scaled) => scaled / previous <= max_bps as i128,
        None => false,
    }
}

/// SEP-40 tick: `floor(timestamp / resolution) * resolution`.
// Scout: `validate_feed` refuses a zero resolution, and a remainder is never larger
// than the number it comes from.
#[scout_allow(integer_overflow_or_underflow)]
fn trim(timestamp: u64, resolution: u32) -> u64 {
    timestamp - (timestamp % resolution as u64)
}

/// The feed definition is immutable once deployed, so it gets the same
/// treatment as the config: the values a deployer could plausibly fat-finger
/// are bounded by the contract rather than trusted.
fn validate_feed(feed: &FeedDefinition) -> Result<(), Error> {
    if feed.resolution == 0 || feed.decimals < MIN_DECIMALS || feed.decimals > MAX_DECIMALS {
        return Err(Error::InvalidConfig);
    }
    Ok(())
}

fn validate_config(config: &OracleConfig) -> Result<(), Error> {
    if config.staleness_threshold == 0
        || config.max_deviation_bps == 0
        || config.history_size == 0
        || config.history_size > MAX_HISTORY_SIZE
        || config.upgrade_timelock < MIN_UPGRADE_TIMELOCK
        || config.upgrade_timelock > MAX_UPGRADE_TIMELOCK
    {
        return Err(Error::InvalidConfig);
    }
    Ok(())
}

/// The three roles must be held by three different addresses. `require_auth`
/// aborts when it is called twice for one address in the same call, so one
/// address as both signers would block governance for good.
fn validate_roles(admin: &Address, co_admin: &Address, publisher: &Address) -> Result<(), Error> {
    if admin == co_admin || admin == publisher || co_admin == publisher {
        return Err(Error::RolesNotDistinct);
    }
    Ok(())
}

/// Both governance signatures. Every privileged function goes through here, so
/// that no single key can reach an outcome the other would have to approve.
fn require_governance(env: &Env) {
    admin(env).require_auth();
    co_admin(env).require_auth();
}

fn to_price_data(record: &ReferenceValueRecord) -> PriceData {
    PriceData {
        price: record.price,
        timestamp: record.timestamp,
    }
}

fn latest(env: &Env) -> Option<ReferenceValueRecord> {
    env.storage().persistent().get(&DataKey::Latest)
}

fn history(env: &Env) -> Vec<ReferenceValueRecord> {
    env.storage()
        .persistent()
        .get(&DataKey::History)
        .unwrap_or_else(|| Vec::new(env))
}

// Scout: the constructor always stores `Config`, and nothing removes it.
#[scout_allow(unsafe_unwrap)]
fn config(env: &Env) -> OracleConfig {
    env.storage().instance().get(&DataKey::Config).unwrap()
}

// Scout: the constructor always stores `Admin`, and nothing removes it.
#[scout_allow(unsafe_unwrap)]
fn admin(env: &Env) -> Address {
    env.storage().instance().get(&DataKey::Admin).unwrap()
}

// Scout: the constructor always stores `CoAdmin`, and nothing removes it.
#[scout_allow(unsafe_unwrap)]
fn co_admin(env: &Env) -> Address {
    env.storage().instance().get(&DataKey::CoAdmin).unwrap()
}

// Scout: the constructor always stores `Publisher`, and nothing removes it.
#[scout_allow(unsafe_unwrap)]
fn publisher(env: &Env) -> Address {
    env.storage().instance().get(&DataKey::Publisher).unwrap()
}

// Scout: the constructor always stores `Feed`, and nothing removes it.
#[scout_allow(unsafe_unwrap)]
fn feed(env: &Env) -> FeedDefinition {
    env.storage().instance().get(&DataKey::Feed).unwrap()
}

fn quote(env: &Env) -> Asset {
    feed(env).quote
}

fn resolution(env: &Env) -> u32 {
    feed(env).resolution
}

#[cfg(test)]
mod test;
