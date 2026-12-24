use std::collections::HashSet;

use ente_core::{crypto::SecretVec, otp};
use serde::{Deserialize, Serialize};

pub use ente_core::otp::Algorithm;

#[derive(thiserror::Error, Debug, PartialEq, Eq)]
pub enum Error {
    #[error("invalid Auth code snapshot")]
    InvalidSnapshot,
}

pub type Result<T> = std::result::Result<T, Error>;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "generator", rename_all = "lowercase")]
pub enum Generator {
    Totp {
        #[serde(with = "AlgorithmName")]
        algorithm: Algorithm,
        digits: u32,
        period: u32,
    },
    Steam,
}

#[derive(Serialize, Deserialize)]
#[serde(remote = "Algorithm", rename_all = "lowercase")]
enum AlgorithmName {
    Sha1,
    Sha256,
    Sha512,
}

impl Generator {
    pub fn period(self) -> u32 {
        match self {
            Self::Totp { period, .. } => period,
            Self::Steam => 30,
        }
    }

    pub fn code(self, secret: &[u8], unix_seconds: u64) -> otp::Result<String> {
        match self {
            Self::Totp {
                algorithm,
                digits,
                period,
            } => otp::totp(secret, unix_seconds, u64::from(period), digits, algorithm),
            Self::Steam => otp::steam(secret, unix_seconds),
        }
    }
}

#[derive(Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Entry {
    pub id: String,
    pub issuer: String,
    pub account: String,
    #[serde(with = "base64_bytes")]
    pub secret: SecretVec,
    #[serde(flatten)]
    pub generator: Generator,
    pub pinned: bool,
    pub tags: Vec<String>,
}

impl Entry {
    pub fn validate(&self) -> Result<()> {
        if self.id.is_empty()
            || self.secret.is_empty()
            || i32::try_from(self.generator.period()).is_err()
            || self.generator.code(&self.secret, 0).is_err()
        {
            return Err(Error::InvalidSnapshot);
        }
        Ok(())
    }
}

#[derive(Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Snapshot {
    pub entries: Vec<Entry>,
}

impl Snapshot {
    pub fn decode(data: &[u8]) -> Result<Self> {
        let snapshot: Self = serde_json::from_slice(data).map_err(|_| Error::InvalidSnapshot)?;
        snapshot.validate()?;
        Ok(snapshot)
    }

    pub fn encode(&self) -> Result<Vec<u8>> {
        self.validate()?;
        serde_json::to_vec(self).map_err(|_| Error::InvalidSnapshot)
    }

    pub fn code(&self, id: &str, unix_seconds: u64) -> Option<String> {
        let entry = self.entries.iter().find(|entry| entry.id == id)?;
        entry.generator.code(&entry.secret, unix_seconds).ok()
    }

    pub(crate) fn validate(&self) -> Result<()> {
        let mut ids = HashSet::with_capacity(self.entries.len());
        for entry in &self.entries {
            entry.validate()?;
            if !ids.insert(entry.id.as_str()) {
                return Err(Error::InvalidSnapshot);
            }
        }
        Ok(())
    }
}

pub fn format_code(code: &str) -> String {
    let len = code.len();
    match len {
        _ if !code.is_ascii() => code.to_owned(),
        6 => format!("{} {}", &code[..3], &code[3..]),
        7..=9 => format!("{} {} {}", &code[..3], &code[3..len - 3], &code[len - 3..]),
        _ => code.to_owned(),
    }
}

pub mod base64_bytes {
    use ente_core::b64;
    use serde::{Deserialize, Deserializer, Serializer, de::Error};
    use zeroize::Zeroizing;

    pub fn serialize<S: Serializer>(
        bytes: &impl AsRef<[u8]>,
        serializer: S,
    ) -> Result<S::Ok, S::Error> {
        serializer.serialize_str(&Zeroizing::new(b64::encode(bytes.as_ref())))
    }

    pub fn deserialize<'de, D: Deserializer<'de>, T: From<Vec<u8>>>(
        deserializer: D,
    ) -> Result<T, D::Error> {
        let text = Zeroizing::new(String::deserialize(deserializer)?);
        b64::decode(&text).map(T::from).map_err(D::Error::custom)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn snapshots_round_trip_and_generate_by_id() {
        let data = br#"{"entries":[{"id":"7","issuer":"Ente","account":"a","secret":"MTIzNDU2Nzg5MDEyMzQ1Njc4OTA=","generator":"totp","algorithm":"sha1","digits":6,"period":30,"pinned":true,"tags":["work"]},{"id":"8","issuer":"Steam","account":"b","secret":"MTIzNDU2Nzg5MDEyMzQ1Njc4OTA=","generator":"steam","pinned":false,"tags":[]}]}"#;
        let snapshot = Snapshot::decode(data).unwrap();
        assert_eq!(snapshot.code("7", 59).as_deref(), Some("287082"));
        assert_eq!(snapshot.code("8", 59).as_deref(), Some("PV9M4"));
        assert_eq!(snapshot.code("9", 59), None);
        assert_eq!(
            Snapshot::decode(&snapshot.encode().unwrap()).unwrap(),
            snapshot
        );
    }

    #[test]
    fn rejects_duplicate_ids_and_bad_parameters() {
        let entry = |generator| Entry {
            id: "1".to_owned(),
            issuer: "Ente".to_owned(),
            account: "a".to_owned(),
            secret: b"12345678901234567890".to_vec().into(),
            generator,
            pinned: false,
            tags: vec![],
        };
        let totp = |digits, period| Generator::Totp {
            algorithm: Algorithm::Sha1,
            digits,
            period,
        };
        let duplicate = Snapshot {
            entries: vec![entry(totp(6, 30)), entry(totp(6, 30))],
        };
        assert_eq!(duplicate.encode(), Err(Error::InvalidSnapshot));
        assert_eq!(entry(totp(11, 30)).validate(), Err(Error::InvalidSnapshot));
        assert_eq!(
            entry(totp(6, u32::MAX)).validate(),
            Err(Error::InvalidSnapshot)
        );
    }

    #[test]
    fn groups_digits() {
        assert_eq!(format_code("123456"), "123 456");
        assert_eq!(format_code("1234567"), "123 4 567");
        assert_eq!(format_code("12345678"), "123 45 678");
        assert_eq!(format_code("PV9M4"), "PV9M4");
        assert_eq!(format_code("ééé"), "ééé");
    }
}
