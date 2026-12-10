use ente_core::crypto::argon;
use flutter_rust_bridge::frb;

#[frb(non_opaque)]
pub enum CryptoError {
    Other { message: String },
}

impl From<ente_core::crypto::Error> for CryptoError {
    fn from(error: ente_core::crypto::Error) -> Self {
        Self::Other {
            message: ente_core::error::chain(&error),
        }
    }
}

#[frb(non_opaque)]
pub struct DerivedInteractiveKey {
    pub key: Vec<u8>,
    pub salt: Vec<u8>,
    pub mem_limit: u64,
    pub ops_limit: u32,
}

pub fn derive_interactive_key(password: String) -> Result<DerivedInteractiveKey, CryptoError> {
    let derived = argon::derive_interactive_key(&password)?;
    Ok(DerivedInteractiveKey {
        key: derived.key.as_bytes().to_vec(),
        salt: derived.salt.as_bytes().to_vec(),
        mem_limit: derived.params.mem_limit,
        ops_limit: derived.params.ops_limit,
    })
}
