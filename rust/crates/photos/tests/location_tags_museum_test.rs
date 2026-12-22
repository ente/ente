#![cfg(test)]
#![cfg(feature = "museum")]

use ente_core::Session;
use ente_core::crypto::{Key, SecretKey};
use ente_core::http::{ApiConfig, Auth};
use ente_photos::location_tags::{LocationTag, create, decode, update};
use ente_test_support::{Museum, TestResult, account_fixture};
use ente_user_entity::{EntityType, delete, diff_all_live, get_or_create_key};

#[test]
fn location_tags_protocol_against_museum() -> TestResult {
    Museum::run(|museum| tokio::runtime::Runtime::new()?.block_on(run(museum)))
}

async fn run(museum: &Museum) -> TestResult {
    let endpoint = museum.endpoint();
    let owner = open_session(endpoint, "lt-owner").await?;
    let resolved = get_or_create_key(&owner, EntityType::Location, None).await?;
    let key = &resolved.key;

    let home = LocationTag {
        name: "Home".to_owned(),
        radius: 10.0,
        latitude: 37.7749,
        longitude: -122.4194,
    };
    let created = create(&owner, &home, key).await?;
    assert_eq!(created.user_id, owner.user_id);
    assert_eq!(list_tags(&owner, key).await?, [(created.id.clone(), home)]);

    let work = LocationTag {
        name: "Work".to_owned(),
        radius: 2.5,
        latitude: 37.7897,
        longitude: -122.3972,
    };
    let updated = update(&owner, &created.id, &work, key).await?;
    assert_eq!(updated.user_id, owner.user_id);
    assert!(updated.updated_at > created.updated_at);
    assert_eq!(list_tags(&owner, key).await?, [(updated.id.clone(), work)]);

    delete(&owner, &created.id).await?;
    assert!(list_tags(&owner, key).await?.is_empty());

    Ok(())
}

async fn list_tags(session: &Session, key: &Key) -> TestResult<Vec<(String, LocationTag)>> {
    let live = diff_all_live(session, EntityType::Location, key).await?;
    live.into_values()
        .map(|entity| Ok((entity.id, decode(&entity.data)?)))
        .collect()
}

async fn open_session(endpoint: &str, prefix: &str) -> TestResult<Session> {
    let account = account_fixture::create_account(endpoint, prefix).await?;
    Ok(Session::new(
        ApiConfig {
            origin: endpoint.into(),
            client_package: Some("io.ente.photos".into()),
            client_version: None,
            user_agent: Some("ente-location-tags-e2e".into()),
            auth: Some(Auth::User(account.auth_token.clone())),
        },
        account.user_id,
        Key::try_from_slice(&account.master_key)?,
        Key::try_from_slice(&account.recovery_key)?,
        SecretKey::try_from_slice(&account.secret_key)?,
        None,
    )?)
}
