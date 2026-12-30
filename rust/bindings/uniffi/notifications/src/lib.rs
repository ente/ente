uniffi::setup_scaffolding!("ente_notification_uniffi");

use ente_core::crypto::hpke;

const PHOTOS_PUSH_INFO: &[u8] = b"ente-push";
const SPACE_PUSH_INFO: &[u8] = b"ente-space-push-v1";

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum NotificationError {
    #[error("Invalid notification payload")]
    InvalidPayload,
}

fn decrypt_with_info(
    ciphertext: &[u8],
    private_key: &[u8],
    info: &[u8],
) -> Result<Vec<u8>, NotificationError> {
    if ciphertext.len() <= hpke::OVERHEAD || ciphertext.len() > 4096 {
        return Err(NotificationError::InvalidPayload);
    }
    let private_key = hpke::SecretKey::try_from_slice(private_key)
        .map_err(|_| NotificationError::InvalidPayload)?;
    hpke::open(ciphertext, &private_key, info, &[]).map_err(|_| NotificationError::InvalidPayload)
}

#[uniffi::export]
pub fn decrypt_notification(
    ciphertext: Vec<u8>,
    private_key: Vec<u8>,
) -> Result<Vec<u8>, NotificationError> {
    decrypt_with_info(&ciphertext, &private_key, PHOTOS_PUSH_INFO)
}

#[uniffi::export]
pub fn decrypt_space_notification(
    ciphertext: Vec<u8>,
    private_key: Vec<u8>,
) -> Result<Vec<u8>, NotificationError> {
    decrypt_with_info(&ciphertext, &private_key, SPACE_PUSH_INFO)
}

#[cfg(test)]
mod tests {
    use ente_core::b64;

    use super::*;

    #[test]
    fn opens_go_sealed_space_vector_and_isolates_contexts() {
        let secret_key = hpke::SecretKey::from_bytes(std::array::from_fn(|i| i as u8));
        let go_ciphertext = b64::decode(
            include_str!("../../../../crates/space/tests/data/space_push_go.sealed.b64").trim(),
        )
        .unwrap();

        let opened =
            decrypt_space_notification(go_ciphertext.clone(), secret_key.as_bytes().to_vec())
                .unwrap();
        assert_eq!(opened.len(), 512);
        assert!(opened.starts_with(
            br#"{"v":1,"kind":"comment_reply","actorSpaceId":"space_alice","actorSlug":"alice","postSpaceId":"space_bob","postId":42,"commentId":"c-1"}"#
        ));
        assert!(opened.ends_with(b"   "));

        // Space ciphertext must not open with Photos info, and vice versa.
        assert!(decrypt_notification(go_ciphertext, secret_key.as_bytes().to_vec()).is_err());

        let photos_ciphertext =
            hpke::seal(b"photos", &secret_key.public_key(), PHOTOS_PUSH_INFO, &[]).unwrap();
        assert_eq!(
            decrypt_notification(photos_ciphertext.clone(), secret_key.as_bytes().to_vec())
                .unwrap(),
            b"photos"
        );
        assert!(
            decrypt_space_notification(photos_ciphertext, secret_key.as_bytes().to_vec()).is_err()
        );
    }

    #[test]
    fn rejects_invalid_inputs() {
        let secret_key = hpke::SecretKey::generate();
        let valid = hpke::seal(b"space", &secret_key.public_key(), SPACE_PUSH_INFO, &[]).unwrap();

        assert!(matches!(
            decrypt_space_notification(valid, vec![0u8; 31]),
            Err(NotificationError::InvalidPayload)
        ));
        assert!(matches!(
            decrypt_space_notification(vec![0u8; hpke::OVERHEAD], secret_key.as_bytes().to_vec()),
            Err(NotificationError::InvalidPayload)
        ));
        assert!(matches!(
            decrypt_space_notification(vec![0u8; 4097], secret_key.as_bytes().to_vec()),
            Err(NotificationError::InvalidPayload)
        ));
    }
}
