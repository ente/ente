use std::collections::BTreeSet;

use ente_core::Session;
use ente_user_entity::{EntityType, SavedEntity, WrappedKey, diff_all_live};
use serde_json::{Value, json};

const SCHEMA_VERSION: u32 = 1;

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error(transparent)]
    UserEntity(#[from] ente_user_entity::Error),
    #[error("invalid library sharing config: {0}")]
    InvalidConfig(String),
    #[error("library sharing conflict")]
    Conflict,
}

pub type Result<T> = std::result::Result<T, Error>;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Role {
    Viewer,
    Collaborator,
    Admin,
}

impl Role {
    fn from_wire(value: Option<&str>) -> Self {
        match value {
            Some(role) if role.eq_ignore_ascii_case("collaborator") => Self::Collaborator,
            Some(role) if role.eq_ignore_ascii_case("admin") => Self::Admin,
            _ => Self::Viewer,
        }
    }

    const fn as_str(self) -> &'static str {
        match self {
            Self::Viewer => "viewer",
            Self::Collaborator => "collaborator",
            Self::Admin => "admin",
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Config {
    pub recipient_user_id: i64,
    pub enabled: bool,
    pub default_role: Role,
    pub added_automatically: BTreeSet<i64>,
    pub unshared_before: BTreeSet<i64>,
    pub hidden: BTreeSet<i64>,
}

#[derive(Debug)]
pub struct WrittenConfig {
    pub saved: SavedEntity,
    pub config: Config,
}

pub fn entity_id(owner_user_id: i64, recipient_user_id: i64) -> String {
    format!("ls_{owner_user_id}_{recipient_user_id}")
}

fn encode(config: &Config) -> String {
    json!({
        "version": SCHEMA_VERSION,
        "recipientUserID": config.recipient_user_id,
        "enabled": config.enabled,
        "defaultRole": config.default_role.as_str(),
        "addedAutomatically": &config.added_automatically,
        "unsharedBefore": &config.unshared_before,
        "hidden": &config.hidden,
    })
    .to_string()
}

pub fn decode(owner_user_id: i64, id: &str, entity_owner_id: i64, data: &str) -> Result<Config> {
    let value: Value =
        serde_json::from_str(data).map_err(|err| Error::InvalidConfig(err.to_string()))?;
    let object = value
        .as_object()
        .ok_or_else(|| Error::InvalidConfig("Expected JSON object".to_owned()))?;
    if object.get("version").and_then(Value::as_u64) != Some(u64::from(SCHEMA_VERSION)) {
        return Err(Error::InvalidConfig(
            "Unsupported library sharing version".to_owned(),
        ));
    }
    let recipient_user_id = object
        .get("recipientUserID")
        .and_then(Value::as_i64)
        .filter(|&recipient| recipient > 0)
        .ok_or_else(|| Error::InvalidConfig("Invalid library sharing recipient".to_owned()))?;
    if entity_owner_id != owner_user_id
        || recipient_user_id == owner_user_id
        || id != entity_id(owner_user_id, recipient_user_id)
    {
        return Err(Error::InvalidConfig(
            "Library sharing recipient does not match ID".to_owned(),
        ));
    }
    let enabled = object
        .get("enabled")
        .and_then(Value::as_bool)
        .unwrap_or(false);
    let default_role = Role::from_wire(object.get("defaultRole").and_then(Value::as_str));
    Ok(Config {
        recipient_user_id,
        enabled,
        default_role,
        added_automatically: int_set(object.get("addedAutomatically")),
        unshared_before: int_set(object.get("unsharedBefore")),
        hidden: int_set(object.get("hidden")),
    })
}

fn merge(base: Option<&Config>, desired: &Config, remote: &Config) -> Config {
    let empty = BTreeSet::new();
    let base_added = base.map_or(&empty, |b| &b.added_automatically);
    let base_unshared = base.map_or(&empty, |b| &b.unshared_before);
    let base_hidden = base.map_or(&empty, |b| &b.hidden);
    Config {
        recipient_user_id: desired.recipient_user_id,
        enabled: if base.is_none_or(|b| desired.enabled != b.enabled) {
            desired.enabled
        } else {
            remote.enabled
        },
        default_role: if base.is_none_or(|b| desired.default_role != b.default_role) {
            desired.default_role
        } else {
            remote.default_role
        },
        added_automatically: merge_set(
            base_added,
            &desired.added_automatically,
            &remote.added_automatically,
        ),
        unshared_before: merge_set(
            base_unshared,
            &desired.unshared_before,
            &remote.unshared_before,
        ),
        hidden: merge_set(base_hidden, &desired.hidden, &remote.hidden),
    }
}

pub async fn write(
    session: &Session,
    desired: &Config,
    base: Option<(&Config, i64)>,
    cached_key: Option<&WrappedKey>,
) -> Result<WrittenConfig> {
    if desired.recipient_user_id <= 0 || desired.recipient_user_id == session.user_id {
        return Err(Error::InvalidConfig(
            "Invalid library sharing recipient".to_owned(),
        ));
    }
    let id = entity_id(session.user_id, desired.recipient_user_id);
    let data = encode(desired);
    let first = match base {
        None => {
            ente_user_entity::create(
                session,
                EntityType::LibraryShare,
                Some(&id),
                &data,
                cached_key,
            )
            .await
        }
        Some((_, expected_updated_at)) => {
            ente_user_entity::update(
                session,
                EntityType::LibraryShare,
                &id,
                &data,
                Some(expected_updated_at),
                cached_key,
            )
            .await
        }
    };
    match first {
        Ok(saved) => {
            return Ok(WrittenConfig {
                saved,
                config: desired.clone(),
            });
        }
        Err(ente_user_entity::Error::Conflict) => {}
        Err(error) => return Err(error.into()),
    }

    let (mut live, discovered_key) =
        diff_all_live(session, EntityType::LibraryShare, cached_key).await?;
    let Some(remote_entity) = live.remove(&id) else {
        return Err(Error::Conflict);
    };
    let remote = decode(
        session.user_id,
        &remote_entity.id,
        remote_entity.user_id,
        &remote_entity.data,
    )?;
    let merged = merge(base.map(|(config, _)| config), desired, &remote);
    let merged_data = encode(&merged);
    match ente_user_entity::update(
        session,
        EntityType::LibraryShare,
        &id,
        &merged_data,
        Some(remote_entity.updated_at),
        cached_key.or(discovered_key.as_ref()),
    )
    .await
    {
        Ok(mut saved) => {
            saved.wrapped_key = discovered_key;
            Ok(WrittenConfig {
                saved,
                config: merged,
            })
        }
        Err(ente_user_entity::Error::Conflict) => Err(Error::Conflict),
        Err(error) => Err(error.into()),
    }
}

fn merge_set(
    base: &BTreeSet<i64>,
    desired: &BTreeSet<i64>,
    remote: &BTreeSet<i64>,
) -> BTreeSet<i64> {
    let mut merged = remote.clone();
    merged.extend(desired.difference(base).copied());
    for removed in base.difference(desired) {
        merged.remove(removed);
    }
    merged
}

fn int_set(value: Option<&Value>) -> BTreeSet<i64> {
    value
        .and_then(Value::as_array)
        .map(|items| items.iter().filter_map(Value::as_i64).collect())
        .unwrap_or_default()
}

#[cfg(test)]
mod tests {
    use std::io::Write;

    use ente_core::b64;
    use ente_core::crypto::{Key, SecretKey, blob, secretbox};
    use ente_core::http::{ApiConfig, Auth};
    use flate2::Compression;
    use flate2::write::GzEncoder;
    use mockito::{Matcher, Server};

    use super::*;

    fn test_session(origin: String) -> Session {
        Session::new(
            ApiConfig {
                origin,
                client_package: Some("io.ente.photos".to_owned()),
                client_version: None,
                user_agent: Some("ente-library-sharing-test".to_owned()),
                auth: Some(Auth::User("token".to_owned())),
            },
            1,
            Key::generate(),
            Key::generate(),
            SecretKey::generate(),
            None,
        )
        .unwrap()
    }

    fn wrap_key(key: &Key, master_key: &Key) -> WrappedKey {
        let encrypted = secretbox::encrypt(key.as_bytes(), master_key);
        WrappedKey {
            encrypted_key: b64::encode(&encrypted.encrypted_data),
            header: b64::encode(encrypted.nonce.as_bytes()),
        }
    }

    fn seal_gzipped(plaintext: &str, key: &Key) -> (String, String) {
        let mut encoder = GzEncoder::new(Vec::new(), Compression::default());
        encoder.write_all(plaintext.as_bytes()).unwrap();
        let encrypted = blob::encrypt(&encoder.finish().unwrap(), key).unwrap();
        (
            b64::encode(&encrypted.encrypted_data),
            b64::encode(encrypted.decryption_header.as_bytes()),
        )
    }

    fn base_config() -> Config {
        Config {
            recipient_user_id: 2,
            enabled: false,
            default_role: Role::Viewer,
            added_automatically: BTreeSet::new(),
            unshared_before: BTreeSet::from([1]),
            hidden: BTreeSet::new(),
        }
    }

    fn remote_config() -> Config {
        Config {
            recipient_user_id: 2,
            enabled: true,
            default_role: Role::Admin,
            added_automatically: BTreeSet::from([4]),
            unshared_before: BTreeSet::from([1, 2]),
            hidden: BTreeSet::new(),
        }
    }

    #[test]
    fn encode_and_decode_round_trip() {
        let config = Config {
            recipient_user_id: 2,
            enabled: true,
            default_role: Role::Collaborator,
            added_automatically: BTreeSet::from([9, 3]),
            unshared_before: BTreeSet::from([5, 1]),
            hidden: BTreeSet::from([7]),
        };
        let encoded = encode(&config);
        let parsed: Value = serde_json::from_str(&encoded).unwrap();
        assert_eq!(parsed["version"], 1);
        assert_eq!(parsed["addedAutomatically"], json!([3, 9]));
        assert_eq!(parsed["unsharedBefore"], json!([1, 5]));
        assert_eq!(parsed["hidden"], json!([7]));

        let decoded = decode(1, "ls_1_2", 1, &encoded).unwrap();
        assert_eq!(decoded, config);
    }

    #[test]
    fn decode_validates_fields_and_defaults_role() {
        let wrong_version = json!({"version": 2, "recipientUserID": 2}).to_string();
        assert!(matches!(
            decode(1, "ls_1_2", 1, &wrong_version),
            Err(Error::InvalidConfig(_))
        ));

        let self_recipient = json!({"version": 1, "recipientUserID": 1}).to_string();
        assert!(matches!(
            decode(1, "ls_1_1", 1, &self_recipient),
            Err(Error::InvalidConfig(_))
        ));

        let valid = encode(&base_config());
        assert!(matches!(
            decode(1, "ls_1_3", 1, &valid),
            Err(Error::InvalidConfig(_))
        ));
        assert!(matches!(
            decode(1, "ls_1_2", 9, &valid),
            Err(Error::InvalidConfig(_))
        ));

        let weird_role = json!({
            "version": 1,
            "recipientUserID": 2,
            "defaultRole": "owner",
            "hidden": [3, "skip", null, 1]
        })
        .to_string();
        let decoded = decode(1, "ls_1_2", 1, &weird_role).unwrap();
        assert_eq!(decoded.default_role, Role::Viewer);
        assert_eq!(decoded.hidden, BTreeSet::from([1, 3]));
    }

    #[test]
    fn merge_handles_unchanged_and_concurrent_edits() {
        let base = base_config();
        let remote = remote_config();

        let unchanged = merge(Some(&base), &base, &remote);
        assert_eq!(unchanged, remote);

        let desired = Config {
            unshared_before: BTreeSet::new(),
            hidden: BTreeSet::from([3]),
            ..base.clone()
        };
        let merged = merge(Some(&base), &desired, &remote);
        assert!(merged.enabled);
        assert_eq!(merged.default_role, Role::Admin);
        assert_eq!(merged.added_automatically, BTreeSet::from([4]));
        assert_eq!(merged.unshared_before, BTreeSet::from([2]));
        assert_eq!(merged.hidden, BTreeSet::from([3]));
    }

    #[tokio::test]
    async fn write_retries_and_merges_after_409_conflict() {
        let mut server = Server::new_async().await;
        let entity_key = Key::generate();
        let remote = remote_config();
        let (enc_data, header) = seal_gzipped(&encode(&remote), &entity_key);

        let first_put = server
            .mock("PUT", "/user-entity/entity")
            .match_body(Matcher::PartialJson(json!({
                "id": "ls_1_2",
                "type": "library_share",
                "expectedUpdatedAt": 1
            })))
            .with_status(409)
            .expect(1)
            .create_async()
            .await;

        let diff_mock = server
            .mock("GET", "/user-entity/entity/diff")
            .match_query(Matcher::AllOf(vec![
                Matcher::UrlEncoded("sinceTime".into(), "0".into()),
                Matcher::UrlEncoded("limit".into(), "500".into()),
                Matcher::UrlEncoded("type".into(), "library_share".into()),
            ]))
            .with_status(200)
            .with_body(
                json!({
                    "diff": [{
                        "id": "ls_1_2",
                        "userID": 1,
                        "type": "library_share",
                        "encryptedData": enc_data,
                        "header": header,
                        "isDeleted": false,
                        "updatedAt": 2
                    }]
                })
                .to_string(),
            )
            .expect(1)
            .create_async()
            .await;

        let second_put = server
            .mock("PUT", "/user-entity/entity")
            .match_body(Matcher::PartialJson(json!({
                "id": "ls_1_2",
                "type": "library_share",
                "expectedUpdatedAt": 2
            })))
            .with_status(200)
            .with_body(
                json!({
                    "id": "ls_1_2",
                    "userID": 1,
                    "type": "library_share",
                    "encryptedData": enc_data,
                    "header": header,
                    "isDeleted": false,
                    "updatedAt": 3
                })
                .to_string(),
            )
            .expect(1)
            .create_async()
            .await;

        let session = test_session(server.url());
        let cached = wrap_key(&entity_key, &session.master_key);
        let base = base_config();
        let desired = Config {
            unshared_before: BTreeSet::new(),
            hidden: BTreeSet::from([3]),
            ..base.clone()
        };
        let written = write(&session, &desired, Some((&base, 1)), Some(&cached))
            .await
            .unwrap();
        assert_eq!(written.saved.entity.user_id, 1);
        assert_eq!(written.saved.entity.updated_at, 3);
        assert!(written.config.enabled);
        assert_eq!(written.config.default_role, Role::Admin);
        assert_eq!(written.config.added_automatically, BTreeSet::from([4]));
        assert_eq!(written.config.unshared_before, BTreeSet::from([2]));
        assert_eq!(written.config.hidden, BTreeSet::from([3]));

        first_put.assert_async().await;
        diff_mock.assert_async().await;
        second_put.assert_async().await;
    }

    #[tokio::test]
    async fn write_merges_concurrent_create_after_409() {
        let mut server = Server::new_async().await;
        let entity_key = Key::generate();
        let remote = remote_config();
        let (enc_data, header) = seal_gzipped(&encode(&remote), &entity_key);

        let post_mock = server
            .mock("POST", "/user-entity/entity")
            .match_body(Matcher::PartialJson(json!({
                "id": "ls_1_2",
                "type": "library_share"
            })))
            .with_status(409)
            .expect(1)
            .create_async()
            .await;
        let diff_mock = server
            .mock("GET", "/user-entity/entity/diff")
            .match_query(Matcher::AllOf(vec![
                Matcher::UrlEncoded("sinceTime".into(), "0".into()),
                Matcher::UrlEncoded("limit".into(), "500".into()),
                Matcher::UrlEncoded("type".into(), "library_share".into()),
            ]))
            .with_status(200)
            .with_body(
                json!({
                    "diff": [{
                        "id": "ls_1_2",
                        "userID": 1,
                        "type": "library_share",
                        "encryptedData": enc_data,
                        "header": header,
                        "isDeleted": false,
                        "updatedAt": 2
                    }]
                })
                .to_string(),
            )
            .expect(1)
            .create_async()
            .await;
        let put_mock = server
            .mock("PUT", "/user-entity/entity")
            .match_body(Matcher::PartialJson(json!({
                "id": "ls_1_2",
                "type": "library_share",
                "expectedUpdatedAt": 2
            })))
            .with_status(200)
            .with_body(
                json!({
                    "id": "ls_1_2",
                    "userID": 1,
                    "type": "library_share",
                    "encryptedData": enc_data,
                    "header": header,
                    "isDeleted": false,
                    "updatedAt": 3
                })
                .to_string(),
            )
            .expect(1)
            .create_async()
            .await;

        let session = test_session(server.url());
        let cached = wrap_key(&entity_key, &session.master_key);
        let desired = Config {
            recipient_user_id: 2,
            enabled: false,
            default_role: Role::Viewer,
            added_automatically: BTreeSet::new(),
            unshared_before: BTreeSet::new(),
            hidden: BTreeSet::from([3]),
        };
        let written = write(&session, &desired, None, Some(&cached))
            .await
            .unwrap();
        assert_eq!(written.saved.entity.user_id, 1);
        assert_eq!(written.saved.entity.updated_at, 3);
        assert_eq!(written.config.added_automatically, BTreeSet::from([4]));
        assert_eq!(written.config.unshared_before, BTreeSet::from([1, 2]));
        assert_eq!(written.config.hidden, BTreeSet::from([3]));

        post_mock.assert_async().await;
        diff_mock.assert_async().await;
        put_mock.assert_async().await;
    }

    #[tokio::test]
    async fn write_returns_conflict_after_second_409() {
        let mut server = Server::new_async().await;
        let entity_key = Key::generate();
        let (enc_data, header) = seal_gzipped(&encode(&remote_config()), &entity_key);

        let put_mock = server
            .mock("PUT", "/user-entity/entity")
            .with_status(409)
            .expect(2)
            .create_async()
            .await;
        let diff_mock = server
            .mock("GET", "/user-entity/entity/diff")
            .match_query(Matcher::Any)
            .with_status(200)
            .with_body(
                json!({
                    "diff": [{
                        "id": "ls_1_2",
                        "userID": 1,
                        "type": "library_share",
                        "encryptedData": enc_data,
                        "header": header,
                        "isDeleted": false,
                        "updatedAt": 2
                    }]
                })
                .to_string(),
            )
            .expect(1)
            .create_async()
            .await;

        let session = test_session(server.url());
        let cached = wrap_key(&entity_key, &session.master_key);
        let base = base_config();
        let err = write(&session, &base, Some((&base, 1)), Some(&cached))
            .await
            .unwrap_err();
        assert!(
            matches!(err, Error::Conflict),
            "expected Conflict, got {err:?}"
        );
        put_mock.assert_async().await;
        diff_mock.assert_async().await;
    }
}
