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
    pub id: String,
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
) -> Result<Bundle> {
    let (snapshot, _) = crate::code::snapshot(codes);
    let identities = quicktype_identities(&snapshot);
    let payload = Payload::new(snapshot, time_offset_ms, logged_in).encode()?;
    Ok(Bundle {
        payload,
        identities,
    })
}

pub fn quicktype_identities(snapshot: &Snapshot) -> Vec<DomainIdentity> {
    snapshot
        .entries
        .iter()
        .filter_map(|entry| {
            let domain = normalized_domain(&entry.issuer)?;
            let label = if entry.account.is_empty() {
                entry.issuer.clone()
            } else {
                entry.account.clone()
            };
            Some(DomainIdentity {
                id: entry.id.clone(),
                domain,
                label,
            })
        })
        .collect()
}

fn normalized_domain(issuer: &str) -> Option<String> {
    let host = issuer.trim().to_ascii_lowercase();
    let mut labels = host.split('.');
    let mut count = 0usize;
    for label in &mut labels {
        if label.is_empty()
            || label.starts_with('-')
            || label.ends_with('-')
            || !label.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-')
        {
            return None;
        }
        count += 1;
    }
    (count >= 2).then_some(host)
}

pub fn site_name(service_identifier: &str, is_url: bool) -> Option<String> {
    let host = if is_url {
        let (_, rest) = service_identifier.trim().split_once("://")?;
        let authority = rest.split(['/', '?', '#']).next()?;
        let host_port = authority.rsplit_once('@').map_or(authority, |(_, h)| h);
        if host_port.starts_with('[') {
            return None;
        }
        host_port.split(':').next()?
    } else {
        service_identifier.trim()
    };

    let lower = host.to_lowercase();
    let mut labels: Vec<&str> = lower.split('.').filter(|label| !label.is_empty()).collect();
    if labels.len() >= 3
        && labels.last().is_some_and(|tld| tld.chars().count() == 2)
        && matches!(
            labels[labels.len() - 2],
            "ac" | "co" | "com" | "edu" | "gov" | "net" | "org"
        )
    {
        labels.pop();
    }
    if labels.len() < 2 {
        return None;
    }
    let normalized = normalize_alnum(labels[labels.len() - 2]);
    (!normalized.is_empty()).then_some(normalized)
}

pub fn matches_site(issuer: &str, site: &str) -> bool {
    let site = normalize_alnum(site);
    if site.is_empty() {
        return false;
    }
    normalize_alnum(issuer) == site || site_name(issuer, false).as_deref() == Some(site.as_str())
}

pub fn filter_entries<'a>(
    entries: &'a [Entry],
    query: &str,
    site: Option<&str>,
) -> (Vec<&'a Entry>, Vec<&'a Entry>) {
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
        if site.is_some_and(|site| matches_site(&entry.issuer, site)) {
            suggested.push(entry);
        } else {
            others.push(entry);
        }
    }
    (suggested, others)
}

fn normalize_alnum(value: &str) -> String {
    value
        .to_lowercase()
        .chars()
        .filter(|ch| ch.is_alphanumeric())
        .collect()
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
    fn extracts_quicktype_domain_identities() {
        let identities = quicktype_identities(&sample_snapshot());
        assert_eq!(
            identities,
            vec![DomainIdentity {
                id: "1".into(),
                domain: "github.com".into(),
                label: "alice@example.com".into(),
            }]
        );
    }

    #[test]
    fn parses_sites_including_two_part_country_domains() {
        assert_eq!(
            site_name("https://login.github.com:8443/session?next=/", true).as_deref(),
            Some("github")
        );
        assert_eq!(
            site_name("https://accounts.example.co.uk/login", true).as_deref(),
            Some("example")
        );
        assert_eq!(
            site_name("portal.bank.com.au", false).as_deref(),
            Some("bank")
        );
        assert_eq!(site_name("localhost", false), None);
        assert_eq!(site_name("github.com", true), None);
    }

    #[test]
    fn filters_and_partitions_by_site_and_query() {
        let snapshot = sample_snapshot();
        let (suggested, others) = filter_entries(&snapshot.entries, "", Some("github"));
        assert_eq!(
            suggested.iter().map(|e| e.id.as_str()).collect::<Vec<_>>(),
            ["1"]
        );
        assert_eq!(
            others.iter().map(|e| e.id.as_str()).collect::<Vec<_>>(),
            ["2", "3"]
        );

        let (suggested, others) = filter_entries(&snapshot.entries, "steam", Some("github"));
        assert!(suggested.is_empty());
        assert_eq!(
            others.iter().map(|e| e.id.as_str()).collect::<Vec<_>>(),
            ["2"]
        );

        let (suggested, others) = filter_entries(&snapshot.entries, "github alice", Some("github"));
        assert_eq!(
            suggested.iter().map(|e| e.id.as_str()).collect::<Vec<_>>(),
            ["1"]
        );
        assert!(others.is_empty());
    }

    #[test]
    fn site_matching_rejects_lookalikes_and_allows_subdomains() {
        assert!(matches_site("github.com", "github"));
        assert!(matches_site("login.github.com", "github"));
        assert!(matches_site("GitHub", "github"));
        assert!(!matches_site("github-login.com", "github"));
        assert!(!matches_site("pineapple.com", "apple"));
        assert!(!matches_site("enterprise", "ente"));
    }

    #[cfg(feature = "vault")]
    #[test]
    fn builds_bundle_from_records_and_offset() {
        let codes = [
            (
                "1".to_owned(),
                r#""otpauth://totp/github.com:alice?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&issuer=github.com""#,
            ),
            (
                "2".to_owned(),
                r#""otpauth://steam/bob?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ""#,
            ),
            (
                "3".to_owned(),
                r#""otpauth://hotp/c?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&counter=1""#,
            ),
        ];
        let bundle = build_bundle(codes, 30_000, true).unwrap();
        assert_eq!(
            bundle.identities,
            vec![DomainIdentity {
                id: "1".into(),
                domain: "github.com".into(),
                label: "alice".into(),
            }]
        );
        let payload = Payload::decode(&bundle.payload).unwrap();
        assert!(payload.logged_in);
        assert_eq!(payload.time_offset_ms, 30_000);
        assert_eq!(payload.snapshot.entries.len(), 2);
        assert_eq!(payload.code("1", 29_000).as_deref(), Some("287082"));
        assert_eq!(payload.code("2", 29_000).as_deref(), Some("PV9M4"));
    }
}
