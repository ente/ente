use super::{Client, Error, LoginStore, Result, Storage, Vault, credentials};
use crate::sessions::{self, ActiveSession};
use ente_core::{Session, http};
use uuid::Uuid;

pub struct Reader {
    client: Client,
    storage: Box<dyn Storage>,
}

impl Vault {
    fn open(&self, id: Uuid, client: &Client) -> Result<(Uuid, Session)> {
        let login = self.login(id)?;
        login.ensure_active()?;
        Ok((login.credential_id, login.credentials.open(client)?))
    }
}

impl Reader {
    pub fn new(client: Client, storage: Box<dyn Storage>) -> Self {
        Self { client, storage }
    }

    pub async fn devices(&self, id: Uuid) -> Result<Vec<ActiveSession>> {
        let storage = self.storage.as_ref();
        let (revision, session) = Vault::load(storage)?.open(id, &self.client)?;
        let result = sessions::list(&session).await;
        Vault::load(storage)?
            .current(id, revision)?
            .ensure_active()?;
        devices(result)
    }
}

pub struct OpenedSession {
    pub session: Session,
    pub revision: Uuid,
}

impl LoginStore {
    pub fn session(&self, id: Uuid) -> Result<OpenedSession> {
        let (revision, session) = self.access(|vault, _| vault.open(id, &self.client))?;
        Ok(OpenedSession { session, revision })
    }

    pub fn pause_session(&self, id: Uuid, revision: Uuid) -> Result<()> {
        self.writer
            .lock()
            .map_err(|_| Error::Invalid)?
            .pending_pauses
            .insert(revision);
        self.access(|vault, _| {
            let _ = vault.current(id, revision);
            Ok(())
        })
    }

    pub async fn devices(&self, id: Uuid) -> Result<Vec<ActiveSession>> {
        let (revision, session) = self.access(|vault, _| vault.open(id, &self.client))?;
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
        self.access(|vault, _| {
            vault.current(id, revision)?.ensure_active()?;
            devices(result)
        })
    }

    pub fn recovery_words(&self, id: Uuid) -> Result<String> {
        self.access(|vault, _| {
            if vault.selected != Some(id) {
                return Err(Error::Invalid);
            }
            let (_, session) = vault.open(id, &self.client)?;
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
