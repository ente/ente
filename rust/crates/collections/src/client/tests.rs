use ente_core::{
    Session,
    crypto::{Key, SecretKey},
    http::{ApiConfig, Auth},
};
use mockito::{Matcher, Server};
use serde_json::json;

use super::*;

fn test_session(origin: String) -> Result<Session> {
    Ok(Session::new(
        ApiConfig {
            origin,
            client_package: Some("io.ente.photos".into()),
            client_version: None,
            user_agent: Some("ente-collections-tests".into()),
            auth: Some(Auth::User("token".into())),
        },
        1,
        Key::generate(),
        Key::generate(),
        SecretKey::generate(),
        None,
    )?)
}

fn minimal_collection_json(id: i64, owner_id: i64, updation_time: i64) -> serde_json::Value {
    json!({
        "id": id,
        "owner": {"id": owner_id},
        "encryptedKey": "k",
        "keyDecryptionNonce": "n",
        "type": "album",
        "updationTime": updation_time
    })
}

fn minimal_file_json(
    id: i64,
    collection_id: i64,
    owner_id: i64,
    updation_time: i64,
) -> serde_json::Value {
    json!({
        "id": id,
        "collectionID": collection_id,
        "ownerID": owner_id,
        "encryptedKey": "ek",
        "keyDecryptionNonce": "kn",
        "file": {"decryptionHeader": "fh"},
        "metadata": {"encryptedData": "md", "decryptionHeader": "mh"},
        "isDeleted": false,
        "updationTime": updation_time
    })
}

#[tokio::test]
async fn diff_rejects_invalid_and_malformed_rows() -> Result<()> {
    let mut server = Server::new_async().await;
    let session = test_session(server.url())?;

    let mut deleted_bad_owner = minimal_collection_json(13, 0, 200);
    deleted_bad_owner["isDeleted"] = json!(true);
    let mut missing_type = minimal_collection_json(15, 1, 200);
    missing_type
        .as_object_mut()
        .ok_or_else(|| Error::InvalidPage("expected object"))?
        .remove("type");
    let mut missing_owner = minimal_collection_json(16, 1, 200);
    missing_owner
        .as_object_mut()
        .ok_or_else(|| Error::InvalidPage("expected object"))?
        .remove("owner");

    for (item, expect_http) in [
        (deleted_bad_owner, false),
        (minimal_collection_json(14, 1, 99), false),
        (missing_type, true),
        (missing_owner, true),
    ] {
        let mock = server
            .mock("GET", "/collections/v2")
            .match_query(Matcher::UrlEncoded("sinceTime".into(), "100".into()))
            .with_status(200)
            .with_body(json!({"collections": [item]}).to_string())
            .expect(1)
            .create_async()
            .await;
        let result = diff(&session, 100).await;
        assert!(if expect_http {
            matches!(result, Err(Error::Http(_)))
        } else {
            matches!(result, Err(Error::InvalidPage(_)))
        });
        mock.assert_async().await;
    }
    Ok(())
}

#[test]
fn pending_shares_reject_invalid_invitations_before_opening_the_key() -> Result<()> {
    let session = test_session("http://localhost".into())?;
    let mut invitation = minimal_collection_json(9, 2, 60);
    invitation["invitedBy"] = json!({"id": 3, "email": "admin@example.org"});

    for (field, value) in [
        ("id", json!(0)),
        ("owner", json!({"id": -1})),
        ("owner", json!({"id": session.user_id})),
        ("invitedBy", json!({"id": 0, "email": "admin@example.org"})),
        (
            "invitedBy",
            json!({"id": session.user_id, "email": "me@example.org"}),
        ),
        ("invitedBy", json!({"id": 3, "email": " "})),
        ("isDeleted", json!(true)),
    ] {
        let mut invalid = invitation.clone();
        invalid[field] = value;
        let share = serde_json::from_value(invalid).expect("valid invitation shape");
        assert!(matches!(
            decrypt_pending_share(&session, share),
            Err(Error::InvalidCollection { .. })
        ));
    }
    Ok(())
}

