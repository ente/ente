#![cfg(test)]
#![cfg(feature = "museum")]

#[path = "../../accounts/tests/support/mod.rs"]
pub mod support;

use accounts::RustLoginStore;
use ente_core::{b64, crypto::secretbox, http::RequestBuilder};
use ente_test_support::{HARDCODED_OTT, Museum, TestResult, photos_fixture};
use photos_lab_unstable::{SyncError, sync_catalog};
use rusqlite::Connection;
use serde_json::{Value, json};
use std::{
    pin::Pin,
    sync::Arc,
    task::{Context, Waker},
};

async fn signup(logins: &RustLoginStore, server: &str, email: &str) -> TestResult<String> {
    let flow = logins.auth_flow();
    flow.signup(email.into(), Some(server.into())).await?;
    flow.submit_code(HARDCODED_OTT.into()).await?;
    flow.submit_password("password".into()).await?;
    Ok(logins.snapshot()?.selected.unwrap())
}

fn start<F: Future>(future: F) -> Pin<Box<F>> {
    let mut task = Box::pin(future);
    assert!(
        task.as_mut()
            .poll(&mut Context::from_waker(Waker::noop()))
            .is_pending()
    );
    task
}

fn counts(db: &Connection) -> rusqlite::Result<(i64, i64)> {
    db.query_row(
        "SELECT (SELECT count(*) FROM collection_files), (SELECT count(*) FROM trash_items)",
        [],
        |row| Ok((row.get(0)?, row.get(1)?)),
    )
}

#[test]
fn sync_resumes_in_the_original_login_after_switching() -> TestResult {
    Museum::run_async(|server| async move {
        let logins = Arc::new(support::Memory::default()).open();
        let dir = tempfile::tempdir()?;
        let first = signup(&logins, &server, "catalog-a@example.org").await?;
        let session = logins.inner().session(first.parse()?)?.session;
        let (album, key) = photos_fixture::create_album(&session, "Album").await?;
        let (id, file_key) =
            photos_fixture::upload_file(&session, album, &key, b"photo", "portrait.jpg", None)
                .await?;
        let (other, other_key) = photos_fixture::create_album(&session, "Other").await?;
        let wrapped = secretbox::encrypt(file_key.as_bytes(), &other_key);
        let add = json!({"collectionID": other, "files": [{
            "id": id, "encryptedKey": b64::encode(&wrapped.encrypted_data),
            "keyDecryptionNonce": b64::encode(wrapped.nonce.as_bytes())
        }]});
        let post = async |request: RequestBuilder, body: &Value| -> TestResult {
            request.json(body).send().await?.error_for_code().await?;
            Ok(())
        };
        post(session.api.post("/collections/add-files"), &add).await?;
        let sync = |id: &str| {
            sync_catalog(
                logins.clone(),
                id.to_owned(),
                dir.path().to_str().unwrap().into(),
            )
        };
        let earlier = start(sync(&first));
        let second = signup(&logins, &server, "catalog-b@example.org").await?;
        sync(&first).await?;
        assert!(matches!(earlier.await, Err(SyncError::Superseded)));
        let unchanged = start(sync(&second));
        sync(&second).await?;
        assert!(matches!(unchanged.await, Err(SyncError::Superseded)));
        assert_eq!(logins.snapshot()?.selected, Some(second.clone()));
        let open =
            |id: &str| Connection::open(dir.path().join("sessions").join(id).join("catalog.db"));
        let db = open(&first)?;
        let other_db = open(&second)?;
        assert_eq!(counts(&db)?, (2, 0));
        assert_eq!(counts(&other_db)?, (0, 0));
        let trash = json!({"items": [{"fileID": id, "collectionID": album}]});
        post(session.api.post("/files/trash"), &trash).await?;
        db.execute_batch(
            "CREATE TRIGGER interrupt_sync BEFORE DELETE ON collection_files
             BEGIN SELECT RAISE(ABORT, 'interrupted'); END;",
        )?;
        assert!(matches!(sync(&first).await, Err(SyncError::Database(_))));
        assert_eq!(counts(&db)?, (2, 0));
        db.execute_batch("DROP TRIGGER interrupt_sync")?;
        sync(&first).await?;
        assert_eq!(counts(&db)?, (0, 1));
        post(session.api.post("/collections/restore-files"), &add).await?;
        sync(&first).await?;
        assert_eq!(counts(&db)?, (1, 0));
        assert_eq!(counts(&other_db)?, (0, 0));
        let (late, _) = photos_fixture::create_album(&session, "Late").await?;
        let pending = start(sync(&first));
        logins.logout(first.clone())?;
        assert!(matches!(pending.await, Err(SyncError::SignedOut)));
        assert!(
            !db.prepare("SELECT 1 FROM collections WHERE id = ?")?
                .exists([late])?
        );
        drop(db);
        std::fs::remove_dir_all(dir.path().join("sessions").join(&first))?;
        assert!(matches!(sync(&first).await, Err(SyncError::SignedOut)));
        assert!(!dir.path().join("sessions").join(&first).exists());
        Ok(())
    })
}
