#![cfg(feature = "museum")]

use ente_core::crypto::Key;
use ente_photos::files;
use ente_test_support::{Museum, TestResult, account_fixture, photos_fixture};
use serde_json::json;

const PAYLOAD: &[u8] = b"Museum pending files fixture bytes";

#[test]
fn pending_files_against_museum() -> TestResult {
    Museum::run(|museum| {
        tokio::runtime::Runtime::new()?.block_on(async move {
            let endpoint = museum.endpoint();
            let owner = account_fixture::create_account(endpoint, "pending-owner").await?;
            let session = owner.session(endpoint, "ente-photos-pending-e2e")?;
            let (album_id, album_key) =
                photos_fixture::create_album(&session, "Moderated").await?;

            let caption = json!({"caption": "From a guest"});
            let (live, _) = photos_fixture::upload_file(
                &session, album_id, &album_key, PAYLOAD, "live.jpg", None,
            )
            .await?;
            let (readable, readable_key) = photos_fixture::upload_file(
                &session,
                album_id,
                &album_key,
                PAYLOAD,
                "readable.jpg",
                Some(&caption),
            )
            .await?;
            let (unreadable, _) = photos_fixture::upload_file(
                &session,
                album_id,
                &Key::generate(),
                PAYLOAD,
                "unreadable.jpg",
                None,
            )
            .await?;
            assert!(files::pending(&session, album_id, &album_key).await?.is_empty());

            museum.execute_sql(&format!(
                "UPDATE collection_files SET moderation_status = 'PENDING' WHERE collection_id = {album_id} AND file_id IN ({readable}, {unreadable})"
            ))?;

            let pending = files::pending(&session, album_id, &album_key).await?;
            assert_eq!(pending.iter().map(|f| f.file.id).collect::<Vec<_>>(), [readable]);
            assert_ne!(readable, live);
            let file = &pending[0];
            assert_eq!(file.key.as_bytes(), readable_key.as_bytes());
            assert_eq!(file.metadata["title"], "readable.jpg");
            assert_eq!(
                file.pub_magic_metadata.as_ref().map(|m| &m["caption"]),
                Some(&json!("From a guest"))
            );
            assert!(file.magic_metadata.is_none());

            let serialized = serde_json::to_value(file)?;
            assert_eq!(serialized["file"]["moderationStatus"], "PENDING");
            assert_eq!(serialized["metadata"]["title"], "readable.jpg");
            assert!(serialized["key"].is_string());
            Ok(())
        })
    })
}
