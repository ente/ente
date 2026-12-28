use std::{
    future::Future,
    path::Path,
    sync::{Arc, Mutex, MutexGuard, PoisonError},
};

use chrono::DateTime;
use ente_core::{Session, crypto::Key, http};
use ente_space::{
    AccountSpaceCtx, OpenAccountSpaceCtxInput, SpaceCredential, SpaceKeyResponse, SpaceProfile,
};
use uuid::Uuid;

use crate::{Person, SpaceStore, pictures};

const OWNED_SPACES: &str = "owned-spaces/1";
const OWN_SPACE: &str = "own-space/2";

// Serializes `sign_in` and `end_sessions` so a late logout cannot end a newer session and an
// account token is spent at most once.
static TURN: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());

#[derive(Debug, thiserror::Error)]
pub enum SessionError {
    #[error("Space session is no longer valid")]
    SignedOut,
    #[error("Saved Space login cannot be read")]
    Unreadable,
    #[error("Username is taken")]
    UsernameTaken,
    #[error("Username is reserved")]
    UsernameReserved,
    #[error("Username is invalid")]
    UsernameInvalid,
    #[error("Account already has a space")]
    SpaceExists,
    #[error("Nothing found")]
    NotFound,
    #[error("Friend request limit reached")]
    FriendLimit,
    #[error("Friend has to open Space first")]
    FriendNotReady,
    #[error("Cannot add yourself as a friend")]
    SelfFriend,
    #[error("Post limit reached")]
    PostLimit,
    #[error("Network request failed")]
    Network,
    #[error("Invalid argument")]
    Invalid,
    #[error("Space operation failed")]
    Failed,
}

pub type SessionResult<T> = std::result::Result<T, SessionError>;

impl SessionError {
    // Not a `From`, so that a `SpaceSession` cannot turn an error into this one without `call`.
    pub(crate) fn told(error: ente_space::Error) -> Self {
        use ente_space::Error;
        match error {
            Error::SessionUnauthorized => Self::SignedOut,
            Error::SpaceSlugAlreadyExists => Self::UsernameTaken,
            Error::SpaceSlugReserved => Self::UsernameReserved,
            Error::InvalidSpaceSlug => Self::UsernameInvalid,
            Error::SpaceLimitReached => Self::SpaceExists,
            Error::ProfileNotFound | Error::NotShared | Error::FriendRequestUnavailable => {
                Self::NotFound
            }
            Error::FriendRequestLimitReached | Error::SentFriendRequestLimitReached => {
                Self::FriendLimit
            }
            Error::FriendNotReady => Self::FriendNotReady,
            Error::SelfFriendship => Self::SelfFriend,
            Error::PostLimitReached => Self::PostLimit,
            Error::Http(http::Error::Network(_)) | Error::AssetHost(http::Error::Network(_)) => {
                Self::Network
            }
            Error::Http(error) => match error.status_code() {
                Some(401) => Self::SignedOut,
                // The server answers 403 for what someone could see until they were unfriended.
                Some(403 | 404) => Self::NotFound,
                _ => Self::Failed,
            },
            _ => Self::Failed,
        }
    }
}

impl From<crate::Error> for SessionError {
    fn from(error: crate::Error) -> Self {
        match error {
            crate::Error::Unreadable => Self::Unreadable,
            _ => Self::Failed,
        }
    }
}

pub struct SpaceClient {
    pub package: String,
    pub version: String,
}

pub enum AvatarChange {
    Keep,
    Remove,
    Replace { picture: Vec<u8> },
}

pub(crate) struct SessionInner {
    ctx: AccountSpaceCtx,
    store: SpaceStore,
    credential: SpaceCredential,
    own_posts_edits: Mutex<u64>,
}

impl SessionInner {
    // Once the server has said that the session is over, its credential must not make the next
    // launch look signed in.
    async fn call<T>(
        &self,
        request: impl Future<Output = ente_space::Result<T>>,
    ) -> SessionResult<T> {
        let answer = request.await.map_err(SessionError::told);
        if let Err(SessionError::SignedOut) = answer {
            self.store.forget_credential(&self.credential);
        }
        answer
    }
}

pub struct SpaceSession {
    inner: Arc<SessionInner>,
}

async fn spend(session: &Session, store: &SpaceStore) -> SessionResult<()> {
    store.check_writable()?;
    let credential = ente_space::sign_in(session)
        .await
        .map_err(SessionError::told)?;
    store.save_credential(&credential)?;
    Ok(())
}

