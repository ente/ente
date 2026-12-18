use crate::{format::supports_image, layout::Photo};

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
