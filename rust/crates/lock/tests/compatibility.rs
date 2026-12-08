use ente_lock::{Config, SecretMethod, Verifier, new_pin_length};
use serde::Deserialize;
use serde_json::Value;
use std::collections::BTreeMap;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Fixture {
    secret: String,
    auth_method: Option<SecretMethod>,
    config: Value,
}

// Synthetic records written and read back by Dart LockScreenSettings using libsodium.
fn fixtures() -> serde_json::Result<BTreeMap<String, Fixture>> {
    serde_json::from_str(include_str!("fixtures/dart-v1.json"))
}

#[test]
fn reads_dart_lock_records() {
    let fixtures = fixtures().unwrap();
    for (name, fixture) in &fixtures {
        let parsed = Config::decode(&fixture.config.to_string()).unwrap();
        let encoded = parsed.encode().unwrap();
        assert_eq!(
            serde_json::from_str::<Value>(&encoded).unwrap(),
            fixture.config,
            "{name}"
        );
        let verifier = Verifier::from_config(&encoded).unwrap();
        assert_eq!(
            verifier
                .verify(&fixture.secret, false)
                .unwrap()
                .map(|v| v.method),
            fixture.auth_method,
            "{name}"
        );
        let other = if fixture.secret == fixtures["pin"].secret {
            &fixtures["password"].secret
        } else {
            &fixtures["pin"].secret
        };
        assert_eq!(
            verifier.verify(other, false).unwrap().map(|v| v.method),
            None,
            "{name}"
        );
    }
}

#[test]
fn older_photos_records_require_the_photos_fallback() {
    let fixture = &fixtures().unwrap()["photos"];
    let verifier = Verifier::from_config(&fixture.config.to_string()).unwrap();
    assert_eq!(
        verifier
            .verify(&fixture.secret, true)
            .unwrap()
            .map(|v| v.method),
        Some(SecretMethod::Password)
    );
    assert_eq!(
        verifier.verify("wrong", true).unwrap().map(|v| v.method),
        None
    );
}

#[test]
fn rejects_invalid_or_non_secret_records_before_derivation() {
    let config = &fixtures().unwrap()["pin"].config;
    for (field, value) in [
        ("v", 2.into()),
        ("hash", Value::Null),
        ("salt", Value::Null),
        ("memLimit", Value::Null),
        ("opsLimit", Value::Null),
        ("memLimit", (1 << 30).into()),
        ("opsLimit", 1.into()),
        ("salt", "AA==".into()),
        ("hash", "???".into()),
        ("legacyPinHash", config["hash"].clone()),
        ("method", "device".into()),
        ("method", Value::Null),
        ("pinLength", 0.into()),
    ] {
        let mut invalid = config.clone();
        invalid[field] = value;
        assert!(Config::decode(&invalid.to_string()).is_err(), "{field}");
    }
}

#[test]
fn pins_stored_without_a_length_are_four_digits() {
    let fixtures = fixtures().unwrap();
    let decode = |name: &str| Config::decode(&fixtures[name].config.to_string()).unwrap();
    assert_eq!(decode("pin").pin_length(), Some(4));
    assert_eq!(decode("password").pin_length(), None);

    let recovered = decode("switchToPin")
        .verify(&fixtures["switchToPin"].secret, false)
        .unwrap()
        .and_then(|v| v.replacement)
        .unwrap();
    assert_eq!(recovered.pin_length(), Some(4));
}

#[test]
fn new_pins_are_four_or_six_digits() {
    for invalid in ["0451045", "04a104", "٠٤٥"] {
        assert!(
            Config::with_secret(SecretMethod::Pin, invalid, 5000).is_err(),
            "{invalid}"
        );
    }
    for (secret, debug_build) in [("0451", false), ("045104", true)] {
        let length = new_pin_length(debug_build);
        assert_eq!(usize::from(length), secret.len());
        let config = Config::with_secret(SecretMethod::Pin, secret, 5000).unwrap();
        let stored = Config::decode(&config.with_auto_lock(1).encode().unwrap()).unwrap();
        assert_eq!(stored.pin_length(), Some(length));
        assert!(stored.verify(secret, false).unwrap().is_some());
    }

    let password = Config::with_secret(SecretMethod::Password, "0451", 5000).unwrap();
    assert_eq!(password.pin_length(), None);
}
