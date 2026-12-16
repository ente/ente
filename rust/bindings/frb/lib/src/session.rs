use std::sync::Arc;

pub use ente_accounts::sessions::SessionKeyAttributes;
use ente_core::{
    Session as InnerSession,
    crypto::{Key, SecretVec},
    http::{ApiConfig, Auth},
};
use flutter_rust_bridge::frb;

use crate::accounts::types::PqKeyAttributes;

#[frb(non_opaque)]
pub enum SessionError {
    Other { message: String },
}

impl<E: std::error::Error> From<E> for SessionError {
    fn from(error: E) -> Self {
        Self::Other {
            message: ente_core::error::chain(&error),
        }
    }
}

#[frb(opaque)]
#[derive(Clone)]
pub struct Session(Arc<InnerSession>);

#[frb(mirror(SessionKeyAttributes))]
pub struct _SessionKeyAttributes {
    pub public_key: String,
    pub encrypted_secret_key: String,
    pub secret_key_decryption_nonce: String,
    pub recovery_key_encrypted_with_master_key: String,
    pub recovery_key_decryption_nonce: String,
    pub pq_key_attributes: Option<PqKeyAttributes>,
}

#[frb(non_opaque)]
pub struct OpenSessionInput {
    pub base_url: String,
    pub auth_token: String,
    pub user_id: i64,
    pub master_key: Vec<u8>,
    pub key_attributes: SessionKeyAttributes,
    pub user_agent: Option<String>,
    pub client_package: Option<String>,
    pub client_version: Option<String>,
}

#[frb(sync)]
pub fn open_session(input: OpenSessionInput) -> Result<Session, SessionError> {
    let OpenSessionInput {
        base_url,
        auth_token,
        user_id,
        master_key,
        key_attributes,
        user_agent,
        client_package,
        client_version,
    } = input;
    let session = ente_accounts::sessions::open(
        ApiConfig {
            origin: base_url,
            client_package,
            client_version,
            user_agent,
            auth: Some(Auth::User(auth_token)),
        },
        user_id,
        Key::try_from(SecretVec::new(master_key))?,
        &key_attributes,
    )?;
    Ok(Session(Arc::new(session)))
}

impl Session {
    #[frb(sync)]
    pub fn update_auth_token(&self, auth_token: String) {
        self.0.api.set_auth(Some(Auth::User(auth_token)));
    }
}

#[frb(sync)]
pub fn accepts_pq(session: &Session) -> bool {
    session.as_ref().accepts_pq()
}

impl AsRef<InnerSession> for Session {
    fn as_ref(&self) -> &InnerSession {
        &self.0
    }
}
