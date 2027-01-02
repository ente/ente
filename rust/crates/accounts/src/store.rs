mod authentication;
mod credentials;
mod session;
mod vault;

use crate::{AccountsClient, AccountsClientConfig, DEFAULT_API_ORIGIN};
use authentication::{Checkpoint, Target};
use credentials::Credentials;
use ente_core::{b64, urls::normalize_api_origin};
use std::collections::{HashMap, HashSet};
use std::sync::{Arc, Mutex};
use uuid::Uuid;
use vault::{Login, Vault};
pub use vault::{PendingSignup, SavedLogin};

pub use authentication::{Authentication, AuthenticationStep, Request};
pub use session::{OpenedSession, Reader};

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error(transparent)]
    Auth(#[from] crate::Error),
    #[error("Invalid account operation")]
    Invalid,
    #[error("The saved login belongs to a different account")]
    IdentityMismatch,
    #[error("Account operation cancelled")]
    Cancelled,
    #[error("Storage unavailable")]
    Storage,
    #[error("Storage locked")]
    Locked,
    #[error("Invalid saved account")]
    DamagedLogin,
    #[error("Invalid account vault")]
    Corrupt,
}

pub type Result<T> = std::result::Result<T, Error>;

pub trait Storage: Send + Sync {
    fn read_vault(&self) -> Result<Option<Vec<u8>>>;
    fn write_vault(&self, bytes: &[u8]) -> Result<()>;
    fn read_key(&self) -> Result<Option<Vec<u8>>>;
    fn write_key(&self, bytes: &[u8]) -> Result<()>;
}

pub struct Client {
    pub package: String,
    pub version: String,
}

impl Client {
    fn api(&self, server: &str) -> Result<AccountsClient> {
        Ok(AccountsClient::new(
            AccountsClientConfig::new(&self.package)
                .with_origin(server)
                .with_client_version(&self.version),
        )?)
    }
}

fn endpoint(server: Option<&str>) -> Result<String> {
    normalize_api_origin(server.unwrap_or(DEFAULT_API_ORIGIN)).ok_or(Error::Invalid)
}

pub struct Snapshot {
    pub logins: Vec<SavedLogin>,
    pub signup: Option<PendingSignup>,
    pub selected: Option<Uuid>,
}

pub struct Revocation(AccountsClient);

impl Revocation {
    pub async fn revoke(&self) -> Result<()> {
        Ok(self.0.logout().await?)
    }
}

#[derive(Default)]
struct Writer {
    attempt: Option<Uuid>,
    pending_pauses: HashSet<Uuid>,
    active: HashMap<Uuid, Arc<Mutex<bool>>>,
}

impl Writer {
    fn retire(&mut self, revision: Uuid, save: impl FnOnce() -> Result<()>) -> Result<()> {
        if let Some(active) = self.active.get(&revision) {
            let mut active = active.lock().map_err(|_| Error::Invalid)?;
            save()?;
            *active = false;
        } else {
            return save();
        }
        self.active.remove(&revision);
        Ok(())
    }
}

pub struct LoginStore {
    client: Client,
    passkey_redirect: String,
    storage: Box<dyn Storage>,
    writer: Mutex<Writer>,
}

impl LoginStore {
    pub fn new(client: Client, passkey_redirect: String, storage: Box<dyn Storage>) -> Arc<Self> {
        Arc::new(Self {
            client,
            passkey_redirect,
            storage,
            writer: Mutex::default(),
        })
    }

    fn access<T>(&self, f: impl FnOnce(&mut Vault, &mut Writer) -> Result<T>) -> Result<T> {
        let mut writer = self.writer.lock().map_err(|_| Error::Invalid)?;
        let storage = self.storage.as_ref();
        let mut vault = Vault::load(storage)?;
        if !writer.pending_pauses.is_empty() {
            let mut changed = false;
            for login in &mut vault.logins {
                if !login.paused && writer.pending_pauses.contains(&login.credential_id) {
                    login.paused = true;
                    changed = true;
                }
            }
            if !changed || vault.commit(storage).is_ok() {
                writer.pending_pauses.clear();
            }
        }
        f(&mut vault, &mut writer)
    }

