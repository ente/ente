use ente_core::{b64, crypto, http};
use thiserror::Error;

#[derive(Debug, Error)]
pub enum Error {
    #[error(transparent)]
    Http(#[from] http::Error),

    // The host that keeps photos and videos knows nothing of the session or of who may see what, so
    // its answers must not be read like the server's.
    #[error(transparent)]
    AssetHost(http::Error),

    #[error(transparent)]
    Crypto(#[from] crypto::Error),

    #[error("base64 decode error: {0}")]
    Base64Decode(#[from] b64::DecodeError),

    #[error("invalid input: {0}")]
    InvalidInput(String),

    #[error("missing secret key material")]
    MissingSecretKey,

    #[error("missing friend sealed space key")]
    MissingFriendSealedSpaceKey,

    #[error("space limit reached")]
    SpaceLimitReached,

    #[error("space slug already exists")]
    SpaceSlugAlreadyExists,

    #[error("space slug is reserved")]
    SpaceSlugReserved,

    #[error("invalid space slug")]
    InvalidSpaceSlug,

    #[error("space post limit reached")]
    PostLimitReached,

    #[error("space profile not found")]
    ProfileNotFound,

    #[error("space is not shared with the viewer")]
    NotShared,

    #[error("friend needs to open Space first")]
    FriendNotReady,

    #[error("cannot add yourself as a friend")]
    SelfFriendship,

    #[error("space friend request limit reached")]
    FriendRequestLimitReached,

    #[error("space sent friend request limit reached")]
    SentFriendRequestLimitReached,

    #[error("friend request is no longer available")]
    FriendRequestUnavailable,

    #[error("space session is unauthorized")]
    SessionUnauthorized,

    #[error("permission denied")]
    PermissionDenied,
}

impl Error {
    pub fn is_content_error(&self) -> bool {
        matches!(
            self,
            Self::Crypto(_)
                | Self::Base64Decode(_)
                | Self::InvalidInput(_)
                | Self::MissingFriendSealedSpaceKey
                | Self::NotShared
        )
    }
}

pub type Result<T> = std::result::Result<T, Error>;
