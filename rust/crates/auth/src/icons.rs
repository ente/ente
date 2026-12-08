use ente_core::crypto::{self, Key, Nonce, aead, hash, kdf};
use ente_core::http::Http;
#[cfg(not(target_arch = "wasm32"))]
use futures_util::StreamExt as _;
use url::{Host, Url};

use crate::Result;

pub const DEFAULT_ICON_ENDPOINT: &str = "https://icons.ente-dev.com";
pub const MAX_ICON_BYTES: usize = 256 * 1024;
pub const DEFAULT_MAX_MEMORY_ENTRIES: usize = 200;
pub const DEFAULT_MAX_DISK_ENTRIES: usize = 300;
pub const DEFAULT_DISK_CACHE_TTL_SECS: u64 = 7 * 24 * 60 * 60;
pub const CACHE_ENVELOPE_VERSION: u8 = 1;
const CACHE_KEY_CONTEXT: &[u8; kdf::CONTEXT_BYTES] = b"iconcach";
const CACHE_FILENAME_SUBKEY_ID: u64 = 1;
const CACHE_CONTENT_SUBKEY_ID: u64 = 2;
pub const CACHE_ENVELOPE_HEADER_BYTES: usize = 1 + Nonce::BYTES + aead::TAG_BYTES;
pub const MAX_ENCRYPTED_ICON_BYTES: usize = CACHE_ENVELOPE_HEADER_BYTES + MAX_ICON_BYTES;

const RESERVED_TLDS: &[&str] = &[
    "local",
    "localhost",
    "internal",
    "arpa",
    "lan",
    "home",
    "corp",
    "intranet",
    "invalid",
    "test",
    "localdomain",
    "onion",
];

const SELF_LOOP_HOSTS: &[&str] = &["icons.ente.com", "icons.ente.io", "icons.ente-dev.com"];

pub fn extract_host(raw: &str) -> Option<String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() || trimmed.chars().any(char::is_whitespace) || trimmed.contains('@') {
        return None;
    }

    let parsed = if trimmed.contains("://") {
        Url::parse(trimmed).ok()?
    } else {
        Url::parse(&format!("https://{trimmed}")).ok()?
    };

    if parsed.port().is_some() || !parsed.username().is_empty() || parsed.password().is_some() {
        return None;
    }

    let Some(Host::Domain(domain)) = parsed.host() else {
        return None;
    };
    if domain.is_empty() || domain.len() > 253 {
        return None;
    }

    let labels: Vec<&str> = domain.split('.').collect();
    if labels.len() < 2 {
        return None;
    }
    for label in &labels {
        if !is_valid_ldh_label(label) {
            return None;
        }
    }

    let tld = labels.last().copied().unwrap_or_default();
    if tld.len() < 2 || tld.bytes().all(|b| b.is_ascii_digit()) || RESERVED_TLDS.contains(&tld) {
        return None;
    }
    if SELF_LOOP_HOSTS.contains(&domain) {
        return None;
    }

    Some(domain.to_owned())
}

fn is_valid_ldh_label(label: &str) -> bool {
    let bytes = label.as_bytes();
    if bytes.is_empty() || bytes.len() > 63 {
        return false;
    }
    let Some((&first, rest)) = bytes.split_first() else {
        return false;
    };
    let last = rest.last().copied().unwrap_or(first);
    first.is_ascii_alphanumeric()
        && last.is_ascii_alphanumeric()
        && bytes
            .iter()
            .all(|b| b.is_ascii_alphanumeric() || *b == b'-')
}

pub fn icon_url(endpoint: &str, raw_host: &str) -> Option<String> {
    let host = extract_host(raw_host)?;
    let trimmed_endpoint = endpoint.trim();
    let parsed = Url::parse(trimmed_endpoint).ok()?;
    if !matches!(parsed.scheme(), "http" | "https")
        || parsed.host_str().is_none()
        || parsed.query().is_some()
        || parsed.fragment().is_some()
    {
        return None;
    }
    let base = trimmed_endpoint.trim_end_matches('/');
    Some(format!("{base}/v1/{host}"))
}

pub fn is_supported_image(bytes: &[u8]) -> bool {
    (6..=MAX_ICON_BYTES).contains(&bytes.len())
        && (bytes.starts_with(b"\x89PNG\r\n\x1a\n")
            || (bytes.len() >= 12 && bytes.starts_with(b"RIFF") && &bytes[8..12] == b"WEBP")
            || bytes.starts_with(&[0xff, 0xd8, 0xff])
            || bytes.starts_with(b"GIF87a")
            || bytes.starts_with(b"GIF89a"))
}

