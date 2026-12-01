mod attempts;
pub use attempts::{Attempt, AttemptStatus};

use ente_core::{
    b64,
    crypto::{Key, Salt, argon},
};
use serde::Deserialize;

const V1_PARAMS: argon::Params = argon::Params {
    mem_limit: 64 << 20,
    ops_limit: 4,
};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum SecretMethod {
    Pin,
    Password,
}

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error("Invalid or unsupported app lock verifier")]
    InvalidRecord,
    #[error("App lock key derivation failed")]
    Derivation(#[from] ente_core::crypto::Error),
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct StoredVerifier {
    v: u8,
    method: SecretMethod,
    salt: String,
    hash: String,
    legacy_pin_hash: Option<String>,
    mem_limit: u64,
    ops_limit: u32,
}

pub struct Verifier {
    method: SecretMethod,
    salt: Salt,
    hash: Key,
    legacy_pin_hash: Option<Key>,
}

impl Verifier {
    pub fn from_config(config: &str) -> Result<Self, Error> {
        let record: StoredVerifier =
            serde_json::from_str(config).map_err(|_| Error::InvalidRecord)?;
        if record.v != 1
            || record.mem_limit != V1_PARAMS.mem_limit
            || record.ops_limit != V1_PARAMS.ops_limit
            || (record.legacy_pin_hash.is_some() && record.method != SecretMethod::Password)
        {
            return Err(Error::InvalidRecord);
        }
        let decode_hash = |encoded: &str| {
            let bytes = b64::decode(encoded).map_err(|_| Error::InvalidRecord)?;
            Key::try_from_slice(&bytes).map_err(|_| Error::InvalidRecord)
        };
        let salt = b64::decode(&record.salt).map_err(|_| Error::InvalidRecord)?;
        Ok(Self {
            method: record.method,
            salt: Salt::try_from_slice(&salt).map_err(|_| Error::InvalidRecord)?,
            hash: decode_hash(&record.hash)?,
            legacy_pin_hash: record
                .legacy_pin_hash
                .as_deref()
                .map(decode_hash)
                .transpose()?,
        })
    }

    pub fn verify(
        &self,
        secret: &str,
        legacy_photos: bool,
    ) -> Result<Option<VerifiedSecret>, Error> {
        let current = argon::derive_key(secret, &self.salt, V1_PARAMS)?;
        let mut method = self.match_hash(&current);
        if method.is_none() && legacy_photos {
            let legacy = argon::derive_key(secret, &self.salt, argon::Params::INTERACTIVE)?;
            method = self.match_hash(&legacy);
        }
        Ok(method.map(|method| VerifiedSecret {
            method,
            replacement_hash: (current != self.hash || self.legacy_pin_hash.is_some())
                .then(|| b64::encode(current.as_bytes())),
        }))
    }

    fn match_hash(&self, derived: &Key) -> Option<SecretMethod> {
        if derived == &self.hash {
            return Some(self.method);
        }
        (self.legacy_pin_hash.as_ref() == Some(derived)).then_some(SecretMethod::Pin)
    }
}

pub struct VerifiedSecret {
    pub method: SecretMethod,
    pub replacement_hash: Option<String>,
}

pub struct SecretHash {
    pub salt: String,
    pub hash: String,
    pub mem_limit: u32,
    pub ops_limit: u32,
}

pub fn create_secret(secret: &str) -> Result<SecretHash, Error> {
    let salt = Salt::generate();
    let key = argon::derive_key(secret, &salt, V1_PARAMS)?;
    Ok(SecretHash {
        salt: b64::encode(salt.as_bytes()),
        hash: b64::encode(key.as_bytes()),
        mem_limit: V1_PARAMS.mem_limit as u32,
        ops_limit: V1_PARAMS.ops_limit,
    })
}
