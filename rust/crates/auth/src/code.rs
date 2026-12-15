use crate::codes::{Algorithm, Entry, Generator, Snapshot};
use ente_core::{crypto::SecretVec, otp};
use serde::Deserialize;
use url::Url;
use zeroize::Zeroizing;

use crate::{Error, Result};

#[derive(Clone, Copy)]
pub enum Kind {
    Totp,
    Hotp,
    Steam,
}

impl Kind {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Totp => "totp",
            Self::Hotp => "hotp",
            Self::Steam => "steam",
        }
    }
}

pub struct Code {
    pub issuer: String,
    pub account_name: String,
    pub kind: Kind,
    pub websites: Vec<String>,
    pinned: bool,
    pub trashed: bool,
    tags: Vec<String>,
    secret: Zeroizing<String>,
    algorithm: String,
    digits: String,
    period: String,
}

impl Code {
    pub fn from_uri(uri: &str) -> Result<Self> {
        let uri = Zeroizing::new(uri.trim_end().replace('#', "%23"));
        let parsed = Url::parse(&uri).map_err(|_| Error::InvalidRecord)?;
        let query: std::collections::HashMap<_, _> = parsed.query_pairs().collect();
        let label = urlencoding::decode(parsed.path().strip_prefix('/').unwrap_or(parsed.path()))
            .map_err(|_| Error::InvalidRecord)?;
        let mut issuer = query.get("issuer").map_or_else(
            || {
                label
                    .split_once(':')
                    .map_or(label.as_ref(), |(issuer, _)| issuer)
                    .to_owned()
            },
            ToString::to_string,
        );
        if query.contains_key("issuer")
            && let Some((name, digits)) = issuer.rsplit_once("period=")
            && !digits.is_empty()
            && digits.bytes().all(|byte| byte.is_ascii_digit())
        {
            let name = name.strip_suffix('&').unwrap_or(name);
            if !name.is_empty() && !name.ends_with(char::is_whitespace) {
                issuer.truncate(name.len());
            }
        }
        let account_name = label
            .strip_prefix(&format!("{issuer}:"))
            .or_else(|| label.split_once(':').map(|(_, account)| account))
            .unwrap_or(&label)
            .to_owned();
        let kind = match parsed
            .host_str()
            .unwrap_or_default()
            .to_ascii_lowercase()
            .as_str()
        {
            "totp" if issuer.eq_ignore_ascii_case("steam") => Kind::Steam,
            "totp" => Kind::Totp,
            "steam" => Kind::Steam,
            "hotp" => Kind::Hotp,
            _ => return Err(Error::InvalidRecord),
        };
        #[derive(Default, Deserialize)]
        struct Display {
            pinned: Option<bool>,
            trashed: Option<bool>,
            tags: Option<Vec<String>>,
            #[serde(default, deserialize_with = "crate::autofill::deserialize_websites")]
            websites: Vec<String>,
        }
        let display = query
            .get("codeDisplay")
            .map(|value| {
                Option::<Display>::deserialize(&mut serde_json::Deserializer::from_str(value))
            })
            .transpose()
            .map_err(|_| Error::InvalidRecord)?
            .flatten()
            .unwrap_or_default();
        Ok(Self {
            issuer,
            account_name,
            kind,
            pinned: display.pinned.unwrap_or(false),
            trashed: display.trashed.unwrap_or(false),
            tags: display.tags.unwrap_or_default(),
            websites: display.websites,
            secret: Zeroizing::new(query.get("secret").ok_or(Error::InvalidRecord)?.to_string()),
            algorithm: query
                .get("algorithm")
                .map_or("sha1", |s| s.as_ref())
                .to_owned(),
            digits: query.get("digits").map_or("6", |s| s.as_ref()).to_owned(),
            period: query.get("period").map_or("30", |s| s.as_ref()).to_owned(),
        })
    }

    pub fn name(&self) -> String {
        match (self.issuer.is_empty(), self.account_name.is_empty()) {
            (true, _) => self.account_name.clone(),
            (_, true) => self.issuer.clone(),
            _ => format!("{} ({})", self.issuer, self.account_name),
        }
    }

    pub fn matches(&self, query: &str) -> bool {
        let query = query.to_lowercase();
        let issuer = self.issuer.to_lowercase();
        let account = self.account_name.to_lowercase();
        self.name().to_lowercase() == query
            || query
                .split_whitespace()
                .all(|word| issuer.contains(word) || account.contains(word))
    }

    pub fn matches_website(&self, host: &str) -> bool {
        self.websites
            .iter()
            .any(|domain| crate::autofill::host_matches(domain, host))
    }

