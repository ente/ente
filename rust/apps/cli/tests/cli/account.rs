use super::*;
use ente_accounts::{AccountsClient, AccountsClientConfig, signup::Signup};
use ente_core::crypto;
use mockito::Matcher;

#[test]
fn request_otp_is_independent_of_the_vault_and_reports_request_acceptance() {
    let mut server = mockito::Server::new();
    let request = server
        .mock("POST", "/users/ott")
        .match_header("x-client-package", "io.ente.auth")
        .match_body(Matcher::Json(
            json!({"email": "new@example.org", "purpose": "signup"}),
        ))
        .create();
    let home = TestHome::new();
    let output = success(
        home.command(&[
            "account",
            "request-otp",
            "--email",
            " New@Example.ORG ",
            "--host",
            &server.url(),
            "--app",
            "auth",
            "--json",
            "--no-input",
        ])
        .env("ENTE_CLI_VAULT_KEY", "invalid")
        .output()
        .unwrap(),
    );
    let value: Value = serde_json::from_slice(&output.stdout).unwrap();
    assert_eq!(
        value,
        json!({"email": "new@example.org", "host": server.url(), "app": "auth", "purpose": "create"})
    );
    assert_eq!(fs::read_dir(home.dir.path()).unwrap().count(), 0);
    request.assert();
}

#[test]
fn email_input_conflicts_and_incomplete_creation_preserve_accounts() {
    let home = TestHome::new();
    home.seed("http://localhost:1");
    let before = home.read_encrypted_vault();
    for operation in ["login", "create"] {
        let mut args = vec![
            "account",
            operation,
            "--email",
            "flag@example.org",
            "--app",
            "photos",
            "--input",
            "-",
        ];
        if operation == "create" {
            args.push("--accept-terms");
        }
        assert!(
            failure(&home.with_input(
                &args,
                br#"{"email":"input@example.org","password":" secret "}"#
            ))
            .contains("--email differs")
        );
    }
    for (input, consent, expected) in [
        (
            br#"{"email":"new@example.org","password":" secret "}"#.as_slice(),
            true,
            "requires otp",
        ),
        (
            br#"{"email":"new@example.org","password":" secret ","otp":"123456"}"#.as_slice(),
            false,
            "requires --accept-terms",
        ),
        (
            br#"{"email":"new@example.org","otp":"123456"}"#.as_slice(),
            true,
            "nonempty password",
        ),
    ] {
        let mut args = vec![
            "account",
            "create",
            "--input",
            "-",
            "--host",
            "http://localhost:1",
        ];
        if consent {
            args.push("--accept-terms");
        }
        assert!(failure(&home.with_input(&args, input)).contains(expected));
    }
    assert_eq!(home.read_encrypted_vault(), before);
}

