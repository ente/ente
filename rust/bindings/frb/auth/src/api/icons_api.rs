use std::path::PathBuf;

use ente_auth::icons::{
    IconCache, IconCacheConfig, IconFetchResult as CoreIconFetchResult, IconHost,
    clear_cache_dir_async,
};
use ente_core::crypto::Key;
use flutter_rust_bridge::frb;

#[frb(opaque)]
pub struct RemoteIconCache(IconCache);

#[frb(non_opaque)]
pub enum IconFetchResult {
    Found { bytes: Vec<u8> },
    Missing,
    Unavailable,
}

#[frb(sync)]
pub fn extract_icon_host(raw: String) -> Option<String> {
    IconHost::parse(&raw).map(IconHost::into_string)
}

#[frb(sync)]
pub fn open_remote_icon_cache(
    cache_dir: String,
    master_key: Vec<u8>,
    endpoint: Option<String>,
) -> Result<RemoteIconCache, String> {
    let key = Key::try_from_slice(&master_key).map_err(|err| ente_core::error::chain(&err))?;
    let mut config = IconCacheConfig::new(PathBuf::from(cache_dir), key);
    if let Some(endpoint) = endpoint {
        config.endpoint = endpoint;
    }
    IconCache::open(config).map(RemoteIconCache)
}

pub async fn clear_remote_icon_cache_dir(cache_dir: String) {
    clear_cache_dir_async(PathBuf::from(cache_dir)).await;
}

impl RemoteIconCache {
    #[frb(sync)]
    pub fn get_cached(&self, host: String) -> Option<Vec<u8>> {
        let host = IconHost::parse(&host)?;
        self.0.get_cached(&host)
    }

    pub async fn fetch(&self, host: String, bypass_backoff: bool) -> IconFetchResult {
        let Some(host) = IconHost::parse(&host) else {
            return IconFetchResult::Missing;
        };
        match self.0.fetch(&host, bypass_backoff).await {
            CoreIconFetchResult::Found(bytes) => IconFetchResult::Found { bytes },
            CoreIconFetchResult::Missing => IconFetchResult::Missing,
            CoreIconFetchResult::Unavailable => IconFetchResult::Unavailable,
        }
    }

    #[frb(sync)]
    pub fn clear_memory(&self) {
        self.0.clear_memory();
    }

    pub async fn clear_all(&self) {
        self.0.clear_all_async().await;
    }
}
