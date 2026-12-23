#![cfg(test)]
#![cfg(feature = "museum")]

use ente_accounts::{AccountsClient, AccountsClientConfig};
use ente_core::b64;
use ente_test_support::{Museum, TestResult, account_fixture};
use mockito::{Matcher, Server, ServerGuard};
use serde_json::{Value, json};
use std::sync::{Mutex, mpsc};
use std::time::Duration;

#[test]
#[ignore = "requires a running iOS simulator or Android emulator"]
fn login_restore_and_server_logout() -> TestResult {
    Museum::run_async(|server| async move {
        let fixture =
            account_fixture::create_account_for_app(&server, "native-login", "io.ente.photos")
                .await?;
        let ios = std::env::var("ENTE_TEST_IOS_DESTINATION");
        let android = std::env::var("ENTE_TEST_ANDROID_SERIAL");
        assert!(ios.is_ok() || android.is_ok());
        if let Ok(destination) = ios {
            let (gated, control) = gated_login(&server, &fixture).await?;
            let repo = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../..");
            let mut command = std::process::Command::new("xcodebuild");
            command.current_dir(repo).args([
                "-project",
                "apple/apps/photos-lab/PhotosLab.xcodeproj",
                "-scheme",
                "PhotosLab",
                "-destination",
                &destination,
                "test",
            ]);
            if let Ok(path) = std::env::var("ENTE_TEST_IOS_DERIVED_DATA") {
                command.args(["-derivedDataPath", &path]);
            }
            let status = command
                .arg(format!("ENTE_TEST_API_ORIGIN={server}"))
                .arg(format!("ENTE_TEST_EMAIL={}", fixture.email))
                .arg(format!("ENTE_TEST_RACE_ORIGIN={}", gated.url()))
                .arg(format!("ENTE_TEST_RACE_CONTROL={}", control.url()))
                .status()?;
            assert!(status.success(), "iOS login tests failed");
        }
        if let Ok(serial) = android {
            let (gated, control) = gated_login(&server, &fixture).await?;
            run_android_tests(
                &serial,
                &server,
                &fixture.email,
                &gated.url(),
                &control.url(),
            )?;
        }
        Ok(())
    })
}

fn run_android_tests(
    serial: &str,
    server: &str,
    email: &str,
    race: &str,
    control: &str,
) -> TestResult {
    let adb = std::env::var("ENTE_TEST_ADB").unwrap_or_else(|_| "adb".into());
    let ports = [server, race, control]
        .map(|origin| format!("tcp:{}", url::Url::parse(origin).unwrap().port().unwrap()));
    let result = (|| -> TestResult {
        for port in &ports {
            let status = std::process::Command::new(&adb)
                .args(["-s", serial, "reverse", port, port])
                .status()?;
            assert!(status.success(), "adb reverse failed");
        }
        for method in [
            "testLoginAndStartSignup",
            "testResumeSignupAndSwitchAccounts",
            "testRestoreAndLogout",
            "testLoginAfterSignup",
            "testLateLoginAfterCancellation",
        ] {
            let status = std::process::Command::new(&adb)
                .args([
                    "-s",
                    serial,
                    "shell",
                    "am",
                    "force-stop",
                    "io.ente.photos.lab",
                ])
                .status()?;
            assert!(status.success(), "failed to stop Photos Lab");
            let output = std::process::Command::new(&adb)
                .args([
                    "-s",
                    serial,
                    "shell",
                    "am",
                    "instrument",
                    "-w",
                    "-r",
                    "-e",
                    "class",
                    &format!("io.ente.photos.lab.LoginTest#{method}"),
                    "-e",
                    "server",
                    server,
                    "-e",
                    "email",
                    email,
                    "-e",
                    "raceServer",
                    race,
                    "-e",
                    "raceControl",
                    control,
                    "io.ente.photos.lab.test/androidx.test.runner.AndroidJUnitRunner",
                ])
                .output()?;
            let report = String::from_utf8_lossy(&output.stdout);
            println!("{report}");
            if !output.status.success() || !report.contains("OK (1 test)") {
                return Err(format!("Android {method} failed").into());
            }
        }
        Ok(())
    })();
    for port in &ports {
        let _ = std::process::Command::new(&adb)
            .args(["-s", serial, "reverse", "--remove", port])
            .status();
    }
    result
}

