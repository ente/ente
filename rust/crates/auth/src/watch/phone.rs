use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use zeroize::Zeroizing;

use super::{Enrollment, Envelope, Error, Kind, Receipt, Result, Snapshot, WatchStatus};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Phase {
    Setup,
    Approval,
    Pending,
    Synced,
    Retiring,
    Disabled,
    Failed,
    Replacement,
    Ambiguous,
}

#[derive(Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct Record {
    enrollment: Enrollment,
    epoch: String,
    #[serde(with = "envelope_bytes")]
    envelope: Envelope,
    #[serde(with = "crate::codes::base64_bytes")]
    desired_digest: Vec<u8>,
    receipt: Option<Receipt>,
}

impl Record {
    fn sealed(
        enrollment: Enrollment,
        epoch: &str,
        snapshot: &Snapshot,
        revision: u64,
        kind: Kind,
        receipt: Option<Receipt>,
    ) -> Result<Self> {
        Ok(Self {
            envelope: Envelope::seal(snapshot, &enrollment, revision, kind)?,
            enrollment,
            epoch: epoch.to_owned(),
            desired_digest: digest(snapshot)?,
            receipt,
        })
    }

    fn delivered(&self) -> bool {
        self.receipt.as_ref() == Some(&Receipt::applied(&self.envelope))
    }

    fn overtaken(&self) -> bool {
        !self.delivered()
            && self
                .receipt
                .as_ref()
                .is_some_and(|receipt| receipt.revision >= self.envelope.revision())
    }

    fn latest_revision(&self) -> u64 {
        self.envelope
            .revision()
            .max(self.receipt.as_ref().map_or(0, |receipt| receipt.revision))
    }

    fn emptied(&self, epoch: &str, kind: Kind) -> Result<Self> {
        Self::sealed(
            self.enrollment.clone(),
            epoch,
            &Snapshot::default(),
            next(self.latest_revision())?,
            kind,
            self.receipt.clone(),
        )
    }
}

mod envelope_bytes {
    use serde::{Deserializer, Serializer, de::Error};

    use crate::watch::Envelope;

    pub fn serialize<S: Serializer>(envelope: &Envelope, serializer: S) -> Result<S::Ok, S::Error> {
        crate::codes::base64_bytes::serialize(&envelope.data(), serializer)
    }

    pub fn deserialize<'de, D: Deserializer<'de>>(deserializer: D) -> Result<Envelope, D::Error> {
        let data: Vec<u8> = crate::codes::base64_bytes::deserialize(deserializer)?;
        Envelope::decode(data).map_err(D::Error::custom)
    }
}

fn digest(snapshot: &Snapshot) -> Result<Vec<u8>> {
    let plaintext = Zeroizing::new(snapshot.encode()?);
    Ok(Sha256::digest(&*plaintext).to_vec())
}