pub async fn fetch(http: &Http, endpoint: &str, raw_host: &str) -> Result<Option<Vec<u8>>> {
    let Some(url) = icon_url(endpoint, raw_host) else {
        return Ok(None);
    };

    let response = http.get(&url).send().await?;
    match response.status() {
        400 | 404 => Ok(None),
        200 => {
            let ok = response.error_for_status()?;
            let Some(bytes) = read_bounded_bytes(ok).await? else {
                return Ok(None);
            };
            Ok(is_supported_image(&bytes).then_some(bytes))
        }
        _ => match response.error_for_status() {
            Err(err) => Err(err.into()),
            Ok(_) => Ok(None),
        },
    }
}

#[cfg(not(target_arch = "wasm32"))]
async fn read_bounded_bytes(ok: ente_core::http::SuccessResponse) -> Result<Option<Vec<u8>>> {
    let mut stream = ok.bytes_stream();
    let mut bytes = Vec::new();
    while let Some(chunk) = stream.next().await {
        let chunk = chunk?;
        if bytes.len().saturating_add(chunk.len()) > MAX_ICON_BYTES {
            return Ok(None);
        }
        bytes.extend_from_slice(&chunk);
    }
    Ok(Some(bytes))
}

#[cfg(target_arch = "wasm32")]
async fn read_bounded_bytes(ok: ente_core::http::SuccessResponse) -> Result<Option<Vec<u8>>> {
    let bytes = ok.bytes().await?;
    if bytes.len() > MAX_ICON_BYTES {
        return Ok(None);
    }
    Ok(Some(bytes))
}

fn derive_subkey(cache_key: &Key, subkey_id: u64) -> Result<Key> {
    let subkey = kdf::derive_subkey(cache_key, Key::BYTES, subkey_id, CACHE_KEY_CONTEXT)?;
    Ok(Key::try_from(subkey)?)
}

fn cache_aad(host: &str) -> Vec<u8> {
    format!("ente-auth-icon-cache:v1:{host}").into_bytes()
}

fn encode_hex(bytes: &[u8]) -> String {
    const HEX: &[u8; 16] = b"0123456789abcdef";
    let mut out = String::with_capacity(bytes.len() * 2);
    for &b in bytes {
        out.push(HEX[(b >> 4) as usize] as char);
        out.push(HEX[(b & 0x0f) as usize] as char);
    }
    out
}

fn cache_filename_with_key(filename_key: &Key, host: &str) -> Result<String> {
    let digest = hash::hash(host.as_bytes(), Some(32), Some(filename_key.as_bytes()))?;
    Ok(format!("{}.enc", encode_hex(&digest)))
}

fn encrypt_with_key(content_key: &Key, host: &str, plaintext: &[u8]) -> Result<Vec<u8>> {
    if !is_supported_image(plaintext) {
        return Err(crypto::Error::EncryptionFailed.into());
    }
    let mut buffer = plaintext.to_vec();
    let (nonce, tag) = aead::encrypt_detached(&mut buffer, &cache_aad(host), content_key)?;

    let mut envelope = Vec::with_capacity(CACHE_ENVELOPE_HEADER_BYTES + buffer.len());
    envelope.push(CACHE_ENVELOPE_VERSION);
    envelope.extend_from_slice(nonce.as_bytes());
    envelope.extend_from_slice(&tag);
    envelope.extend_from_slice(&buffer);
    Ok(envelope)
}

fn decrypt_with_key(content_key: &Key, host: &str, envelope: &[u8]) -> Result<Vec<u8>> {
    if envelope.len() <= CACHE_ENVELOPE_HEADER_BYTES || envelope.len() > MAX_ENCRYPTED_ICON_BYTES {
        return Err(crypto::Error::DecryptionFailed.into());
    }
    let Some((&CACHE_ENVELOPE_VERSION, rest)) = envelope.split_first() else {
        return Err(crypto::Error::DecryptionFailed.into());
    };
    let Some((nonce_slice, rest)) = rest.split_at_checked(Nonce::BYTES) else {
        return Err(crypto::Error::DecryptionFailed.into());
    };
    let Some((tag_slice, ciphertext)) = rest.split_at_checked(aead::TAG_BYTES) else {
        return Err(crypto::Error::DecryptionFailed.into());
    };

    let nonce = Nonce::try_from_slice(nonce_slice)?;
    let tag: aead::Tag = tag_slice
        .try_into()
        .map_err(|_| crypto::Error::DecryptionFailed)?;

    let mut buffer = ciphertext.to_vec();
    aead::decrypt_detached(&mut buffer, &cache_aad(host), &tag, &nonce, content_key)?;
    if !is_supported_image(&buffer) {
        return Err(crypto::Error::DecryptionFailed.into());
    }
    Ok(buffer)
}

