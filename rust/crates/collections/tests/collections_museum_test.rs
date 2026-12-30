#![cfg(feature = "museum")]

use ente_accounts::pq::{own_verification_id, request_pq_key, verification_id};
use ente_collections::{
    Error, PlainNamedCollection, ShareableCollection, client, encrypt_old_names,
    lock_collection_key, seal_collection_key, seal_collection_key_for_self,
};
use ente_core::{
    Session, b64,
    crypto::{Key, sealed, secretbox},
    pq,
};
use ente_test_support::{Museum, TestResult, account_fixture, photos_fixture};
use serde_json::{Value, json};

const PAYLOAD: &[u8] = b"Museum collections fixture bytes";

#[test]
fn collections_and_files_diff_against_museum() -> TestResult {
    Museum::run_with_env(&[("ENTE_INTERNAL_DISABLE_RATE_LIMIT", "true")], |museum| {
        tokio::runtime::Runtime::new()?.block_on(async move {
            collections_diff_and_files_diff(museum).await?;
            sealing_refuses_forged_and_nameless_albums(museum).await?;
            old_folders_and_favorites_get_encrypted_names(museum).await?;
            shares_carry_classical_and_pq_copies(museum).await?;
            new_albums_get_a_kek_copy(museum).await?;
            collection_share_requests(museum).await?;
            pending_files_review(museum).await?;
            files_diff_equal_timestamp_boundaries(museum).await
        })
    })
}

async fn collection_share_requests(museum: &Museum) -> TestResult {
    use client::ShareDecision::{Accept, Decline};

    let endpoint = museum.endpoint();
    let owner = account_fixture::create_account(endpoint, "share-owner").await?;
    let sharee = account_fixture::create_account(endpoint, "share-recipient").await?;
    let sender = owner.session(endpoint, "ente-collections-e2e")?;
    let recipient = sharee.session(endpoint, "ente-collections-e2e")?;
    museum.execute_sql(&format!(
        "INSERT INTO remote_store (user_id, key_name, key_value) VALUES ({}, 'internalUser', 'true')",
        sharee.user_id
    ))?;

    let accept_once = Accept {
        auto_accept_future: false,
    };
    let accept_future = Accept {
        auto_accept_future: true,
    };
    let mut cursor = 0;
    for (name, decision, expected) in [
        ("Accept once", Some(accept_once), "ACCEPTED"),
        ("Decline", Some(Decline), "DECLINED"),
        ("Accept future albums", Some(accept_future), "ACCEPTED"),
        ("Next album", None, "ACCEPTED"),
    ] {
        let (id, key) = photos_fixture::create_album(&sender, name).await?;
        let album = collection(&sender, id).await?;
        let sealed = seal_collection_key(&sender, shareable(&album, &key), &recipient.recipient())?;
        share(&sender, id, &sharee.email, &sealed, "VIEWER").await?;

        let status = || {
            museum.query_sql(&format!(
                "SELECT acceptance_status FROM collection_shares WHERE collection_id = {id} AND to_user_id = {}",
                sharee.user_id
            ))
        };
        if let Some(decision) = decision {
            assert_eq!(status()?, "PENDING", "{name}");
            let pending = client::diff(&recipient, cursor).await?;
            cursor = pending.cursor;
            assert!(
                !pending
                    .collections
                    .iter()
                    .any(|c| c.id == id && !c.is_deleted())
            );
            let page: Value = recipient
                .api
                .get("/collections/v2")
                .query(&[("includePendingShares", true)])
                .query(recipient.pq_marker())
                .send()
                .await?
                .error_for_code()
                .await?
                .json()
                .await?;
            assert_eq!(page["pendingShares"].as_array().map(Vec::len), Some(1));
            let share = serde_json::from_value(page["pendingShares"][0].clone())?;
            let invitation = client::decrypt_pending_share(&recipient, share)?;
            assert_eq!(invitation.collection_id, id);
            assert_eq!(invitation.album_name, name);
            assert_eq!(invitation.owner_id, owner.user_id);
            assert_eq!(
                invitation.owner_email.as_deref(),
                Some(owner.email.as_str())
            );
            assert_eq!(invitation.inviter_id, owner.user_id);
            assert_eq!(invitation.inviter_email, owner.email);
            client::respond_to_collection_share_request(&recipient, owner.user_id, id, decision)
                .await?;
        }
        assert_eq!(status()?, expected, "{name}");

        let page = client::diff(&recipient, cursor).await?;
        cursor = page.cursor;
        let shared = page
            .collections
            .iter()
            .find(|c| c.id == id && !c.is_deleted());
        if decision == Some(Decline) {
            assert!(shared.is_none());
            assert!(matches!(
                client::files_diff(&recipient, id, 0).await,
                Err(Error::Http(error)) if error.status_code() == Some(404)
            ));
        } else {
            let album = shared.ok_or("accepted album missing from recipient sync")?;
            let opened_key = album.open_key(&recipient)?;
            assert_eq!(opened_key, key);
            assert_eq!(album.open_name_bytes(&opened_key)?, name.as_bytes());
            client::files_diff(&recipient, id, 0).await?;
        }
    }
    Ok(())
}

