use std::collections::{HashMap, HashSet};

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
    pub rgb: Option<u32>,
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

struct PickerEntry {
    icon_index: u32,
    alt_names: Vec<String>,
}

pub struct IconCatalog {
    icons: Vec<BundledIcon>,
    picker: Vec<PickerEntry>,
    lookup: HashMap<String, u32>,
}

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

fn parse_hex_rgb(hex: Option<&str>) -> Option<u32> {
    let hex = hex?.trim();
    if hex.len() != 6 || !hex.bytes().all(|b| b.is_ascii_hexdigit()) {
        return None;
    }
    u32::from_str_radix(hex, 16).ok()
}

fn normalize_simple_icon_name(input: &str) -> String {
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

fn simple_icon_asset_stem(title: &str, slug: Option<&str>) -> String {
    slug.map_or_else(|| normalize_simple_icon_name(title), str::to_owned)
}

impl IconCatalog {
    pub fn empty() -> Self {
        Self {
            icons: Vec::new(),
            picker: Vec::new(),
            lookup: HashMap::new(),
        }
    }

    pub fn from_json(simple_icons_json: &[u8], custom_icons_json: &[u8]) -> Result<Self> {
        let simple_items: Vec<SimpleIconJson> =
            serde_json::from_slice(simple_icons_json).map_err(|_| Error::InvalidIconCatalog)?;
        let custom_file: CustomIconsFile =
            serde_json::from_slice(custom_icons_json).map_err(|_| Error::InvalidIconCatalog)?;

        let total = simple_items.len() + custom_file.icons.len();
        let mut icons = Vec::with_capacity(total);
        let mut lookup = HashMap::with_capacity(total + custom_file.icons.len());
        let mut processed_stems: HashSet<(BundledIconSource, String)> =
            HashSet::with_capacity(total);
        let mut picker = Vec::with_capacity(total);

        for item in simple_items {
            let title_key = normalize_provider_title(&item.title);
            let stem = simple_icon_asset_stem(&title_key, item.slug.as_deref());
            let idx = icons.len() as u32;
            icons.push(BundledIcon {
                title: title_key.clone(),
                source: BundledIconSource::Simple,
                stem: stem.clone(),
                rgb: parse_hex_rgb(item.hex.as_deref()),
            });
            lookup.insert(title_key, idx);
            if processed_stems.insert((BundledIconSource::Simple, stem)) {
                picker.push(PickerEntry {
                    icon_index: idx,
                    alt_names: Vec::new(),
                });
            }
        }

        for item in custom_file.icons {
            let title_key = normalize_provider_title(&item.title);
            let stem = item.slug.unwrap_or_else(|| title_key.clone());
            let idx = icons.len() as u32;
            icons.push(BundledIcon {
                title: title_key.clone(),
                source: BundledIconSource::Custom,
                stem: stem.clone(),
                rgb: parse_hex_rgb(item.hex.as_deref()),
            });
            lookup.insert(title_key, idx);

            let mut alt_keys = Vec::with_capacity(item.alt_names.len());
            for alt in item.alt_names {
                let alt_key = normalize_provider_title(&alt);
                lookup.insert(alt_key.clone(), idx);
                alt_keys.push(alt_key);
            }

            if processed_stems.insert((BundledIconSource::Custom, stem)) {
                picker.push(PickerEntry {
                    icon_index: idx,
                    alt_names: alt_keys,
                });
            }
        }

        picker.retain(|entry| {
            lookup.get(&icons[entry.icon_index as usize].title) == Some(&entry.icon_index)
        });
        picker.sort_unstable_by(|a, b| {
            icons[a.icon_index as usize]
                .title
                .cmp(&icons[b.icon_index as usize].title)
        });

        Ok(Self {
            icons,
            picker,
            lookup,
        })
    }

    pub async fn from_json_async(
        simple_icons_json: Vec<u8>,
        custom_icons_json: Vec<u8>,
    ) -> Result<Self> {
        tokio::task::spawn_blocking(move || Self::from_json(&simple_icons_json, &custom_icons_json))
            .await
            .map_err(|_| Error::InvalidIconCatalog)?
    }

    pub fn len(&self) -> usize {
        self.picker.len()
    }

    pub fn is_empty(&self) -> bool {
        self.picker.is_empty()
    }

    pub fn get(&self, index: usize) -> Option<&BundledIcon> {
        self.picker
            .get(index)
            .map(|entry| &self.icons[entry.icon_index as usize])
    }

    pub fn search(&self, query: &str) -> Vec<u32> {
        if query.is_empty() {
            return (0..self.picker.len() as u32).collect();
        }
        let q = normalize_provider_title(query);
        if q.is_empty() {
            return Vec::new();
        }
        self.picker
            .iter()
            .enumerate()
            .filter_map(|(idx, entry)| {
                let title = &self.icons[entry.icon_index as usize].title;
                (title.contains(&q) || entry.alt_names.iter().any(|alt| alt.contains(&q)))
                    .then_some(idx as u32)
            })
            .collect()
    }

    pub fn resolve(&self, provider: &str, prefer_website: bool) -> ResolvedIcon {
        let provider_title = normalize_provider_title(provider);
        if provider_title.is_empty() {
            return ResolvedIcon::Empty;
        }

        let bundled = self.resolve_bundled(&provider_title);
        if prefer_website && let Some(host) = IconHost::parse(provider) {
            return ResolvedIcon::Website {
                host,
                fallback: bundled,
            };
        }
        bundled.map_or(ResolvedIcon::Fallback, ResolvedIcon::Bundled)
    }

    fn resolve_bundled(&self, provider_title: &str) -> Option<BundledIcon> {
        if let Some(&idx) = self.lookup.get(provider_title) {
            return Some(self.icons[idx as usize].clone());
        }
        for sep in ['(', '.'] {
            if let Some((prefix, _)) = provider_title.split_once(sep)
                && let Some(&idx) = self.lookup.get(prefix)
            {
                return Some(self.icons[idx as usize].clone());
            }
        }
        None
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
            {"title": "SharedBrand", "hex": "AAAAAA"},
            {"title": "Brave", "hex": "FB542B"}
        ]"#;
        let custom = br#"{"icons": [
            {"title": "1984 Hosting", "slug": "1984", "hex": "000000"},
            {"title": "Aadhaar", "slug": "aadhaar", "altNames": ["uidai", "Unique Identification Authority of India"]},
            {"title": "SharedBrand", "slug": "shared-custom", "hex": "BBBBBB"},
            {"title": "DupCustomOne", "slug": "same-custom", "hex": "333333"},
            {"title": "DupCustomTwo", "slug": "same-custom", "hex": "444444"},
            {"title": "Brave Creators", "slug": "brave_creators", "altNames": ["Brave"]}
        ]}"#;
        IconCatalog::from_json(simple, custom).unwrap()
    }

    #[test]
    fn normalize_stem_and_hex_match_rules() {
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

        assert_eq!(parse_hex_rgb(Some("181717")), Some(0x18_17_17));
        assert_eq!(parse_hex_rgb(Some("512BD4")), Some(0x51_2b_d4));
        assert_eq!(parse_hex_rgb(Some("bad")), None);
        assert_eq!(parse_hex_rgb(None), None);
    }

    #[test]
    fn from_json_deduplicates_stems_and_prefers_custom_over_simple() {
        let catalog = sample_catalog();
        assert_eq!(catalog.len(), 12);

        let titles: Vec<&str> = (0..catalog.len())
            .map(|i| catalog.get(i).unwrap().title.as_str())
            .collect();
        let mut sorted = titles.clone();
        sorted.sort_unstable();
        assert_eq!(titles, sorted);
        assert!(!titles.contains(&"brave"));

        for i in 0..catalog.len() {
            let icon = catalog.get(i).unwrap();
            assert_eq!(
                catalog.resolve(&icon.title, false),
                ResolvedIcon::Bundled(icon.clone())
            );
        }

        let shared = (0..catalog.len())
            .filter_map(|i| catalog.get(i))
            .find(|icon| icon.title == "sharedbrand")
            .unwrap();
        assert_eq!(shared.source, BundledIconSource::Custom);
        assert_eq!(shared.stem, "shared-custom");
        assert_eq!(shared.rgb, Some(0xbb_bb_bb));
    }

    #[test]
    fn from_json_rejects_malformed_json_with_invalid_icon_catalog() {
        let err = IconCatalog::from_json(b"{", br#"{"icons":[]}"#)
            .err()
            .unwrap();
        assert!(matches!(err, Error::InvalidIconCatalog));
    }

    #[test]
    fn resolve_handles_empty_bundled_altnames_splits_website_and_fallback() {
        let catalog = sample_catalog();

        assert_eq!(catalog.resolve("   ", true), ResolvedIcon::Empty);

        assert_eq!(
            catalog.resolve("GitHub", false),
            ResolvedIcon::Bundled(BundledIcon {
                title: "github".to_owned(),
                source: BundledIconSource::Simple,
                stem: "github".to_owned(),
                rgb: Some(0x18_17_17),
            })
        );

        assert_eq!(
            catalog.resolve("UIDAI", false),
            ResolvedIcon::Bundled(BundledIcon {
                title: "aadhaar".to_owned(),
                source: BundledIconSource::Custom,
                stem: "aadhaar".to_owned(),
                rgb: None,
            })
        );

        assert_eq!(
            catalog.resolve("GitHub (Work)", false),
            ResolvedIcon::Bundled(BundledIcon {
                title: "github".to_owned(),
                source: BundledIconSource::Simple,
                stem: "github".to_owned(),
                rgb: Some(0x18_17_17),
            })
        );

        assert_eq!(
            catalog.resolve("github.com", false),
            ResolvedIcon::Bundled(BundledIcon {
                title: "github".to_owned(),
                source: BundledIconSource::Simple,
                stem: "github".to_owned(),
                rgb: Some(0x18_17_17),
            })
        );

        assert_eq!(
            catalog.resolve("github.com", true),
            ResolvedIcon::Website {
                host: IconHost::parse("github.com").unwrap(),
                fallback: Some(BundledIcon {
                    title: "github".to_owned(),
                    source: BundledIconSource::Simple,
                    stem: "github".to_owned(),
                    rgb: Some(0x18_17_17),
                }),
            }
        );

        assert_eq!(catalog.resolve("zed.dev", false), ResolvedIcon::Fallback);
        assert_eq!(
            catalog.resolve("zed.dev", true),
            ResolvedIcon::Website {
                host: IconHost::parse("zed.dev").unwrap(),
                fallback: None,
            }
        );
        assert_eq!(
            catalog.resolve("Unknown Corp", true),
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

        let brave_hits = catalog.search("brave");
        assert_eq!(brave_hits.len(), 1);
        assert_eq!(
            catalog.get(brave_hits[0] as usize).unwrap().title,
            "bravecreators"
        );

        assert!(catalog.search("   ").is_empty());
        assert!(catalog.search("nomatchxyz").is_empty());
    }
}
