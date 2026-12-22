use ente_core::crypto::Key;
use ente_frb_lib::session::Session;
pub use ente_photos::location_tags::LocationTag;
use ente_photos::location_tags::{self, Error};
use flutter_rust_bridge::frb;

use crate::api::user_entity_api::{Entity, UserEntityError};

impl From<Error> for UserEntityError {
    fn from(error: Error) -> Self {
        match error {
            Error::InvalidTag(message) => Self::InvalidInput { message },
            Error::UserEntity(error) => error.into(),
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

#[frb(sync)]
pub fn decode_location_tag(data: String) -> Result<LocationTag, UserEntityError> {
    Ok(location_tags::decode(&data)?)
}

pub async fn create_location_tag(
    session: &Session,
    tag: LocationTag,
    key: Vec<u8>,
) -> Result<Entity, UserEntityError> {
    let key = Key::try_from_slice(&key)?;
    Ok(location_tags::create(session.as_ref(), &tag, &key).await?)
}

pub async fn update_location_tag(
    session: &Session,
    id: String,
    tag: LocationTag,
    key: Vec<u8>,
) -> Result<Entity, UserEntityError> {
    let key = Key::try_from_slice(&key)?;
    Ok(location_tags::update(session.as_ref(), &id, &tag, &key).await?)
}
