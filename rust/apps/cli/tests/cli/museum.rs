use ente_accounts::{AccountsClient, AccountsClientConfig, AuthenticatedAccount, signup::Signup};
use ente_core::{
    crypto::{blob, secretbox, stream},
    io::Md5Writer,
    pq,
};
use ente_test_support::{HARDCODED_OTT, Museum, TestResult};
use uuid::Uuid;

use super::*;

const GB: i64 = 1 << 30;
pub(super) const PASSWORD: &str = "disposable-cli-integration-password";

#[test]
fn login_and_photos_across_processes() -> TestResult {
    Museum::run_async(exercise)
}

#[test]
fn auth_login_refresh_and_offline_export_across_processes() -> TestResult {
    Museum::run_async(|origin| async move {
        let email = format!("auth-export-{}@example.org", Uuid::new_v4());
        let owner = create_account(&origin, &email).await;
        let home = TestHome::new();
        login(&home, "auth", &email, &["--host", &origin, "--no-input"]);
        let mut state = home.read_vault();
        state["selected"] = Value::Null;
        home.write_vault(&state);
        login(&home, "auth", &email, &[]);
        let encrypted_round_trip = |expected: &[u8]| {
            let output = success(
                home.command(&["auth", "export", "--output", "-", "--json", "--no-input"])
                    .env("ENTE_CLI_PASSWORD", " backup password ")
                    .output()
                    .unwrap(),
            );
            let backup = home.dir.path().join("backup.json");
            fs::write(&backup, output.stdout).unwrap();
            let independent = TestHome::new();
            let decrypted = success(
                independent
                    .command(&[
                        "auth",
                        "decrypt",
                        backup.to_str().unwrap(),
                        "--json",
                        "--no-input",
                    ])
                    .env("ENTE_CLI_PASSWORD", " backup password ")
                    .env("ENTE_CLI_VAULT_KEY", "invalid")
                    .output()
                    .unwrap(),
            );
            assert_eq!(decrypted.stdout, expected);
            assert_eq!(fs::read_dir(independent.dir.path()).unwrap().count(), 0);
        };
        let export = ["auth", "export", "--output", "-", "--plaintext"];
        assert!(success(home.run(&export)).stdout.is_empty());
        encrypted_round_trip(b"");
        let key = Key::generate();
        let wrapped = secretbox::encrypt(
            key.as_bytes(),
            &Key::try_from_slice(&owner.secrets.master_key).unwrap(),
        );
        let body = home.dir.path().join("request.json");
        fs::write(&body, serde_json::to_vec(&json!({"encryptedKey": b64::encode(&wrapped.encrypted_data), "header": b64::encode(wrapped.nonce.as_bytes())})).unwrap()).unwrap();
        success(home.run(&[
            "auth",
            "api",
            "/authenticator/key",
            "--method",
            "POST",
            "--body",
            body.to_str().unwrap(),
        ]));
        let uri = "otpauth://hotp/Museum?secret=JBSWY3DPEHPK3PXP&counter=17";
        let encrypted = blob::encrypt_json(&uri, &key).unwrap();
        fs::write(&body, serde_json::to_vec(&json!({"encryptedData": b64::encode(&encrypted.encrypted_data), "header": b64::encode(encrypted.decryption_header.as_bytes())})).unwrap()).unwrap();
        let created = home.json(&[
            "auth",
            "api",
            "/authenticator/entity",
            "--method",
            "POST",
            "--body",
            body.to_str().unwrap(),
        ]);
        assert_eq!(
            success(home.run(&export)).stdout,
            format!("{uri}\n").as_bytes()
        );
        let changed = format!("{uri}&codeDisplay=%7B%22trashed%22%3Atrue%7D");
        let encrypted = blob::encrypt_json(&changed, &key).unwrap();
        fs::write(&body, serde_json::to_vec(&json!({"id": created["id"], "encryptedData": b64::encode(&encrypted.encrypted_data), "header": b64::encode(encrypted.decryption_header.as_bytes())})).unwrap()).unwrap();
        success(home.run(&[
            "auth",
            "api",
            "/authenticator/entity",
            "--method",
            "PUT",
            "--body",
            body.to_str().unwrap(),
        ]));
        assert_eq!(
            success(home.run(&export)).stdout,
            format!("{changed}\n").as_bytes()
        );
        assert_eq!(
            success(home.command(&export).arg("--offline").output().unwrap()).stdout,
            format!("{changed}\n").as_bytes()
        );
        encrypted_round_trip(format!("{changed}\n").as_bytes());
        success(home.run(&[
            "auth",
            "api",
            "/authenticator/entity",
            "--method",
            "DELETE",
            "--query",
            &format!("id={}", created["id"].as_str().unwrap()),
        ]));
        assert!(success(home.run(&export)).stdout.is_empty());
        Ok(())
    })
}

#[test]
fn referrals_show_earned_and_usable_storage() -> TestResult {
    Museum::run(|museum| {
        tokio::runtime::Runtime::new()?.block_on(async {
            let origin = museum.endpoint();
            let homes = [TestHome::new(), TestHome::new()];
            let mut users = Vec::new();
            for home in &homes {
                let email = format!("referrals-{}@example.org", Uuid::new_v4());
                let account = create_account(origin, &email).await;
                login(home, "photos", &email, &["--host", origin, "--no-input"]);
                users.push(account.user_id);
            }
            let [inviter, invitee] = &homes;
            let args = ["account", "referral", "view"];
            let initial = inviter.json(&args);
            assert_eq!(initial["isEnabled"], true);
            assert_eq!(initial["enableApplyCode"], true);
            assert_eq!(initial["remainingCodeChangeAttempts"], 3);
            let old_code = initial["code"].as_str().unwrap();
            let change = ["account", "referral", "change", "  gruß42 ", "--yes"];
            for _ in 0..2 {
                assert_eq!(inviter.json(&change), json!({"code": "GRUSS42"}));
            }
            assert_eq!(inviter.json(&args)["code"], "GRUSS42");
            assert!(failure(&invitee.run(&change)).contains("unavailable"));
            for code in ["SECOND42", "THIRD42"] {
                inviter.json(&["account", "referral", "change", code, "--yes"]);
            }
            assert!(
                failure(&inviter.run(&["account", "referral", "change", "FOURTH42", "--yes"]))
                    .contains("change limit reached")
            );
            let claim = ["account", "referral", "claim", old_code, "--yes"];
            assert_eq!(invitee.json(&claim), json!({"claimed": true}));
            assert!(failure(&invitee.run(&claim)).contains("already been applied"));
            let report = inviter.json(&args);
            assert_eq!(report["refCount"], 1);
            assert_eq!(report["remainingCodeChangeAttempts"], 0);
            let plain = String::from_utf8(success(inviter.run(&args)).stdout)?;
            assert!(plain.contains("Changes left    0"));
            museum.execute_sql(&format!(
                "UPDATE subscriptions SET storage = {} WHERE user_id = {}",
                5 * GB,
                users[1]
            ))?;
            let report = invitee.json(&args);
            assert_eq!(report["enableApplyCode"], false);
            assert_eq!(report["hasAppliedCode"], true);
            assert_eq!(report["earnedStorage"], 10 * GB);
            assert_eq!(report["usableStorage"], 5 * GB);
            Ok(())
        })
    })
}

