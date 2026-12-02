mod allocator;
mod bounded;
mod color_management;
#[cfg(all(feature = "core-image", target_vendor = "apple"))]
pub mod core_image;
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

pub use bounded::{BoundedDecodeOptions, BoundedDecodedImage, ImageInput, decode_bounded};
pub use error::{ImageError, ImageResult};
pub use types::{DecodedImage, Dimensions};
