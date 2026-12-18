use ente_core::crypto::Key;
use ente_frb_lib::session::{Session, SessionError};
use ente_photobook::{album, import};

pub async fn create_photobook_import_link(
    session: &Session,
    collection_id: i64,
    collection_key: Vec<u8>,
    encrypted_name: Option<String>,
    name_decryption_nonce: Option<String>,
    editor_origin: String,
) -> Result<String, SessionError> {
    Ok(import::create_link(
        session.as_ref(),
        import::ShareableCollection {
            id: collection_id,
            key: &Key::try_from_slice(&collection_key)?,
            encrypted_name: encrypted_name.as_deref(),
            name_decryption_nonce: name_decryption_nonce.as_deref(),
        },
        &editor_origin,
    )
    .await?
    .into())
}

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

#[flutter_rust_bridge::frb(sync)]
pub fn photobook_has_photos(files: Vec<(i32, String)>) -> bool {
    album::has_photos(files.iter().map(|(file_type, name)| album::AlbumFile {
        file_type: *file_type,
        name,
        ..Default::default()
    }))
}

pub fn photobook_preview(files: Vec<PhotobookFile>) -> Vec<Vec<PhotobookSlot>> {
    album::preview(files.iter().map(|file| album::AlbumFile {
        id: file.id,
        file_type: file.file_type,
        name: &file.name,
        created_at_micros: file.created_at_micros,
        width: Some(file.width),
        height: Some(file.height),
    }))
    .map(|slots| {
        slots
            .into_iter()
            .map(|slot| PhotobookSlot {
                file_id: slot.file_id,
                x: slot.frame.x,
                y: slot.frame.y,
                width: slot.frame.width,
                height: slot.frame.height,
            })
            .collect()
    })
    .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn preview_keeps_the_blank_inside_cover_before_the_first_interior_photo() {
        let files = [2, 1].map(|id| PhotobookFile {
            id,
            file_type: 0,
            name: format!("{id}.jpg"),
            created_at_micros: id * 1000,
            width: 800,
            height: 600,
        });
        let faces = photobook_preview(files.into());
        assert_eq!(faces.len(), ente_photobook::format::MIN_PAGES + 2);
        assert_eq!(faces[0][0].file_id, 1);
        assert!(faces[1].is_empty());
        assert_eq!(faces[2][0].file_id, 2);
        assert!(faces[3..].iter().all(Vec::is_empty));
    }
}