#[test]
fn usage_reports_server_figures_and_plan_expiry() -> TestResult {
    Museum::run(|museum| {
        tokio::runtime::Runtime::new()?.block_on(async {
            let origin = museum.endpoint();
            let email = format!("usage-{}@example.org", Uuid::new_v4());
            let owner = create_account(origin, &email).await;
            let (album, key) = create_album(origin, &owner, "Usage", "album").await;
            let original = b"original photo bytes from Museum";
            upload_fixture(
                origin,
                &owner,
                album,
                &key,
                original,
                json!({"title": "usage.jpg", "fileType": 0, "creationTime": 1_700_000_000_000_000i64, "modificationTime": 1_700_000_000_000_000i64}),
            )
            .await;
            let home = TestHome::new();
            login(&home, "photos", &email, &["--host", origin, "--no-input"]);
            let usage = home.json(&["photos", "usage"]);
            assert_eq!(usage["email"], email);
            assert_eq!(usage["userFileCount"], 1);
            assert_eq!(usage["planStorage"], 10 * GB);
            assert_eq!(usage["planActive"], true);
            assert_eq!(usage["family"], Value::Null);
            let (used, total, bonus) = (
                usage["usedStorage"].as_i64().unwrap(),
                usage["storageLimit"].as_i64().unwrap(),
                usage["bonusStorage"].as_i64().unwrap(),
            );
            assert!(used >= original.len() as i64, "{usage}");
            assert_eq!(total, 10 * GB + bonus);
            assert_eq!(usage["userStorage"], used);
            assert_eq!(usage["remainingStorage"], total - used);
            assert_eq!(usage["userAvailableStorage"], total - used);
            login(&home, "locker", &email, &[]);
            let locker = home.json(&["locker", "usage"]);
            assert_eq!(locker["usedFileCount"], 0);
            assert_eq!(locker["usedStorage"], 0);
            assert_eq!(locker["remainingFileCount"], locker["fileLimit"]);
            museum.execute_sql(&format!(
                "UPDATE subscriptions SET expiry_time = 1 WHERE user_id = {}",
                owner.user_id
            ))?;
            let expired = home.json(&["photos", "usage"]);
            assert_eq!(expired["planActive"], false);
            assert_eq!(expired["planExpiresAt"], "1970-01-01T00:00:00.000001Z");
            assert_eq!(expired["storageLimit"], total);
            let plain = String::from_utf8(success(home.run(&["photos", "usage"])).stdout)?;
            assert!(plain.contains("Status  expired\n"), "{plain}");
            Ok(())
        })
    })
}

#[cfg(unix)]
#[test]
fn login_save_failures_follow_the_vault_replacement() -> TestResult {
    use std::os::unix::fs::PermissionsExt;

    Museum::run_async(|origin| async move {
        let email = format!("save-failure-{}@example.org", Uuid::new_v4());
        let owner = create_account(&origin, &email).await;
        for (relogin, before_replacement) in
            [(false, true), (false, false), (true, true), (true, false)]
        {
            let home = TestHome::new();
            if relogin {
                login(&home, "photos", &email, &["--host", &origin]);
            }
            let before = session_count(&origin, &owner).await;
            let vault_path = home.dir.path().join("vault.json");
            let previous_vault = fs::read(&vault_path).ok();
            let snapshot_vault = previous_vault.clone().unwrap_or_else(|| {
                home.write_vault(&json!({"accounts": [], "selected": null}));
                fs::read(&vault_path).unwrap()
            });
            fs::remove_file(&vault_path).unwrap();
            // Pause login at its first vault read.
            assert!(
                Command::new("mkfifo")
                    .arg(&vault_path)
                    .status()
                    .unwrap()
                    .success()
            );
            let mut child = home
                .command(&[
                    "account", "login", "--app", "photos", "--host", &origin, "--input", "-",
                    "--json",
                ])
                .stdin(Stdio::piped())
                .spawn()
                .unwrap();
            child
                .stdin
                .take()
                .unwrap()
                .write_all(&credentials(&email))
                .unwrap();
            let mut snapshot_writer = fs::OpenOptions::new()
                .write(true)
                .open(&vault_path)
                .unwrap();
            fs::remove_file(&vault_path).unwrap();
            if let Some(previous) = &previous_vault {
                fs::write(&vault_path, previous).unwrap();
            }
            let concurrent_name = if relogin && !before_replacement {
                let mut state = home.read_vault();
                state["accounts"][0]["name"] = json!("renamed");
                home.write_vault(&state);
                Some("renamed")
            } else {
                None
            };
            if before_replacement {
                fs::set_permissions(home.dir.path(), fs::Permissions::from_mode(0o500)).unwrap();
            } else {
                // Allow replacement, but deny opening the directory for its final sync.
                fs::set_permissions(home.dir.path(), fs::Permissions::from_mode(0o300)).unwrap();
            }
            snapshot_writer.write_all(&snapshot_vault).unwrap();
            drop(snapshot_writer);
            let output = child.wait_with_output().unwrap();
            fs::set_permissions(home.dir.path(), fs::Permissions::from_mode(0o700)).unwrap();
            if before_replacement {
                failure(&output);
                assert_eq!(
                    fs::read(home.dir.path().join("vault.json")).ok(),
                    previous_vault
                );
                if relogin {
                    assert_eq!(
                        home.json(&["photos", "api", "/users/details/v2"])["email"],
                        email
                    );
                }
                assert_eq!(
                    session_count(&origin, &owner).await,
                    before,
                    "failed login left an unsaved server session active"
                );
            } else {
                let stderr = String::from_utf8(output.stderr).unwrap();
                assert!(
                    output.status.success(),
                    "saved vault was reported as failed: {stderr}"
                );
                assert!(
                    stderr.contains("vault saved, but could not sync its directory"),
                    "{stderr}"
                );
                let logged_in: Value = serde_json::from_slice(&output.stdout).unwrap();
                assert_eq!(logged_in["account"]["id"], owner.user_id.to_string());
                if let Some(name) = concurrent_name {
                    assert_eq!(logged_in["account"]["name"], name);
                }
                assert_eq!(
                    home.json(&["photos", "api", "/users/details/v2"])["email"],
                    email
                );
                assert_eq!(
                    session_count(&origin, &owner).await,
                    before + usize::from(!relogin),
                    "successful login left a replaced server session active"
                );
            }
        }
        Ok(())
    })
}

#[test]
fn sessions_list_and_revoke_other_logins() -> TestResult {
    Museum::run_async(|origin| async move {
        let email = format!("sessions-{}@example.org", Uuid::new_v4());
        create_account(&origin, &email).await;
        let home = TestHome::new();
        login(&home, "photos", &email, &["--host", &origin, "--no-input"]);
        let other = TestHome::new();
        login(&other, "photos", &email, &["--host", &origin, "--no-input"]);
        let current = |home: &TestHome| {
            let listed = home.json(&["account", "session", "list"]);
            let current = listed
                .as_array()
                .unwrap()
                .iter()
                .filter(|session| session["current"] == true)
                .collect::<Vec<_>>();
            assert_eq!(current.len(), 1, "{listed}");
            (current[0]["id"].as_str().unwrap().to_owned(), listed)
        };
        let (theirs, _) = current(&other);
        let (mine, listed) = current(&home);
        assert_ne!(mine, theirs);
        let listed = listed.as_array().unwrap();
        assert_eq!(listed.len(), 3, "{listed:?}");
        let entry = listed.iter().find(|s| s["id"] == theirs).unwrap();
        assert_eq!(
            entry["userAgent"],
            concat!("ente-cli/", env!("CARGO_PKG_VERSION"))
        );
        for field in ["device", "ip", "createdAt", "lastUsedAt"] {
            assert!(
                entry[field].as_str().is_some_and(|value| !value.is_empty()),
                "{entry}"
            );
        }
        let plain = String::from_utf8(success(home.run(&["account", "session", "list"])).stdout)?;
        assert!(plain.starts_with("CURRENT  DEVICE"), "{plain}");
        assert!(
            plain
                .lines()
                .any(|line| line.starts_with('*') && line.ends_with(&mine)),
            "{plain}"
        );

        let revoke = |id: &str, options: &[&str]| {
            let mut args = vec!["account", "session", "revoke", id, "--no-input"];
            args.extend_from_slice(options);
            home.run(&args)
        };
        assert!(failure(&revoke(&theirs, &[])).contains("supply --yes"));
        assert!(failure(&revoke(&mine, &["--yes"])).contains("use account logout --app photos"));
        assert!(
            failure(&revoke("th:unknown", &["--yes"]))
                .contains("no active Ente Photos session has ID \"th:unknown\"")
        );
        let revoked: Value =
            serde_json::from_slice(&success(revoke(&theirs, &["--yes", "--json"])).stdout)?;
        assert_eq!(revoked["app"], "photos");
        assert_eq!(revoked["session"]["id"], theirs);
        assert_eq!(revoked["session"]["current"], false);

        assert!(failure(&other.run(&["account", "session", "list"])).contains("401"));
        let remaining = home.json(&["account", "session", "list"]);
        let remaining = remaining.as_array().unwrap();
        assert_eq!(remaining.len(), 2, "{remaining:?}");
        assert!(remaining.iter().all(|session| session["id"] != theirs));
        Ok(())
    })
}

