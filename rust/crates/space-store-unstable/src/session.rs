use std::{
    future::Future,
    path::Path,
    sync::{Mutex, MutexGuard, PoisonError},
};

use chrono::DateTime;
use ente_core::{Session, crypto::Key, http};
use ente_space::{AccountSpaceCtx, SpaceKeyResponse, SpaceProfile};
use uuid::Uuid;

use crate::{Person, pictures, store::SpaceStore};

const OWNED_SPACES: &str = "owned-spaces/1";
const OWN_SPACE: &str = "own-space/2";
const ROOT_KEY: &str = "root-key/1";

#[derive(Debug, thiserror::Error)]
pub enum SessionError {
    #[error("Space session is no longer valid")]
    SignedOut,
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

pub struct SpaceSession {
    ctx: AccountSpaceCtx,
    store: SpaceStore,
    own_posts_edits: Mutex<u64>,
}

fn cached_root_key(store: &SpaceStore) -> Option<Vec<u8>> {
    store
        .get::<Vec<u8>>(ROOT_KEY)
        .filter(|bytes| bytes.len() == Key::BYTES)
}

impl SpaceSession {
    pub fn open_cached(
        session: Session,
        login_id: Uuid,
        root: &Path,
    ) -> SessionResult<Option<Self>> {
        let store = SpaceStore::open(root, login_id, &session.master_key)
            .map_err(|_| SessionError::Failed)?;
        let Some(root_key) = cached_root_key(&store) else {
            return Ok(None);
        };
        Ok(Some(Self::from_parts(session.api, root_key, store)))
    }

    pub async fn open(session: Session, login_id: Uuid, root: &Path) -> SessionResult<Self> {
        let store = SpaceStore::open(root, login_id, &session.master_key)
            .map_err(|_| SessionError::Failed)?;
        let root_key = match cached_root_key(&store) {
            Some(root_key) => root_key,
            None => {
                let root_key = ente_space::ensure_root_key(&session)
                    .await
                    .map_err(SessionError::told)?
                    .as_bytes()
                    .to_vec();
                store.put(ROOT_KEY, &root_key);
                root_key
            }
        };
        Ok(Self::from_parts(session.api, root_key, store))
    }

    pub fn remove(root: &Path, login_id: Uuid) -> SessionResult<()> {
        SpaceStore::remove(root, login_id).map_err(|_| SessionError::Failed)
    }

    fn from_parts(api: http::Api, root_key: Vec<u8>, store: SpaceStore) -> Self {
        let owned = store.get(OWNED_SPACES);
        let ctx = AccountSpaceCtx::open_with_api(api, root_key, owned);
        Self {
            ctx,
            store,
            own_posts_edits: Mutex::default(),
        }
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

    pub(crate) fn ctx(&self) -> &AccountSpaceCtx {
        &self.ctx
    }

    pub(crate) fn store(&self) -> &SpaceStore {
        &self.store
    }

    pub(crate) fn own_posts_edits(&self) -> MutexGuard<'_, u64> {
        self.own_posts_edits
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
    }

    pub(crate) async fn call<T>(
        &self,
        request: impl Future<Output = ente_space::Result<T>>,
    ) -> SessionResult<T> {
        request.await.map_err(SessionError::told)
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