async fn pending_files_review(museum: &Museum) -> TestResult {
    let endpoint = museum.endpoint();
    let owner = account_fixture::create_account(endpoint, "moderation-owner").await?;
    let session = owner.session(endpoint, "ente-collections-e2e")?;
    let (album_id, album_key) = photos_fixture::create_album(&session, "Moderated").await?;

    let mut uploaded = Vec::new();
    for title in ["live.jpg", "approve.jpg", "reject.jpg", "stay.jpg"] {
        let (id, _) =
            photos_fixture::upload_file(&session, album_id, &album_key, PAYLOAD, title, None)
                .await?;
        uploaded.push(id);
    }
    let [live, approve, reject, stay] = uploaded[..] else {
        return Err("expected four uploads".into());
    };
    assert!(client::pending_files(&session, album_id).await?.is_empty());

    museum.execute_sql(&format!(
        "UPDATE collection_files SET moderation_status = 'PENDING' WHERE collection_id = {album_id} AND file_id IN ({approve}, {reject}, {stay})"
    ))?;

    let visible_ids = |files: &[client::File]| {
        files
            .iter()
            .filter(|f| !f.is_deleted())
            .map(|f| f.id)
            .collect::<Vec<_>>()
    };
    let visible = client::files_diff(&session, album_id, 0).await?;
    assert_eq!(visible_ids(&visible.files), [live]);

    let pending = client::pending_files(&session, album_id).await?;
    let mut pending_ids: Vec<i64> = pending.iter().map(|f| f.id).collect();
    pending_ids.sort_unstable();
    assert_eq!(pending_ids, [approve, reject, stay]);
    for file in &pending {
        assert_eq!(file.moderation_status(), Some("PENDING"));
        file.open_key(&album_key)?;
    }

    client::review_pending_files(&session, album_id, client::Review::Approve, &[approve]).await?;
    client::review_pending_files(&session, album_id, client::Review::Reject, &[reject]).await?;
    client::review_pending_files(&session, album_id, client::Review::Approve, &[live]).await?;

    let pending = client::pending_files(&session, album_id).await?;
    assert_eq!(pending.iter().map(|f| f.id).collect::<Vec<_>>(), [stay]);

    let visible = client::files_diff(&session, album_id, 0).await?;
    let mut visible = visible_ids(&visible.files);
    visible.sort_unstable();
    assert_eq!(visible, [live, approve]);

    let trash = client::trash_diff(&session, 0).await?;
    assert!(trash.entries.iter().any(|e| e.file.id == reject));
    assert!(!trash.entries.iter().any(|e| e.file.id == approve));
    Ok(())
}

