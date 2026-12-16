use ente_photobook::album::{AlbumEntry, AlbumFile};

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
