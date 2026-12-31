use ente_push::SecretKey;

#[flutter_rust_bridge::frb(sync)]
pub fn generate_notification_private_key() -> Vec<u8> {
    SecretKey::generate().as_bytes().to_vec()
}

#[flutter_rust_bridge::frb(sync)]
pub fn get_notification_public_key(private_key: Vec<u8>) -> Result<Vec<u8>, String> {
    let private_key = SecretKey::try_from_slice(&private_key).map_err(|error| error.to_string())?;
    Ok(private_key.public_key().as_bytes().to_vec())
}

#[flutter_rust_bridge::frb(sync)]
pub fn decrypt_notification(ciphertext: Vec<u8>, private_key: Vec<u8>) -> Result<Vec<u8>, String> {
    ente_push::open_photos_payload(&ciphertext, &private_key).map_err(|error| error.to_string())
}