    pub fn snapshot(&self) -> Result<Snapshot> {
        self.access(|vault, _| {
            Ok(Snapshot {
                logins: vault
                    .logins
                    .iter()
                    .map(|login| SavedLogin {
                        id: login.id,
                        server: login.credentials.server.clone(),
                        user_id: login.credentials.user_id,
                        email: login.credentials.email.clone(),
                        paused: login.paused,
                    })
                    .collect(),
                signup: vault.signup.as_ref().map(|s| PendingSignup {
                    id: s.id,
                    email: s.signup.email.clone(),
                    server: s.server.clone(),
                }),
                selected: vault.selected,
            })
        })
    }

    pub fn select(&self, id: Uuid) -> Result<()> {
        self.access(|vault, writer| {
            let login = vault.login(id)?;
            login.ensure_active()?;
            login.credentials.validate()?;
            if vault.selected != Some(id) {
                vault.selected = Some(id);
                vault.commit(self.storage.as_ref())?;
            }
            writer.attempt = None;
            Ok(())
        })
    }

    fn revocation(
        &self,
        vault: &Vault,
        server: &str,
        user_id: i64,
        token: &[u8],
    ) -> Option<Revocation> {
        if let Some(login) = vault.account(server, user_id)
            && login.credentials.token == token
        {
            return None;
        }
        if let Some(pending) = &vault.signup
            && pending.server == server
            && pending.signup.user_id == user_id
            && pending.signup.token() == token
        {
            return None;
        }
        let api = self.client.api(server).ok()?;
        api.set_auth_token(Some(b64::encode_url_safe(token)));
        Some(Revocation(api))
    }

    pub fn logout(&self, id: Uuid) -> Result<Option<Revocation>> {
        self.access(|vault, writer| {
            let storage = self.storage.as_ref();
            let revocation = if let Some(s) = vault.signup.take_if(|s| s.id == id) {
                vault.commit(storage)?;
                self.revocation(vault, &s.server, s.signup.user_id, s.signup.token())
            } else {
                let pos = vault
                    .logins
                    .iter()
                    .position(|l| l.id == id)
                    .ok_or(Error::Invalid)?;
                let old = vault.logins.remove(pos);
                if vault.selected == Some(id) {
                    vault.selected = None;
                }
                writer.retire(old.credential_id, || vault.commit(storage))?;
                let c = old.credentials;
                self.revocation(vault, &c.server, c.user_id, &c.token)
            };
            writer.attempt = None;
            Ok(revocation)
        })
    }

    fn publish(
        &self,
        vault: &mut Vault,
        writer: &mut Writer,
        value: &Credentials,
        target: Target,
    ) -> Result<Vec<Revocation>> {
        let existing = vault.account(&value.server, value.user_id);
        if existing.is_some_and(|l| l.credentials.public_key != value.public_key)
            || matches!(target, Target::Login { id, .. } if existing.map(|l| l.id) != Some(id))
        {
            return Err(Error::IdentityMismatch);
        }
        let id = existing.map_or_else(Uuid::new_v4, |l| l.id);
        let signup = vault.signup.take_if(|s| s.matches(value));
        if signup.is_none() && target.is_signup() {
            return Err(Error::IdentityMismatch);
        }
        let login = Login {
            id,
            credential_id: Uuid::new_v4(),
            paused: false,
            credentials: value.clone(),
        };
        let old = if let Some(previous) = vault.logins.iter_mut().find(|l| l.id == id) {
            Some(std::mem::replace(previous, login))
        } else {
            vault.logins.push(login);
            None
        };
        if !matches!(target, Target::Login { .. }) {
            vault.selected = Some(id);
        }
        let mut revoke = Vec::new();
        if let Some(old) = old {
            writer.retire(old.credential_id, || vault.commit(self.storage.as_ref()))?;
            let c = old.credentials;
            revoke.extend(self.revocation(vault, &c.server, c.user_id, &c.token));
        } else {
            vault.commit(self.storage.as_ref())?;
        }
        if let Some(s) = signup {
            revoke.extend(self.revocation(vault, &s.server, s.signup.user_id, s.signup.token()));
        }
        Ok(revoke)
    }
}
