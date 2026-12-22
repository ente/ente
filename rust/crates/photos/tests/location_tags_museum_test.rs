#![cfg(test)]
#![cfg(feature = "museum")]

use ente_core::Session;
use ente_core::crypto::{Key, SecretKey};
use ente_core::http::{ApiConfig, Auth};
use ente_photos::location_tags::{LocationTag, create, delete, list, update};
use ente_test_support::{Museum, TestResult, account_fixture};

#[test]
fn location_tags_protocol_against_museum() -> TestResult {
    Museum::run(|museum| tokio::runtime::Runtime::new()?.block_on(run(museum)))
}

async fn run(museum: &Museum) -> TestResult {
    let endpoint = museum.endpoint();
    let owner = open_session(endpoint, "lt-owner").await?;

    let home = LocationTag {
        name: "Home".to_owned(),
        radius: 10.0,
        latitude: 37.7749,
        longitude: -122.4194,
    };
    let created = create(&owner, &home, None).await?;
    let key = created
        .wrapped_key
        .ok_or("expected location wrapped key to be returned")?;

    let (listed, _) = list(&owner, Some(&key)).await?;
    assert_eq!(created.stored.user_id, owner.user_id);
    assert_eq!(listed, std::slice::from_ref(&created.stored));

    let work = LocationTag {
        name: "Work".to_owned(),
        radius: 2.5,
        latitude: 37.7897,
        longitude: -122.3972,
    };
    let updated = update(&owner, &created.stored.id, &work, Some(&key)).await?;
    assert_eq!(updated.stored.user_id, owner.user_id);
    assert_eq!(updated.stored.tag, work);
    assert!(updated.stored.updated_at > created.stored.updated_at);

    let (after_update, _) = list(&owner, Some(&key)).await?;
    assert_eq!(after_update, [updated.stored]);

    delete(&owner, &created.stored.id).await?;
    let (after_delete, _) = list(&owner, Some(&key)).await?;
    assert!(after_delete.is_empty());

    Ok(())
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
