use std::path::PathBuf;

use ente_auth::icons::{
    BundledIcon as CoreBundledIcon, BundledIconSource as CoreBundledIconSource, IconCache,
    IconCacheConfig, IconCatalog as CoreIconCatalog, IconFetchResult as CoreIconFetchResult,
    IconHost, ResolvedIcon as CoreResolvedIcon, clear_cache_dir_async,
};
use ente_core::crypto::Key;
use flutter_rust_bridge::frb;

#[frb(opaque)]
pub struct RemoteIconCache(IconCache);

#[frb(opaque)]
pub struct IconCatalog(CoreIconCatalog);

#[frb(non_opaque)]
pub enum BundledIconSource {
    Simple,
    Custom,
}

#[frb(non_opaque)]
pub struct BundledIcon {
    pub title: String,
    pub source: BundledIconSource,
    pub stem: String,
    pub rgb: Option<u32>,
    pub fill: bool,
}

#[frb(non_opaque)]
pub enum ResolvedIcon {
    Empty,
    Bundled {
        icon: BundledIcon,
    },
    Website {
        host: String,
        fallback: Option<BundledIcon>,
    },
    Fallback,
}

impl From<CoreBundledIcon> for BundledIcon {
    fn from(icon: CoreBundledIcon) -> Self {
        Self {
            title: icon.title,
            source: match icon.source {
                CoreBundledIconSource::Simple => BundledIconSource::Simple,
                CoreBundledIconSource::Custom => BundledIconSource::Custom,
            },
            stem: icon.stem,
            rgb: icon.rgb,
            fill: icon.fill,
        }
    }
}

pub async fn load_icon_catalog(
    simple_icons_json: Vec<u8>,
    custom_icons_json: Vec<u8>,
) -> Result<IconCatalog, String> {
    CoreIconCatalog::from_json_async(simple_icons_json, custom_icons_json)
        .await
        .map(IconCatalog)
        .map_err(|err| ente_core::error::chain(&err))
}

#[frb(sync)]
pub fn empty_icon_catalog() -> IconCatalog {
    IconCatalog(CoreIconCatalog::empty())
}

impl IconCatalog {
    #[frb(sync)]
    pub fn len(&self) -> u32 {
        self.0.len() as u32
    }

    #[frb(sync)]
    pub fn is_empty(&self) -> bool {
        self.0.is_empty()
    }

    #[frb(sync)]
    pub fn entry_at(&self, index: u32) -> Option<BundledIcon> {
        self.0.get(index as usize).cloned().map(Into::into)
    }

    #[frb(sync)]
    pub fn search(&self, query: String) -> Vec<u32> {
        self.0.search(&query)
    }

    #[frb(sync)]
    pub fn resolve(&self, provider: String, prefer_website: bool) -> ResolvedIcon {
        match self.0.resolve(&provider, prefer_website) {
            CoreResolvedIcon::Empty => ResolvedIcon::Empty,
            CoreResolvedIcon::Bundled(icon) => ResolvedIcon::Bundled { icon: icon.into() },
            CoreResolvedIcon::Website { host, fallback } => ResolvedIcon::Website {
                host: host.into_string(),
                fallback: fallback.map(Into::into),
            },
            CoreResolvedIcon::Fallback => ResolvedIcon::Fallback,
        }
    }
}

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
    key: Vec<u8>,
    endpoint: Option<String>,
) -> Result<RemoteIconCache, String> {
    let key = Key::try_from_slice(&key).map_err(|err| ente_core::error::chain(&err))?;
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

    pub fn discard_invalid(&self, host: String, bytes: Vec<u8>) {
        if let Some(host) = IconHost::parse(&host) {
            self.0.discard_invalid(&host, &bytes);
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