#[test]
fn file_lists_filter_and_sort_server_metadata() -> TestResult {
    Museum::run_async(|origin| async move {
        let email = format!("file-filters-{}@example.org", Uuid::new_v4());
        let account = create_account(&origin, &email).await;
        let home = TestHome::new();
        login(&home, "photos", &email, &["--host", &origin]);
        let (trips, trips_key) = create_album(&origin, &account, "Trips", "album").await;
        let (family, family_key) = create_album(&origin, &account, "Family", "album").await;
        let (beach, beach_key) = upload_fixture(
            &origin,
            &account,
            trips,
            &trips_key,
            &[1; 300],
            json!({"title": "Beach.jpg", "fileType": 0, "creationTime": 1_700_000_000_000_000i64,
                "latitude": 1.0, "longitude": 2.0}),
        )
        .await;
        export::edit_file(
            &origin,
            &account,
            beach,
            &beach_key,
            1,
            json!({"caption": "Sunset at the beach", "w": 4032, "h": 3024}),
        )
        .await;
        let (clip, _) = upload_fixture(
            &origin,
            &account,
            trips,
            &trips_key,
            &[2; 5000],
            json!({"title": "Clip.mp4", "fileType": 1, "creationTime": 1_717_200_000_000_000i64}),
        )
        .await;
        let (live, live_key) = upload_fixture(
            &origin,
            &account,
            family,
            &family_key,
            &[3; 1000],
            json!({"title": "Live.heic", "fileType": 2, "creationTime": 1_735_689_600_000_000i64,
                "latitude": 3.0, "longitude": 4.0}),
        )
        .await;
        export::edit_file(
            &origin,
            &account,
            live,
            &live_key,
            1,
            json!({"caption": "Family dinner", "w": 1920}),
        )
        .await;
        let (holiday, holiday_key) = upload_fixture(
            &origin,
            &account,
            family,
            &family_key,
            &[4; 2000],
            json!({"title": "Holiday.JPG", "fileType": 0, "creationTime": 1_262_304_000_000_000i64}),
        )
        .await;
        export::edit_file(
            &origin,
            &account,
            holiday,
            &holiday_key,
            1,
            json!({"editedTime": 1_710_028_800_000_000i64, "w": 0, "h": 1080}),
        )
        .await;
        export::place(
            &origin,
            &account,
            trips,
            &trips_key,
            holiday,
            &holiday_key,
            "add-files",
        )
        .await;
        let list = |args: &[&str]| {
            let mut command = vec!["photos", "file", "list"];
            command.extend(args);
            home.json(&command)
        };
        let ids = |args: &[&str]| {
            list(args)
                .as_array()
                .unwrap()
                .iter()
                .map(|file| file["id"].as_str().unwrap().parse::<i64>().unwrap())
                .collect::<Vec<_>>()
        };
        let by_id = |mut files: Vec<i64>| {
            files.sort_unstable();
            files
        };

        let listed = list(&[]);
        assert_eq!(listed.as_array().unwrap().len(), 4);
        for file in listed.as_array().unwrap() {
            assert!(file["sizeBytes"].as_u64().is_some_and(|size| size > 0));
        }

        let view = ["photos", "file", "view", "Beach.jpg"];
        let offline = |name: &str| {
            let output = success(home.run(&["--offline", "photos", "file", "view", name]));
            String::from_utf8(output.stdout).unwrap()
        };
        let text = String::from_utf8(success(home.run(&view)).stdout)?;
        assert_eq!(offline("Beach.jpg"), text);
        for (output, label, value) in [
            (text, "Dimensions", "4032 x 3024 (12.2 MP)"),
            (offline("Live.heic"), "Width", "1920"),
            (offline("Holiday.JPG"), "Height", "1080"),
        ] {
            let row = output.lines().find_map(|line| line.strip_prefix(label));
            assert_eq!(row.map(str::trim), Some(value));
        }
        assert!(!offline("Clip.mp4").contains("Dimensions"));
        let json = home.json(&view);
        assert_eq!(json["width"], 4032);
        assert_eq!(json["height"], 3024);
        assert!(json.get("megapixels").is_none());

        for (args, expected) in [
            (vec!["--type", "image"], by_id(vec![beach, holiday])),
            (
                vec!["--type", "video", "--type", "livephoto"],
                by_id(vec![clip, live]),
            ),
            (
                vec!["--since", "2024-01-01", "--before", "2025-01-01"],
                by_id(vec![clip, holiday]),
            ),
            (vec!["--year", "2024", "--type", "image"], vec![holiday]),
            (vec!["--search", "JPG sunset"], vec![beach]),
            (vec!["--search", "family dinner"], vec![live]),
            (vec!["--search", "beach dinner"], vec![]),
            (vec!["--no-location"], by_id(vec![clip, holiday])),
            (vec!["--album", "Family", "--no-location"], vec![holiday]),
            (vec!["--near", "1,2.5", "--radius", "60"], vec![beach]),
            (
                vec!["--album", "Family", "--near", "1,2.5", "--radius", "60"],
                vec![],
            ),
            (vec!["--min-size", "1.5KB"], by_id(vec![clip, holiday])),
            (vec!["--max-size", "1.5KB"], by_id(vec![beach, live])),
            (
                vec!["--album", "Trips", "--min-size", "1.5KB", "--sort", "size"],
                vec![clip, holiday],
            ),
            (vec!["--sort", "size"], vec![clip, holiday, live, beach]),
            (vec!["--sort", "date"], vec![live, clip, holiday, beach]),
            (
                vec!["--sort", "date", "--reverse"],
                vec![beach, holiday, clip, live],
            ),
            (
                vec!["--album", "Trips", "--sort", "size"],
                vec![clip, holiday, beach],
            ),
            (
                vec!["--type", "image", "--sort", "size", "--limit", "1"],
                vec![holiday],
            ),
        ] {
            assert_eq!(ids(&args), expected, "{args:?}");
        }
        assert_eq!(
            home.json(&["--offline", "photos", "file", "list", "--sort", "size"]),
            list(&["--sort", "size"])
        );
        Ok(())
    })
}

