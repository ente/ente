use super::{Client, Error, Result};
use crate::{AuthenticatedAccount, auth};
use ente_core::{
    Session, b64,
    crypto::{Key, SecretKey},
    http::{ApiConfig, Auth},
    pq,
};
use serde::{Deserialize, Serialize};
use zeroize::{ZeroizeOnDrop, Zeroizing};

#[derive(Clone, Serialize, Deserialize, ZeroizeOnDrop)]
#[serde(deny_unknown_fields)]
pub(super) struct Credentials {
    pub server: String,
    pub user_id: i64,
    pub email: String,
    pub token: Vec<u8>,
    pub public_key: [u8; 32],
    master_key: Vec<u8>,
    recovery_key: Vec<u8>,
    secret_key: Vec<u8>,
    #[zeroize(skip)]
    pq_key_attributes: Option<pq::KeyAttributes>,
}

impl Credentials {
    pub fn new(server: String, email: String, mut account: AuthenticatedAccount) -> Result<Self> {
        let recovery_key = Zeroizing::new(account.recovery_key);
        let recovery_key =
            hex::decode(recovery_key.as_bytes()).map_err(|_| crate::Error::MalformedRecoveryKey)?;
        let public_key = account
            .secrets
            .public_key
            .as_slice()
            .try_into()
            .map_err(|_| crate::Error::InvalidKeyAttributes)?;
        if b64::encode(&account.secrets.public_key) != account.key_attributes.public_key {
            return Err(crate::Error::InvalidKeyAttributes.into());
        }
        let value = Self {
            public_key,
            server,
            user_id: account.user_id,
            email,
            token: std::mem::take(&mut account.secrets.token),
            master_key: std::mem::take(&mut account.secrets.master_key),
            recovery_key,
            secret_key: std::mem::take(&mut account.secrets.secret_key),
            pq_key_attributes: account.key_attributes.pq_key_attributes,
        };
        value
            .validate()
            .map_err(|_| crate::Error::InvalidKeyAttributes)?;
        Ok(value)
    }

    pub fn validate(&self) -> Result<()> {
        self.keys().map(drop)
    }

    fn keys(&self) -> Result<Keys> {
        if self.token.is_empty() {
            return Err(Error::DamagedLogin);
        }
        let master_key = Key::try_from_slice(&self.master_key).map_err(|_| Error::DamagedLogin)?;
        let pq_secret_key = self
            .pq_key_attributes
            .as_ref()
            .map(|attributes| attributes.unlock(&master_key))
            .transpose()
            .map_err(|_| Error::DamagedLogin)?;
        let secret =
            SecretKey::try_from_slice(&self.secret_key).map_err(|_| Error::DamagedLogin)?;
        if secret.public_key().as_bytes() != &self.public_key {
            return Err(Error::DamagedLogin);
        }
        Ok(Keys {
            master: master_key,
            recovery: Key::try_from_slice(&self.recovery_key).map_err(|_| Error::DamagedLogin)?,
            secret,
            pq: pq_secret_key,
        })
    }

    pub fn open(&self, client: &Client) -> Result<Session> {
        let keys = self.keys()?;
        Session::new(
            ApiConfig {
                origin: self.server.clone(),
                client_package: Some(client.package.clone()),
                client_version: Some(client.version.clone()),
                auth: Some(Auth::User(b64::encode_url_safe(&self.token))),
                user_agent: None,
            },
            self.user_id,
            keys.master,
            keys.recovery,
            keys.secret,
            keys.pq,
        )
        .map_err(|error| Error::Auth(error.into()))
    }
}

struct Keys {
    master: Key,
    recovery: Key,
    secret: SecretKey,
    pq: Option<ente_core::crypto::hpke::SecretKey>,
}

pub(super) fn recovery_words(session: &Session) -> Result<String> {
    Ok(auth::recovery_key_to_mnemonic(
        session.recovery_key.as_bytes(),
    )?)
}
