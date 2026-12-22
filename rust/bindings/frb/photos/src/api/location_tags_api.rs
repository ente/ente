use ente_frb_lib::session::Session;
use ente_photos::location_tags::{self, Error};
pub use ente_photos::location_tags::{LocationTag, StoredLocationTag, WrittenLocationTag};
use flutter_rust_bridge::frb;

use crate::api::user_entity_api::WrappedKey;

#[frb(non_opaque)]
pub enum LocationTagError {
    InvalidTag { message: String },
    Network { message: String },
    Other { message: String },
}

impl From<Error> for LocationTagError {
    fn from(error: Error) -> Self {
        let message = ente_core::error::chain(&error);
        match error {
            Error::InvalidTag(message) => Self::InvalidTag { message },
            Error::UserEntity(ente_user_entity::Error::Http(ente_core::http::Error::Network(
                _,
            ))) => Self::Network { message },
            _ => Self::Other { message },
        }
    }
}

#[frb(mirror(LocationTag))]
pub struct _LocationTag {
    pub name: String,
    pub radius: f64,
    pub latitude: f64,
    pub longitude: f64,
}

#[frb(mirror(StoredLocationTag))]
pub struct _StoredLocationTag {
    pub id: String,
    pub user_id: i64,
    pub tag: LocationTag,
    pub updated_at: i64,
}

#[frb(mirror(WrittenLocationTag))]
pub struct _WrittenLocationTag {
    pub stored: StoredLocationTag,
    pub data: String,
    pub wrapped_key: Option<WrappedKey>,
}

#[frb(sync)]
pub fn decode_location_tag(
    id: String,
    entity_owner_id: i64,
    data: String,
    updated_at: i64,
) -> Result<StoredLocationTag, LocationTagError> {
    Ok(location_tags::decode(
        &id,
        entity_owner_id,
        &data,
        updated_at,
    )?)
}

pub async fn create_location_tag(
    session: &Session,
    tag: LocationTag,
    cached_key: Option<WrappedKey>,
) -> Result<WrittenLocationTag, LocationTagError> {
    Ok(location_tags::create(session.as_ref(), &tag, cached_key.as_ref()).await?)
}

pub async fn update_location_tag(
    session: &Session,
    id: String,
    tag: LocationTag,
    cached_key: Option<WrappedKey>,
) -> Result<WrittenLocationTag, LocationTagError> {
    Ok(location_tags::update(session.as_ref(), &id, &tag, cached_key.as_ref()).await?)
}