pub fn cache_filename(cache_key: &Key, raw_host: &str) -> Result<Option<String>> {
    let Some(host) = extract_host(raw_host) else {
        return Ok(None);
    };
    let filename_key = derive_subkey(cache_key, CACHE_FILENAME_SUBKEY_ID)?;
    cache_filename_with_key(&filename_key, &host).map(Some)
}

pub fn encrypt_cached_icon(cache_key: &Key, raw_host: &str, plaintext: &[u8]) -> Result<Vec<u8>> {
    let Some(host) = extract_host(raw_host) else {
        return Err(crypto::Error::EncryptionFailed.into());
    };
    let content_key = derive_subkey(cache_key, CACHE_CONTENT_SUBKEY_ID)?;
    encrypt_with_key(&content_key, &host, plaintext)
}

pub fn decrypt_cached_icon(cache_key: &Key, raw_host: &str, envelope: &[u8]) -> Result<Vec<u8>> {
    let Some(host) = extract_host(raw_host) else {
        return Err(crypto::Error::DecryptionFailed.into());
    };
    let content_key = derive_subkey(cache_key, CACHE_CONTENT_SUBKEY_ID)?;
    decrypt_with_key(&content_key, &host, envelope)
}

#[cfg(not(target_arch = "wasm32"))]
mod native_cache {
    use std::collections::{HashMap, HashSet, VecDeque};
    use std::fs;
    use std::path::{Path, PathBuf};
    use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
    use std::time::{Duration, SystemTime};

    use ente_core::crypto::Key;
    use ente_core::http::Http;
    use tokio::sync::OnceCell;

    use super::{
        CACHE_CONTENT_SUBKEY_ID, CACHE_FILENAME_SUBKEY_ID, DEFAULT_DISK_CACHE_TTL_SECS,
        DEFAULT_ICON_ENDPOINT, DEFAULT_MAX_DISK_ENTRIES, DEFAULT_MAX_MEMORY_ENTRIES,
        cache_filename_with_key, decrypt_with_key, derive_subkey, encrypt_with_key, extract_host,
        fetch as fetch_http,
    };

    pub struct IconCacheConfig {
        pub endpoint: String,
        pub cache_dir: Option<PathBuf>,
        pub cache_key: Option<Key>,
        pub max_memory_entries: usize,
        pub max_disk_entries: usize,
        pub disk_ttl: Duration,
    }

    impl Default for IconCacheConfig {
        fn default() -> Self {
            Self {
                endpoint: DEFAULT_ICON_ENDPOINT.to_owned(),
                cache_dir: None,
                cache_key: None,
                max_memory_entries: DEFAULT_MAX_MEMORY_ENTRIES,
                max_disk_entries: DEFAULT_MAX_DISK_ENTRIES,
                disk_ttl: Duration::from_secs(DEFAULT_DISK_CACHE_TTL_SECS),
            }
        }
    }

    #[derive(Default)]
    struct CacheState {
        generation: u64,
        lru: VecDeque<(String, Vec<u8>)>,
        missing: HashSet<String>,
        in_flight: HashMap<String, Arc<OnceCell<Option<Vec<u8>>>>>,
    }

    impl CacheState {
        fn get_memory(&mut self, host: &str) -> Option<Vec<u8>> {
            let pos = self.lru.iter().position(|(h, _)| h == host)?;
            let entry = self.lru.remove(pos)?;
            let bytes = entry.1.clone();
            self.lru.push_back(entry);
            Some(bytes)
        }

        fn put_memory(&mut self, host: &str, bytes: &[u8], max_entries: usize) {
            self.missing.remove(host);
            if let Some(pos) = self.lru.iter().position(|(h, _)| h == host) {
                self.lru.remove(pos);
            }
            if max_entries == 0 {
                return;
            }
            while self.lru.len() >= max_entries {
                self.lru.pop_front();
            }
            self.lru.push_back((host.to_owned(), bytes.to_vec()));
        }
    }

    struct DiskEntry {
        bytes: Vec<u8>,
        is_fresh: bool,
    }

    struct DiskCache {
        dir: PathBuf,
        filename_key: Key,
        content_key: Key,
        max_entries: usize,
        ttl: Duration,
    }

    impl DiskCache {
        fn new(dir: PathBuf, key: &Key, max_entries: usize, ttl: Duration) -> Option<Self> {
            let filename_key = derive_subkey(key, CACHE_FILENAME_SUBKEY_ID).ok()?;
            let content_key = derive_subkey(key, CACHE_CONTENT_SUBKEY_ID).ok()?;
            Some(Self {
                dir,
                filename_key,
                content_key,
                max_entries,
                ttl,
            })
        }

        fn path(&self, host: &str) -> Option<PathBuf> {
            cache_filename_with_key(&self.filename_key, host)
                .ok()
                .map(|name| self.dir.join(name))
        }

