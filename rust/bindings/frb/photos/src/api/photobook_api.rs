use ente_photobook::{album, layout};

pub struct PhotobookFile {
    pub id: i64,
    pub file_type: i32,
    pub name: String,
    pub created_at_micros: i64,
    pub width: u32,
    pub height: u32,
}

pub struct PhotobookSlot {
    pub file_id: i64,
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
}

fn album_photo(file: album::AlbumFile<'_>) -> Option<layout::Photo> {
    match file.entry() {
        album::AlbumEntry::Image(photo) | album::AlbumEntry::LivePhoto(photo) => Some(photo),
        _ => None,
    }
}

#[flutter_rust_bridge::frb(sync)]
pub fn photobook_has_photos(files: Vec<(i32, String)>) -> bool {
    files.iter().any(|(file_type, name)| {
        album_photo(album::AlbumFile {
            file_type: *file_type,
            name,
            id: 0,
            created_at_micros: 0,
            width: None,
            height: None,
        })
        .is_some()
    })
}

pub fn photobook_preview(files: Vec<PhotobookFile>) -> Vec<Vec<PhotobookSlot>> {
    let photos: Vec<_> = files
        .iter()
        .filter_map(|file| {
            album_photo(album::AlbumFile {
                id: file.id,
                file_type: file.file_type,
                name: &file.name,
                created_at_micros: file.created_at_micros,
                width: Some(file.width),
                height: Some(file.height),
            })
        })
        .collect();
    let pages = layout::imported_book(&photos);
    layout::spreads(pages.len())
        .into_iter()
        .flat_map(|spread| [spread.left, spread.right])
        .filter_map(|side| match side {
            layout::Side::Outside => None,
            layout::Side::Blank => Some(Vec::new()),
            layout::Side::Page(i) => Some(
                pages[i]
                    .photo_indices
                    .iter()
                    .zip(pages[i].frames())
                    .filter_map(|(&index, frame)| {
                        Some(PhotobookSlot {
                            file_id: photos[index].file_id?,
                            x: frame.x,
                            y: frame.y,
                            width: frame.width,
                            height: frame.height,
                        })
                    })
                    .collect(),
            ),
        })
        .collect()
}
