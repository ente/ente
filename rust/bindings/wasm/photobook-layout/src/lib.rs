use ente_photobook::{album, arrange, edit, format, layout, variants};
use serde::{Deserialize, Serialize};
use tsify::Tsify;
use wasm_bindgen::prelude::*;

#[derive(Deserialize, Serialize, Tsify)]
#[serde(rename_all = "camelCase")]
pub struct LayoutPhoto {
    date_taken: f64,
    #[tsify(optional)]
    ente_file_id: Option<f64>,
    width: f64,
    height: f64,
}

impl From<layout::Photo> for LayoutPhoto {
    fn from(photo: layout::Photo) -> Self {
        Self {
            date_taken: photo.date_taken_ms as f64,
            ente_file_id: photo.file_id.map(|id| id as f64),
            width: photo.width.into(),
            height: photo.height.into(),
        }
    }
}

#[derive(Serialize, Tsify)]
#[serde(tag = "kind", content = "layout", rename_all = "kebab-case")]
pub enum AlbumEntry {
    Image(LayoutPhoto),
    LivePhoto(LayoutPhoto),
    UnsupportedImage,
    Ignored,
}

#[wasm_bindgen(js_name=albumEntry)]
pub fn album_entry(
    id: f64,
    file_type: i32,
    name: &str,
    created_at_micros: f64,
    width: Option<u32>,
    height: Option<u32>,
) -> Result<<AlbumEntry as Tsify>::JsType, JsValue> {
    let file = album::AlbumFile {
        id: id as i64,
        file_type,
        name,
        created_at_micros: created_at_micros as i64,
        width,
        height,
    };
    Ok(match file.entry() {
        album::AlbumEntry::Image(photo) => AlbumEntry::Image(photo.into()),
        album::AlbumEntry::LivePhoto(photo) => AlbumEntry::LivePhoto(photo.into()),
        album::AlbumEntry::UnsupportedImage => AlbumEntry::UnsupportedImage,
        album::AlbumEntry::Ignored => AlbumEntry::Ignored,
    }
    .into_js()?)
}

#[derive(Deserialize, Tsify)]
#[serde(transparent)]
pub struct Photos(Vec<LayoutPhoto>);

fn photos(input: <Photos as Tsify>::JsType) -> Result<Vec<layout::Photo>, JsValue> {
    Ok(Photos::from_js(input)?
        .0
        .into_iter()
        .map(|p| layout::Photo {
            date_taken_ms: p.date_taken as i64,
            file_id: p.ente_file_id.map(|n| n as i64),
            width: p.width as u32,
            height: p.height as u32,
        })
        .collect())
}

#[derive(Deserialize, Serialize, Tsify)]
pub struct Frame {
    x: f64,
    y: f64,
    width: f64,
    height: f64,
}

impl From<Frame> for variants::Frame {
    fn from(f: Frame) -> Self {
        Self {
            x: f.x,
            y: f.y,
            width: f.width,
            height: f.height,
        }
    }
}

impl From<&variants::Frame> for Frame {
    fn from(f: &variants::Frame) -> Self {
        Self {
            x: f.x,
            y: f.y,
            width: f.width,
            height: f.height,
        }
    }
}

#[derive(Deserialize, Serialize, Tsify)]
#[serde(transparent)]
pub struct Frames(Vec<Frame>);

#[derive(Deserialize, Serialize, Tsify)]
#[serde(rename_all = "kebab-case")]
pub enum PageMargin {
    Standard,
    Narrow,
    EdgeToEdge,
}

impl From<variants::Margin> for PageMargin {
    fn from(margin: variants::Margin) -> Self {
        match margin {
            variants::Margin::Standard => Self::Standard,
            variants::Margin::Narrow => Self::Narrow,
            variants::Margin::EdgeToEdge => Self::EdgeToEdge,
        }
    }
}

impl From<PageMargin> for variants::Margin {
    fn from(margin: PageMargin) -> Self {
        match margin {
            PageMargin::Standard => Self::Standard,
            PageMargin::Narrow => Self::Narrow,
            PageMargin::EdgeToEdge => Self::EdgeToEdge,
        }
    }
}

