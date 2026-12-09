use super::{files::*, *};

fn upload(id: i64, key: &Key, added_at: i64) -> Value {
    let (mut file, _) = remote_file_with(
        id,
        key,
        b"pending original",
        &json!({"title": format!("guest-{id}.jpg"), "fileType": 0, "creationTime": 1_700_000_000_000_000i64}),
        &json!({}),
    );
    file["moderationStatus"] = json!("PENDING");
    file["collectionAddedAt"] = json!(added_at);
    file
}

#[test]
fn pending_uploads_list_newest_first_and_review_by_id() {
    let mut server = mockito::Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    let key = Key::generate();
    server
        .mock("GET", "/collections/v2")
        .match_query(mockito::Matcher::Any)
        .with_body(
            json!({"collections": [collection(1, "Party", &key), collection(2, "Quiet", &key)]})
                .to_string(),
        )
        .expect_at_least(1)
        .create();
    server
        .mock("GET", "/collections/v2/diff")
        .match_query(mockito::Matcher::UrlEncoded(
            "collectionID".into(),
            "2".into(),
        ))
        .with_body(json!({"diff": [], "hasMore": false}).to_string())
        .create();
    let mut broken = upload(12, &key, 7);
    broken["metadata"]["encryptedData"] = json!("broken");
    let mut live = upload(13, &key, 8);
    live.as_object_mut().unwrap().remove("moderationStatus");
    server
        .mock("GET", "/collections/v2/diff")
        .match_query(mockito::Matcher::AllOf(vec![
            mockito::Matcher::UrlEncoded("collectionID".into(), "1".into()),
            mockito::Matcher::UrlEncoded("includePending".into(), "true".into()),
        ]))
        .with_body(
            json!({"diff": [upload(10, &key, 5), upload(11, &key, 9), broken, live], "hasMore": false})
                .to_string(),
        )
        .expect_at_least(1)
        .create();

    let output = home.run(&["photos", "album", "pending", "list", "Party", "--json"]);
    let error = failure(&output);
    assert!(
        error.contains("1 pending upload could not be read; review by ID: 12"),
        "{error}"
    );
    assert!(error.contains("pending uploads are incomplete"), "{error}");
    let listed: Value = serde_json::from_slice(&output.stdout).unwrap();
    assert_eq!(listed.as_array().unwrap().len(), 2);
    assert_eq!(listed[0]["id"], "11");
    assert_eq!(listed[0]["name"], "guest-11.jpg");
    assert_eq!(listed[0]["albumIds"], json!(["1"]));
    assert_eq!(listed[0]["uploadedAt"], "1970-01-01T00:00:00.000009Z");
    assert_eq!(listed[1]["id"], "10");
    let table = home.run(&["photos", "album", "pending", "list", "Party"]);
    let table = String::from_utf8_lossy(&table.stdout);
    assert!(
        table.lines().next().unwrap().contains("UPLOADED"),
        "{table}"
    );
    assert!(table.contains("1970-01-01T00:00:00.000009Z"), "{table}");
    let quiet = success(home.run(&["photos", "album", "pending", "list", "Quiet"]));
    assert_eq!(
        String::from_utf8_lossy(&quiet.stdout),
        "No uploads waiting for approval in \"Quiet\".\n"
    );

    let untouched = server
        .mock(
            "POST",
            mockito::Matcher::Regex("^/collections/pending-files/".into()),
        )
        .expect(0)
        .create();
    let preview = home.json(&[
        "photos",
        "album",
        "pending",
        "approve",
        "Party",
        "10",
        "--dry-run",
        "--no-input",
    ]);
    assert_eq!(
        preview,
        json!({"dryRun": true, "action": "approve", "albumId": "1", "fileIds": ["10"]})
    );
    let error = failure(&home.run(&[
        "photos", "album", "pending", "approve", "Party", "13", "--yes",
    ]));
    assert!(error.contains("no pending upload matches 13"), "{error}");
    untouched.assert();
    untouched.remove();

    let reject = server
        .mock("POST", "/collections/pending-files/reject")
        .match_body(mockito::Matcher::Json(
            json!({"collectionID": 1, "fileIDs": [12]}),
        ))
        .expect(1)
        .create();
    let rejected = home.json(&[
        "photos",
        "album",
        "pending",
        "reject",
        "1",
        "12",
        "--yes",
        "--no-input",
    ]);
    assert_eq!(rejected["fileIds"], json!(["12"]));
    reject.assert();
    let approve = server
        .mock("POST", "/collections/pending-files/approve")
        .match_body(mockito::Matcher::Json(
            json!({"collectionID": 1, "fileIDs": [11, 10, 12]}),
        ))
        .expect(1)
        .create();
    let output = success(home.run(&[
        "photos", "album", "pending", "approve", "Party", "--all", "--yes",
    ]));
    assert_eq!(
        String::from_utf8_lossy(&output.stdout),
        "Approved 3 uploads in \"Party\".\n"
    );
    approve.assert();
}

#[test]
fn pending_uploads_are_for_owners_and_admins() {
    let mut server = mockito::Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    let user = home.read_vault()["accounts"][0]["user_id"]
        .as_i64()
        .unwrap();
    let key = Key::generate();
    let secret = ente_core::crypto::SecretKey::from_seed(&[0; 32]).unwrap();
    let mut shared = collection(1, "Party", &key);
    shared["owner"]["id"] = json!(user + 1);
    shared["sharees"] = json!([{"id": user, "role": "COLLABORATOR"}]);
    shared["encryptedKey"] = json!(b64::encode(
        &ente_core::crypto::sealed::seal(key.as_bytes(), &secret.public_key()).unwrap()
    ));
    shared.as_object_mut().unwrap().remove("keyDecryptionNonce");
    server
        .mock("GET", "/collections/v2")
        .match_query(mockito::Matcher::Any)
        .with_body(json!({"collections": [shared]}).to_string())
        .expect_at_least(1)
        .create();
    let pending = server
        .mock("GET", "/collections/v2/diff")
        .match_query(mockito::Matcher::Any)
        .expect(0)
        .create();

    let error = failure(&home.run(&["photos", "album", "pending", "list", "Party"]));
    assert!(
        error.contains("only the owner and admins of \"Party\" can review its uploads"),
        "{error}"
    );
    pending.assert();
}

#[test]
fn pending_reviews_require_explicit_selection_and_confirmation_without_a_terminal() {
    let home = TestHome::new();
    for (command, args, expected) in [
        (
            "list",
            vec!["Party", "--offline"],
            "requires network access",
        ),
        (
            "approve",
            vec!["Party", "--all", "--yes", "--offline"],
            "requires network access",
        ),
        (
            "approve",
            vec!["Party", "--yes", "--no-input"],
            "supply file IDs or --all",
        ),
        ("reject", vec!["Party", "10", "--no-input"], "supply --yes"),
        (
            "reject",
            vec!["Party", "10", "--all", "--yes"],
            "cannot be used with",
        ),
    ] {
        let mut full = vec!["photos", "album", "pending", command];
        full.extend(args);
        let error = failure(&home.run(&full));
        assert!(error.contains(expected), "{error}");
    }
    assert_eq!(fs::read_dir(home.dir.path()).unwrap().count(), 0);
    let help = success(home.run(&["help", "photos", "album", "pending", "approve"]));
    let help = String::from_utf8_lossy(&help.stdout);
    assert!(help.contains("ente photos album pending approve Holidays 1580559962386999 --dry-run"));
}