fn next(revision: u64) -> Result<u64> {
    revision.checked_add(1).ok_or(Error::InvalidData)
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SeenStatus {
    pub connected: bool,
    pub data: Vec<u8>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PhoneUpdate {
    pub record: Option<Vec<u8>>,
    pub phase: Phase,
    pub enrollment_id: Option<String>,
    pub request_id: Option<String>,
    pub envelope: Option<Vec<u8>>,
}

struct Seen {
    connected: bool,
    id: Option<String>,
    status: WatchStatus,
}

pub fn refresh(record: Option<&[u8]>, epoch: &str, statuses: &[SeenStatus]) -> Result<PhoneUpdate> {
    let (record, seen) = prepare(record, epoch, statuses)?;
    update(record.as_ref(), &seen)
}

pub fn approve(
    record: Option<&[u8]>,
    epoch: &str,
    statuses: &[SeenStatus],
    enrollment_id: &str,
) -> Result<PhoneUpdate> {
    let (record, seen) = prepare(record, epoch, statuses)?;
    let (phase, watch) = state(record.as_ref(), &seen);
    let watch = watch
        .filter(|watch| phase == Phase::Approval && watch.id.as_deref() == Some(enrollment_id))
        .ok_or(Error::WrongEnrollment)?;
    let record = start(&watch.status, epoch, Kind::Snapshot)?;
    update(Some(&record), &seen)
}

pub fn publish(
    record: Option<&[u8]>,
    epoch: &str,
    statuses: &[SeenStatus],
    snapshot: &Snapshot,
    enrollment_id: &str,
    vault_epoch: &str,
) -> Result<PhoneUpdate> {
    if epoch != vault_epoch {
        return Err(Error::StaleVault);
    }
    let (record, seen) = prepare(record, epoch, statuses)?;
    let watch = requested(record.as_ref(), &seen);
    let previous = record
        .filter(|record| {
            record.enrollment.id() == enrollment_id
                && watch.and_then(|watch| watch.id.as_deref()) == Some(enrollment_id)
        })
        .ok_or(Error::WrongEnrollment)?;
    let record = replace(previous, snapshot, epoch)?;
    update(Some(&record), &seen)
}

pub fn disable(
    record: Option<&[u8]>,
    epoch: &str,
    statuses: &[SeenStatus],
    enrollment_id: &str,
) -> Result<PhoneUpdate> {
    let (record, seen) = prepare(record, epoch, statuses)?;
    let previous = record
        .filter(|record| record.enrollment.id() == enrollment_id)
        .ok_or(Error::WrongEnrollment)?;
    let record = if previous.envelope.kind() == Kind::Retire {
        previous
    } else {
        previous.emptied(epoch, Kind::Retire)?
    };
    update(Some(&record), &seen)
}

fn prepare(
    record: Option<&[u8]>,
    epoch: &str,
    statuses: &[SeenStatus],
) -> Result<(Option<Record>, Vec<Seen>)> {
    let seen: Vec<Seen> = statuses
        .iter()
        .filter_map(|seen| {
            let status = WatchStatus::decode(&seen.data).ok()?;
            Some(Seen {
                connected: seen.connected,
                id: status.enrollment.as_ref().map(Enrollment::id),
                status,
            })
        })
        .collect();
    let mut record = read(record, epoch)?;
    if let Some(current) = &mut record {
        for receipt in seen.iter().filter_map(|seen| seen.status.receipt.as_ref()) {
            acknowledge(current, receipt, epoch)?;
        }
    }
    if record.is_none()
        && let Some(watch) = requested(None, &seen)
        && watch.status.receipt.is_some()
    {
        record = Some(start(&watch.status, epoch, Kind::Retire)?);
    }
    Ok((record, seen))
}

fn requested<'a>(record: Option<&Record>, seen: &'a [Seen]) -> Option<&'a Seen> {
    let retired = record.is_some_and(|record| record.envelope.kind() == Kind::Retire);
    let approved = record
        .filter(|_| !retired)
        .map(|record| record.enrollment.id());
    let retiring = record
        .filter(|_| retired)
        .map(|record| record.enrollment.id());
    let candidates = candidates(seen, retiring.as_deref());
    seen.iter()
        .find(|seen| seen.connected && approved.is_some() && seen.id == approved)
        .or_else(|| (candidates.len() == 1).then(|| candidates[0]))
        .or_else(|| {
            seen.iter()
                .find(|seen| candidates.is_empty() && approved.is_some() && seen.id == approved)
        })
}

fn candidates<'a>(seen: &'a [Seen], retiring: Option<&str>) -> Vec<&'a Seen> {
    let mut ids = Vec::new();
    seen.iter()
        .filter(|seen| seen.connected)
        .filter_map(|seen| {
            let id = seen.id.as_deref()?;
            (Some(id) != retiring && !ids.contains(&id)).then(|| {
                ids.push(id);
                seen
            })
        })
        .collect()
}

fn read(record: Option<&[u8]>, epoch: &str) -> Result<Option<Record>> {
    let Some(record) = record.and_then(|data| serde_json::from_slice::<Record>(data).ok()) else {
        return Ok(None);
    };
    if record.epoch != epoch && record.envelope.kind() == Kind::Snapshot {
        return record.emptied(epoch, Kind::Snapshot).map(Some);
    }
    Ok(Some(record))
}

fn start(status: &WatchStatus, epoch: &str, kind: Kind) -> Result<Record> {
    let enrollment = status.enrollment.clone().ok_or(Error::WrongEnrollment)?;
    let previous = status
        .receipt
        .as_ref()
        .map_or(0, |receipt| receipt.revision);
    Record::sealed(
        enrollment,
        epoch,
        &Snapshot::default(),
        next(previous)?,
        kind,
        None,
    )
}

fn replace(previous: Record, snapshot: &Snapshot, epoch: &str) -> Result<Record> {
    if digest(snapshot)? == previous.desired_digest && !previous.overtaken() {
        return Ok(previous);
    }
    let revision = next(previous.latest_revision())?;
    Record::sealed(
        previous.enrollment,
        epoch,
        snapshot,
        revision,
        Kind::Snapshot,
        previous.receipt,
    )
}

