mod error;
#[cfg(feature = "default")]
mod keypair;
mod secret;
#[cfg(feature = "default")]
mod types;

#[cfg(feature = "default")]
pub mod aead;
#[cfg(feature = "default")]
pub mod argon;
#[cfg(feature = "default")]
pub mod blob;
#[cfg(feature = "default")]
pub mod hash;
pub mod hpke;
#[cfg(feature = "default")]
pub mod kdf;
#[cfg(feature = "default")]
pub mod sealed;
#[cfg(feature = "default")]
pub mod secretbox;
#[cfg(feature = "default")]
pub mod stream;

pub use error::{Error, Result};
pub use secret::{SecretString, SecretVec};
#[cfg(feature = "default")]
pub use types::{Header, Key, Nonce, PublicKey, Salt, SecretKey, random_bytes};

pub(crate) fn fill_random(buf: &mut [u8]) {
    #[expect(
        clippy::expect_used,
        reason = "Stop if the OS cannot supply cryptographic randomness"
    )]
    getrandom::fill(buf).expect("failed to generate random bytes");
}
