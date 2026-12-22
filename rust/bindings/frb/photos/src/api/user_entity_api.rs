use ente_core::crypto::Key;
use ente_frb_lib::session::Session;
pub use ente_user_entity::{DiffPage, Entity, EntityType, WrappedKey};
use flutter_rust_bridge::frb;

#[frb(non_opaque)]
pub enum UserEntityError {
    InvalidInput { message: String },
    Network { message: String },
    Other { message: String },
}

impl From<ente_user_entity::Error> for UserEntityError {
    fn from(error: ente_user_entity::Error) -> Self {
        let message = ente_core::error::chain(&error);
        match error {
            ente_user_entity::Error::Http(ente_core::http::Error::Network(_)) => {
                Self::Network { message }
            }
            _ => Self::Other { message },
        }
    }
}

impl From<ente_core::crypto::Error> for UserEntityError {
    fn from(error: ente_core::crypto::Error) -> Self {
        Self::Other {
            message: ente_core::error::chain(&error),
        }
    }
}

#[frb(mirror(EntityType))]
pub enum _EntityType {
    Location,
    CGroup,
    SmartAlbum,
    Memory,
    Contact,
    LibraryShare,
}

#[frb(mirror(WrappedKey))]
pub struct _WrappedKey {
    pub encrypted_key: String,
    pub header: String,
}

pub struct ResolvedUserEntityKey {
    pub key: Vec<u8>,
    pub wrapped: WrappedKey,
}

#[frb(mirror(Entity))]
pub struct _Entity {
    pub id: String,
    pub user_id: i64,
    pub updated_at: i64,
    pub data: String,
}

#[frb(mirror(DiffPage))]
pub struct _DiffPage {
    pub updated: Vec<Entity>,
    pub deleted: Vec<String>,
    pub cursor: i64,
    pub has_more: bool,
    pub wrapped_key: Option<WrappedKey>,
}

pub async fn get_or_create_key(
    session: &Session,
    entity_type: EntityType,
    cached: Option<WrappedKey>,
) -> Result<ResolvedUserEntityKey, UserEntityError> {
    let resolved =
        ente_user_entity::get_or_create_key(session.as_ref(), entity_type, cached.as_ref()).await?;
    Ok(ResolvedUserEntityKey {
        key: resolved.key.as_bytes().to_vec(),
        wrapped: resolved.wrapped,
    })
}

pub async fn diff(
    session: &Session,
    entity_type: EntityType,
    since: i64,
    cached_key: Option<WrappedKey>,
) -> Result<DiffPage, UserEntityError> {
    Ok(ente_user_entity::diff(session.as_ref(), entity_type, since, cached_key.as_ref()).await?)
}

pub async fn create(
    session: &Session,
    entity_type: EntityType,
    id: Option<String>,
    plaintext: String,
    key: Vec<u8>,
) -> Result<Entity, UserEntityError> {
    let key = Key::try_from_slice(&key)?;
    Ok(ente_user_entity::create(
        session.as_ref(),
        entity_type,
        id.as_deref(),
        &plaintext,
        &key,
    )
    .await?)
}

pub async fn update(
    session: &Session,
    entity_type: EntityType,
    id: String,
    plaintext: String,
    key: Vec<u8>,
) -> Result<Entity, UserEntityError> {
    let key = Key::try_from_slice(&key)?;
    Ok(
        ente_user_entity::update(session.as_ref(), entity_type, &id, &plaintext, None, &key)
            .await?,
    )
}

pub async fn delete(session: &Session, id: String) -> Result<(), UserEntityError> {
    Ok(ente_user_entity::delete(session.as_ref(), &id).await?)
}