        fn delete(&self, host: &str) {
            if let Some(path) = self.path(host) {
                let _ = fs::remove_file(path);
            }
        }

        fn read(&self, host: &str) -> Option<DiskEntry> {
            let path = self.path(host)?;
            let meta = fs::metadata(&path).ok()?;
            if !meta.is_file() {
                return None;
            }
            let is_fresh = meta.modified().ok().is_none_or(|modified| {
                SystemTime::now()
                    .duration_since(modified)
                    .map_or(true, |age| age <= self.ttl)
            });
            let envelope = fs::read(&path).ok()?;
            if let Ok(bytes) = decrypt_with_key(&self.content_key, host, &envelope) {
                return Some(DiskEntry { bytes, is_fresh });
            }
            let _ = fs::remove_file(&path);
            None
        }

        fn write(&self, host: &str, bytes: &[u8]) {
            let Some(path) = self.path(host) else {
                return;
            };
            let Ok(envelope) = encrypt_with_key(&self.content_key, host, bytes) else {
                return;
            };
            if fs::create_dir_all(&self.dir).is_err() {
                return;
            }
            if fs::write(path, envelope).is_ok() {
                self.prune();
            }
        }

        fn prune(&self) {
            let Ok(entries) = fs::read_dir(&self.dir) else {
                return;
            };
            let mut dated: Vec<(PathBuf, SystemTime)> = entries
                .filter_map(|entry| {
                    let entry = entry.ok()?;
                    let meta = entry.metadata().ok()?;
                    meta.is_file().then(|| {
                        (
                            entry.path(),
                            meta.modified().unwrap_or(SystemTime::UNIX_EPOCH),
                        )
                    })
                })
                .collect();
            if dated.len() <= self.max_entries {
                return;
            }
            dated.sort_by_key(|(_, modified)| *modified);
            let excess = dated.len() - self.max_entries;
            for (path, _) in dated.into_iter().take(excess) {
                let _ = fs::remove_file(path);
            }
        }
    }

    pub struct IconCache {
        http: Http,
        endpoint: String,
        cache_dir: Option<PathBuf>,
        disk: Option<DiskCache>,
        max_memory_entries: usize,
        state: Mutex<CacheState>,
    }

    impl IconCache {
        pub fn new(http: Http, config: IconCacheConfig) -> Self {
            let disk = match (&config.cache_dir, &config.cache_key) {
                (Some(dir), Some(key)) => {
                    DiskCache::new(dir.clone(), key, config.max_disk_entries, config.disk_ttl)
                }
                _ => None,
            };
            Self {
                http,
                endpoint: config.endpoint,
                cache_dir: config.cache_dir,
                disk,
                max_memory_entries: config.max_memory_entries,
                state: Mutex::new(CacheState::default()),
            }
        }

        fn lock_state(&self) -> MutexGuard<'_, CacheState> {
            self.state.lock().unwrap_or_else(PoisonError::into_inner)
        }

        pub fn get_cached(&self, raw_host: &str) -> Option<Vec<u8>> {
            let host = extract_host(raw_host)?;
            self.lock_state().get_memory(&host)
        }

        pub fn is_known_missing(&self, raw_host: &str) -> bool {
            extract_host(raw_host).is_some_and(|host| self.lock_state().missing.contains(&host))
        }

        pub fn clear_memory(&self) {
            let mut state = self.lock_state();
            state.generation = state.generation.wrapping_add(1);
            state.lru.clear();
            state.missing.clear();
            state.in_flight.clear();
        }

        pub fn clear_all(&self) {
            self.clear_memory();
            if let Some(dir) = &self.cache_dir {
                clear_cache_dir(dir);
            }
        }

        pub async fn fetch(&self, raw_host: &str) -> Option<Vec<u8>> {
            let host = extract_host(raw_host)?;

            let (cell, generation) = {
                let mut state = self.lock_state();
                if let Some(bytes) = state.get_memory(&host) {
                    return Some(bytes);
                }
                if state.missing.contains(&host) {
                    return None;
                }
                let cell = state
                    .in_flight
                    .entry(host.clone())
                    .or_insert_with(|| Arc::new(OnceCell::new()))
                    .clone();
                (cell, state.generation)
            };

            let result = cell
                .get_or_init(|| async { self.fetch_and_cache(&host, generation).await })
                .await
                .clone();

            let mut state = self.lock_state();
            if state.generation == generation
                && state
                    .in_flight
                    .get(&host)
                    .is_some_and(|current| Arc::ptr_eq(current, &cell))
            {
                state.in_flight.remove(&host);
            }
            result
        }