async fn collections_diff_and_files_diff(museum: &Museum) -> TestResult {
    let endpoint = museum.endpoint();
    let owner = account_fixture::create_account(endpoint, "collections-owner").await?;
    let sharee = account_fixture::create_account(endpoint, "collections-sharee").await?;
    let owner_session = owner.session(endpoint, "ente-collections-e2e")?;
    let sharee_session = sharee.session(endpoint, "ente-collections-e2e")?;

    let (album_id, album_key) = photos_fixture::create_album(&owner_session, "Family 2026").await?;

    let (legacy_id, _) = photos_fixture::create_album(&owner_session, "Legacy Plaintext").await?;
    museum.execute_sql(&format!(
        "UPDATE collections SET name = 'Legacy Plaintext', encrypted_name = NULL, name_decryption_nonce = NULL WHERE collection_id = {legacy_id}"
    ))?;

    let album = client::diff(&owner_session, 0)
        .await?
        .collections
        .into_iter()
        .find(|c| c.id == album_id)
        .ok_or("missing collection to share")?;
    let sealed_key = seal_collection_key(
        &owner_session,
        shareable(&album, &album_key),
        &sharee_session.recipient(),
    )?;
    assert_eq!(sealed_key.pq, None);
    share(
        &owner_session,
        album_id,
        &sharee.email,
        &sealed_key,
        "COLLABORATOR",
    )
    .await?;

    let owner_page = client::diff(&owner_session, 0).await?;
    let owner_cursor = owner_page.cursor;
    let fetched_album = owner_page
        .collections
        .iter()
        .find(|c| c.id == album_id)
        .ok_or("missing owned encrypted collection")?;
    assert!(!fetched_album.is_deleted());
    assert_eq!(fetched_album.open_key(&owner_session)?, album_key);
    assert_eq!(fetched_album.open_name_bytes(&album_key)?, b"Family 2026");

    let fetched_legacy = owner_page
        .collections
        .iter()
        .find(|c| c.id == legacy_id)
        .ok_or("missing legacy plaintext collection")?;
    assert!(
        fetched_legacy
            .encrypted_name
            .as_deref()
            .unwrap_or_default()
            .is_empty()
    );
    assert!(
        fetched_legacy
            .name_decryption_nonce
            .as_deref()
            .unwrap_or_default()
            .is_empty()
    );
    let reopened_legacy_key = fetched_legacy.open_key(&owner_session)?;
    assert_eq!(
        fetched_legacy.open_name_bytes(&reopened_legacy_key)?,
        b"Legacy Plaintext"
    );

    let sharee_page = client::diff(&sharee_session, 0).await?;
    let sharee_cursor = sharee_page.cursor;
    let shared_view = sharee_page
        .collections
        .iter()
        .find(|c| c.id == album_id)
        .ok_or("missing shared collection")?;
    assert!(!shared_view.is_deleted());
    assert_eq!(shared_view.owner.id, owner.user_id);
    let sharee_key = shared_view.open_key(&sharee_session)?;
    assert_eq!(sharee_key, album_key);
    assert_eq!(shared_view.open_name_bytes(&sharee_key)?, b"Family 2026");

    let (file_id, _) = photos_fixture::upload_file(
        &owner_session,
        album_id,
        &album_key,
        PAYLOAD,
        "photo.jpg",
        Some(&json!({"caption": "museum-caption"})),
    )
    .await?;

    let mut owner_files = client::file_pages(&owner_session, album_id, 0);
    let owner_file_page = owner_files
        .next()
        .await?
        .ok_or("expected owner files page")?;
    assert!(!owner_file_page.has_more);
    assert!(owner_files.next().await?.is_none());
    let owner_file = owner_file_page
        .files
        .iter()
        .find(|f| f.id == file_id)
        .ok_or("missing uploaded file in owner files_diff")?;
    assert!(!owner_file.is_deleted());
    assert_eq!(owner_file.collection_id, album_id);
    let owner_file_key = owner_file.open_key(&album_key)?;
    let public: Value = serde_json::from_slice(
        &owner_file
            .pub_magic_metadata
            .as_ref()
            .ok_or("missing pubMagicMetadata")?
            .decrypt(&owner_file_key)?,
    )?;
    assert_eq!(public["caption"], json!("museum-caption"));

    let mut sharee_files = client::file_pages(&sharee_session, album_id, 0);
    let sharee_file_page = sharee_files
        .next()
        .await?
        .ok_or("expected sharee files page")?;
    assert!(!sharee_file_page.has_more);
    let sharee_file = sharee_file_page
        .files
        .iter()
        .find(|f| f.id == file_id)
        .ok_or("missing uploaded file in sharee files_diff")?;
    assert_eq!(sharee_file.open_key(&sharee_key)?, owner_file_key);

    owner_session
        .api
        .post("/files/trash")
        .json(&json!({"items": [{"fileID": file_id, "collectionID": album_id}]}))
        .send()
        .await?
        .error_for_code()
        .await?;
    let mut removed_pages = client::file_pages(&owner_session, album_id, owner_file_page.cursor);
    let removed_page = removed_pages
        .next()
        .await?
        .ok_or("expected file deletion tombstone page")?;
    assert!(!removed_page.has_more);
    assert!(removed_pages.next().await?.is_none());
    let tombstone_file = removed_page
        .files
        .iter()
        .find(|f| f.id == file_id)
        .ok_or("missing removed file tombstone")?;
    assert!(tombstone_file.is_deleted());
    assert_eq!(tombstone_file.collection_id, album_id);
    assert!(removed_page.cursor > owner_file_page.cursor);

    owner_session
        .api
        .post("/collections/unshare")
        .json(&json!({"collectionID": album_id, "email": sharee.email}))
        .send()
        .await?
        .error_for_code()
        .await?;
    let sharee_unshared = client::diff(&sharee_session, sharee_cursor).await?;
    let unshared_tombstone = sharee_unshared
        .collections
        .iter()
        .find(|c| c.id == album_id)
        .ok_or("missing deleted share tombstone")?;
    assert!(unshared_tombstone.is_deleted());
    assert!(sharee_unshared.cursor > sharee_cursor);

    owner_session
        .api
        .delete(&format!(
            "/collections/v3/{album_id}?collectionID={album_id}&keepFiles=true"
        ))
        .send()
        .await?
        .error_for_code()
        .await?;
    let owner_deleted = client::diff(&owner_session, owner_cursor).await?;
    let deleted_collection = owner_deleted
        .collections
        .iter()
        .find(|c| c.id == album_id)
        .ok_or("missing deleted collection tombstone")?;
    assert!(deleted_collection.is_deleted());
    assert!(owner_deleted.cursor > owner_cursor);
    Ok(())
}