#[wasm_bindgen(js_name=resizeFrames)]
pub fn resize_frames(
    input: <Frames as Tsify>::JsType,
    from: <PageMargin as Tsify>::JsType,
    to: <PageMargin as Tsify>::JsType,
) -> Result<<Frames as Tsify>::JsType, JsValue> {
    let from = PageMargin::from_js(from)?.into();
    let to = PageMargin::from_js(to)?.into();
    Ok(Frames(
        Frames::from_js(input)?
            .0
            .into_iter()
            .map(|frame| Frame::from(&variants::Frame::from(frame).with_margin(from, to)))
            .collect(),
    )
    .into_js()?)
}

#[wasm_bindgen(js_name=variantFrames)]
pub fn variant_frames(
    key: &str,
    margin: <PageMargin as Tsify>::JsType,
) -> Result<<Frames as Tsify>::JsType, JsValue> {
    let margin = PageMargin::from_js(margin)?.into();
    let frames = variants::variant(key)
        .map(|v| v.frames_with_margin(margin))
        .unwrap_or_default();
    Ok(Frames(frames.iter().map(Frame::from).collect()).into_js()?)
}

#[derive(Serialize, Tsify)]
#[serde(rename_all = "camelCase")]
pub struct Variant {
    key: &'static str,
    mirror: Option<&'static str>,
    mirrored: bool,
    cover_only: bool,
    frames: Vec<Frame>,
}

#[derive(Serialize, Tsify)]
#[serde(rename_all = "camelCase")]
pub struct BookFormat {
    size_mm: f64,
    margin: f64,
    safe_margin: f64,
    cover_inset: f64,
    h_gap: f64,
    v_gap: f64,
    min_pages: usize,
    max_pages: usize,
    layflat_price: u32,
    softcover_price: u32,
    variants: Vec<Variant>,
    image_formats: Vec<(&'static str, &'static str)>,
}

#[wasm_bindgen(js_name=bookFormat)]
pub fn book_format() -> Result<<BookFormat as Tsify>::JsType, JsValue> {
    Ok(BookFormat {
        size_mm: format::SIZE_MM,
        margin: format::MARGIN,
        safe_margin: format::SAFE_MARGIN,
        cover_inset: format::COVER_INSET,
        h_gap: format::H_GAP,
        v_gap: format::V_GAP,
        min_pages: format::MIN_PAGES,
        max_pages: format::MAX_PAGES,
        layflat_price: format::LAYFLAT_PRICE,
        softcover_price: format::SOFTCOVER_PRICE,
        variants: variants::VARIANTS
            .iter()
            .map(|v| Variant {
                key: v.key,
                mirror: v.mirror,
                mirrored: v.mirrored,
                cover_only: v.cover_only,
                frames: v.frames.iter().map(Frame::from).collect(),
            })
            .collect(),
        image_formats: format::IMAGE_FORMATS.to_vec(),
    }
    .into_js()?)
}

#[wasm_bindgen(js_name=currencyForCountry)]
pub fn currency(country: &str) -> String {
    format::currency(country).to_owned()
}

#[wasm_bindgen(js_name=imageMimeType)]
pub fn image_mime_type(name: &str) -> Option<String> {
    format::image_mime_type(name).map(str::to_owned)
}

#[wasm_bindgen(js_name=isSupportedImage)]
pub fn is_supported_image(name: &str, mime: &str) -> bool {
    format::supports_image(name, mime)
}

#[wasm_bindgen(js_name=defaultVariantKeyForCount)]
pub fn default_variant_key_for_count(count: usize) -> String {
    layout::default_variant(count).to_owned()
}

#[wasm_bindgen(js_name=chooseBestVariantKey)]
pub fn choose_best_variant_key(input: <Photos as Tsify>::JsType) -> Result<String, JsValue> {
    Ok(layout::best_variant(&photos(input)?).to_owned())
}

#[wasm_bindgen(js_name=getMaxAutoLayoutPhotos)]
pub fn get_max_auto_layout_photos(max_pages: usize) -> usize {
    layout::capacity(max_pages)
}

