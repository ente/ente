#![cfg(test)]
#![cfg(feature = "museum")]

use ente_core::Session;
use ente_core::crypto::{Key, SecretKey};
use ente_core::http::{ApiConfig, Auth};
use ente_test_support::{Museum, TestResult, account_fixture};
use ente_user_entity::{EntityType, Error, create, delete, diff, get_or_create_key, update};

#[test]
fn user_entity_protocol_against_museum() -> TestResult {
    Museum::run(|museum| tokio::runtime::Runtime::new()?.block_on(run(museum)))
}

async fn run(museum: &Museum) -> TestResult {
    let endpoint = museum.endpoint();
    let owner = open_session(endpoint, "ue-owner").await?;
    let recipient = open_session(endpoint, "ue-recipient").await?;

    let first = get_or_create_key(&owner, EntityType::Location, None).await?;
    let cached = get_or_create_key(&owner, EntityType::Location, Some(&first.wrapped)).await?;
    assert_eq!(first.key.as_bytes(), cached.key.as_bytes());
    let ensured = get_or_create_key(&owner, EntityType::Location, None).await?;
    assert_eq!(ensured.wrapped, first.wrapped);
    assert_eq!(ensured.key.as_bytes(), first.key.as_bytes());

    let location_json = r#"{"aPlace":"Home"}"#;
    let saved_loc = create(
        &owner,
        EntityType::Location,
        None,
        location_json,
        Some(&first.wrapped),
    )
    .await?;
    assert!(saved_loc.wrapped_key.is_none());
    assert_eq!(saved_loc.entity.user_id, owner.user_id);
    assert_eq!(saved_loc.entity.data, location_json);

    let loc_page = diff(&owner, EntityType::Location, 0, None).await?;
    assert_eq!(loc_page.updated, std::slice::from_ref(&saved_loc.entity));
    assert!(loc_page.deleted.is_empty());
    assert_eq!(loc_page.wrapped_key, Some(first.wrapped.clone()));

    let share_id = format!("ls_{}_{}", owner.user_id, recipient.user_id);
    let share_v1 = format!(r#"{{"version":1,"recipientUserID":{}}}"#, recipient.user_id);
    let saved_share = create(
        &owner,
        EntityType::LibraryShare,
        Some(&share_id),
        &share_v1,
        None,
    )
    .await?;
    let share_key = saved_share
        .wrapped_key
        .ok_or("expected library_share wrapped key to be returned")?;

    let share_v2 = format!(
        r#"{{"version":1,"recipientUserID":{},"enabled":true}}"#,
        recipient.user_id
    );
    let conflict = update(
        &owner,
        EntityType::LibraryShare,
        &share_id,
        &share_v2,
        Some(saved_share.entity.updated_at - 1),
        Some(&share_key),
    )
    .await;
    assert!(matches!(conflict, Err(Error::Conflict)));

    let updated_share = update(
        &owner,
        EntityType::LibraryShare,
        &share_id,
        &share_v2,
        Some(saved_share.entity.updated_at),
        Some(&share_key),
    )
    .await?;
    assert!(updated_share.entity.updated_at > saved_share.entity.updated_at);

    let share_page = diff(&owner, EntityType::LibraryShare, 0, Some(&share_key)).await?;
    assert_eq!(share_page.updated, [updated_share.entity]);
    assert!(share_page.wrapped_key.is_none());

    delete(&owner, &saved_loc.entity.id).await?;
    let after_delete = diff(&owner, EntityType::Location, loc_page.cursor, None).await?;
    assert!(after_delete.updated.is_empty());
    assert_eq!(after_delete.deleted, [saved_loc.entity.id]);
    assert!(after_delete.wrapped_key.is_none());

    Ok(())
}

async fn open_session(endpoint: &str, prefix: &str) -> TestResult<Session> {
    let account = account_fixture::create_account(endpoint, prefix).await?;
    Ok(Session::new(
        ApiConfig {
            origin: endpoint.into(),
            client_package: Some("io.ente.photos".into()),
            client_version: None,
            user_agent: Some("ente-user-entity-e2e".into()),
            auth: Some(Auth::User(account.auth_token.clone())),
        },
        account.user_id,
        Key::try_from_slice(&account.master_key)?,
        Key::try_from_slice(&account.recovery_key)?,
        SecretKey::try_from_slice(&account.secret_key)?,
        None,
    )?)
}