async fn sealing_refuses_forged_and_nameless_albums(museum: &Museum) -> TestResult {
    let endpoint = museum.endpoint();
    let owner = account_fixture::create_account(endpoint, "sealing-owner").await?;
    let session = owner.session(endpoint, "ente-collections-e2e")?;
    let (forged_id, _) = photos_fixture::create_album(&session, "Forged").await?;
    museum.execute_sql(&format!(
        "UPDATE collections SET encrypted_key = k.recovery_key_encrypted_with_master_key, key_decryption_nonce = k.recovery_key_decryption_nonce FROM key_attributes k WHERE k.user_id = {} AND collection_id = {forged_id}",
        owner.user_id
    ))?;
    let (nameless_id, _) = photos_fixture::create_album(&session, "Nameless").await?;
    museum.execute_sql(&format!(
        "UPDATE collections SET name = 'Nameless', encrypted_name = NULL, name_decryption_nonce = NULL WHERE collection_id = {nameless_id}"
    ))?;

    let page = client::diff(&session, 0).await?;
    for (id, opens_as_recovery_key) in [(forged_id, true), (nameless_id, false)] {
        let collection = page
            .collections
            .iter()
            .find(|c| c.id == id)
            .ok_or("missing collection")?;
        let key = collection.open_key(&session)?;
        assert_eq!(key == session.recovery_key, opens_as_recovery_key);
        assert!(matches!(
            seal_collection_key(&session, shareable(collection, &key), &session.recipient()),
            Err(Error::KeyNotShareable(_))
        ));
    }
    Ok(())
}

async fn old_folders_and_favorites_get_encrypted_names(museum: &Museum) -> TestResult {
    let endpoint = museum.endpoint();
    let newer = account_fixture::create_account(endpoint, "old-names-newer").await?;
    let newer_session = newer.session(endpoint, "ente-collections-e2e")?;
    for (name, kind) in [("Favorites", "favorites"), ("Newer", "album")] {
        plain_named(museum, &newer_session, name, kind, false, true).await?;
    }
    assert!(old_names(&newer_session).await?.is_empty());

    for (label, photos) in [("old-names-photos", true), ("old-names-empty", false)] {
        let owner = account_fixture::create_account(endpoint, label).await?;
        let session = owner.session(endpoint, "ente-collections-e2e")?;
        let folder = plain_named(museum, &session, "Camera", "folder", true, photos).await?;
        let favorites = plain_named(museum, &session, "Other", "favorites", false, photos).await?;
        plain_named(museum, &session, "Trip", "album", false, photos).await?;

        let names = old_names(&session).await?;
        let ids: Vec<_> = names.iter().map(|(id, _)| *id).collect();
        assert_eq!(ids, [favorites, folder]);
        for (id, name) in names {
            session
                .api
                .post("/collections/rename")
                .json(&json!({
                    "collectionID": id,
                    "encryptedName": b64::encode(&name.encrypted_data),
                    "nameDecryptionNonce": b64::encode(name.nonce.as_bytes()),
                }))
                .send()
                .await?
                .error_for_code()
                .await?;
        }
        assert!(old_names(&session).await?.is_empty());

        for (id, expected) in [(favorites, "Favorites"), (folder, "Camera")] {
            let converted = collection(&session, id).await?;
            let sealed = seal_collection_key(
                &session,
                shareable(&converted, &converted.open_key(&session)?),
                &newer_session.recipient(),
            )?;
            share(&session, id, &newer.email, &sealed, "VIEWER").await?;
            let shared = collection(&newer_session, id).await?;
            assert!(shared.name.as_deref().is_none_or(str::is_empty));
            assert_eq!(
                shared.open_name_bytes(&shared.open_key(&newer_session)?)?,
                expected.as_bytes()
            );
        }
    }
    Ok(())
}

async fn plain_named(
    museum: &Museum,
    session: &Session,
    name: &str,
    kind: &str,
    has_path: bool,
    has_photo: bool,
) -> TestResult<i64> {
    let (id, key) = photos_fixture::create_album(session, name).await?;
    if has_photo {
        photos_fixture::upload_file(session, id, &key, PAYLOAD, "photo.jpg", None).await?;
    }
    let attributes = if has_path {
        let path = secretbox::encrypt(name.as_bytes(), &session.master_key);
        json!({
            "encryptedPath": b64::encode(&path.encrypted_data),
            "pathDecryptionNonce": b64::encode(path.nonce.as_bytes()),
        })
    } else {
        json!({})
    };
    museum.execute_sql(&format!(
        "UPDATE collections SET type = '{kind}', name = '{name}', encrypted_name = NULL, name_decryption_nonce = NULL, attributes = '{attributes}' WHERE collection_id = {id}"
    ))?;
    Ok(id)
}

