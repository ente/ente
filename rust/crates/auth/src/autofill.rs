use std::cmp::Reverse;
use std::collections::HashMap;

use serde::{Deserialize, Serialize};

use crate::codes::{Entry, Error, Result, Snapshot};

#[derive(Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Payload {
    v: u8,
    #[serde(default)]
    pub time_offset_ms: i64,
    #[serde(default)]
    pub logged_in: bool,
    pub snapshot: Snapshot,
    #[serde(default, skip_serializing_if = "HashMap::is_empty")]
    websites: HashMap<String, Vec<String>>,
}

impl Payload {
    pub const VERSION: u8 = 1;

    pub fn new(snapshot: Snapshot, time_offset_ms: i64, logged_in: bool) -> Self {
        Self {
            v: Self::VERSION,
            time_offset_ms,
            logged_in,
            snapshot,
            websites: HashMap::new(),
        }
    }

    pub fn decode(data: &[u8]) -> Result<Self> {
        let payload: Self = serde_json::from_slice(data).map_err(|_| Error::InvalidSnapshot)?;
        if payload.v != Self::VERSION {
            return Err(Error::InvalidSnapshot);
        }
        payload.snapshot.validate()?;
        Ok(payload)
    }

    pub fn encode(&self) -> Result<Vec<u8>> {
        if self.v != Self::VERSION {
            return Err(Error::InvalidSnapshot);
        }
        self.snapshot.validate()?;
        serde_json::to_vec(self).map_err(|_| Error::InvalidSnapshot)
    }