#[wasm_bindgen(js_name=orderedIndices)]
pub fn ordered_indices(input: <Photos as Tsify>::JsType) -> Result<Vec<u32>, JsValue> {
    Ok(layout::ordered_indices(&photos(input)?)
        .into_iter()
        .map(|i| i as u32)
        .collect())
}

#[wasm_bindgen(js_name=selectedIndices)]
pub fn selected_indices(input: <Photos as Tsify>::JsType) -> Result<Vec<u32>, JsValue> {
    Ok(layout::selected_indices(&photos(input)?)
        .into_iter()
        .map(|i| i as u32)
        .collect())
}

#[derive(Serialize, Tsify)]
#[serde(rename_all = "camelCase")]
pub struct LayoutPage {
    variant: Option<&'static str>,
    photo_indices: Vec<usize>,
}

#[derive(Serialize, Tsify)]
#[serde(transparent)]
pub struct Pages(Vec<LayoutPage>);

impl From<layout::Page> for LayoutPage {
    fn from(page: layout::Page) -> Self {
        Self {
            variant: page.variant,
            photo_indices: page.photo_indices,
        }
    }
}

impl From<Vec<layout::Page>> for Pages {
    fn from(pages: Vec<layout::Page>) -> Self {
        Self(pages.into_iter().map(LayoutPage::from).collect())
    }
}

#[derive(Deserialize, Tsify)]
#[serde(rename_all = "lowercase")]
pub enum SpreadSide {
    Left,
    Right,
}

impl From<SpreadSide> for arrange::SpreadSide {
    fn from(side: SpreadSide) -> Self {
        match side {
            SpreadSide::Left => Self::Left,
            SpreadSide::Right => Self::Right,
        }
    }
}

#[derive(Deserialize, Tsify)]
#[serde(rename_all = "camelCase")]
pub enum PageContent {
    Blank,
    Other,
    Photo(Option<PageMargin>),
    Spread(SpreadSide),
}

#[derive(Deserialize, Tsify)]
#[serde(transparent)]
pub struct PageContents(Vec<PageContent>);

fn page_contents(
    input: <PageContents as Tsify>::JsType,
) -> Result<Vec<edit::PageContent>, JsValue> {
    Ok(PageContents::from_js(input)?
        .0
        .into_iter()
        .map(|page| match page {
            PageContent::Blank => edit::PageContent::Blank,
            PageContent::Other => edit::PageContent::Other,
            PageContent::Photo(margin) => edit::PageContent::Photo(margin.map(Into::into)),
            PageContent::Spread(side) => edit::PageContent::Spread(side.into()),
        })
        .collect())
}

#[derive(Serialize, Tsify)]
pub struct BookMargins {
    checked: Option<PageMargin>,
    inherited: PageMargin,
}

#[wasm_bindgen(js_name=bookMargins)]
pub fn book_margins(
    input: <PageContents as Tsify>::JsType,
    fallback: <PageMargin as Tsify>::JsType,
) -> Result<<BookMargins as Tsify>::JsType, JsValue> {
    let margins = edit::book_margins(
        &page_contents(input)?,
        PageMargin::from_js(fallback)?.into(),
    );
    Ok(BookMargins {
        checked: margins.checked.map(Into::into),
        inherited: margins.inherited.into(),
    }
    .into_js()?)
}

#[derive(Serialize, Tsify)]
pub struct PageRange {
    start: usize,
    end: usize,
}

#[wasm_bindgen(js_name=pageDeleteRange)]
pub fn page_delete_range(
    input: <PageContents as Tsify>::JsType,
    index: usize,
) -> Result<<PageRange as Tsify>::JsType, JsValue> {
    let (start, end) = edit::page_delete_range(&page_contents(input)?, index).into_inner();
    Ok(PageRange { start, end }.into_js()?)
}

#[derive(Deserialize, Tsify)]
#[serde(rename_all = "camelCase")]
pub struct ExistingPage {
    photo_indices: Vec<Option<usize>>,
    has_text: bool,
    spread: Option<SpreadSide>,
}