async fn old_names(session: &Session) -> TestResult<Vec<(i64, secretbox::EncryptedBox)>> {
    let collections = client::diff(session, 0).await?.collections;
    let plain_named: Vec<_> = collections
        .iter()
        .filter(|c| c.owner.id == session.user_id && !c.is_deleted())
        .filter(|c| c.encrypted_name.as_deref().is_none_or(str::is_empty))
        .collect();
    let keys = plain_named
        .iter()
        .map(|c| c.open_key(session))
        .collect::<Result<Vec<_>, _>>()?;
    let plain_named: Vec<_> = plain_named
        .iter()
        .zip(&keys)
        .map(|(c, key)| {
            let attributes = &c.extra["attributes"];
            PlainNamedCollection {
                id: c.id,
                key,
                is_favorites: c.kind == "favorites",
                name: c.name.as_deref(),
                encrypted_path: attributes["encryptedPath"].as_str(),
                path_decryption_nonce: attributes["pathDecryptionNonce"].as_str(),
            }
        })
        .collect();
    Ok(encrypt_old_names(session, &plain_named))
}

fn shareable<'a>(collection: &'a client::Collection, key: &'a Key) -> ShareableCollection<'a> {
    ShareableCollection {
        id: collection.id,
        key,
        encrypted_name: collection.encrypted_name.as_deref(),
        name_decryption_nonce: collection.name_decryption_nonce.as_deref(),
    }
}

async fn share(
    session: &Session,
    collection_id: i64,
    email: &str,
    sealed: &pq::SealedCopies,
    role: &str,
) -> TestResult {
    session
        .api
        .post("/collections/share")
        .json(&json!({
            "collectionID": collection_id,
            "email": email,
            "encryptedKey": sealed.classical,
            "pqEncryptedKey": sealed.pq,
            "role": role
        }))
        .send()
        .await?
        .error_for_code()
        .await?;
    Ok(())
}

async fn collection(session: &Session, id: i64) -> TestResult<client::Collection> {
    Ok(client::diff(session, 0)
        .await?
        .collections
        .into_iter()
        .find(|c| c.id == id)
        .ok_or("missing collection")?)
}

async fn opens_from(session: &Session, id: i64, key: &Key, expected: [bool; 3]) -> TestResult {
    let view = collection(session, id).await?;
    assert_eq!(copies(&view), expected);
    assert_eq!(view.open_key(session)?, *key);
    Ok(())
}

fn copies(collection: &client::Collection) -> [bool; 3] {
    [
        &collection.encrypted_key,
        &collection.pq_encrypted_key,
        &collection.pq_wrapped_encrypted_key,
    ]
    .map(|copy| copy.as_deref().is_some_and(|copy| !copy.is_empty()))
}

