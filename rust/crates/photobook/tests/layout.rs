use ente_photobook::{
    arrange::{ExistingPage, SpreadSide, arrange_book},
    edit::{BookMargins, PageContent, book_margins, page_delete_range},
    format::{H_GAP, MAX_PAGES, MIN_PAGES, SAFE_MARGIN},
    layout::{
        Photo, arrange_interior, capacity, imported_book, ordered_indices, selected_indices,
        spreads,
    },
    variants::{Margin, VARIANTS, variant},
};

const PHOTO: Photo = Photo {
    date_taken_ms: 0,
    file_id: None,
    width: 1200,
    height: 800,
};

#[test]
fn book_margins_follow_single_interior_photo_pages() {
    use Margin::{EdgeToEdge, Narrow, Standard};
    use PageContent::{Blank, Other, Photo, Spread};
    let mut pages = [
        Photo(None),
        Other,
        Spread(SpreadSide::Left),
        Spread(SpreadSide::Right),
        Blank,
        Photo(None),
    ];
    let uniform = |margin| BookMargins {
        checked: Some(margin),
        inherited: margin,
    };
    assert_eq!(book_margins(&pages, Narrow), uniform(Narrow));
    pages[1] = Photo(None);
    assert_eq!(book_margins(&pages, Narrow), uniform(Standard));
    pages[1] = Photo(Some(EdgeToEdge));
    pages[4] = Photo(Some(EdgeToEdge));
    assert_eq!(book_margins(&pages, Narrow), uniform(EdgeToEdge));
    pages[4] = Photo(Some(Standard));
    assert_eq!(
        book_margins(&pages, Narrow),
        BookMargins {
            checked: None,
            inherited: Narrow
        }
    );
}

#[test]
fn deletion_pairs_only_facing_blank_pages_or_a_two_page_photo() {
    use PageContent::{Blank, Other, Spread};
    let pages = [
        Blank,
        Blank,
        Blank,
        Blank,
        Spread(SpreadSide::Left),
        Spread(SpreadSide::Right),
        Blank,
        Other,
        Blank,
        Blank,
    ];
    for i in [0, 1, 6, 7, 8, 9] {
        assert_eq!(page_delete_range(&pages, i), i..=i);
    }
    for left in [2, 4] {
        assert_eq!(page_delete_range(&pages, left), left..=left + 1);
        assert_eq!(page_delete_range(&pages, left + 1), left..=left + 1);
    }
}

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
fn book_plan_keeps_the_cover_text_and_facing_spread_and_reuses_blanks() {
    let mut pages: Vec<_> = (0..30).map(|_| ExistingPage::default()).collect();
    pages[0].photo_indices = vec![Some(0)];
    for (i, side) in [(16, SpreadSide::Left), (17, SpreadSide::Right)] {
        pages[i].photo_indices = vec![Some(4)];
        pages[i].spread = Some(side);
    }
    pages[19].has_text = true;
    let plan = arrange_book(&[PHOTO; 5], &pages, Some(2));
    assert_eq!(plan.pages.len(), MIN_PAGES);
    assert_eq!(plan.unused, 0);
    assert_eq!(plan.pages[1].layout.as_ref().unwrap().photo_indices, [1, 2]);
    assert_eq!(plan.pages[2].layout.as_ref().unwrap().photo_indices, [3]);
    assert_eq!(plan.pages[3].original, Some(3));
    assert!(plan.pages[3].layout.as_ref().unwrap().variant.is_none());
    for (position, original) in [(0, 0), (4, 16), (5, 17), (6, 19), (MIN_PAGES - 1, 29)] {
        assert_eq!(plan.pages[position].original, Some(original));
        assert!(plan.pages[position].layout.is_none());
    }
}

#[test]
fn margins_resize_the_photo_frames_while_preserving_the_gap() {
    let grid = variant("2-big-right").unwrap();
    let frames = grid.frames_with_margin(Margin::Narrow);
    assert_eq!(frames[0].x, SAFE_MARGIN);
    assert!((frames[1].x - frames[0].x - frames[0].width - H_GAP).abs() < 1e-10);
    assert!((frames[1].x + frames[1].width - (100.0 - SAFE_MARGIN)).abs() < 1e-10);
    let restored = frames[1].with_margin(Margin::Narrow, Margin::Standard);
    assert!((restored.width - grid.frames[1].width).abs() < 1e-10);
    assert!((restored.x - grid.frames[1].x).abs() < 1e-10);
    let full = variant("1-moderate")
        .unwrap()
        .frames_with_margin(Margin::EdgeToEdge);
    assert_eq!(
        (full[0].x, full[0].y, full[0].width, full[0].height),
        (0.0, 0.0, 100.0, 100.0)
    );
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
fn arranging_only_uses_available_pages_and_samples_in_date_order() {
    let photos: Vec<_> = (0..600)
        .rev()
        .map(|date_taken_ms| Photo {
            date_taken_ms,
            ..PHOTO
        })
        .collect();
    for fixed in 2..=MAX_PAGES {
        for density in [None, Some(1), Some(2), Some(3), Some(4)] {
            let pages = arrange_interior(&photos, density, fixed);
            assert_eq!(pages.len(), MAX_PAGES - fixed);
            let selected: Vec<_> = pages
                .iter()
                .flat_map(|p| p.photo_indices.iter().copied())
                .collect();
            if let Some(n) = density {
                assert!(pages.iter().all(|p| p.frames().len() == n));
            }
            if !selected.is_empty() {
                assert_eq!(selected[0], photos.len() - 1);
            }
            if selected.len() > 1 {
                assert_eq!(selected.last(), Some(&0));
                assert!(selected.windows(2).all(|pair| pair[0] > pair[1]));
            }
        }
    }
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
