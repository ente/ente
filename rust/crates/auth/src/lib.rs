pub mod backup;
pub mod code;
#[cfg(feature = "import")]
pub mod import;
pub mod record;

use ente_core::{
    Session, b64,
    crypto::{self, Key, Nonce, secretbox},
    http, otp,
};
use serde::{Deserialize, Serialize};
use serde_json::json;
use uuid::Uuid;
use zeroize::Zeroizing;

pub const PAGE_SIZE: usize = 5000;

#[derive(thiserror::Error, Debug)]
pub enum Error {
    #[error(transparent)]
    Http(#[from] http::Error),
    #[error(transparent)]
    Crypto(#[from] crypto::Error),
    #[error(transparent)]
    Otp(#[from] otp::Error),
    #[error("invalid Auth base64 encoding")]
    Base64(#[from] b64::DecodeError),
    #[error("unreadable Auth record")]
    InvalidRecord,
    #[error("invalid Auth code parameters")]
    InvalidCodeParameters,
    #[error("HOTP code generation is not supported yet")]
    UnsupportedHotp,
    #[error("invalid encrypted Auth export")]
    InvalidBackup,
    #[error("unsupported Auth export version")]
    UnsupportedVersion,
    #[error("invalid Auth diff: {0}")]
    InvalidDiff(&'static str),
}

pub type Result<T> = std::result::Result<T, Error>;

#[derive(Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct WrappedKey {
    pub encrypted_key: String,
    pub header: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Entity {
    pub id: Uuid,
    pub created_at: i64,
    pub updated_at: i64,
    pub is_deleted: bool,
    pub encrypted_data: Option<String>,
    pub header: Option<String>,
}

pub async fn fetch_key(session: &Session) -> Result<Option<WrappedKey>> {
    Ok(http::retry(|| async {
        let response = session.api.get("/authenticator/key").send().await?;
        if response.status() == 404 {
            return Ok(None);
        }
        response.error_for_code().await?.json().await.map(Some)
    })
    .await?)
}

pub struct DiffPage {
    pub entities: Vec<Entity>,
    pub next_cursor: i64,
    pub has_more: bool,
    pub server_time: Option<i64>,
}

pub async fn create_key(session: &Session, key: &WrappedKey) -> Result<()> {
    session
        .api
        .post("/authenticator/key")
        .json(key)
        .send()
        .await?
        .error_for_code()
        .await?;
    Ok(())
}

pub async fn diff(session: &Session, since: i64) -> Result<DiffPage> {
    #[derive(Deserialize)]
    struct Response {
        diff: Vec<Entity>,
        timestamp: Option<i64>,
    }
    let response: Response = http::retry(|| async {
        session
            .api
            .get("/authenticator/entity/diff")
            .query(&[("sinceTime", since), ("limit", PAGE_SIZE as i64)])
            .send()
            .await?
            .error_for_code()
            .await?
            .json()
            .await
    })
    .await?;
    page(response.diff, since, PAGE_SIZE, response.timestamp)
}

fn page(
    entities: Vec<Entity>,
    since: i64,
    limit: usize,
    server_time: Option<i64>,
) -> Result<DiffPage> {
    if entities.iter().any(|entity| entity.updated_at <= since) {
        return Err(Error::InvalidDiff("entity is not newer than the cursor"));
    }
    let has_more = entities.len() >= limit;
    let next_cursor = match entities.iter().map(|entity| entity.updated_at).max() {
        None => since,
        Some(newest) if !has_more => newest,
        Some(newest) if entities.iter().all(|entity| entity.updated_at == newest) => {
            return Err(Error::InvalidDiff("a full page shares one timestamp"));
        }
        Some(newest) => newest - 1,
    };
    Ok(DiffPage {
        entities,
        next_cursor,
        has_more,
        server_time,
    })
}

pub async fn create_entity(session: &Session, encrypted_data: &str, header: &str) -> Result<Uuid> {
    #[derive(Deserialize)]
    struct Created {
        id: Uuid,
    }
    let created: Created = session
        .api
        .post("/authenticator/entity")
        .json(&json!({"encryptedData": encrypted_data, "header": header}))
        .send()
        .await?
        .error_for_code()
        .await?
        .json()
        .await?;
    Ok(created.id)
}

pub async fn update_entity(
    session: &Session,
    id: Uuid,
    encrypted_data: &str,
    header: &str,
) -> Result<()> {
    Ok(http::retry(|| async {
        session
            .api
            .put("/authenticator/entity")
            .json(&json!({"id": id, "encryptedData": encrypted_data, "header": header}))
            .send()
            .await?
            .error_for_code()
            .await
            .map(drop)
    })
    .await?)
}

pub async fn delete_entity(session: &Session, id: Uuid) -> Result<()> {
    Ok(http::retry(|| async {
        session
            .api
            .delete("/authenticator/entity")
            .query(&[("id", id)])
            .send()
            .await?
            .error_for_code()
            .await
            .map(drop)
    })
    .await?)
}

pub fn open_key(wrapped: &WrappedKey, master_key: &Key) -> Result<Key> {
    let nonce = Nonce::try_from_slice(&b64::decode(&wrapped.header)?)?;
    let plaintext = Zeroizing::new(secretbox::decrypt(
        &b64::decode(&wrapped.encrypted_key)?,
        &nonce,
        master_key,
    )?);
    Ok(Key::try_from_slice(&plaintext)?)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tombstones(stamps: &[i64]) -> Vec<Entity> {
        stamps
            .iter()
            .map(|&updated_at| Entity {
                id: Uuid::nil(),
                created_at: 0,
                updated_at,
                is_deleted: true,
                encrypted_data: None,
                header: None,
            })
            .collect()
    }

    fn cursor(stamps: &[i64], since: i64) -> (i64, bool) {
        let page = page(tombstones(stamps), since, 4, None).unwrap();
        (page.next_cursor, page.has_more)
    }

    #[test]
    fn a_short_page_moves_the_cursor_to_its_newest_row() {
        assert_eq!(cursor(&[12, 30, 20], 10), (30, false));
        assert_eq!(cursor(&[], 42), (42, false));
    }

    #[test]
    fn a_full_page_rereads_its_newest_timestamp() {
        assert_eq!(cursor(&[1, 2, 3, 4], 0), (3, true));
        assert_eq!(cursor(&[1, 2, 3, 1000], 0), (999, true));
    }

    #[test]
    fn rows_at_or_before_the_cursor_or_a_tied_full_page_are_invalid() {
        for (stamps, since) in [(&[10][..], 10), (&[11, 9], 10), (&[7, 7, 7, 7], 0)] {
            assert!(matches!(
                page(tombstones(stamps), since, 4, None),
                Err(Error::InvalidDiff(_))
            ));
        }
    }
}
