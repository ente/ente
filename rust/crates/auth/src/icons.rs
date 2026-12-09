mod catalog;

pub use catalog::*;

use std::collections::{HashMap, HashSet, VecDeque};
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, MutexGuard, OnceLock, PoisonError};
use std::time::{Duration, Instant, SystemTime};

use ente_core::crypto::{self, Key, Nonce, hash, kdf, secretbox};
use ente_core::http::Http;
use futures_util::StreamExt as _;
use tokio::sync::OnceCell;
use url::{Host, Url};

use crate::Result;

pub const DEFAULT_ICON_ENDPOINT: &str = "https://icons.ente.com";
pub const MAX_ICON_BYTES: usize = 256 * 1024;
pub const MAX_ICON_DIMENSION: u32 = 1024;
pub const DEFAULT_MAX_MEMORY_ENTRIES: usize = 200;
pub const DEFAULT_MAX_DISK_ENTRIES: usize = 300;
pub const DEFAULT_DISK_CACHE_TTL_SECS: u64 = 7 * 24 * 60 * 60;
pub const DEFAULT_FAILURE_BACKOFF_SECS: u64 = 60;

const CACHE_KEY_CONTEXT: &[u8; kdf::CONTEXT_BYTES] = b"authicon";
const CACHE_FILENAME_SUBKEY_ID: u64 = 1;
const CACHE_CONTENT_SUBKEY_ID: u64 = 2;
const MAX_ENCRYPTED_ICON_BYTES: usize = Nonce::BYTES + secretbox::MAC_BYTES + MAX_ICON_BYTES;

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

static SHARED_HTTP: OnceLock<std::result::Result<Http, String>> = OnceLock::new();

#[derive(Clone, Debug, Eq, Hash, PartialEq)]
pub struct IconHost(String);

