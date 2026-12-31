uniffi::setup_scaffolding!("ente_notification_uniffi");

use ente_push::PushApp;

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum NotificationError {
    #[error("Invalid notification payload")]
    InvalidPayload,
}

#[uniffi::export]
pub fn decrypt_notification(
    ciphertext: Vec<u8>,
    private_key: Vec<u8>,
) -> Result<Vec<u8>, NotificationError> {
    ente_push::open(&ciphertext, &private_key, PushApp::Photos)
        .map_err(|_| NotificationError::InvalidPayload)
}

#[uniffi::export]
pub fn decrypt_space_notification(
    ciphertext: Vec<u8>,
    private_key: Vec<u8>,
) -> Result<Vec<u8>, NotificationError> {
    ente_push::open(&ciphertext, &private_key, PushApp::Space)
        .map_err(|_| NotificationError::InvalidPayload)
}

#[cfg(test)]
mod tests {
    use ente_core::crypto::hpke;

    use super::*;

    #[test]
    fn isolates_photos_and_space_contexts() {
        let pair = ente_push::generate_key();
        let private_key = pair.secret_key.as_bytes().to_vec();
        let photos_ct = hpke::seal(b"photos", &pair.public_key, b"ente-push", &[]).unwrap();
        let space_ct = hpke::seal(b"space", &pair.public_key, b"ente-space-push-v1", &[]).unwrap();

        assert_eq!(
            decrypt_notification(photos_ct.clone(), private_key.clone()).unwrap(),
            b"photos"
        );
        assert_eq!(
            decrypt_space_notification(space_ct.clone(), private_key.clone()).unwrap(),
            b"space"
        );
        assert!(matches!(
            decrypt_space_notification(photos_ct, private_key.clone()),
            Err(NotificationError::InvalidPayload)
        ));
        assert!(matches!(
            decrypt_notification(space_ct, private_key),
            Err(NotificationError::InvalidPayload)
        ));
    }

    #[test]
    fn maps_errors_to_invalid_payload() {
        let pair = ente_push::generate_key();
        assert!(matches!(
            decrypt_space_notification(
                vec![0u8; hpke::OVERHEAD],
                pair.secret_key.as_bytes().to_vec()
            ),
            Err(NotificationError::InvalidPayload)
        ));
    }
}
