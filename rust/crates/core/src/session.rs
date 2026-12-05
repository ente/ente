use std::sync::OnceLock;

use crate::{
    crypto::{Key, SecretKey, hpke},
    http::{Api, ApiConfig, Error, Http},
};

pub struct Session {
    pub api: Api,
    pub user_id: i64,
    pub master_key: Key,
    pub recovery_key: Key,
    pub secret_key: SecretKey,
    pq_secret_key: OnceLock<Option<hpke::SecretKey>>,
}

impl Session {
    pub fn new(
        config: ApiConfig,
        user_id: i64,
        master_key: Key,
        recovery_key: Key,
        secret_key: SecretKey,
    ) -> Result<Self, Error> {
        Ok(Self {
            api: Api::new(Http::new()?, config),
            user_id,
            master_key,
            recovery_key,
            secret_key,
            pq_secret_key: OnceLock::new(),
        })
    }

    pub fn pq_secret_key(&self) -> Option<&hpke::SecretKey> {
        self.pq_secret_key.get()?.as_ref()
    }

    pub fn pq_is_settled(&self) -> bool {
        self.pq_secret_key.get().is_some()
    }

    pub fn set_pq_secret_key(&self, pq_secret_key: Option<hpke::SecretKey>) {
        let _ = self.pq_secret_key.set(pq_secret_key);
    }
}