    pub fn generate(&self, time: u64) -> Result<(String, u64)> {
        let generator = self.generator()?;
        let value = generator.code(&self.decoded_secret()?, time)?;
        let period = u64::from(generator.period());
        let valid_until = time
            .checked_add(period - time % period)
            .ok_or(Error::InvalidCodeParameters)?;
        Ok((value, valid_until))
    }

    fn entry(mut self, id: &str) -> Result<Entry> {
        self.tags.retain(|tag| !tag.is_empty());
        self.tags.sort();
        Ok(Entry {
            id: id.to_owned(),
            secret: self.decoded_secret()?,
            generator: self.generator()?,
            issuer: self.issuer,
            account: self.account_name,
            pinned: self.pinned,
            tags: self.tags,
        })
    }

    fn decoded_secret(&self) -> otp::Result<SecretVec> {
        match self.secret.trim().trim_end_matches([' ', '=']).as_bytes() {
            // Mobile decodes one Base32 character to an empty key. HMAC zero-pads both keys.
            [b'A'..=b'Z' | b'a'..=b'z' | b'2'..=b'7'] => Ok(vec![0].into()),
            _ => otp::decode_secret(&self.secret),
        }
    }

    fn generator(&self) -> Result<Generator> {
        match self.kind {
            Kind::Hotp => Err(Error::UnsupportedHotp),
            Kind::Steam => Ok(Generator::Steam),
            Kind::Totp => Ok(Generator::Totp {
                algorithm: match self.algorithm.to_ascii_lowercase().as_str() {
                    "sha256" | "algorithm.sha256" => Algorithm::Sha256,
                    "sha512" | "algorithm.sha512" => Algorithm::Sha512,
                    _ => Algorithm::Sha1,
                },
                digits: number(&self.digits, 6)?,
                period: number(&self.period, 30)?,
            }),
        }
    }
}

fn number(text: &str, default: u32) -> Result<u32> {
    match text.parse::<i64>() {
        Ok(value) => u32::try_from(value).map_err(|_| Error::InvalidCodeParameters),
        Err(_) => Ok(default),
    }
}

pub fn snapshot<'a>(
    records: impl IntoIterator<Item = (String, &'a str)>,
) -> (Snapshot, Vec<String>) {
    snapshot_with_websites(records, |_, _| {})
}

pub(crate) fn snapshot_with_websites<'a>(
    records: impl IntoIterator<Item = (String, &'a str)>,
    mut add_websites: impl FnMut(String, Vec<String>),
) -> (Snapshot, Vec<String>) {
    let mut snapshot = Snapshot::default();
    let mut omitted = Vec::new();
    for (id, record) in records {
        let Ok(mut code) =
            crate::record::interpret(record.as_bytes()).and_then(|uri| Code::from_uri(&uri))
        else {
            omitted.push(id);
            continue;
        };
        if code.trashed {
            continue;
        }
        let websites = std::mem::take(&mut code.websites);
        match code.entry(&id) {
            Ok(entry) if entry.validate().is_ok() => {
                if !websites.is_empty() {
                    add_websites(id, websites);
                }
                snapshot.entries.push(entry);
            }
            _ => omitted.push(id),
        }
    }
    (snapshot, omitted)
}

#[cfg(test)]
mod tests {
    use super::*;
    use ente_core::{
        b64,
        crypto::{Key, blob},
    };
    use serde_json::json;