    pub fn code(&self, id: &str, unix_ms: i64) -> Option<String> {
        let adjusted_ms = unix_ms.saturating_add(self.time_offset_ms);
        let unix_seconds = u64::try_from(adjusted_ms.div_euclid(1000)).ok()?;
        self.snapshot.code(id, unix_seconds)
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DomainIdentity {
    pub id: Option<String>,
    pub domain: String,
    pub label: String,
}

#[derive(Debug, PartialEq, Eq)]
pub struct Bundle {
    pub payload: Vec<u8>,
    pub identities: Vec<DomainIdentity>,
}

#[cfg(feature = "vault")]
pub fn build_bundle<'a>(
    codes: impl IntoIterator<Item = (String, &'a str)>,
    time_offset_ms: i64,
    logged_in: bool,
    id_key: &[u8],
    hide_account_labels: bool,
) -> Result<Bundle> {
    let master =
        ente_core::crypto::Key::try_from_slice(id_key).map_err(|_| Error::InvalidSnapshot)?;
    let mac_key = ente_core::crypto::kdf::hkdf_sha256(&master, "ente.auth.autofill.id.v1");
    let opaque_codes = codes
        .into_iter()
        .map(|(raw_id, record)| {
            let mac = ente_core::crypto::hash::hmac_sha256(mac_key.as_bytes(), raw_id.as_bytes())
                .map_err(|_| Error::InvalidSnapshot)?;
            Ok((hex::encode(mac), record))
        })
        .collect::<Result<Vec<_>>>()?;
    let mut websites = HashMap::new();
    let (snapshot, _) = crate::code::snapshot_with_websites(opaque_codes, |id, hosts| {
        websites.insert(id, hosts);
    });
    let mut payload = Payload::new(snapshot, time_offset_ms, logged_in);
    payload.websites = websites;
    let identities = payload.quicktype_identities(hide_account_labels);
    Ok(Bundle {
        payload: payload.encode()?,
        identities,
    })
}

impl Payload {
    fn domains(&self, entry: &Entry) -> impl Iterator<Item = String> + '_ {
        let websites = self.websites.get(&entry.id);
        let fallback = if websites.is_none() {
            normalized_domain(&entry.issuer)
        } else {
            None
        };
        websites.into_iter().flatten().cloned().chain(fallback)
    }

    pub fn quicktype_identities(&self, hide_account_labels: bool) -> Vec<DomainIdentity> {
        let mut identities: Vec<DomainIdentity> = Vec::new();
        let mut by_domain: HashMap<String, usize> = HashMap::new();
        for entry in &self.snapshot.entries {
            for domain in self.domains(entry) {
                if hide_account_labels {
                    if let Some(&idx) = by_domain.get(&domain) {
                        identities[idx].id = None;
                        continue;
                    }
                    by_domain.insert(domain.clone(), identities.len());
                }
                let label = if hide_account_labels || entry.account.is_empty() {
                    domain.clone()
                } else {
                    entry.account.clone()
                };
                identities.push(DomainIdentity {
                    id: Some(entry.id.clone()),
                    domain,
                    label,
                });
            }
        }
        identities
    }

    pub fn partition<H: AsRef<str>>(&self, query: &str, hosts: &[H]) -> (Vec<&Entry>, Vec<&Entry>) {
        let mut ranked_hosts: Vec<String> = Vec::new();
        for host in hosts {
            if let Some(normalized) = normalized_domain(host.as_ref())
                && !ranked_hosts.contains(&normalized)
            {
                ranked_hosts.push(normalized);
            }
        }

        let query = query.trim().to_lowercase();
        let words: Vec<&str> = query.split_whitespace().collect();
        let mut suggested = Vec::new();
        let mut others = Vec::new();
        for entry in &self.snapshot.entries {
            let issuer = entry.issuer.to_lowercase();
            let account = entry.account.to_lowercase();
            if !words
                .iter()
                .all(|word| issuer.contains(word) || account.contains(word))
            {
                continue;
            }
            let rank = self
                .domains(entry)
                .filter_map(|domain| host_match_rank(&domain, &ranked_hosts))
                .min();
            if let Some(rank) = rank {
                suggested.push((rank, entry));
            } else {
                others.push(entry);
            }
        }
        suggested.sort_by_key(|(rank, _)| *rank);
        (
            suggested.into_iter().map(|(_, entry)| entry).collect(),
            others,
        )
    }
}

#[cfg(feature = "vault")]
pub fn website_host(input: &str) -> Option<String> {
    let input = input.trim();
    if input.contains(['\\', '\n', '\r', '\t']) {
        return None;
    }
    let rest = match input.split_once("://") {
        Some((scheme, rest))
            if scheme.eq_ignore_ascii_case("https") || scheme.eq_ignore_ascii_case("http") =>
        {
            rest
        }
        Some(_) => return None,
        None => input,
    };
    let authority = rest.split(['/', '?', '#']).next()?;
    if authority.is_empty() || authority.contains(['@', '%']) {
        return None;
    }
    let url = url::Url::parse(&format!("https://{authority}")).ok()?;
    let domain = url.domain()?;
    normalized_domain(domain)
}

#[cfg(feature = "vault")]
pub(crate) fn deserialize_websites<'de, D: serde::Deserializer<'de>>(
    deserializer: D,
) -> std::result::Result<Vec<String>, D::Error> {
    let value = serde_json::Value::deserialize(deserializer)?;
    let mut websites = Vec::new();
    if let serde_json::Value::Array(values) = value {
        for value in values {
            if let Some(host) = value.as_str().and_then(normalized_domain)
                && !websites.contains(&host)
            {
                websites.push(host);
            }
        }
    }
    Ok(websites)
}

fn normalized_domain(issuer: &str) -> Option<String> {
    let trimmed = issuer.trim();
    let host = trimmed
        .strip_suffix('.')
        .unwrap_or(trimmed)
        .to_ascii_lowercase();
    if host.len() > 253 || host.parse::<std::net::Ipv4Addr>().is_ok() {
        return None;
    }
    let mut labels = host.split('.');
    let mut count = 0usize;
    for label in &mut labels {
        if label.is_empty()
            || label.len() > 63
            || label.starts_with('-')
            || label.ends_with('-')
            || !label
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b == b'-')
        {
            return None;
        }
        count += 1;
    }
    (count >= 2).then_some(host)
}

pub fn service_host(service_identifier: &str, is_url: bool) -> Option<String> {
    let host = if is_url {
        let (_, rest) = service_identifier.trim().split_once("://")?;
        let authority = rest.split(['/', '?', '#']).next()?;
        let host_port = authority.rsplit_once('@').map_or(authority, |(_, h)| h);
        if host_port.starts_with('[') {
            return None;
        }
        host_port.split(':').next()?
    } else {
        service_identifier
    };
    normalized_domain(host)
}

type HostMatchRank = (usize, bool, Reverse<usize>);

