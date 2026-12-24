uniffi::setup_scaffolding!("ente_auth_watch");

use std::sync::Arc;

use ente_auth::watch;
use zeroize::Zeroizing;

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum WatchError {
    #[error("invalid watch data")]
    InvalidData,
}

impl From<watch::Error> for WatchError {
    fn from(_: watch::Error) -> Self {
        Self::InvalidData
    }
}

#[derive(uniffi::Record)]
pub struct Entry {
    pub id: String,
    pub issuer: String,
    pub account: String,
    pub period: u32,
    pub pinned: bool,
    pub tags: Vec<String>,
}

#[derive(uniffi::Object)]
pub struct Codes(watch::Snapshot);

#[uniffi::export]
impl Codes {
    pub fn entries(&self) -> Vec<Entry> {
        self.0
            .entries
            .iter()
            .map(|entry| Entry {
                id: entry.id.clone(),
                issuer: entry.issuer.clone(),
                account: entry.account.clone(),
                period: entry.generator.period(),
                pinned: entry.pinned,
                tags: entry.tags.clone(),
            })
            .collect()
    }

    pub fn code(&self, id: &str, unix_seconds: u64) -> Option<String> {
        self.0.code(id, unix_seconds)
    }
}

#[derive(uniffi::Record)]
pub struct WatchRead {
    pub enrolled: bool,
    pub has_envelope: bool,
    pub invalid_incoming: bool,
    pub codes: Arc<Codes>,
    pub store: Option<Vec<u8>>,
    pub remove_envelope: bool,
    pub remove_key: bool,
    pub status: Vec<u8>,
}

#[uniffi::export]
pub fn generate_key() -> Vec<u8> {
    watch::generate_key().0
}

#[uniffi::export]
pub fn read_watch(
    key: Option<Vec<u8>>,
    stored: Option<Vec<u8>>,
    incoming: Vec<Vec<u8>>,
) -> Result<WatchRead, WatchError> {
    let key = key.map(Zeroizing::new);
    let incoming: Vec<&[u8]> = incoming.iter().map(Vec::as_slice).collect();
    let read = watch::read(
        key.as_deref().map(Vec::as_slice),
        stored.as_deref(),
        &incoming,
    )?;
    Ok(WatchRead {
        enrolled: read.enrollment.is_some(),
        has_envelope: read.receipt.is_some(),
        invalid_incoming: read.invalid_incoming,
        status: read.status()?,
        codes: Arc::new(Codes(read.snapshot)),
        store: read.store,
        remove_envelope: read.remove_envelope,
        remove_key: read.remove_key,
    })
}

#[uniffi::export]
pub fn storage_failed_status() -> Vec<u8> {
    watch::storage_failed_status()
}

#[uniffi::export]
pub fn format_code(code: String) -> String {
    watch::format_code(&code)
}

#[cfg(test)]
mod tests {
    use super::*;

    const SNAPSHOT: &[u8] = br#"{"entries":[{"id":"7","issuer":"Ente","account":"a","secret":"MTIzNDU2Nzg5MDEyMzQ1Njc4OTA=","generator":"totp","algorithm":"sha1","digits":6,"period":30,"pinned":false,"tags":[]}]}"#;

    #[test]
    fn reads_and_stores_through_the_binding() {
        let key = generate_key();
        let read = read_watch(Some(key.clone()), None, vec![]).unwrap();
        assert!(read.enrolled && !read.has_envelope);
        let seen = vec![watch::SeenStatus {
            connected: true,
            data: read.status,
        }];
        let phone = watch::refresh(None, "e", &seen).unwrap();
        let id = phone.request_id.unwrap();
        let phone = watch::approve(phone.record.as_deref(), "e", &seen, &id).unwrap();
        let snapshot = watch::Snapshot::decode(SNAPSHOT).unwrap();
        let phone =
            watch::publish(phone.record.as_deref(), "e", &seen, &snapshot, &id, "e").unwrap();

        let read = read_watch(Some(key), None, vec![phone.envelope.unwrap()]).unwrap();
        assert!(read.store.is_some() && read.has_envelope && !read.invalid_incoming);
        let entries = read.codes.entries();
        assert_eq!((entries[0].id.as_str(), entries[0].period), ("7", 30));
        assert_eq!(read.codes.code("7", 59).as_deref(), Some("287082"));
    }
}
