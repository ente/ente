use super::{Checkpoint, Credentials, Error, LoginStore, Result, Storage};
use ente_core::{
    crypto::{Key, blob, kdf},
    urls::normalize_api_origin,
};
use serde::{Deserialize, Serialize};
use std::collections::HashSet;
use uuid::Uuid;
use zeroize::Zeroizing;

const SCHEMA_VERSION: u32 = 1;

fn vault_key(installation_key: &Key) -> Key {
    kdf::hkdf_sha256(installation_key, "ente.accounts.vault.v1")
}

#[derive(Clone)]
pub struct SavedLogin {
    pub id: Uuid,
    pub server: String,
    pub user_id: i64,
    pub email: String,
    pub paused: bool,
}

#[derive(Clone)]
pub struct PendingSignup {
    pub id: Uuid,
    pub email: String,
    pub server: String,
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Login {
    pub id: Uuid,
    pub credential_id: Uuid,
    pub paused: bool,
    pub credentials: Credentials,
}

impl Login {
    pub fn ensure_active(&self) -> Result<()> {
        if self.paused {
            return Err(Error::Auth(crate::Error::SessionInvalid));
        }
        Ok(())
    }
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Vault {
    schema_version: u32,
    pub logins: Vec<Login>,
    pub selected: Option<Uuid>,
    pub signup: Option<Checkpoint>,
    #[serde(skip)]
    installation_key: Option<Key>,
}

impl Vault {
    pub fn load(storage: &dyn Storage) -> Result<Self> {
        let Some(bytes) = storage.read_vault()? else {
            return Ok(Self {
                schema_version: SCHEMA_VERSION,
                logins: Vec::new(),
                selected: None,
                signup: None,
                installation_key: None,
            });
        };
        let raw_key = Zeroizing::new(storage.read_key()?.ok_or(Error::Corrupt)?);
        let installation_key = Key::try_from_slice(&raw_key).map_err(|_| Error::Corrupt)?;
        let plaintext = Zeroizing::new(
            blob::decrypt_combined(&bytes, &vault_key(&installation_key))
                .map_err(|_| Error::Corrupt)?,
        );
        let mut vault: Self = serde_json::from_slice(&plaintext).map_err(|_| Error::Corrupt)?;
        vault.validate()?;
        vault.installation_key = Some(installation_key);
        Ok(vault)
    }

    fn validate(&self) -> Result<()> {
        if self.schema_version != SCHEMA_VERSION {
            return Err(Error::Corrupt);
        }
        let mut ids = HashSet::new();
        let mut accounts = HashSet::new();
        for login in &self.logins {
            let c = &login.credentials;
            if !ids.insert(login.id)
                || !ids.insert(login.credential_id)
                || !accounts.insert((&c.server, c.user_id))
                || normalize_api_origin(&c.server).as_ref() != Some(&c.server)
            {
                return Err(Error::Corrupt);
            }
        }
        if self.selected.is_some_and(|id| self.login(id).is_err()) {
            return Err(Error::Corrupt);
        }
        if let Some(s) = &self.signup
            && (!ids.insert(s.id) || normalize_api_origin(&s.server).as_ref() != Some(&s.server))
        {
            return Err(Error::Corrupt);
        }
        Ok(())
    }

    pub fn login(&self, id: Uuid) -> Result<&Login> {
        self.logins
            .iter()
            .find(|l| l.id == id)
            .ok_or(Error::Invalid)
    }

    pub fn current(&self, id: Uuid, revision: Uuid) -> Result<&Login> {
        self.logins
            .iter()
            .find(|l| l.id == id && l.credential_id == revision)
            .ok_or(Error::Cancelled)
    }

    pub fn account(&self, server: &str, user_id: i64) -> Option<&Login> {
        self.logins
            .iter()
            .find(|l| l.credentials.server == server && l.credentials.user_id == user_id)
    }

    pub fn commit(&mut self, storage: &dyn Storage) -> Result<()> {
        let plaintext = Zeroizing::new(serde_json::to_vec(self).map_err(|_| Error::Storage)?);
        let installation_key = match &self.installation_key {
            Some(key) => key,
            None => {
                // Keychain items may survive a reinstall. Start fresh when the file is absent.
                let installation_key = Key::generate();
                storage.write_key(installation_key.as_bytes())?;
                let saved = Zeroizing::new(storage.read_key()?.ok_or(Error::Storage)?);
                if Key::try_from_slice(&saved).map_err(|_| Error::Storage)? != installation_key {
                    return Err(Error::Storage);
                }
                self.installation_key.insert(installation_key)
            }
        };
        let bytes = blob::encrypt_combined(&plaintext, &vault_key(installation_key))
            .map_err(|_| Error::Storage)?;
        storage.write_vault(&bytes)
    }
}

impl LoginStore {
    // Gives other data of this installation, such as the Space store, a key of its own without
    // another Keychain item. That data is lost together with the saved logins. The prefix keeps any
    // label apart from the vault's own key.
    pub fn derived_key(&self, label: &str) -> Result<Key> {
        self.access(|vault, _| {
            let key = vault.installation_key.as_ref().ok_or(Error::Invalid)?;
            let info = format!("ente.accounts.derived.v1:{label}");
            Ok(kdf::hkdf_sha256(key, &info))
        })
    }
}
