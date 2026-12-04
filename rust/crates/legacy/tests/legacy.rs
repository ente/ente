#![cfg(test)]
#![cfg(feature = "museum")]

mod support;

use ente_core::{
    b64,
    crypto::{self, kdf},
    http, pq,
};
use ente_legacy::{
    LegacyContactState, LegacyKitChallenge, LegacyKitRecoveryClient, LegacyKitRecoveryStatus,
    LegacyPublicKeys, LegacyRecoveryStatus,
};
use ente_test_support::{Museum, TestResult};
use serde::Serialize;
use serde_json::json;
use uuid::Uuid;

use support::{auth, legacy};

const CLIENT_PACKAGE: &str = "io.ente.photos";

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct LegacyKitChallengeRequest {
    #[serde(rename = "kitID")]
    kit_id: String,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct LegacyKitOpenRecoveryRequest {
    #[serde(rename = "kitID")]
    kit_id: String,
    challenge: String,
    used_part_indexes: Option<Vec<u8>>,
    email: Option<String>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct CreateLegacyKitRequest {
    id: String,
    variant: i32,
    notice_period_in_hours: i32,
    encrypted_recovery_blob: String,
    auth_public_key: String,
    encrypted_owner_blob: String,
}

#[test]
fn legacy() -> TestResult {
    Museum::run(|museum| tokio::runtime::Runtime::new()?.block_on(run(museum)))
}

async fn run(museum: &Museum) -> TestResult {
    let endpoint = museum.endpoint();
    let mut pair = legacy::create_accepted_pair(endpoint, 14).await;
    ensure_totp_enabled(endpoint, &pair.owner).await;
    run_legacy_reject_stage(&pair).await;
    run_legacy_stop_stage(&pair).await;
    run_legacy_reinvite_stage(&mut pair).await;
    run_legacy_reset_stage(endpoint, &mut pair).await;
    run_legacy_new_phone_stage(endpoint, false).await;
    run_legacy_new_phone_stage(endpoint, true).await;

    let owner = auth::create_fixture_account(endpoint, "legacy-kit-owner").await?;
    ensure_totp_enabled(endpoint, &owner).await;
    run_legacy_kit_stage(museum, &owner).await;

    Ok(())
}

async fn ensure_totp_enabled(endpoint: &str, owner: &auth::TestAccount) {
    if auth::fetch_two_factor_status(endpoint, owner)
        .await
        .expect("two-factor status fetch before recovery failed")
    {
        return;
    }
    let _secret = auth::enable_totp(endpoint, owner).await;
    assert!(
        auth::fetch_two_factor_status(endpoint, owner)
            .await
            .expect("two-factor status fetch after enable failed")
    );
}

async fn run_legacy_reject_stage(pair: &legacy::LegacyPair) {
    ente_legacy::start_recovery(
        &pair.trusted_session,
        pair.owner.user_id,
        pair.trusted.user_id,
    )
    .await
    .unwrap();

    assert!(matches!(
        ente_legacy::update_recovery_notice(&pair.owner_session, pair.trusted.user_id, 1).await,
        Err(ente_legacy::Error::ActiveRecoverySession)
    ));

    let owner_info = ente_legacy::info(&pair.owner_session).await.unwrap();
    let recovery =
        legacy::owner_recovery_session(&owner_info, pair.owner.user_id, pair.trusted.user_id)
            .expect("owner recovery session missing");
    assert_eq!(recovery.status, LegacyRecoveryStatus::Waiting);

    ente_legacy::reject_recovery(
        &pair.owner_session,
        &recovery.id,
        pair.owner.user_id,
        pair.trusted.user_id,
    )
    .await
    .unwrap();

    let owner_info = ente_legacy::info(&pair.owner_session).await.unwrap();
    let trusted_info = ente_legacy::info(&pair.trusted_session).await.unwrap();
    assert!(
        legacy::owner_recovery_session(&owner_info, pair.owner.user_id, pair.trusted.user_id)
            .is_none()
    );
    assert!(
        legacy::trusted_recovery_session(&trusted_info, pair.owner.user_id, pair.trusted.user_id)
            .is_none()
    );

    let owner_contact =
        legacy::owner_contact(&owner_info, pair.owner.user_id, pair.trusted.user_id)
            .expect("legacy contact should stay accepted after rejection");
    assert_eq!(owner_contact.state, LegacyContactState::Accepted);
}

async fn run_legacy_stop_stage(pair: &legacy::LegacyPair) {
    ente_legacy::start_recovery(
        &pair.trusted_session,
        pair.owner.user_id,
        pair.trusted.user_id,
    )
    .await
    .unwrap();

    let trusted_info = ente_legacy::info(&pair.trusted_session).await.unwrap();
    let recovery =
        legacy::trusted_recovery_session(&trusted_info, pair.owner.user_id, pair.trusted.user_id)
            .expect("trusted recovery session missing");
    assert_eq!(recovery.status, LegacyRecoveryStatus::Waiting);

    ente_legacy::stop_recovery(
        &pair.trusted_session,
        &recovery.id,
        pair.owner.user_id,
        pair.trusted.user_id,
    )
    .await
    .unwrap();

    let owner_info = ente_legacy::info(&pair.owner_session).await.unwrap();
    let trusted_info = ente_legacy::info(&pair.trusted_session).await.unwrap();
    assert!(
        legacy::owner_recovery_session(&owner_info, pair.owner.user_id, pair.trusted.user_id)
            .is_none()
    );
    assert!(
        legacy::trusted_recovery_session(&trusted_info, pair.owner.user_id, pair.trusted.user_id)
            .is_none()
    );
}

async fn run_legacy_reinvite_stage(pair: &mut legacy::LegacyPair) {
    ente_legacy::update_contact(
        &pair.owner_session,
        pair.owner.user_id,
        pair.trusted.user_id,
        LegacyContactState::Revoked,
    )
    .await
    .unwrap();

    let owner_info = ente_legacy::info(&pair.owner_session).await.unwrap();
    let trusted_info = ente_legacy::info(&pair.trusted_session).await.unwrap();
    assert!(legacy::owner_contact(&owner_info, pair.owner.user_id, pair.trusted.user_id).is_none());
    assert!(
        legacy::trusted_contact(&trusted_info, pair.owner.user_id, pair.trusted.user_id).is_none()
    );

    // The directory still lists the original key. Recovery must use the key supplied at Add.
    pair.trusted_session.secret_key = ente_core::crypto::SecretKey::generate();
    let recipient_key =
        ente_core::b64::encode(pair.trusted_session.secret_key.public_key().as_bytes());
    ente_legacy::add_contact(
        &pair.owner_session,
        &pair.trusted.email,
        &LegacyPublicKeys {
            public_key: recipient_key,
            pq_public_key: None,
        },
        Some(14),
    )
    .await
    .unwrap();
    ente_legacy::update_contact(
        &pair.trusted_session,
        pair.owner.user_id,
        pair.trusted.user_id,
        LegacyContactState::Accepted,
    )
    .await
    .unwrap();

    let owner_info = ente_legacy::info(&pair.owner_session).await.unwrap();
    let trusted_info = ente_legacy::info(&pair.trusted_session).await.unwrap();
    let owner_contact =
        legacy::owner_contact(&owner_info, pair.owner.user_id, pair.trusted.user_id)
            .expect("reinvited contact missing from owner view");
    let trusted_contact =
        legacy::trusted_contact(&trusted_info, pair.owner.user_id, pair.trusted.user_id)
            .expect("reinvited contact missing from trusted view");
    assert_eq!(owner_contact.state, LegacyContactState::Accepted);
    assert_eq!(trusted_contact.state, LegacyContactState::Accepted);
}

async fn run_legacy_reset_stage(endpoint: &str, pair: &mut legacy::LegacyPair) {
    assert!(
        auth::fetch_two_factor_status(endpoint, &pair.owner)
            .await
            .expect("two-factor status before recovery fetch failed")
    );

    ente_legacy::start_recovery(
        &pair.trusted_session,
        pair.owner.user_id,
        pair.trusted.user_id,
    )
    .await
    .unwrap();

    let owner_info = ente_legacy::info(&pair.owner_session).await.unwrap();
    let recovery =
        legacy::owner_recovery_session(&owner_info, pair.owner.user_id, pair.trusted.user_id)
            .expect("owner recovery session missing");
    assert_eq!(recovery.status, LegacyRecoveryStatus::Waiting);

    ente_legacy::approve_recovery(
        &pair.owner_session,
        &recovery.id,
        pair.owner.user_id,
        pair.trusted.user_id,
    )
    .await
    .unwrap();

    let owner_info = ente_legacy::info(&pair.owner_session).await.unwrap();
    let recovery =
        legacy::owner_recovery_session(&owner_info, pair.owner.user_id, pair.trusted.user_id)
            .expect("approved recovery session missing");
    assert_eq!(recovery.status, LegacyRecoveryStatus::Ready);

    let previous_password = pair.owner.password.clone();
    let new_password = support::unique_password("LegacyRecovered");
    ente_legacy::change_password(
        &pair.trusted_session,
        &recovery.id,
        pair.owner.user_id,
        &new_password,
    )
    .await
    .unwrap();

    match auth::login_without_totp(endpoint, &pair.owner.email, &previous_password).await {
        Err(ente_accounts::Error::IncorrectPassword) => {}
        other => panic!("expected old password login to fail, got {other:?}"),
    }

    let recovered_login = auth::login_without_totp(endpoint, &pair.owner.email, &new_password)
        .await
        .expect("new password login should succeed after recovery");
    assert_eq!(recovered_login.user_id, pair.owner.user_id);
    assert_eq!(recovered_login.secrets.master_key, pair.owner.master_key);

    let recovered_owner = auth::test_account_from_authenticated(
        pair.owner.email.clone(),
        new_password,
        recovered_login,
    );
    assert!(
        !auth::fetch_two_factor_status(endpoint, &recovered_owner)
            .await
            .expect("two-factor status after recovery fetch failed")
    );

    let recovered_owner_session = legacy::open_session(endpoint, &recovered_owner);
    let owner_info = ente_legacy::info(&recovered_owner_session).await.unwrap();
    let trusted_info = ente_legacy::info(&pair.trusted_session).await.unwrap();
    assert!(
        legacy::owner_recovery_session(&owner_info, pair.owner.user_id, pair.trusted.user_id)
            .is_none()
    );
    assert!(
        legacy::trusted_recovery_session(&trusted_info, pair.owner.user_id, pair.trusted.user_id)
            .is_none()
    );

    let owner_contact =
        legacy::owner_contact(&owner_info, pair.owner.user_id, pair.trusted.user_id)
            .expect("legacy contact should remain configured after recovery");
    assert_eq!(owner_contact.state, LegacyContactState::Accepted);

    pair.owner = recovered_owner;
    pair.owner_session = recovered_owner_session;
}

async fn run_legacy_new_phone_stage(endpoint: &str, added_with_pq_key: bool) {
    let owner = auth::create_account_strict(endpoint, "legacy-pq-owner", "LegacyPqOwner").await;
    let trusted = auth::create_fixture_account(endpoint, "legacy-pq-trusted")
        .await
        .unwrap();
    let owner_session = legacy::open_session(endpoint, &owner);
    let old_phone = legacy::open_session(endpoint, &trusted);
    if added_with_pq_key {
        ente_accounts::pq::request_pq_key(&old_phone)
            .await
            .unwrap()
            .expect("Museum should store the PQ key");
    }
    let keys = ente_legacy::public_keys(&owner_session, &trusted.email)
        .await
        .unwrap()
        .expect("contact should have keys");
    assert_eq!(keys.pq_public_key.is_some(), added_with_pq_key);
    ente_legacy::add_contact(&owner_session, &trusted.email, &keys, Some(14))
        .await
        .unwrap();
    ente_legacy::update_contact(
        &old_phone,
        owner.user_id,
        trusted.user_id,
        LegacyContactState::Accepted,
    )
    .await
    .unwrap();

    let new_phone = legacy::open_session(endpoint, &trusted);
    ente_accounts::pq::request_pq_key(&new_phone)
        .await
        .unwrap()
        .expect("Museum should return the PQ key");
    ente_legacy::start_recovery(&new_phone, owner.user_id, trusted.user_id)
        .await
        .unwrap();
    let owner_info = ente_legacy::info(&owner_session).await.unwrap();
    let recovery = legacy::owner_recovery_session(&owner_info, owner.user_id, trusted.user_id)
        .expect("owner recovery session missing");
    ente_legacy::approve_recovery(&owner_session, &recovery.id, owner.user_id, trusted.user_id)
        .await
        .unwrap();

    let recovery_info = |session: &ente_core::Session| {
        session
            .api
            .get(&format!(
                "/emergency-contacts/recovery-info/{}",
                recovery.id
            ))
            .query(session.pq_marker())
    };
    let served: serde_json::Value = recovery_info(&new_phone)
        .send()
        .await
        .unwrap()
        .error_for_status()
        .unwrap()
        .json()
        .await
        .unwrap();
    let (served_field, other_field) = if added_with_pq_key {
        ("pqEncryptedKey", "pqWrappedEncryptedKey")
    } else {
        ("pqWrappedEncryptedKey", "pqEncryptedKey")
    };
    assert!(served[served_field].is_string());
    assert!(served[other_field].is_null());
    assert!(served["encryptedKey"].is_null());
    let served: serde_json::Value = recovery_info(&legacy::open_session(endpoint, &trusted))
        .send()
        .await
        .unwrap()
        .error_for_status()
        .unwrap()
        .json()
        .await
        .unwrap();
    assert!(served["encryptedKey"].is_string());
    assert!(served["pqEncryptedKey"].is_null());

    let new_password = support::unique_password("LegacyNewPhone");
    ente_legacy::change_password(&new_phone, &recovery.id, owner.user_id, &new_password)
        .await
        .unwrap();
    let recovered_login = auth::login_without_totp(endpoint, &owner.email, &new_password)
        .await
        .expect("new password login should succeed after recovery from a new phone");
    assert_eq!(recovered_login.secrets.master_key, owner.master_key);
}

async fn run_legacy_kit_stage(museum: &Museum, owner: &auth::TestAccount) {
    let endpoint = museum.endpoint();
    let session = legacy::open_session(endpoint, owner);
    let recovery_client = LegacyKitRecoveryClient::new(endpoint).expect("legacy kit client");
    let public_client = http::Http::new().expect("HTTP client");
    let missing_notice_period = public_client
        .post(&format!("{endpoint}/legacy-kits"))
        .header("X-Auth-Token", &owner.auth_token)
        .header("X-Client-Package", CLIENT_PACKAGE)
        .json(&json!({
            "id": Uuid::new_v4().to_string(),
            "variant": 1,
            "encryptedRecoveryBlob": "AA==",
            "authPublicKey": "not-a-valid-public-key",
            "encryptedOwnerBlob": "AA=="
        }))
        .send()
        .await
        .expect("legacy kit missing notice period request failed");
    assert_eq!(missing_notice_period.status(), 400);

    let invalid_create = public_client
        .post(&format!("{endpoint}/legacy-kits"))
        .header("X-Auth-Token", &owner.auth_token)
        .header("X-Client-Package", CLIENT_PACKAGE)
        .json(&CreateLegacyKitRequest {
            id: Uuid::new_v4().to_string(),
            variant: 1,
            notice_period_in_hours: 24,
            encrypted_recovery_blob: "AA==".into(),
            auth_public_key: "not-a-valid-public-key".into(),
            encrypted_owner_blob: "AA==".into(),
        })
        .send()
        .await
        .expect("legacy kit invalid create request failed");
    assert_eq!(invalid_create.status(), 400);

    let waiting_kit =
        ente_legacy::create_kit(&session, ["North".into(), "East".into(), "West".into()], 24)
            .await
            .expect("waiting legacy kit create failed");
    assert_eq!(waiting_kit.kit.notice_period_in_hours, 24);
    assert_eq!(waiting_kit.kit.metadata.parts.len(), 3);
    assert_eq!(waiting_kit.shares.len(), 3);

    let listed = ente_legacy::kits(&session)
        .await
        .expect("legacy kit list failed");
    let listed_waiting_kit = listed
        .iter()
        .find(|kit| kit.id == waiting_kit.kit.id)
        .expect("created waiting legacy kit missing from list");
    assert_eq!(listed_waiting_kit.metadata.parts.len(), 3);
    assert_eq!(listed_waiting_kit.metadata.parts[0].name, "North");

    let downloaded_shares = ente_legacy::download_kit_shares(&session, &waiting_kit.kit.id)
        .await
        .expect("legacy kit share download failed");
    assert_eq!(downloaded_shares.len(), 3);
    assert_eq!(downloaded_shares[0].kit_id, waiting_kit.kit.id);
    assert_eq!(
        downloaded_shares[1].checksum,
        waiting_kit.shares[1].checksum
    );

    let unmarked_challenge = public_client
        .post(&format!("{endpoint}/legacy-kits/recovery/challenge"))
        .json(&LegacyKitChallengeRequest {
            kit_id: waiting_kit.kit.id.clone(),
        })
        .send()
        .await
        .expect("legacy kit challenge request without the marker failed");
    assert_eq!(unmarked_challenge.status(), 406);

    let invalid_challenge: LegacyKitChallenge = public_client
        .post(&format!("{endpoint}/legacy-kits/recovery/challenge"))
        .query(pq::MARKER)
        .json(&LegacyKitChallengeRequest {
            kit_id: waiting_kit.kit.id.clone(),
        })
        .send()
        .await
        .expect("legacy kit challenge request failed")
        .error_for_status()
        .expect("legacy kit challenge should succeed")
        .json()
        .await
        .expect("legacy kit challenge response decode failed");
    let invalid_open = public_client
        .post(&format!("{endpoint}/legacy-kits/recovery/open"))
        .json(&LegacyKitOpenRecoveryRequest {
            kit_id: waiting_kit.kit.id.clone(),
            challenge: invalid_challenge
                .pq_encrypted_challenge
                .expect("a new legacy kit's challenge should be PQ sealed"),
            used_part_indexes: None,
            email: Some("bad-beneficiary@example.org".into()),
        })
        .send()
        .await
        .expect("legacy kit invalid recovery open request failed");
    assert_eq!(invalid_open.status(), 400);

    let listed_after_invalid_open = ente_legacy::kits(&session)
        .await
        .expect("legacy kit list after invalid challenge failed");
    let listed_waiting_after_invalid_open = listed_after_invalid_open
        .iter()
        .find(|kit| kit.id == waiting_kit.kit.id)
        .expect("waiting legacy kit missing after invalid challenge");
    assert!(
        listed_waiting_after_invalid_open
            .active_recovery_session
            .is_none(),
        "invalid challenge must not create a recovery session"
    );

    let first_waiting_challenge: LegacyKitChallenge = public_client
        .post(&format!("{endpoint}/legacy-kits/recovery/challenge"))
        .query(pq::MARKER)
        .json(&LegacyKitChallengeRequest {
            kit_id: waiting_kit.kit.id.clone(),
        })
        .send()
        .await
        .expect("first waiting legacy kit challenge request failed")
        .error_for_status()
        .expect("first waiting challenge should succeed")
        .json()
        .await
        .expect("first waiting challenge response decode failed");

    let second_waiting_challenge: LegacyKitChallenge = public_client
        .post(&format!("{endpoint}/legacy-kits/recovery/challenge"))
        .query(pq::MARKER)
        .json(&LegacyKitChallengeRequest {
            kit_id: waiting_kit.kit.id.clone(),
        })
        .send()
        .await
        .expect("second waiting legacy kit challenge request failed")
        .error_for_status()
        .expect("second waiting challenge should succeed")
        .json()
        .await
        .expect("second waiting challenge response decode failed");

    let waiting_handle = recovery_client
        .open_from_challenge(
            &downloaded_shares[0..2],
            &first_waiting_challenge,
            Some("beneficiary@example.org"),
        )
        .await
        .expect("legacy kit waiting recovery open failed");
    assert_eq!(
        waiting_handle.session().status,
        LegacyKitRecoveryStatus::Waiting
    );
    assert!(matches!(
        ente_legacy::update_kit_recovery_notice(&session, &waiting_kit.kit.id, 168).await,
        Err(ente_legacy::Error::ActiveRecoverySession)
    ));
    assert!(
        waiting_handle.session().wait_till > 0,
        "legacy kit waitTill should be remaining wait duration"
    );
    assert!(
        waiting_handle.session().wait_till <= 24 * 60 * 60 * 1_000_000,
        "legacy kit waitTill should not be an epoch timestamp"
    );

    let resumed_waiting_handle = recovery_client
        .open_from_challenge(&downloaded_shares[1..3], &second_waiting_challenge, None)
        .await
        .expect("legacy kit resumed recovery open failed");
    assert_eq!(
        resumed_waiting_handle.session().id,
        waiting_handle.session().id
    );
    assert_eq!(
        resumed_waiting_handle.session().status,
        LegacyKitRecoveryStatus::Waiting
    );
    let original_waiting_session = waiting_handle
        .refresh_session()
        .await
        .expect("original legacy kit session fetch after resume failed");
    assert_eq!(
        original_waiting_session.status,
        LegacyKitRecoveryStatus::Waiting
    );
    let resumed_session = resumed_waiting_handle
        .refresh_session()
        .await
        .expect("resumed legacy kit session fetch failed");
    assert_eq!(resumed_session.status, LegacyKitRecoveryStatus::Waiting);
    let owner_recovery_session = ente_legacy::kit_recovery_session(&session, &waiting_kit.kit.id)
        .await
        .expect("owner legacy kit recovery session fetch failed");
    let owner_active_session = owner_recovery_session
        .session
        .as_ref()
        .expect("owner recovery session should be present while waiting");
    assert_eq!(owner_active_session.id, waiting_handle.session().id);
    assert_eq!(owner_recovery_session.initiators.len(), 2);
    assert_eq!(
        owner_recovery_session.initiators[0].used_part_indexes,
        vec![1, 2]
    );
    assert_eq!(
        owner_recovery_session.initiators[1].used_part_indexes,
        vec![2, 3]
    );
    assert!(
        owner_recovery_session
            .initiators
            .iter()
            .all(|initiator| !initiator.ip.is_empty())
    );
    assert!(
        owner_recovery_session
            .initiators
            .iter()
            .all(|initiator| !initiator.user_agent.is_empty())
    );

    ente_legacy::block_kit_recovery(&session, &waiting_kit.kit.id)
        .await
        .expect("legacy kit block failed");
    let blocked_session = resumed_waiting_handle
        .refresh_session()
        .await
        .expect("legacy kit blocked session fetch failed");
    assert_eq!(blocked_session.status, LegacyKitRecoveryStatus::Blocked);
    let blocked_original_session = waiting_handle
        .refresh_session()
        .await
        .expect("legacy kit blocked session fetch for original browser failed");
    assert_eq!(
        blocked_original_session.status,
        LegacyKitRecoveryStatus::Blocked
    );
    let blocked_owner_recovery_session =
        ente_legacy::kit_recovery_session(&session, &waiting_kit.kit.id)
            .await
            .expect("owner legacy kit recovery session fetch after block failed");
    assert!(blocked_owner_recovery_session.session.is_none());
    assert!(blocked_owner_recovery_session.initiators.is_empty());

    ente_legacy::delete_kit(&session, &waiting_kit.kit.id)
        .await
        .expect("legacy kit delete failed");
    let listed_after_delete = ente_legacy::kits(&session)
        .await
        .expect("legacy kit list after delete failed");
    assert!(
        listed_after_delete
            .iter()
            .all(|kit| kit.id != waiting_kit.kit.id)
    );
    let Err(inactive_error) = recovery_client
        .open_from_shares(&waiting_kit.shares[0..2], None)
        .await
    else {
        panic!("deleted legacy kit recovery unexpectedly opened")
    };
    assert!(matches!(
        inactive_error,
        ente_legacy::Error::LegacyKitInactive
    ));

    let old_kit =
        ente_legacy::create_kit(&session, ["One".into(), "Two".into(), "Three".into()], 0)
            .await
            .expect("legacy kit create failed");
    let old_secret = LegacyKitRecoveryClient::reconstruct_secret(&old_kit.shares[0..2])
        .expect("legacy kit secret reconstruct failed");
    let old_auth_seed = kdf::derive_subkey(
        &crypto::Key::try_from_slice(&old_secret).expect("legacy kit secret should be a key"),
        32,
        2,
        b"lgkauth1",
    )
    .expect("legacy kit classical auth key derive failed");
    let old_auth_key = crypto::SecretKey::from_seed(&old_auth_seed)
        .expect("legacy kit classical auth key derive failed")
        .public_key();
    museum
        .execute_sql(&format!(
            "UPDATE legacy_kit SET auth_public_key = '{}', pq_auth_public_key = NULL WHERE id = '{}'",
            b64::encode(old_auth_key.as_bytes()),
            old_kit.kit.id
        ))
        .expect("legacy kit row rewrite to its pre-PQ form failed");
    let old_handle = recovery_client
        .open_from_shares(&old_kit.shares[0..2], None)
        .await
        .expect("recovery open with a legacy kit made before PQ failed");
    assert_eq!(old_handle.session().status, LegacyKitRecoveryStatus::Ready);

    let immediate_kit = ente_legacy::create_kit(
        &session,
        ["Alpha".into(), "Bravo".into(), "Charlie".into()],
        0,
    )
    .await
    .expect("immediate legacy kit create failed");
    let ready_handle = recovery_client
        .open_from_shares(&immediate_kit.shares[0..2], Some("beneficiary@example.org"))
        .await
        .expect("immediate legacy kit recovery open failed");
    assert_eq!(
        ready_handle.session().status,
        LegacyKitRecoveryStatus::Ready
    );

    let bundle = ready_handle
        .recovery_bundle()
        .await
        .expect("legacy kit recovery bundle fetch failed");
    assert!(
        !bundle.recovery_key.is_empty(),
        "legacy kit recovery key should be returned once ready"
    );

    let previous_password = owner.password.clone();
    let recovery_password = support::unique_password("LegacyKitRecovered");
    ready_handle
        .change_password(&recovery_password)
        .await
        .expect("legacy kit password reset failed");

    match auth::login_without_totp(endpoint, &owner.email, &previous_password).await {
        Err(ente_accounts::Error::IncorrectPassword) => {}
        other => panic!("expected old legacy kit password login to fail, got {other:?}"),
    }

    let recovered_login = auth::login_without_totp(endpoint, &owner.email, &recovery_password)
        .await
        .expect("new password login should succeed after legacy kit recovery");
    assert_eq!(recovered_login.user_id, owner.user_id);
    assert_eq!(recovered_login.secrets.master_key, owner.master_key);

    let recovered_owner = auth::test_account_from_authenticated(
        owner.email.clone(),
        recovery_password,
        recovered_login,
    );
    assert!(
        !auth::fetch_two_factor_status(endpoint, &recovered_owner)
            .await
            .expect("two-factor status after legacy kit recovery fetch failed")
    );
}
