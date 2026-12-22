#![cfg(test)]
#![cfg(feature = "museum")]

use std::collections::BTreeSet;

use ente_core::Session;
use ente_core::crypto::{Key, SecretKey};
use ente_core::http::{ApiConfig, Auth};
use ente_photos::library_sharing::{Config, Role, decode, write};
use ente_test_support::{Museum, TestResult, account_fixture};
use ente_user_entity::{EntityType, diff_all_live, get_or_create_key};

#[test]
fn library_sharing_protocol_against_museum() -> TestResult {
    Museum::run(|museum| tokio::runtime::Runtime::new()?.block_on(run(museum)))
}

async fn run(museum: &Museum) -> TestResult {
    let endpoint = museum.endpoint();
    let owner = open_session(endpoint, "ls-owner").await?;
    let recipient = open_session(endpoint, "ls-recipient").await?;
    let resolved = get_or_create_key(&owner, EntityType::LibraryShare, None).await?;
    let key = &resolved.key;

    let base = Config {
        recipient_user_id: recipient.user_id,
        enabled: false,
        default_role: Role::Viewer,
        added_automatically: BTreeSet::new(),
        unshared_before: BTreeSet::from([1]),
        hidden: BTreeSet::new(),
    };

    let created = write(&owner, &base, None, key).await?;
    let listed = list_configs(&owner, key).await?;
    assert_eq!(
        listed,
        [(created.entity.id.clone(), created.config.clone())]
    );

    // Concurrent remote update advances updatedAt on server.
    let remote = Config {
        enabled: true,
        default_role: Role::Admin,
        added_automatically: BTreeSet::from([4]),
        unshared_before: BTreeSet::from([1, 2]),
        ..base.clone()
    };
    let remote_saved = write(
        &owner,
        &remote,
        Some((&created.config, created.entity.updated_at)),
        key,
    )
    .await?;
    assert!(remote_saved.entity.updated_at > created.entity.updated_at);

    // Stale write hits 409, pulls remote, 3-way merges, and saves.
    let desired = Config {
        unshared_before: BTreeSet::new(),
        hidden: BTreeSet::from([3]),
        ..base.clone()
    };
    let merged = write(
        &owner,
        &desired,
        Some((&created.config, created.entity.updated_at)),
        key,
    )
    .await?;
    assert!(merged.entity.updated_at > remote_saved.entity.updated_at);
    assert_eq!(
        merged.config,
        Config {
            recipient_user_id: recipient.user_id,
            enabled: true,
            default_role: Role::Admin,
            added_automatically: BTreeSet::from([4]),
            unshared_before: BTreeSet::from([2]),
            hidden: BTreeSet::from([3]),
        }
    );

    let after_merge = list_configs(&owner, key).await?;
    assert_eq!(
        after_merge,
        [(merged.entity.id.clone(), merged.config.clone())]
    );

    // Deleting remotely removes it from list; creating again restores the row via createOrRestoreDeleted.
    ente_user_entity::delete(&owner, &merged.entity.id).await?;
    assert!(list_configs(&owner, key).await?.is_empty());

    let restored = write(&owner, &merged.config, None, key).await?;
    assert_eq!(restored.config, merged.config);
    assert_eq!(
        list_configs(&owner, key).await?,
        [(restored.entity.id, restored.config)]
    );

    Ok(())
}

async fn list_configs(session: &Session, key: &Key) -> TestResult<Vec<(String, Config)>> {
    let live = diff_all_live(session, EntityType::LibraryShare, key).await?;
    live.into_values()
        .map(|entity| {
            Ok((
                entity.id.clone(),
                decode(session.user_id, &entity.id, entity.user_id, &entity.data)?,
            ))
        })
        .collect()
}

async fn open_session(endpoint: &str, prefix: &str) -> TestResult<Session> {
    let account = account_fixture::create_account(endpoint, prefix).await?;
    Ok(Session::new(
        ApiConfig {
            origin: endpoint.into(),
            client_package: Some("io.ente.photos".into()),
            client_version: None,
            user_agent: Some("ente-library-sharing-e2e".into()),
            auth: Some(Auth::User(account.auth_token.clone())),
        },
        account.user_id,
        Key::try_from_slice(&account.master_key)?,
        Key::try_from_slice(&account.recovery_key)?,
        SecretKey::try_from_slice(&account.secret_key)?,
        None,
    )?)
}