        async fn fetch_and_cache(&self, host: &str, generation: u64) -> Option<Vec<u8>> {
            let disk_entry = self.disk.as_ref().and_then(|d| d.read(host));
            if let Some(ref entry) = disk_entry
                && entry.is_fresh
            {
                let mut state = self.lock_state();
                if state.generation == generation {
                    state.put_memory(host, &entry.bytes, self.max_memory_entries);
                }
                return Some(entry.bytes.clone());
            }

            match fetch_http(&self.http, &self.endpoint, host).await {
                Ok(Some(bytes)) => {
                    let should_persist = {
                        let mut state = self.lock_state();
                        if state.generation == generation {
                            state.put_memory(host, &bytes, self.max_memory_entries);
                            true
                        } else {
                            false
                        }
                    };
                    if should_persist && let Some(ref disk) = self.disk {
                        disk.write(host, &bytes);
                    }
                    Some(bytes)
                }
                Ok(None) => {
                    let should_delete = {
                        let mut state = self.lock_state();
                        if state.generation == generation {
                            state.missing.insert(host.to_owned());
                            true
                        } else {
                            false
                        }
                    };
                    if should_delete && let Some(ref disk) = self.disk {
                        disk.delete(host);
                    }
                    None
                }
                Err(_) => {
                    if let Some(entry) = disk_entry {
                        let mut state = self.lock_state();
                        if state.generation == generation {
                            state.put_memory(host, &entry.bytes, self.max_memory_entries);
                        }
                        return Some(entry.bytes);
                    }
                    None
                }
            }
        }
    }
    pub fn clear_cache_dir(cache_dir: &Path) {
        let _ = fs::remove_dir_all(cache_dir);
    }
}

#[cfg(not(target_arch = "wasm32"))]
pub use native_cache::{IconCache, IconCacheConfig, clear_cache_dir};

#[cfg(test)]
mod tests {
    use super::*;

    const SAMPLE_PNG: &[u8] = &[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 13];
    const SAMPLE_WEBP: &[u8] = b"RIFF\x10\x00\x00\x00WEBP";
    const SAMPLE_JPEG: &[u8] = &[0xff, 0xd8, 0xff, 0xe0, 0x00, 0x10];
    const SAMPLE_GIF: &[u8] = b"GIF89a\x01\x00";

    #[test]
    fn extract_host_normalizes_and_validates() {
        assert_eq!(extract_host("GitHub.com"), Some("github.com".into()));
        assert_eq!(extract_host("ente.io"), Some("ente.io".into()));
        assert_eq!(
            extract_host("https://Accounts.Google.com/signin?x=1"),
            Some("accounts.google.com".into())
        );
        assert_eq!(
            extract_host("bücher.example"),
            Some("xn--bcher-kva.example".into())
        );

        for invalid in [
            "",
            "   ",
            "ente",
            "example.c",
            "My Service",
            "alice@example.com",
            "https://user@example.com",
            "https://example.com:8443/login",
            "127.0.0.1",
            "[::1]",
            "service.local",
            "db.internal",
            "host.123",
            "icons.ente.com",
            "icons.ente.io",
            "icons.ente-dev.com",
        ] {
            assert_eq!(extract_host(invalid), None, "expected None for {invalid}");
        }
    }

    #[test]
    fn is_supported_image_accepts_raster_and_rejects_others() {
        assert!(is_supported_image(SAMPLE_PNG));
        assert!(is_supported_image(SAMPLE_WEBP));
        assert!(is_supported_image(SAMPLE_JPEG));
        assert!(is_supported_image(SAMPLE_GIF));

        assert!(!is_supported_image(b""));
        assert!(!is_supported_image(b"<svg></svg>"));
        assert!(!is_supported_image(b"<html>404</html>"));
        assert!(!is_supported_image(&[0, 0, 1, 0, 1, 0, 16, 16]));

        let mut big = Vec::with_capacity(MAX_ICON_BYTES + 1);
        big.extend_from_slice(&[0xff, 0xd8, 0xff, 0xe0]);
        big.resize(MAX_ICON_BYTES + 1, 0);
        assert!(!is_supported_image(&big));
    }