    #[test]
    fn saved_forms_preserve_labels_and_generate_with_stored_parameters() {
        let uri = "otpauth://totp/Work:alice%2B%252C#tag?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&digits=8&period=60&algorithm=Algorithm.SHA1";
        let key = Key::generate();
        for (value, trashed) in [
            (json!(uri), false),
            (
                json!({"rawData": uri, "display": {"note": "literal%2C"}}),
                false,
            ),
            (
                json!(format!("{uri}&codeDisplay={{\"trashed\":true}}#suffix")),
                true,
            ),
        ] {
            let encrypted = blob::encrypt(&serde_json::to_vec(&value).unwrap(), &key).unwrap();
            let line = crate::record::uri_line(
                Some(&b64::encode(&encrypted.encrypted_data)),
                Some(&b64::encode(encrypted.decryption_header.as_bytes())),
                &key,
            )
            .unwrap();
            let code = Code::from_uri(&line).unwrap();
            assert_eq!(code.name(), "Work (alice+%2C#tag)");
            assert_eq!(code.trashed, trashed);
            assert_eq!(
                code.generate(2_222_222_219).unwrap(),
                ("07081804".into(), 2_222_222_220)
            );
            assert_eq!(code.generate(2_222_222_220).unwrap().1, 2_222_222_280);
        }
        for uri in [
            "otpauth://steam/alice?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ",
            "otpauth://totp/alice?issuer=sTeAm&secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ",
        ] {
            let code = Code::from_uri(uri).unwrap();
            assert!(matches!(code.kind, Kind::Steam));
            assert_eq!(code.generate(59).unwrap(), ("PV9M4".into(), 60));
        }
        for (issuer, name, value) in [
            ("Steamperiod=30", "Steam", "PV9M4"),
            ("Steam%26period=30", "Steam", "PV9M4"),
            ("Steam%20period=30", "Steam period=30", "287082"),
        ] {
            let code = Code::from_uri(&format!(
                "otpauth://totp/alice?issuer={issuer}&secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"
            ))
            .unwrap();
            let name = format!("{name} (alice)");
            assert_eq!(code.name(), name);
            assert!(code.matches(&name));
            assert_eq!(code.generate(59).unwrap(), (value.into(), 60));
        }
        let code =
            Code::from_uri("otpauth://hotp/alice?issuer=Steam&secret=MY&counter=12").unwrap();
        assert!(matches!(code.kind, Kind::Hotp));
        assert!(matches!(code.generate(59), Err(Error::UnsupportedHotp)));
        let code = |parameter| {
            Code::from_uri(&format!("otpauth://totp/alice?secret=MY&{parameter}")).unwrap()
        };
        for parameter in ["digits=11", "digits=-1", "period=0", "period=4294967296"] {
            assert!(code(parameter).generate(59).is_err());
        }
        for parameter in ["algorithm=md5", "digits=oops", "period=oops"] {
            assert_eq!(code(parameter).generate(59).unwrap(), ("300412".into(), 60));
        }
    }

    #[test]
    fn short_secrets_generate_the_same_codes_in_watch_snapshots() {
        for (secret, expected) in [
            ("a", "812658"),
            ("B%3D%3D", "812658"),
            ("MZX", "300412"),
            ("MZXW6Y", "398408"),
        ] {
            let uri = format!("otpauth://totp/test?secret={secret}");
            assert_eq!(
                Code::from_uri(&uri).unwrap().generate(59).unwrap().0,
                expected
            );
            let record = json!(uri).to_string();
            let (snapshot, _) = snapshot([("test".into(), record.as_str())]);
            assert_eq!(snapshot.code("test", 59).as_deref(), Some(expected));
        }
    }

    #[test]
    fn snapshots_take_stored_records_and_skip_trash() {
        let secret = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ";
        let display = |json: &str| urlencoding::encode(json).into_owned();
        let records = [
            json!(format!(
                "otpauth://totp/Ente:a?secret={secret}&issuer=Ente&codeDisplay={}",
                display(r#"{"pinned":true,"tags":["work","","home"]}"#)
            ))
            .to_string(),
            json!({"rawData": format!("otpauth://steam/b?secret={secret}"), "display": {"tags": []}})
                .to_string(),
            json!(format!(
                "otpauth://hotp/c?secret={secret}&counter=1&codeDisplay={}",
                display(r#"{"trashed":true}"#)
            ))
            .to_string(),
            json!(format!("otpauth://hotp/d?secret={secret}&counter=1")).to_string(),
            json!(format!("otpauth://totp/e?secret={secret}&digits=11")).to_string(),
            json!(format!("otpauth://totp/f?secret={secret}&period=4294967295")).to_string(),
            json!(format!("otpauth://totp/g?secret={secret}&digits=x&algorithm=md5")).to_string(),
            "not json".to_owned(),
        ];
        let (snapshot, omitted) = snapshot(
            records
                .iter()
                .enumerate()
                .map(|(id, record)| (id.to_string(), record.as_str())),
        );
        assert_eq!(omitted, ["3", "4", "5", "7"]);
        let totp = &snapshot.entries[0];
        assert_eq!(
            (
                totp.id.as_str(),
                totp.issuer.as_str(),
                totp.account.as_str()
            ),
            ("0", "Ente", "a")
        );
        assert!(totp.pinned);
        assert_eq!(totp.tags, ["home", "work"]);
        assert_eq!(snapshot.code("0", 59).as_deref(), Some("287082"));
        assert_eq!(snapshot.entries[1].generator, Generator::Steam);
        assert_eq!(snapshot.code("1", 59).as_deref(), Some("PV9M4"));
        assert_eq!(snapshot.code("6", 59).as_deref(), Some("287082"));
        assert_eq!(snapshot.entries.len(), 3);
    }
}