#[derive(Deserialize, Tsify)]
#[serde(transparent)]
pub struct ExistingPages(Vec<ExistingPage>);

#[derive(Serialize, Tsify)]
pub struct PlannedPage {
    original: Option<usize>,
    layout: Option<LayoutPage>,
}

#[derive(Serialize, Tsify)]
pub struct Arrangement {
    pages: Vec<PlannedPage>,
    unused: usize,
}

#[wasm_bindgen(js_name=arrangeBook)]
pub fn arrange_book(
    input: <Photos as Tsify>::JsType,
    pages: <ExistingPages as Tsify>::JsType,
    per_page: Option<usize>,
) -> Result<<Arrangement as Tsify>::JsType, JsValue> {
    let pages: Vec<_> = ExistingPages::from_js(pages)?
        .0
        .into_iter()
        .map(|p| arrange::ExistingPage {
            photo_indices: p.photo_indices,
            has_text: p.has_text,
            spread: p.spread.map(Into::into),
        })
        .collect();
    let plan = arrange::arrange_book(&photos(input)?, &pages, per_page);
    Ok(Arrangement {
        pages: plan
            .pages
            .into_iter()
            .map(|page| PlannedPage {
                original: page.original,
                layout: page.layout.map(LayoutPage::from),
            })
            .collect(),
        unused: plan.unused,
    }
    .into_js()?)
}

#[wasm_bindgen(js_name=arrangeInterior)]
pub fn arrange_interior(
    input: <Photos as Tsify>::JsType,
    per_page: Option<usize>,
    fixed_pages: usize,
) -> Result<<Pages as Tsify>::JsType, JsValue> {
    Ok(Pages::from(layout::arrange_interior(
        &photos(input)?,
        per_page,
        fixed_pages,
    ))
    .into_js()?)
}

#[wasm_bindgen(js_name=layoutPages)]
pub fn layout_pages(
    input: <Photos as Tsify>::JsType,
    for_import: bool,
) -> Result<<Pages as Tsify>::JsType, JsValue> {
    let photos = photos(input)?;
    let pages = if for_import {
        layout::imported_book(&photos)
    } else {
        layout::auto_layout(&photos)
    };
    Ok(Pages::from(pages).into_js()?)
}

#[derive(Serialize, Tsify)]
#[serde(untagged)]
pub enum PageSide {
    Page(usize),
    Blank(&'static str),
    Outside,
}

impl From<layout::Side> for PageSide {
    fn from(side: layout::Side) -> Self {
        match side {
            layout::Side::Outside => Self::Outside,
            layout::Side::Blank => Self::Blank("printer-blank"),
            layout::Side::Page(i) => Self::Page(i),
        }
    }
}

#[derive(Serialize, Tsify)]
pub struct Spread {
    left: PageSide,
    right: PageSide,
}

#[derive(Serialize, Tsify)]
#[serde(transparent)]
pub struct Spreads(Vec<Spread>);

#[wasm_bindgen]
pub fn spreads(count: usize) -> Result<<Spreads as Tsify>::JsType, JsValue> {
    Ok(Spreads(
        layout::spreads(count)
            .into_iter()
            .map(|s| Spread {
                left: s.left.into(),
                right: s.right.into(),
            })
            .collect(),
    )
    .into_js()?)
}

#[derive(Serialize, Tsify)]
#[serde(rename_all = "camelCase")]
#[tsify(missing_as_null)]
pub struct FlipPage {
    page_index: Option<usize>,
    spread_index: usize,
}

#[derive(Serialize, Tsify)]
#[serde(transparent)]
#[tsify(missing_as_null)]
pub struct FlipPages(Vec<FlipPage>);

#[wasm_bindgen(js_name=flipPages)]
pub fn flip_pages(count: usize) -> Result<<FlipPages as Tsify>::JsType, JsValue> {
    Ok(FlipPages(
        layout::flip_pages(count)
            .map(|page| FlipPage {
                page_index: page.page_index,
                spread_index: page.spread_index,
            })
            .collect(),
    )
    .into_js()?)
}