    #[tokio::test]
    async fn fetch_handles_success_missing_error_and_oversized() {
        let mut server = mockito::Server::new_async().await;
        let http = match Http::new() {
            Ok(http) => http,
            Err(err) => panic!("Http::new failed: {err}"),
        };

        let ok_mock = server
            .mock("GET", "/v1/ente.io")
            .with_status(200)
            .with_header("content-type", "image/png")
            .with_body(SAMPLE_PNG)
            .create_async()
            .await;

        let fetched = match fetch(&http, &server.url(), "https://Ente.io/app").await {
            Ok(value) => value,
            Err(err) => panic!("fetch failed: {err}"),
        };
        assert_eq!(fetched.as_deref(), Some(SAMPLE_PNG));
        ok_mock.assert_async().await;

        let missing_mock = server
            .mock("GET", "/v1/missing.example")
            .with_status(404)
            .create_async()
            .await;
        let missing = match fetch(&http, &server.url(), "missing.example").await {
            Ok(value) => value,
            Err(err) => panic!("404 should return Ok(None): {err}"),
        };
        assert_eq!(missing, None);
        missing_mock.assert_async().await;

        let html_mock = server
            .mock("GET", "/v1/html.example")
            .with_status(200)
            .with_body("<html>not an image</html>")
            .create_async()
            .await;
        let bad_mime = match fetch(&http, &server.url(), "html.example").await {
            Ok(value) => value,
            Err(err) => panic!("non-image 200 should return Ok(None): {err}"),
        };
        assert_eq!(bad_mime, None);
        html_mock.assert_async().await;

        let mut too_big = SAMPLE_PNG.to_vec();
        too_big.resize(MAX_ICON_BYTES + 1, 0);
        let big_mock = server
            .mock("GET", "/v1/big.example")
            .with_status(200)
            .with_body(too_big)
            .create_async()
            .await;
        let oversized = match fetch(&http, &server.url(), "big.example").await {
            Ok(value) => value,
            Err(err) => panic!("oversized body should return Ok(None): {err}"),
        };
        assert_eq!(oversized, None);
        big_mock.assert_async().await;

        let err_mock = server
            .mock("GET", "/v1/down.example")
            .with_status(503)
            .create_async()
            .await;
        let err_res = fetch(&http, &server.url(), "down.example").await;
        assert!(err_res.is_err());
        err_mock.assert_async().await;
    }

    #[test]
    fn cache_filename_is_keyed_canonical_and_hex_encoded() {
        let key1 = Key::from_bytes([0x11; Key::BYTES]);
        let key2 = Key::from_bytes([0x22; Key::BYTES]);

        let name1 = match cache_filename(&key1, "Ente.io") {
            Ok(Some(name)) => name,
            other => panic!("expected filename, got {other:?}"),
        };
        let canonical = match cache_filename(&key1, "https://ente.io/login") {
            Ok(Some(name)) => name,
            other => panic!("expected canonical filename, got {other:?}"),
        };
        assert_eq!(name1, canonical);
        assert_eq!(name1.len(), 68);
        assert!(name1.ends_with(".enc"));
        assert!(
            name1[..64]
                .bytes()
                .all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
        );

        let other_host = match cache_filename(&key1, "github.com") {
            Ok(Some(name)) => name,
            other => panic!("expected filename, got {other:?}"),
        };
        assert_ne!(name1, other_host);

        let other_key = match cache_filename(&key2, "ente.io") {
            Ok(Some(name)) => name,
            other => panic!("expected filename, got {other:?}"),
        };
        assert_ne!(name1, other_key);

        match cache_filename(&key1, "not a host") {
            Ok(None) => {}
            other => panic!("expected None for invalid host, got {other:?}"),
        }
    }

    #[test]
    fn encrypted_icon_round_trips_and_rejects_tampering_and_mismatches() {
        let key1 = Key::from_bytes([0x33; Key::BYTES]);
        let key2 = Key::from_bytes([0x44; Key::BYTES]);

        let env1 = match encrypt_cached_icon(&key1, "Ente.io", SAMPLE_PNG) {
            Ok(env) => env,
            Err(err) => panic!("encrypt failed: {err}"),
        };
        let env2 = match encrypt_cached_icon(&key1, "ente.io", SAMPLE_PNG) {
            Ok(env) => env,
            Err(err) => panic!("encrypt failed: {err}"),
        };
        assert_ne!(
            env1, env2,
            "each encryption should use a fresh random nonce"
        );
        assert_eq!(env1.len(), CACHE_ENVELOPE_HEADER_BYTES + SAMPLE_PNG.len());

        let decrypted = match decrypt_cached_icon(&key1, "https://ente.io/auth", &env1) {
            Ok(bytes) => bytes,
            Err(err) => panic!("decrypt failed: {err}"),
        };
        assert_eq!(decrypted, SAMPLE_PNG);

        assert!(decrypt_cached_icon(&key2, "ente.io", &env1).is_err());
        assert!(decrypt_cached_icon(&key1, "github.com", &env1).is_err());

        let mut flipped_ver = env1.clone();
        flipped_ver[0] = 2;
        assert!(decrypt_cached_icon(&key1, "ente.io", &flipped_ver).is_err());

        let mut flipped_tag = env1.clone();
        flipped_tag[1 + Nonce::BYTES] ^= 1;
        assert!(decrypt_cached_icon(&key1, "ente.io", &flipped_tag).is_err());

        let mut flipped_ct = env1.clone();
        let last = flipped_ct.len() - 1;
        flipped_ct[last] ^= 1;
        assert!(decrypt_cached_icon(&key1, "ente.io", &flipped_ct).is_err());

        assert!(
            decrypt_cached_icon(&key1, "ente.io", &env1[..CACHE_ENVELOPE_HEADER_BYTES]).is_err()
        );
        let oversized = vec![CACHE_ENVELOPE_VERSION; MAX_ENCRYPTED_ICON_BYTES + 1];
        assert!(decrypt_cached_icon(&key1, "ente.io", &oversized).is_err());

        assert!(encrypt_cached_icon(&key1, "ente.io", b"<svg></svg>").is_err());
    }

