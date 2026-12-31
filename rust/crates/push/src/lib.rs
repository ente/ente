pub mod space;

pub use ente_core::crypto::hpke::SecretKey;
use ente_core::crypto::{Error, Result, hpke};

const MAX_CIPHERTEXT_BYTES: usize = 4096;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PushApp {
    Photos,
    Space,
}

impl PushApp {
    fn info(self) -> &'static [u8] {
        match self {
            Self::Photos => b"ente-push",
            Self::Space => b"ente-space-push-v1",
        }
    }
}

#[derive(Debug, PartialEq, Eq)]
pub struct PushKeyPair {
    pub secret_key: SecretKey,
    pub public_key: hpke::PublicKey,
}

pub fn generate_key() -> PushKeyPair {
    let secret_key = SecretKey::generate();
    let public_key = secret_key.public_key();
    PushKeyPair {
        secret_key,
        public_key,
    }
}

pub fn open(ciphertext: &[u8], private_key: &[u8], app: PushApp) -> Result<Vec<u8>> {
    if ciphertext.len() <= hpke::OVERHEAD {
        return Err(Error::CiphertextTooShort {
            minimum: hpke::OVERHEAD + 1,
            actual: ciphertext.len(),
        });
    }
    if ciphertext.len() > MAX_CIPHERTEXT_BYTES {
        return Err(Error::DecryptionFailed);
    }
    open_payload(ciphertext, private_key, app)
}

// Photos Flutter opens raw payloads without the notification extensions' size limits.
pub fn open_photos_payload(ciphertext: &[u8], private_key: &[u8]) -> Result<Vec<u8>> {
    open_payload(ciphertext, private_key, PushApp::Photos)
}

fn open_payload(ciphertext: &[u8], private_key: &[u8], app: PushApp) -> Result<Vec<u8>> {
    let secret_key = SecretKey::try_from_slice(private_key)?;
    hpke::open(ciphertext, &secret_key, app.info(), &[])
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn generates_keys_and_isolates_app_contexts() {
        let pair = generate_key();
        let private_key = pair.secret_key.as_bytes();
        assert_eq!(private_key.len(), SecretKey::BYTES);
        assert_eq!(pair.public_key.as_bytes().len(), hpke::PublicKey::BYTES);

        let debug = format!("{pair:?}");
        assert!(debug.contains("SecretKey([REDACTED])"));
        assert!(!debug.contains(&format!("{private_key:?}")));

        let photos_ct = hpke::seal(b"photos", &pair.public_key, b"ente-push", &[]).unwrap();
        let space_ct = hpke::seal(b"space", &pair.public_key, b"ente-space-push-v1", &[]).unwrap();

        assert_eq!(
            open(&photos_ct, private_key, PushApp::Photos).unwrap(),
            b"photos"
        );
        assert_eq!(
            open(&space_ct, private_key, PushApp::Space).unwrap(),
            b"space"
        );
        assert!(open(&photos_ct, private_key, PushApp::Space).is_err());
        assert!(open(&space_ct, private_key, PushApp::Photos).is_err());
    }

    #[test]
    fn rejects_invalid_lengths_and_keys() {
        let pair = generate_key();
        let private_key = pair.secret_key.as_bytes();
        let valid = hpke::seal(b"space", &pair.public_key, b"ente-space-push-v1", &[]).unwrap();

        assert!(matches!(
            open(&[0u8; hpke::OVERHEAD], private_key, PushApp::Space),
            Err(Error::CiphertextTooShort { .. })
        ));
        assert!(matches!(
            open(
                &[0u8; MAX_CIPHERTEXT_BYTES + 1],
                private_key,
                PushApp::Space
            ),
            Err(Error::DecryptionFailed)
        ));
        assert!(open(&valid, &[0u8; 31], PushApp::Space).is_err());
        assert!(open(&valid, generate_key().secret_key.as_bytes(), PushApp::Space).is_err());
    }
}
