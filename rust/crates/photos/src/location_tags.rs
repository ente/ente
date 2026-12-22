use ente_core::Session;
use ente_user_entity::{EntityType, WrappedKey, diff_all_live};
use serde_json::{Value, json};

const KILOMETERS_PER_DEGREE: f64 = 111.16;

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error(transparent)]
    UserEntity(#[from] ente_user_entity::Error),
    #[error("invalid location tag: {0}")]
    InvalidTag(String),
}

pub type Result<T> = std::result::Result<T, Error>;

#[derive(Clone, Debug, PartialEq)]
pub struct LocationTag {
    pub name: String,
    pub radius: f64,
    pub latitude: f64,
    pub longitude: f64,
}

#[derive(Clone, Debug, PartialEq)]
pub struct StoredLocationTag {
    pub id: String,
    pub user_id: i64,
    pub tag: LocationTag,
    pub updated_at: i64,
}

#[derive(Clone, Debug, PartialEq)]
pub struct WrittenLocationTag {
    pub stored: StoredLocationTag,
    pub data: String,
    pub wrapped_key: Option<WrappedKey>,
}

fn encode(tag: &LocationTag) -> Result<String> {
    validate(tag)?;
    let scale = 1.0 / tag.latitude.to_radians().cos();
    let a = (tag.radius * scale) / KILOMETERS_PER_DEGREE;
    let b = tag.radius / KILOMETERS_PER_DEGREE;
    Ok(json!({
        "name": &tag.name,
        "radius": tag.radius,
        "aSquare": a * a,
        "bSquare": b * b,
        "centerPoint": {
            "latitude": tag.latitude,
            "longitude": tag.longitude,
        },
    })
    .to_string())
}

pub fn decode(
    id: &str,
    entity_owner_id: i64,
    data: &str,
    updated_at: i64,
) -> Result<StoredLocationTag> {
    let value: Value =
        serde_json::from_str(data).map_err(|err| Error::InvalidTag(err.to_string()))?;
    let object = value
        .as_object()
        .ok_or_else(|| Error::InvalidTag("Expected JSON object".to_owned()))?;
    let name = object
        .get("name")
        .and_then(Value::as_str)
        .ok_or_else(|| Error::InvalidTag("Missing location tag name".to_owned()))?
        .to_owned();
    let radius = object
        .get("radius")
        .and_then(Value::as_f64)
        .ok_or_else(|| Error::InvalidTag("Invalid location tag radius".to_owned()))?;
    let center = object
        .get("centerPoint")
        .and_then(Value::as_object)
        .ok_or_else(|| Error::InvalidTag("Missing centerPoint".to_owned()))?;
    let latitude = center
        .get("latitude")
        .and_then(Value::as_f64)
        .ok_or_else(|| Error::InvalidTag("Invalid latitude".to_owned()))?;
    let longitude = center
        .get("longitude")
        .and_then(Value::as_f64)
        .ok_or_else(|| Error::InvalidTag("Invalid longitude".to_owned()))?;
    Ok(StoredLocationTag {
        id: id.to_owned(),
        user_id: entity_owner_id,
        tag: LocationTag {
            name,
            radius,
            latitude,
            longitude,
        },
        updated_at,
    })
}

pub async fn list(
    session: &Session,
    cached_key: Option<&WrappedKey>,
) -> Result<(Vec<StoredLocationTag>, Option<WrappedKey>)> {
    let (live, discovered_key) = diff_all_live(session, EntityType::Location, cached_key).await?;
    let mut tags = Vec::new();
    for entity in live.into_values() {
        match decode(&entity.id, entity.user_id, &entity.data, entity.updated_at) {
            Ok(tag) => tags.push(tag),
            Err(error) => log::warn!("Ignoring invalid location tag {}: {error}", entity.id),
        }
    }
    Ok((tags, discovered_key))
}

pub async fn create(
    session: &Session,
    tag: &LocationTag,
    cached_key: Option<&WrappedKey>,
) -> Result<WrittenLocationTag> {
    let data = encode(tag)?;
    let saved =
        ente_user_entity::create(session, EntityType::Location, None, &data, cached_key).await?;
    Ok(WrittenLocationTag {
        stored: StoredLocationTag {
            id: saved.entity.id,
            user_id: saved.entity.user_id,
            tag: tag.clone(),
            updated_at: saved.entity.updated_at,
        },
        data: saved.entity.data,
        wrapped_key: saved.wrapped_key,
    })
}