async fn shares_carry_classical_and_pq_copies(museum: &Museum) -> TestResult {
    let endpoint = museum.endpoint();
    let owner = account_fixture::create_account(endpoint, "pq-owner").await?;
    let sharee = account_fixture::create_account(endpoint, "pq-sharee").await?;
    let session =
        |account: &account_fixture::TestAccount| account.session(endpoint, "ente-collections-e2e");
    let owner_session = session(&owner)?;
    let stored = |collection_id: i64| {
        museum.query_sql(&format!(
            "SELECT COALESCE(encrypted_key, ''), COALESCE(pq_encrypted_key, '') FROM collection_shares WHERE collection_id = {collection_id} AND to_user_id = {}",
            sharee.user_id
        ))
    };
    let both = |sealed: &pq::SealedCopies| {
        format!(
            "{}|{}",
            sealed.classical.as_deref().unwrap_or_default(),
            sealed.pq.as_deref().unwrap_or_default()
        )
    };

    let old_device = session(&sharee)?;
    let (first, second) = tokio::join!(request_pq_key(&old_device), request_pq_key(&old_device));
    let mut updated = sharee.clone();
    updated.key_attributes.pq_key_attributes = first?;
    assert_eq!(second?, updated.key_attributes.pq_key_attributes);
    let first_device = session(&updated)?;
    assert!(first_device.accepts_pq());

    let looked_up: Value = owner_session
        .api
        .get("/users/public-key")
        .query(&[("email", &sharee.email)])
        .send()
        .await?
        .error_for_code()
        .await?
        .json()
        .await?;
    let (public_key, pq_public_key) = (
        looked_up["publicKey"].as_str().ok_or("missing publicKey")?,
        looked_up["pqPublicKey"].as_str(),
    );
    let recipient = pq::Recipient::new(public_key, pq_public_key)?;
    assert_eq!(
        own_verification_id(&first_device)?,
        verification_id(public_key, pq_public_key)?
    );

    let (album_id, album_key) = photos_fixture::create_album(&owner_session, "Both").await?;
    let album = collection(&owner_session, album_id).await?;
    let sealed = seal_collection_key(&owner_session, shareable(&album, &album_key), &recipient)?;
    assert!(sealed.classical.is_some() && sealed.pq.is_some());
    share(&owner_session, album_id, &sharee.email, &sealed, "VIEWER").await?;
    assert_eq!(stored(album_id)?.trim(), both(&sealed));

    let updated_view = collection(&first_device, album_id).await?;
    assert_eq!(copies(&updated_view), [false, true, false]);
    assert_eq!(updated_view.open_key(&first_device)?, album_key);
    let old_view = collection(&old_device, album_id).await?;
    assert_eq!(copies(&old_view), [true, false, false]);
    assert_eq!(old_view.open_key(&old_device)?, album_key);
    let by_id: Value = first_device
        .api
        .get(&format!("/collections/{album_id}"))
        .query(first_device.pq_marker())
        .send()
        .await?
        .error_for_code()
        .await?
        .json()
        .await?;
    let by_id: client::Collection = serde_json::from_value(by_id["collection"].clone())?;
    assert_eq!(copies(&by_id), [false, true, false]);
    assert_eq!(by_id.open_key(&first_device)?, album_key);

    let resealed = seal_collection_key(&owner_session, shareable(&album, &album_key), &recipient)?;
    share(
        &owner_session,
        album_id,
        &sharee.email,
        &resealed,
        "COLLABORATOR",
    )
    .await?;
    assert_eq!(stored(album_id)?.trim(), both(&sealed));
    owner_session
        .api
        .post("/collections/unshare")
        .json(&json!({"collectionID": album_id, "email": sharee.email}))
        .send()
        .await?
        .error_for_code()
        .await?;
    share(&owner_session, album_id, &sharee.email, &resealed, "VIEWER").await?;
    assert_eq!(stored(album_id)?.trim(), both(&sealed));

    let (old_sender_id, old_sender_key) =
        photos_fixture::create_album(&owner_session, "From an old sender").await?;
    let classical = pq::SealedCopies {
        classical: Some(b64::encode(&sealed::seal(
            old_sender_key.as_bytes(),
            &old_device.secret_key.public_key(),
        )?)),
        pq: None,
    };
    share(
        &owner_session,
        old_sender_id,
        &sharee.email,
        &classical,
        "VIEWER",
    )
    .await?;
    let wrapped_view = collection(&first_device, old_sender_id).await?;
    assert_eq!(copies(&wrapped_view), [false, false, true]);
    assert_eq!(wrapped_view.open_key(&first_device)?, old_sender_key);

    let classical_sharee = account_fixture::create_account(endpoint, "pq-classical-sharee").await?;
    let classical_device = session(&classical_sharee)?;
    let keys: Value = owner_session
        .api
        .post("/users/public-keys")
        .json(&json!({"emails": [sharee.email, classical_sharee.email]}))
        .send()
        .await?
        .error_for_code()
        .await?
        .json()
        .await?;
    assert_eq!(keys["publicKeys"][0], looked_up["publicKey"]);
    assert_eq!(
        keys["pqPublicKeys"],
        json!([looked_up["pqPublicKey"], null])
    );
    let classical_key = keys["publicKeys"][1].as_str().ok_or("missing publicKey")?;
    let classical_recipient = pq::Recipient::new(classical_key, None)?;
    assert_eq!(
        own_verification_id(&classical_device)?,
        verification_id(classical_key, None)?
    );

    let (batch_id, batch_key) = photos_fixture::create_album(&owner_session, "Batch").await?;
    let batch = collection(&owner_session, batch_id).await?;
    let batch_sealed =
        seal_collection_key(&owner_session, shareable(&batch, &batch_key), &recipient)?;
    let batch_classical = seal_collection_key(
        &owner_session,
        shareable(&batch, &batch_key),
        &classical_recipient,
    )?;
    assert_eq!(batch_classical.pq, None);
    owner_session
        .api
        .post("/collections/share/batch")
        .json(&json!({"shares": [
            {
                "collectionID": batch_id,
                "email": sharee.email,
                "encryptedKey": batch_sealed.classical,
                "pqEncryptedKey": batch_sealed.pq,
                "role": "VIEWER"
            },
            {
                "collectionID": batch_id,
                "email": classical_sharee.email,
                "encryptedKey": batch_classical.classical,
                "pqEncryptedKey": batch_classical.pq,
                "role": "VIEWER"
            }
        ]}))
        .send()
        .await?
        .error_for_code()
        .await?;
    assert_eq!(stored(batch_id)?.trim(), both(&batch_sealed));
    opens_from(&first_device, batch_id, &batch_key, [false, true, false]).await?;
    opens_from(&old_device, batch_id, &batch_key, [true, false, false]).await?;
    opens_from(
        &classical_device,
        batch_id,
        &batch_key,
        [true, false, false],
    )
    .await?;

    let (bulk_id, bulk_key) = photos_fixture::create_album(&owner_session, "Bulk").await?;
    let bulk = collection(&owner_session, bulk_id).await?;
    let bulk_sealed = seal_collection_key(&owner_session, shareable(&bulk, &bulk_key), &recipient)?;
    let bulk_results: Value = owner_session
        .api
        .post("/collections/share/bulk")
        .json(&json!({
            "recipientUserID": sharee.user_id,
            "recipientEmail": sharee.email,
            "source": "manual",
            "collections": [{
                "collectionID": bulk_id,
                "encryptedKey": bulk_sealed.classical,
                "pqEncryptedKey": bulk_sealed.pq,
                "role": "VIEWER"
            }]
        }))
        .send()
        .await?
        .error_for_code()
        .await?
        .json()
        .await?;
    assert_eq!(bulk_results["results"][0]["status"], json!("shared"));
    assert_eq!(stored(bulk_id)?.trim(), both(&bulk_sealed));
    opens_from(&first_device, bulk_id, &bulk_key, [false, true, false]).await?;
    opens_from(&old_device, bulk_id, &bulk_key, [true, false, false]).await?;

    let (joined_id, joined_key) = photos_fixture::create_album(&owner_session, "Joined").await?;
    let link: Value = owner_session
        .api
        .post("/collections/share-url")
        .json(&json!({"collectionID": joined_id}))
        .send()
        .await?
        .error_for_code()
        .await?
        .json()
        .await?;
    let (_, access_token) = link["result"]["url"]
        .as_str()
        .and_then(|url| url.split_once("?t="))
        .ok_or("missing link access token")?;
    let joined_sealed = seal_collection_key_for_self(&first_device, joined_id, &joined_key)?;
    assert!(joined_sealed.classical.is_some() && joined_sealed.pq.is_some());
    first_device
        .api
        .post("/collections/join-link")
        .header("X-Auth-Access-Token", access_token)
        .json(&json!({
            "collectionID": joined_id,
            "encryptedKey": joined_sealed.classical,
            "pqEncryptedKey": joined_sealed.pq
        }))
        .send()
        .await?
        .error_for_code()
        .await?;
    assert_eq!(stored(joined_id)?.trim(), both(&joined_sealed));
    opens_from(&first_device, joined_id, &joined_key, [false, true, false]).await?;
    opens_from(&old_device, joined_id, &joined_key, [true, false, false]).await?;

    let old_device_cursor = client::diff(&old_device, 0).await?.cursor;
    let (march_id, march_key) = photos_fixture::create_album(&owner_session, "March").await?;
    let march = collection(&owner_session, march_id).await?;
    let pq_only = pq::SealedCopies {
        classical: None,
        ..seal_collection_key(&owner_session, shareable(&march, &march_key), &recipient)?
    };
    share(&owner_session, march_id, &sharee.email, &pq_only, "VIEWER").await?;
    assert_eq!(stored(march_id)?.trim(), both(&pq_only));
    assert_eq!(
        collection(&first_device, march_id)
            .await?
            .open_key(&first_device)?,
        march_key
    );
    assert!(matches!(
        client::diff(&old_device, old_device_cursor).await,
        Err(Error::Http(error)) if error.status_code() == Some(406)
    ));
    let old_device = session(&updated)?;
    let after_update = client::diff(&old_device, old_device_cursor).await?;
    let march_view = after_update
        .collections
        .iter()
        .find(|c| c.id == march_id)
        .ok_or("the album should arrive from the same cursor once the device updates")?;
    assert_eq!(march_view.open_key(&old_device)?, march_key);
    Ok(())
}