fn acknowledge(record: &mut Record, receipt: &Receipt, epoch: &str) -> Result<()> {
    let current = record.receipt.as_ref();
    if receipt.enrollment != record.enrollment.id()
        || current == Some(receipt)
        || current.is_some_and(|current| receipt.revision < current.revision)
    {
        return Ok(());
    }
    record.receipt = Some(receipt.clone());
    if record.overtaken() && record.desired_digest == digest(&Snapshot::default())? {
        *record = record.emptied(epoch, record.envelope.kind())?;
    }
    Ok(())
}

fn state<'a>(record: Option<&Record>, seen: &'a [Seen]) -> (Phase, Option<&'a Seen>) {
    let kind = record.map(|record| record.envelope.kind());
    let delivered = record.is_some_and(Record::delivered);
    let watch = requested(record, seen);
    let watch_id = watch.and_then(|watch| watch.id.as_deref());
    let record_id = record.map(|record| record.enrollment.id());
    let retiring = record_id.as_deref().filter(|_| kind == Some(Kind::Retire));
    let erased = retiring.is_some_and(|id| !seen.iter().any(|seen| seen.id.as_deref() == Some(id)))
        && seen.iter().any(|seen| {
            seen.connected && seen.status.enrollment.is_none() && seen.status.receipt.is_none()
        });
    let storage_failed = match watch {
        Some(watch) => watch.status.storage_error,
        None => seen
            .iter()
            .any(|seen| seen.connected && seen.status.storage_error),
    };
    let phase = if storage_failed {
        Phase::Failed
    } else if watch.is_none() && candidates(seen, retiring).len() > 1 {
        Phase::Ambiguous
    } else if let Some(watch_id) = watch_id
        && Some(watch_id) != record_id.as_deref()
    {
        if record_id.is_some() && kind == Some(Kind::Snapshot) {
            Phase::Replacement
        } else {
            Phase::Approval
        }
    } else if kind == Some(Kind::Retire) {
        if delivered || erased {
            Phase::Disabled
        } else {
            Phase::Retiring
        }
    } else if record.is_some() {
        if delivered && watch_id == record_id.as_deref() {
            Phase::Synced
        } else {
            Phase::Pending
        }
    } else {
        Phase::Setup
    };
    (phase, watch)
}