async fn gated_login(
    server: &str,
    fixture: &account_fixture::TestAccount,
) -> TestResult<(ServerGuard, ServerGuard)> {
    let client =
        AccountsClient::new(AccountsClientConfig::new("io.ente.photos").with_origin(server))?;
    let attributes = client.get_srp_attributes(&fixture.email).await?;
    assert!(
        !attributes.is_email_mfa_enabled,
        "fixture requires SRP login"
    );
    let mut gated = Server::new_async().await;
    gated
        .mock("GET", Matcher::Any)
        .with_body(json!({"attributes": attributes}).to_string())
        .create_async()
        .await;
    let (held_tx, held_rx) = mpsc::sync_channel(1);
    let (release_tx, release_rx) = mpsc::sync_channel(1);
    let release_rx = Mutex::new(release_rx);
    let (revoked_tx, revoked_rx) = mpsc::sync_channel(1);
    let runtime = tokio::runtime::Handle::current();
    gated
        .mock("POST", Matcher::Any)
        .with_body_from_request(move |request| {
            std::thread::scope(|scope| {
                scope
                    .spawn(|| {
                        runtime.block_on(async {
                            if request.path() == "/users/logout" {
                                let token = request.headers()["x-auth-token"].to_str().unwrap();
                                let session = client.with_auth_token(token.to_owned());
                                session.get_session_validity().await.unwrap();
                                session.logout().await.unwrap();
                                assert!(matches!(
                                    session.get_session_validity().await,
                                    Err(ente_accounts::Error::SessionInvalid)
                                ));
                                revoked_tx.send(()).unwrap();
                                return b"{}".to_vec();
                            }
                            let body: Value =
                                serde_json::from_slice(request.body().unwrap()).unwrap();
                            let user_id = body["srpUserID"].as_str().unwrap().parse().unwrap();
                            match request.path() {
                                "/users/srp/create-session" => {
                                    let public =
                                        b64::decode(body["srpA"].as_str().unwrap()).unwrap();
                                    let response =
                                        client.create_srp_session(&user_id, &public).await.unwrap();
                                    serde_json::to_vec(&response).unwrap()
                                }
                                "/users/srp/verify-session" => {
                                    let session =
                                        body["sessionID"].as_str().unwrap().parse().unwrap();
                                    let proof =
                                        b64::decode(body["srpM1"].as_str().unwrap()).unwrap();
                                    let response = client
                                        .verify_srp_session(&user_id, &session, &proof)
                                        .await
                                        .unwrap();
                                    held_tx.send(()).unwrap();
                                    release_rx
                                        .lock()
                                        .unwrap()
                                        .recv_timeout(Duration::from_secs(60))
                                        .unwrap();
                                    serde_json::to_vec(&response).unwrap()
                                }
                                path => panic!("unexpected gated login request: {path}"),
                            }
                        })
                    })
                    .join()
                    .unwrap()
            })
        })
        .create_async()
        .await;
    let mut control = Server::new_async().await;
    let session = fixture.session_for_app(server, "io.ente.photos", "native-login")?;
    let runtime = tokio::runtime::Handle::current();
    control
        .mock("GET", "/expire")
        .with_body_from_request(move |_| {
            std::thread::scope(|scope| {
                scope
                    .spawn(|| {
                        runtime.block_on(async {
                            let devices = ente_accounts::sessions::list(&session).await.unwrap();
                            let device = devices.iter().find(|d| !d.is_current).unwrap();
                            ente_accounts::sessions::revoke(&session, &device.id)
                                .await
                                .unwrap();
                        })
                    })
                    .join()
                    .unwrap();
            });
            Vec::new()
        })
        .create_async()
        .await;
    let held_rx = Mutex::new(held_rx);
    control
        .mock("GET", "/held")
        .with_body_from_request(move |_| {
            held_rx
                .lock()
                .unwrap()
                .recv_timeout(Duration::from_secs(60))
                .unwrap();
            Vec::new()
        })
        .create_async()
        .await;
    let revoked_rx = Mutex::new(revoked_rx);
    control
        .mock("GET", "/release")
        .with_body_from_request(move |_| {
            release_tx.send(()).unwrap();
            match revoked_rx
                .lock()
                .unwrap()
                .recv_timeout(Duration::from_secs(10))
            {
                Ok(()) => b"revoked".to_vec(),
                Err(_) => b"timeout".to_vec(),
            }
        })
        .create_async()
        .await;
    Ok((gated, control))
}
