use ente_auth::autofill;

pub struct AutoFillCode {
    pub id: String,
    pub record: String,
}

pub struct AutoFillIdentity {
    pub id: String,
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
) -> Result<AutoFillBundle, String> {
    let (snapshot, _) = ente_auth::code::snapshot(
        codes
            .iter()
            .map(|code| (code.id.clone(), code.record.as_str())),
    );
    let identities = autofill::quicktype_identities(&snapshot)
        .into_iter()
        .map(|identity| AutoFillIdentity {
            id: identity.id,
            domain: identity.domain,
            label: identity.label,
        })
        .collect();
    let payload = autofill::Payload::new(snapshot, time_offset_ms, logged_in)
        .encode()
        .map_err(|error| error.to_string())?;
    Ok(AutoFillBundle {
        payload,
        identities,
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
                    r#""otpauth://totp/github.com:alice?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&issuer=github.com""#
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
        ];
        let bundle = build_autofill_bundle(codes, 30_000, true).unwrap();
        assert_eq!(bundle.identities.len(), 1);
        assert_eq!(bundle.identities[0].id, "1");
        assert_eq!(bundle.identities[0].domain, "github.com");
        assert_eq!(bundle.identities[0].label, "alice");

        let payload = autofill::Payload::decode(&bundle.payload).unwrap();
        assert!(payload.logged_in);
        assert_eq!(payload.time_offset_ms, 30_000);
        assert_eq!(payload.snapshot.entries.len(), 3);
        assert_eq!(payload.code("1", 29_000).as_deref(), Some("287082"));
        assert_eq!(payload.code("2", 29_000).as_deref(), Some("PV9M4"));
        assert_eq!(payload.code("4", 29_000).as_deref(), Some("812658"));
    }
}
