use std::collections::VecDeque;

use crate::format::MIN_PAGES;
use crate::layout::{Page, Photo, arrange_groups, imported_book, ordered_indices};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SpreadSide {
    Left,
    Right,
}

#[derive(Default)]
pub struct ExistingPage {
    pub photo_indices: Vec<Option<usize>>,
    pub has_text: bool,
    pub spread: Option<SpreadSide>,
}

pub struct PlannedPage {
    pub original: Option<usize>,
    pub layout: Option<Page>,
}

impl PlannedPage {
    fn keep(index: usize) -> Self {
        Self {
            original: Some(index),
            layout: None,
        }
    }

    fn fill(original: Option<usize>, layout: Page) -> Self {
        Self {
            original,
            layout: Some(layout),
        }
    }
}

pub struct Arrangement {
    pub pages: Vec<PlannedPage>,
    pub unused: usize,
}

fn photo_groups(
    photos: &[Photo],
    candidates: &[usize],
    per_page: Option<usize>,
    reserved: usize,
    cover_photo: Option<usize>,
) -> Vec<Page> {
    if per_page.is_none()
        && reserved == 2
        && let Some(cover) = cover_photo
    {
        let book = imported_book(photos);
        if book.first().is_some_and(|p| p.photo_indices == [cover]) {
            return book
                .into_iter()
                .skip(1)
                .filter(|p| p.variant.is_some())
                .collect();
        }
    }
    arrange_groups(photos, candidates.to_vec(), per_page, reserved)
        .into_iter()
        .filter(|p| p.variant.is_some())
        .collect()
}

pub fn arrange_book(
    photos: &[Photo],
    pages: &[ExistingPage],
    per_page: Option<usize>,
) -> Arrangement {
    let Some(cover) = pages.first() else {
        return Arrangement {
            pages: Vec::new(),
            unused: photos.len(),
        };
    };
    let back = (pages.len() > 1).then(|| pages.len() - 1);
    let mut available = vec![true; photos.len()];
    let mut editable = Vec::new();
    for (i, page) in pages.iter().enumerate() {
        if i == 0
            || Some(i) == back
            || page.spread.is_some()
            || (page.photo_indices.is_empty() && page.has_text)
        {
            for &index in page.photo_indices.iter().flatten() {
                if let Some(available) = available.get_mut(index) {
                    *available = false;
                }
            }
        } else {
            editable.push(i);
        }
    }
    let candidates: Vec<_> = ordered_indices(photos)
        .into_iter()
        .filter(|&i| available[i])
        .collect();
    let fixed_pages = pages.len() - editable.len() + usize::from(back.is_none());
    let cover_photo = match cover.photo_indices.as_slice() {
        [index] if back.is_none_or(|i| pages[i].photo_indices.is_empty()) => *index,
        _ => None,
    };
    let mut reserved = fixed_pages;
    let groups = loop {
        let groups = photo_groups(photos, &candidates, per_page, reserved, cover_photo);
        let text_only = editable
            .iter()
            .skip(groups.len())
            .filter(|&&i| pages[i].has_text)
            .count();
        if per_page.is_some() || fixed_pages + text_only <= reserved {
            break groups;
        }
        reserved = fixed_pages + text_only;
    };
    let placed: usize = groups.iter().map(|group| group.photo_indices.len()).sum();
    let mut groups = groups.into_iter();
    let mut content = vec![PlannedPage::keep(0)];
    let mut blanks = VecDeque::new();
    let mut editable = editable.into_iter().peekable();
    for (i, page) in pages
        .iter()
        .enumerate()
        .take(back.unwrap_or(pages.len()))
        .skip(1)
    {
        if editable.next_if_eq(&i).is_none() {
            content.push(PlannedPage::keep(i));
        } else if let Some(group) = groups.next() {
            content.push(PlannedPage::fill(Some(i), group));
        } else if page.has_text {
            content.push(PlannedPage::fill(Some(i), Page::default()));
        } else {
            blanks.push_back(i);
        }
    }
    content.extend(groups.map(|group| PlannedPage::fill(None, group)));
    let mut blank = || PlannedPage::fill(blanks.pop_front(), Page::default());
    let mut arranged = Vec::new();
    for page in content {
        if arranged.len() % 2 == 1
            && page
                .original
                .is_some_and(|i| pages[i].spread == Some(SpreadSide::Left))
        {
            arranged.push(blank());
        }
        arranged.push(page);
    }
    let required = MIN_PAGES.max(arranged.len() + 1).next_multiple_of(2);
    arranged.resize_with(required - 1, blank);
    arranged.push(PlannedPage {
        original: back,
        layout: None,
    });
    Arrangement {
        pages: arranged,
        unused: candidates.len() - placed,
    }
}
