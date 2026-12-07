use std::io::{Read, Write};

use ente_core::crypto::hpke;
use flate2::{Compression, read::DeflateDecoder, write::DeflateEncoder};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use zeroize::Zeroizing;

use super::{Error, Result, Snapshot};

const MAX_ENVELOPE_BYTES: usize = 48 * 1024;
const MAX_SNAPSHOT_BYTES: usize = 256 * 1024;
const VERSION: u32 = 2;
const CONTEXT: &[u8] = b"io.ente.auth.watch.v2\0";

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Enrollment {
    #[serde(with = "crate::codes::base64_bytes")]
    pub public_key: Vec<u8>,
}

impl Enrollment {
    pub fn id(&self) -> String {
        hex::encode(
            Sha256::new()
                .chain_update(CONTEXT)
                .chain_update(&self.public_key)
                .finalize(),
        )
    }

    pub(crate) fn validate(&self) -> Result<()> {
        self.hpke_key().map(|_| ())
    }

    fn hpke_key(&self) -> Result<hpke::PublicKey> {
        hpke::PublicKey::try_from_slice(&self.public_key).map_err(|_| Error::InvalidData)
    }

    pub(crate) fn for_secret(secret_key: &[u8]) -> Result<Self> {
        Ok(Self {
            public_key: secret(secret_key)?.public_key().as_bytes().to_vec(),
        })
    }
}

fn secret(secret_key: &[u8]) -> Result<hpke::SecretKey> {
    hpke::SecretKey::try_from_slice(secret_key).map_err(|_| Error::InvalidData)
}

