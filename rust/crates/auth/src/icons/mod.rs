mod cache;
mod catalog;

pub use cache::*;
pub use catalog::*;

use url::{Host, Url};

const RESERVED_TLDS: &[&str] = &[
    "local",
    "localhost",
    "internal",
    "arpa",
    "lan",
    "home",
    "corp",
    "intranet",
    "invalid",
    "test",
    "localdomain",
    "onion",
];

#[derive(Clone, Debug, Eq, Hash, PartialEq)]
pub struct IconHost(String);

impl IconHost {
    pub fn parse(raw: &str) -> Option<Self> {
        let trimmed = raw.trim();
        if trimmed.is_empty() || trimmed.chars().any(char::is_whitespace) || trimmed.contains('@') {
            return None;
        }

        let parsed = if trimmed.contains("://") {
            Url::parse(trimmed).ok()?
        } else {
            Url::parse(&format!("https://{trimmed}")).ok()?
        };

        if !matches!(parsed.scheme(), "http" | "https")
            || parsed.port().is_some()
            || !parsed.username().is_empty()
            || parsed.password().is_some()
        {
            return None;
        }

        let Some(Host::Domain(domain)) = parsed.host() else {
            return None;
        };
        if domain.is_empty() || domain.len() > 253 {
            return None;
        }

        let labels: Vec<&str> = domain.split('.').collect();
        if labels.len() < 2 {
            return None;
        }
        for label in &labels {
            if !is_valid_ldh_label(label) {
                return None;
            }
        }

        let tld = labels.last().copied().unwrap_or_default();
        if tld.len() < 2 || tld.bytes().all(|b| b.is_ascii_digit()) || RESERVED_TLDS.contains(&tld)
        {
            return None;
        }

        Some(Self(domain.to_owned()))
    }

    pub fn as_str(&self) -> &str {
        &self.0
    }

    pub fn into_string(self) -> String {
        self.0
    }
}

fn is_valid_ldh_label(label: &str) -> bool {
    let bytes = label.as_bytes();
    if bytes.is_empty() || bytes.len() > 63 {
        return false;
    }
    let Some((&first, rest)) = bytes.split_first() else {
        return false;
    };
    let last = rest.last().copied().unwrap_or(first);
    first.is_ascii_alphanumeric()
        && last.is_ascii_alphanumeric()
        && bytes
            .iter()
            .all(|b| b.is_ascii_alphanumeric() || *b == b'-')
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn icon_host_normalizes_and_validates() {
        assert_eq!(
            IconHost::parse("GitHub.com").unwrap().as_str(),
            "github.com"
        );
        assert_eq!(IconHost::parse("ente.io").unwrap().as_str(), "ente.io");
        assert_eq!(
            IconHost::parse("http://GitHub.com/login").unwrap().as_str(),
            "github.com"
        );
        assert_eq!(
            IconHost::parse("https://Accounts.Google.com/signin?x=1")
                .unwrap()
                .as_str(),
            "accounts.google.com"
        );
        assert_eq!(
            IconHost::parse("bücher.example").unwrap().as_str(),
            "xn--bcher-kva.example"
        );

        for invalid in [
            "",
            "   ",
            "ente",
            "example.c",
            "foo://GitHub.com",
            "ftp://example.com",
            "My Service",
            "alice@example.com",
            "https://user@example.com",
            "https://example.com:8443/login",
            "127.0.0.1",
            "[::1]",
            "service.local",
            "db.internal",
            "host.123",
        ] {
            assert_eq!(
                IconHost::parse(invalid),
                None,
                "expected None for {invalid}"
            );
        }
    }
}
