mod device;
mod envelope;
mod phone;

pub use crate::codes::{Snapshot, format_code};
use device::WatchStatus;
pub use device::{WatchRead, read, storage_failed_status};
pub use envelope::{Enrollment, Receipt, generate_key};
use envelope::{Envelope, Kind};
pub use phone::{Phase, PhoneUpdate, SeenStatus, approve, disable, publish, refresh};

#[derive(thiserror::Error, Debug, PartialEq, Eq)]
pub enum Error {
    #[error("invalid watch data")]
    InvalidData,
    #[error("watch data is too large")]
    PayloadTooLarge,
    #[error("the watch enrollment does not match")]
    WrongEnrollment,
    #[error("the vault changed")]
    StaleVault,
}

impl From<crate::codes::Error> for Error {
    fn from(_: crate::codes::Error) -> Self {
        Self::InvalidData
    }
}

pub type Result<T> = std::result::Result<T, Error>;

#[cfg(test)]
pub(crate) fn entry(id: &str) -> crate::codes::Entry {
    crate::codes::Entry {
        id: id.to_owned(),
        issuer: "Ente".to_owned(),
        account: "a@example.org".to_owned(),
        secret: b"12345678901234567890".to_vec().into(),
        generator: crate::codes::Generator::Totp {
            algorithm: crate::codes::Algorithm::Sha1,
            digits: 8,
            period: 30,
        },
        pinned: false,
        tags: vec![],
    }
}
