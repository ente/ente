use ente_photobook::{
    format::{MAX_PAGES, MIN_PAGES},
    layout::{Photo, capacity, imported_book, ordered_indices, selected_indices, spreads},
    variants::{VARIANTS, variant},
};

const PHOTO: Photo = Photo {
    date_taken_ms: 0,
    file_id: None,
    width: 1200,
    height: 800,
};

#[test]
fn equal_timestamps_keep_device_order_and_use_album_file_ids() {
    assert_eq!(ordered_indices(&[PHOTO; 3]), [0, 1, 2]);
    let photos = [7, 9, 5].map(|id| Photo {
        file_id: Some(id),
        ..PHOTO
    });
    assert_eq!(ordered_indices(&photos), [2, 0, 1]);
}

#[test]
fn empty_and_single_photo_imports() {
    assert!(imported_book(&[]).is_empty());
    assert!(spreads(0).is_empty());
    let pages = imported_book(&[PHOTO]);
    assert_eq!(pages.len(), MIN_PAGES);
    assert_eq!(pages[0].variant, Some("1-full"));
    assert!(pages[1..].iter().all(|page| page.frames().is_empty()));
}

#[test]
fn oversized_album_fits_and_keeps_both_ends() {
    let photos = vec![PHOTO; 1000];
    let selected = selected_indices(&photos);
    assert_eq!(selected.len(), capacity(MAX_PAGES));
    assert_eq!(selected.first(), Some(&0));
    assert_eq!(selected.last(), Some(&999));
    assert!(selected.windows(2).all(|pair| pair[0] < pair[1]));
    let pages = imported_book(&photos);
    assert_eq!(pages.len(), MAX_PAGES);
    assert!(
        pages
            .iter()
            .all(|page| page.frames().len() == page.photo_indices.len())
    );
    let placed = pages.iter().flat_map(|page| &page.photo_indices);
    assert!(placed.eq(&selected));
}

#[test]
fn variants_stay_on_the_page_and_mirror_both_ways() {
    for layout in VARIANTS.iter() {
        for frame in &layout.frames {
            assert!(frame.x >= 0.0 && frame.y >= 0.0);
            assert!(frame.width > 0.0 && frame.height > 0.0);
            assert!(frame.x + frame.width <= 100.0 && frame.y + frame.height <= 100.0);
        }
        if let Some(key) = layout.mirror {
            assert_eq!(variant(key).and_then(|v| v.mirror), Some(layout.key));
        }
    }
}
