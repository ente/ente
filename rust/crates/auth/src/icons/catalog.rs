use std::collections::{HashMap, HashSet};
use std::sync::Arc;

use serde::Deserialize;

use super::IconHost;
use crate::{Error, Result};

#[derive(Clone, Copy, Debug, Eq, Hash, PartialEq)]
pub enum BundledIconSource {
    Simple,
    Custom,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct BundledIcon {
    pub title: String,
    pub source: BundledIconSource,
    pub stem: String,
    pub hex_color: Option<String>,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub enum ResolvedIcon {
    Empty,
    Bundled(BundledIcon),
    Website {
        host: IconHost,
        fallback: Option<BundledIcon>,
    },
    Fallback,
}

#[derive(Clone, Debug)]
struct CatalogEntry {
    icon: BundledIcon,
    alt_names: Vec<String>,
}

struct IconCatalogInner {
    entries: Vec<CatalogEntry>,
    custom_lookup: HashMap<String, BundledIcon>,
    simple_lookup: HashMap<String, BundledIcon>,
}

#[derive(Clone)]
pub struct IconCatalog(Arc<IconCatalogInner>);

#[derive(Deserialize)]
struct SimpleIconJson {
    title: String,
    slug: Option<String>,
    hex: Option<String>,
}

#[derive(Deserialize)]
struct CustomIconsFile {
    icons: Vec<CustomIconJson>,
}

#[derive(Deserialize)]
struct CustomIconJson {
    title: String,
    slug: Option<String>,
    hex: Option<String>,
    #[serde(rename = "altNames", default)]
    alt_names: Vec<String>,
}

fn normalize_provider_title(raw: &str) -> String {
    raw.replace(' ', "").to_lowercase()
}

pub fn normalize_simple_icon_name(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    for ch in input.chars() {
        match ch {
            'á' | 'à' | 'â' | 'ä' | 'ã' => out.push('a'),
            'é' | 'è' | 'ê' | 'ë' => out.push('e'),
            'í' | 'ì' | 'î' | 'ï' => out.push('i'),
            'ó' | 'ò' | 'ô' | 'ö' => out.push('o'),
            'ú' | 'ù' | 'û' | 'ü' => out.push('u'),
            'ç' => out.push('c'),
            'ñ' => out.push('n'),
            'ř' => out.push('r'),
            'š' => out.push('s'),
            'ż' => out.push('z'),
            '.' => out.push_str("dot"),
            '&' => out.push_str("and"),
            '+' => out.push_str("plus"),
            '-' | ':' | '\'' | '/' | '!' | '_' | '°' => {}
            _ => out.push(ch),
        }
    }
    out.trim().to_owned()
}

pub fn simple_icon_asset_stem(title: &str, slug: Option<&str>) -> String {
    slug.map_or_else(|| normalize_simple_icon_name(title), str::to_owned)
}

impl IconCatalog {
    pub fn empty() -> Self {
        Self(Arc::new(IconCatalogInner {
            entries: Vec::new(),
            custom_lookup: HashMap::new(),
            simple_lookup: HashMap::new(),
        }))
    }

    pub fn from_json(simple_icons_json: &[u8], custom_icons_json: &[u8]) -> Result<Self> {
        let simple_items: Vec<SimpleIconJson> =
            serde_json::from_slice(simple_icons_json).map_err(|_| Error::InvalidRecord)?;
        let custom_file: CustomIconsFile =
            serde_json::from_slice(custom_icons_json).map_err(|_| Error::InvalidRecord)?;

        let mut simple_lookup = HashMap::with_capacity(simple_items.len());
        let mut custom_lookup = HashMap::with_capacity(custom_file.icons.len() * 2);
        let mut processed_stems: HashSet<(BundledIconSource, String)> =
            HashSet::with_capacity(simple_items.len() + custom_file.icons.len());
        let mut picker_entries: HashMap<String, CatalogEntry> =
            HashMap::with_capacity(simple_items.len() + custom_file.icons.len());

        for item in simple_items {
            let title_key = normalize_provider_title(&item.title);
            let stem = simple_icon_asset_stem(&title_key, item.slug.as_deref());
            let icon = BundledIcon {
                title: title_key.clone(),
                source: BundledIconSource::Simple,
                stem: stem.clone(),
                hex_color: item.hex,
            };
            simple_lookup.insert(title_key.clone(), icon.clone());
            if processed_stems.insert((BundledIconSource::Simple, stem)) {
                picker_entries.insert(
                    title_key,
                    CatalogEntry {
                        icon,
                        alt_names: Vec::new(),
                    },
                );
            }
        }

        for item in custom_file.icons {
            let title_key = normalize_provider_title(&item.title);
            let stem = item.slug.unwrap_or_else(|| title_key.clone());
            let canonical_icon = BundledIcon {
                title: title_key.clone(),
                source: BundledIconSource::Custom,
                stem: stem.clone(),
                hex_color: item.hex.clone(),
            };
            custom_lookup.insert(title_key.clone(), canonical_icon.clone());

            let mut alt_keys = Vec::with_capacity(item.alt_names.len());
            for alt in item.alt_names {
                let alt_key = normalize_provider_title(&alt);
                custom_lookup.insert(
                    alt_key.clone(),
                    BundledIcon {
                        title: alt_key.clone(),
                        source: BundledIconSource::Custom,
                        stem: stem.clone(),
                        hex_color: item.hex.clone(),
                    },
                );
                alt_keys.push(alt_key);
            }

            if processed_stems.insert((BundledIconSource::Custom, stem)) {
                picker_entries.insert(
                    title_key,
                    CatalogEntry {
                        icon: canonical_icon,
                        alt_names: alt_keys,
                    },
                );
            }
        }

        let mut entries: Vec<CatalogEntry> = picker_entries.into_values().collect();
        entries.sort_unstable_by(|a, b| a.icon.title.cmp(&b.icon.title));

        Ok(Self(Arc::new(IconCatalogInner {
            entries,
            custom_lookup,
            simple_lookup,
        })))
    }

    pub async fn from_json_async(
        simple_icons_json: Vec<u8>,
        custom_icons_json: Vec<u8>,
    ) -> Result<Self> {
        tokio::task::spawn_blocking(move || Self::from_json(&simple_icons_json, &custom_icons_json))
            .await
            .map_err(|_| Error::InvalidRecord)?
    }

    pub fn len(&self) -> usize {
        self.0.entries.len()
    }

    pub fn is_empty(&self) -> bool {
        self.0.entries.is_empty()
    }

    pub fn get(&self, index: usize) -> Option<&BundledIcon> {
        self.0.entries.get(index).map(|entry| &entry.icon)
    }

    pub fn search(&self, query: &str) -> Vec<u32> {
        if query.is_empty() {
            return (0..self.0.entries.len() as u32).collect();
        }
        let q = query.to_lowercase();
        let q_compact = q.replace(' ', "");
        self.0
            .entries
            .iter()
            .enumerate()
            .filter_map(|(idx, entry)| {
                let title_match = entry.icon.title.contains(&q)
                    || (!q_compact.is_empty() && entry.icon.title.contains(&q_compact));
                let alt_match = entry.alt_names.iter().any(|alt| {
                    alt.contains(&q) || (!q_compact.is_empty() && alt.contains(&q_compact))
                });
                (title_match || alt_match).then_some(idx as u32)
            })
            .collect()
    }

    pub fn resolve(
        &self,
        provider: &str,
        icon_src: Option<&str>,
        remote_icons_enabled: bool,
    ) -> ResolvedIcon {
        let provider_title = normalize_provider_title(provider);
        if provider_title.is_empty() {
            return ResolvedIcon::Empty;
        }

        let bundled = self.resolve_bundled(&provider_title);
        if icon_src == Some("website") {
            if remote_icons_enabled && let Some(host) = IconHost::parse(provider) {
                return ResolvedIcon::Website {
                    host,
                    fallback: bundled,
                };
            }
            return bundled.map_or(ResolvedIcon::Fallback, ResolvedIcon::Bundled);
        }
        bundled.map_or(ResolvedIcon::Fallback, ResolvedIcon::Bundled)
    }

    fn resolve_bundled(&self, provider_title: &str) -> Option<BundledIcon> {
        if let Some(icon) = self.lookup_candidate(provider_title) {
            return Some(icon);
        }
        for sep in ['(', '.'] {
            if let Some((prefix, _)) = provider_title.split_once(sep)
                && let Some(icon) = self.lookup_candidate(prefix)
            {
                return Some(icon);
            }
        }
        None
    }

    fn lookup_candidate(&self, key: &str) -> Option<BundledIcon> {
        self.0
            .custom_lookup
            .get(key)
            .or_else(|| self.0.simple_lookup.get(key))
            .cloned()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample_catalog() -> IconCatalog {
        let simple = br#"[
            {"title": "GitHub", "hex": "181717"},
            {"title": ".NET", "hex": "512BD4"},
            {"title": "1&1", "hex": "003D8F"},
            {"title": "C++", "hex": "00599C"},
            {"title": "/e/", "hex": "000000"},
            {"title": "1.1.1.1", "hex": "221E68"},
            {"title": "DupSimple", "slug": "dupslug", "hex": "111111"},
            {"title": "DupSimpleTwo", "slug": "dupslug", "hex": "222222"},
            {"title": "SharedBrand", "hex": "AAAAAA"}
        ]"#;
        let custom = br#"{"icons": [
            {"title": "1984 Hosting", "slug": "1984", "hex": "000000"},
            {"title": "Aadhaar", "slug": "aadhaar", "altNames": ["uidai", "Unique Identification Authority of India"]},
            {"title": "SharedBrand", "slug": "shared-custom", "hex": "BBBBBB"},
            {"title": "DupCustomOne", "slug": "same-custom", "hex": "333333"},
            {"title": "DupCustomTwo", "slug": "same-custom", "hex": "444444"}
        ]}"#;
        IconCatalog::from_json(simple, custom).unwrap()
    }