#[test]
fn places_group_files_by_city_and_country() -> TestResult {
    Museum::run_async(|origin| async move {
        let email = format!("places-{}@example.org", Uuid::new_v4());
        let account = create_account(&origin, &email).await;
        let home = TestHome::new();
        login(&home, "photos", &email, &["--host", &origin]);
        let (trips, trips_key) = create_album(&origin, &account, "Trips", "album").await;
        let (family, family_key) = create_album(&origin, &account, "Family", "album").await;
        let mut uploaded = Vec::new();
        for (album, key, title, location) in [
            (trips, &trips_key, "Tram.jpg", Some((38.7223, -9.1393))),
            (trips, &trips_key, "Square.jpg", Some((38.7253, -9.1500))),
            (trips, &trips_key, "Bridge.jpg", Some((41.1496, -8.6110))),
            (family, &family_key, "Canal.jpg", Some((52.3731, 4.8922))),
            (family, &family_key, "Ocean.jpg", Some((30.0, -40.0))),
            (family, &family_key, "Home.jpg", None),
            (
                family,
                &family_key,
                "Promenade.jpg",
                Some((43.7102, 7.2620)),
            ),
            (trips, &trips_key, "Gondola.jpg", Some((45.4408, 12.3155))),
            (family, &family_key, "Market.jpg", Some((6.6018, 3.3515))),
            (trips, &trips_key, "Bus.jpg", Some((51.5074, -0.1278))),
        ] {
            let created = 1_700_000_000_000_000i64 + uploaded.len() as i64 * 10_000_000_000_000;
            let mut metadata = json!({"title": title, "fileType": 0, "creationTime": created});
            if let Some((latitude, longitude)) = location {
                metadata["latitude"] = json!(latitude);
                metadata["longitude"] = json!(longitude);
            }
            uploaded.push(upload_fixture(&origin, &account, album, key, &[1; 100], metadata).await);
        }
        let Ok(
            [
                (tram, _),
                (square, _),
                (bridge, _),
                (canal, canal_key),
                _,
                (unplaced, unplaced_key),
                (promenade, _),
                (gondola, _),
                (market, _),
                (bus, _),
            ],
        ) = <[(i64, Key); 10]>::try_from(uploaded)
        else {
            unreachable!()
        };

        home.json(&["photos", "file", "list"]);
        assert!(
            failure(&home.run(&["--offline", "photos", "place", "list"]))
                .contains("location data has not been downloaded; run the command online first")
        );

        let output = success(home.run(&["photos", "place", "list"]));
        assert!(String::from_utf8_lossy(&output.stderr).contains("Downloading location data."));
        let table = String::from_utf8(output.stdout).unwrap();
        let rows = table
            .lines()
            .map(|line| line.split_whitespace().collect::<Vec<_>>())
            .collect::<Vec<_>>();
        assert_eq!(rows[0], ["CITY", "COUNTRY", "FILES"]);
        assert_eq!(rows[1], ["Lisbon", "Portugal", "2"]);
        assert_eq!(rows.len(), 8, "{table}");

        let amsterdam = json!({"name": "Amsterdam", "country": "The Netherlands", "countryCode": "NL",
            "latitude": 52.37403, "longitude": 4.88969, "fileCount": 1});
        let lagos = json!({"name": "Lagos", "country": "Nigeria", "countryCode": "NG",
            "latitude": 6.45407, "longitude": 3.39467, "fileCount": 1});
        let nice = json!({"name": "Nice", "country": "France", "countryCode": "FR",
            "latitude": 43.70313, "longitude": 7.26608, "fileCount": 1});
        assert_eq!(
            home.json(&["photos", "place", "list"]),
            json!([
                {"name": "Lisbon", "country": "Portugal", "countryCode": "PT",
                    "latitude": 38.72509, "longitude": -9.1498, "fileCount": 2},
                amsterdam,
                lagos,
                {"name": "London", "country": "United Kingdom", "countryCode": "GB",
                    "latitude": 51.50853, "longitude": -0.12574, "fileCount": 1},
                nice,
                {"name": "Porto", "country": "Portugal", "countryCode": "PT",
                    "latitude": 41.1485, "longitude": -8.61097, "fileCount": 1},
                {"name": "Venice", "country": "Italy", "countryCode": "IT",
                    "latitude": 45.43713, "longitude": 12.33265, "fileCount": 1},
            ])
        );
        assert_eq!(
            home.json(&["photos", "place", "list", "--album", "Family"]),
            json!([amsterdam, lagos, nice])
        );
        let countries = home.json(&["photos", "place", "list", "--countries"]);
        assert_eq!(
            countries,
            json!([
                {"name": "Portugal", "code": "PT", "fileCount": 3},
                {"name": "France", "code": "FR", "fileCount": 1},
                {"name": "Nigeria", "code": "NG", "fileCount": 1},
                {"name": "The Netherlands", "code": "NL", "fileCount": 1},
                {"name": "United Kingdom", "code": "GB", "fileCount": 1},
            ])
        );
        assert_eq!(
            home.json(&["--offline", "photos", "place", "list", "--countries"]),
            countries
        );
        for (args, first) in [(vec![], "Lisbon"), (vec!["--countries"], "Portugal")] {
            let mut command = vec!["photos", "place", "list", "--limit", "1", "--json"];
            command.extend(args);
            let output = success(home.run(&command));
            let listed: Value = serde_json::from_slice(&output.stdout).unwrap();
            assert_eq!(listed.as_array().unwrap().len(), 1);
            assert_eq!(listed[0]["name"], first);
            assert!(String::from_utf8_lossy(&output.stderr).contains("Showing first 1 results"));
        }
        assert_eq!(
            home.json(&["photos", "place", "list", "--all"])
                .as_array()
                .unwrap()
                .len(),
            7
        );

        let ids = |args: &[&str]| {
            let mut command = vec!["photos", "file", "list"];
            command.extend(args);
            home.json(&command)
                .as_array()
                .unwrap()
                .iter()
                .map(|file| file["id"].as_str().unwrap().parse::<i64>().unwrap())
                .collect::<Vec<_>>()
        };
        for (args, expected) in [
            (
                vec!["--place", "LISB", "--sort", "date"],
                vec![square, tram],
            ),
            (
                vec!["--place", "lísbon", "--sort", "date"],
                vec![square, tram],
            ),
            (vec!["--place", "porto"], vec![bridge]),
            (vec!["--place", "nice"], vec![promenade]),
            (
                vec!["--place", "ice", "--sort", "date"],
                vec![gondola, promenade],
            ),
            (vec!["--album", "Trips", "--place", "nice"], vec![gondola]),
            (
                vec!["--country", "portugal", "--sort", "date"],
                vec![bridge, square, tram],
            ),
            (vec!["--country", "nether"], vec![canal]),
            (
                vec!["--country", "pt", "--sort", "date"],
                vec![bridge, square, tram],
            ),
            (vec!["--country", "NL"], vec![canal]),
            (vec!["--country", "uk"], vec![bus]),
            (vec!["--country", "GB"], vec![bus]),
            (vec!["--country", "niger"], vec![]),
            (vec!["--country", "nige"], vec![market]),
            (
                vec!["--place", "lisbon", "--country", "netherlands"],
                vec![],
            ),
            (vec!["--album", "Family", "--place", "lisbon"], vec![]),
            (vec!["--place", "lisbon", "--no-location"], vec![]),
        ] {
            assert_eq!(ids(&args), expected, "{args:?}");
        }
        let output = success(home.run(&[
            "--offline",
            "photos",
            "file",
            "list",
            "--place",
            "amsterdam",
            "--json",
        ]));
        assert!(output.stderr.is_empty());
        let offline: Value = serde_json::from_slice(&output.stdout).unwrap();
        assert_eq!(offline.as_array().unwrap().len(), 1);
        assert_eq!(offline[0]["id"], json!(canal.to_string()));
        assert!(
            failure(&home.run(&["photos", "file", "list", "--country", "xx"]))
                .contains("no country has the code \"xx\"")
        );

        export::edit_file(
            &origin,
            &account,
            unplaced,
            &unplaced_key,
            1,
            json!({"editedTime": i64::MAX}),
        )
        .await;
        assert!(
            failure(&home.run(&["photos", "file", "list"])).contains("file results are incomplete")
        );
        assert_eq!(ids(&["--search", "Tram"]), [tram]);
        assert_eq!(
            ids(&["--place", "lisbon", "--sort", "date"]),
            [square, tram]
        );
        assert_eq!(
            ids(&["--country", "pt", "--sort", "date"]),
            [bridge, square, tram]
        );

        export::edit_file(
            &origin,
            &account,
            canal,
            &canal_key,
            1,
            json!({"editedName": 42}),
        )
        .await;
        let output = home.run(&["photos", "place", "list", "--json"]);
        let error = failure(&output);
        assert!(error.contains(&format!("file {canal}:")), "{error}");
        assert!(error.contains("place results are incomplete"), "{error}");
        let partial: Value = serde_json::from_slice(&output.stdout).unwrap();
        assert_eq!(
            partial
                .as_array()
                .unwrap()
                .iter()
                .map(|city| city["name"].as_str().unwrap())
                .collect::<Vec<_>>(),
            ["Lisbon", "Lagos", "London", "Nice", "Porto", "Venice"]
        );
        Ok(())
    })
}

