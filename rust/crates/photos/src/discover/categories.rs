use super::DiscoverQuery;
use crate::files::Kind;

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Category {
    pub title: &'static str,
    pub query: &'static str,
    pub minimum_similarity: f64,
    pub includes_videos: bool,
}

impl Category {
    pub fn query(&self) -> DiscoverQuery {
        DiscoverQuery {
            query: self.query.to_owned(),
            minimum_similarity: self.minimum_similarity,
        }
    }

    pub fn includes(&self, kind: Kind) -> bool {
        self.includes_videos || kind != Kind::Video
    }
}

const fn category(
    title: &'static str,
    query: &'static str,
    minimum_similarity: f64,
    includes_videos: bool,
) -> Category {
    Category {
        title,
        query,
        minimum_similarity,
        includes_videos,
    }
}

pub static CATEGORIES: [Category; 16] = [
    category("Identity", "identity documents and cards", 0.20, false),
    category("Screenshots", "screenshots", 0.18, false),
    category(
        "QR Codes",
        "image containing a black and white QR code",
        0.20,
        false,
    ),
    category("Receipts", "receipts, bills and invoices", 0.20, true),
    category(
        "Notes",
        "screenshots of digital notes, photos of notebook and whiteboards",
        0.20,
        true,
    ),
    category("Memes", "memes", 0.18, true),
    category("Visiting Cards", "business card", 0.20, false),
    category("Babies", "photo of toddler", 0.20, true),
    category("Pets", "photos of pets", 0.20, true),
    category("Selfies", "selfie", 0.18, true),
    category("Wallpapers", "high resolution hd wallpaper", 0.18, false),
    category("Food", "photo of food", 0.20, true),
    category("Celebrations", "celebration with friends", 0.20, true),
    category("Sunset", "photo of setting sun", 0.20, true),
    category("Hills", "photo of mountains or hills", 0.20, true),
    category(
        "Greenery",
        "outdoor photo of trees, leaves, flowers",
        0.20,
        true,
    ),
];

#[cfg(test)]
mod tests {
    use std::path::Path;

    use super::{CATEGORIES, Category};
    use crate::files::Kind;

    #[test]
    fn categories_follow_the_bundled_prompts() {
        let path = Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../../mobile/apps/photos/assets/discover.json");
        let prompts: serde_json::Value =
            serde_json::from_str(&std::fs::read_to_string(path).unwrap()).unwrap();
        let bundled: Vec<(&str, &str, f64, bool)> = prompts["prompts"]
            .as_array()
            .unwrap()
            .iter()
            .map(|prompt| {
                (
                    prompt["title"].as_str().unwrap(),
                    prompt["query"].as_str().unwrap(),
                    prompt["minScore"].as_f64().unwrap(),
                    prompt["showVideo"].as_bool().unwrap_or(true),
                )
            })
            .collect();
        let ported: Vec<(&str, &str, f64, bool)> = CATEGORIES
            .iter()
            .map(|category| {
                (
                    category.title,
                    category.query,
                    category.minimum_similarity,
                    category.includes_videos,
                )
            })
            .collect();

        assert_eq!(ported, bundled);
    }

    #[test]
    fn categories_without_videos_still_include_live_photos() {
        let screenshots = CATEGORIES
            .iter()
            .find(|category| category.title == "Screenshots")
            .unwrap();
        let receipts = CATEGORIES
            .iter()
            .find(|category| category.title == "Receipts")
            .unwrap();

        let included = |category: &Category| {
            [Kind::Image, Kind::Video, Kind::LivePhoto, Kind::Unknown]
                .map(|kind| category.includes(kind))
        };
        assert_eq!(included(screenshots), [true, false, true, true]);
        assert_eq!(included(receipts), [true, true, true, true]);
        assert_eq!(screenshots.query().query, "screenshots");
        assert_eq!(screenshots.query().minimum_similarity, 0.18);
    }
}