async fn new_albums_get_a_kek_copy(museum: &Museum) -> TestResult {
    let endpoint = museum.endpoint();
    let owner = account_fixture::create_account(endpoint, "kek-owner").await?;
    let session = owner.session(endpoint, "ente-collections-e2e")?;
    let key = Key::generate();
    let locked = lock_collection_key(&session, &key)?;
    let name = secretbox::encrypt(b"With a KEK copy", &key);
    let created: Value = session
        .api
        .post("/collections")
        .json(&json!({
            "encryptedKey": locked.encrypted_key,
            "keyDecryptionNonce": locked.key_decryption_nonce,
            "kekEncryptedKey": locked.kek_encrypted_key,
            "kekKeyDecryptionNonce": locked.kek_key_decryption_nonce,
            "encryptedName": b64::encode(&name.encrypted_data),
            "nameDecryptionNonce": b64::encode(name.nonce.as_bytes()),
            "type": "album",
            "attributes": {"version": 1}
        }))
        .send()
        .await?
        .error_for_code()
        .await?
        .json()
        .await?;
    let id = created["collection"]["id"]
        .as_i64()
        .ok_or("missing collection ID")?;
    assert_eq!(
        created["collection"]["kekEncryptedKey"],
        json!(locked.kek_encrypted_key)
    );

    museum.execute_sql(&format!(
        "UPDATE collections SET encrypted_key = k.recovery_key_encrypted_with_master_key, key_decryption_nonce = k.recovery_key_decryption_nonce FROM key_attributes k WHERE k.user_id = {} AND collection_id = {id}",
        owner.user_id
    ))?;
    let fetched = collection(&session, id).await?;
    assert_eq!(
        fetched.kek_encrypted_key.as_deref(),
        Some(locked.kek_encrypted_key.as_str())
    );
    assert_eq!(fetched.open_key(&session)?, key);

    museum.execute_sql(&format!(
        "UPDATE collections SET kek_encrypted_key = k.recovery_key_encrypted_with_master_key, kek_key_decryption_nonce = k.recovery_key_decryption_nonce FROM key_attributes k WHERE k.user_id = {} AND collection_id = {id}",
        owner.user_id
    ))?;
    assert!(collection(&session, id).await?.open_key(&session).is_err());
    Ok(())
}

