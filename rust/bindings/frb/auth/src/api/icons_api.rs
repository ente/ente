use std::path::PathBuf;
use std::sync::{Arc, OnceLock};

use ente_auth::icons::{IconCache, IconCacheConfig};
use ente_core::crypto::Key;
use ente_core::http::Http;
use flutter_rust_bridge::frb;

static HTTP: OnceLock<Result<Http, String>> = OnceLock::new();

#[frb(non_opaque)]
pub enum IconFetchError {
    Other { message: String },
}

fn shared_http() -> Result<Http, IconFetchError> {
    HTTP.get_or_init(|| Http::new().map_err(|err| ente_core::error::chain(&err)))
        .clone()
        .map_err(|message| IconFetchError::Other { message })
}

#[frb(opaque)]
#[derive(Clone)]
pub struct RemoteIconCache(Arc<IconCache>);

#[frb(sync)]
pub fn extract_icon_host(raw: String) -> Option<String> {
    ente_auth::icons::extract_host(&raw)
}

#[frb(sync)]
pub fn clear_remote_icon_cache_dir(cache_dir: String) {
    ente_auth::icons::clear_cache_dir(std::path::Path::new(&cache_dir));
}

#[frb(sync)]
pub fn create_remote_icon_cache(
    endpoint: String,
    cache_dir: Option<String>,
    cache_key: Option<Vec<u8>>,
) -> Result<RemoteIconCache, IconFetchError> {
    let http = shared_http()?;
    let cache_key = match cache_key {
        Some(bytes) => Some(
            Key::try_from_slice(&bytes).map_err(|err| IconFetchError::Other {
                message: ente_core::error::chain(&err),
            })?,
        ),
        None => None,
    };
    let config = IconCacheConfig {
        endpoint,
        cache_dir: cache_dir.map(PathBuf::from),
        cache_key,
        ..Default::default()
    };
    Ok(RemoteIconCache(Arc::new(IconCache::new(http, config))))
}

impl RemoteIconCache {
    #[frb(sync)]
    pub fn get_cached(&self, host: String) -> Option<Vec<u8>> {
        self.0.get_cached(&host)
    }

    #[frb(sync)]
    pub fn is_known_missing(&self, host: String) -> bool {
        self.0.is_known_missing(&host)
    }

    pub async fn fetch(&self, host: String) -> Option<Vec<u8>> {
        self.0.fetch(&host).await
    }

    #[frb(sync)]
    pub fn clear_memory(&self) {
        self.0.clear_memory();
    }

    #[frb(sync)]
    pub fn clear_all(&self) {
        self.0.clear_all();
    }
}
