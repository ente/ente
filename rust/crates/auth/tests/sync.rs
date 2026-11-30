#![cfg(test)]
#![cfg(feature = "museum")]

use ente_auth::WrappedKey;
use ente_core::http::Auth;
use ente_test_support::{Museum, TestResult, account_fixture::create_account_for_app};

const CLIENT_PACKAGE: &str = "io.ente.auth";

#[test]
fn key_entities_and_diff_pages_round_trip() -> TestResult {
    Museum::run_async(|endpoint| async move {
        let account = create_account_for_app(&endpoint, "auth-sync", CLIENT_PACKAGE).await?;
        let session = account.session_for_app(&endpoint, CLIENT_PACKAGE, "ente-auth-tests")?;

        assert!(ente_auth::fetch_key(&session).await?.is_none());
        let key = WrappedKey {
            encrypted_key: "a2V5".into(),
            header: "aGVhZGVy".into(),
        };
        ente_auth::create_key(&session, &key).await?;
        assert!(ente_auth::fetch_key(&session).await? == Some(key));

        let kept = ente_auth::create_entity(&session, "a2VwdA==", "aDE=").await?;
        let edited = ente_auth::create_entity(&session, "ZWRpdA==", "aDI=").await?;
        let removed = ente_auth::create_entity(&session, "Z29uZQ==", "aDM=").await?;
        let first = ente_auth::diff(&session, 0).await?;
        let ids: Vec<_> = first.entities.iter().map(|entity| entity.id).collect();
        assert_eq!(ids, [kept, edited, removed]);
        assert!(first.entities.iter().all(|entity| entity.created_at > 0));
        assert_eq!(first.next_cursor, first.entities[2].updated_at);
        assert!(!first.has_more);
        assert!(first.server_time.is_some());

        ente_auth::update_entity(&session, edited, "bmV3", "aDQ=").await?;
        ente_auth::delete_entity(&session, removed).await?;
        let second = ente_auth::diff(&session, first.next_cursor).await?;
        let [changed, deleted] = &second.entities[..] else {
            panic!("expected the edit and the tombstone");
        };
        assert_eq!(changed.id, edited);
        assert_eq!(changed.encrypted_data.as_deref(), Some("bmV3"));
        assert_eq!(deleted.id, removed);
        assert!(deleted.is_deleted && deleted.encrypted_data.is_none());
        assert_eq!(second.next_cursor, deleted.updated_at);

        let empty = ente_auth::diff(&session, second.next_cursor).await?;
        assert!(empty.entities.is_empty());
        assert_eq!(empty.next_cursor, second.next_cursor);

        session.api.set_auth(Some(Auth::User("expired".into())));
        let Err(ente_auth::Error::Http(error)) = ente_auth::diff(&session, 0).await else {
            panic!("expected an HTTP error for an expired token");
        };
        assert_eq!(error.status_code(), Some(401));
        Ok(())
    })
}