impl SpaceSession {
    // Trades the saved login's account token for a Space session, after which that login can no
    // longer call account APIs. Call it once, when the Accounts flow completes.
    pub async fn sign_in(
        session: Session,
        server: String,
        login_id: Uuid,
        vault_key: &Key,
        client: SpaceClient,
        root: &Path,
    ) -> SessionResult<Self> {
        let store = SpaceStore::open(root, login_id, vault_key)?;
        let held = TURN.try_lock().ok();
        // The token can be spent only once, so this goes on to save what it bought even when the
        // caller stops waiting.
        let spending = tokio::spawn(async move {
            let _held = match held {
                Some(guard) => guard,
                None => TURN.lock().await,
            };
            (spend(&session, &store).await, store)
        });
        let (spent, store) = spending.await.map_err(|_| SessionError::Failed)?;
        match spent {
            // An earlier call can have spent the token and saved the session without returning it.
            Ok(()) | Err(SessionError::SignedOut) => {
                let credential = store.credential()?.ok_or(SessionError::SignedOut)?;
                Self::open(server, client, store, credential)
            }
            Err(error) => Err(error),
        }
    }

    // `false` for a login that never signed in to Space, `SignedOut` for one whose session is over.
    pub fn saved(root: &Path, login_id: Uuid) -> SessionResult<bool> {
        if SpaceStore::has_ended(root, login_id)? {
            return Err(SessionError::SignedOut);
        }
        Ok(SpaceStore::has_credential(root, login_id)?)
    }

    pub fn restore(
        server: String,
        login_id: Uuid,
        vault_key: &Key,
        client: SpaceClient,
        root: &Path,
    ) -> SessionResult<Option<Self>> {
        let store = SpaceStore::open(root, login_id, vault_key)?;
        let Some(credential) = store.credential()? else {
            return Ok(None);
        };
        Self::open(server, client, store, credential).map(Some)
    }

    fn open(
        server: String,
        client: SpaceClient,
        store: SpaceStore,
        credential: SpaceCredential,
    ) -> SessionResult<Self> {
        let ctx = AccountSpaceCtx::open(OpenAccountSpaceCtxInput {
            base_url: server,
            space_session_token: Some(credential.session_token.clone()),
            space_root_key: credential.root_key.as_bytes().to_vec(),
            initial_owned_spaces: store.get(OWNED_SPACES),
            user_agent: None,
            client_package: Some(client.package),
            client_version: Some(client.version),
        })
        .map_err(SessionError::told)?;
        Ok(Self {
            inner: Arc::new(SessionInner {
                ctx,
                store,
                credential,
                own_posts_edits: Mutex::default(),
            }),
        })
    }

    pub fn cached_space(&self) -> Option<Person> {
        self.store().get::<Option<Person>>(OWN_SPACE).flatten()
    }

    pub async fn space(&self) -> SessionResult<Option<Person>> {
        match self.refresh_owned().await?.first() {
            Some(space) => self.profile(&space.space_id).await.map(Some),
            None => {
                self.store().put(OWN_SPACE, &None::<Person>);
                Ok(None)
            }
        }
    }

    pub async fn username_available(&self, username: &str) -> SessionResult<bool> {
        self.call(self.ctx().is_space_slug_available(username))
            .await
    }

    pub async fn create_space(&self, username: &str, name: &str) -> SessionResult<Person> {
        let created = self
            .call(
                self.ctx()
                    .create_space(username, &SpaceProfile::payload(name, username)),
            )
            .await?;
        self.refresh_owned().await?;
        self.profile(&created.space_id).await
    }

    pub async fn update_profile(
        &self,
        name: &str,
        username: &str,
        avatar: AvatarChange,
    ) -> SessionResult<Person> {
        let (space_id, mut slug) = self.own_space().await?;
        if slug != username {
            slug = self
                .call(self.ctx().update_space_slug(&space_id, username))
                .await?
                .space_slug;
            self.refresh_owned().await?;
            self.profile(&space_id).await?;
        }
        let profile = SpaceProfile::payload(name, &slug);
        let updated = match &avatar {
            AvatarChange::Keep => {
                self.call(
                    self.ctx()
                        .update_space_profile(&space_id, &profile, None, false),
                )
                .await?
            }
            AvatarChange::Remove => {
                self.call(self.ctx().remove_space_profile_avatar(&space_id, &profile))
                    .await?
            }
            AvatarChange::Replace { picture } => {
                self.call(
                    self.ctx()
                        .update_space_profile_with_avatar(&space_id, &profile, picture),
                )
                .await?
            }
        };
        if let (AvatarChange::Replace { picture }, Some(avatar)) = (&avatar, &updated.avatar) {
            let id = pictures::avatar_id(&space_id, avatar);
            self.store().put_picture(&id, picture);
        }
        self.profile(&space_id).await
    }

