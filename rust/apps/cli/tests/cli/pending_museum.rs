use super::*;

#[test]
fn pending_uploads_list_approve_and_reject_against_museum() -> TestResult {
    Museum::run(|museum| {
        tokio::runtime::Runtime::new()?.block_on(async {
            let origin = museum.endpoint();
            let email = format!("pending-{}@example.org", Uuid::new_v4());
            let owner = create_account(origin, &email).await;
            let (album, album_key) = create_album(origin, &owner, "Party", "album").await;
            let mut ids = Vec::new();
            for name in ["live", "first", "second", "third", "fourth"] {
                ids.push(
                    upload_fixture(origin, &owner, album, &album_key, b"pending original", json!({
                        "title": format!("{name}.jpg"), "fileType": 0, "creationTime": 1_700_000_000_000_000i64
                    }))
                    .await
                    .0,
                );
            }
            let (live, first, second, third, fourth) = (ids[0], ids[1], ids[2], ids[3], ids[4]);
            let home = TestHome::new();
            login(&home, "photos", &email, &["--host", origin, "--no-input"]);
            assert_eq!(home.json(&["photos", "album", "pending", "list", "Party"]), json!([]));

            let hold = |ids: &[i64]| {
                let ids = ids.iter().map(i64::to_string).collect::<Vec<_>>().join(",");
                museum.execute_sql(&format!(
                    "UPDATE collection_files SET moderation_status = 'PENDING' WHERE collection_id = {album} AND file_id IN ({ids})"
                ))
            };
            let listed = |value: &Value| {
                let mut ids: Vec<_> = value
                    .as_array()
                    .unwrap()
                    .iter()
                    .map(|file| file["id"].as_str().unwrap().parse::<i64>().unwrap())
                    .collect();
                ids.sort();
                ids
            };
            hold(&[first, second, third, fourth])?;

            let pending = home.json(&["photos", "album", "pending", "list", "Party"]);
            assert_eq!(listed(&pending), [first, second, third, fourth]);
            assert_eq!(pending[0]["albumIds"], json!([album.to_string()]));
            assert!(pending.as_array().unwrap().iter().any(|file| file["name"] == "first.jpg"));
            let album_id = album.to_string();
            let visible = home.json(&["photos", "file", "list", "--album", &album_id]);
            assert!(listed(&visible).contains(&live));
            assert!(!listed(&visible).contains(&first));

            let error = failure(&home.run(&["photos", "album", "pending", "approve", "Party", "--no-input"]));
            assert!(error.contains("supply file IDs or --all"), "{error}");
            let error = failure(&home.run(&[
                "photos", "album", "pending", "approve", "Party", &first.to_string(), "--no-input",
            ]));
            assert!(error.contains("requires confirmation"), "{error}");
            let error = failure(&home.run(&[
                "photos", "album", "pending", "approve", "Party", &live.to_string(), "--yes", "--no-input",
            ]));
            assert!(error.contains("no pending upload matches"), "{error}");
            let error = failure(&home.run(&["photos", "album", "pending", "list", "Party", "--offline"]));
            assert!(error.contains("requires network access"), "{error}");

            let preview = home.json(&[
                "photos", "album", "pending", "approve", "Party", &first.to_string(), "--dry-run", "--no-input",
            ]);
            assert_eq!(preview["dryRun"], true);
            assert_eq!(preview["fileIds"], json!([first.to_string()]));
            assert_eq!(listed(&home.json(&["photos", "album", "pending", "list", "Party"])).len(), 4);

            let approved = home.json(&[
                "photos", "album", "pending", "approve", &album_id, &first.to_string(), "--yes", "--no-input",
            ]);
            assert_eq!(approved, json!({
                "dryRun": false, "action": "approve", "albumId": album_id, "fileIds": [first.to_string()]
            }));
            let rejected = home.json(&[
                "photos", "album", "pending", "reject", "Party", &second.to_string(), "--yes", "--no-input",
            ]);
            assert_eq!(rejected["action"], "reject");
            assert_eq!(listed(&home.json(&["photos", "album", "pending", "list", "Party"])), [third, fourth]);
            let visible = listed(&home.json(&["photos", "file", "list", "--album", &album_id]));
            assert!(visible.contains(&first));
            assert!(!visible.contains(&second));
            assert_eq!(
                museum.query_sql(&format!(
                    "SELECT moderation_status FROM collection_files WHERE collection_id = {album} AND file_id = {second}"
                ))?.trim(),
                "REJECTED"
            );

            let unreadable = upload_fixture(origin, &owner, album, &Key::generate(), b"pending original", json!({
                "title": "unreadable.jpg", "fileType": 0, "creationTime": 1_700_000_000_000_000i64
            }))
            .await
            .0;
            hold(&[unreadable])?;
            let output = home.run(&["photos", "album", "pending", "list", "Party", "--json"]);
            let error = failure(&output);
            assert!(error.contains(&unreadable.to_string()), "{error}");
            assert!(error.contains("pending uploads are incomplete"), "{error}");
            assert_eq!(listed(&serde_json::from_slice(&output.stdout)?), [third, fourth]);
            let rejected = home.json(&[
                "photos", "album", "pending", "reject", "Party", &unreadable.to_string(), "--yes", "--no-input",
            ]);
            assert_eq!(rejected["fileIds"], json!([unreadable.to_string()]));

            let all = home.json(&["photos", "album", "pending", "approve", "Party", "--all", "--yes"]);
            assert_eq!(all["fileIds"].as_array().unwrap().len(), 2);
            assert_eq!(home.json(&["photos", "album", "pending", "list", "Party"]), json!([]));
            let empty = home.json(&["photos", "album", "pending", "reject", "Party", "--all", "--yes"]);
            assert_eq!(empty["fileIds"], json!([]));

            #[cfg(unix)]
            {
                hold(&[third, fourth])?;
                let pending = || home.json(&["photos", "album", "pending", "list", "Party"]);
                for (action, mode, left) in [
                    ("approve", "none", 2),
                    ("reject", "decline", 2),
                    ("reject", "confirm", 1),
                    ("approve", "confirm", 0),
                ] {
                    let output = Command::new("python3")
                        .arg(concat!(env!("CARGO_MANIFEST_DIR"), "/tests/cli/pending_prompt.py"))
                        .arg(cli_binary())
                        .args([action, mode])
                        .env_clear()
                        .env("ENTE_CLI_HOME", home.dir.path())
                        .env("ENTE_CLI_VAULT_KEY", b64::encode(home.key.as_bytes()))
                        .output()?;
                    assert!(
                        output.status.success(),
                        "{action} {mode}: {}",
                        String::from_utf8_lossy(&output.stderr)
                    );
                    assert_eq!(pending().as_array().unwrap().len(), left, "{action} {mode}");
                }
                let visible = listed(&home.json(&["photos", "file", "list", "--album", &album_id]));
                assert_eq!(
                    [third, fourth].iter().filter(|id| visible.contains(id)).count(),
                    1
                );
            }
            Ok(())
        })
    })
}