#[test]
fn accounts_share_one_location_download() -> TestResult {
    Museum::run_async(|origin| async move {
        let home = TestHome::new();
        let accounts = ["first", "second"];
        for name in accounts {
            let email = format!("places-{name}-{}@example.org", Uuid::new_v4());
            create_account(&origin, &email).await;
            login(
                &home,
                "photos",
                &email,
                &["--host", &origin, "--account", name],
            );
        }
        let commands = accounts.map(|name| {
            home.command(&["photos", "place", "list", "--account", name])
                .spawn()
                .unwrap()
        });
        let downloads = commands
            .into_iter()
            .map(|command| success(command.wait_with_output().unwrap()))
            .filter(|output| {
                String::from_utf8_lossy(&output.stderr).contains("Downloading location data.")
            })
            .count();
        assert_eq!(downloads, 1);
        assert!(
            home.dir
                .path()
                .join("assets/location/v2/cities.bin")
                .is_file()
        );
        Ok(())
    })
}

async fn exercise(origin: String) -> TestResult {
    let alice_email = format!("alice-{}@example.org", Uuid::new_v4());
    let bob_email = format!("bob-{}@example.org", Uuid::new_v4());
    let alice = create_account(&origin, &alice_email).await;
    let alice_id = alice.user_id.to_string();
    let bob = create_account(&origin, &bob_email).await;
    let (album, key) = create_album(&origin, &alice, "Monsoon 🌧", "folder").await;
    let (archive, archive_key) = create_album(&origin, &alice, "Archive", "album").await;
    let (hidden, hidden_key) = create_album(&origin, &alice, "Private album", "album").await;
    let (default_hidden, default_hidden_key) =
        create_album(&origin, &alice, "Default hidden", "album").await;
    set_album_metadata(
        &origin,
        &alice,
        archive,
        &archive_key,
        "magic-metadata",
        json!({"visibility": 1}),
    )
    .await;
    set_album_metadata(
        &origin,
        &alice,
        hidden,
        &hidden_key,
        "magic-metadata",
        json!({"visibility": 2}),
    )
    .await;
    set_album_metadata(
        &origin,
        &alice,
        default_hidden,
        &default_hidden_key,
        "magic-metadata",
        json!({"subType": 1}),
    )
    .await;
    let (bob_album, _) = create_album(&origin, &bob, "Bob's album", "album").await;
    share_album(&origin, &alice, &bob, &bob_email, album, &key).await?;
    set_album_metadata(
        &origin,
        &bob,
        album,
        &key,
        "sharee-magic-metadata",
        json!({"visibility": 2}),
    )
    .await;
    let original = b"original photo bytes from Museum";
    let (file_id, file_key) = upload_fixture(
        &origin,
        &alice,
        album,
        &key,
        original,
        json!({"title":"original.jpg","fileType":0,"creationTime":1_700_000_000_000_000i64,"modificationTime":1_700_000_000_000_000i64}),
    )
    .await;
    let private = blob::encrypt_json(&json!({"visibility": 0}), &file_key)?;
    reqwest::Client::new()
        .put(format!("{origin}/files/magic-metadata"))
        .header("x-auth-token", b64::encode_url_safe(&alice.secrets.token))
        .header("x-client-package", "io.ente.photos")
        .json(&json!({"metadataList":[{"id":file_id,"magicMetadata":{
            "version":1,"count":1,"data":b64::encode(&private.encrypted_data),
            "header":b64::encode(private.decryption_header.as_bytes())
        }}]}))
        .send()
        .await?
        .error_for_status()?;
    let file_id = file_id.to_string();

    let home = TestHome::new();
    login(&home, "photos", &alice_email, &["--host", &origin]);
    let initial = home.read_vault();
    let first_id = initial["accounts"][0]["storage_id"].clone();
    assert_eq!(initial["accounts"][0]["name"], alice_email);
    let albums = home.json(&["photos", "album", "list"]);
    let mut listed: Vec<_> = albums
        .as_array()
        .unwrap()
        .iter()
        .map(|a| {
            (
                a["name"].as_str().unwrap(),
                a["visibility"].as_str().unwrap(),
            )
        })
        .collect();
    listed.sort();
    let expected = [
        ("Archive", "archived"),
        ("Hidden", "hidden"),
        ("Monsoon 🌧", "visible"),
        ("Private album", "hidden"),
    ];
    assert_eq!(listed, expected);
    let monsoon = albums
        .as_array()
        .unwrap()
        .iter()
        .find(|a| a["name"] == "Monsoon 🌧")
        .unwrap();
    assert_eq!(monsoon["id"], album.to_string());
    assert_eq!(monsoon["ownerId"], alice_id);
    assert_eq!(monsoon["type"], "folder");
    assert_eq!(
        chrono::DateTime::parse_from_rfc3339(monsoon["updatedAt"].as_str().unwrap())
            .unwrap()
            .offset()
            .local_minus_utc(),
        0
    );
    for album in albums.as_array().unwrap() {
        for selector in [
            album["id"].as_str().unwrap(),
            album["name"].as_str().unwrap(),
        ] {
            assert_eq!(home.json(&["photos", "album", "view", selector]), *album);
        }
    }
    assert_eq!(
        String::from_utf8(success(home.run(&["photos", "album", "view", "Monsoon 🌧"])).stdout)
            .unwrap(),
        format!(
            "Name        Monsoon 🌧\nType        folder\nVisibility  visible\nOwner       {alice_id}\nUpdated     {}\nID          {album}\n",
            monsoon["updatedAt"].as_str().unwrap(),
        ),
    );
    for selector in ["missing", "Monsoon", "monsoon 🌧"] {
        let output = home.run(&["photos", "album", "view", selector, "--json"]);
        assert!(failure(&output).contains("no album matches"));
        assert!(output.stdout.is_empty());
    }
    let human = String::from_utf8(success(home.run(&["photos", "album", "list"])).stdout).unwrap();
    assert!(human.starts_with("ID  "));
    let raw: Value =
        serde_json::from_slice(&success(home.run(&["photos", "api", "/collections/v2"])).stdout)
            .unwrap();
    assert!(raw["collections"].as_array().unwrap().iter().any(|a| a["id"] == album && a["encryptedName"].as_str().is_some_and(|s| !s.is_empty())));
    let files = home.json(&["photos", "file", "list"]);
    assert_eq!(files.as_array().unwrap().len(), 1);
    assert_eq!(files[0]["id"], file_id);
    assert_eq!(files[0]["name"], "original.jpg");
    assert_eq!(files[0]["type"], "image");
    assert!(files[0]["sizeBytes"].as_u64().is_some_and(|size| size > 0));
    assert_eq!(files[0]["albumIds"], json!([album.to_string()]));
    let output_dir = tempfile::tempdir().unwrap();
    let output_path = output_dir.path().join("owned.jpg");
    success(home.run(&[
        "photos",
        "file",
        "download",
        &file_id,
        "--output",
        output_path.to_str().unwrap(),
    ]));
    assert_eq!(fs::read(output_path).unwrap(), original);

    let alias_origin = origin.replace("127.0.0.1", "localhost");
    assert_ne!(alias_origin, origin);
    let before = fs::read(home.dir.path().join("vault.json")).unwrap();
    assert!(
        failure(&home.with_input(
            &[
                "account",
                "login",
                "--app",
                "photos",
                "--host",
                &alias_origin,
                "--input",
                "-"
            ],
            &credentials(&alice_email),
        ))
        .contains("supply a new account name")
    );
    assert_eq!(
        fs::read(home.dir.path().join("vault.json")).unwrap(),
        before
    );
    login(
        &home,
        "photos",
        &alice_email,
        &["--account", "other-server", "--host", &alias_origin],
    );
    success(home.run(&["account", "rename", &alice_email, "work"]));
    assert_eq!(home.read_vault()["accounts"][0]["storage_id"], first_id);

    login(
        &home,
        "auth",
        &bob_email,
        &["--account", &bob_email, "--host", &origin],
    );
    assert!(
        failure(&home.run(&["photos", "album", "list"])).contains("is not logged into Ente Photos")
    );
    login(&home, "locker", &alice_email, &["--account", "work"]);
    let accounts = home.json(&["account", "list"]);
    assert!(
        accounts
            .as_array()
            .unwrap()
            .iter()
            .any(|a| a["name"] == bob_email && a["selected"] == true)
    );
    assert!(
        accounts
            .as_array()
            .unwrap()
            .iter()
            .any(|a| a["name"] == "work" && a["apps"] == json!(["photos", "locker"]))
    );

    login(&home, "photos", &bob_email, &[]);
    let albums = home.json(&["photos", "album", "list"]);
    let mut ids: Vec<_> = albums
        .as_array()
        .unwrap()
        .iter()
        .map(|a| a["id"].as_str().unwrap().to_owned())
        .collect();
    ids.sort();
    let mut expected = vec![album.to_string(), bob_album.to_string()];
    expected.sort();
    assert_eq!(ids, expected);
    let shared = albums
        .as_array()
        .unwrap()
        .iter()
        .find(|a| a["id"] == monsoon["id"])
        .unwrap();
    assert_eq!(shared["name"], "Monsoon 🌧");
    assert_eq!(shared["ownerId"], alice_id);
    assert_eq!(shared["visibility"], "hidden");
    assert_eq!(
        home.json(&["photos", "album", "view", "Monsoon 🌧"]),
        *shared
    );
    assert_eq!(
        home.json(&["photos", "album", "view", "Monsoon 🌧", "--account", "work"]),
        *monsoon,
    );
    let shared_file = home.json(&["photos", "file", "view", &file_id]);
    assert_eq!(shared_file["ownerId"], alice_id);
    let shared_export = output_dir.path().join("shared-export");
    for flag in ["--exclude-shared", "--exclude-hidden"] {
        let result = home.json(&[
            "photos",
            "export",
            shared_export.to_str().unwrap(),
            "--album",
            "Monsoon 🌧",
            flag,
        ]);
        assert_eq!(result["copies"]["expected"], 0);
        assert!(!shared_export.join("Monsoon 🌧").exists());
    }
    let owned_export = output_dir.path().join("owned-export");
    assert_eq!(
        home.json(&[
            "photos",
            "export",
            owned_export.to_str().unwrap(),
            "--account",
            "work",
            "--album",
            "Monsoon 🌧",
            "--exclude-shared",
            "--exclude-hidden"
        ])["copies"]["completed"],
        1
    );
    home.json(&[
        "photos",
        "export",
        shared_export.to_str().unwrap(),
        "--album",
        "Monsoon 🌧",
    ]);
    assert_eq!(
        fs::read(shared_export.join("Monsoon 🌧/original.jpg"))?,
        original
    );
    let owned_record: Value = serde_json::from_slice(&fs::read(
        owned_export.join("Monsoon 🌧/metadata/original.jpg.json"),
    )?)?;
    assert_eq!(
        owned_record["ente"]["magicMetadata"],
        json!({"visibility": 0})
    );
    let album_record: Value =
        serde_json::from_slice(&fs::read(shared_export.join("Monsoon 🌧/metadata.json")).unwrap())
            .unwrap();
    assert_eq!(
        album_record["ente"]["sharedMagicMetadata"],
        json!({"visibility": 2})
    );
    let shared_sidecar = shared_export.join("Monsoon 🌧/metadata/original.jpg.json");
    let file_record: Value = serde_json::from_slice(&fs::read(&shared_sidecar).unwrap()).unwrap();
    assert!(file_record["ente"].get("magicMetadata").is_none());
    let adopted = TestHome::new();
    adopted.write_vault(&home.read_vault());
    let shared_original = shared_export.join("Monsoon 🌧/original.jpg");
    fs::write(&shared_original, vec![0; original.len()]).unwrap();
    let output = adopted.run(&[
        "photos",
        "export",
        shared_export.to_str().unwrap(),
        "--adopt",
    ]);
    assert!(failure(&output).contains("locally changed media"));
    assert_eq!(fs::read(&shared_original).unwrap(), vec![0; original.len()]);
    fs::remove_file(&shared_original).unwrap();
    adopted.json(&[
        "photos",
        "export",
        shared_export.to_str().unwrap(),
        "--adopt",
    ]);
    assert_eq!(
        fs::read(shared_export.join("Monsoon 🌧/original.jpg")).unwrap(),
        original
    );
    let output_path = output_dir.path().join("shared.jpg");
    success(home.run(&[
        "photos",
        "file",
        "download",
        &file_id,
        "--output",
        output_path.to_str().unwrap(),
    ]));
    assert_eq!(fs::read(output_path).unwrap(), original);

    reqwest::Client::new()
        .post(format!("{origin}/collections/unshare"))
        .header("x-auth-token", b64::encode_url_safe(&alice.secrets.token))
        .header("x-client-package", "io.ente.photos")
        .json(&json!({"collectionID":album,"email":bob_email}))
        .send()
        .await
        .unwrap()
        .error_for_status()
        .unwrap();
    for flag in ["--exclude-shared", "--exclude-hidden"] {
        let result = adopted.json(&["photos", "export", shared_export.to_str().unwrap(), flag]);
        assert_eq!(result["changes"]["movedToTrash"], 0);
        assert_eq!(
            fs::read(shared_export.join("Monsoon 🌧/original.jpg")).unwrap(),
            original
        );
    }
    adopted.json(&[
        "photos",
        "export",
        shared_export.to_str().unwrap(),
        "--exclude-album",
        &album.to_string(),
    ]);
    assert_eq!(
        fs::read(shared_export.join("Monsoon 🌧/original.jpg")).unwrap(),
        original
    );
    let revoked = adopted.json(&[
        "photos",
        "export",
        shared_export.to_str().unwrap(),
        "--album",
        &album.to_string(),
    ]);
    assert_eq!(revoked["copies"]["expected"], 0);
    assert_eq!(revoked["changes"]["movedToTrash"], 1);
    assert!(!shared_export.join("Monsoon 🌧/original.jpg").exists());
    assert_eq!(
        fs::read(shared_export.join("Trash/Monsoon 🌧/original.jpg")).unwrap(),
        original
    );
    let retained_record: Value = serde_json::from_slice(
        &fs::read(shared_export.join("Trash/Monsoon 🌧/metadata/original.jpg.json")).unwrap(),
    )
    .unwrap();
    assert_eq!(retained_record["ente"]["fileID"], file_id);
    assert_eq!(
        adopted.json(&[
            "photos",
            "export",
            shared_export.to_str().unwrap(),
            "--album",
            &album.to_string()
        ])["changes"]["movedToTrash"],
        0
    );

    login(&home, "photos", &alice_email, &["--account", "work"]);
    success(home.run(&["account", "switch", "work"]));
    let added_original = b"added after the first sync";
    let added_file = upload_file(&origin, &alice, album, &key, added_original, None)
        .await
        .to_string();
    assert_eq!(home.json(&["photos", "file", "list", "--offline"]), files);
    let refreshed = home.json(&["photos", "file", "list", "--all"]);
    assert_eq!(refreshed.as_array().unwrap().len(), 2);
    let added = refreshed
        .as_array()
        .unwrap()
        .iter()
        .find(|file| file["id"] == added_file)
        .unwrap();
    assert_eq!(added["type"], "unknown");
    assert_eq!(home.json(&["photos", "file", "view", &added_file]), *added);
    assert_eq!(
        home.json(&["photos", "file", "list", "--offline", "--all"]),
        refreshed
    );
    assert_eq!(
        home.json(&["photos", "file", "list", "--offline", "--limit", "1"]),
        json!([refreshed[0]])
    );
    let output_path = output_dir.path().join("unknown-type");
    success(home.run(&[
        "photos",
        "file",
        "download",
        &added_file,
        "--output",
        output_path.to_str().unwrap(),
    ]));
    assert_eq!(fs::read(output_path).unwrap(), added_original);

    for selector in ["Monsoon 🌧", &album.to_string()] {
        let (conflict, _) = create_album(&origin, &alice, selector, "album").await;
        let output = home.run(&["photos", "album", "view", selector, "--json"]);
        let error = failure(&output);
        assert!(error.contains("is ambiguous"));
        assert!(error.contains(&format!("{album}  \"Monsoon 🌧\"")));
        assert!(error.contains(&format!("{conflict}  {selector:?}")));
        assert!(output.stdout.is_empty());
        let ambiguous_export = output_dir.path().join("ambiguous-export");
        let output = home.run(&[
            "photos",
            "export",
            ambiguous_export.to_str().unwrap(),
            "--album",
            selector,
            "--json",
        ]);
        assert!(failure(&output).contains("is ambiguous"));
        assert!(output.stdout.is_empty());
        assert!(!ambiguous_export.exists());
        assert_eq!(
            home.json(&["photos", "album", "view", &conflict.to_string()])["id"],
            conflict.to_string(),
        );
    }
    let state = home.read_vault();
    assert_eq!(state["accounts"].as_array().unwrap().len(), 3);
    assert_eq!(state["selected"], first_id);
    assert_eq!(state["accounts"][0]["name"], "work");
    assert!(!serde_json::to_string(&state).unwrap().contains(PASSWORD));
    let before = fs::read(home.dir.path().join("vault.json")).unwrap();
    for name in [Some("work"), None] {
        let mut args = vec!["account", "login", "--app", "photos", "--input", "-"];
        if let Some(name) = name {
            args.extend(["--account", name]);
        }
        assert!(
            failure(&home.with_input(&args, &credentials(&bob_email)))
                .contains("identity does not match")
        );
        assert_eq!(
            fs::read(home.dir.path().join("vault.json")).unwrap(),
            before
        );
    }

    let token: Vec<u8> =
        serde_json::from_value(state["accounts"][0]["sessions"]["photos"]["token"].clone())
            .unwrap();
    assert_eq!(
        success(home.run(&["account", "logout", "--app", "photos"])).stdout,
        b"Logged out of Ente Photos for \"work\".\n"
    );
    let response = reqwest::Client::new()
        .get(format!("{origin}/collections/v2"))
        .header("x-auth-token", b64::encode_url_safe(&token))
        .header("x-client-package", "io.ente.photos")
        .send()
        .await
        .unwrap();
    assert_eq!(response.status(), reqwest::StatusCode::UNAUTHORIZED);
    failure(&home.run(&["photos", "album", "list"]));
    assert_eq!(
        home.json(&["account", "view", "--account", "work"])["apps"],
        json!(["locker"])
    );
    let account_dir = home
        .dir
        .path()
        .join("accounts")
        .join(first_id.as_str().unwrap());
    assert!(account_dir.join("data.db").is_file());
    success(home.run(&["account", "logout", "--account", "work", "--local"]));
    assert!(!account_dir.exists());
    assert!(!account_dir.with_extension("lock").exists());

    for entry in fs::read_dir(home.dir.path()).unwrap() {
        let entry = entry.unwrap();
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            assert_eq!(entry.metadata().unwrap().permissions().mode() & 0o077, 0);
        }
        if entry.file_type().unwrap().is_dir() {
            continue;
        }
        let bytes = fs::read(entry.path()).unwrap();
        assert!(
            !bytes
                .windows(alice_email.len())
                .any(|b| b == alice_email.as_bytes())
        );
        assert!(
            !bytes
                .windows(PASSWORD.len())
                .any(|b| b == PASSWORD.as_bytes())
        );
    }
    Ok(())
}