    // The server can only end all of them: this also signs the person out of Space on the web and
    // on every other device.
    pub async fn end_sessions(&self) -> SessionResult<()> {
        let inner = Arc::clone(&self.inner);
        let held = TURN.try_lock().ok();
        // Hold the turn until the server has answered, even when the caller stops waiting.
        let ending = tokio::spawn(async move {
            let _held = match held {
                Some(guard) => guard,
                None => TURN.lock().await,
            };
            inner.call(inner.ctx.end_sessions()).await?;
            inner.store.forget_credential(&inner.credential);
            Ok(())
        });
        ending.await.map_err(|_| SessionError::Failed)?
    }

    pub(crate) fn ctx(&self) -> &AccountSpaceCtx {
        &self.inner.ctx
    }

    pub(crate) fn store(&self) -> &SpaceStore {
        &self.inner.store
    }

    pub(crate) fn own_posts_edits(&self) -> MutexGuard<'_, u64> {
        self.inner
            .own_posts_edits
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
    }

    pub(crate) async fn call<T>(
        &self,
        request: impl Future<Output = ente_space::Result<T>>,
    ) -> SessionResult<T> {
        self.inner.call(request).await
    }

    async fn refresh_owned(&self) -> SessionResult<Vec<SpaceKeyResponse>> {
        let spaces = self.call(self.ctx().refresh_owned_spaces()).await?;
        self.store().put(OWNED_SPACES, &spaces);
        Ok(spaces)
    }

    async fn own_space(&self) -> SessionResult<(String, String)> {
        let cached: Option<Vec<SpaceKeyResponse>> = self.store().get(OWNED_SPACES);
        if let Some(space) = cached.into_iter().flatten().next() {
            return Ok((space.space_id, space.space_slug));
        }
        let space = self
            .refresh_owned()
            .await?
            .into_iter()
            .next()
            .ok_or(SessionError::Invalid)?;
        Ok((space.space_id, space.space_slug))
    }

    pub(crate) async fn own_id(&self) -> SessionResult<String> {
        Ok(self.own_space().await?.0)
    }

    async fn profile(&self, space_id: &str) -> SessionResult<Person> {
        let profile = self
            .call(
                self.ctx()
                    .get_space_profile_for_display(space_id, None, None),
            )
            .await?;
        let person = Person {
            picture: profile
                .avatar
                .map(|avatar| pictures::avatar_id(&profile.space_id, &avatar)),
            id: profile.space_id,
            username: profile.space_slug,
            name: profile
                .profile
                .as_ref()
                .and_then(SpaceProfile::preferred_name)
                .map(str::to_owned),
        };
        self.store().put(OWN_SPACE, &Some(person.clone()));
        Ok(person)
    }
}

pub(crate) fn millis(time: &str) -> SessionResult<i64> {
    DateTime::parse_from_rfc3339(time)
        .map(|time| time.timestamp_millis())
        .map_err(|_| SessionError::Failed)
}

#[cfg(test)]
mod tests {
    use super::*;
    use ente_space::Error;

    fn answer(status: u16) -> http::Error {
        http::Error::Http {
            status,
            path: "/".into(),
        }
    }

    #[test]
    fn only_the_server_can_sign_someone_out_or_hide_a_post() {
        let told = SessionError::told;
        assert!(matches!(
            told(Error::Http(answer(401))),
            SessionError::SignedOut
        ));
        for gone in [
            Error::Http(answer(403)),
            Error::Http(answer(404)),
            Error::NotShared,
            Error::FriendRequestUnavailable,
        ] {
            assert!(matches!(told(gone), SessionError::NotFound));
        }
        assert!(matches!(
            told(Error::Http(answer(500))),
            SessionError::Failed
        ));
        for status in [401, 403, 404, 500] {
            assert!(matches!(
                told(Error::AssetHost(answer(status))),
                SessionError::Failed
            ));
        }
        assert!(matches!(
            told(Error::PostLimitReached),
            SessionError::PostLimit
        ));
        assert!(matches!(
            told(Error::FriendNotReady),
            SessionError::FriendNotReady
        ));
        assert!(matches!(
            told(Error::SelfFriendship),
            SessionError::SelfFriend
        ));
    }
}