    fn temp_cache_dir() -> tempfile::TempDir {
        match tempfile::tempdir() {
            Ok(dir) => dir,
            Err(err) => panic!("tempdir failed: {err}"),
        }
    }

    fn test_http() -> Http {
        match Http::new() {
            Ok(http) => http,
            Err(err) => panic!("Http::new failed: {err}"),
        }
    }

    fn list_files(dir: &std::path::Path) -> Vec<std::path::PathBuf> {
        let Ok(entries) = std::fs::read_dir(dir) else {
            return Vec::new();
        };
        entries
            .filter_map(|e| e.ok().map(|entry| entry.path()))
            .filter(|p| p.is_file())
            .collect()
    }

    #[tokio::test]
    async fn icon_cache_deduplicates_encrypts_and_reads_from_disk_after_clear_memory() {
        let mut server = mockito::Server::new_async().await;
        let mock = server
            .mock("GET", "/v1/ente.io")
            .with_status(200)
            .with_header("content-type", "image/png")
            .with_body(SAMPLE_PNG)
            .expect(1)
            .create_async()
            .await;

        let dir = temp_cache_dir();
        let cache = IconCache::new(
            test_http(),
            IconCacheConfig {
                endpoint: server.url(),
                cache_dir: Some(dir.path().to_path_buf()),
                cache_key: Some(Key::from_bytes([0x11; Key::BYTES])),
                ..Default::default()
            },
        );

        let (a, b) = tokio::join!(cache.fetch("Ente.io"), cache.fetch("https://ente.io/login"));
        assert_eq!(a.as_deref(), Some(SAMPLE_PNG));
        assert_eq!(b.as_deref(), Some(SAMPLE_PNG));
        assert_eq!(cache.get_cached("ente.io").as_deref(), Some(SAMPLE_PNG));
        mock.assert_async().await;

        let files = list_files(dir.path());
        assert_eq!(files.len(), 1);

        cache.clear_memory();
        assert_eq!(cache.get_cached("ente.io"), None);
        assert_eq!(cache.fetch("ente.io").await.as_deref(), Some(SAMPLE_PNG));
        mock.assert_async().await;
    }

    #[tokio::test]
    async fn icon_cache_handles_key_rotation_tampering_and_clear_all() {
        let mut server = mockito::Server::new_async().await;
        let mock = server
            .mock("GET", "/v1/ente.io")
            .with_status(200)
            .with_header("content-type", "image/png")
            .with_body(SAMPLE_PNG)
            .expect(3)
            .create_async()
            .await;

        let dir = temp_cache_dir();
        let key_a = Key::from_bytes([0x11; Key::BYTES]);
        let key_b = Key::from_bytes([0x22; Key::BYTES]);

        let cache_a = IconCache::new(
            test_http(),
            IconCacheConfig {
                endpoint: server.url(),
                cache_dir: Some(dir.path().to_path_buf()),
                cache_key: Some(key_a),
                ..Default::default()
            },
        );
        assert_eq!(cache_a.fetch("ente.io").await.as_deref(), Some(SAMPLE_PNG));
        let first_files = list_files(dir.path());
        assert_eq!(first_files.len(), 1);
        let first_path = first_files[0].clone();
        let wrong_key_bytes = match std::fs::read(&first_path) {
            Ok(bytes) => bytes,
            Err(err) => panic!("read failed: {err}"),
        };

        let cache_b = IconCache::new(
            test_http(),
            IconCacheConfig {
                endpoint: server.url(),
                cache_dir: Some(dir.path().to_path_buf()),
                cache_key: Some(key_b),
                ..Default::default()
            },
        );
        assert_eq!(cache_b.fetch("ente.io").await.as_deref(), Some(SAMPLE_PNG));
        let files = list_files(dir.path());
        assert_eq!(files.len(), 2);
        let Some(rotated_path) = files.into_iter().find(|p| *p != first_path) else {
            panic!("expected second key filename");
        };

        if let Err(err) = std::fs::write(&rotated_path, wrong_key_bytes) {
            panic!("write failed: {err}");
        }
        cache_b.clear_memory();
        assert_eq!(cache_b.fetch("ente.io").await.as_deref(), Some(SAMPLE_PNG));
        mock.assert_async().await;

        cache_b.clear_all();
        assert!(!dir.path().exists());
    }

