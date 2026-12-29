use std::ops::RangeInclusive;

use crate::arrange::SpreadSide;
use crate::variants::Margin;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PageContent {
    Blank,
    Other,
    Photo(Option<Margin>),
    Spread(SpreadSide),
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct BookMargins {
    pub checked: Option<Margin>,
    pub inherited: Margin,
}

pub fn book_margins(pages: &[PageContent], fallback: Margin) -> BookMargins {
    let mut margins = pages
        .iter()
        .take(pages.len().saturating_sub(1))
        .skip(1)
        .filter_map(|page| match page {
            PageContent::Photo(margin) => Some(margin.unwrap_or(Margin::Standard)),
            _ => None,
        });
    let first = margins.next().unwrap_or(fallback);
    let checked = margins.all(|margin| margin == first).then_some(first);
    BookMargins {
        checked,
        inherited: checked.unwrap_or(fallback),
    }
}

pub fn page_delete_range(pages: &[PageContent], index: usize) -> RangeInclusive<usize> {
    let left = match pages.get(index) {
        Some(PageContent::Blank) => {
            let left = index - index % 2;
            if pages.get(left..=left + 1) != Some(&[PageContent::Blank, PageContent::Blank]) {
                return index..=index;
            }
            left
        }
        Some(PageContent::Spread(SpreadSide::Left)) => index,
        Some(PageContent::Spread(SpreadSide::Right)) => index.saturating_sub(1),
        _ => return index..=index,
    };
    if left >= 2 && left + 1 < pages.len().saturating_sub(1) {
        left..=left + 1
    } else {
        index..=index
    }
}
