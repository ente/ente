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
}

impl Payload {
    pub const VERSION: u8 = 1;

    pub fn new(snapshot: Snapshot, time_offset_ms: i64, logged_in: bool) -> Self {
        Self {
            v: Self::VERSION,
            time_offset_ms,
            logged_in,
            snapshot,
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
    let (snapshot, _) = crate::code::snapshot(opaque_codes);
    let identities = quicktype_identities(&snapshot, hide_account_labels);
    let payload = Payload::new(snapshot, time_offset_ms, logged_in).encode()?;
    Ok(Bundle {
        payload,
        identities,
    })
}

pub fn quicktype_identities(snapshot: &Snapshot, hide_account_labels: bool) -> Vec<DomainIdentity> {
    if !hide_account_labels {
        return snapshot
            .entries
            .iter()
            .filter_map(|entry| {
                let domain = normalized_domain(&entry.issuer)?;
                let label = if entry.account.is_empty() {
                    domain.clone()
                } else {
                    entry.account.clone()
                };
                Some(DomainIdentity {
                    id: Some(entry.id.clone()),
                    domain,
                    label,
                })
            })
            .collect();
    }

    let mut identities: Vec<DomainIdentity> = Vec::new();
    let mut by_domain: HashMap<String, usize> = HashMap::new();
    for entry in &snapshot.entries {
        let Some(domain) = normalized_domain(&entry.issuer) else {
            continue;
        };
        if let Some(&idx) = by_domain.get(&domain) {
            identities[idx].id = None;
        } else {
            by_domain.insert(domain.clone(), identities.len());
            identities.push(DomainIdentity {
                id: Some(entry.id.clone()),
                label: domain.clone(),
                domain,
            });
        }
    }
    identities
}

fn normalized_domain(issuer: &str) -> Option<String> {
    let trimmed = issuer.trim();
    let host = trimmed
        .strip_suffix('.')
        .unwrap_or(trimmed)
        .to_ascii_lowercase();
    let mut labels = host.split('.');
    let mut count = 0usize;
    for label in &mut labels {
        if label.is_empty()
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

pub fn filter_entries<'a, H: AsRef<str>>(
    entries: &'a [Entry],
    query: &str,
    hosts: &[H],
) -> (Vec<&'a Entry>, Vec<&'a Entry>) {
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
    for entry in entries {
        let issuer = entry.issuer.to_lowercase();
        let account = entry.account.to_lowercase();
        if !words
            .iter()
            .all(|word| issuer.contains(word) || account.contains(word))
        {
            continue;
        }
        let rank = normalized_domain(&entry.issuer)
            .and_then(|domain| host_match_rank(&domain, &ranked_hosts));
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

        assert_eq!(
            quicktype_identities(&snapshot, false),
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
            quicktype_identities(&snapshot, true),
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

        let (suggested, others) = filter_entries(&snapshot.entries, "", &["login.github.com"]);
        assert_eq!(
            suggested.iter().map(|e| e.id.as_str()).collect::<Vec<_>>(),
            ["4", "1"]
        );
        assert_eq!(
            others.iter().map(|e| e.id.as_str()).collect::<Vec<_>>(),
            ["2", "3", "5"]
        );

        let (suggested, others) = filter_entries(&snapshot.entries, "", &["github.com"]);
        assert_eq!(
            suggested.iter().map(|e| e.id.as_str()).collect::<Vec<_>>(),
            ["1"]
        );
        assert!(others.iter().any(|e| e.id == "4"));

        let (suggested, others) = filter_entries(&snapshot.entries, "", &["git-hub.com"]);
        assert!(suggested.is_empty());
        assert_eq!(others.len(), 5);

        let (suggested, _) = filter_entries(&snapshot.entries, "", &["foo.github.io"]);
        assert!(suggested.is_empty());

        let (suggested, _) = filter_entries(&snapshot.entries, "", &["github.io"]);
        assert!(suggested.is_empty());

        let (suggested, _) = filter_entries(&snapshot.entries, "", &["evilgithub.com"]);
        assert!(suggested.is_empty());

        snapshot.entries.push(Entry {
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
        let (suggested, _) = filter_entries(&snapshot.entries, "", &["bar.github.io"]);
        assert!(suggested.is_empty());

        let (suggested, others) =
            filter_entries(&snapshot.entries, "github", &["login.github.com"]);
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