    #[tokio::test]
    async fn icon_cache_skips_disk_without_key_and_falls_back_to_stale_when_offline() {
        let mut server = mockito::Server::new_async().await;
        let ok_mock = server
            .mock("GET", "/v1/stale.example")
            .with_status(200)
            .with_header("content-type", "image/png")
            .with_body(SAMPLE_PNG)
            .expect(1)
            .create_async()
            .await;

        let dir = temp_cache_dir();
        let memory_only = IconCache::new(
            test_http(),
            IconCacheConfig {
                endpoint: server.url(),
                cache_dir: Some(dir.path().to_path_buf()),
                cache_key: None,
                ..Default::default()
            },
        );
        assert_eq!(
            memory_only.fetch("stale.example").await.as_deref(),
            Some(SAMPLE_PNG)
        );
        assert!(list_files(dir.path()).is_empty());
        ok_mock.assert_async().await;
        ok_mock.remove_async().await;

        let seed_mock = server
            .mock("GET", "/v1/offline.example")
            .with_status(200)
            .with_header("content-type", "image/png")
            .with_body(SAMPLE_PNG)
            .expect(1)
            .create_async()
            .await;

        let cached = IconCache::new(
            test_http(),
            IconCacheConfig {
                endpoint: server.url(),
                cache_dir: Some(dir.path().to_path_buf()),
                cache_key: Some(Key::from_bytes([0x55; Key::BYTES])),
                disk_ttl: std::time::Duration::ZERO,
                ..Default::default()
            },
        );
        assert_eq!(
            cached.fetch("offline.example").await.as_deref(),
            Some(SAMPLE_PNG)
        );
        seed_mock.assert_async().await;
        seed_mock.remove_async().await;
        cached.clear_memory();

        let cached_files = list_files(dir.path());
        assert_eq!(cached_files.len(), 1);
        if let Ok(file) = std::fs::File::options().write(true).open(&cached_files[0]) {
            let _ = file
                .set_modified(std::time::SystemTime::now() - std::time::Duration::from_secs(60));
        }

        let err_mock = server
            .mock("GET", "/v1/offline.example")
            .with_status(503)
            .expect(1)
            .create_async()
            .await;
        assert_eq!(
            cached.fetch("offline.example").await.as_deref(),
            Some(SAMPLE_PNG)
        );
        err_mock.assert_async().await;
    }

    #[tokio::test]
    async fn icon_cache_prunes_oldest_disk_entries_and_negative_caches_only_404() {
        let mut server = mockito::Server::new_async().await;
        for host in ["one.example", "two.example", "three.example"] {
            server
                .mock("GET", format!("/v1/{host}").as_str())
                .with_status(200)
                .with_header("content-type", "image/png")
                .with_body(SAMPLE_PNG)
                .create_async()
                .await;
        }
        let missing_mock = server
            .mock("GET", "/v1/missing.example")
            .with_status(404)
            .expect(1)
            .create_async()
            .await;
        let down_mock = server
            .mock("GET", "/v1/down.example")
            .with_status(500)
            .expect(2)
            .create_async()
            .await;

        let dir = temp_cache_dir();
        let cache = IconCache::new(
            test_http(),
            IconCacheConfig {
                endpoint: server.url(),
                cache_dir: Some(dir.path().to_path_buf()),
                cache_key: Some(Key::from_bytes([0x77; Key::BYTES])),
                max_disk_entries: 2,
                ..Default::default()
            },
        );

        assert_eq!(
            cache.fetch("one.example").await.as_deref(),
            Some(SAMPLE_PNG)
        );
        let one_files = list_files(dir.path());
        assert_eq!(one_files.len(), 1);
        let one_path = one_files[0].clone();
        if let Ok(file) = std::fs::File::options().write(true).open(&one_path) {
            let _ = file
                .set_modified(std::time::SystemTime::now() - std::time::Duration::from_secs(3600));
        }
        assert_eq!(
            cache.fetch("two.example").await.as_deref(),
            Some(SAMPLE_PNG)
        );
        assert_eq!(
            cache.fetch("three.example").await.as_deref(),
            Some(SAMPLE_PNG)
        );
        let remaining = list_files(dir.path());
        assert_eq!(remaining.len(), 2);
        assert!(!one_path.exists());

        assert_eq!(cache.fetch("missing.example").await, None);
        assert!(cache.is_known_missing("missing.example"));
        assert_eq!(cache.fetch("missing.example").await, None);
        missing_mock.assert_async().await;

        assert_eq!(cache.fetch("down.example").await, None);
        assert!(!cache.is_known_missing("down.example"));
        assert_eq!(cache.fetch("down.example").await, None);
        down_mock.assert_async().await;
    }
}
