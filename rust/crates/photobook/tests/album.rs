use ente_photobook::{
    album::{self, AlbumEntry, AlbumFile},
    format::MIN_PAGES,
    variants::variant,
};

const IMAGE: AlbumFile<'static> = AlbumFile {
    id: 42,
    file_type: 0,
    name: "summer.JPG",
    created_at_micros: 1_500,
    width: Some(1600),
    height: Some(900),
};

#[test]
fn album_images_preserve_identity_and_round_to_layout_milliseconds() {
    for (micros, millis) in [(1_499, 1), (1_500, 2), (-1_500, -1), (-1_501, -2)] {
        let file = AlbumFile {
            created_at_micros: micros,
            ..IMAGE
        };
        let AlbumEntry::Image(photo) = file.entry() else {
            panic!("expected a supported image");
        };
        assert_eq!(photo.file_id, Some(42));
        assert_eq!(photo.date_taken_ms, millis);
        assert_eq!((photo.width, photo.height), (1600, 900));
    }
}

#[test]
fn live_photos_do_not_require_an_image_extension_or_dimensions() {
    let file = AlbumFile {
        file_type: 2,
        name: "summer.zip",
        width: None,
        height: None,
        ..IMAGE
    };
    let AlbumEntry::LivePhoto(photo) = file.entry() else {
        panic!("expected a Live Photo");
    };
    assert_eq!((photo.width, photo.height), (0, 0));
}

#[test]
fn unsupported_images_are_reported_but_other_files_are_ignored() {
    let raw = AlbumFile {
        name: "summer.dng",
        ..IMAGE
    };
    assert!(matches!(raw.entry(), AlbumEntry::UnsupportedImage));
    for file_type in [1, 99] {
        let file = AlbumFile { file_type, ..IMAGE };
        assert!(matches!(file.entry(), AlbumEntry::Ignored));
    }
}

#[test]
fn preview_and_button_agree_on_printable_album_files() {
    const RAW: AlbumFile = AlbumFile {
        name: "raw.dng",
        ..IMAGE
    };
    const VIDEO: AlbumFile = AlbumFile {
        file_type: 1,
        ..IMAGE
    };
    const LIVE: AlbumFile = AlbumFile {
        id: 7,
        file_type: 2,
        name: "live.zip",
        created_at_micros: 3_000,
        ..IMAGE
    };
    assert!(!album::has_photos([RAW, VIDEO]));
    assert_eq!(album::preview([RAW, VIDEO]).count(), 0);
    assert!(album::has_photos([LIVE]));
    let faces: Vec<_> = album::preview([LIVE, VIDEO, IMAGE, RAW]).collect();
    assert_eq!(faces.len(), MIN_PAGES + 2);
    let placed: Vec<_> = faces
        .iter()
        .enumerate()
        .flat_map(|(face, slots)| {
            slots
                .iter()
                .map(move |slot| (face, slot.file_id, slot.frame))
        })
        .collect();
    assert_eq!(
        placed,
        [
            (0, 42, variant("1-full").unwrap().frames[0]),
            (2, 7, variant("1-moderate").unwrap().frames[0]),
        ]
    );
}
