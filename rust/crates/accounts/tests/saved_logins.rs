#![cfg(all(test, feature = "museum", not(target_arch = "wasm32")))]

use ente_accounts::{
    auth, sessions,
    store::{
        self, AuthenticationStep as Step, Client, Error, LoginStore, Reader, Request, Storage,
    },
};
use ente_test_support::{HARDCODED_OTT, Museum, TestResult, account_fixture};
use std::sync::{Arc, Mutex};

#[derive(Default)]
struct Files {
    key: Option<Vec<u8>>,
    vault: Option<Vec<u8>>,
    writes_before_failure: Option<usize>,
    locked: bool,
}

#[derive(Clone, Default)]
struct Memory(Arc<Mutex<Files>>);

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
    fn read_vault(&self) -> store::Result<Option<Vec<u8>>> {
        Ok(self.0.lock().map_err(|_| Error::Storage)?.vault.clone())
    }

    fn write_vault(&self, bytes: &[u8]) -> store::Result<()> {
        let mut files = self.0.lock().map_err(|_| Error::Storage)?;
        if let Some(remaining) = &mut files.writes_before_failure {
            if *remaining == 0 {
                return Err(Error::Storage);
            }
            *remaining -= 1;
        }
        files.vault = Some(bytes.to_vec());
        Ok(())
    }

    fn read_key(&self) -> store::Result<Option<Vec<u8>>> {
        let files = self.0.lock().map_err(|_| Error::Storage)?;
        if files.locked {
            return Err(Error::Locked);
        }
        Ok(files.key.clone())
    }

    fn write_key(&self, bytes: &[u8]) -> store::Result<()> {
        self.0.lock().map_err(|_| Error::Storage)?.key = Some(bytes.to_vec());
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
        memory.0.lock().unwrap().writes_before_failure = Some(0);
        assert!(matches!(
            signup.submit(Request::Code(HARDCODED_OTT.into())).await?,
            Step::RetrySave
        ));
        assert!(memory.open().snapshot()?.signup.is_none());
        memory.0.lock().unwrap().writes_before_failure = None;
        assert!(matches!(
            signup.submit(Request::RetrySave).await?,
            Step::Password
        ));
        memory.0.lock().unwrap().writes_before_failure = Some(1);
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
            let mut files = memory.0.lock().unwrap();
            files.writes_before_failure = None;
            files.locked = true;
        }
        assert!(matches!(
            resumed.submit(Request::RetrySave).await,
            Err(Error::Locked)
        ));
        memory.0.lock().unwrap().locked = false;
        assert!(matches!(
            resumed.submit(Request::RetrySave).await?,
            Step::Complete
        ));
        let snapshot = store.snapshot()?;
        let first = snapshot.selected.unwrap();
        assert!(snapshot.signup.is_none());
        let words = store.recovery_words(first)?;
        let key = memory.0.lock().unwrap().key.clone().unwrap();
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
        let first_session = restored.session(first)?;
        let stale = restored.session(second)?;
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
        assert!(matches!(stale.while_active(|| ()), Err(Error::Cancelled)));
        restored.select(first)?;
        let reauthenticate = async || -> TestResult {
            let again = restored.auth_flow();
            if matches!(
                again.submit(Request::Reauthenticate(second)).await?,
                Step::EmailCode
            ) {
                again.submit(Request::Code(HARDCODED_OTT.into())).await?;
            }
            again
                .submit(Request::Password(fixture.password.clone()))
                .await?;
            Ok(())
        };
        reauthenticate().await?;
        let previous = restored.session(second)?;
        reauthenticate().await?;
        assert!(matches!(
            previous.while_active(|| ()),
            Err(Error::Cancelled)
        ));
        assert_eq!(restored.snapshot()?.selected, Some(first));
        assert!(restored.devices(second).await?.iter().any(|s| s.is_current));
        let opened = restored.session(second)?;
        let before = memory.0.lock().unwrap().vault.clone().unwrap();
        memory.0.lock().unwrap().writes_before_failure = Some(0);
        assert!(matches!(restored.logout(second), Err(Error::Storage)));
        assert_eq!(memory.0.lock().unwrap().vault.as_ref(), Some(&before));
        assert_eq!(memory.open().snapshot()?.logins.len(), 2);
        memory.0.lock().unwrap().writes_before_failure = None;
        assert!(restored.recovery_words(first)? == words);
        restored.pause_session(uuid::Uuid::new_v4())?;
        assert!(restored.session(second).is_ok());
        memory.0.lock().unwrap().locked = true;
        opened.while_active(|| ())?;
        assert!(matches!(
            restored.pause_session(opened.revision),
            Err(Error::Locked)
        ));
        assert!(matches!(opened.while_active(|| ()), Err(Error::Cancelled)));
        first_session.while_active(|| ())?;
        memory.0.lock().unwrap().locked = false;

        assert!(
            restored
                .snapshot()?
                .logins
                .iter()
                .find(|l| l.id == second)
                .is_some_and(|l| l.paused)
        );
        assert!(matches!(
            restored.session(second),
            Err(Error::Auth(ente_accounts::Error::SessionInvalid))
        ));
        restored.logout(second)?;
        assert_eq!(restored.snapshot()?.logins.len(), 1);
        let reopened = memory.open();
        assert_eq!(reopened.snapshot()?.selected, Some(first));
        let active = reopened.session(first)?;
        reopened.logout(first)?.unwrap().revoke().await?;
        assert!(matches!(active.while_active(|| ()), Err(Error::Cancelled)));
        assert!(reader.devices(first).await.is_err());
        assert!(memory.open().snapshot()?.logins.is_empty());
        assert!(memory.0.lock().unwrap().key.as_ref() == Some(&key));
        Ok(())
    })
}