#[test]
fn pending_shares_exclude_active_albums() -> Result<()> {
    let invitation = |collection_id| DecryptedPendingShare {
        collection_id,
        album_name: "Trip".into(),
        is_favorites: false,
        owner_id: 2,
        owner_email: None,
        inviter_id: 3,
        inviter_email: "admin@example.org".into(),
    };
    let pending = PendingShares {
        invitations: vec![invitation(43), invitation(42), invitation(41)],
        unreadable: 1,
    };
    let filtered = pending.excluding_active(|id| Ok::<_, Error>(id == 42))?;
    let ids = filtered.invitations.iter().map(|share| share.collection_id);
    assert_eq!(ids.collect::<Vec<_>>(), [43, 41]);
    assert_eq!(filtered.unreadable, 1);
    assert!(matches!(
        filtered.excluding_active(|_| Err("lookup failed")),
        Err("lookup failed")
    ));
    Ok(())
}

#[tokio::test]
async fn files_diff_rejects_invalid_and_malformed_rows() -> Result<()> {
    let mut server = Server::new_async().await;
    let session = test_session(server.url())?;

    let mut deleted_bad_owner = minimal_file_json(5, 42, 0, 20);
    deleted_bad_owner["isDeleted"] = json!(true);
    deleted_bad_owner["metadata"] = json!({"encryptedData": "-", "decryptionHeader": ""});

    let mut missing_file = minimal_file_json(9, 42, 7, 20);
    missing_file
        .as_object_mut()
        .ok_or_else(|| Error::InvalidPage("expected object"))?
        .remove("file");
    let mut missing_collection_id = minimal_file_json(10, 42, 7, 20);
    missing_collection_id
        .as_object_mut()
        .ok_or_else(|| Error::InvalidPage("expected object"))?
        .remove("collectionID");

    for (item, expect_http) in [
        (minimal_file_json(6, 99, 7, 20), false),
        (deleted_bad_owner, false),
        (minimal_file_json(8, 42, 7, 9), false),
        (missing_file, true),
        (missing_collection_id, true),
    ] {
        let mock = server
            .mock("GET", "/collections/v2/diff")
            .match_query(Matcher::AllOf(vec![
                Matcher::UrlEncoded("collectionID".into(), "42".into()),
                Matcher::UrlEncoded("sinceTime".into(), "10".into()),
            ]))
            .with_status(200)
            .with_body(json!({"diff": [item], "hasMore": false}).to_string())
            .expect(1)
            .create_async()
            .await;
        let result = files_diff(&session, 42, 10).await;
        assert!(if expect_http {
            matches!(result, Err(Error::Http(_)))
        } else {
            matches!(result, Err(Error::InvalidPage(_)))
        });
        mock.assert_async().await;
    }
    Ok(())
}

#[tokio::test]
async fn file_pages_rejects_stalled_cursor() -> Result<()> {
    let mut server = Server::new_async().await;
    let session = test_session(server.url())?;

    for stalled_body in [
        json!({"diff": [], "hasMore": true}),
        json!({
            "diff": [minimal_file_json(3, 42, 7, 50)],
            "hasMore": true
        }),
    ] {
        let stalled = server
            .mock("GET", "/collections/v2/diff")
            .match_query(Matcher::AllOf(vec![
                Matcher::UrlEncoded("collectionID".into(), "42".into()),
                Matcher::UrlEncoded("sinceTime".into(), "50".into()),
            ]))
            .with_status(200)
            .with_body(stalled_body.to_string())
            .expect(1)
            .create_async()
            .await;
        let mut stalled_pages = file_pages(&session, 42, 50);
        assert!(matches!(
            stalled_pages.next().await,
            Err(Error::CursorDidNotAdvance(42))
        ));
        stalled.assert_async().await;
    }
    Ok(())
}

