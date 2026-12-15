use ente_auth::autofill;
use flutter_rust_bridge::frb;

#[frb(sync)]
pub fn website_host(input: String) -> Option<String> {
    autofill::website_host(&input)
}

#[frb(sync)]
pub fn normalize_domains(domains: Vec<String>) -> Vec<String> {
    autofill::normalize_domains(domains)
}

#[derive(Clone)]
pub struct AutoFillCode {
    pub id: String,
    pub record: String,
}

pub struct AutoFillIdentity {
    pub id: Option<String>,
    pub domain: String,
    pub label: String,
}

pub struct AutoFillBundle {
    pub payload: Vec<u8>,
    pub identities: Vec<AutoFillIdentity>,
}

pub fn build_autofill_bundle(
    codes: Vec<AutoFillCode>,
    time_offset_ms: i64,
    logged_in: bool,
    id_key: Vec<u8>,
    hide_account_labels: bool,
) -> Result<AutoFillBundle, String> {
    let bundle = autofill::build_bundle(
        codes
            .iter()
            .map(|code| (code.id.clone(), code.record.as_str())),
        time_offset_ms,
        logged_in,
        &id_key,
        hide_account_labels,
    )
    .map_err(|error| error.to_string())?;
    Ok(AutoFillBundle {
        payload: bundle.payload,
        identities: bundle
            .identities
            .into_iter()
            .map(|identity| AutoFillIdentity {
                id: identity.id,
                domain: identity.domain,
                label: identity.label,
            })
            .collect(),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn builds_autofill_bundle_with_identities_and_offset() {
        let codes = vec![
            AutoFillCode {
                id: "1".into(),
                record:
                    r#"{"rawData":"otpauth://totp/GitHub:alice?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ","display":{"websites":["github.com"]}}"#
                        .into(),
            },
            AutoFillCode {
                id: "2".into(),
                record: r#""otpauth://steam/bob?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ""#.into(),
            },
            AutoFillCode {
                id: "3".into(),
                record: r#""otpauth://hotp/c?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&counter=1""#
                    .into(),
            },
            AutoFillCode {
                id: "4".into(),
                record: r#""otpauth://totp/Single?secret=A""#.into(),
            },
            AutoFillCode {
                id: "5".into(),
                record:
                    r#"{"rawData":"otpauth://totp/GitHub:bob?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ","display":{"websites":["github.com"]}}"#
                        .into(),
            },
        ];
        let key = vec![0x33u8; 32];
        let bundle =
            build_autofill_bundle(codes.clone(), 30_000, true, key.clone(), false).unwrap();
        assert_eq!(bundle.identities.len(), 2);
        let first_id = bundle.identities[0].id.as_ref().unwrap();
        assert_ne!(first_id, "1");
        assert_eq!(bundle.identities[0].domain, "github.com");
        assert_eq!(bundle.identities[0].label, "alice");
        assert_eq!(bundle.identities[1].domain, "github.com");
        assert_eq!(bundle.identities[1].label, "bob");

        let payload = autofill::Payload::decode(&bundle.payload).unwrap();
        assert!(payload.logged_in);
        assert_eq!(payload.time_offset_ms, 30_000);
        assert_eq!(payload.snapshot.entries.len(), 4);
        assert_eq!(payload.code(first_id, 29_000).as_deref(), Some("287082"));
        assert_eq!(
            payload
                .code(&payload.snapshot.entries[1].id, 29_000)
                .as_deref(),
            Some("PV9M4")
        );
        assert_eq!(
            payload
                .code(&payload.snapshot.entries[2].id, 29_000)
                .as_deref(),
            Some("812658")
        );

        let locked = build_autofill_bundle(codes, 30_000, true, key, true).unwrap();
        assert_eq!(locked.identities.len(), 1);
        assert_eq!(locked.identities[0].id, None);
        assert_eq!(locked.identities[0].domain, "github.com");
        assert_eq!(locked.identities[0].label, "github.com");
    }
}
