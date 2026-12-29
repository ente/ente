use std::{
    future::Future,
    path::Path,
    sync::{Arc, Mutex, MutexGuard, PoisonError},
};

use chrono::DateTime;
use ente_accounts::store::LoginStore;
use ente_core::{crypto::Key, http};
use ente_space::{AccountSpaceCtx, ProfileAvatarChange, SpaceKeyResponse, SpaceProfile};
use uuid::Uuid;

use crate::{Person, pictures, store::SpaceStore};

const OWNED_SPACES: &str = "owned-spaces/1";
const OWN_SPACE: &str = "own-space/2";
const ROOT_KEY: &str = "root-key/1";

#[derive(Debug, thiserror::Error)]
pub enum SessionError {
    #[error("Space session is no longer valid")]
    SignedOut,
    #[error("Saved Space login cannot be read")]
    Unreadable,
    #[error("Device storage is locked")]
    Locked,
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

impl From<ente_accounts::store::Error> for SessionError {
    fn from(error: ente_accounts::store::Error) -> Self {
        use ente_accounts::store::Error;
        match error {
            Error::Auth(ente_accounts::Error::SessionInvalid) => Self::SignedOut,
            Error::DamagedLogin | Error::Corrupt => Self::Unreadable,
            Error::Locked => Self::Locked,
            _ => Self::Failed,
        }
    }
}

impl SessionError {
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
                Some(403 | 404) => Self::NotFound,
                _ => Self::Failed,
            },
            _ => Self::Failed,
        }
    }
}

pub enum AvatarChange {
    Keep,
    Remove,
    Replace { picture: Vec<u8> },
}

#[derive(Default)]
pub(crate) struct CacheRevisions {
    pub(crate) feed: u64,
    pub(crate) own_posts: u64,
    pub(crate) people: u64,
}

pub struct SpaceSession {
    ctx: AccountSpaceCtx,
    login: Login,
    store: SpaceStore,
    cache_edits: Mutex<CacheRevisions>,
}

struct Login {
    logins: Arc<LoginStore>,
    revision: Uuid,
}

impl Login {
    fn error(&self, error: ente_space::Error) -> SessionError {
        let error = SessionError::told(error);
        if matches!(error, SessionError::SignedOut) {
            let _ = self.logins.pause_session(self.revision);
        }
        error
    }
}

struct SavedSpace {
    login: Login,
    session: ente_core::Session,
    store: SpaceStore,
}

impl SavedSpace {
    fn load(logins: Arc<LoginStore>, id: Uuid, root: &Path) -> SessionResult<Self> {
        let opened = logins.session(id)?;
        let store = SpaceStore::open(root, id, &opened.session.master_key)
            .map_err(|_| SessionError::Failed)?;
        Ok(Self {
            login: Login {
                logins,
                revision: opened.revision,
            },
            session: opened.session,
            store,
        })
    }

    fn cached_root_key(&self) -> Option<Vec<u8>> {
        self.store
            .get::<Vec<u8>>(ROOT_KEY)
            .filter(|bytes| bytes.len() == Key::BYTES)
    }

    fn open(self, root_key: Vec<u8>) -> SpaceSession {
        let owned = self.store.get(OWNED_SPACES);
        SpaceSession {
            ctx: AccountSpaceCtx::open_with_api(self.session.api, root_key, owned),
            login: self.login,
            store: self.store,
            cache_edits: Mutex::default(),
        }
    }
}

impl SpaceSession {
    pub fn open_cached(
        logins: Arc<LoginStore>,
        id: Uuid,
        root: &Path,
    ) -> SessionResult<Option<Self>> {
        let saved = SavedSpace::load(logins, id, root)?;
        Ok(saved.cached_root_key().map(|key| saved.open(key)))
    }