pub(super) fn login(home: &TestHome, app: &str, email: &str, options: &[&str]) {
    let mut args = vec!["account", "login", "--app", app, "--input", "-", "--json"];
    args.extend_from_slice(options);
    let output = success(home.with_input(&args, &credentials(email)));
    let result: Value = serde_json::from_slice(&output.stdout).unwrap();
    assert_eq!(result["app"], app);
    assert_eq!(
        result["account"],
        home.json(&[
            "account",
            "view",
            "--account",
            result["account"]["name"].as_str().unwrap()
        ])
    );
}

fn credentials(email: &str) -> Vec<u8> {
    serde_json::to_vec(&json!({"email": email, "password": PASSWORD, "otp": HARDCODED_OTT}))
        .unwrap()
}

pub(super) async fn create_account(origin: &str, email: &str) -> AuthenticatedAccount {
    let client =
        AccountsClient::new(AccountsClientConfig::new("io.ente.photos").with_origin(origin))
            .unwrap();
    client.send_otp(email, "signup", false).await.unwrap();
    let response = client
        .verify_email(email, HARDCODED_OTT, Some("testAccount"))
        .await
        .unwrap();
    Signup::verified(email.into(), response)
        .unwrap()
        .prepare(&client, PASSWORD)
        .await
        .unwrap()
        .finish(&client)
        .await
        .unwrap()
}

