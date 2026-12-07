use serde::{Deserialize, Serialize};

use super::{Enrollment, Envelope, Error, Kind, Receipt, Result, Snapshot};

const MAX_STATUS_BYTES: usize = 4096;
const VERSION: u32 = 2;

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct WatchStatus {
    version: u32,
    pub enrollment: Option<Enrollment>,
    pub receipt: Option<Receipt>,
    #[serde(default)]
    pub storage_error: bool,
}

impl WatchStatus {
    pub(crate) fn decode(data: &[u8]) -> Result<Self> {
        if data.len() > MAX_STATUS_BYTES {
            return Err(Error::PayloadTooLarge);
        }
        let status: Self = serde_json::from_slice(data).map_err(|_| Error::InvalidData)?;
        if status.version != VERSION {
            return Err(Error::InvalidData);
        }
        if let Some(enrollment) = &status.enrollment {
            enrollment.validate()?;
        }
        if let Some(receipt) = &status.receipt {
            receipt.validate()?;
            if status
                .enrollment
                .as_ref()
                .is_some_and(|enrollment| enrollment.id() != receipt.enrollment)
            {
                return Err(Error::WrongEnrollment);
            }
        }
        Ok(status)
    }
}

pub fn storage_failed_status() -> Vec<u8> {
    br#"{"version":2,"storageError":true}"#.to_vec()
}

#[derive(Debug, Default, PartialEq, Eq)]
pub struct WatchRead {
    pub enrollment: Option<Enrollment>,
    pub snapshot: Snapshot,
    pub receipt: Option<Receipt>,
    pub store: Option<Vec<u8>>,
    pub remove_envelope: bool,
    pub remove_key: bool,
    pub invalid_incoming: bool,
}

impl WatchRead {
    pub fn status(&self) -> Result<Vec<u8>> {
        serde_json::to_vec(&WatchStatus {
            version: VERSION,
            enrollment: self.enrollment.clone(),
            receipt: self.receipt.clone(),
            storage_error: false,
        })
        .map_err(|_| Error::InvalidData)
    }
}

pub fn read(key: Option<&[u8]>, stored: Option<&[u8]>, incoming: &[&[u8]]) -> Result<WatchRead> {
    let mut read = current(key, stored)?;
    for data in incoming {
        match next(key.filter(|_| !read.remove_key), &read, data) {
            Ok(Some(next)) => {
                read = WatchRead {
                    store: Some(data.to_vec()),
                    invalid_incoming: read.invalid_incoming,
                    ..next
                }
            }
            Ok(None) | Err(Error::WrongEnrollment) => {}
            Err(_) => read.invalid_incoming = true,
        }
    }
    Ok(read)
}

fn current(key: Option<&[u8]>, stored: Option<&[u8]>) -> Result<WatchRead> {
    let envelope = stored.and_then(|data| Envelope::decode(data.to_vec()).ok());
    let Some(key) = key else {
        if let Some(envelope) = envelope.filter(|envelope| envelope.kind() == Kind::Retire) {
            return Ok(WatchRead {
                receipt: Some(Receipt::applied(&envelope)),
                ..WatchRead::default()
            });
        }
        return Ok(WatchRead {
            remove_envelope: stored.is_some(),
            ..WatchRead::default()
        });
    };
    let Ok(enrollment) = Enrollment::for_secret(key) else {
        return Ok(WatchRead {
            remove_envelope: stored.is_some(),
            remove_key: true,
            ..WatchRead::default()
        });
    };
    match envelope {
        Some(envelope) => opened(key, &envelope),
        None => Ok(WatchRead {
            enrollment: Some(enrollment),
            remove_envelope: stored.is_some(),
            ..WatchRead::default()
        }),
    }
}

fn next(key: Option<&[u8]>, current: &WatchRead, data: &[u8]) -> Result<Option<WatchRead>> {
    let envelope = Envelope::decode(data.to_vec())?;
    let Some(key) = key else {
        return if current.receipt == Some(Receipt::applied(&envelope)) {
            Ok(None)
        } else {
            Err(Error::WrongEnrollment)
        };
    };
    let next = opened(key, &envelope)?;
    match &current.receipt {
        Some(receipt) if !receipt.needs_replacement(&envelope)? => Ok(None),
        _ => Ok(Some(next)),
    }
}

