use crate::{
    format::supports_image,
    layout::{self, Photo},
    variants::Frame,
};

#[derive(Default)]
pub struct AlbumFile<'a> {
    pub id: i64,
    pub file_type: i32,
    pub name: &'a str,
    pub created_at_micros: i64,
    pub width: Option<u32>,
    pub height: Option<u32>,
}

#[derive(Debug)]
pub enum AlbumEntry {
    Image(Photo),
    LivePhoto(Photo),
    UnsupportedImage,
    Ignored,
}

impl AlbumFile<'_> {
    fn photo(&self) -> Option<Photo> {
        match self.entry() {
            AlbumEntry::Image(photo) | AlbumEntry::LivePhoto(photo) => Some(photo),
            AlbumEntry::UnsupportedImage | AlbumEntry::Ignored => None,
        }
    }

    pub fn entry(&self) -> AlbumEntry {
        let photo = Photo {
            file_id: Some(self.id),
            date_taken_ms: self.created_at_micros.div_euclid(1000)
                + i64::from(self.created_at_micros.rem_euclid(1000) >= 500),
            width: self.width.unwrap_or_default(),
            height: self.height.unwrap_or_default(),
        };
        match self.file_type {
            0 if supports_image(self.name, "") => AlbumEntry::Image(photo),
            0 => AlbumEntry::UnsupportedImage,
            2 => AlbumEntry::LivePhoto(photo),
            _ => AlbumEntry::Ignored,
        }
    }
}

pub fn has_photos<'a>(files: impl IntoIterator<Item = AlbumFile<'a>>) -> bool {
    files.into_iter().any(|file| file.photo().is_some())
}

pub struct PreviewSlot {
    pub file_id: i64,
    pub frame: Frame,
}

pub fn preview<'a>(
    files: impl IntoIterator<Item = AlbumFile<'a>>,
) -> impl Iterator<Item = Vec<PreviewSlot>> {
    let photos: Vec<_> = files.into_iter().filter_map(|file| file.photo()).collect();
    let pages = layout::imported_book(&photos);
    layout::flip_pages(pages.len()).map(move |face| {
        let Some(index) = face.page_index else {
            return Vec::new();
        };
        let page = &pages[index];
        page.photo_indices
            .iter()
            .zip(page.frames())
            .filter_map(|(&index, &frame)| {
                Some(PreviewSlot {
                    file_id: photos[index].file_id?,
                    frame,
                })
            })
            .collect()
    })
}
