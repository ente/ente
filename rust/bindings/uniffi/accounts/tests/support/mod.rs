use accounts::{AccountReader, AccountStorage, RustLoginStore, StorageError};
use std::sync::{Arc, Mutex};

#[derive(Default)]
pub struct Memory {
    pub vault: Mutex<Option<Vec<u8>>>,
    pub key: Mutex<Option<Vec<u8>>>,
    pub locked: Mutex<bool>,
    pub discard_key: Mutex<bool>,
    pub fail_commit: Mutex<bool>,
}

impl Memory {
    pub fn open(self: &Arc<Self>) -> Arc<RustLoginStore> {
        RustLoginStore::new(
            "io.ente.photos".into(),
            "test".into(),
            "ente-cli://passkey".into(),
            self.clone(),
        )
    }

    pub fn reader(self: &Arc<Self>) -> Arc<AccountReader> {
        AccountReader::new("io.ente.photos".into(), "test".into(), self.clone())
    }
}

impl AccountStorage for Memory {
    fn read_vault(&self) -> Result<Option<Vec<u8>>, StorageError> {
        if *self.locked.lock().unwrap() {
            return Err(StorageError::Locked);
        }
        Ok(self.vault.lock().unwrap().clone())
    }
    fn write_vault(&self, bytes: Vec<u8>) -> Result<(), StorageError> {
        if *self.fail_commit.lock().unwrap() {
            return Err(StorageError::Failed);
        }
        *self.vault.lock().unwrap() = Some(bytes);
        Ok(())
    }
    fn read_key(&self) -> Result<Option<Vec<u8>>, StorageError> {
        Ok(self.key.lock().unwrap().clone())
    }
    fn write_key(&self, bytes: Vec<u8>) -> Result<(), StorageError> {
        if !*self.discard_key.lock().unwrap() {
            *self.key.lock().unwrap() = Some(bytes);
        }
        Ok(())
    }
}
