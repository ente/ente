use std::sync::Arc;

use ente_core::Session as InnerSession;
use flutter_rust_bridge::frb;

#[frb(opaque)]
#[derive(Clone)]
pub struct Session(pub(super) Arc<InnerSession>);

impl AsRef<InnerSession> for Session {
    fn as_ref(&self) -> &InnerSession {
        &self.0
    }
}

#[frb(non_opaque)]
pub enum SessionError {
    Other { message: String },
}

impl<E: std::error::Error> From<E> for SessionError {
    fn from(error: E) -> Self {
        Self::Other {
            message: ente_core::error::chain(&error),
        }
    }
}
