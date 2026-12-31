uniffi::setup_scaffolding!("space_notifications");

#[path = "../../src/push.rs"]
mod push;
pub use push::*;

#[uniffi::export]
pub fn decrypt_space_notification(ciphertext: Vec<u8>, private_key: Vec<u8>) -> Option<PushEvent> {
    ente_push::space::decrypt(&ciphertext, &private_key)
}
