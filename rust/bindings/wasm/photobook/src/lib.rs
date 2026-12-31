use ente_photobook::{Error as E, PageSize};
use js_sys::Uint8Array;
use serde::Deserialize;
use tsify::Tsify;
use wasm_bindgen::prelude::*;

pub struct Error(E);

impl From<E> for Error {
    fn from(error: E) -> Self {
        Self(error)
    }
}

impl From<Error> for JsValue {
    fn from(Error(error): Error) -> Self {
        let name = match error {
            E::InvalidProfile(_) | E::NotCmykProfile => Some("invalid_profile"),
            E::InvalidPageSize => Some("invalid_page_size"),
            E::InvalidDimensions { .. } => Some("invalid_dimensions"),
            E::NoPages => Some("no_pages"),
            E::TooLarge => Some("too_large"),
            E::Convert(_) | E::Encode(_) => None,
        };
        ente_wasm_lib::js_error(&error, name)
    }
}

#[derive(Deserialize, Tsify)]
#[serde(rename_all = "camelCase")]
pub struct BlackInkShape {
    #[serde(with = "serde_wasm_bindgen::preserve")]
    #[tsify(type = "Uint8Array<ArrayBuffer>")]
    coverage: Uint8Array,
    width: u16,
    height: u16,
    left_mm: f64,
    top_mm: f64,
    pixels_per_mm: f64,
}

impl From<BlackInkShape> for ente_photobook::BlackInkShape {
    fn from(shape: BlackInkShape) -> Self {
        Self {
            coverage: shape.coverage.to_vec(),
            width: shape.width,
            height: shape.height,
            left_mm: shape.left_mm,
            top_mm: shape.top_mm,
            pixels_per_mm: shape.pixels_per_mm,
        }
    }
}

#[derive(Deserialize, Tsify)]
#[serde(transparent)]
pub struct BlackInkShapes(Vec<BlackInkShape>);

#[wasm_bindgen]
pub struct PdfX4Writer(ente_photobook::PdfX4Writer);

#[wasm_bindgen]
impl PdfX4Writer {
    #[wasm_bindgen(constructor)]
    pub fn new(
        output_profile: &[u8],
        output_condition_identifier: &str,
        width_mm: f64,
        height_mm: f64,
        created_at_ms: f64,
    ) -> Result<Self, Error> {
        Ok(Self(ente_photobook::PdfX4Writer::new(
            output_profile,
            output_condition_identifier,
            PageSize {
                width_mm,
                height_mm,
            },
            (created_at_ms / 1000.0).floor() as i64,
        )?))
    }

    #[wasm_bindgen(js_name = addPage)]
    pub fn add_page(
        &mut self,
        srgb_rgba: Vec<u8>,
        width: u16,
        height: u16,
        black_ink: <BlackInkShapes as Tsify>::JsType,
    ) -> Result<Vec<u8>, JsValue> {
        let black_ink = BlackInkShapes::from_js(black_ink)?
            .0
            .into_iter()
            .map(Into::into)
            .collect::<Vec<_>>();
        Ok(self
            .0
            .add_page(srgb_rgba, width, height, &black_ink)
            .map_err(Error)?)
    }

    pub fn finish(self) -> Result<Vec<u8>, Error> {
        Ok(self.0.finish()?)
    }
}
