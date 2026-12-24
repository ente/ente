mod allocator;
#[cfg(all(feature = "apple-decoder", target_vendor = "apple"))]
pub mod apple_decoder;
mod bounded;
mod color_management;
pub mod decode;
pub mod error;
mod heif;
pub mod image_compression;
mod jpeg;
mod jxl;
mod memory_budget;
mod png;
mod resample;
#[cfg(test)]
mod test_support;
pub mod types;

pub use bounded::{
    BoundedDecodeOptions, BoundedDecodedImage, ImageInput, decode_bounded, decode_bounded_reusing,
};
pub use error::{ImageError, ImageResult};
pub use types::{DecodedImage, Dimensions};