fn host_match_rank(domain: &str, ranked_hosts: &[String]) -> Option<HostMatchRank> {
    ranked_hosts
        .iter()
        .enumerate()
        .filter_map(|(host_idx, host)| {
            if host == domain {
                Some((host_idx, false, Reverse(domain.len())))
            } else if host.len() > domain.len()
                && host.ends_with(domain)
                && host.as_bytes()[host.len() - domain.len() - 1] == b'.'
            {
                Some((host_idx, true, Reverse(domain.len())))
            } else {
                None
            }
        })
        .min()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::codes::{Algorithm, Generator};

    fn sample_snapshot() -> Snapshot {
        Snapshot {
            entries: vec![
                Entry {
                    id: "1".into(),
                    issuer: "github.com".into(),
                    account: "alice@example.com".into(),
                    secret: b"12345678901234567890".to_vec().into(),
                    generator: Generator::Totp {
                        algorithm: Algorithm::Sha1,
                        digits: 6,
                        period: 30,
                    },
                    pinned: false,
                    tags: vec![],
                },
                Entry {
                    id: "2".into(),
                    issuer: "Steam".into(),
                    account: "".into(),
                    secret: b"12345678901234567890".to_vec().into(),
                    generator: Generator::Steam,
                    pinned: true,
                    tags: vec![],
                },
                Entry {
                    id: "3".into(),
                    issuer: "bad..host".into(),
                    account: "bob".into(),
                    secret: b"12345678901234567890".to_vec().into(),
                    generator: Generator::Totp {
                        algorithm: Algorithm::Sha1,
                        digits: 6,
                        period: 30,
                    },
                    pinned: false,
                    tags: vec![],
                },
            ],
        }
    }

    #[test]
    fn payload_round_trips_and_applies_clock_offset() {
        let payload = Payload::new(sample_snapshot(), 30_000, true);
        let encoded = payload.encode().unwrap();
        assert!(!std::str::from_utf8(&encoded).unwrap().contains("websites"));
        let decoded = Payload::decode(&encoded).unwrap();
        assert_eq!(decoded, payload);
        // At 29s + 30s offset = 59s, TOTP for RFC 6238 test secret is 287082, Steam is PV9M4.
        assert_eq!(decoded.code("1", 29_000).as_deref(), Some("287082"));
        assert_eq!(decoded.code("2", 29_000).as_deref(), Some("PV9M4"));
        // Negative offset pulling time below zero returns None rather than wrapping.
        let negative = Payload::new(sample_snapshot(), -60_000, false);
        assert_eq!(negative.code("1", 10_000), None);
        assert!(Payload::decode(br#"{"v":2,"snapshot":{"entries":[]}}"#).is_err());
    }

    #[test]
    fn extracts_quicktype_domain_identities_for_unlocked_and_locked_modes() {
        let mut snapshot = sample_snapshot();
        snapshot.entries.push(Entry {
            id: "4".into(),
            issuer: "login.github.com".into(),
            account: "carol@example.com".into(),
            secret: b"12345678901234567890".to_vec().into(),
            generator: Generator::Totp {
                algorithm: Algorithm::Sha1,
                digits: 6,
                period: 30,
            },
            pinned: false,
            tags: vec![],
        });
        snapshot.entries.push(Entry {
            id: "5".into(),
            issuer: "GitHub.com".into(),
            account: "dave@example.com".into(),
            secret: b"12345678901234567890".to_vec().into(),
            generator: Generator::Totp {
                algorithm: Algorithm::Sha1,
                digits: 6,
                period: 30,
            },
            pinned: false,
            tags: vec![],
        });

        let payload = Payload::new(snapshot, 0, true);
        assert_eq!(
            payload.quicktype_identities(false),
            vec![
                DomainIdentity {
                    id: Some("1".into()),
                    domain: "github.com".into(),
                    label: "alice@example.com".into(),
                },
                DomainIdentity {
                    id: Some("4".into()),
                    domain: "login.github.com".into(),
                    label: "carol@example.com".into(),
                },
                DomainIdentity {
                    id: Some("5".into()),
                    domain: "github.com".into(),
                    label: "dave@example.com".into(),
                },
            ]
        );

        assert_eq!(
            payload.quicktype_identities(true),
            vec![
                DomainIdentity {
                    id: None,
                    domain: "github.com".into(),
                    label: "github.com".into(),
                },
                DomainIdentity {
                    id: Some("4".into()),
                    domain: "login.github.com".into(),
                    label: "login.github.com".into(),
                },
            ]
        );
    }

    #[test]
    fn extracts_normalized_service_hosts() {
        assert_eq!(
            service_host("https://user@login.github.com:8443/session?next=/", true).as_deref(),
            Some("login.github.com")
        );
        assert_eq!(
            service_host("https://accounts.example.co.uk./login", true).as_deref(),
            Some("accounts.example.co.uk")
        );
        assert_eq!(
            service_host("Portal.Bank.com.au.", false).as_deref(),
            Some("portal.bank.com.au")
        );
        assert_eq!(service_host("localhost", false), None);
        assert_eq!(service_host("github.com", true), None);
        assert_eq!(service_host("https://[::1]:8443/", true), None);
        assert_eq!(service_host("bad..host", false), None);
    }

    #[test]
    fn filters_and_orders_exact_domain_boundaries() {
        let mut snapshot = sample_snapshot();
        snapshot.entries.push(Entry {
            id: "4".into(),
            issuer: "login.github.com".into(),
            account: "carol@example.com".into(),
            secret: b"12345678901234567890".to_vec().into(),
            generator: Generator::Totp {
                algorithm: Algorithm::Sha1,
                digits: 6,
                period: 30,
            },
            pinned: false,
            tags: vec![],
        });
        snapshot.entries.push(Entry {
            id: "5".into(),
            issuer: "GitHub".into(),
            account: "brand@example.com".into(),
            secret: b"12345678901234567890".to_vec().into(),
            generator: Generator::Totp {
                algorithm: Algorithm::Sha1,
                digits: 6,
                period: 30,
            },
            pinned: false,
            tags: vec![],
        });

        let mut payload = Payload::new(snapshot, 0, true);
        let (suggested, others) = payload.partition("", &["login.github.com"]);
        assert_eq!(
            suggested.iter().map(|e| e.id.as_str()).collect::<Vec<_>>(),
            ["4", "1"]
        );
        assert_eq!(
            others.iter().map(|e| e.id.as_str()).collect::<Vec<_>>(),
            ["2", "3", "5"]
        );

        let (suggested, others) = payload.partition("", &["github.com"]);
        assert_eq!(
            suggested.iter().map(|e| e.id.as_str()).collect::<Vec<_>>(),
            ["1"]
        );
        assert!(others.iter().any(|e| e.id == "4"));

        let (suggested, others) = payload.partition("", &["git-hub.com"]);
        assert!(suggested.is_empty());
        assert_eq!(others.len(), 5);

        let (suggested, _) = payload.partition("", &["foo.github.io"]);
        assert!(suggested.is_empty());

        let (suggested, _) = payload.partition("", &["github.io"]);
        assert!(suggested.is_empty());

        let (suggested, _) = payload.partition("", &["evilgithub.com"]);
        assert!(suggested.is_empty());

        payload.snapshot.entries.push(Entry {
            id: "6".into(),
            issuer: "foo.github.io".into(),
            account: "tenant@example.com".into(),
            secret: b"12345678901234567890".to_vec().into(),
            generator: Generator::Totp {
                algorithm: Algorithm::Sha1,
                digits: 6,
                period: 30,
            },
            pinned: false,
            tags: vec![],
        });
        let (suggested, _) = payload.partition("", &["bar.github.io"]);
        assert!(suggested.is_empty());

        let (suggested, others) = payload.partition("github", &["login.github.com"]);
        assert_eq!(
            suggested.iter().map(|e| e.id.as_str()).collect::<Vec<_>>(),
            ["4", "1"]
        );
        assert_eq!(
            others.iter().map(|e| e.id.as_str()).collect::<Vec<_>>(),
            ["5", "6"]
        );
    }

    #[cfg(feature = "vault")]
    #[test]
    fn website_host_keeps_only_the_normalized_host() {
        for (input, expected) in [
            (" Login.Example.co.uk. ", "login.example.co.uk"),
            (
                "https://LOGIN.Example.co.uk:8443/a?b=c#d",
                "login.example.co.uk",
            ),
            ("http://bücher.example", "xn--bcher-kva.example"),
            ("example.com/login", "example.com"),
        ] {
            assert_eq!(website_host(input).as_deref(), Some(expected), "{input}");
        }
        for input in [
            "",
            "GitHub",
            "*.example.com",
            "not a.site",
            "bad..example",
            "-bad.example",
            "https:///example.com",
            "ftp://example.com",
            "https://example.com@evil.example",
            "me@example.com",
            "example.com:port",
            "127.0.0.1",
            "https://[::1]/",
            "https://example.com\\@evil.example",
            "https://exa\nmple.com",
        ] {
            assert_eq!(website_host(input), None, "{input}");
        }
    }

    #[cfg(feature = "vault")]
    #[test]
    fn websites_drive_quicktype_and_picker_without_changing_the_watch_or_search() {
        let record = |issuer: &str, websites: &str| {
            let display = format!(r#"{{"websites":{websites}}}"#);
            format!(
                r#""otpauth://totp/{issuer}:alice?secret=MY&codeDisplay={}""#,
                urlencoding::encode(&display)
            )
        };
        let records = [
            record(
                "old.example",
                r#"["Login.Example.","login.example",null,42,"bad","example.org"]"#,
            ),
            record("Brand", r#"["example.org","app.example.org"]"#),
            record("fallback.example", r#""invalid""#),
            record("Other", "null"),
        ];
        let codes = || {
            records
                .iter()
                .enumerate()
                .map(|(i, uri)| (i.to_string(), uri.as_str()))
        };
        let bundle = build_bundle(codes(), 0, false, &[1; 32], false).unwrap();
        let payload = Payload::decode(&bundle.payload).unwrap();
        assert_eq!(payload.snapshot.entries.len(), 4);
        assert_eq!(
            bundle
                .identities
                .iter()
                .map(|i| i.domain.as_str())
                .collect::<Vec<_>>(),
            [
                "login.example",
                "example.org",
                "example.org",
                "app.example.org",
                "fallback.example"
            ]
        );
        assert_eq!(bundle.identities[0].id, bundle.identities[1].id);
        assert_eq!(bundle.identities[0].label, "alice");
        let locked = payload.quicktype_identities(true);
        assert_eq!(locked.len(), 4);
        assert!(locked.iter().all(|i| i.label == i.domain));
        assert!(locked[0].id.is_some());
        assert!(locked[1].id.is_none());

        let (suggested, _) = payload.partition("", &["app.example.org", "login.example"]);
        assert_eq!(
            suggested
                .iter()
                .map(|e| e.issuer.as_str())
                .collect::<Vec<_>>(),
            ["Brand", "old.example"]
        );
        for host in ["old.example", "notexample.org", "example.org.evil"] {
            assert!(payload.partition("", &[host]).0.is_empty());
        }
        let (suggested, others) = payload.partition("example.org", &["example.org"]);
        assert!(suggested.is_empty() && others.is_empty());
        let (watch, omitted) = crate::code::snapshot(codes());
        assert!(omitted.is_empty());
        assert!(
            !serde_json::to_string(&watch)
                .unwrap()
                .contains("example.org")
        );
    }

    #[cfg(feature = "vault")]
    #[test]
    fn builds_bundle_with_opaque_hmac_ids_and_offset() {
        let codes = [
            (
                r#"["account:1",7,"github.com","alice@example.com"]"#.to_owned(),
                r#""otpauth://totp/github.com:alice?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&issuer=github.com""#,
            ),
            (
                r#"["account:1",8,"Steam","bob"]"#.to_owned(),
                r#""otpauth://steam/bob?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ""#,
            ),
            (
                r#"["account:1",9,"hotp","c"]"#.to_owned(),
                r#""otpauth://hotp/c?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&counter=1""#,
            ),
        ];
        let key = [0x11u8; 32];
        let bundle = build_bundle(codes.iter().cloned(), 30_000, true, &key, false).unwrap();
        assert_eq!(bundle.identities.len(), 1);
        let id = bundle.identities[0].id.as_ref().unwrap();
        assert_eq!(id.len(), 64);
        assert!(id.bytes().all(|b| b.is_ascii_hexdigit()));
        assert!(!id.contains("github") && !id.contains("alice") && !id.contains("account"));
        assert_eq!(bundle.identities[0].domain, "github.com");
        assert_eq!(bundle.identities[0].label, "alice");

        let payload = Payload::decode(&bundle.payload).unwrap();
        assert!(payload.logged_in);
        assert_eq!(payload.time_offset_ms, 30_000);
        assert_eq!(payload.snapshot.entries.len(), 2);
        assert_eq!(payload.code(id, 29_000).as_deref(), Some("287082"));
        let steam_id = &payload.snapshot.entries[1].id;
        assert_eq!(payload.code(steam_id, 29_000).as_deref(), Some("PV9M4"));

        let different_key =
            build_bundle(codes.iter().cloned(), 30_000, true, &[0x22u8; 32], false).unwrap();
        assert_ne!(different_key.identities[0].id, bundle.identities[0].id);
        assert!(build_bundle(codes, 30_000, true, &[0u8; 16], false).is_err());
    }
}
