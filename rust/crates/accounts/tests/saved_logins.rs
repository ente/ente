#![cfg(all(test, feature = "museum", not(target_arch = "wasm32")))]

use ente_accounts::{
    auth, sessions,
    store::{
        self, AuthenticationStep as Step, Client, Error, Item, LoginStore, Reader, Request, Storage,
    },
};
use ente_test_support::{HARDCODED_OTT, Museum, TestResult, account_fixture};
use std::{
    collections::HashMap,
    sync::{Arc, Mutex},
};

#[derive(Default)]
struct Items {
    values: HashMap<Item, Vec<u8>>,
    fail_publish: bool,
    fail_login: bool,
    signup_locked: bool,
    fail_cleanup: bool,
}

#[derive(Clone, Default)]
struct Memory(Arc<Mutex<Items>>);

fn client() -> Client {
    Client {
        package: "io.ente.photos".into(),
        version: "test".into(),
    }
}

impl Memory {
    fn open(&self) -> Arc<LoginStore> {
        LoginStore::new(client(), "ente://passkey".into(), Box::new(self.clone()))
    }
}

impl Storage for Memory {
    fn read(&self, item: Item) -> store::Result<Option<Vec<u8>>> {
        let items = self.0.lock().map_err(|_| Error::Storage)?;
        if matches!(item, Item::Signup(_)) && items.signup_locked {
            return Err(Error::Locked);
        }
        Ok(items.values.get(&item).cloned())
    }

    fn write(&self, item: Item, bytes: &[u8]) -> store::Result<()> {
        let mut items = self.0.lock().map_err(|_| Error::Storage)?;
        if item == Item::Index
            && items.fail_publish
            && items.values.keys().any(|i| matches!(i, Item::Signup(_)))
        {
            items.fail_publish = false;
            return Err(Error::Storage);
        }
        if items.fail_login && matches!(item, Item::Login(_)) {
            return Err(Error::Storage);
        }
        items.values.insert(item, bytes.to_vec());
        Ok(())
    }

    fn remove(&self, item: Item) -> store::Result<()> {
        let mut items = self.0.lock().map_err(|_| Error::Storage)?;
        if items.fail_cleanup {
            return Err(Error::Storage);
        }
        items.values.remove(&item);
        Ok(())
    }
}

#[test]
fn resume_signup_switch_and_restore_saved_logins() -> TestResult {
    Museum::run_async(|server| async move {
        let memory = Memory::default();
        let signup = memory.open().auth_flow();
        signup
            .submit(Request::Signup {
                email: "saved-login@example.org".into(),
                server: Some(server.clone()),
            })
            .await?;
        memory.0.lock().unwrap().fail_publish = true;
        assert!(matches!(
            signup.submit(Request::Code(HARDCODED_OTT.into())).await?,
            Step::RetrySave
        ));
        assert!(memory.open().snapshot()?.signup.is_none());
        assert!(matches!(
            signup.submit(Request::RetrySave).await?,
            Step::Password
        ));
        memory.0.lock().unwrap().fail_login = true;
        assert!(matches!(
            signup
                .submit(Request::Password(account_fixture::PASSWORD.into()))
                .await?,
            Step::RetrySave
        ));
        drop(signup);
        let store = memory.open();
        let snapshot = store.snapshot()?;
        assert!(snapshot.logins.is_empty() && snapshot.selected.is_none());
        let resumed = store.auth_flow();
        assert!(matches!(
            resumed
                .submit(Request::ResumeSignup(snapshot.signup.unwrap().id))
                .await?,
            Step::RetrySave
        ));
        {
            let mut items = memory.0.lock().unwrap();
            items.fail_login = false;
            items.signup_locked = true;
        }
        assert!(matches!(
            resumed.submit(Request::RetrySave).await,
            Err(Error::Locked)
        ));
        memory.0.lock().unwrap().signup_locked = false;
        assert!(matches!(
            resumed.submit(Request::RetrySave).await?,
            Step::Complete
        ));
        let snapshot = store.snapshot()?;
        let first = snapshot.selected.unwrap();
        assert!(snapshot.signup.is_none());
        let words = store.recovery_words(first)?;
        let first_items = memory
            .0
            .lock()
            .unwrap()
            .values
            .keys()
            .copied()
            .collect::<Vec<_>>();
        let fixture = account_fixture::create_account(&server, "other-login").await?;
        let login = store.auth_flow();
        if matches!(
            login
                .submit(Request::Login {
                    email: fixture.email.clone(),
                    server: Some(format!("{server}/"))
                })
                .await?,
            Step::EmailCode
        ) {
            login.submit(Request::Code(HARDCODED_OTT.into())).await?;
        }
        login
            .submit(Request::Password(fixture.password.clone()))
            .await?;
        let restored = memory.open();
        let second = restored.snapshot()?.selected.unwrap();
        assert_ne!(first, second);
        let recovery = auth::recovery_key_from_mnemonic_or_hex(&restored.recovery_words(second)?)?;
        assert!(recovery.as_ref() == fixture.recovery_key);
        assert!(restored.recovery_words(first).is_err());
        let reader = Reader::new(client(), Box::new(memory.clone()));
        assert!(reader.devices(first).await?.iter().any(|s| s.is_current));
        let current = restored
            .devices(second)
            .await?
            .into_iter()
            .find(|s| s.is_current)
            .unwrap();
        let session = fixture.session(&server, "other-device")?;
        sessions::revoke(&session, &current.id).await?;
        assert!(matches!(
            restored.devices(second).await,
            Err(Error::Auth(ente_accounts::Error::SessionInvalid))
        ));
        assert!(
            restored
                .snapshot()?
                .logins
                .iter()
                .any(|l| l.id == second && l.paused)
        );
        restored.select(first)?;
        let again = restored.auth_flow();
        if matches!(
            again.submit(Request::Reauthenticate(second)).await?,
            Step::EmailCode
        ) {
            again.submit(Request::Code(HARDCODED_OTT.into())).await?;
        }
        again.submit(Request::Password(fixture.password)).await?;
        assert_eq!(restored.snapshot()?.selected, Some(first));
        assert!(restored.devices(second).await?.iter().any(|s| s.is_current));
        {
            let mut items = memory.0.lock().unwrap();
            assert_eq!(items.values.len(), 3);
            let index = std::str::from_utf8(&items.values[&Item::Index])?;
            for field in ["token", "master_key", "recovery_key", "secret_key"] {
                assert!(!index.contains(field));
            }
            let (_, credential) = items
                .values
                .iter_mut()
                .find(|(item, _)| !first_items.contains(item))
                .unwrap();
            credential.clear();
            items.fail_cleanup = true;
        }
        assert!(matches!(restored.select(second), Err(Error::Corrupt)));
        assert!(restored.recovery_words(first)? == words);
        restored.logout(second)?;
        assert_eq!(restored.snapshot()?.logins.len(), 1);
        memory.0.lock().unwrap().fail_cleanup = false;
        let reopened = memory.open();
        assert_eq!(reopened.snapshot()?.selected, Some(first));
        assert_eq!(memory.0.lock().unwrap().values.len(), 2);
        reopened.logout(first)?.unwrap().revoke().await?;
        assert!(reader.devices(first).await.is_err());
        assert!(memory.open().snapshot()?.logins.is_empty());
        Ok(())
    })
}
