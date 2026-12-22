use std::collections::BTreeSet;

use ente_core::crypto::Key;
use ente_frb_lib::session::Session;
pub use ente_photos::library_sharing::Role;
use ente_photos::library_sharing::{self, Config, Error, WrittenConfig};
use flutter_rust_bridge::frb;

use crate::api::user_entity_api::{Entity, UserEntityError};

impl From<Error> for UserEntityError {
    fn from(error: Error) -> Self {
        match error {
            Error::InvalidConfig(message) => Self::InvalidInput { message },
            Error::UserEntity(error) => error.into(),
            Error::Conflict => Self::Other {
                message: ente_core::error::chain(&error),
            },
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

pub struct LibrarySharingBase {
    pub config: LibrarySharingConfigData,
    pub updated_at: i64,
}

pub struct WrittenLibrarySharingConfig {
    pub entity: Entity,
    pub config: LibrarySharingConfigData,
}

impl From<WrittenConfig> for WrittenLibrarySharingConfig {
    fn from(value: WrittenConfig) -> Self {
        Self {
            entity: value.entity,
            config: value.config.into(),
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
) -> Result<LibrarySharingConfigData, UserEntityError> {
    Ok(library_sharing::decode(owner_user_id, &id, entity_owner_id, &data)?.into())
}

pub async fn write_library_sharing_config(
    session: &Session,
    desired: LibrarySharingConfigData,
    base: Option<LibrarySharingBase>,
    key: Vec<u8>,
) -> Result<WrittenLibrarySharingConfig, UserEntityError> {
    let desired: Config = desired.into();
    let base: Option<(Config, i64)> = base.map(|b| (b.config.into(), b.updated_at));
    let key = Key::try_from_slice(&key)?;
    Ok(library_sharing::write(
        session.as_ref(),
        &desired,
        base.as_ref()
            .map(|(config, updated_at)| (config, *updated_at)),
        &key,
    )
    .await?
    .into())
}
