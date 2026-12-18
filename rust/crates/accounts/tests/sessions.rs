#![cfg(test)]
#![cfg(feature = "museum")]

use ente_accounts::{AccountsClient, AccountsClientConfig, Error, login, sessions};
use ente_core::{
    b64,
    crypto::Key,
    http::{ApiConfig, Auth},
};
use ente_test_support::{Museum, TestResult, account_fixture::create_account};

const SECOND_DEVICE: &str = "ente-sessions-second-device";

#[test]
fn sessions() -> TestResult {
    Museum::run_async(|endpoint| async move {
        let account = create_account(&endpoint, "sessions").await?;
        let first = account.session(&endpoint, "ente-tests")?;

        let listed = sessions::list(&first).await?;
        assert_eq!(listed.len(), 1);
        assert!(listed[0].is_current);
        assert!(listed[0].id.starts_with("th:"), "{}", listed[0].id);
        assert!(listed[0].created_at > 0);
        assert!(listed[0].last_used_at >= listed[0].created_at);
        let first_id = listed[0].id.clone();

        let client = AccountsClient::new(
            AccountsClientConfig::new("io.ente.photos")
                .with_origin(endpoint.clone())
                .with_user_agent(SECOND_DEVICE),
        )?;
        let attributes = client.get_srp_attributes(&account.email).await?;
        let (response, kek) = client
            .login_with_srp(&account.password, &attributes)
            .await?;
        let login = login::unlock(&response, &kek)?;
        let second = sessions::open(
            ApiConfig {
                client_package: Some("io.ente.photos".into()),
                user_agent: Some(SECOND_DEVICE.into()),
                auth: Some(Auth::User(b64::encode_url_safe(&login.secrets.token))),
                ..ApiConfig::new(endpoint)
            },
            login.user_id,
            Key::try_from_slice(&login.secrets.master_key)?,
            &login.key_attributes.try_into()?,
        )?;
        assert!(second.recovery_key.as_bytes() == account.recovery_key.as_slice());
        assert!(second.secret_key.as_bytes() == account.secret_key.as_slice());

        let listed = sessions::list(&first).await?;
        assert_eq!(listed.len(), 2);
        let other = listed.iter().find(|s| s.id != first_id).unwrap();
        assert!(listed.iter().find(|s| s.id == first_id).unwrap().is_current);
        assert!(!other.is_current);
        assert_eq!(other.user_agent, SECOND_DEVICE);
        assert!(!other.pretty_user_agent.is_empty());
        let second_id = other.id.clone();
        let seen_by_second = sessions::list(&second).await?;
        assert!(
            seen_by_second
                .iter()
                .all(|s| s.is_current == (s.id == second_id))
        );

        assert_eq!(status(sessions::revoke(&first, &first_id).await), Some(400));
        assert_eq!(sessions::list(&first).await?.len(), 2);

        sessions::revoke(&first, &second_id).await?;
        assert_eq!(status(sessions::list(&second).await), Some(401));
        let listed = sessions::list(&first).await?;
        assert_eq!(listed.len(), 1);
        assert_eq!(listed[0].id, first_id);

        sessions::revoke(&first, &second_id).await?;
        sessions::revoke(&first, &format!("th:{}", "A".repeat(43))).await?;
        assert_eq!(
            status(sessions::revoke(&first, "th:not-a-hash").await),
            Some(400)
        );
        assert_eq!(sessions::list(&first).await?.len(), 1);
        Ok(())
    })
}

fn status<T>(result: ente_accounts::Result<T>) -> Option<u16> {
    match result {
        Err(Error::Http(error)) => error.status_code(),
        Err(error) => panic!("unexpected error: {error}"),
        Ok(_) => None,
    }
}
