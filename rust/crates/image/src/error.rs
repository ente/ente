use thiserror::Error;

pub type ImageResult<T> = Result<T, ImageError>;

#[derive(Debug, Error)]
pub enum ImageError {
    #[error("decode error: {0}")]
    Decode(String),
    #[error("unsupported image format: {0}")]
    Unsupported(String),
    #[error("image too large")]
    TooLarge(#[source] image::ImageError),
    #[error("postprocess error: {0}")]
    Postprocess(String),
}

impl From<image::ImageError> for ImageError {
    fn from(value: image::ImageError) -> Self {
        match &value {
            image::ImageError::Limits(error)
                if matches!(
                    error.kind(),
                    image::error::LimitErrorKind::DimensionError
                        | image::error::LimitErrorKind::InsufficientMemory
                ) =>
            {
                Self::TooLarge(value)
            }
            image::ImageError::Unsupported(error)
                if !matches!(
                    error.kind(),
                    image::error::UnsupportedErrorKind::Format(
                        image::error::ImageFormatHint::Unknown,
                    )
                ) =>
            {
                Self::Unsupported(value.to_string())
            }
            _ => Self::Decode(value.to_string()),
        }
    }
}