fn update(record: Option<&Record>, seen: &[Seen]) -> Result<PhoneUpdate> {
    let (phase, watch) = state(record, seen);
    Ok(PhoneUpdate {
        phase,
        enrollment_id: record.map(|record| record.enrollment.id()),
        request_id: watch.and_then(|watch| watch.id.clone()),
        envelope: record
            .filter(|record| !(record.envelope.kind() == Kind::Retire && record.delivered()))
            .map(|record| record.envelope.data().to_vec()),
        record: record
            .map(|record| serde_json::to_vec(record).map_err(|_| Error::InvalidData))
            .transpose()?,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::watch::{entry, generate_key, read as watch_read};

    struct Watch {
        key: Vec<u8>,
        stored: Option<Vec<u8>>,
    }

    impl Watch {
        fn new() -> Self {
            Self {
                key: generate_key().0,
                stored: None,
            }
        }

        fn status(&self) -> Vec<SeenStatus> {
            vec![SeenStatus {
                connected: true,
                data: watch_read(Some(&self.key), self.stored.as_deref(), &[])
                    .unwrap()
                    .status()
                    .unwrap(),
            }]
        }

        fn receive(&mut self, update: &PhoneUpdate) {
            let envelope = update.envelope.clone().unwrap();
            let read = watch_read(Some(&self.key), self.stored.as_deref(), &[&envelope]).unwrap();
            if let Some(store) = read.store {
                self.stored = Some(store);
            }
        }

        fn codes(&self) -> Vec<String> {
            watch_read(Some(&self.key), self.stored.as_deref(), &[])
                .unwrap()
                .snapshot
                .entries
                .into_iter()
                .map(|entry| entry.id)
                .collect()
        }
    }

    fn snapshot(ids: &[&str]) -> Snapshot {
        Snapshot {
            entries: ids.iter().map(|id| entry(id)).collect(),
        }
    }

    #[test]
    fn pairs_syncs_and_retires() {
        let mut watch = Watch::new();
        let mut phone = refresh(None, "e1", &watch.status()).unwrap();
        assert_eq!(phone.phase, Phase::Approval);

        let id = phone.request_id.clone().unwrap();
        phone = approve(phone.record.as_deref(), "e1", &watch.status(), &id).unwrap();
        phone = publish(
            phone.record.as_deref(),
            "e1",
            &watch.status(),
            &snapshot(&["1", "2"]),
            &id,
            "e1",
        )
        .unwrap();
        assert_eq!(phone.phase, Phase::Pending);

        watch.receive(&phone);
        assert_eq!(watch.codes(), ["1", "2"]);
        phone = refresh(phone.record.as_deref(), "e1", &watch.status()).unwrap();
        assert_eq!(phone.phase, Phase::Synced);

        let unchanged = publish(
            phone.record.as_deref(),
            "e1",
            &watch.status(),
            &snapshot(&["1", "2"]),
            &id,
            "e1",
        )
        .unwrap();
        assert_eq!(unchanged.record, phone.record);

        phone = disable(phone.record.as_deref(), "e1", &watch.status(), &id).unwrap();
        watch.receive(&phone);
        assert!(watch.codes().is_empty());
        phone = refresh(phone.record.as_deref(), "e1", &watch.status()).unwrap();
        assert_eq!(phone.phase, Phase::Disabled);
    }

    #[test]
    fn vault_change_clears_the_watch() {
        let mut watch = Watch::new();
        let mut phone = refresh(None, "e1", &watch.status()).unwrap();
        let id = phone.request_id.clone().unwrap();
        phone = approve(phone.record.as_deref(), "e1", &watch.status(), &id).unwrap();
        phone = publish(
            phone.record.as_deref(),
            "e1",
            &watch.status(),
            &snapshot(&["1"]),
            &id,
            "e1",
        )
        .unwrap();
        watch.receive(&phone);

        assert_eq!(
            publish(
                phone.record.as_deref(),
                "e2",
                &watch.status(),
                &snapshot(&["1"]),
                &id,
                "e1"
            ),
            Err(Error::StaleVault)
        );
        phone = refresh(phone.record.as_deref(), "e2", &watch.status()).unwrap();
        watch.receive(&phone);
        assert!(watch.codes().is_empty());
    }

    #[test]
    fn two_new_watches_are_ambiguous() {
        let first = Watch::new();
        let second = Watch::new();
        let statuses = [first.status(), second.status()].concat();
        let phone = refresh(None, "e1", &statuses).unwrap();
        assert_eq!(phone.phase, Phase::Ambiguous);
        assert_eq!(phone.request_id, None);
    }

    #[test]
    fn a_second_watch_waits_until_the_first_is_retired() {
        let mut first = Watch::new();
        let mut phone = refresh(None, "e1", &first.status()).unwrap();
        let id = phone.request_id.clone().unwrap();
        phone = approve(phone.record.as_deref(), "e1", &first.status(), &id).unwrap();
        first.receive(&phone);

        let second = Watch::new();
        let mut known = first.status();
        known[0].connected = false;
        for statuses in [[known, second.status()].concat(), second.status()] {
            let replacement = refresh(phone.record.as_deref(), "e1", &statuses).unwrap();
            assert_eq!(replacement.phase, Phase::Replacement);
            assert_eq!(replacement.enrollment_id.as_deref(), Some(id.as_str()));
            assert!(
                approve(
                    phone.record.as_deref(),
                    "e1",
                    &statuses,
                    replacement.request_id.as_deref().unwrap()
                )
                .is_err()
            );
        }

        let retired = disable(phone.record.as_deref(), "e1", &second.status(), &id).unwrap();
        assert_eq!(retired.phase, Phase::Approval);
        let approved = approve(
            retired.record.as_deref(),
            "e1",
            &second.status(),
            retired.request_id.as_deref().unwrap(),
        )
        .unwrap();
        assert_ne!(approved.enrollment_id.as_deref(), Some(id.as_str()));
        assert_eq!(approved.phase, Phase::Pending);
    }

    #[test]
    fn an_empty_watch_does_not_finish_retiring_a_known_one() {
        let mut first = Watch::new();
        let mut phone = refresh(None, "e1", &first.status()).unwrap();
        let id = phone.request_id.clone().unwrap();
        phone = approve(phone.record.as_deref(), "e1", &first.status(), &id).unwrap();
        first.receive(&phone);
        phone = disable(phone.record.as_deref(), "e1", &first.status(), &id).unwrap();

        let mut offline = first.status();
        offline[0].connected = false;
        let empty = SeenStatus {
            connected: true,
            data: watch_read(None, None, &[]).unwrap().status().unwrap(),
        };
        let statuses = [offline, vec![empty.clone()]].concat();
        let pending = refresh(phone.record.as_deref(), "e1", &statuses).unwrap();
        assert_eq!(pending.phase, Phase::Retiring);
        let erased = refresh(phone.record.as_deref(), "e1", &[empty]).unwrap();
        assert_eq!(erased.phase, Phase::Disabled);
    }
}
