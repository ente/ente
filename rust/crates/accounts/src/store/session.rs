use super::{Client, Error, LoginStore, Registry, Result, Storage, credentials};
use crate::sessions::{self, ActiveSession};
use ente_core::{Session, http};
use uuid::Uuid;

pub struct Reader {
    client: Client,
    storage: Box<dyn Storage>,
}

impl Registry {
    fn open(&self, id: Uuid, client: &Client, storage: &dyn Storage) -> Result<(Uuid, Session)> {
        let login = self.login(id)?;
        login.ensure_active()?;
        Ok((
            login.credential_id,
            login.credentials(storage)?.open(client)?,
        ))
    }
}

impl Reader {
    pub fn new(client: Client, storage: Box<dyn Storage>) -> Self {
        Self { client, storage }
    }

    pub async fn devices(&self, id: Uuid) -> Result<Vec<ActiveSession>> {
        let storage = self.storage.as_ref();
        let (revision, session) = Registry::load(storage)?.open(id, &self.client, storage)?;
        let result = sessions::list(&session).await;
        Registry::load(storage)?
            .current(id, revision)?
            .ensure_active()?;
        devices(result)
    }
}

impl LoginStore {
    pub async fn devices(&self, id: Uuid) -> Result<Vec<ActiveSession>> {
        let storage = self.storage.as_ref();
        let (revision, session) = self.access(|index, _| index.open(id, &self.client, storage))?;
        let result = sessions::list(&session).await;
        if let Err(crate::Error::Http(http::Error::Api {
            status: 401, code, ..
        })) = &result
            && code == "AUTH_TOKEN_INVALID"
        {
            self.writer
                .lock()
                .map_err(|_| Error::Invalid)?
                .pending_pauses
                .insert(revision);
        }
        self.access(|index, _| {
            index.current(id, revision)?.ensure_active()?;
            devices(result)
        })
    }

    pub fn recovery_words(&self, id: Uuid) -> Result<String> {
        self.access(|index, _| {
            if index.selected != Some(id) {
                return Err(Error::Invalid);
            }
            let (_, session) = index.open(id, &self.client, self.storage.as_ref())?;
            credentials::recovery_words(&session)
        })
    }
}

fn devices(result: crate::Result<Vec<ActiveSession>>) -> Result<Vec<ActiveSession>> {
    let mut devices = result.map_err(|error| match error {
        crate::Error::Http(e) if e.status_code() == Some(401) => crate::Error::SessionInvalid,
        other => other,
    })?;
    devices.sort_by_key(|s| std::cmp::Reverse((s.is_current, s.last_used_at)));
    Ok(devices)
}
