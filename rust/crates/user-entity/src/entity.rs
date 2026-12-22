use std::collections::HashMap;
use std::io::{Read, Write};

use ente_core::crypto::{Header, Key, blob};
use ente_core::{Session, b64};
use flate2::Compression;
use flate2::read::GzDecoder;
use flate2::write::GzEncoder;
use serde::{Deserialize, Serialize};
use zeroize::Zeroize;

use crate::{EntityType, Error, Result, WrappedKey, get_or_create_key, open_key};

const PAGE_SIZE: u16 = 500;

impl EntityType {
    const fn as_str(self) -> &'static str {
        match self {
            Self::Location => "location",
            Self::CGroup => "cgroup",
            Self::SmartAlbum => "smart_album",
            Self::Memory => "memory",
            Self::Contact => "contact",
            Self::LibraryShare => "library_share",
        }
    }

    const fn is_gzipped(self) -> bool {
        !matches!(self, Self::Location)
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Entity {
    pub id: String,
    pub user_id: i64,
    pub updated_at: i64,
    pub data: String,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct DiffPage {
    pub updated: Vec<Entity>,
    pub deleted: Vec<String>,
    pub cursor: i64,
    pub has_more: bool,
    pub wrapped_key: Option<WrappedKey>,
}

pub struct SavedEntity {
    pub entity: Entity,
    pub wrapped_key: Option<WrappedKey>,
}

pub async fn diff(
    session: &Session,
    entity_type: EntityType,
    since: i64,
    cached_key: Option<&WrappedKey>,
) -> Result<DiffPage> {
    let raw = raw_diff(session, entity_type, since, PAGE_SIZE).await?;
    let (key, wrapped_key) = if raw.entities.iter().any(|entity| !entity.is_deleted) {
        if let Some(cached) = cached_key {
            (Some(open_key(cached, &session.master_key)?), None)
        } else {
            let wrapped = fetch_key(session, entity_type)
                .await?
                .ok_or(Error::MissingKey)?;
            let key = open_key(&wrapped, &session.master_key)?;
            (Some(key), Some(wrapped))
        }
    } else {
        (None, None)
    };
    decrypt_page(entity_type, raw, key.as_ref(), wrapped_key)
}

pub async fn diff_all_live(
    session: &Session,
    entity_type: EntityType,
    cached_key: Option<&WrappedKey>,
) -> Result<(HashMap<String, Entity>, Option<WrappedKey>)> {
    let mut live = HashMap::new();
    let mut discovered_key = None;
    let mut since = 0;
    loop {
        let active_key = discovered_key.as_ref().or(cached_key);
        let page = diff(session, entity_type, since, active_key).await?;
        if let Some(wrapped) = page.wrapped_key {
            discovered_key = Some(wrapped);
        }
        for id in page.deleted {
            live.remove(&id);
        }
        for entity in page.updated {
            live.insert(entity.id.clone(), entity);
        }
        since = page.cursor;
        if !page.has_more {
            break;
        }
    }
    Ok((live, discovered_key))
}

pub async fn create(
    session: &Session,
    entity_type: EntityType,
    id: Option<&str>,
    plaintext: &str,
    cached_key: Option<&WrappedKey>,
) -> Result<SavedEntity> {
    let (key, wrapped_key) = resolve_write_key(session, entity_type, cached_key).await?;
    let sealed = seal_payload(entity_type, plaintext, &key)?;
    let raw = raw_create(session, entity_type, id, &sealed).await?;
    Ok(SavedEntity {
        entity: Entity {
            id: raw.id,
            user_id: raw.user_id,
            updated_at: raw.updated_at,
            data: plaintext.to_owned(),
        },
        wrapped_key,
    })
}

pub async fn update(
    session: &Session,
    entity_type: EntityType,
    id: &str,
    plaintext: &str,
    expected_updated_at: Option<i64>,
    cached_key: Option<&WrappedKey>,
) -> Result<SavedEntity> {
    let (key, wrapped_key) = resolve_write_key(session, entity_type, cached_key).await?;
    let sealed = seal_payload(entity_type, plaintext, &key)?;
    let raw = raw_update(session, entity_type, id, &sealed, expected_updated_at).await?;
    Ok(SavedEntity {
        entity: Entity {
            id: raw.id,
            user_id: raw.user_id,
            updated_at: raw.updated_at,
            data: plaintext.to_owned(),
        },
        wrapped_key,
    })
}

async fn fetch_key(session: &Session, entity_type: EntityType) -> Result<Option<WrappedKey>> {
    let response = session
        .api
        .get("/user-entity/key")
        .query(&[("type", entity_type.as_str())])
        .send()
        .await?;
    if response.status() == 404 {
        return Ok(None);
    }
    Ok(Some(response.error_for_code().await?.json().await?))
}

async fn resolve_write_key(
    session: &Session,
    entity_type: EntityType,
    cached_key: Option<&WrappedKey>,
) -> Result<(Key, Option<WrappedKey>)> {
    if let Some(cached) = cached_key {
        Ok((open_key(cached, &session.master_key)?, None))
    } else {
        let resolved = get_or_create_key(session, entity_type, None).await?;
        Ok((resolved.key, Some(resolved.wrapped)))
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
struct RawEntity {
    id: String,
    #[serde(rename = "userID")]
    user_id: i64,
    encrypted_data: Option<String>,
    header: Option<String>,
    is_deleted: bool,
    updated_at: i64,
}

struct RawDiffPage {
    entities: Vec<RawEntity>,
    cursor: i64,
    has_more: bool,
}

fn page(entities: Vec<RawEntity>, since: i64, limit: u16) -> Result<RawDiffPage> {
    if entities.iter().any(|entity| entity.updated_at <= since) {
        return Err(Error::InvalidDiff("entity is not newer than the cursor"));
    }
    let has_more = entities.len() >= usize::from(limit);
    let cursor = entities
        .iter()
        .map(|entity| entity.updated_at)
        .max()
        .unwrap_or(since);
    Ok(RawDiffPage {
        entities,
        cursor,
        has_more,
    })
}

async fn raw_diff(
    session: &Session,
    entity_type: EntityType,
    since: i64,
    limit: u16,
) -> Result<RawDiffPage> {
    #[derive(Deserialize)]
    struct Response {
        diff: Vec<RawEntity>,
    }
    let query = [
        ("sinceTime", since.to_string()),
        ("limit", limit.to_string()),
        ("type", entity_type.as_str().to_owned()),
    ];
    let response: Response = session
        .api
        .get("/user-entity/entity/diff")
        .query(&query)
        .send()
        .await?
        .error_for_code()
        .await?
        .json()
        .await?;
    page(response.diff, since, limit)
}

struct SealedPayload {
    encrypted_data: String,
    header: String,
}

fn seal_bytes(plaintext: &[u8], key: &Key) -> Result<SealedPayload> {
    let encrypted = blob::encrypt(plaintext, key)?;
    Ok(SealedPayload {
        encrypted_data: b64::encode(&encrypted.encrypted_data),
        header: b64::encode(encrypted.decryption_header.as_bytes()),
    })
}

fn open_bytes(encrypted_data: &str, header: &str, key: &Key) -> Result<Vec<u8>> {
    Ok(blob::decrypt(
        &b64::decode(encrypted_data)?,
        &Header::try_from_slice(&b64::decode(header)?)?,
        key,
    )?)
}

async fn raw_create(
    session: &Session,
    entity_type: EntityType,
    id: Option<&str>,
    sealed: &SealedPayload,
) -> Result<RawEntity> {
    #[derive(Serialize)]
    #[serde(rename_all = "camelCase")]
    struct Request<'a> {
        r#type: EntityType,
        #[serde(skip_serializing_if = "Option::is_none")]
        id: Option<&'a str>,
        encrypted_data: &'a str,
        header: &'a str,
    }
    let response = session
        .api
        .post("/user-entity/entity")
        .json(&Request {
            r#type: entity_type,
            id,
            encrypted_data: &sealed.encrypted_data,
            header: &sealed.header,
        })
        .send()
        .await?;
    if response.status() == 409 {
        return Err(Error::Conflict);
    }
    Ok(response.error_for_code().await?.json().await?)
}

async fn raw_update(
    session: &Session,
    entity_type: EntityType,
    id: &str,
    sealed: &SealedPayload,
    expected_updated_at: Option<i64>,
) -> Result<RawEntity> {
    #[derive(Serialize)]
    #[serde(rename_all = "camelCase")]
    struct Request<'a> {
        id: &'a str,
        r#type: EntityType,
        encrypted_data: &'a str,
        header: &'a str,
        #[serde(skip_serializing_if = "Option::is_none")]
        expected_updated_at: Option<i64>,
    }
    let response = session
        .api
        .put("/user-entity/entity")
        .json(&Request {
            id,
            r#type: entity_type,
            encrypted_data: &sealed.encrypted_data,
            header: &sealed.header,
            expected_updated_at,
        })
        .send()
        .await?;
    if response.status() == 409 {
        return Err(Error::Conflict);
    }
    Ok(response.error_for_code().await?.json().await?)
}

fn seal_payload(entity_type: EntityType, plaintext: &str, key: &Key) -> Result<SealedPayload> {
    if !entity_type.is_gzipped() {
        return seal_bytes(plaintext.as_bytes(), key);
    }
    let mut encoder = GzEncoder::new(Vec::new(), Compression::default());
    encoder
        .write_all(plaintext.as_bytes())
        .map_err(Error::Compress)?;
    let mut compressed = encoder.finish().map_err(Error::Compress)?;
    let result = seal_bytes(&compressed, key);
    compressed.zeroize();
    result
}

fn open_payload(
    entity_type: EntityType,
    encrypted_data: &str,
    header: &str,
    key: &Key,
) -> Result<String> {
    let mut raw = open_bytes(encrypted_data, header, key)?;
    if !entity_type.is_gzipped() {
        return String::from_utf8(raw).map_err(|err| {
            let utf8 = err.utf8_error();
            err.into_bytes().zeroize();
            Error::InvalidUtf8(utf8)
        });
    }
    let mut json = String::new();
    let result = GzDecoder::new(raw.as_slice())
        .read_to_string(&mut json)
        .map_err(Error::Decompress);
    raw.zeroize();
    result?;
    Ok(json)
}

fn decrypt_page(
    entity_type: EntityType,
    diff: RawDiffPage,
    key: Option<&Key>,
    wrapped_key: Option<WrappedKey>,
) -> Result<DiffPage> {
    let mut updated = Vec::new();
    let mut deleted = Vec::new();
    for entity in diff.entities {
        if entity.is_deleted {
            deleted.push(entity.id);
        } else {
            let (Some(encrypted_data), Some(header)) = (&entity.encrypted_data, &entity.header)
            else {
                return Err(Error::InvalidDiff("live entity without encrypted data"));
            };
            let key = key.ok_or(Error::MissingKey)?;
            let data = open_payload(entity_type, encrypted_data, header, key)?;
            updated.push(Entity {
                id: entity.id,
                user_id: entity.user_id,
                updated_at: entity.updated_at,
                data,
            });
        }
    }
    Ok(DiffPage {
        updated,
        deleted,
        cursor: diff.cursor,
        has_more: diff.has_more,
        wrapped_key,
    })
}

#[cfg(test)]
mod tests {
    use mockito::{Matcher, Server};
    use serde_json::json;

    use super::*;
    use crate::tests::test_session;
    use crate::wrap_key;

    fn tombstone(id: &str, updated_at: i64) -> RawEntity {
        RawEntity {
            id: id.to_owned(),
            user_id: 7,
            encrypted_data: None,
            header: None,
            is_deleted: true,
            updated_at,
        }
    }

    #[test]
    fn empty_page_keeps_cursor() {
        let diff = page(Vec::new(), 42, 500).unwrap();
        assert!(diff.entities.is_empty());
        assert_eq!(diff.cursor, 42);
        assert!(!diff.has_more);
    }

    #[test]
    fn short_page_advances_to_newest() {
        let diff = page(vec![tombstone("a", 15), tombstone("b", 25)], 10, 500).unwrap();
        assert_eq!(diff.cursor, 25);
        assert!(!diff.has_more);
    }

    #[test]
    fn full_or_tied_page_advances_to_newest() {
        let full = (1..=500)
            .map(|stamp| tombstone(&stamp.to_string(), stamp))
            .collect();
        let diff = page(full, 0, 500).unwrap();
        assert!(diff.has_more);
        assert_eq!(diff.cursor, 500);

        let over_limit_tied = (1..=499)
            .chain([1000, 1000])
            .enumerate()
            .map(|(index, stamp)| tombstone(&index.to_string(), stamp))
            .collect();
        let diff = page(over_limit_tied, 0, 500).unwrap();
        assert!(diff.has_more);
        assert_eq!(diff.cursor, 1000);

        let single_timestamp = (0..500)
            .map(|index| tombstone(&index.to_string(), 7))
            .collect();
        let diff = page(single_timestamp, 0, 500).unwrap();
        assert!(diff.has_more);
        assert_eq!(diff.cursor, 7);
    }

    #[test]
    fn rejects_stale_row() {
        assert!(matches!(
            page(vec![tombstone("a", 10)], 10, 500),
            Err(Error::InvalidDiff(_))
        ));
    }

    #[tokio::test]
    async fn update_maps_409_to_conflict() {
        let mut server = Server::new_async().await;
        let mock = server
            .mock("PUT", "/user-entity/entity")
            .with_status(409)
            .expect(1)
            .create_async()
            .await;
        let master = Key::generate();
        let cached = wrap_key(&Key::generate(), &master);
        let session = test_session(server.url(), master);
        let err = update(
            &session,
            EntityType::LibraryShare,
            "ls_7_8",
            "{}",
            Some(10),
            Some(&cached),
        )
        .await
        .err()
        .unwrap();
        assert!(matches!(err, Error::Conflict));
        mock.assert_async().await;
    }

    #[test]
    fn round_trips_plain_and_gzipped_payloads() {
        let key = Key::generate();
        for entity_type in [
            EntityType::Location,
            EntityType::CGroup,
            EntityType::LibraryShare,
        ] {
            let plaintext = r#"{"name":"Ada"}"#;
            let sealed = seal_payload(entity_type, plaintext, &key).unwrap();
            let opened =
                open_payload(entity_type, &sealed.encrypted_data, &sealed.header, &key).unwrap();
            assert_eq!(opened, plaintext, "{entity_type:?}");
        }
        let plain = seal_payload(EntityType::Location, r#"{"x":1}"#, &key).unwrap();
        assert!(
            open_payload(
                EntityType::CGroup,
                &plain.encrypted_data,
                &plain.header,
                &key
            )
            .is_err()
        );
    }

    #[test]
    fn invalid_utf8_debug_does_not_leak_payload() {
        let key = Key::generate();
        let mut bytes = b"secret-prefix-".to_vec();
        bytes.push(0xff);
        let sealed = seal_bytes(&bytes, &key).unwrap();
        let err = open_payload(
            EntityType::Location,
            &sealed.encrypted_data,
            &sealed.header,
            &key,
        )
        .unwrap_err();
        assert!(matches!(err, Error::InvalidUtf8(_)));
        assert!(!format!("{err:?}").contains("secret-prefix"));
    }

    #[tokio::test]
    async fn diff_skips_key_for_deletions_and_reports_missing_key() {
        let mut server = Server::new_async().await;
        let session = test_session(server.url(), Key::generate());

        let del_mock = server
            .mock("GET", "/user-entity/entity/diff")
            .match_query(Matcher::AllOf(vec![
                Matcher::UrlEncoded("sinceTime".into(), "0".into()),
                Matcher::UrlEncoded("limit".into(), "500".into()),
                Matcher::UrlEncoded("type".into(), "cgroup".into()),
            ]))
            .with_status(200)
            .with_body(
                json!({
                    "diff": [{"id": "p1", "userID": 7, "isDeleted": true, "updatedAt": 5}]
                })
                .to_string(),
            )
            .expect(1)
            .create_async()
            .await;

        let page = diff(&session, EntityType::CGroup, 0, None).await.unwrap();
        assert_eq!(page.deleted, ["p1"]);
        assert!(page.updated.is_empty());
        assert!(page.wrapped_key.is_none());
        del_mock.assert_async().await;
        del_mock.remove_async().await;

        let live_mock = server
            .mock("GET", "/user-entity/entity/diff")
            .match_query(Matcher::AllOf(vec![
                Matcher::UrlEncoded("sinceTime".into(), "5".into()),
                Matcher::UrlEncoded("limit".into(), "500".into()),
                Matcher::UrlEncoded("type".into(), "cgroup".into()),
            ]))
            .with_status(200)
            .with_body(
                json!({
                    "diff": [{"id": "p2", "userID": 7, "encryptedData": "abc", "header": "def", "isDeleted": false, "updatedAt": 6}]
                })
                .to_string(),
            )
            .expect(1)
            .create_async()
            .await;
        let key_mock = server
            .mock("GET", "/user-entity/key")
            .match_query(Matcher::UrlEncoded("type".into(), "cgroup".into()))
            .with_status(404)
            .expect(1)
            .create_async()
            .await;

        let err = diff(&session, EntityType::CGroup, 5, None)
            .await
            .unwrap_err();
        assert!(matches!(err, Error::MissingKey));
        live_mock.assert_async().await;
        key_mock.assert_async().await;
    }

    #[tokio::test]
    async fn diff_all_live_paginates_and_reuses_discovered_key() {
        let mut server = Server::new_async().await;
        let master = Key::generate();
        let entity_key = Key::generate();
        let wrapped = wrap_key(&entity_key, &master);
        let session = test_session(server.url(), master);

        let sealed = |text: &str| seal_payload(EntityType::Location, text, &entity_key).unwrap();
        let page1_entities: Vec<_> = (1..=500)
            .map(|i| {
                let s = sealed(&format!(r#"{{"i":{i}}}"#));
                json!({
                    "id": format!("e{i}"),
                    "userID": 7,
                    "encryptedData": s.encrypted_data,
                    "header": s.header,
                    "isDeleted": false,
                    "updatedAt": i,
                })
            })
            .collect();
        let s501 = sealed(r#"{"i":501}"#);

        let key_mock = server
            .mock("GET", "/user-entity/key")
            .match_query(Matcher::UrlEncoded("type".into(), "location".into()))
            .with_status(200)
            .with_body(
                json!({
                    "userID": 7,
                    "type": "location",
                    "encryptedKey": wrapped.encrypted_key,
                    "header": wrapped.header,
                    "createdAt": 1
                })
                .to_string(),
            )
            .expect(1)
            .create_async()
            .await;
        let p1_mock = server
            .mock("GET", "/user-entity/entity/diff")
            .match_query(Matcher::AllOf(vec![
                Matcher::UrlEncoded("sinceTime".into(), "0".into()),
                Matcher::UrlEncoded("limit".into(), "500".into()),
                Matcher::UrlEncoded("type".into(), "location".into()),
            ]))
            .with_status(200)
            .with_body(json!({ "diff": page1_entities }).to_string())
            .expect(1)
            .create_async()
            .await;
        let p2_mock = server
            .mock("GET", "/user-entity/entity/diff")
            .match_query(Matcher::AllOf(vec![
                Matcher::UrlEncoded("sinceTime".into(), "500".into()),
                Matcher::UrlEncoded("limit".into(), "500".into()),
                Matcher::UrlEncoded("type".into(), "location".into()),
            ]))
            .with_status(200)
            .with_body(
                json!({
                    "diff": [
                        {"id": "e1", "userID": 7, "isDeleted": true, "updatedAt": 501},
                        {
                            "id": "e501",
                            "userID": 7,
                            "encryptedData": s501.encrypted_data,
                            "header": s501.header,
                            "isDeleted": false,
                            "updatedAt": 502
                        }
                    ]
                })
                .to_string(),
            )
            .expect(1)
            .create_async()
            .await;

        let (live, discovered) = diff_all_live(&session, EntityType::Location, None)
            .await
            .unwrap();
        assert_eq!(discovered, Some(wrapped));
        assert_eq!(live.len(), 500);
        assert!(!live.contains_key("e1"));
        assert!(live.contains_key("e501"));

        key_mock.assert_async().await;
        p1_mock.assert_async().await;
        p2_mock.assert_async().await;
    }

    #[test]
    fn decrypt_page_rejects_live_entity_without_encrypted_data() {
        let key = Key::generate();
        let raw = RawDiffPage {
            entities: vec![RawEntity {
                id: "p1".to_owned(),
                user_id: 7,
                encrypted_data: None,
                header: Some("def".to_owned()),
                is_deleted: false,
                updated_at: 5,
            }],
            cursor: 5,
            has_more: false,
        };
        assert!(matches!(
            decrypt_page(EntityType::CGroup, raw, Some(&key), None),
            Err(Error::InvalidDiff(_))
        ));
    }
}