#[tokio::test]
async fn pending_files_keeps_latest_pending_rows_newest_first() -> Result<()> {
    let mut server = Server::new_async().await;
    let session = test_session(server.url())?;

    let pending = |id: i64, updation_time: i64, added_at: i64| {
        let mut file = minimal_file_json(id, 42, 7, updation_time);
        file["moderationStatus"] = json!("PENDING");
        file["collectionAddedAt"] = json!(added_at);
        file
    };
    let mut approved_later = minimal_file_json(2, 42, 7, 30);
    approved_later["moderationStatus"] = json!("APPROVED");
    let mut removed_later = pending(3, 31, 300);
    removed_later["isDeleted"] = json!(true);

    let first = server
        .mock("GET", "/collections/v2/diff")
        .match_query(Matcher::AllOf(vec![
            Matcher::UrlEncoded("collectionID".into(), "42".into()),
            Matcher::UrlEncoded("sinceTime".into(), "0".into()),
            Matcher::UrlEncoded("includePending".into(), "true".into()),
        ]))
        .with_status(200)
        .with_body(
            json!({
                "diff": [
                    minimal_file_json(1, 42, 7, 10),
                    pending(2, 11, 200),
                    pending(3, 12, 300),
                    pending(4, 13, 100),
                    pending(5, 20, 400),
                ],
                "hasMore": true
            })
            .to_string(),
        )
        .expect(1)
        .create_async()
        .await;
    let second = server
        .mock("GET", "/collections/v2/diff")
        .match_query(Matcher::AllOf(vec![
            Matcher::UrlEncoded("collectionID".into(), "42".into()),
            Matcher::UrlEncoded("sinceTime".into(), "20".into()),
            Matcher::UrlEncoded("includePending".into(), "true".into()),
        ]))
        .with_status(200)
        .with_body(json!({"diff": [approved_later, removed_later], "hasMore": false}).to_string())
        .expect(1)
        .create_async()
        .await;

    let files = pending_files(&session, 42).await?;
    assert_eq!(files.iter().map(|f| f.id).collect::<Vec<_>>(), [5, 4]);
    assert_eq!(files[0].moderation_status(), Some("PENDING"));
    assert_eq!(files[0].collection_added_at(), Some(400));
    first.assert_async().await;
    second.assert_async().await;
    Ok(())
}

#[tokio::test]
async fn review_reports_only_acknowledged_batches_on_failure() -> Result<()> {
    let mut server = Server::new_async().await;
    let session = test_session(server.url())?;
    let ids: Vec<i64> = (1..=1001).collect();
    let path = "/collections/pending-files/approve";
    let first = server
        .mock("POST", path)
        .match_body(Matcher::Json(
            json!({"collectionID": 42, "fileIDs": &ids[..1000]}),
        ))
        .with_status(200)
        .create_async()
        .await;
    let last = server
        .mock("POST", path)
        .match_body(Matcher::Json(
            json!({"collectionID": 42, "fileIDs": [1001]}),
        ))
        .with_status(403)
        .create_async()
        .await;

    let mut reviewed = Vec::new();
    let result = review_pending_files_with_progress(&session, 42, Review::Approve, &ids, |batch| {
        reviewed.extend_from_slice(batch);
    })
    .await;

    assert!(matches!(result, Err(Error::Http(_))));
    assert_eq!(reviewed, ids[..1000]);
    first.assert_async().await;
    last.assert_async().await;
    Ok(())
}

#[tokio::test]
async fn review_pending_files_posts_batches_to_the_chosen_action() -> Result<()> {
    let mut server = Server::new_async().await;
    let session = test_session(server.url())?;
    let ids: Vec<i64> = (1..=1001).collect();

    let first = server
        .mock("POST", "/collections/pending-files/reject")
        .match_body(Matcher::Json(
            json!({"collectionID": 42, "fileIDs": &ids[..1000]}),
        ))
        .with_status(200)
        .expect(1)
        .create_async()
        .await;
    let second = server
        .mock("POST", "/collections/pending-files/reject")
        .match_body(Matcher::Json(
            json!({"collectionID": 42, "fileIDs": [1001]}),
        ))
        .with_status(200)
        .expect(1)
        .create_async()
        .await;
    review_pending_files(&session, 42, Review::Reject, &ids).await?;
    first.assert_async().await;
    second.assert_async().await;

    let approve = server
        .mock("POST", "/collections/pending-files/approve")
        .match_body(Matcher::Json(json!({"collectionID": 42, "fileIDs": [7]})))
        .with_status(403)
        .expect(1)
        .create_async()
        .await;
    assert!(matches!(
        review_pending_files(&session, 42, Review::Approve, &[7]).await,
        Err(Error::Http(_))
    ));
    approve.assert_async().await;
    Ok(())
}