pub fn generate_key() -> (Vec<u8>, Enrollment) {
    let secret_key = hpke::SecretKey::generate();
    let enrollment = Enrollment {
        public_key: secret_key.public_key().as_bytes().to_vec(),
    };
    (secret_key.as_bytes().to_vec(), enrollment)
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Kind {
    Snapshot,
    Retire,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
struct Header {
    version: u32,
    enrollment: String,
    revision: u64,
    kind: Kind,
}

#[derive(Debug, PartialEq, Eq)]
pub struct Envelope {
    data: Vec<u8>,
    header: Header,
    header_end: usize,
}

impl Envelope {
    pub fn decode(data: Vec<u8>) -> Result<Self> {
        if data.len() > MAX_ENVELOPE_BYTES {
            return Err(Error::PayloadTooLarge);
        }
        let length = data
            .get(..2)
            .map(|bytes| usize::from(u16::from_be_bytes([bytes[0], bytes[1]])))
            .ok_or(Error::InvalidData)?;
        let header_end = 2 + length;
        let header: Header = data
            .get(2..header_end)
            .and_then(|bytes| serde_json::from_slice(bytes).ok())
            .ok_or(Error::InvalidData)?;
        if header.version != VERSION || header.revision == 0 || header.enrollment.len() != 64 {
            return Err(Error::InvalidData);
        }
        Ok(Self {
            data,
            header,
            header_end,
        })
    }

    pub fn seal(
        snapshot: &Snapshot,
        enrollment: &Enrollment,
        revision: u64,
        kind: Kind,
    ) -> Result<Self> {
        let mut compressor = DeflateEncoder::new(Vec::new(), Compression::best());
        let plaintext = Zeroizing::new(snapshot.encode()?);
        if plaintext.len() > MAX_SNAPSHOT_BYTES {
            return Err(Error::PayloadTooLarge);
        }
        compressor
            .write_all(&plaintext)
            .map_err(|_| Error::InvalidData)?;
        let compressed = Zeroizing::new(compressor.finish().map_err(|_| Error::InvalidData)?);
        let header = serde_json::to_vec(&Header {
            version: VERSION,
            enrollment: enrollment.id(),
            revision,
            kind,
        })
        .map_err(|_| Error::InvalidData)?;
        let ciphertext = hpke::seal(&compressed, &enrollment.hpke_key()?, CONTEXT, &header)
            .map_err(|_| Error::InvalidData)?;
        let length = u16::try_from(header.len()).map_err(|_| Error::InvalidData)?;
        let mut data = Vec::with_capacity(2 + header.len() + ciphertext.len());
        data.extend_from_slice(&length.to_be_bytes());
        data.extend_from_slice(&header);
        data.extend_from_slice(&ciphertext);
        Self::decode(data)
    }

    pub fn open(&self, secret_key: &[u8]) -> Result<Snapshot> {
        if Enrollment::for_secret(secret_key)?.id() != self.header.enrollment {
            return Err(Error::WrongEnrollment);
        }
        let compressed = Zeroizing::new(
            hpke::open(
                &self.data[self.header_end..],
                &secret(secret_key)?,
                CONTEXT,
                &self.data[2..self.header_end],
            )
            .map_err(|_| Error::InvalidData)?,
        );
        let mut plaintext = Zeroizing::new(Vec::new());
        DeflateDecoder::new(compressed.as_slice())
            .take(MAX_SNAPSHOT_BYTES as u64 + 1)
            .read_to_end(&mut plaintext)
            .map_err(|_| Error::InvalidData)?;
        if plaintext.len() > MAX_SNAPSHOT_BYTES {
            return Err(Error::PayloadTooLarge);
        }
        let snapshot = Snapshot::decode(&plaintext)?;
        if self.header.kind == Kind::Retire && !snapshot.entries.is_empty() {
            return Err(Error::InvalidData);
        }
        Ok(snapshot)
    }

    pub fn data(&self) -> &[u8] {
        &self.data
    }

    pub fn revision(&self) -> u64 {
        self.header.revision
    }

    pub fn kind(&self) -> Kind {
        self.header.kind
    }

    fn digest(&self) -> Vec<u8> {
        Sha256::digest(&self.data).to_vec()
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Receipt {
    pub enrollment: String,
    pub revision: u64,
    #[serde(with = "crate::codes::base64_bytes")]
    pub digest: Vec<u8>,
}

impl Receipt {
    pub fn applied(envelope: &Envelope) -> Self {
        Self {
            enrollment: envelope.header.enrollment.clone(),
            revision: envelope.header.revision,
            digest: envelope.digest(),
        }
    }

    pub(crate) fn validate(&self) -> Result<()> {
        if self.revision == 0 || self.digest.len() != 32 || self.enrollment.len() != 64 {
            return Err(Error::InvalidData);
        }
        Ok(())
    }

    pub(crate) fn needs_replacement(&self, envelope: &Envelope) -> Result<bool> {
        match envelope.header.revision.cmp(&self.revision) {
            std::cmp::Ordering::Less => Ok(false),
            std::cmp::Ordering::Equal if self.digest == envelope.digest() => Ok(false),
            std::cmp::Ordering::Equal => Err(Error::InvalidData),
            std::cmp::Ordering::Greater => Ok(true),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::watch::entry;

    #[test]
    fn seals_and_opens() {
        let (secret_key, enrollment) = generate_key();
        let snapshot = Snapshot {
            entries: vec![entry("1"), entry("2")],
        };
        let envelope = Envelope::seal(&snapshot, &enrollment, 3, Kind::Snapshot).unwrap();
        let decoded = Envelope::decode(envelope.data().to_vec()).unwrap();

        assert_eq!(decoded.open(&secret_key).unwrap(), snapshot);
        assert_eq!(decoded.revision(), 3);
        assert_eq!(decoded.header.enrollment, enrollment.id());

        let header = &decoded.data[2..decoded.header_end];
        let ciphertext = &decoded.data[decoded.header_end..];
        assert!(hpke::open(ciphertext, &secret(&secret_key).unwrap(), CONTEXT, header).is_ok());
    }

    #[test]
    fn rejects_other_keys_and_tampering() {
        let (secret_key, enrollment) = generate_key();
        let envelope =
            Envelope::seal(&Snapshot::default(), &enrollment, 1, Kind::Snapshot).unwrap();
        assert_eq!(
            envelope.open(&generate_key().0),
            Err(Error::WrongEnrollment)
        );

        let mut tampered = envelope.data().to_vec();
        let revision = tampered
            .windows(12)
            .position(|window| window == b"\"revision\":1")
            .unwrap();
        tampered[revision + 11] = b'2';
        assert_eq!(
            Envelope::decode(tampered).unwrap().open(&secret_key),
            Err(Error::InvalidData)
        );
    }

    #[test]
    fn retire_carries_no_entries() {
        let (key, enrollment) = generate_key();
        let snapshot = Snapshot {
            entries: vec![entry("1")],
        };
        let retire = Envelope::seal(&snapshot, &enrollment, 1, Kind::Retire).unwrap();
        assert_eq!(retire.open(&key), Err(Error::InvalidData));
    }

    #[test]
    fn receipts_order_revisions() {
        let (_, enrollment) = generate_key();
        let first = Envelope::seal(&Snapshot::default(), &enrollment, 1, Kind::Snapshot).unwrap();
        let second = Envelope::seal(&Snapshot::default(), &enrollment, 2, Kind::Snapshot).unwrap();
        let receipt = Receipt::applied(&first);

        assert_eq!(receipt.needs_replacement(&first), Ok(false));
        assert_eq!(receipt.needs_replacement(&second), Ok(true));
        assert_eq!(
            Receipt::applied(&second).needs_replacement(&first),
            Ok(false)
        );
        let other = Envelope::seal(&Snapshot::default(), &enrollment, 1, Kind::Snapshot).unwrap();
        assert_eq!(receipt.needs_replacement(&other), Err(Error::InvalidData));
    }
}
