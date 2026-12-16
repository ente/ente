use ente_core::b64;
use ente_core::crypto::{Key, Nonce, secretbox};
use ente_core::http;
use ente_space::{AccountSpaceCtx, Error, OpenAccountSpaceCtxInput};
use serde::Deserialize;

use super::{CLIENT_PACKAGE, USER_AGENT, auth::TestAccount};

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct SpaceBrowserSessionResponse {
    session_token: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct SpaceEntityKeyResponse {
    encrypted_key: String,
    header: String,
}

pub async fn open_ctx(endpoint: &str, account: &TestAccount) -> AccountSpaceCtx {
    AccountSpaceCtx::open(sign_in(endpoint, account).await).expect("space context should open")
}

pub async fn sign_in(endpoint: &str, account: &TestAccount) -> OpenAccountSpaceCtxInput {
    let space_root_key = ensure_space_root_key(endpoint, account).await;
    let session = http::Http::new()
        .expect("HTTP client")
        .post(&format!("{endpoint}/account/space/sessions"))
        .header("X-Auth-Token", &account.auth_token)
        .header("X-Client-Package", CLIENT_PACKAGE)
        .json(&serde_json::json!({ "sessionWrapKey": b64::encode(Key::generate().as_bytes()) }))
        .send()
        .await
        .expect("space session create request failed")
        .error_for_status()
        .expect("space session create should succeed")
        .json::<SpaceBrowserSessionResponse>()
        .await
        .expect("space session create response parse failed");

    OpenAccountSpaceCtxInput {
        base_url: endpoint.to_string(),
        space_session_token: Some(session.session_token),
        space_root_key,
        initial_owned_spaces: None,
        user_agent: Some(USER_AGENT.to_string()),
        client_package: Some(CLIENT_PACKAGE.to_string()),
        client_version: Some(USER_AGENT.to_string()),
    }
}

async fn ensure_space_root_key(endpoint: &str, account: &TestAccount) -> Vec<u8> {
    let candidate = Key::generate().as_bytes().to_vec();
    let master_key = Key::try_from_slice(&account.master_key).expect("valid account master key");
    let encrypted = secretbox::encrypt_combined(&candidate, &master_key);
    let (header, encrypted_key) = encrypted.split_at(Nonce::BYTES);

    let ensured = http::Http::new()
        .expect("HTTP client")
        .post(&format!("{endpoint}/user-entity/key/ensure"))
        .header("X-Auth-Token", &account.auth_token)
        .header("X-Client-Package", CLIENT_PACKAGE)
        .json(&serde_json::json!({
            "type": "space",
            "encryptedKey": b64::encode(encrypted_key),
            "header": b64::encode(header),
        }))
        .send()
        .await
        .expect("space entity key ensure request failed")
        .error_for_status()
        .expect("space entity key ensure should succeed")
        .json::<SpaceEntityKeyResponse>()
        .await
        .expect("space entity key ensure response parse failed");

    let mut combined = b64::decode(&ensured.header).expect("valid space entity key header");
    combined.extend_from_slice(
        &b64::decode(&ensured.encrypted_key).expect("valid space entity key body"),
    );
    secretbox::decrypt_combined(&combined, &master_key).expect("space root key should decrypt")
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

pub fn assert_invalid_input_contains<T>(result: Result<T, Error>, expected: &str) {
    match result {
        Err(Error::InvalidInput(message)) if message.contains(expected) => {}
        Err(error) => panic!("expected invalid input containing {expected:?}, got {error:?}"),
        Ok(_) => panic!("expected invalid input containing {expected:?}, got success"),
    }
}
