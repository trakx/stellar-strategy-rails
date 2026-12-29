#![no_std]
//! Test only. The smallest contract account: an address that can hold a token,
//! to show `set_authorized` on the network. It approves nothing, so whatever it
//! receives can only leave through a clawback. It is not the investor account
//! specified in `docs/ARCHITECTURE.md`.

use scout_utils::scout_allow;
use soroban_sdk::{
    auth::{Context, CustomAccountInterface},
    contract, contracterror, contractimpl,
    crypto::Hash,
    Env, Val, Vec,
};

#[contracterror]
#[derive(Copy, Clone, Debug, Eq, PartialEq)]
#[repr(u32)]
pub enum Error {
    ReceiveOnly = 1,
}

#[contract]
pub struct TestContractAccount;

#[contractimpl]
impl CustomAccountInterface for TestContractAccount {
    type Signature = Val;
    type Error = Error;

    // Scout: refusing every call is the purpose of this test account, so there is
    // no `Ok` to return.
    #[scout_allow(unused_return_enum)]
    fn __check_auth(
        _env: Env,
        _signature_payload: Hash<32>,
        _signature: Val,
        _auth_contexts: Vec<Context>,
    ) -> Result<(), Error> {
        Err(Error::ReceiveOnly)
    }
}

#[cfg(test)]
mod test {
    use super::*;
    use soroban_sdk::{vec, BytesN};

    #[test]
    fn approves_nothing() {
        let env = Env::default();
        let account = env.register(TestContractAccount, ());
        assert_eq!(
            env.try_invoke_contract_check_auth::<Error>(
                &account,
                &BytesN::from_array(&env, &[0; 32]),
                Val::VOID.into(),
                &vec![&env],
            ),
            Err(Ok(Error::ReceiveOnly))
        );
    }
}