#[cfg(unix)]
async fn session_count(origin: &str, owner: &AuthenticatedAccount) -> usize {
    let body: Value = reqwest::Client::new()
        .get(format!("{origin}/users/sessions"))
        .header("x-auth-token", b64::encode_url_safe(&owner.secrets.token))
        .header("x-client-package", "io.ente.photos")
        .send()
        .await
        .unwrap()
        .error_for_status()
        .unwrap()
        .json()
        .await
        .unwrap();
    body["sessions"].as_array().unwrap().len()
}

async fn create_album(
    origin: &str,
    owner: &AuthenticatedAccount,
    name: &str,
    kind: &str,
) -> (i64, Key) {
    let key = Key::generate();
    let wrapped = secretbox::encrypt(
        key.as_bytes(),
        &Key::try_from_slice(&owner.secrets.master_key).unwrap(),
    );
    let encrypted_name = secretbox::encrypt(name.as_bytes(), &key);
    let response: Value = reqwest::Client::new().post(format!("{origin}/collections"))
        .header("x-auth-token", b64::encode_url_safe(&owner.secrets.token)).header("x-client-package", "io.ente.photos")
        .json(&json!({
            "encryptedKey": b64::encode(&wrapped.encrypted_data), "keyDecryptionNonce": b64::encode(wrapped.nonce.as_bytes()),
            "name": "", "encryptedName": b64::encode(&encrypted_name.encrypted_data),
            "nameDecryptionNonce": b64::encode(encrypted_name.nonce.as_bytes()), "type": kind, "attributes": {"version": 1}
        })).send().await.unwrap().error_for_status().unwrap().json().await.unwrap();
    (response["collection"]["id"].as_i64().unwrap(), key)
}

