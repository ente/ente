use ente_core::Session;
use ente_core::crypto::{Key, SecretKey};
use ente_core::http::{self, ApiConfig, Auth};
use ente_space::{AccountSpaceCtx, Error, OpenAccountSpaceCtxInput};

use super::{CLIENT_PACKAGE, USER_AGENT, auth::TestAccount};

pub async fn open_ctx(endpoint: &str, account: &TestAccount) -> AccountSpaceCtx {
    AccountSpaceCtx::open(sign_in(endpoint, account).await).expect("space context should open")
}

pub async fn sign_in(endpoint: &str, account: &TestAccount) -> OpenAccountSpaceCtxInput {
    let credential = ente_space::sign_in(&session(endpoint, account))
        .await
        .expect("space sign-in should succeed");
    OpenAccountSpaceCtxInput {
        base_url: endpoint.to_string(),
        space_session_token: Some(credential.session_token.clone()),
        space_root_key: credential.root_key.as_bytes().to_vec(),
        initial_owned_spaces: None,
        user_agent: Some(USER_AGENT.to_string()),
        client_package: Some(CLIENT_PACKAGE.to_string()),
        client_version: Some(USER_AGENT.to_string()),
    }
}

// Sign-in reads only the account token and the master key, so the other keys are placeholders.
pub fn session(endpoint: &str, account: &TestAccount) -> Session {
    Session::new(
        ApiConfig {
            origin: endpoint.to_owned(),
            client_package: Some(CLIENT_PACKAGE.to_owned()),
            client_version: None,
            user_agent: Some(USER_AGENT.to_owned()),
            auth: Some(Auth::User(account.auth_token.clone())),
        },
        account.user_id,
        Key::try_from_slice(&account.master_key).expect("valid account master key"),
        Key::generate(),
        SecretKey::generate(),
        None,
    )
    .expect("account session should open")
}

pub fn profile_payload(display_name: &str, bio: &str) -> Vec<u8> {
    format!(r#"{{"displayName":"{display_name}","bio":"{bio}"}}"#).into_bytes()
}

pub fn assert_http_status<T>(result: Result<T, Error>, expected_status: u16) {
    match result {
        Err(Error::Http(http::Error::Http { status, .. })) if status == expected_status => {}
        Err(error) => panic!("expected HTTP {expected_status}, got {error:?}"),
        Ok(_) => panic!("expected HTTP {expected_status}, got success"),
    }
}