    #[test]
    fn normalize_and_stem_match_dart_rules() {
        assert_eq!(normalize_simple_icon_name(".net"), "dotnet");
        assert_eq!(normalize_simple_icon_name("1&1"), "1and1");
        assert_eq!(normalize_simple_icon_name("c++"), "cplusplus");
        assert_eq!(normalize_simple_icon_name("/e/"), "e");
        assert_eq!(normalize_simple_icon_name("1.1.1.1"), "1dot1dot1dot1");
        assert_eq!(
            normalize_simple_icon_name("  áàâäãéèêëíìîïóòôöúùûüçñřšż-:!'_° "),
            "aaaaaeeeeiiiioooouuuucnrsz"
        );
        assert_eq!(
            simple_icon_asset_stem(".net", Some("customslug")),
            "customslug"
        );
        assert_eq!(simple_icon_asset_stem(".net", None), "dotnet");
    }

    #[test]
    fn from_json_deduplicates_stems_and_prefers_custom_over_simple() {
        let catalog = sample_catalog();
        // DupSimpleTwo shares stem "dupslug" with DupSimple, and DupCustomTwo shares "same-custom" with DupCustomOne.
        // SharedBrand exists in both, so custom overwrites simple in picker entries -> 9 simple + 5 custom - 2 dup stems - 1 shared = 11 entries.
        assert_eq!(catalog.len(), 11);

        let titles: Vec<&str> = (0..catalog.len())
            .map(|i| catalog.get(i).unwrap().title.as_str())
            .collect();
        let mut sorted = titles.clone();
        sorted.sort_unstable();
        assert_eq!(titles, sorted);

        let shared = (0..catalog.len())
            .filter_map(|i| catalog.get(i))
            .find(|icon| icon.title == "sharedbrand")
            .unwrap();
        assert_eq!(shared.source, BundledIconSource::Custom);
        assert_eq!(shared.stem, "shared-custom");
        assert_eq!(shared.hex_color.as_deref(), Some("BBBBBB"));
    }

