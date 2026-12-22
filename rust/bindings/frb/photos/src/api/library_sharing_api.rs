use std::collections::BTreeSet;

use ente_frb_lib::session::Session;
pub use ente_photos::library_sharing::Role;
use ente_photos::library_sharing::{self, Config, Error, StoredConfig, WrittenConfig};
use flutter_rust_bridge::frb;

use crate::api::user_entity_api::WrappedKey;

#[frb(non_opaque)]
pub enum LibrarySharingError {
    Conflict,
    InvalidConfig { message: String },
    Network { message: String },
    Other { message: String },
}

impl From<Error> for LibrarySharingError {
    fn from(error: Error) -> Self {
        let message = ente_core::error::chain(&error);
        match error {
            Error::Conflict => Self::Conflict,
            Error::InvalidConfig(message) => Self::InvalidConfig { message },
            Error::UserEntity(ente_user_entity::Error::Http(ente_core::http::Error::Network(
                _,
            ))) => Self::Network { message },
            _ => Self::Other { message },
        }
    }
}

#[frb(mirror(Role))]
pub enum _Role {
    Viewer,
    Collaborator,
    Admin,
}

pub struct LibrarySharingConfigData {
    pub recipient_user_id: i64,
    pub enabled: bool,
    pub default_role: Role,
    pub added_automatically: Vec<i64>,
    pub unshared_before: Vec<i64>,
    pub hidden: Vec<i64>,
}

impl From<LibrarySharingConfigData> for Config {
    fn from(value: LibrarySharingConfigData) -> Self {
        Self {
            recipient_user_id: value.recipient_user_id,
            enabled: value.enabled,
            default_role: value.default_role,
            added_automatically: value.added_automatically.into_iter().collect(),
            unshared_before: value.unshared_before.into_iter().collect(),
            hidden: value.hidden.into_iter().collect(),
        }
    }
}

impl From<Config> for LibrarySharingConfigData {
    fn from(value: Config) -> Self {
        let to_vec = |set: BTreeSet<i64>| set.into_iter().collect();
        Self {
            recipient_user_id: value.recipient_user_id,
            enabled: value.enabled,
            default_role: value.default_role,
            added_automatically: to_vec(value.added_automatically),
            unshared_before: to_vec(value.unshared_before),
            hidden: to_vec(value.hidden),
        }
    }
}

pub struct StoredLibrarySharingConfig {
    pub id: String,
    pub user_id: i64,
    pub config: LibrarySharingConfigData,
    pub updated_at: i64,
}

impl From<StoredConfig> for StoredLibrarySharingConfig {
    fn from(value: StoredConfig) -> Self {
        Self {
            id: value.id,
            user_id: value.user_id,
            config: value.config.into(),
            updated_at: value.updated_at,
        }
    }
}

impl From<StoredLibrarySharingConfig> for StoredConfig {
    fn from(value: StoredLibrarySharingConfig) -> Self {
        Self {
            id: value.id,
            user_id: value.user_id,
            config: value.config.into(),
            updated_at: value.updated_at,
        }
    }
}

pub struct WrittenLibrarySharingConfig {
    pub stored: StoredLibrarySharingConfig,
    pub data: String,
    pub wrapped_key: Option<WrappedKey>,
}

impl From<WrittenConfig> for WrittenLibrarySharingConfig {
    fn from(value: WrittenConfig) -> Self {
        Self {
            stored: value.stored.into(),
            data: value.data,
            wrapped_key: value.wrapped_key,
        }
    }
}

#[frb(sync)]
pub fn library_sharing_entity_id(owner_user_id: i64, recipient_user_id: i64) -> String {
    library_sharing::entity_id(owner_user_id, recipient_user_id)
}

#[frb(sync)]
pub fn decode_library_sharing_config(
    owner_user_id: i64,
    id: String,
    entity_owner_id: i64,
    data: String,
    updated_at: i64,
) -> Result<StoredLibrarySharingConfig, LibrarySharingError> {
    Ok(library_sharing::decode(owner_user_id, &id, entity_owner_id, &data, updated_at)?.into())
}

pub async fn write_library_sharing_config(
    session: &Session,
    desired: LibrarySharingConfigData,
    base: Option<StoredLibrarySharingConfig>,
    cached_key: Option<WrappedKey>,
) -> Result<WrittenLibrarySharingConfig, LibrarySharingError> {
    let desired: Config = desired.into();
    let base: Option<StoredConfig> = base.map(Into::into);
    Ok(library_sharing::write(
        session.as_ref(),
        &desired,
        base.as_ref(),
        cached_key.as_ref(),
    )
    .await?
    .into())
}
