use super::{Checkpoint, Credentials, Error, Result, Storage};
use ente_core::urls::normalize_api_origin;
use serde::{Deserialize, Serialize, de::DeserializeOwned};
use std::collections::HashSet;
use uuid::Uuid;
use zeroize::Zeroizing;

#[derive(Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum Item {
    Index,
    Login(Uuid),
    Signup(Uuid),
}

#[derive(Clone, Serialize, Deserialize)]
pub struct SavedLogin {
    pub id: Uuid,
    pub server: String,
    pub user_id: i64,
    pub email: String,
    pub paused: bool,
    pub(super) credential_id: Uuid,
    pub(super) public_key: [u8; 32],
}

#[derive(Clone, Serialize, Deserialize)]
pub struct PendingSignup {
    pub id: Uuid,
    pub email: String,
    pub server: String,
    pub(super) user_id: i64,
}

#[derive(Clone, Default, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Registry {
    pub logins: Vec<SavedLogin>,
    pub selected: Option<Uuid>,
    pub signup: Option<PendingSignup>,
    pub cleanup: Vec<Item>,
}

#[derive(Serialize, Deserialize)]
pub(super) struct Record<T> {
    pub id: Uuid,
    pub credential_id: Uuid,
    pub credentials: T,
}

fn read<T: DeserializeOwned>(storage: &dyn Storage, item: Item) -> Result<T> {
    let bytes = Zeroizing::new(storage.read(item)?.ok_or(Error::Corrupt)?);
    serde_json::from_slice(&bytes).map_err(|_| Error::Corrupt)
}

impl SavedLogin {
    pub(super) fn credentials(&self, storage: &dyn Storage) -> Result<Credentials> {
        let record: Record<Credentials> = read(storage, Item::Login(self.credential_id))?;
        let c = record.credentials;
        if record.id != self.id
            || record.credential_id != self.credential_id
            || c.server != self.server
            || c.user_id != self.user_id
            || c.public_key != self.public_key
        {
            return Err(Error::Corrupt);
        }
        Ok(c)
    }

    pub(super) fn ensure_active(&self) -> Result<()> {
        if self.paused {
            return Err(Error::Auth(crate::Error::SessionInvalid));
        }
        Ok(())
    }
}

impl PendingSignup {
    pub(super) fn checkpoint(&self, storage: &dyn Storage) -> Result<Checkpoint> {
        let saved: Checkpoint = read(storage, Item::Signup(self.id))?;
        if saved.id != self.id
            || saved.server != self.server
            || saved.signup.user_id != self.user_id
        {
            return Err(Error::Corrupt);
        }
        Ok(saved)
    }
}

impl Registry {
    pub fn load(storage: &dyn Storage) -> Result<Self> {
        let Some(bytes) = storage.read(Item::Index)? else {
            return Ok(Self::default());
        };
        let index: Self = serde_json::from_slice(&bytes).map_err(|_| Error::Corrupt)?;
        let mut ids = HashSet::new();
        let mut accounts = HashSet::new();
        for login in &index.logins {
            if !ids.insert(login.id)
                || !ids.insert(login.credential_id)
                || !accounts.insert((&login.server, login.user_id))
                || normalize_api_origin(&login.server).as_ref() != Some(&login.server)
            {
                return Err(Error::Corrupt);
            }
        }
        if index.selected.is_some_and(|id| index.login(id).is_err()) {
            return Err(Error::Corrupt);
        }
        if let Some(s) = &index.signup
            && (!ids.insert(s.id) || normalize_api_origin(&s.server).as_ref() != Some(&s.server))
        {
            return Err(Error::Corrupt);
        }
        for item in &index.cleanup {
            match item {
                Item::Login(id) | Item::Signup(id) if !ids.contains(id) => (),
                _ => return Err(Error::Corrupt),
            }
        }
        Ok(index)
    }

    pub fn login(&self, id: Uuid) -> Result<&SavedLogin> {
        self.logins
            .iter()
            .find(|l| l.id == id)
            .ok_or(Error::Invalid)
    }

    pub fn current(&self, id: Uuid, revision: Uuid) -> Result<&SavedLogin> {
        self.logins
            .iter()
            .find(|l| l.id == id && l.credential_id == revision)
            .ok_or(Error::Cancelled)
    }

    pub fn account(&self, server: &str, user_id: i64) -> Option<&SavedLogin> {
        self.logins
            .iter()
            .find(|l| l.server == server && l.user_id == user_id)
    }

    pub fn pending(&self, id: Uuid) -> Result<&PendingSignup> {
        self.signup
            .as_ref()
            .filter(|s| s.id == id)
            .ok_or(Error::Cancelled)
    }

    pub fn commit(&self, storage: &dyn Storage) -> Result<()> {
        let bytes = serde_json::to_vec(self).map_err(|_| Error::Corrupt)?;
        storage.write(Item::Index, &bytes)
    }

    pub fn publish(
        &mut self,
        storage: &dyn Storage,
        item: Item,
        value: &impl Serialize,
        next: Self,
    ) -> Result<()> {
        let bytes = Zeroizing::new(serde_json::to_vec(value).map_err(|_| Error::Corrupt)?);
        if self.cleanup.contains(&item) {
            return Err(Error::Storage);
        }
        self.cleanup.push(item);
        self.commit(storage)?;
        storage.write(item, &bytes)?;
        if Zeroizing::new(storage.read(item)?.ok_or(Error::Storage)?).as_slice() != bytes.as_slice()
        {
            return Err(Error::Storage);
        }
        next.commit(storage)?;
        *self = next;
        self.sweep(storage);
        Ok(())
    }

    pub fn sweep(&mut self, storage: &dyn Storage) {
        let count = self.cleanup.len();
        self.cleanup.retain(|item| storage.remove(*item).is_err());
        if self.cleanup.len() != count {
            let _ = self.commit(storage);
        }
    }
}