pub async fn update(
    session: &Session,
    id: &str,
    tag: &LocationTag,
    cached_key: Option<&WrappedKey>,
) -> Result<WrittenLocationTag> {
    let data = encode(tag)?;
    let saved =
        ente_user_entity::update(session, EntityType::Location, id, &data, None, cached_key)
            .await?;
    Ok(WrittenLocationTag {
        stored: StoredLocationTag {
            id: saved.entity.id,
            user_id: saved.entity.user_id,
            tag: tag.clone(),
            updated_at: saved.entity.updated_at,
        },
        data: saved.entity.data,
        wrapped_key: saved.wrapped_key,
    })
}

pub async fn delete(session: &Session, id: &str) -> Result<()> {
    ente_user_entity::delete(session, id).await?;
    Ok(())
}

fn validate(tag: &LocationTag) -> Result<()> {
    if !tag.radius.is_finite() || tag.radius <= 0.0 {
        return Err(Error::InvalidTag(
            "Radius must be a positive finite number".to_owned(),
        ));
    }
    if !tag.latitude.is_finite() || !(-89.999..=89.999).contains(&tag.latitude) {
        return Err(Error::InvalidTag("Invalid latitude".to_owned()));
    }
    if !tag.longitude.is_finite() || !(-180.0..=180.0).contains(&tag.longitude) {
        return Err(Error::InvalidTag("Invalid longitude".to_owned()));
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample() -> LocationTag {
        LocationTag {
            name: "Home".to_owned(),
            radius: 10.0,
            latitude: 37.7749,
            longitude: -122.4194,
        }
    }

    #[test]
    fn encode_and_decode_round_trip_with_mercator_squares() {
        let tag = sample();
        let encoded = encode(&tag).unwrap();
        let parsed: Value = serde_json::from_str(&encoded).unwrap();
        let expected_scale = 1.0 / tag.latitude.to_radians().cos();
        let expected_a = (tag.radius * expected_scale) / KILOMETERS_PER_DEGREE;
        let expected_b = tag.radius / KILOMETERS_PER_DEGREE;
        assert!((parsed["aSquare"].as_f64().unwrap() - expected_a * expected_a).abs() < 1e-12);
        assert!((parsed["bSquare"].as_f64().unwrap() - expected_b * expected_b).abs() < 1e-12);

        let decoded = decode("loc_1", 7, &encoded, 42).unwrap();
        assert_eq!(decoded.id, "loc_1");
        assert_eq!(decoded.user_id, 7);
        assert_eq!(decoded.updated_at, 42);
        assert_eq!(decoded.tag, tag);
    }

    #[test]
    fn decode_tolerates_missing_squares_and_rejects_bad_values() {
        let web_json = json!({
            "name": "Office",
            "radius": 5.0,
            "centerPoint": {"latitude": 12.9716, "longitude": 77.5946},
        })
        .to_string();
        let decoded = decode("loc_2", 7, &web_json, 7).unwrap();
        assert_eq!(decoded.tag.name, "Office");
        assert_eq!(decoded.tag.radius, 5.0);

        for bad in [
            json!({"radius": 5.0, "centerPoint": {"latitude": 1.0, "longitude": 2.0}}),
            json!({"name": "X", "radius": "five", "centerPoint": {"latitude": 1.0, "longitude": 2.0}}),
            json!({"name": "X", "radius": 5.0}),
            json!({"name": "X", "radius": 5.0, "centerPoint": {"latitude": 1.0}}),
        ] {
            assert!(decode("loc", 7, &bad.to_string(), 1).is_err(), "{bad}");
        }
    }

    #[test]
    fn encode_rejects_invalid_radius_or_coordinates() {
        for tag in [
            LocationTag {
                radius: 0.0,
                ..sample()
            },
            LocationTag {
                radius: f64::NAN,
                ..sample()
            },
            LocationTag {
                latitude: 90.0,
                ..sample()
            },
            LocationTag {
                latitude: -90.0,
                ..sample()
            },
            LocationTag {
                latitude: 91.0,
                ..sample()
            },
            LocationTag {
                longitude: 181.0,
                ..sample()
            },
        ] {
            assert!(encode(&tag).is_err(), "{tag:?}");
        }
    }
}