async fn share_album(
    origin: &str,
    owner: &AuthenticatedAccount,
    recipient: &AuthenticatedAccount,
    email: &str,
    album: i64,
    key: &Key,
) -> TestResult {
    let keys = &recipient.key_attributes;
    let pq_public_key = keys
        .pq_key_attributes
        .as_ref()
        .map(|k| k.public_key.as_str());
    let shared_key = pq::seal(
        key.as_bytes(),
        &pq::Recipient::new(&keys.public_key, pq_public_key)?,
        pq::COLLECTION_KEY,
        &pq::aad(album),
    )?;
    reqwest::Client::new()
        .post(format!("{origin}/collections/share"))
        .header("x-auth-token", b64::encode_url_safe(&owner.secrets.token))
        .header("x-client-package", "io.ente.photos")
        .json(&json!({
            "collectionID": album, "email": email, "pqEncryptedKey": shared_key.pq, "role": "VIEWER"
        }))
        .send()
        .await?
        .error_for_status()?;
    Ok(())
}

async fn upload_file(
    origin: &str,
    owner: &AuthenticatedAccount,
    album: i64,
    collection_key: &Key,
    original: &[u8],
    file_type: Option<i32>,
) -> i64 {
    let mut metadata = json!({"title":"original.jpg","creationTime":1_700_000_000_000_000i64,"modificationTime":1_700_000_000_000_000i64});
    if let Some(kind) = file_type {
        metadata["fileType"] = json!(kind);
    }
    upload_fixture(origin, owner, album, collection_key, original, metadata)
        .await
        .0
}

async fn upload_fixture(
    origin: &str,
    owner: &AuthenticatedAccount,
    album: i64,
    collection_key: &Key,
    original: &[u8],
    metadata: Value,
) -> (i64, Key) {
    upload_reader(origin, owner, album, collection_key, original, metadata).await
}

async fn upload_reader(
    origin: &str,
    owner: &AuthenticatedAccount,
    album: i64,
    collection_key: &Key,
    mut original: impl std::io::Read,
    metadata: Value,
) -> (i64, Key) {
    let client = reqwest::Client::new();
    let token = b64::encode_url_safe(&owner.secrets.token);
    let key = Key::generate();
    let wrapped = secretbox::encrypt(key.as_bytes(), collection_key);
    let mut encrypted = Md5Writer::new(tempfile::tempfile().unwrap());
    let header = stream::encrypt_file(&mut original, &mut encrypted, &key).unwrap();
    let (mut encrypted, checksum) = encrypted.finalize();
    std::io::Seek::rewind(&mut encrypted).unwrap();
    let thumbnail = blob::encrypt(b"thumbnail", &key).unwrap();
    let mut object_keys = Vec::new();
    let mut thumbnail_checksum = Md5Writer::new(std::io::sink());
    thumbnail_checksum
        .write_all(&thumbnail.encrypted_data)
        .unwrap();
    let objects: [(Box<dyn std::io::Read + Send>, u64, String); 2] = [
        (
            Box::new(encrypted.try_clone().unwrap()),
            encrypted.metadata().unwrap().len(),
            b64::encode(&checksum),
        ),
        (
            Box::new(std::io::Cursor::new(thumbnail.encrypted_data.clone())),
            thumbnail.encrypted_data.len() as u64,
            b64::encode(&thumbnail_checksum.finalize().1),
        ),
    ];
    for (bytes, size, checksum) in objects {
        let upload: Value = client
            .post(format!("{origin}/files/upload-url"))
            .header("x-auth-token", &token)
            .header("x-client-package", "io.ente.photos")
            .json(&json!({"contentLength": size, "contentMD5": checksum}))
            .send()
            .await
            .unwrap()
            .error_for_status()
            .unwrap()
            .json()
            .await
            .unwrap();
        let body = futures_util::stream::try_unfold(bytes, |mut input| async move {
            let mut chunk = vec![0; 64 * 1024];
            let count = input.read(&mut chunk)?;
            chunk.truncate(count);
            Ok::<_, std::io::Error>((count > 0).then_some((chunk, input)))
        });
        client
            .put(upload["url"].as_str().unwrap())
            .header("content-md5", checksum)
            .header("content-length", size)
            .body(reqwest::Body::wrap_stream(body))
            .send()
            .await
            .unwrap()
            .error_for_status()
            .unwrap();
        object_keys.push(upload["objectKey"].as_str().unwrap().to_owned());
    }
    let metadata = blob::encrypt_json(&metadata, &key).unwrap();
    let result: Value = client.post(format!("{origin}/files"))
        .header("x-auth-token", &token).header("x-client-package", "io.ente.photos")
        .json(&json!({
            "collectionID": album, "encryptedKey": b64::encode(&wrapped.encrypted_data),
            "keyDecryptionNonce": b64::encode(wrapped.nonce.as_bytes()),
            "file": {"objectKey": object_keys[0], "decryptionHeader": b64::encode(header.as_bytes())},
            "thumbnail": {"objectKey": object_keys[1], "decryptionHeader": b64::encode(thumbnail.decryption_header.as_bytes())},
            "metadata": {"encryptedData": b64::encode(&metadata.encrypted_data),
                "decryptionHeader": b64::encode(metadata.decryption_header.as_bytes())}
        })).send().await.unwrap().error_for_status().unwrap().json().await.unwrap();
    (result["id"].as_i64().unwrap(), key)
}

async fn set_album_metadata(
    origin: &str,
    user: &AuthenticatedAccount,
    album: i64,
    key: &Key,
    metadata_kind: &str,
    data: Value,
) {
    let metadata = blob::encrypt_json(&data, key).unwrap();
    reqwest::Client::new()
        .put(format!("{origin}/collections/{metadata_kind}"))
        .header("x-auth-token", b64::encode_url_safe(&user.secrets.token))
        .header("x-client-package", "io.ente.photos")
        .json(&json!({"id": album, "magicMetadata": {
            "version": 1, "count": data.as_object().unwrap().len(),
            "data": b64::encode(&metadata.encrypted_data),
            "header": b64::encode(metadata.decryption_header.as_bytes())
        }}))
        .send()
        .await
        .unwrap()
        .error_for_status()
        .unwrap();
}

#[path = "export.rs"]
mod export;

#[path = "duplicates_museum.rs"]
mod duplicates;

#[path = "pending_museum.rs"]
mod pending;

#[path = "invitations_museum.rs"]
mod invitations;

#[path = "people_museum.rs"]
mod people;

#[path = "discover_museum.rs"]
mod discover;

#[path = "similar_museum.rs"]
mod similar;

#[path = "rewind_museum.rs"]
mod rewind;

#[cfg(unix)]
#[path = "memories_museum.rs"]
mod memories;