    pub async fn open(logins: Arc<LoginStore>, id: Uuid, root: &Path) -> SessionResult<Self> {
        let saved = SavedSpace::load(logins, id, root)?;
        let key = match saved.cached_root_key() {
            Some(key) => key,
            None => {
                let key = ente_space::ensure_root_key(&saved.session)
                    .await
                    .map_err(|error| saved.login.error(error))?
                    .as_bytes()
                    .to_vec();
                saved.store.put(ROOT_KEY, &key);
                key
            }
        };
        Ok(saved.open(key))
    }

    pub fn remove(root: &Path, login_id: Uuid) -> SessionResult<()> {
        SpaceStore::remove(root, login_id).map_err(|_| SessionError::Failed)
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

    pub async fn save_profile(
        &self,
        name: &str,
        username: &str,
        avatar: AvatarChange,
    ) -> SessionResult<Person> {
        let name = name.trim();
        let existing = self
            .call(self.ctx().list_owned_spaces())
            .await?
            .into_iter()
            .next();
        let Some(space) = existing else {
            let created = match self
                .call(
                    self.ctx()
                        .create_space(username, &SpaceProfile::payload(name, username)),
                )
                .await
            {
                Ok(created) => created,
                Err(SessionError::SpaceExists) => {
                    self.refresh_owned().await?;
                    return self.space().await?.ok_or(SessionError::Failed);
                }
                Err(error) => return Err(error),
            };
            self.refresh_owned().await?;
            if let AvatarChange::Replace { picture } = &avatar {
                let payload = SpaceProfile::payload(name, &created.space_slug);
                let updated = self
                    .call(self.ctx().update_space_profile_with_avatar(
                        &created.space_id,
                        &payload,
                        picture,
                    ))
                    .await?;
                if let Some(avatar) = &updated.avatar {
                    let id = pictures::avatar_id(&created.space_id, avatar);
                    self.store().put_picture(&id, picture);
                }
            }
            return self.profile(&created.space_id).await;
        };

        let change = match &avatar {
            AvatarChange::Keep => ProfileAvatarChange::Keep,
            AvatarChange::Remove => ProfileAvatarChange::Remove,
            AvatarChange::Replace { picture } => ProfileAvatarChange::Replace(picture),
        };
        let result = self
            .call(self.ctx().update_space_profile_with_slug(
                &space.space_id,
                &space.space_slug,
                username,
                name,
                change,
            ))
            .await;
        let (updated, refreshed_spaces) = match result {
            Ok(value) => value,
            Err(error) => {
                if space.space_slug != username
                    && let Ok(spaces) = self.ctx().list_owned_spaces().await
                {
                    self.store().put(OWNED_SPACES, &spaces);
                }
                return Err(error);
            }
        };
        if let Some(spaces) = refreshed_spaces {
            self.store().put(OWNED_SPACES, &spaces);
        }
        if let (AvatarChange::Replace { picture }, Some(avatar)) = (&avatar, &updated.avatar) {
            let id = pictures::avatar_id(&space.space_id, avatar);
            self.store().put_picture(&id, picture);
        }
        self.profile(&space.space_id).await
    }

    pub(crate) fn ctx(&self) -> &AccountSpaceCtx {
        &self.ctx
    }

    pub(crate) fn store(&self) -> &SpaceStore {
        &self.store
    }

    pub(crate) fn cache_edits(&self) -> MutexGuard<'_, CacheRevisions> {
        self.cache_edits
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
    }

    pub(crate) async fn call<T>(
        &self,
        request: impl Future<Output = ente_space::Result<T>>,
    ) -> SessionResult<T> {
        request.await.map_err(|error| self.login.error(error))
    }

    async fn refresh_owned(&self) -> SessionResult<Vec<SpaceKeyResponse>> {
        let spaces = self.call(self.ctx().refresh_owned_spaces()).await?;
        self.store().put(OWNED_SPACES, &spaces);
        Ok(spaces)
    }

    async fn own_space(&self) -> SessionResult<(String, String)> {
        let space = self
            .call(self.ctx().list_owned_spaces())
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
