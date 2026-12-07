use crate::{
    Attempt, Error, LEGACY_PIN_LENGTH, PIN_LENGTH, SecretMethod, V1_PARAMS, Verifier, create_secret,
};
use serde::{Deserialize, Serialize};

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum LockMethod {
    Device,
    Pin,
    Password,
}

impl From<SecretMethod> for LockMethod {
    fn from(method: SecretMethod) -> Self {
        match method {
            SecretMethod::Pin => Self::Pin,
            SecretMethod::Password => Self::Password,
        }
    }
}

pub struct LegacyLock {
    pub salt: Option<String>,
    pub pin_hash: Option<String>,
    pub password_hash: Option<String>,
    pub device_lock: bool,
    pub marked_locked: bool,
    pub auto_lock_ms: Option<i64>,
    pub attempts: Attempt,
}

impl LegacyLock {
    pub fn migrate(self, wall_now_ms: i64, boot_now_ms: i64) -> Option<(Config, Attempt)> {
        let mut config = Config::without_secret(self.device_lock, self.auto_lock_ms);
        let (method, hash) = match (self.password_hash, self.pin_hash) {
            (Some(password), pin) => {
                config.legacy_pin_hash = pin;
                (SecretMethod::Password, password)
            }
            (None, Some(pin)) => (SecretMethod::Pin, pin),
            (None, None) => {
                if self.marked_locked && !self.device_lock {
                    if self.salt.is_some() {
                        return None;
                    }
                    // The old device-lock switch removed the secret before setting its flag.
                    config.method = Some(LockMethod::Device);
                }
                return Some((config, Attempt::default()));
            }
        };
        config.set_verifier(method, hash, self.salt?);
        Verifier::try_from(&config).ok()?;
        Some((
            config,
            self.attempts.into_boot_clock(wall_now_ms, boot_now_ms),
        ))
    }
}

#[derive(Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Config {
    v: u8,
    auto_lock_ms: i64,
    #[serde(skip_serializing_if = "Option::is_none")]
    method: Option<LockMethod>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(crate) hash: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(crate) salt: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(crate) legacy_pin_hash: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(crate) mem_limit: Option<u64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(crate) ops_limit: Option<u32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pin_length: Option<u8>,
}

impl Config {
    pub fn without_secret(device_lock: bool, auto_lock_ms: Option<i64>) -> Self {
        Self {
            v: 1,
            method: device_lock.then_some(LockMethod::Device),
            auto_lock_ms: auto_lock_ms.unwrap_or(5000),
            hash: None,
            salt: None,
            legacy_pin_hash: None,
            mem_limit: None,
            ops_limit: None,
            pin_length: None,
        }
    }

    pub fn with_secret(
        method: SecretMethod,
        secret: &str,
        auto_lock_ms: i64,
    ) -> Result<Self, Error> {
        let is_pin = method == SecretMethod::Pin;
        if is_pin
            && (secret.len() != usize::from(PIN_LENGTH)
                || !secret.bytes().all(|b| b.is_ascii_digit()))
        {
            return Err(Error::InvalidPin);
        }
        let verifier = create_secret(secret)?;
        let mut config = Self::without_secret(false, Some(auto_lock_ms));
        config.set_verifier(method, verifier.hash, verifier.salt);
        if is_pin {
            config.pin_length = Some(PIN_LENGTH);
        }
        Ok(config)
    }

    fn set_verifier(&mut self, method: SecretMethod, hash: String, salt: String) {
        self.method = Some(method.into());
        self.hash = Some(hash);
        self.salt = Some(salt);
        self.mem_limit = Some(V1_PARAMS.mem_limit);
        self.ops_limit = Some(V1_PARAMS.ops_limit);
    }

    pub fn decode(encoded: &str) -> Result<Self, Error> {
        let config: Self = serde_json::from_str(encoded).map_err(|_| Error::InvalidRecord)?;
        if config.v != 1
            || config
                .pin_length
                .is_some_and(|length| !matches!(length, LEGACY_PIN_LENGTH | PIN_LENGTH))
        {
            return Err(Error::InvalidRecord);
        }
        if matches!(config.method, Some(LockMethod::Pin | LockMethod::Password)) {
            Verifier::try_from(&config)?;
        } else if config.hash.is_some() || config.legacy_pin_hash.is_some() || config.salt.is_some()
        {
            return Err(Error::InvalidRecord);
        }
        Ok(config)
    }

    pub fn encode(&self) -> Result<String, serde_json::Error> {
        serde_json::to_string(self)
    }

    pub fn method(&self) -> Option<LockMethod> {
        self.method
    }
    pub fn auto_lock_ms(&self) -> i64 {
        self.auto_lock_ms
    }
    pub fn has_legacy_pin(&self) -> bool {
        self.legacy_pin_hash.is_some()
    }
    pub fn pin_length(&self) -> Option<u8> {
        (self.method == Some(LockMethod::Pin)).then(|| self.pin_length.unwrap_or(LEGACY_PIN_LENGTH))
    }

    pub fn with_auto_lock(&self, auto_lock_ms: i64) -> Self {
        Self {
            auto_lock_ms,
            ..self.clone()
        }
    }

    pub fn verify(
        &self,
        secret: &str,
        legacy_photos: bool,
    ) -> Result<Option<VerifiedConfig>, Error> {
        let Some(verified) = Verifier::try_from(self)?.verify(secret, legacy_photos)? else {
            return Ok(None);
        };
        Ok(Some(VerifiedConfig {
            replacement: verified.replacement_hash.map(|hash| Self {
                method: Some(verified.method.into()),
                hash: Some(hash),
                legacy_pin_hash: None,
                ..self.clone()
            }),
        }))
    }
}

pub struct VerifiedConfig {
    pub replacement: Option<Config>,
}