async fn files_diff_equal_timestamp_boundaries(museum: &Museum) -> TestResult {
    let endpoint = museum.endpoint();
    let owner = account_fixture::create_account(endpoint, "collections-tie").await?;
    let session = owner.session(endpoint, "ente-collections-e2e")?;
    let (album_id, album_key) = photos_fixture::create_album(&session, "Boundary").await?;
    let (template_id, _) =
        photos_fixture::upload_file(&session, album_id, &album_key, PAYLOAD, "seed.jpg", None)
            .await?;

    museum.execute_sql(&format!(
        "UPDATE collection_files SET updation_time = 100 WHERE collection_id = {album_id} AND file_id = {template_id}"
    ))?;
    seed_file_copies(
        museum,
        album_id,
        template_id,
        owner.user_id,
        &[(200, 1000), (300, 1502)],
    )?;

    let mut split_pages = client::file_pages(&session, album_id, 100);
    let p1 = split_pages.next().await?.ok_or("expected split page 1")?;
    assert_eq!(p1.files.len(), 1000);
    assert_eq!(p1.cursor, 200);
    assert!(p1.has_more);
    assert!(p1.files.iter().all(|f| f.updation_time == 200));

    let p2 = split_pages.next().await?.ok_or("expected split page 2")?;
    assert_eq!(p2.files.len(), 1502);
    assert_eq!(p2.cursor, 300);
    assert!(!p2.has_more);
    assert!(p2.files.iter().all(|f| f.updation_time == 300));
    assert!(split_pages.next().await?.is_none());

    seed_file_copies(museum, album_id, template_id, owner.user_id, &[(400, 2501)])?;

    let mut oversize_pages = client::file_pages(&session, album_id, 300);
    let o1 = oversize_pages
        .next()
        .await?
        .ok_or("expected oversize page 1")?;
    assert_eq!(o1.files.len(), 2501);
    assert_eq!(o1.cursor, 400);
    assert!(o1.has_more);
    assert!(o1.files.iter().all(|f| f.updation_time == 400));

    let o2 = oversize_pages
        .next()
        .await?
        .ok_or("expected oversize terminal page")?;
    assert!(o2.files.is_empty());
    assert_eq!(o2.cursor, 400);
    assert!(!o2.has_more);
    assert!(oversize_pages.next().await?.is_none());
    Ok(())
}

fn seed_file_copies(
    museum: &Museum,
    album_id: i64,
    template_id: i64,
    owner_id: i64,
    batches: &[(i64, usize)],
) -> TestResult {
    let union = batches
        .iter()
        .map(|(ts, count)| format!("SELECT {ts}::bigint AS ts FROM generate_series(1, {count})"))
        .collect::<Vec<_>>()
        .join(" UNION ALL ");
    museum.execute_sql(&format!(
        "WITH tpl AS (
             SELECT f.owner_id, f.file_decryption_header, f.thumbnail_decryption_header,
                    f.metadata_decryption_header, f.encrypted_metadata, f.app,
                    cf.encrypted_key, cf.key_decryption_nonce
             FROM files f
             JOIN collection_files cf ON cf.file_id = f.file_id
             WHERE cf.collection_id = {album_id} AND cf.file_id = {template_id}
         ), ins AS (
             INSERT INTO files (
                 owner_id, file_decryption_header, thumbnail_decryption_header,
                 metadata_decryption_header, encrypted_metadata, updation_time, app
             )
             SELECT tpl.owner_id, tpl.file_decryption_header, tpl.thumbnail_decryption_header,
                    tpl.metadata_decryption_header, tpl.encrypted_metadata, batch.ts, tpl.app
             FROM tpl
             CROSS JOIN ({union}) batch
             RETURNING file_id, owner_id, updation_time
         )
         INSERT INTO collection_files (
             file_id, collection_id, c_owner_id, f_owner_id,
             encrypted_key, key_decryption_nonce, is_deleted, updation_time, created_at
         )
         SELECT ins.file_id, {album_id}, {owner_id}, ins.owner_id,
                tpl.encrypted_key, tpl.key_decryption_nonce, false, ins.updation_time, ins.updation_time
         FROM ins CROSS JOIN tpl;"
    ))
}