#[test]
fn preserves_unknown_types_roles_and_raw_metadata() -> std::result::Result<(), serde_json::Error> {
    let raw_collection = json!({
        "id": 55,
        "owner": {"id": 7, "role": "FUTURE_OWNER_ROLE", "displayName": "Alice"},
        "encryptedKey": "k",
        "type": "future_collection_kind",
        "updationTime": 500,
        "sharees": [{"id": 8, "email": "b@example.org", "role": "AUDITOR"}],
        "magicMetadata": {"data": "d1", "header": "h1", "version": 4, "extraMeta": "x"},
        "pubMagicMetadata": {"data": "d2", "header": "h2", "count": 2},
        "sharedMagicMetadata": {"data": "d3", "header": "h3", "futureFlag": true},
        "unmodeledField": {"nested": [1, 2]}
    });
    let collection: Collection = serde_json::from_value(raw_collection.clone())?;
    assert_eq!(collection.kind, "future_collection_kind");
    assert_eq!(collection.owner.extra["role"], json!("FUTURE_OWNER_ROLE"));
    assert_eq!(collection.extra["sharees"][0]["role"], json!("AUDITOR"));
    let encoded_collection = serde_json::to_value(&collection)?;
    assert_eq!(encoded_collection["type"], raw_collection["type"]);
    assert_eq!(encoded_collection["owner"], raw_collection["owner"]);
    assert_eq!(encoded_collection["sharees"], raw_collection["sharees"]);
    assert_eq!(
        encoded_collection["magicMetadata"],
        raw_collection["magicMetadata"]
    );
    assert_eq!(
        encoded_collection["pubMagicMetadata"],
        raw_collection["pubMagicMetadata"]
    );
    assert_eq!(
        encoded_collection["sharedMagicMetadata"],
        raw_collection["sharedMagicMetadata"]
    );
    assert_eq!(
        encoded_collection["unmodeledField"],
        raw_collection["unmodeledField"]
    );

    let raw_file = json!({
        "id": 88,
        "collectionID": 55,
        "ownerID": 7,
        "encryptedKey": "fk",
        "keyDecryptionNonce": "fn",
        "file": {"objectKey": "obj", "decryptionHeader": "fh", "size": 123},
        "metadata": {"encryptedData": "md", "decryptionHeader": "mh", "extraAttr": "keep"},
        "isDeleted": false,
        "updationTime": 600,
        "magicMetadata": {"data": "fd", "header": "fh2", "version": 2},
        "info": {"fileSize": 123, "futureInfo": "yes"},
        "action": "FUTURE_ACTION"
    });
    let file: File = serde_json::from_value(raw_file.clone())?;
    assert_eq!(
        file.file_ref(),
        CollectionFileRef {
            file_id: 88,
            collection_id: 55
        }
    );
    assert_eq!(file.extra["action"], json!("FUTURE_ACTION"));
    let encoded_file = serde_json::to_value(&file)?;
    assert_eq!(encoded_file["collectionID"], json!(55));
    assert_eq!(
        encoded_file["file"],
        json!({"objectKey": "obj", "decryptionHeader": "fh", "size": 123, "encryptedData": null})
    );
    assert_eq!(encoded_file["metadata"], raw_file["metadata"]);
    assert_eq!(encoded_file["magicMetadata"], raw_file["magicMetadata"]);
    assert_eq!(encoded_file["info"], raw_file["info"]);
    assert_eq!(encoded_file["action"], raw_file["action"]);
    Ok(())
}
