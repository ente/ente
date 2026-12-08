use super::{files::*, *};

fn reviewed(server: &mut mockito::Server, files: Vec<Value>) -> mockito::Mock {
    server
        .mock("GET", "/collections/v2/diff")
        .match_query(mockito::Matcher::Regex(
            "^collectionID=1&sinceTime=\\d+$".into(),
        ))
        .with_body(json!({"diff": files, "hasMore": false}).to_string())
        .expect(1)
        .create()
}

fn resolved(id: i64, key: &Key, deleted: bool) -> Value {
    let mut file = upload(id, key, 1);
    file.as_object_mut().unwrap().remove("moderationStatus");
    file["isDeleted"] = json!(deleted);
    file
}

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
        .with_body(json!({"collections": [collection(1, "Party", &key)]}).to_string())
        .expect_at_least(1)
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

    let output = home.run(&["photos", "pending", "list", "Party", "--json"]);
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
    assert_eq!(listed[1]["id"], "10");

    let untouched = server
        .mock(
            "POST",
            mockito::Matcher::Regex("^/collections/pending-files/".into()),
        )
        .expect(0)
        .create();
    let preview = home.json(&[
        "photos",
        "pending",
        "approve",
        "Party",
        "10",
        "--dry-run",
        "--no-input",
    ]);
    assert_eq!(
        preview,
        json!({"dryRun": true, "action": "approve", "albumId": "1", "fileIds": ["10"], "skippedFileIds": []})
    );
    let error = failure(&home.run(&["photos", "pending", "approve", "Party", "13", "--yes"]));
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
    let confirmed = reviewed(&mut server, vec![resolved(12, &key, true)]);
    let rejected = home.json(&[
        "photos",
        "pending",
        "reject",
        "1",
        "12",
        "--yes",
        "--no-input",
    ]);
    assert_eq!(rejected["fileIds"], json!(["12"]));
    assert_eq!(rejected["skippedFileIds"], json!([]));
    reject.assert();
    confirmed.assert();
    confirmed.remove();
    let approve = server
        .mock("POST", "/collections/pending-files/approve")
        .match_body(mockito::Matcher::Json(
            json!({"collectionID": 1, "fileIDs": [11, 10, 12]}),
        ))
        .expect(1)
        .create();
    let confirmed = reviewed(
        &mut server,
        vec![
            resolved(10, &key, false),
            resolved(11, &key, false),
            resolved(12, &key, true),
        ],
    );
    let output = success(home.run(&["photos", "pending", "approve", "Party", "--all", "--yes"]));
    assert_eq!(
        String::from_utf8_lossy(&output.stdout),
        "Approved 2 uploads in \"Party\".\n"
    );
    let notes = String::from_utf8_lossy(&output.stderr);
    assert!(
        notes.contains("1 upload no longer pending and left unchanged: 12"),
        "{notes}"
    );
    approve.assert();
    confirmed.assert();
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
        let mut full = vec!["photos", "pending", command];
        full.extend(args);
        let error = failure(&home.run(&full));
        assert!(error.contains(expected), "{error}");
    }
    assert_eq!(fs::read_dir(home.dir.path()).unwrap().count(), 0);
    let help = success(home.run(&["help", "photos", "pending", "approve"]));
    let help = String::from_utf8_lossy(&help.stdout);
    assert!(help.contains("ente photos pending approve Holidays 1580559962386999 --dry-run"));
}
