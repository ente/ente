#![cfg(test)]
#![cfg(feature = "museum")]

use std::collections::BTreeSet;

use ente_core::Session;
use ente_core::crypto::{Key, SecretKey};
use ente_core::http::{ApiConfig, Auth};
use ente_photos::library_sharing::{Config, Role, list, write};
use ente_test_support::{Museum, TestResult, account_fixture};

#[test]
fn library_sharing_protocol_against_museum() -> TestResult {
    Museum::run(|museum| tokio::runtime::Runtime::new()?.block_on(run(museum)))
}

async fn run(museum: &Museum) -> TestResult {
    let endpoint = museum.endpoint();
    let owner = open_session(endpoint, "ls-owner").await?;
    let recipient = open_session(endpoint, "ls-recipient").await?;

    let base = Config {
        recipient_user_id: recipient.user_id,
        enabled: false,
        default_role: Role::Viewer,
        added_automatically: BTreeSet::new(),
        unshared_before: BTreeSet::from([1]),
        hidden: BTreeSet::new(),
    };

    let created = write(&owner, &base, None, None).await?;
    let key = created
        .wrapped_key
        .ok_or("expected library_share wrapped key")?;

    let (listed, _) = list(&owner, Some(&key)).await?;
    assert_eq!(listed, std::slice::from_ref(&created.stored));

    // Concurrent remote update advances updatedAt on server.
    let remote = Config {
        enabled: true,
        default_role: Role::Admin,
        added_automatically: BTreeSet::from([4]),
        unshared_before: BTreeSet::from([1, 2]),
        ..base.clone()
    };
    let remote_saved = write(&owner, &remote, Some(&created.stored), Some(&key)).await?;
    assert!(remote_saved.stored.updated_at > created.stored.updated_at);

    // Stale write hits 409, pulls remote, 3-way merges, and saves.
    let desired = Config {
        unshared_before: BTreeSet::new(),
        hidden: BTreeSet::from([3]),
        ..base.clone()
    };
    let merged = write(&owner, &desired, Some(&created.stored), Some(&key)).await?;
    assert!(merged.stored.updated_at > remote_saved.stored.updated_at);
    assert_eq!(
        merged.stored.config,
        Config {
            recipient_user_id: recipient.user_id,
            enabled: true,
            default_role: Role::Admin,
            added_automatically: BTreeSet::from([4]),
            unshared_before: BTreeSet::from([2]),
            hidden: BTreeSet::from([3]),
        }
    );

    let (after_merge, _) = list(&owner, Some(&key)).await?;
    assert_eq!(after_merge, std::slice::from_ref(&merged.stored));

    // Deleting remotely removes it from list; creating again restores the row via createOrRestoreDeleted.
    ente_user_entity::delete(&owner, &merged.stored.id).await?;
    let (after_delete, _) = list(&owner, Some(&key)).await?;
    assert!(after_delete.is_empty());

    let restored = write(&owner, &merged.stored.config, None, Some(&key)).await?;
    assert_eq!(restored.stored.config, merged.stored.config);

    let (after_restore, _) = list(&owner, Some(&key)).await?;
    assert_eq!(after_restore, [restored.stored]);

    Ok(())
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