    #[test]
    fn resolve_handles_empty_bundled_altnames_splits_website_and_fallback() {
        let catalog = sample_catalog();

        assert_eq!(catalog.resolve("   ", None, true), ResolvedIcon::Empty);

        assert_eq!(
            catalog.resolve("GitHub", None, false),
            ResolvedIcon::Bundled(BundledIcon {
                title: "github".to_owned(),
                source: BundledIconSource::Simple,
                stem: "github".to_owned(),
                hex_color: Some("181717".to_owned()),
            })
        );

        assert_eq!(
            catalog.resolve("UIDAI", None, false),
            ResolvedIcon::Bundled(BundledIcon {
                title: "uidai".to_owned(),
                source: BundledIconSource::Custom,
                stem: "aadhaar".to_owned(),
                hex_color: None,
            })
        );

        assert_eq!(
            catalog.resolve("GitHub (Work)", None, false),
            ResolvedIcon::Bundled(BundledIcon {
                title: "github".to_owned(),
                source: BundledIconSource::Simple,
                stem: "github".to_owned(),
                hex_color: Some("181717".to_owned()),
            })
        );

        assert_eq!(
            catalog.resolve("github.com", None, true),
            ResolvedIcon::Bundled(BundledIcon {
                title: "github".to_owned(),
                source: BundledIconSource::Simple,
                stem: "github".to_owned(),
                hex_color: Some("181717".to_owned()),
            })
        );

        assert_eq!(
            catalog.resolve("github.com", Some("website"), true),
            ResolvedIcon::Website {
                host: IconHost::parse("github.com").unwrap(),
                fallback: Some(BundledIcon {
                    title: "github".to_owned(),
                    source: BundledIconSource::Simple,
                    stem: "github".to_owned(),
                    hex_color: Some("181717".to_owned()),
                }),
            }
        );

        assert_eq!(
            catalog.resolve("zed.dev", Some("website"), false),
            ResolvedIcon::Fallback
        );
        assert_eq!(
            catalog.resolve("zed.dev", Some("website"), true),
            ResolvedIcon::Website {
                host: IconHost::parse("zed.dev").unwrap(),
                fallback: None,
            }
        );
        assert_eq!(
            catalog.resolve("Unknown Corp", Some("website"), true),
            ResolvedIcon::Fallback
        );
    }

    #[test]
    fn search_matches_titles_spaces_and_altnames() {
        let catalog = sample_catalog();
        assert_eq!(catalog.search("").len(), catalog.len());

        let uidai_hits = catalog.search("uidai");
        assert_eq!(uidai_hits.len(), 1);
        assert_eq!(
            catalog.get(uidai_hits[0] as usize).unwrap().title,
            "aadhaar"
        );

        let hosting_hits = catalog.search("1984 hosting");
        assert_eq!(hosting_hits.len(), 1);
        assert_eq!(
            catalog.get(hosting_hits[0] as usize).unwrap().title,
            "1984hosting"
        );

        assert!(catalog.search("nomatchxyz").is_empty());
    }
}
