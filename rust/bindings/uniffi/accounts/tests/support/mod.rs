use accounts::{AccountItem, AccountReader, AccountStorage, RustLoginStore, StorageError};
use std::collections::HashMap;
use std::sync::{Arc, Mutex};

#[derive(Default)]
pub struct Memory {
    pub items: Mutex<HashMap<AccountItem, Vec<u8>>>,
    pub locked: Mutex<bool>,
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
    fn read(&self, item: AccountItem) -> Result<Option<Vec<u8>>, StorageError> {
        if *self.locked.lock().unwrap() {
            return Err(StorageError::Locked);
        }
        Ok(self.items.lock().unwrap().get(&item).cloned())
    }
    fn write(&self, item: AccountItem, bytes: Vec<u8>) -> Result<(), StorageError> {
        if *self.fail_commit.lock().unwrap() {
            return Err(StorageError::Failed);
        }
        self.items.lock().unwrap().insert(item, bytes);
        Ok(())
    }
    fn remove(&self, item: AccountItem) -> Result<(), StorageError> {
        self.items.lock().unwrap().remove(&item);
        Ok(())
    }
}