impl IconHost {
    pub fn parse(raw: &str) -> Option<Self> {
        let trimmed = raw.trim();
        if trimmed.is_empty() || trimmed.chars().any(char::is_whitespace) || trimmed.contains('@') {
            return None;
        }

        let parsed = if trimmed.contains("://") {
            Url::parse(trimmed).ok()?
        } else {
            Url::parse(&format!("https://{trimmed}")).ok()?
        };

        if !matches!(parsed.scheme(), "http" | "https")
            || parsed.port().is_some()
            || !parsed.username().is_empty()
            || parsed.password().is_some()
        {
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
        if tld.len() < 2 || tld.bytes().all(|b| b.is_ascii_digit()) || RESERVED_TLDS.contains(&tld)
        {
            return None;
        }

        Some(Self(domain.to_owned()))
    }

    pub fn as_str(&self) -> &str {
        &self.0
    }

    pub fn into_string(self) -> String {
        self.0
    }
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

pub fn icon_url(endpoint: &str, host: &IconHost) -> Option<String> {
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
    Some(format!("{base}/v1/{}", host.as_str()))
}

fn is_valid_dimension(width: u32, height: u32) -> bool {
    (1..=MAX_ICON_DIMENSION).contains(&width) && (1..=MAX_ICON_DIMENSION).contains(&height)
}

fn is_valid_png(bytes: &[u8]) -> bool {
    if bytes.len() < 24 || !bytes.starts_with(b"\x89PNG\r\n\x1a\n") || &bytes[12..16] != b"IHDR" {
        return false;
    }
    let ihdr_len = u32::from_be_bytes([bytes[8], bytes[9], bytes[10], bytes[11]]);
    if ihdr_len < 13 {
        return false;
    }
    let width = u32::from_be_bytes([bytes[16], bytes[17], bytes[18], bytes[19]]);
    let height = u32::from_be_bytes([bytes[20], bytes[21], bytes[22], bytes[23]]);
    is_valid_dimension(width, height)
}

fn is_valid_webp(bytes: &[u8]) -> bool {
    if bytes.len() < 24 || !bytes.starts_with(b"RIFF") || &bytes[8..12] != b"WEBP" {
        return false;
    }
    match &bytes[12..16] {
        b"VP8 " => {
            if bytes.len() < 30 || bytes[23..26] != [0x9d, 0x01, 0x2a] {
                return false;
            }
            let width = u32::from(u16::from_le_bytes([bytes[26], bytes[27]]) & 0x3fff);
            let height = u32::from(u16::from_le_bytes([bytes[28], bytes[29]]) & 0x3fff);
            is_valid_dimension(width, height)
        }
        b"VP8L" => {
            if bytes.len() < 25 || bytes[20] != 0x2f {
                return false;
            }
            let bits = u32::from_le_bytes([bytes[21], bytes[22], bytes[23], bytes[24]]);
            let width = (bits & 0x3fff) + 1;
            let height = ((bits >> 14) & 0x3fff) + 1;
            is_valid_dimension(width, height)
        }
        b"VP8X" => {
            if bytes.len() < 30 || (bytes[20] & 0x02) != 0 {
                return false;
            }
            let width = 1
                + (u32::from(bytes[24])
                    | (u32::from(bytes[25]) << 8)
                    | (u32::from(bytes[26]) << 16));
            let height = 1
                + (u32::from(bytes[27])
                    | (u32::from(bytes[28]) << 8)
                    | (u32::from(bytes[29]) << 16));
            is_valid_dimension(width, height)
        }
        _ => false,
    }
}

fn skip_gif_subblocks(bytes: &[u8], mut pos: usize) -> Option<usize> {
    loop {
        let len = usize::from(*bytes.get(pos)?);
        pos += 1;
        if len == 0 {
            return Some(pos);
        }
        pos = pos.checked_add(len)?;
        if pos > bytes.len() {
            return None;
        }
    }
}

fn is_valid_gif(bytes: &[u8]) -> bool {
    if bytes.len() < 13 || (!bytes.starts_with(b"GIF87a") && !bytes.starts_with(b"GIF89a")) {
        return false;
    }
    let width = u32::from(u16::from_le_bytes([bytes[6], bytes[7]]));
    let height = u32::from(u16::from_le_bytes([bytes[8], bytes[9]]));
    if !is_valid_dimension(width, height) {
        return false;
    }

    let packed = bytes[10];
    let mut pos = 13usize;
    if (packed & 0x80) != 0 {
        let gct_size = 3 * (1usize << usize::from((packed & 0x07) + 1));
        pos += gct_size;
        if pos > bytes.len() {
            return false;
        }
    }

    let mut frames = 0usize;
    while let Some(&marker) = bytes.get(pos) {
        match marker {
            0x3b => return frames == 1,
            0x21 => {
                if bytes.get(pos + 1).is_none() {
                    return false;
                }
                let Some(next) = skip_gif_subblocks(bytes, pos + 2) else {
                    return false;
                };
                pos = next;
            }
            0x2c => {
                frames += 1;
                if frames > 1 || pos + 10 > bytes.len() {
                    return false;
                }
                let img_packed = bytes[pos + 9];
                let mut data_pos = pos + 10;
                if (img_packed & 0x80) != 0 {
                    data_pos += 3 * (1usize << usize::from((img_packed & 0x07) + 1));
                }
                if data_pos >= bytes.len() {
                    return false;
                }
                let Some(next) = skip_gif_subblocks(bytes, data_pos + 1) else {
                    return false;
                };
                pos = next;
            }
            _ => return false,
        }
    }
    false
}

fn is_valid_jpeg(bytes: &[u8]) -> bool {
    if bytes.len() < 4 || bytes[0..2] != [0xff, 0xd8] {
        return false;
    }
    let mut pos = 2usize;
    while let Some(&prefix) = bytes.get(pos) {
        if prefix != 0xff {
            return false;
        }
        while pos < bytes.len() && bytes[pos] == 0xff {
            pos += 1;
        }
        let Some(&marker) = bytes.get(pos) else {
            return false;
        };
        pos += 1;
        if marker == 0x00 || (0xd0..=0xd7).contains(&marker) || marker == 0x01 {
            continue;
        }
        if marker == 0xd9 || marker == 0xda {
            return false;
        }
        let Some(len_bytes) = bytes.get(pos..pos + 2) else {
            return false;
        };
        let seg_len = usize::from(u16::from_be_bytes([len_bytes[0], len_bytes[1]]));
        let Some(end) = pos.checked_add(seg_len) else {
            return false;
        };
        if seg_len < 2 || end > bytes.len() {
            return false;
        }
        if matches!(
            marker,
            0xc0..=0xc3 | 0xc5..=0xc7 | 0xc9..=0xcb | 0xcd..=0xcf
        ) {
            if seg_len < 7 {
                return false;
            }
            let height = u32::from(u16::from_be_bytes([bytes[pos + 3], bytes[pos + 4]]));
            let width = u32::from(u16::from_be_bytes([bytes[pos + 5], bytes[pos + 6]]));
            return is_valid_dimension(width, height);
        }
        pos = end;
    }
    false
}

pub fn is_supported_image(bytes: &[u8]) -> bool {
    bytes.len() <= MAX_ICON_BYTES
        && (is_valid_png(bytes)
            || is_valid_webp(bytes)
            || is_valid_jpeg(bytes)
            || is_valid_gif(bytes))
}

fn has_no_store(response: &ente_core::http::Response) -> bool {
    response
        .headers()
        .get_all("cache-control")
        .iter()
        .filter_map(|v| v.to_str().ok())
        .flat_map(|v| v.split(','))
        .any(|directive| directive.trim().eq_ignore_ascii_case("no-store"))
}

enum FetchOutcome {
    Found { bytes: Vec<u8>, cacheable: bool },
    Missing { cacheable: bool },
}

async fn fetch_with_policy(http: &Http, endpoint: &str, host: &IconHost) -> Result<FetchOutcome> {
    let Some(url) = icon_url(endpoint, host) else {
        return Ok(FetchOutcome::Missing { cacheable: true });
    };

    let response = http.get(&url).send().await?;
    let cacheable = !has_no_store(&response);
    match response.status() {
        400 | 404 => Ok(FetchOutcome::Missing { cacheable }),
        200 => {
            let ok = response.error_for_status()?;
            let Some(bytes) = read_bounded_bytes(ok).await? else {
                return Ok(FetchOutcome::Missing { cacheable });
            };
            if is_supported_image(&bytes) {
                Ok(FetchOutcome::Found { bytes, cacheable })
            } else {
                Ok(FetchOutcome::Missing { cacheable })
            }
        }
        _ => match response.error_for_status() {
            Err(err) => Err(err.into()),
            Ok(_) => Ok(FetchOutcome::Missing { cacheable }),
        },
    }
}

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

fn derive_subkey(key: &Key, subkey_id: u64) -> Result<Key> {
    let subkey = kdf::derive_subkey(key, Key::BYTES, subkey_id, CACHE_KEY_CONTEXT)?;
    Ok(Key::try_from(subkey)?)
}

fn derive_host_key(content_key: &Key, host: &IconHost) -> Result<Key> {
    let digest = hash::hash(
        host.as_str().as_bytes(),
        Some(Key::BYTES),
        Some(content_key.as_bytes()),
    )?;
    Ok(Key::try_from_slice(&digest)?)
}

fn cache_filename_with_key(filename_key: &Key, host: &IconHost) -> Result<String> {
    let digest = hash::hash(
        host.as_str().as_bytes(),
        Some(32),
        Some(filename_key.as_bytes()),
    )?;
    Ok(format!("{}.enc", hex::encode(digest)))
}

fn encrypt_with_key(content_key: &Key, host: &IconHost, plaintext: &[u8]) -> Result<Vec<u8>> {
    let host_key = derive_host_key(content_key, host)?;
    Ok(secretbox::encrypt_combined(plaintext, &host_key))
}

fn decrypt_with_key(content_key: &Key, host: &IconHost, envelope: &[u8]) -> Result<Vec<u8>> {
    if envelope.len() > MAX_ENCRYPTED_ICON_BYTES {
        return Err(crypto::Error::DecryptionFailed.into());
    }
    let host_key = derive_host_key(content_key, host)?;
    Ok(secretbox::decrypt_combined(envelope, &host_key)?)
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub enum IconFetchResult {
    Found(Vec<u8>),
    Missing,
    Unavailable,
}

pub struct IconCacheConfig {
    pub endpoint: String,
    pub cache_dir: PathBuf,
    pub key: Key,
    pub max_memory_entries: usize,
    pub max_disk_entries: usize,
    pub disk_ttl: Duration,
    pub failure_backoff: Duration,
}

impl IconCacheConfig {
    pub fn new(cache_dir: PathBuf, key: Key) -> Self {
        Self {
            endpoint: DEFAULT_ICON_ENDPOINT.to_owned(),
            cache_dir,
            key,
            max_memory_entries: DEFAULT_MAX_MEMORY_ENTRIES,
            max_disk_entries: DEFAULT_MAX_DISK_ENTRIES,
            disk_ttl: Duration::from_secs(DEFAULT_DISK_CACHE_TTL_SECS),
            failure_backoff: Duration::from_secs(DEFAULT_FAILURE_BACKOFF_SECS),
        }
    }
}

#[derive(Default)]
struct CacheState {
    generation: u64,
    lru: VecDeque<(IconHost, Vec<u8>)>,
    missing: HashSet<IconHost>,
    failed_until: HashMap<IconHost, Instant>,
    in_flight: HashMap<IconHost, Arc<OnceCell<IconFetchResult>>>,
    refreshing: HashSet<IconHost>,
}

impl CacheState {
    fn get_memory(&mut self, host: &IconHost) -> Option<Vec<u8>> {
        let pos = self.lru.iter().position(|(h, _)| h == host)?;
        let entry = self.lru.remove(pos)?;
        let bytes = entry.1.clone();
        self.lru.push_back(entry);
        Some(bytes)
    }

    fn put_memory(&mut self, host: &IconHost, bytes: &[u8], max_entries: usize) {
        self.missing.remove(host);
        self.failed_until.remove(host);
        self.remove_memory(host);
        if max_entries == 0 {
            return;
        }
        while self.lru.len() >= max_entries {
            self.lru.pop_front();
        }
        self.lru.push_back((host.clone(), bytes.to_vec()));
    }

    fn remove_memory(&mut self, host: &IconHost) {
        if let Some(pos) = self.lru.iter().position(|(h, _)| h == host) {
            self.lru.remove(pos);
        }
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
    fn new(dir: PathBuf, key: &Key, max_entries: usize, ttl: Duration) -> Result<Self> {
        let filename_key = derive_subkey(key, CACHE_FILENAME_SUBKEY_ID)?;
        let content_key = derive_subkey(key, CACHE_CONTENT_SUBKEY_ID)?;
        Ok(Self {
            dir,
            filename_key,
            content_key,
            max_entries,
            ttl,
        })
    }

    fn path(&self, host: &IconHost) -> Option<PathBuf> {
        cache_filename_with_key(&self.filename_key, host)
            .ok()
            .map(|name| self.dir.join(name))
    }

    fn delete(&self, host: &IconHost) {
        if let Some(path) = self.path(host) {
            let _ = fs::remove_file(path);
        }
    }

    fn read(&self, host: &IconHost) -> Option<DiskEntry> {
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

    fn write(&self, host: &IconHost, bytes: &[u8]) {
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
        let remove_count = dated.len() - self.max_entries;
        for (path, _) in dated.into_iter().take(remove_count) {
            let _ = fs::remove_file(path);
        }
    }
}

pub fn clear_cache_dir(cache_dir: &Path) {
    let _ = fs::remove_dir_all(cache_dir);
}

pub async fn clear_cache_dir_async(cache_dir: PathBuf) {
    let _ = tokio::task::spawn_blocking(move || clear_cache_dir(&cache_dir)).await;
}

struct IconCacheInner {
    http: Http,
    endpoint: String,
    disk: DiskCache,
    max_memory_entries: usize,
    failure_backoff: Duration,
    disk_lock: Mutex<()>,
    state: Mutex<CacheState>,
}

impl IconCacheInner {
    fn lock_disk(&self) -> MutexGuard<'_, ()> {
        self.disk_lock
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
    }

    fn lock_state(&self) -> MutexGuard<'_, CacheState> {
        self.state.lock().unwrap_or_else(PoisonError::into_inner)
    }

    async fn fetch_and_cache(
        self: &Arc<Self>,
        host: &IconHost,
        generation: u64,
    ) -> IconFetchResult {
        let disk_entry = {
            let _disk = self.lock_disk();
            self.disk.read(host)
        };
        if let Some(entry) = disk_entry {
            let mut state = self.lock_state();
            if state.generation == generation {
                state.put_memory(host, &entry.bytes, self.max_memory_entries);
                if !entry.is_fresh && state.refreshing.insert(host.clone()) {
                    let inner = Arc::clone(self);
                    let refresh_host = host.clone();
                    tokio::spawn(async move {
                        inner.refresh_stale(&refresh_host, generation).await;
                    });
                }
            }
            return IconFetchResult::Found(entry.bytes);
        }

        match fetch_with_policy(&self.http, &self.endpoint, host).await {
            Ok(FetchOutcome::Found {
                bytes,
                cacheable: true,
            }) => {
                let _disk = self.lock_disk();
                let should_write = {
                    let mut state = self.lock_state();
                    if state.generation == generation {
                        state.put_memory(host, &bytes, self.max_memory_entries);
                        true
                    } else {
                        false
                    }
                };
                if should_write {
                    self.disk.write(host, &bytes);
                }
                IconFetchResult::Found(bytes)
            }
            Ok(FetchOutcome::Found {
                bytes,
                cacheable: false,
            }) => IconFetchResult::Found(bytes),
            Ok(FetchOutcome::Missing { cacheable }) => {
                let _disk = self.lock_disk();
                let should_delete = {
                    let mut state = self.lock_state();
                    if state.generation == generation {
                        state.remove_memory(host);
                        state.failed_until.remove(host);
                        if cacheable {
                            state.missing.insert(host.clone());
                        }
                        true
                    } else {
                        false
                    }
                };
                if should_delete {
                    self.disk.delete(host);
                }
                IconFetchResult::Missing
            }
            Err(_) => {
                let mut state = self.lock_state();
                if state.generation == generation && !self.failure_backoff.is_zero() {
                    state
                        .failed_until
                        .insert(host.clone(), Instant::now() + self.failure_backoff);
                }
                IconFetchResult::Unavailable
            }
        }
    }

    async fn refresh_stale(&self, host: &IconHost, generation: u64) {
        match fetch_with_policy(&self.http, &self.endpoint, host).await {
            Ok(FetchOutcome::Found {
                bytes,
                cacheable: true,
            }) => {
                let _disk = self.lock_disk();
                let should_write = {
                    let mut state = self.lock_state();
                    if state.generation == generation {
                        state.put_memory(host, &bytes, self.max_memory_entries);
                        true
                    } else {
                        false
                    }
                };
                if should_write {
                    self.disk.write(host, &bytes);
                }
            }
            Ok(FetchOutcome::Found {
                cacheable: false, ..
            }) => {
                let _disk = self.lock_disk();
                let should_delete = {
                    let mut state = self.lock_state();
                    if state.generation == generation {
                        state.remove_memory(host);
                        state.failed_until.remove(host);
                        true
                    } else {
                        false
                    }
                };
                if should_delete {
                    self.disk.delete(host);
                }
            }
            Ok(FetchOutcome::Missing { cacheable }) => {
                let _disk = self.lock_disk();
                let should_delete = {
                    let mut state = self.lock_state();
                    if state.generation == generation {
                        state.remove_memory(host);
                        state.failed_until.remove(host);
                        if cacheable {
                            state.missing.insert(host.clone());
                        }
                        true
                    } else {
                        false
                    }
                };
                if should_delete {
                    self.disk.delete(host);
                }
            }
            Err(_) => {}
        }
        let mut state = self.lock_state();
        if state.generation == generation {
            state.refreshing.remove(host);
        }
    }
}

#[derive(Clone)]
pub struct IconCache(Arc<IconCacheInner>);

impl IconCache {
    pub fn open(config: IconCacheConfig) -> std::result::Result<Self, String> {
        let http = SHARED_HTTP
            .get_or_init(|| Http::new().map_err(|err| ente_core::error::chain(&err)))
            .clone()?;
        Self::with_http(http, config).map_err(|err| ente_core::error::chain(&err))
    }

    pub fn with_http(http: Http, config: IconCacheConfig) -> Result<Self> {
        let disk = DiskCache::new(
            config.cache_dir,
            &config.key,
            config.max_disk_entries,
            config.disk_ttl,
        )?;
        Ok(Self(Arc::new(IconCacheInner {
            http,
            endpoint: config.endpoint,
            disk,
            max_memory_entries: config.max_memory_entries,
            failure_backoff: config.failure_backoff,
            disk_lock: Mutex::new(()),
            state: Mutex::new(CacheState::default()),
        })))
    }

    pub fn get_cached(&self, host: &IconHost) -> Option<Vec<u8>> {
        self.0.lock_state().get_memory(host)
    }

    pub fn clear_memory(&self) {
        let mut state = self.0.lock_state();
        state.generation = state.generation.wrapping_add(1);
        state.lru.clear();
        state.missing.clear();
        state.failed_until.clear();
        state.in_flight.clear();
        state.refreshing.clear();
    }

    pub fn clear_all(&self) {
        let _disk = self.0.lock_disk();
        {
            let mut state = self.0.lock_state();
            state.generation = state.generation.wrapping_add(1);
            state.lru.clear();
            state.missing.clear();
            state.failed_until.clear();
            state.in_flight.clear();
            state.refreshing.clear();
        }
        clear_cache_dir(&self.0.disk.dir);
    }

    pub async fn clear_all_async(&self) {
        let cache = self.clone();
        let _ = tokio::task::spawn_blocking(move || cache.clear_all()).await;
    }

    pub async fn fetch(&self, host: &IconHost, bypass_backoff: bool) -> IconFetchResult {
        let (cell, generation) = {
            let mut state = self.0.lock_state();
            if let Some(bytes) = state.get_memory(host) {
                return IconFetchResult::Found(bytes);
            }
            if state.missing.contains(host) {
                return IconFetchResult::Missing;
            }
            if bypass_backoff {
                state.failed_until.remove(host);
            } else if state
                .failed_until
                .get(host)
                .is_some_and(|until| Instant::now() < *until)
            {
                return IconFetchResult::Unavailable;
            }
            let cell = state
                .in_flight
                .entry(host.clone())
                .or_insert_with(|| Arc::new(OnceCell::new()))
                .clone();
            (cell, state.generation)
        };

        let result = cell
            .get_or_init(|| async { self.0.fetch_and_cache(host, generation).await })
            .await
            .clone();

        let mut state = self.0.lock_state();
        if state.generation == generation
            && state
                .in_flight
                .get(host)
                .is_some_and(|current| Arc::ptr_eq(current, &cell))
        {
            state.in_flight.remove(host);
        }
        result
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn make_png(width: u32, height: u32) -> Vec<u8> {
        let mut out = Vec::with_capacity(24);
        out.extend_from_slice(b"\x89PNG\r\n\x1a\n");
        out.extend_from_slice(&13u32.to_be_bytes());
        out.extend_from_slice(b"IHDR");
        out.extend_from_slice(&width.to_be_bytes());
        out.extend_from_slice(&height.to_be_bytes());
        out
    }

    fn make_jpeg(width: u16, height: u16) -> Vec<u8> {
        let mut out = vec![0xff, 0xd8, 0xff, 0xc0, 0x00, 0x0b, 0x08];
        out.extend_from_slice(&height.to_be_bytes());
        out.extend_from_slice(&width.to_be_bytes());
        out.extend_from_slice(&[0x01, 0x01, 0x11, 0x00, 0xff, 0xd9]);
        out
    }

    fn make_gif(width: u16, height: u16, frames: usize) -> Vec<u8> {
        let mut out = Vec::new();
        out.extend_from_slice(b"GIF89a");
        out.extend_from_slice(&width.to_le_bytes());
        out.extend_from_slice(&height.to_le_bytes());
        out.extend_from_slice(&[0x00, 0x00, 0x00]);
        for _ in 0..frames {
            out.push(0x2c);
            out.extend_from_slice(&[0; 9]);
            out.push(0x02);
            out.extend_from_slice(&[0x02, 0x44, 0x01, 0x00]);
        }
        out.push(0x3b);
        out
    }

    fn make_webp_vp8(width: u16, height: u16) -> Vec<u8> {
        let mut out = Vec::new();
        out.extend_from_slice(b"RIFF\x16\x00\x00\x00WEBPVP8 ");
        out.extend_from_slice(&10u32.to_le_bytes());
        out.extend_from_slice(&[0x00, 0x00, 0x00, 0x9d, 0x01, 0x2a]);
        out.extend_from_slice(&width.to_le_bytes());
        out.extend_from_slice(&height.to_le_bytes());
        out
    }

    fn make_webp_vp8l(width: u32, height: u32) -> Vec<u8> {
        let bits = (width - 1) | ((height - 1) << 14);
        let mut out = Vec::new();
        out.extend_from_slice(b"RIFF\x11\x00\x00\x00WEBPVP8L");
        out.extend_from_slice(&5u32.to_le_bytes());
        out.push(0x2f);
        out.extend_from_slice(&bits.to_le_bytes());
        out
    }

    fn make_webp_vp8x(width: u32, height: u32, animated: bool) -> Vec<u8> {
        let w = width - 1;
        let h = height - 1;
        let mut out = Vec::new();
        out.extend_from_slice(b"RIFF\x16\x00\x00\x00WEBPVP8X");
        out.extend_from_slice(&10u32.to_le_bytes());
        out.push(if animated { 0x02 } else { 0x00 });
        out.extend_from_slice(&[0x00, 0x00, 0x00]);
        out.extend_from_slice(&[w as u8, (w >> 8) as u8, (w >> 16) as u8]);
        out.extend_from_slice(&[h as u8, (h >> 8) as u8, (h >> 16) as u8]);
        out
    }

    fn host(raw: &str) -> IconHost {
        IconHost::parse(raw).unwrap()
    }

    fn list_files(dir: &Path) -> Vec<PathBuf> {
        let Ok(entries) = fs::read_dir(dir) else {
            return Vec::new();
        };
        entries
            .filter_map(|e| {
                let path = e.ok()?.path();
                path.is_file().then_some(path)
            })
            .collect()
    }

    async fn fetch(http: &Http, endpoint: &str, host: &IconHost) -> Result<Option<Vec<u8>>> {
        match fetch_with_policy(http, endpoint, host).await? {
            FetchOutcome::Found { bytes, .. } => Ok(Some(bytes)),
            FetchOutcome::Missing { .. } => Ok(None),
        }
    }

    #[test]
    fn icon_host_normalizes_and_validates() {
        assert_eq!(
            IconHost::parse("GitHub.com").unwrap().as_str(),
            "github.com"
        );
        assert_eq!(IconHost::parse("ente.io").unwrap().as_str(), "ente.io");
        assert_eq!(
            IconHost::parse("http://GitHub.com/login").unwrap().as_str(),
            "github.com"
        );
        assert_eq!(
            IconHost::parse("https://Accounts.Google.com/signin?x=1")
                .unwrap()
                .as_str(),
            "accounts.google.com"
        );
        assert_eq!(
            IconHost::parse("bücher.example").unwrap().as_str(),
            "xn--bcher-kva.example"
        );

        for invalid in [
            "",
            "   ",
            "ente",
            "example.c",
            "foo://GitHub.com",
            "ftp://example.com",
            "My Service",
            "alice@example.com",
            "https://user@example.com",
            "https://example.com:8443/login",
            "127.0.0.1",
            "[::1]",
            "service.local",
            "db.internal",
            "host.123",
        ] {
            assert_eq!(
                IconHost::parse(invalid),
                None,
                "expected None for {invalid}"
            );
        }
    }

    #[test]
    fn is_supported_image_validates_formats_dimensions_and_animation() {
        assert!(is_supported_image(&make_png(16, 16)));
        assert!(is_supported_image(&make_png(
            MAX_ICON_DIMENSION,
            MAX_ICON_DIMENSION
        )));
        assert!(is_supported_image(&make_jpeg(64, 64)));
        assert!(is_supported_image(&make_gif(32, 32, 1)));
        assert!(is_supported_image(&make_webp_vp8(64, 64)));
        assert!(is_supported_image(&make_webp_vp8l(64, 64)));
        assert!(is_supported_image(&make_webp_vp8x(64, 64, false)));

        assert!(!is_supported_image(b""));
        assert!(!is_supported_image(b"<svg></svg>"));
        assert!(!is_supported_image(b"<html>404</html>"));
        assert!(!is_supported_image(&[0, 0, 1, 0, 1, 0, 16, 16]));
        assert!(!is_supported_image(&make_png(0, 16)));
        assert!(!is_supported_image(&make_png(MAX_ICON_DIMENSION + 1, 16)));
        assert!(!is_supported_image(&make_jpeg(0, 64)));
        assert!(!is_supported_image(&make_jpeg(1025, 64)));
        assert!(!is_supported_image(&make_gif(32, 32, 2)));
        assert!(!is_supported_image(&make_gif(32, 32, 0)));
        assert!(!is_supported_image(&make_webp_vp8x(64, 64, true)));
        assert!(!is_supported_image(&make_webp_vp8(1025, 64)));

        let mut big = make_png(16, 16);
        big.resize(MAX_ICON_BYTES + 1, 0);
        assert!(!is_supported_image(&big));
    }

    #[tokio::test]
    async fn fetch_handles_success_missing_error_and_oversized() {
        let mut server = mockito::Server::new_async().await;
        let http = Http::new().unwrap();
        let png = make_png(32, 32);

        let ok_mock = server
            .mock("GET", "/v1/ente.io")
            .with_status(200)
            .with_header("content-type", "image/png")
            .with_body(&png)
            .create_async()
            .await;

        let fetched = fetch(&http, &server.url(), &host("https://Ente.io/app"))
            .await
            .unwrap();
        assert_eq!(fetched.as_deref(), Some(png.as_slice()));
        ok_mock.assert_async().await;

        let missing_mock = server
            .mock("GET", "/v1/missing.example")
            .with_status(404)
            .create_async()
            .await;
        assert_eq!(
            fetch(&http, &server.url(), &host("missing.example"))
                .await
                .unwrap(),
            None
        );
        missing_mock.assert_async().await;

        let html_mock = server
            .mock("GET", "/v1/html.example")
            .with_status(200)
            .with_body("<html>not an image</html>")
            .create_async()
            .await;
        assert_eq!(
            fetch(&http, &server.url(), &host("html.example"))
                .await
                .unwrap(),
            None
        );
        html_mock.assert_async().await;

        let mut too_big = png.clone();
        too_big.resize(MAX_ICON_BYTES + 1, 0);
        let big_mock = server
            .mock("GET", "/v1/big.example")
            .with_status(200)
            .with_body(too_big)
            .create_async()
            .await;
        assert_eq!(
            fetch(&http, &server.url(), &host("big.example"))
                .await
                .unwrap(),
            None
        );
        big_mock.assert_async().await;

        let err_mock = server
            .mock("GET", "/v1/down.example")
            .with_status(503)
            .create_async()
            .await;
        assert!(
            fetch(&http, &server.url(), &host("down.example"))
                .await
                .is_err()
        );
        err_mock.assert_async().await;
    }

    #[tokio::test]
    async fn icon_cache_deduplicates_encrypts_and_reads_from_disk_after_clear_memory() {
        let mut server = mockito::Server::new_async().await;
        let png = make_png(32, 32);
        let mock = server
            .mock("GET", "/v1/ente.io")
            .with_status(200)
            .with_body(&png)
            .expect(1)
            .create_async()
            .await;

        let dir = tempfile::tempdir().unwrap();
        let mut config = IconCacheConfig::new(
            dir.path().to_path_buf(),
            Key::from_bytes([0x11; Key::BYTES]),
        );
        config.endpoint = server.url();
        let cache = IconCache::with_http(Http::new().unwrap(), config).unwrap();

        let h1 = host("Ente.io");
        let h2 = host("https://ente.io/auth");
        let (a, b) = tokio::join!(cache.fetch(&h1, false), cache.fetch(&h2, false));
        assert_eq!(a, IconFetchResult::Found(png.clone()));
        assert_eq!(b, IconFetchResult::Found(png.clone()));
        mock.assert_async().await;

        let files = list_files(dir.path());
        assert_eq!(files.len(), 1);
        let file_name = files[0].file_name().unwrap().to_str().unwrap();
        assert_eq!(file_name.len(), 68);
        assert!(file_name.ends_with(".enc"));
        assert!(
            file_name[..64]
                .bytes()
                .all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
        );

        let raw = fs::read(&files[0]).unwrap();
        assert_ne!(&raw[..4], &png[..4]);
        assert!(!raw.windows("ente.io".len()).any(|w| w == b"ente.io"));

        cache.clear_memory();
        assert_eq!(cache.get_cached(&host("ente.io")), None);
        assert_eq!(
            cache.fetch(&host("ente.io"), false).await,
            IconFetchResult::Found(png.clone())
        );
        assert_eq!(cache.get_cached(&host("ente.io")), Some(png));
        mock.assert_async().await;
    }

    #[tokio::test]
    async fn icon_cache_prunes_oldest_disk_entries_and_negative_caches_only_404() {
        let mut server = mockito::Server::new_async().await;
        let png = make_png(16, 16);
        let missing_mock = server
            .mock("GET", "/v1/missing.example")
            .with_status(404)
            .expect(1)
            .create_async()
            .await;
        let err_mock = server
            .mock("GET", "/v1/flaky.example")
            .with_status(503)
            .expect(2)
            .create_async()
            .await;
        let one_mock = server
            .mock("GET", "/v1/one.example")
            .with_status(200)
            .with_body(&png)
            .expect(1)
            .create_async()
            .await;
        let two_mock = server
            .mock("GET", "/v1/two.example")
            .with_status(200)
            .with_body(&png)
            .expect(1)
            .create_async()
            .await;

        let dir = tempfile::tempdir().unwrap();
        let mut config = IconCacheConfig::new(
            dir.path().to_path_buf(),
            Key::from_bytes([0x11; Key::BYTES]),
        );
        config.endpoint = server.url();
        config.max_disk_entries = 1;
        let cache = IconCache::with_http(Http::new().unwrap(), config).unwrap();

        assert_eq!(
            cache.fetch(&host("missing.example"), false).await,
            IconFetchResult::Missing
        );
        assert_eq!(
            cache.fetch(&host("missing.example"), false).await,
            IconFetchResult::Missing
        );
        missing_mock.assert_async().await;

        assert_eq!(
            cache.fetch(&host("flaky.example"), false).await,
            IconFetchResult::Unavailable
        );
        assert_eq!(
            cache.fetch(&host("flaky.example"), false).await,
            IconFetchResult::Unavailable
        );
        assert_eq!(
            cache.fetch(&host("flaky.example"), true).await,
            IconFetchResult::Unavailable
        );
        err_mock.assert_async().await;

        assert_eq!(
            cache.fetch(&host("one.example"), false).await,
            IconFetchResult::Found(png.clone())
        );
        let one_files = list_files(dir.path());
        assert_eq!(one_files.len(), 1);
        let one_path = one_files[0].clone();
        if let Ok(file) = fs::File::options().write(true).open(&one_path) {
            let _ = file.set_modified(SystemTime::now() - Duration::from_secs(3600));
        }

        assert_eq!(
            cache.fetch(&host("two.example"), false).await,
            IconFetchResult::Found(png)
        );
        let remaining = list_files(dir.path());
        assert_eq!(remaining.len(), 1);
        assert_ne!(remaining[0], one_path);
        one_mock.assert_async().await;
        two_mock.assert_async().await;
    }

    #[tokio::test]
    async fn icon_cache_serves_stale_immediately_and_refreshes_in_background() {
        let mut server = mockito::Server::new_async().await;
        let old_png = make_png(16, 16);
        let new_png = make_png(32, 32);

        let initial_mock = server
            .mock("GET", "/v1/ente.io")
            .with_status(200)
            .with_body(&old_png)
            .expect(1)
            .create_async()
            .await;

        let dir = tempfile::tempdir().unwrap();
        let mut config = IconCacheConfig::new(
            dir.path().to_path_buf(),
            Key::from_bytes([0x33; Key::BYTES]),
        );
        config.endpoint = server.url();
        config.disk_ttl = Duration::from_secs(1);
        let cache = IconCache::with_http(Http::new().unwrap(), config).unwrap();

        assert_eq!(
            cache.fetch(&host("ente.io"), false).await,
            IconFetchResult::Found(old_png.clone())
        );
        initial_mock.assert_async().await;
        cache.clear_memory();

        let cached_files = list_files(dir.path());
        assert_eq!(cached_files.len(), 1);
        let file = fs::File::options()
            .write(true)
            .open(&cached_files[0])
            .unwrap();
        file.set_modified(SystemTime::now() - Duration::from_secs(60))
            .unwrap();

        let refresh_mock = server
            .mock("GET", "/v1/ente.io")
            .with_status(200)
            .with_body(&new_png)
            .expect(1)
            .create_async()
            .await;

        assert_eq!(
            cache.fetch(&host("ente.io"), false).await,
            IconFetchResult::Found(old_png)
        );

        let deadline = Instant::now() + Duration::from_secs(3);
        while cache.get_cached(&host("ente.io")).as_deref() != Some(new_png.as_slice()) {
            assert!(
                Instant::now() < deadline,
                "background refresh did not update cache"
            );
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
        refresh_mock.assert_async().await;
    }

    #[tokio::test]
    async fn icon_cache_handles_key_rotation_tampering_and_clear_all() {
        let mut server = mockito::Server::new_async().await;
        let old_png = make_png(16, 16);
        let new_png = make_png(24, 24);
        let rotated_mock = server
            .mock("GET", "/v1/ente.io")
            .with_status(200)
            .with_body(&old_png)
            .expect(1)
            .create_async()
            .await;

        let dir = tempfile::tempdir().unwrap();
        let mut config1 = IconCacheConfig::new(
            dir.path().to_path_buf(),
            Key::from_bytes([0x11; Key::BYTES]),
        );
        config1.endpoint = server.url();
        let cache1 = IconCache::with_http(Http::new().unwrap(), config1).unwrap();
        assert_eq!(
            cache1.fetch(&host("ente.io"), false).await,
            IconFetchResult::Found(old_png)
        );
        rotated_mock.assert_async().await;

        let rotated_files = list_files(dir.path());
        assert_eq!(rotated_files.len(), 1);
        let key2_mock = server
            .mock("GET", "/v1/ente.io")
            .with_status(200)
            .with_body(&new_png)
            .expect(2)
            .create_async()
            .await;

        let mut config2 = IconCacheConfig::new(
            dir.path().to_path_buf(),
            Key::from_bytes([0x22; Key::BYTES]),
        );
        config2.endpoint = server.url();
        let cache2 = IconCache::with_http(Http::new().unwrap(), config2).unwrap();
        assert_eq!(
            cache2.fetch(&host("ente.io"), false).await,
            IconFetchResult::Found(new_png.clone())
        );

        let all_files = list_files(dir.path());
        assert_eq!(all_files.len(), 2);
        let key2_file = all_files.iter().find(|p| **p != rotated_files[0]).unwrap();
        let mut tampered = fs::read(key2_file).unwrap();
        let last = tampered.len() - 1;
        tampered[last] ^= 1;
        fs::write(key2_file, tampered).unwrap();

        cache2.clear_memory();
        assert_eq!(
            cache2.fetch(&host("ente.io"), false).await,
            IconFetchResult::Found(new_png)
        );
        assert!(key2_file.exists());
        key2_mock.assert_async().await;

        cache2.clear_all();
        assert_eq!(cache2.get_cached(&host("ente.io")), None);
        assert!(!dir.path().exists());
    }

    #[tokio::test]
    async fn icon_cache_honors_no_store_on_found_and_missing() {
        let mut server = mockito::Server::new_async().await;
        let png = make_png(32, 32);

        let found_mock = server
            .mock("GET", "/v1/nostore.example")
            .with_status(200)
            .with_header("cache-control", "public, no-store")
            .with_body(&png)
            .expect(2)
            .create_async()
            .await;

        let missing_mock = server
            .mock("GET", "/v1/nostore-miss.example")
            .with_status(404)
            .with_header("cache-control", "no-store")
            .expect(2)
            .create_async()
            .await;

        let dir = tempfile::tempdir().unwrap();
        let key_bytes = [0x44; Key::BYTES];
        let mut config = IconCacheConfig::new(dir.path().to_path_buf(), Key::from_bytes(key_bytes));
        config.endpoint = server.url();
        let cache = IconCache::with_http(Http::new().unwrap(), config).unwrap();

        assert_eq!(
            cache.fetch(&host("nostore.example"), false).await,
            IconFetchResult::Found(png.clone())
        );
        assert_eq!(cache.get_cached(&host("nostore.example")), None);
        assert!(list_files(dir.path()).is_empty());

        let mut config2 =
            IconCacheConfig::new(dir.path().to_path_buf(), Key::from_bytes(key_bytes));
        config2.endpoint = server.url();
        let cache2 = IconCache::with_http(Http::new().unwrap(), config2).unwrap();
        assert_eq!(
            cache2.fetch(&host("nostore.example"), false).await,
            IconFetchResult::Found(png)
        );
        found_mock.assert_async().await;

        assert_eq!(
            cache2.fetch(&host("nostore-miss.example"), false).await,
            IconFetchResult::Missing
        );
        assert_eq!(
            cache2.fetch(&host("nostore-miss.example"), false).await,
            IconFetchResult::Missing
        );
        missing_mock.assert_async().await;
    }

    #[test]
    fn decrypt_with_key_rejects_wrong_host() {
        let content_key = Key::from_bytes([0x55; Key::BYTES]);
        let png = make_png(16, 16);
        let encrypted = encrypt_with_key(&content_key, &host("a.example"), &png).unwrap();
        assert_eq!(
            decrypt_with_key(&content_key, &host("a.example"), &encrypted).unwrap(),
            png
        );
        assert!(decrypt_with_key(&content_key, &host("b.example"), &encrypted).is_err());
    }
}