#[tokio::test]
async fn supplied_email_codes_complete_login_without_another_request() {
    let mut server = mockito::Server::new_async().await;
    let home = TestHome::new();
    let (saved, attrs, verify) = mock_email_login(&mut server).await;
    let args = [
        "account",
        "login",
        "--app",
        "photos",
        "--host",
        &server.url(),
        "--email",
        " NEW@example.org ",
        "--input",
        "-",
        "--json",
    ];
    let missing = home.with_input(&args, br#"{"password":" secret \ud83d\ude42 "}"#);
    let error = failure(&missing);
    assert!(
        error.contains("request-otp --email EMAIL --purpose login"),
        "{error}"
    );
    let output = success(home.with_input(
        &args,
        br#"{"email":"new@EXAMPLE.org","password":" secret \ud83d\ude42 ","otp":"654321"}"#,
    ));
    let result: Value = serde_json::from_slice(&output.stdout).unwrap();
    assert_eq!(result["account"]["id"], "42");
    assert_eq!(
        home.read_vault()["accounts"][0]["identity"]["master_key"],
        saved["keys"]["master_key"]
    );
    verify.assert_async().await;
    attrs.assert_async().await;
}

#[tokio::test]
async fn creation_retry_preserves_keys_and_recovers_after_an_accepted_upload() {
    let mut server = mockito::Server::new_async().await;
    let home = TestHome::new();
    let verify = server
        .mock("POST", "/users/verify-email?pq=true")
        .with_body(json!({"id": 42, "token": b64::encode_url_safe(b"token")}).to_string())
        .create_async()
        .await;
    let empty = server
        .mock("GET", "/users/session-validity/v2")
        .with_body(r#"{"hasSetKeys":false}"#)
        .create_async()
        .await;
    let upload = server
        .mock("PUT", "/users/attributes")
        .with_status(403)
        .create_async()
        .await;
    let args = [
        "account",
        "create",
        "--host",
        &server.url(),
        "--input",
        "-",
        "--accept-terms",
        "--json",
    ];
    failure(&home.with_input(
        &args,
        br#"{"email":" New@Example.ORG ","password":" secret \ud83d\ude42 ","otp":"123456"}"#,
    ));
    let state = home.read_vault();
    let signup = &state["creations"][0]["signup"];
    assert!(state["accounts"].as_array().unwrap().is_empty());
    assert!(!state.to_string().contains(" secret 🙂 "));
    let bytes = home.read_encrypted_vault();
    assert!(
        failure(&home.with_input(&args, br#"{"email":"new@example.org","password":"wrong"}"#))
            .contains("Incorrect password")
    );
    assert_eq!(home.read_encrypted_vault(), bytes);
    empty.remove_async().await;
    upload.remove_async().await;
    let mut stored = signup["keys"]["attributes"].clone();
    assert!(stored["pqKeyAttributes"].take().is_object());
    server
        .mock("GET", "/users/session-validity/v2")
        .with_body(json!({"hasSetKeys": true, "keyAttributes": stored}).to_string())
        .create_async()
        .await;
    server
        .mock("POST", "/users/srp/setup")
        .with_status(400)
        .create_async()
        .await;
    let attrs = srp_attributes(&mut server, signup, false).await;
    let details = server
        .mock("GET", "/users/details/v2")
        .with_status(403)
        .create_async()
        .await;
    let interrupted = home.with_input(
        &args,
        br#"{"email":"new@example.org","password":" secret \ud83d\ude42 "}"#,
    );
    assert!(failure(&interrupted).contains("HTTP 403"));
    assert_eq!(home.read_vault(), state);
    details.assert_async().await;
    details.remove_async().await;
    server
        .mock("GET", "/users/details/v2")
        .with_body(r#"{"email":"new@example.org"}"#)
        .create_async()
        .await;
    let mut retry = args.to_vec();
    retry.extend(["--account", "personal"]);
    let output = success(home.with_input(
        &retry,
        br#"{"email":"new@example.org","password":" secret \ud83d\ude42 "}"#,
    ));
    let result: Value = serde_json::from_slice(&output.stdout).unwrap();
    assert_eq!(result["account"]["name"], "personal");
    let complete = home.read_vault();
    assert_eq!(
        complete["accounts"][0]["identity"]["master_key"],
        signup["keys"]["master_key"]
    );
    assert_eq!(
        complete["accounts"][0]["identity"]["secret_key"],
        signup["keys"]["secret_key"]
    );
    assert!(complete.get("creations").is_none());
    let recovery = home.json(&["account", "recovery-key", "--offline"]);
    let recovery = ente_accounts::auth::recovery_key_from_mnemonic_or_hex(
        recovery["recoveryKey"].as_str().unwrap(),
    )
    .unwrap();
    assert_eq!(
        serde_json::to_value(recovery.to_vec()).unwrap(),
        complete["accounts"][0]["identity"]["recovery_key"]
    );
    let words = home.json(&["account", "verification-id", "--offline"]);
    let registered_public_key =
        b64::decode(signup["keys"]["attributes"]["publicKey"].as_str().unwrap()).unwrap();
    assert_eq!(
        words["verificationId"],
        ente_accounts::auth::verification_id(&registered_public_key).unwrap()
    );
    verify.assert_async().await;
    verify.remove_async().await;
    attrs.assert_async().await;
    attrs.remove_async().await;

    let mut pending = complete.clone();
    pending["creations"] = state["creations"].clone();
    pending["accounts"][0]["sessions"] = json!({"auth": {"token": b"previous"}});
    home.write_vault(&pending);
    server
        .mock("GET", "/ping")
        .with_body(r#"{"message":"pong","id":"fixture"}"#)
        .create_async()
        .await;
    let attrs = srp_attributes(&mut server, signup, true).await;
    let (response, token) = login_response(&stored);
    let verify = server
        .mock("POST", "/users/verify-email?pq=true")
        .match_body(Matcher::PartialJson(json!({"ott": "654321"})))
        .with_body(response.to_string())
        .create_async()
        .await;
    let old_signup = server
        .mock("POST", "/users/logout")
        .match_header("x-client-package", "io.ente.photos")
        .match_header("x-auth-token", b64::encode_url_safe(b"token").as_str())
        .create_async()
        .await;
    let old_login = server
        .mock("POST", "/users/logout")
        .match_header("x-client-package", "io.ente.auth")
        .match_header("x-auth-token", b64::encode_url_safe(b"previous").as_str())
        .with_status(403)
        .create_async()
        .await;
    let output = success(home.with_input(
        &[
            "account",
            "login",
            "--app",
            "auth",
            "--account",
            "personal",
            "--host",
            &server.url(),
            "--input",
            "-",
        ],
        br#"{"email":"new@example.org","password":" secret \ud83d\ude42 ","otp":"654321"}"#,
    ));
    assert!(
        String::from_utf8(output.stderr)
            .unwrap()
            .contains("Could not end the previous login")
    );
    let recovered = home.read_vault();
    assert!(recovered.get("creations").is_none());
    assert_eq!(
        recovered["accounts"][0]["identity"],
        complete["accounts"][0]["identity"]
    );
    assert_eq!(
        recovered["accounts"][0]["sessions"],
        json!({"auth": {"token": token}})
    );
    verify.assert_async().await;
    old_signup.assert_async().await;
    old_login.assert_async().await;
    attrs.assert_async().await;
    let logout = server
        .mock("POST", "/users/logout")
        .match_header("x-client-package", "io.ente.auth")
        .match_header("x-auth-token", b64::encode_url_safe(&token).as_str())
        .create_async()
        .await;
    success(home.run(&["account", "logout"]));
    assert_eq!(home.read_vault(), json!({"accounts": [], "selected": null}));
    logout.assert_async().await;
}

#[cfg(unix)]
#[tokio::test]
async fn interactive_passkey_completion_saves_the_verified_account() {
    let mut server = mockito::Server::new_async().await;
    let home = TestHome::new();
    let signup = serde_json::to_value(prepared(&mut server).await).unwrap();
    let attrs = srp_attributes(&mut server, &signup, true).await;
    server
        .mock("GET", "/ping")
        .with_body(r#"{"message":"pong","id":"fixture"}"#)
        .create_async()
        .await;
    let request = server
        .mock("POST", "/users/ott")
        .match_body(Matcher::Json(
            json!({"email": "new@example.org", "purpose": "login"}),
        ))
        .create_async()
        .await;
    let verify = server
        .mock("POST", "/users/verify-email?pq=true")
        .match_body(Matcher::PartialJson(
            json!({"email": "new@example.org", "ott": "123456"}),
        ))
        .with_body(
            json!({"id": 42, "passkeySessionID": "passkey-session", "accountsUrl": "ente-cli-test://accounts"}).to_string(),
        )
        .create_async()
        .await;
    let pq_secret_key = hpke::SecretKey::generate();
    let master_key: Vec<u8> = serde_json::from_value(signup["keys"]["master_key"].clone()).unwrap();
    let mut key_attributes = signup["keys"]["attributes"].clone();
    key_attributes["pqKeyAttributes"] = json!(KeyAttributes::lock(
        &pq_secret_key,
        &Key::try_from_slice(&master_key).unwrap()
    ));
    let (response, token) = login_response(&key_attributes);
    let mut polls = Vec::new();
    for (status, response) in [(400, json!({})), (200, response)] {
        polls.push(
            server
                .mock(
                    "GET",
                    "/users/two-factor/passkeys/get-token?sessionID=passkey-session&pq=true",
                )
                .match_header("x-client-package", "io.ente.auth")
                .with_status(status)
                .with_body(response.to_string())
                .expect(1)
                .create_async()
                .await,
        );
    }
    let details = server
        .mock("GET", "/users/details/v2")
        .match_header("x-auth-token", b64::encode_url_safe(&token).as_str())
        .with_body(r#"{"email":"new@example.org"}"#)
        .create_async()
        .await;
    success(
        Command::new("python3")
            .arg(concat!(
                env!("CARGO_MANIFEST_DIR"),
                "/tests/cli/account_prompt.py"
            ))
            .arg(cli_binary())
            .args([server.url().as_str(), "new@example.org", "passkey"])
            .env("ENTE_CLI_HOME", home.dir.path())
            .env("ENTE_CLI_VAULT_KEY", b64::encode(home.key.as_bytes()))
            .output()
            .unwrap(),
    );
    let account = home.json(&["account", "view"]);
    assert_eq!(account["id"], "42");
    assert_eq!(account["apps"], json!(["auth"]));
    assert_eq!(account["selected"], true);
    assert_eq!(
        home.json(&["account", "token", "--app", "auth"]),
        json!({"token": b64::encode_url_safe(&token)})
    );
    assert_eq!(
        home.read_vault()["accounts"][0]["identity"]["master_key"],
        signup["keys"]["master_key"]
    );
    let public_key =
        b64::decode(signup["keys"]["attributes"]["publicKey"].as_str().unwrap()).unwrap();
    assert_eq!(
        home.json(&["account", "verification-id", "--offline"])["verificationId"],
        ente_accounts::auth::verification_id(
            &[public_key.as_slice(), pq_secret_key.public_key().as_bytes()].concat()
        )
        .unwrap()
    );
    attrs.assert_async().await;
    request.assert_async().await;
    verify.assert_async().await;
    details.assert_async().await;
    for poll in polls {
        poll.assert_async().await;
    }
}

fn login_response(attributes: &Value) -> (Value, Vec<u8>) {
    let public_key = b64::decode(attributes["publicKey"].as_str().unwrap()).unwrap();
    let token = [b"auth-token".as_slice(), &[7; 32]].concat();
    let encrypted = crypto::sealed::seal(
        &token,
        &crypto::PublicKey::try_from_slice(&public_key).unwrap(),
    )
    .unwrap();
    (
        json!({"id": 42, "keyAttributes": attributes, "encryptedToken": b64::encode(&encrypted)}),
        token,
    )
}

pub(super) async fn mock_email_login(
    server: &mut mockito::ServerGuard,
) -> (Value, mockito::Mock, mockito::Mock) {
    let saved = serde_json::to_value(prepared(server).await).unwrap();
    let (response, _) = login_response(&saved["keys"]["attributes"]);
    server
        .mock("GET", "/ping")
        .with_body(r#"{"message":"pong","id":"fixture"}"#)
        .create_async()
        .await;
    let attrs = srp_attributes(server, &saved, true).await;
    let verify = server
        .mock("POST", "/users/verify-email?pq=true")
        .match_body(Matcher::PartialJson(
            json!({"email": "new@example.org", "ott": "654321"}),
        ))
        .with_body(response.to_string())
        .create_async()
        .await;
    server
        .mock("GET", "/users/details/v2")
        .with_body(r#"{"email":"new@example.org"}"#)
        .create_async()
        .await;
    (saved, attrs, verify)
}

async fn prepared(server: &mut mockito::ServerGuard) -> Signup {
    let client =
        AccountsClient::new(AccountsClientConfig::new("io.ente.photos").with_origin(server.url()))
            .unwrap();
    let empty = server
        .mock("GET", "/users/session-validity/v2")
        .with_body(r#"{"hasSetKeys":false}"#)
        .create_async()
        .await;
    let signup = Signup::verified(
        "new@example.org".into(),
        serde_json::from_value(json!({"id":42,"token": b64::encode_url_safe(b"token")})).unwrap(),
    )
    .unwrap()
    .prepare(&client, " secret 🙂 ")
    .await
    .unwrap();
    empty.remove_async().await;
    signup
}

async fn srp_attributes(
    server: &mut mockito::ServerGuard,
    signup: &Value,
    email_mfa: bool,
) -> mockito::Mock {
    let keys = &signup["keys"];
    let salt: Vec<u8> = serde_json::from_value(keys["srp_salt"].clone()).unwrap();
    server.mock("GET", "/users/srp/attributes?email=new%40example.org").with_body(json!({"attributes": {
        "srpUserID": keys["srp_user_id"], "srpSalt": b64::encode(&salt), "kekSalt": keys["attributes"]["kekSalt"],
        "memLimit": keys["attributes"]["memLimit"], "opsLimit": keys["attributes"]["opsLimit"], "isEmailMFAEnabled": email_mfa
    }}).to_string()).expect_at_least(1).create_async().await
}

#[cfg(feature = "museum")]
#[test]
fn creation_enrollment_and_login_across_processes() -> ente_test_support::TestResult {
    use ente_test_support::{Museum, account_fixture::current_totp};
    let inbox = super::mail::MailInbox::new();
    let port = inbox.port.to_string();
    let env = [
        ("ENTE_SMTP_HOST", "127.0.0.1"),
        ("ENTE_SMTP_PORT", &port),
        ("ENTE_SMTP_USERNAME", ""),
        ("ENTE_SMTP_PASSWORD", ""),
        ("ENTE_SMTP_ENCRYPTION", ""),
    ];
    Museum::run_with_env(&env, |museum| {
        let origin = museum.endpoint();
        let home = TestHome::new();
        let email = format!("cli-create-{}@example.com", uuid::Uuid::new_v4());
        home.json(&[
            "account",
            "request-otp",
            "--email",
            &email,
            "--host",
            origin,
            "--app",
            "auth",
        ]);
        let read_code = || {
            let message = inbox.receive("Subject: Verification code:");
            assert!(message.contains(&format!("RCPT TO:<{email}>")));
            message
                .lines()
                .find_map(|line| line.strip_prefix("Subject: Verification code: "))
                .unwrap()
                .trim()
                .to_owned()
        };
        let input = json!({"password": " secret 🙂 ", "otp": read_code()});
        let output = success(home.with_input(
            &[
                "account",
                "create",
                "--email",
                &email,
                "--host",
                origin,
                "--app",
                "auth",
                "--input",
                "-",
                "--accept-terms",
                "--json",
            ],
            &serde_json::to_vec(&input)?,
        ));
        let created: Value = serde_json::from_slice(&output.stdout)?;
        assert_eq!(created["account"]["name"], email);
        assert_eq!(created["account"]["apps"], json!(["auth"]));
        assert_eq!(created["account"]["selected"], true);
        assert_eq!(
            home.json(&["auth", "api", "/users/details/v2"])["email"],
            email
        );
        let setup = home.json(&["account", "totp", "setup"]);
        let secret = setup["secret"].as_str().unwrap();
        assert_eq!(
            home.json(&["account", "totp", "status"]),
            json!({"totpEnabled": false})
        );
        let error = failure(&home.with_input(
            &["account", "totp", "enable", "--input", "-"],
            &serde_json::to_vec(&json!({"secret": secret, "totp": "invalid"}))?,
        ));
        assert!(error.contains("Code not accepted."));
        let output = success(home.with_input(
            &["account", "totp", "enable", "--input", "-", "--json"],
            &serde_json::to_vec(&json!({"secret": secret, "totp": current_totp(secret)?}))?,
        ));
        assert_eq!(
            serde_json::from_slice::<Value>(&output.stdout)?,
            json!({"totpEnabled": true})
        );
        assert_eq!(
            home.json(&["account", "totp", "status"]),
            json!({"totpEnabled": true})
        );
        assert!(failure(&home.run(&["account", "totp", "setup"])).contains("already enabled"));
        success(home.with_input(
            &[
                "auth",
                "api",
                "/users/email-mfa",
                "--method",
                "PUT",
                "--body",
                "-",
            ],
            br#"{"isEnabled":true}"#,
        ));
        let second = TestHome::new();
        second.json(&[
            "account",
            "request-otp",
            "--email",
            &email,
            "--host",
            origin,
            "--app",
            "auth",
            "--purpose",
            "login",
        ]);
        let code = read_code();
        let wrong_code = format!("{:06}", (code.parse::<u32>()? + 1) % 1_000_000);
        let login = [
            "account",
            "login",
            "--email",
            &email,
            "--account",
            "personal",
            "--app",
            "auth",
            "--host",
            origin,
            "--input",
            "-",
        ];
        let mut input = json!({"password": " secret 🙂 ", "otp": wrong_code});
        let error = failure(&second.with_input(&login, &serde_json::to_vec(&input)?));
        assert!(
            error.contains("Incorrect email verification code"),
            "{error}"
        );
        input["otp"] = code.into();
        input["totp"] = current_totp(secret)?.into();
        success(second.with_input(&login, &serde_json::to_vec(&input)?));
        assert_eq!(
            home.json(&["account", "recovery-key"]),
            second.json(&["account", "recovery-key", "--account", "personal"])
        );
        assert!(home.read_vault()["accounts"][0]["identity"]["pq_key_attributes"].is_object());
        assert_eq!(
            home.json(&["account", "verification-id", "--offline"]),
            second.json(&["account", "verification-id", "--account", "personal"])
        );
        assert_eq!(
            second.json(&["auth", "api", "/users/details/v2"])["email"],
            email
        );
        Ok(())
    })
}

#[test]
fn security_changes_need_confirmation_or_a_code_without_prompts() {
    let home = TestHome::new();
    for command in ["totp", "email-mfa"] {
        let error = failure(&home.run(&["account", command, "disable", "--no-input"]));
        assert!(error.contains("supply --yes"), "{error}");
    }
    let error = failure(&home.run(&[
        "account",
        "change-email",
        "--email",
        "new@example.org",
        "--no-input",
    ]));
    assert!(error.contains("supply --input"), "{error}");
    let error = failure(&home.with_input(
        &[
            "account",
            "change-email",
            "--email",
            "new@example.org",
            "--input",
            "-",
            "--no-input",
        ],
        br#"{"otp": ""}"#,
    ));
    assert!(error.contains("supply a nonempty otp"), "{error}");
}

#[cfg(feature = "museum")]
#[test]
fn security_settings_and_email_change_across_processes() -> ente_test_support::TestResult {
    use super::museum::{PASSWORD, create_account, login};
    use ente_test_support::{Museum, account_fixture::current_totp};
    let inbox = super::mail::MailInbox::new();
    let port = inbox.port.to_string();
    let env = [
        ("ENTE_SMTP_HOST", "127.0.0.1"),
        ("ENTE_SMTP_PORT", &port),
        ("ENTE_SMTP_USERNAME", ""),
        ("ENTE_SMTP_PASSWORD", ""),
        ("ENTE_SMTP_ENCRYPTION", ""),
    ];
    Museum::run_with_env(&env, |museum| {
        let origin = museum.endpoint();
        let email = format!("cli-security-{}@example.org", uuid::Uuid::new_v4());
        tokio::runtime::Runtime::new()?.block_on(create_account(origin, &email));
        let home = TestHome::new();
        login(&home, "photos", &email, &["--host", origin, "--no-input"]);
        let password_login = |email: &str| {
            TestHome::new().with_input(
                &[
                    "account",
                    "login",
                    "--app",
                    "photos",
                    "--host",
                    origin,
                    "--input",
                    "-",
                    "--no-input",
                ],
                &serde_json::to_vec(&json!({"email": email, "password": PASSWORD})).unwrap(),
            )
        };

        assert_eq!(
            home.json(&["account", "email-mfa", "status"]),
            json!({"emailMfaEnabled": false})
        );
        assert_eq!(
            home.json(&["account", "email-mfa", "enable"]),
            json!({"emailMfaEnabled": true})
        );
        assert_eq!(
            home.json(&["account", "email-mfa", "status"])["emailMfaEnabled"],
            true
        );
        assert!(failure(&password_login(&email)).contains("login requires otp"));
        assert_eq!(
            home.json(&["account", "email-mfa", "disable", "--yes", "--no-input"]),
            json!({"emailMfaEnabled": false})
        );
        success(password_login(&email));

        let secret = home.json(&["account", "totp", "setup"])["secret"]
            .as_str()
            .unwrap()
            .to_owned();
        success(home.with_input(
            &["account", "totp", "enable", "--input", "-"],
            &serde_json::to_vec(&json!({"secret": secret, "totp": current_totp(&secret)?}))?,
        ));
        assert!(failure(&password_login(&email)).contains("supply totp in --input"));
        assert_eq!(
            home.json(&["account", "totp", "disable", "--yes", "--no-input"]),
            json!({"totpEnabled": false})
        );
        assert_eq!(
            home.json(&["account", "totp", "status"]),
            json!({"totpEnabled": false})
        );
        success(password_login(&email));

        let new_email = format!("cli-changed-{}@example.org", uuid::Uuid::new_v4());
        assert_eq!(
            home.json(&[
                "account",
                "request-otp",
                "--email",
                &new_email,
                "--host",
                origin,
                "--purpose",
                "change",
            ])["purpose"],
            "change"
        );
        let message = inbox.receive("Subject: Verification code:");
        assert!(message.contains(&format!("RCPT TO:<{new_email}>")));
        let code = message
            .lines()
            .find_map(|line| line.strip_prefix("Subject: Verification code: "))
            .unwrap()
            .trim()
            .to_owned();
        let padded_email = format!(" {} ", new_email.to_uppercase());
        let change = [
            "account",
            "change-email",
            "--email",
            &padded_email,
            "--input",
            "-",
            "--no-input",
        ];
        let wrong_code = format!("{:06}", (code.parse::<u32>()? + 1) % 1_000_000);
        let error =
            failure(&home.with_input(&change, &serde_json::to_vec(&json!({"otp": wrong_code}))?));
        assert!(
            error.contains("Incorrect email verification code"),
            "{error}"
        );
        assert_eq!(home.json(&["account", "view"])["email"], email);
        let output = success(home.with_input(
            &[&change[..], &["--json"]].concat(),
            &serde_json::to_vec(&json!({"otp": code}))?,
        ));
        let changed: Value = serde_json::from_slice(&output.stdout)?;
        assert_eq!(changed["account"]["email"], new_email);
        assert_eq!(changed["account"]["name"], email);
        assert_eq!(home.json(&["account", "view"]), changed["account"]);
        assert_eq!(
            home.json(&["photos", "api", "/users/details/v2"])["email"],
            new_email
        );
        let relogin = TestHome::new();
        login(
            &relogin,
            "photos",
            &new_email,
            &["--host", origin, "--no-input"],
        );
        assert_eq!(relogin.json(&["account", "view"])["email"], new_email);
        Ok(())
    })
}

#[cfg(all(unix, feature = "museum"))]
#[test]
fn interactive_prompts_from_creation_to_email_change() -> ente_test_support::TestResult {
    use std::io::{BufRead, BufReader};

    ente_test_support::Museum::run(|museum| {
        let home = TestHome::new();
        let email = format!("cli-interactive-{}@example.org", uuid::Uuid::new_v4());
        success({
            let mut child = Command::new("python3")
                .arg(concat!(
                    env!("CARGO_MANIFEST_DIR"),
                    "/tests/cli/account_prompt.py"
                ))
                .arg(cli_binary())
                .args([museum.endpoint(), &email])
                .env("ENTE_CLI_HOME", home.dir.path())
                .env("ENTE_CLI_VAULT_KEY", b64::encode(home.key.as_bytes()))
                .stdin(Stdio::piped())
                .stdout(Stdio::piped())
                .stderr(Stdio::piped())
                .spawn()?;
            let mut stdin = child.stdin.take().unwrap();
            let mut stdout = BufReader::new(child.stdout.take().unwrap());
            let mut ready = String::new();
            stdout.read_line(&mut ready)?;
            assert_eq!(ready.trim(), "expire");
            museum.execute_sql("UPDATE temp_two_factor SET expiration_time = 1")?;
            writeln!(stdin, "expired")?;
            ready.clear();
            stdout.read_line(&mut ready)?;
            assert_eq!(ready.trim(), "code");
            let code =
                museum.query_sql("SELECT ott FROM otts ORDER BY creation_time DESC LIMIT 1")?;
            writeln!(stdin, "{code}")?;
            child.wait_with_output()?
        });
        let changed = format!("changed-{email}");
        let account = home.json(&["account", "view"]);
        assert_eq!(account["name"], email);
        assert_eq!(account["email"], changed);
        assert_eq!(
            home.json(&["account", "totp", "status"]),
            json!({"totpEnabled": false})
        );
        assert_eq!(
            home.json(&["account", "email-mfa", "status"]),
            json!({"emailMfaEnabled": false})
        );
        assert_eq!(
            home.json(&["photos", "api", "/users/details/v2"])["email"],
            changed
        );
        Ok(())
    })
}

#[cfg(all(unix, feature = "museum"))]
#[test]
fn accounts_without_srp_set_it_up_from_the_password() -> ente_test_support::TestResult {
    use ente_test_support::{
        HARDCODED_OTT, Museum,
        account_fixture::{PASSWORD, TestAccount, create_account_without_srp},
    };
    Museum::run(|museum| {
        let origin = museum.endpoint();
        let runtime = tokio::runtime::Runtime::new()?;
        let srp_rows = |account: &TestAccount| {
            museum.query_sql(&format!(
                "SELECT count(*) FROM srp_auth WHERE user_id = {}",
                account.user_id
            ))
        };

        let account = runtime.block_on(create_account_without_srp(origin, "cli-no-srp-login"))?;
        let login = |otp: Option<&str>| {
            TestHome::new().with_input(
                &[
                    "account",
                    "login",
                    "--app",
                    "photos",
                    "--host",
                    origin,
                    "--input",
                    "-",
                    "--no-input",
                ],
                &serde_json::to_vec(
                    &json!({"email": account.email, "password": PASSWORD, "otp": otp}),
                )
                .unwrap(),
            )
        };
        assert!(failure(&login(None)).contains("login requires otp"));
        TestHome::new().json(&[
            "account",
            "request-otp",
            "--email",
            &account.email,
            "--host",
            origin,
            "--purpose",
            "login",
        ]);
        success(login(Some(HARDCODED_OTT)));
        assert_eq!(srp_rows(&account)?, "1");
        success(login(None));

        let logged_in = |prefix: &str| -> ente_test_support::TestResult<(TestAccount, TestHome)> {
            let account = runtime.block_on(create_account_without_srp(origin, prefix))?;
            let home = TestHome::new();
            let id = uuid::Uuid::new_v4();
            home.write_vault(&json!({
                "selected": id,
                "accounts": [{
                    "storage_id": id, "db_key": vec![42u8; 32], "name": account.email,
                    "email": account.email, "origin": origin, "user_id": account.user_id,
                    "identity": {
                        "master_key": account.master_key, "recovery_key": account.recovery_key,
                        "secret_key": account.secret_key
                    },
                    "sessions": {"photos": {"token": b64::decode_url_safe(&account.auth_token)?}}
                }]
            }));
            assert_eq!(
                home.json(&["account", "email-mfa", "enable"]),
                json!({"emailMfaEnabled": true})
            );
            Ok((account, home))
        };
        let prompt = |home: &TestHome, account: &TestAccount, mode: &[&str]| {
            Command::new("python3")
                .arg(concat!(
                    env!("CARGO_MANIFEST_DIR"),
                    "/tests/cli/account_prompt.py"
                ))
                .arg(cli_binary())
                .args([origin, &account.email, "srp", PASSWORD])
                .args(mode)
                .env("ENTE_CLI_HOME", home.dir.path())
                .env("ENTE_CLI_VAULT_KEY", b64::encode(home.key.as_bytes()))
                .stdin(Stdio::piped())
                .stdout(Stdio::piped())
                .stderr(Stdio::piped())
                .spawn()
        };
        let status = ["account", "email-mfa", "status"];
        let disabled = json!({"emailMfaEnabled": false});

        let (account, home) = logged_in("cli-no-srp-disable")?;
        let disable = ["account", "email-mfa", "disable", "--yes", "--no-input"];
        let error = failure(&home.run(&disable));
        assert!(error.contains("set ENTE_CLI_PASSWORD"), "{error}");
        let error = failure(
            &home
                .command(&disable)
                .env("ENTE_CLI_PASSWORD", "not the password")
                .output()?,
        );
        assert!(
            error.contains("incorrect password; email verification is still enabled"),
            "{error}"
        );
        assert_eq!(home.json(&status), json!({"emailMfaEnabled": true}));
        assert_eq!(srp_rows(&account)?, "0");
        success(prompt(&home, &account, &[])?.wait_with_output()?);
        assert_eq!(home.json(&status), disabled);
        assert_eq!(srp_rows(&account)?, "1");

        let (account, home) = logged_in("cli-no-srp-race")?;
        let mut child = prompt(&home, &account, &["race"])?;
        let mut stdin = child.stdin.take().unwrap();
        let mut ready = String::new();
        std::io::BufRead::read_line(
            &mut std::io::BufReader::new(child.stdout.take().unwrap()),
            &mut ready,
        )?;
        assert_eq!(ready.trim(), "password");
        runtime.block_on(ente_accounts::security::setup_srp(
            &account.session(origin, "ente-tests")?,
            PASSWORD,
            &account.key_attributes,
        ))?;
        writeln!(stdin, "raced")?;
        success(child.wait_with_output()?);
        assert_eq!(home.json(&status), disabled);
        assert_eq!(srp_rows(&account)?, "1");
        Ok(())
    })
}

const GB: i64 = 1 << 30;

fn seed_sessions(home: &TestHome, origin: &str, sessions: Value) {
    let id = "e6b355f0-5d4d-4fc3-b32c-a6c8f52b8210";
    home.write_vault(&json!({
        "selected": id,
        "accounts": [{
            "storage_id": id, "db_key": vec![42u8; 32], "name": "fixture", "email": "fixture@example.org",
            "origin": origin, "user_id": 9007199254740993i64,
            "identity": {"master_key": vec![0u8; 32], "recovery_key": vec![0u8; 32], "secret_key": vec![0u8; 32]},
            "sessions": sessions
        }]
    }));
}

fn details_body(family: Value) -> String {
    json!({
        "email": "fixture@example.org", "usage": 3 * GB, "fileCount": 339, "sharedCollectionsCount": 2,
        "storageBonus": 10 * GB,
        "subscription": {"productID": "free", "storage": 10 * GB, "expiryTime": 4942020944746699i64,
            "originalTransactionID": "none", "paymentProvider": "", "attributes": {}},
        "familyData": family,
    })
    .to_string()
}

#[test]
fn referrals_use_only_the_cap_reported_by_museum() {
    let mut server = mockito::Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    let view = server
        .mock("GET", "/storage-bonus/referral-view")
        .with_body(
            json!({"planInfo": {"isEnabled": false, "storageInGB": 10}, "code": "EXAMPLE",
            "enableApplyCode": false, "isFamilyMember": false, "claimedStorage": 15 * GB})
            .to_string(),
        )
        .expect(8)
        .create();
    let stats = server
        .mock("GET", "/storage-bonus/details")
        .with_body(json!({"refCount": 4, "refUpgradeCount": 2, "hasAppliedCode": true}).to_string())
        .expect(8)
        .create();
    for (cap, usable) in [
        (None, None),
        (Some(0), Some(0)),
        (Some(5 * GB), Some(5 * GB)),
        (Some(20 * GB), Some(15 * GB)),
    ] {
        let mut account: Value = serde_json::from_str(&details_body(Value::Null)).unwrap();
        if let Some(cap) = cap {
            account["referralStorageCap"] = json!(cap);
        }
        let details = server
            .mock("GET", "/users/details/v2")
            .with_body(account.to_string())
            .expect(2)
            .create();
        let args = ["account", "referral", "view"];
        let mut expected = json!({"code": "EXAMPLE", "isEnabled": false, "enableApplyCode": false,
            "refCount": 4, "refUpgradeCount": 2,
            "hasAppliedCode": true, "earnedStorage": 15 * GB});
        if let Some(usable) = usable {
            expected["usableStorage"] = json!(usable);
        }
        assert_eq!(home.json(&args), expected);
        let plain = String::from_utf8(success(home.run(&args)).stdout).unwrap();
        assert!(plain.contains("Referrals       paused"));
        assert!(plain.contains("Can claim code  no"));
        assert!(!plain.contains("Changes left"));
        assert!(plain.contains("Earned          15 GB"));
        assert_eq!(plain.contains("Usable"), usable.is_some());
        details.assert();
        details.remove();
    }
    view.assert();
    stats.assert();
}

#[test]
fn family_members_cannot_change_the_shared_referral_code() {
    let mut server = mockito::Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    let mut state = home.read_vault();
    state["accounts"][0]["sessions"] = json!({"auth": {"token": [1]}, "locker": {"token": [2]}});
    home.write_vault(&state);
    let view = server
        .mock("GET", "/storage-bonus/referral-view")
        .match_header("x-client-package", "io.ente.locker")
        .with_body(
            json!({"planInfo": {"isEnabled": true, "storageInGB": 10}, "code": "ADMIN",
            "enableApplyCode": false, "isFamilyMember": true, "claimedStorage": 0})
            .to_string(),
        )
        .create();
    let change = server
        .mock("POST", "/storage-bonus/change-code")
        .expect(0)
        .create();
    assert!(
        failure(&home.run(&[
            "account", "referral", "change", "NEWCODE", "--yes", "--app", "locker"
        ]))
        .contains("only the family admin")
    );
    view.assert();
    change.assert();
}

#[test]
fn referral_changes_need_confirmation_without_prompts() {
    let home = TestHome::new();
    for verb in ["change", "claim"] {
        let error = failure(&home.run(&["account", "referral", verb, "NEWCODE", "--no-input"]));
        assert!(error.contains("supply --yes"), "{error}");
    }
}

#[test]
fn locker_usage_shows_personal_and_family_limits_with_the_locker_login() {
    let mut server = mockito::Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    assert!(failure(&home.run(&["locker", "usage"])).contains("not logged into Ente Locker"));
    seed_sessions(
        &home,
        &server.url(),
        json!({"photos": {"token": [1]}, "locker": {"token": [2]}}),
    );
    assert!(
        failure(&home.run(&["locker", "usage", "--offline"])).contains("requires network access")
    );

    for (family, files, storage, expected) in [
        (false, 25, GB, "Files    25 / 1000\nStorage  1 GB / 10 GB\n"),
        (
            true,
            120,
            5 * GB / 2,
            "Your files      25\nYour storage    1 GB\nFamily files    120 / 1000\nFamily storage  2.5 GB / 10 GB\n",
        ),
    ] {
        let usage = json!({
            "isPaid": true, "isFamily": family, "userFileCount": 25, "userStorage": GB,
            "usedFileCount": files, "fileLimit": 1000, "remainingFileCount": 1000 - files,
            "usedStorage": storage, "storageLimit": 10 * GB, "remainingStorage": 10 * GB - storage,
        });
        let request = server
            .mock("GET", "/users/locker-usage")
            .match_header("x-client-package", "io.ente.locker")
            .match_header("x-auth-token", b64::encode_url_safe(&[2]).as_str())
            .with_body(usage.to_string())
            .expect(2)
            .create();
        assert_eq!(home.json(&["locker", "usage"]), usage);
        let plain = success(home.run(&["locker", "usage"]));
        assert_eq!(String::from_utf8(plain.stdout).unwrap(), expected);
        request.assert();
    }
}

#[test]
fn usage_reads_account_details_with_the_saved_login() {
    let mut server = mockito::Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    let details = server
        .mock("GET", "/users/details/v2")
        .match_header("x-client-package", "io.ente.photos")
        .match_header("x-auth-token", b64::encode_url_safe(&[0xfb, 0xef]).as_str())
        .with_body(details_body(Value::Null))
        .expect(2)
        .create();
    assert_eq!(
        home.json(&["photos", "usage"]),
        json!({"email": "fixture@example.org", "usedStorage": 3 * GB, "storageLimit": 20 * GB,
            "remainingStorage": 17 * GB, "planStorage": 10 * GB, "bonusStorage": 10 * GB,
            "userStorage": 3 * GB, "userStorageLimit": null, "userAvailableStorage": 17 * GB,
            "userFileCount": 339,
            "planExpiresAt": "2126-08-10T07:35:44.746699Z", "planActive": true, "family": null})
    );
    let plain = success(home.run(&["photos", "usage"]));
    assert_eq!(
        String::from_utf8_lossy(&plain.stdout),
        "Email   fixture@example.org\nTotal   20 GB\n\
         Used    3 GB\nFree    17 GB\n\
         Plan    10 GB\nStatus  active\n\
         Bonus   10 GB\nFiles   339\nFamily  none\n"
    );
    details.assert();
}

#[test]
fn family_usage_reports_the_admin_plan_and_the_member_limit() {
    let mut server = mockito::Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    let family = json!({"storage": 200 * GB, "expiryTime": 4942020944746699i64, "adminBonus": 0, "members": [
        {"id": "00000000-0000-4000-8000-00000000000a", "email": "admin@example.org", "status": "SELF", "usage": 50 * GB, "isAdmin": true},
        {"id": "00000000-0000-4000-8000-00000000000b", "email": "fixture@example.org", "status": "ACCEPTED", "usage": 3 * GB, "isAdmin": false, "storageLimit": 5 * GB},
        {"id": "00000000-0000-4000-8000-00000000000c", "email": "new@example.org", "status": "INVITED", "usage": 0, "isAdmin": false}
    ]});
    // A member's own subscription is a lapsed plan; the family plan is what counts.
    let mut body: Value = serde_json::from_str(&details_body(family)).unwrap();
    body["subscription"]["expiryTime"] = json!(1);
    let details = server
        .mock("GET", "/users/details/v2")
        .with_body(body.to_string())
        .expect(2)
        .create();
    let usage = home.json(&["photos", "usage"]);
    assert_eq!(usage["planStorage"], 200 * GB);
    assert_eq!(usage["planActive"], true);
    assert_eq!(usage["planExpiresAt"], "2126-08-10T07:35:44.746699Z");
    assert_eq!(usage["storageLimit"], 210 * GB);
    assert_eq!(usage["userAvailableStorage"], 2 * GB);
    assert_eq!(usage["usedStorage"], 53 * GB);
    assert_eq!(usage["remainingStorage"], 157 * GB);
    assert_eq!(usage["userStorage"], 3 * GB);
    assert_eq!(usage["userStorageLimit"], 5 * GB);
    assert_eq!(
        usage["family"]["members"][2],
        json!({"id": "00000000-0000-4000-8000-00000000000c", "email": "new@example.org", "status": "invited",
            "admin": false, "usedStorage": 0, "storageLimit": null})
    );
    let plain = String::from_utf8(success(home.run(&["photos", "usage"])).stdout).unwrap();
    assert!(
        plain.contains("Plan            200 GB\nStatus          active\n"),
        "{plain}"
    );
    assert!(plain.contains(
        "Family          admin@example.org (admin), fixture@example.org, new@example.org (invited)\n\
         Family used     53 GB\nFamily storage  210 GB\n\
         Your limit      5 GB\n"
    ));
    details.assert();
}

#[test]
fn family_usage_free_space_respects_both_quotas() {
    for (family_used, member_limit, free, free_text) in [
        (53, Some(5), 2, "2 GB"),
        (209, Some(5), 1, "1 GB"),
        (210, Some(5), 0, "0 bytes"),
        (211, Some(5), 0, "0 bytes"),
        (53, Some(3), 0, "0 bytes"),
        (53, Some(2), 0, "0 bytes"),
        (209, None, 1, "1 GB"),
    ] {
        let mut server = mockito::Server::new();
        let home = TestHome::new();
        home.seed(&server.url());
        let family = json!({"storage": 200 * GB, "expiryTime": 4942020944746699i64, "adminBonus": 0, "members": [
            {"id": "00000000-0000-4000-8000-00000000000a", "email": "admin@example.org", "status": "SELF", "usage": (family_used - 3) * GB, "isAdmin": true},
            {"id": "00000000-0000-4000-8000-00000000000b", "email": "fixture@example.org", "status": "ACCEPTED", "usage": 3 * GB, "isAdmin": false,
                "storageLimit": member_limit.map(|limit| limit * GB)}
        ]});
        let details = server
            .mock("GET", "/users/details/v2")
            .with_body(details_body(family))
            .expect(2)
            .create();
        let usage = home.json(&["photos", "usage"]);
        assert_eq!(usage["remainingStorage"], ((210 - family_used) * GB).max(0));
        assert_eq!(
            usage["userAvailableStorage"],
            free * GB,
            "family used: {family_used} GB; member limit: {member_limit:?} GB"
        );
        let plain = String::from_utf8(success(home.run(&["photos", "usage"])).stdout).unwrap();
        let free_line = plain
            .lines()
            .find(|line| line.starts_with("Free "))
            .unwrap();
        assert_eq!(free_line.strip_prefix("Free").unwrap().trim(), free_text);
        details.assert();
    }
}

#[test]
fn usage_counts_photos_files_and_needs_a_photos_login() {
    let mut server = mockito::Server::new();
    let home = TestHome::new();
    let details = server
        .mock("GET", "/users/details/v2")
        .match_header("x-client-package", "io.ente.photos")
        .match_header("x-auth-token", b64::encode_url_safe(&[0xfb, 0xef]).as_str())
        .with_body(details_body(Value::Null))
        .expect(2)
        .create();
    for (app, token) in [("locker", [1u8, 2]), ("auth", [3, 4])] {
        seed_sessions(&home, &server.url(), json!({app: {"token": token}}));
        let error = failure(&home.run(&["photos", "usage"]));
        assert!(error.contains("not logged into Ente Photos"), "{error}");
        assert!(
            error.contains("account login --account \"fixture\" --app photos"),
            "{error}"
        );
    }
    seed_sessions(
        &home,
        &server.url(),
        json!({"locker": {"token": [1, 2]}, "photos": {"token": [0xfb, 0xef]}}),
    );
    let with_locker = home.json(&["photos", "usage"]);
    assert_eq!(with_locker["userFileCount"], 339);
    seed_sessions(
        &home,
        &server.url(),
        json!({"photos": {"token": [0xfb, 0xef]}}),
    );
    assert_eq!(home.json(&["photos", "usage"]), with_locker);
    details.assert();
}

#[test]
fn usage_reports_server_errors_and_refuses_offline_or_missing_accounts() {
    let mut server = mockito::Server::new();
    let home = TestHome::new();
    assert!(failure(&home.run(&["photos", "usage"])).contains("no accounts"));
    home.seed(&server.url());
    assert!(
        failure(&home.run(&["photos", "usage", "--offline"])).contains("requires network access")
    );
    assert!(failure(&home.run(&["photos", "usage", "--account", "nobody"])).contains("nobody"));
    let details = server
        .mock("GET", "/users/details/v2")
        .with_status(503)
        .with_body("maintenance")
        .expect(1)
        .create();
    let photos = home.run(&["photos", "usage", "--json"]);
    assert!(failure(&photos).contains("HTTP 503"));
    assert!(photos.stdout.is_empty());
    details.assert();
}

#[test]
fn usage_marks_an_expired_plan() {
    let mut server = mockito::Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    let mut body: Value = serde_json::from_str(&details_body(Value::Null)).unwrap();
    body["subscription"]["storage"] = json!(50 * GB);
    body["subscription"]["expiryTime"] = json!(1_767_225_600_000_000i64);
    let details = server
        .mock("GET", "/users/details/v2")
        .with_body(body.to_string())
        .expect(2)
        .create();
    let usage = home.json(&["photos", "usage"]);
    assert_eq!(usage["planStorage"], 50 * GB);
    assert_eq!(usage["planExpiresAt"], "2026-01-01T00:00:00.000000Z");
    assert_eq!(usage["planActive"], false);
    assert_eq!(usage["storageLimit"], 60 * GB);
    let plain = String::from_utf8(success(home.run(&["photos", "usage"])).stdout).unwrap();
    assert!(
        plain.contains("Plan    50 GB\nStatus  expired\n"),
        "{plain}"
    );
    details.assert();
}

#[test]
fn verification_id_fails_when_the_login_has_ended() {
    let mut server = mockito::Server::new();
    let home = TestHome::new();
    seed_sessions(
        &home,
        &server.url(),
        json!({"photos": {"token": [0xfb, 0xef]}}),
    );
    let ended = server
        .mock("GET", "/users/pq-key")
        .with_status(401)
        .create();
    let output = home.run(&["account", "verification-id"]);
    assert!(failure(&output).contains("this login has ended"));
    assert!(output.stdout.is_empty());
    ended.assert();
    ended.remove();

    let classical = home.json(&["account", "verification-id", "--offline"]);
    let secret_key = ente_core::crypto::SecretKey::try_from_slice(&[0; 32]).unwrap();
    let challenge =
        ente_core::crypto::sealed::seal(b"pq-key-jwtjwt", &secret_key.public_key()).unwrap();
    server
        .mock("GET", "/users/pq-key")
        .with_body(json!({"encryptedChallenge": b64::encode(&challenge)}).to_string())
        .create();
    let stored = server
        .mock("PUT", "/users/pq-key")
        .match_body(Matcher::PartialJson(json!({"challenge": "jwt"})))
        .with_body_from_request(|request| request.body().unwrap().clone())
        .create();
    let id = home.json(&["account", "verification-id"]);
    assert_ne!(id, classical);
    assert_eq!(id, home.json(&["account", "verification-id", "--offline"]));
    stored.assert();
}

#[test]
fn sessions_fail_when_the_server_returns_raw_tokens() {
    let mut server = mockito::Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    let entry = |token: &str, current: bool| {
        json!({"token": token, "isCurrent": current, "creationTime": 1_763_715_600_000_000i64,
            "lastUsedTime": 1_763_715_600_000_000i64, "ip": "203.0.113.7",
            "ua": "ente-cli", "prettyUA": "Other, Other"})
    };
    let sessions = server
        .mock("GET", "/users/sessions")
        .with_body(
            json!({"sessions": [entry("th:hash", true), entry("raw-other-token", false)]})
                .to_string(),
        )
        .expect(3)
        .create();
    let revoke = server
        .mock("DELETE", "/users/session")
        .match_query(Matcher::Any)
        .expect(0)
        .create();

    for args in [
        &["account", "session", "list"][..],
        &["account", "session", "list", "--json"],
        &[
            "account",
            "session",
            "revoke",
            "th:hash",
            "--yes",
            "--no-input",
        ],
    ] {
        let output = home.run(args);
        let error = failure(&output);
        assert!(
            error.contains(
                "does not return session IDs; listing sessions requires a current Museum release"
            ),
            "{error}"
        );
        for stream in [&output.stdout, &output.stderr] {
            assert!(!String::from_utf8_lossy(stream).contains("raw-"), "{error}");
        }
    }
    sessions.assert();
    revoke.assert();
}

#[test]
fn session_list_takes_the_list_limit() {
    let mut server = mockito::Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    let entry = |token: &str, used: i64| {
        json!({"token": token, "isCurrent": used == 2, "creationTime": 1, "lastUsedTime": used,
            "ip": "203.0.113.7", "ua": "ente-cli", "prettyUA": "Other, Other"})
    };
    let sessions = server
        .mock("GET", "/users/sessions")
        .with_body(json!({"sessions": [entry("th:older", 1), entry("th:newer", 2)]}).to_string())
        .expect(2)
        .create();
    let list = ["account", "session", "list"];
    let limited = success(home.run(&[&list[..], &["--limit", "1", "--json"]].concat()));
    let listed: Value = serde_json::from_slice(&limited.stdout).unwrap();
    assert_eq!(listed.as_array().unwrap().len(), 1);
    assert_eq!(listed[0]["id"], "th:newer");
    assert!(String::from_utf8_lossy(&limited.stderr).contains("Showing first 1"));
    let all = home.json(&[&list[..], &["--all"]].concat());
    assert_eq!(all[1]["id"], "th:older");
    sessions.assert();
}

#[test]
fn session_revoke_never_echoes_an_id_that_is_not_a_session_id() {
    let home = TestHome::new();
    home.seed("http://127.0.0.1:9");
    let output = home.run(&[
        "account",
        "session",
        "revoke",
        "raw-bearer-token",
        "--yes",
        "--no-input",
    ]);
    let error = failure(&output);
    assert!(error.contains("session IDs start with th:"), "{error}");
    for stream in [&output.stdout, &output.stderr] {
        assert!(!String::from_utf8_lossy(stream).contains("raw-"), "{error}");
    }
}