fn opened(key: &[u8], envelope: &Envelope) -> Result<WatchRead> {
    let snapshot = envelope.open(key)?;
    let retired = envelope.kind() == Kind::Retire;
    Ok(WatchRead {
        enrollment: (!retired)
            .then(|| Enrollment::for_secret(key))
            .transpose()?,
        snapshot,
        receipt: Some(Receipt::applied(envelope)),
        remove_key: retired,
        ..WatchRead::default()
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::watch::{entry, generate_key};

    #[test]
    fn stores_newer_envelopes_only() {
        let (key, enrollment) = generate_key();
        let snapshot = Snapshot {
            entries: vec![entry("1")],
        };
        let first = Envelope::seal(&snapshot, &enrollment, 1, Kind::Snapshot).unwrap();
        let second = Envelope::seal(&snapshot, &enrollment, 2, Kind::Snapshot).unwrap();
        let other = Envelope::seal(&snapshot, &generate_key().1, 3, Kind::Snapshot).unwrap();

        let state = read(Some(&key), None, &[first.data(), other.data()]).unwrap();
        assert_eq!(state.store.as_deref(), Some(first.data()));
        assert!(!state.invalid_incoming && state.snapshot == snapshot);
        let state = read(
            Some(&key),
            Some(first.data()),
            &[second.data(), first.data()],
        )
        .unwrap();
        assert_eq!(state.store.as_deref(), Some(second.data()));
        let state = read(Some(&key), Some(second.data()), &[first.data()]).unwrap();
        assert_eq!(state.store, None);
        assert!(read(Some(&key), None, &[b"junk"]).unwrap().invalid_incoming);
    }

    #[test]
    fn retire_drops_the_key_and_keeps_a_receipt() {
        let (key, enrollment) = generate_key();
        let retire = Envelope::seal(&Snapshot::default(), &enrollment, 4, Kind::Retire).unwrap();

        let state = read(Some(&key), None, &[retire.data()]).unwrap();
        assert!(state.remove_key && state.enrollment.is_none());
        assert_eq!(state.store.as_deref(), Some(retire.data()));

        let state = read(None, Some(retire.data()), &[retire.data()]).unwrap();
        assert_eq!(state.receipt, Some(Receipt::applied(&retire)));
        assert!(state.store.is_none() && !state.invalid_incoming);
    }

    #[test]
    fn clears_items_it_cannot_use() {
        let (key, _) = generate_key();
        let v1_envelope = br#"{"header":"eyJ2ZXJzaW9uIjoxfQ==","ciphertext":"AA=="}"#;
        let state = read(Some(&key), Some(v1_envelope), &[]).unwrap();
        assert!(state.remove_envelope && !state.remove_key && state.enrollment.is_some());

        let state = read(Some(b"{\"suite\":\"p256\"}"), None, &[]).unwrap();
        assert!(state.remove_key && state.enrollment.is_none());
    }

    #[test]
    fn status_round_trips_and_checks_consistency() {
        let (key, enrollment) = generate_key();
        let envelope =
            Envelope::seal(&Snapshot::default(), &enrollment, 1, Kind::Snapshot).unwrap();
        let state = read(Some(&key), Some(envelope.data()), &[]).unwrap();
        let status = WatchStatus::decode(&state.status().unwrap()).unwrap();
        assert_eq!(status.enrollment, Some(enrollment));
        assert_eq!(status.receipt, Some(Receipt::applied(&envelope)));

        let mut mismatched = status;
        mismatched.enrollment = Some(generate_key().1);
        assert_eq!(
            WatchStatus::decode(&serde_json::to_vec(&mismatched).unwrap()),
            Err(Error::WrongEnrollment)
        );
        assert!(
            WatchStatus::decode(&storage_failed_status())
                .unwrap()
                .storage_error
        );
    }
}
