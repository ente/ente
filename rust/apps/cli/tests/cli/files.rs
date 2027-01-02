use ente_core::crypto::{secretbox, stream};
use std::sync::{
    Arc,
    atomic::{AtomicUsize, Ordering},
};

use super::*;

#[test]
fn file_pages_preserve_membership_changes_and_metadata() {
    let mut server = mockito::Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    let collection_key = Key::generate();
    let albums = server
        .mock("GET", "/collections/v2")
        .match_query(mockito::Matcher::Any)
        .with_body(
            json!({"collections": [
                collection(1, "First", &collection_key),
                collection(2, "Second", &collection_key)
            ]})
            .to_string(),
        )
        .expect_at_least(1)
        .create();
    let (first, _) = remote_file(10, &collection_key, b"original");
    let mut second = first.clone();
    second["id"] = json!(11);
    let mut removed = second.clone();
    removed["updationTime"] = json!(20);
    removed["file"]["encryptedData"] = json!("-");
    removed["metadata"]["encryptedData"] = json!("-");
    let page_one = page(&mut server, 1, 0, json!([first, second]), true).create();
    let page_two = page(&mut server, 1, 10, json!([removed]), false).create();
    let duplicate = page(&mut server, 2, 0, json!([first]), false).create();
    let listed = home.json(&["photos", "file", "list"]);
    assert_eq!(listed.as_array().unwrap().len(), 1);
    let file = &listed[0];
    assert_eq!(file["id"], "10");
    assert_eq!(file["albumIds"], json!(["1", "2"]));
    assert_eq!(file["name"], "Edited 🌧.jpg");
    assert_eq!(file["createdAt"], "2026-09-01T00:00:00.000000Z");
    assert_eq!(file["caption"], "42");
    assert_eq!(
        file["location"],
        json!({"latitude": 12.5, "longitude": 0.0})
    );
    assert_eq!(file["visibility"], "archived");
    assert_eq!(file["dateTime"], "2026-09-01T05:30:00");
    assert_eq!(file["offsetTime"], "+05:30");
    assert_eq!(file["hash"], "original-hash");
    assert!(file.get("key").is_none());
    assert_eq!(
        home.json(&["photos", "file", "view", "Edited 🌧.jpg"]),
        *file
    );
    assert_eq!(home.json(&["photos", "file", "view", "10"]), *file);
    let scoped = home.json(&["photos", "file", "list", "--album", "First"]);
    assert_eq!(scoped[0]["albumIds"], json!(["1"]));
    assert!(failure(&home.run(&["photos", "file", "view", "11"])).contains("no file matches"));
    assert!(failure(&home.run(&["photos", "file", "view", "Edited"])).contains("no file matches"));
    let human = success(home.run(&["photos", "file", "view", "10"]));
    assert!(
        String::from_utf8(human.stdout)
            .unwrap()
            .contains("Edited 🌧.jpg")
    );
    albums.assert();
    page_one.assert();
    page_two.assert();
    duplicate.assert();
}

#[test]
fn downloads_publish_only_complete_authenticated_originals() {
    let mut server = mockito::Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    let output_dir = tempfile::tempdir().unwrap();
    let path = output_dir.path().join("original.jpg");
    let collection_key = Key::generate();
    server
        .mock("GET", "/collections/v2")
        .match_query(mockito::Matcher::Any)
        .with_body(json!({"collections": [collection(1, "First", &collection_key)]}).to_string())
        .create();
    let original = vec![37u8; stream::ENCRYPTION_CHUNK_SIZE + 321];
    let (mut file, encrypted) = remote_file(10, &collection_key, &original);
    file["thumbnail"] = json!({"decryptionHeader": "invalid"});
    page(&mut server, 1, 0, json!([file]), false).create();
    let args = [
        "photos",
        "file",
        "download",
        "10",
        "--output",
        path.to_str().unwrap(),
        "--json",
    ];
    let unavailable = server
        .mock("GET", "/files/download/v3/10")
        .with_status(404)
        .create();
    assert_eq!(
        failure(&home.run(&args)),
        "Error: cannot download file 10: HTTP 404 at /files/download/v3/10\nFile downloads require the v3 API. Update your Ente server or check its proxy configuration.\n"
    );
    assert!(!path.exists());
    unavailable.assert();
    unavailable.remove();
    let signed = server
        .mock("GET", "/files/download/v3/10")
        .match_header("x-auth-token", "--8=")
        .with_body(json!({"url": format!("{}/original", server.url())}).to_string())
        .expect_at_least(1)
        .create();
    let missing = server.mock("GET", "/original").with_status(404).create();
    assert_eq!(
        failure(&home.run(&args)),
        "Error: cannot download file 10: HTTP 404 at /original\n"
    );
    assert!(!path.exists());
    missing.assert();
    missing.remove();
    let mut damaged = encrypted.clone();
    *damaged.last_mut().unwrap() ^= 1;
    let mut trailing = encrypted.clone();
    trailing.push(0);
    for bytes in [
        damaged,
        encrypted[..stream::DECRYPTION_CHUNK_SIZE].to_vec(),
        trailing,
    ] {
        let object = server.mock("GET", "/original").with_body(bytes).create();
        let output = home.run(&args);
        assert!(failure(&output).contains("cannot download file 10: "));
        assert!(output.stdout.is_empty());
        assert!(!path.exists());
        assert_eq!(fs::read_dir(output_dir.path()).unwrap().count(), 0);
        object.assert();
        object.remove();
    }
    let attempts = Arc::new(AtomicUsize::new(0));
    let count = Arc::clone(&attempts);
    let object = server
        .mock("GET", "/original")
        .match_header("x-auth-token", mockito::Matcher::Missing)
        .match_header("x-client-package", mockito::Matcher::Missing)
        .with_chunked_body(move |writer| {
            if count.fetch_add(1, Ordering::SeqCst) == 0 {
                writer.write_all(&encrypted[..stream::DECRYPTION_CHUNK_SIZE + 1])?;
                return Err(std::io::Error::from(std::io::ErrorKind::ConnectionReset));
            }
            writer.write_all(&encrypted)
        })
        .expect_at_least(1)
        .create();
    let result: Value = serde_json::from_slice(&success(home.run(&args)).stdout).unwrap();
    assert_eq!(
        result,
        json!({"id": "10", "output": path, "bytes": original.len()})
    );
    assert_eq!(fs::read(&path).unwrap(), original);
    assert_eq!(attempts.load(Ordering::SeqCst), 2);
    fs::write(&path, b"existing user file").unwrap();
    failure(&home.run(&args));
    assert_eq!(fs::read(&path).unwrap(), b"existing user file");
    assert_eq!(fs::read_dir(output_dir.path()).unwrap().count(), 1);
    signed.assert();
    object.assert();
}

#[test]
fn thumbnail_downloads_use_v3_and_refresh_cached_headers() {
    let mut server = mockito::Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    let output_dir = tempfile::tempdir().unwrap();
    let path = output_dir.path().join("thumb.jpg");
    let out = path.to_str().unwrap();
    let collection_key = Key::generate();
    let file_key = Key::generate();
    server
        .mock("GET", "/collections/v2")
        .match_query(mockito::Matcher::Any)
        .with_body(json!({"collections": [collection(1, "First", &collection_key)]}).to_string())
        .create();
    let plaintext = b"thumbnail";
    let encrypted = blob::encrypt(plaintext, &file_key).unwrap();
    let (mut file, _) = remote_file_with_key(
        10,
        &collection_key,
        &file_key,
        b"original",
        &json!({"title": "Original.jpg", "creationTime": 10}),
        &json!({}),
    );
    file["thumbnail"] = json!({"decryptionHeader": b64::encode(&[7; Header::BYTES])});
    let mut refreshed = file.clone();
    refreshed["updationTime"] = json!(20);
    refreshed["thumbnail"] = json!({
        "decryptionHeader": b64::encode(encrypted.decryption_header.as_bytes())
    });
    let (missing, _) = remote_file(11, &collection_key, b"no-thumb");
    page(&mut server, 1, 0, json!([file, missing]), true).create();
    page(&mut server, 1, 10, json!([refreshed]), false).create();

    let download = |id: &str| {
        home.run(&[
            "photos",
            "file",
            "download",
            id,
            "--thumbnail",
            "--output",
            out,
            "--json",
        ])
    };
    assert!(failure(&download("11")).contains("file 11 has no usable thumbnail"));
    assert!(!path.exists());

    let endpoint = "/files/thumbnail/v3/10";
    let unavailable = server.mock("GET", endpoint).with_status(404).create();
    assert!(failure(&download("10")).contains("Thumbnail downloads require the v3 API"));
    unavailable.remove();

    let not_found = server
        .mock("GET", endpoint)
        .with_status(400)
        .with_body(r#"{"code":"NOT_FOUND","message":"requested object was not found"}"#)
        .create();
    assert!(failure(&download("10")).contains("HTTP 400 NOT_FOUND"));
    assert!(!path.exists());
    not_found.remove();

    let signed = server
        .mock("GET", endpoint)
        .match_header("x-auth-token", "--8=")
        .with_body(json!({"url": format!("{}/thumb-object", server.url())}).to_string())
        .expect(2)
        .create();
    let mut damaged = encrypted.encrypted_data.clone();
    *damaged.last_mut().unwrap() ^= 1;
    let bad_object = server
        .mock("GET", "/thumb-object")
        .with_body(damaged)
        .create();
    assert!(failure(&download("10")).contains("cannot download thumbnail for file 10:"));
    assert!(!path.exists());
    bad_object.assert();
    bad_object.remove();

    let good_object = server
        .mock("GET", "/thumb-object")
        .match_header("x-auth-token", mockito::Matcher::Missing)
        .match_header("x-client-package", mockito::Matcher::Missing)
        .with_body(&encrypted.encrypted_data)
        .expect(1)
        .create();
    let result: Value = serde_json::from_slice(&success(download("10")).stdout).unwrap();
    assert_eq!(
        result,
        json!({"id": "10", "output": path, "bytes": plaintext.len()})
    );
    assert_eq!(fs::read(&path).unwrap(), plaintext);
    signed.assert();
    good_object.assert();
}

#[test]
fn replica_resumes_failed_pages_and_only_refreshes_changed_albums() {
    let mut server = mockito::Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    let key = Key::generate();
    let initial = server
        .mock("GET", "/collections/v2")
        .match_query(mockito::Matcher::UrlEncoded("sinceTime".into(), "0".into()))
        .with_body(
            json!({"collections": [collection(1, "First", &key), collection(2, "Second", &key)]})
                .to_string(),
        )
        .expect(1)
        .create();
    let unchanged = server
        .mock("GET", "/collections/v2")
        .match_query(mockito::Matcher::UrlEncoded(
            "sinceTime".into(),
            "20".into(),
        ))
        .with_body(json!({"collections": []}).to_string())
        .expect(3)
        .create();
    let (first, _) = remote_file(10, &key, b"first");
    let (second, _) = remote_file(11, &key, b"second");
    let first_page = page(&mut server, 1, 0, json!([first]), true)
        .expect(1)
        .create();
    let broken_page = server
        .mock("GET", "/collections/v2/diff")
        .match_query(mockito::Matcher::AllOf(vec![
            mockito::Matcher::UrlEncoded("collectionID".into(), "1".into()),
            mockito::Matcher::UrlEncoded("sinceTime".into(), "10".into()),
        ]))
        .with_status(400)
        .expect(1)
        .create();
    failure(&home.run(&["photos", "file", "list"]));
    assert!(
        failure(&home.run(&["--offline", "photos", "file", "list", "--album", "First"]))
            .contains("have not finished syncing")
    );
    {
        let connection = open_replica_db(&home);
        let state: (i64, Option<i64>) = connection
            .query_row(
                "SELECT files_cursor, files_synced_to FROM photos_collections WHERE id=1",
                [],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .unwrap();
        assert_eq!(state, (10, None));
        let row: (i64, String, i64) = connection
            .query_row(
                "SELECT id, name, failed FROM photos_files WHERE collection_id=1",
                [],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
            )
            .unwrap();
        assert_eq!(row, (10, "Edited 🌧.jpg".into(), 0));
    }
    first_page.assert();
    broken_page.assert();
    broken_page.remove();
    let mut stalled = first.clone();
    stalled["isDeleted"] = json!(true);
    let stalled_page = page(&mut server, 1, 10, json!([stalled]), true)
        .expect(1)
        .create();
    assert!(
        failure(&home.run(&["photos", "file", "list"]))
            .contains("file changes did not advance the cursor for collection 1")
    );
    assert!(
        failure(&home.run(&["--offline", "photos", "file", "list", "--album", "First"]))
            .contains("have not finished syncing")
    );
    stalled_page.assert();
    stalled_page.remove();
    let mut second = second;
    second["updationTime"] = json!(20);
    let final_page = page(&mut server, 1, 10, json!([second]), false)
        .expect(1)
        .create();
    let other_album = page(&mut server, 2, 0, json!([first]), false)
        .expect(1)
        .create();
    let files = home.json(&["photos", "file", "list"]);
    assert_eq!(files.as_array().unwrap().len(), 2);
    assert_eq!(files[0]["albumIds"], json!(["1", "2"]));
    assert_eq!(home.json(&["photos", "file", "list"]), files);
    assert_eq!(home.json(&["--offline", "photos", "file", "list"]), files);
    initial.assert();
    unchanged.assert();
    first_page.assert();
    final_page.assert();
    other_album.assert();
    unchanged.remove();

    let mut deleted_album = collection(1, "First", &key);
    deleted_album["updationTime"] = json!(30);
    deleted_album["isDeleted"] = json!(true);
    let deletion = server
        .mock("GET", "/collections/v2")
        .match_query(mockito::Matcher::UrlEncoded(
            "sinceTime".into(),
            "20".into(),
        ))
        .with_body(json!({"collections": [deleted_album]}).to_string())
        .expect(1)
        .create();
    let files = home.json(&["photos", "file", "list"]);
    assert_eq!(files.as_array().unwrap().len(), 1);
    assert_eq!(files[0]["albumIds"], json!(["2"]));
    deletion.assert();
    other_album.assert();

    let mut updated_album = collection(2, "Second", &key);
    updated_album["updationTime"] = json!(40);
    let updated = server
        .mock("GET", "/collections/v2")
        .match_query(mockito::Matcher::UrlEncoded(
            "sinceTime".into(),
            "30".into(),
        ))
        .with_body(json!({"collections": [updated_album]}).to_string())
        .expect(1)
        .create();
    let mut removed = first;
    removed["updationTime"] = json!(40);
    removed["isDeleted"] = json!(true);
    let removal = page(&mut server, 2, 10, json!([removed]), false)
        .expect(1)
        .create();
    assert_eq!(home.json(&["photos", "file", "list"]), json!([]));
    updated.assert();
    removal.assert();
}

#[test]
fn account_replica_is_encrypted_and_available_offline() {
    let mut server = mockito::Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    assert!(
        failure(&home.run(&["photos", "album", "list", "--offline"])).contains("no local data")
    );
    assert!(!home.dir.path().join("accounts").exists());
    let failed_sync = server
        .mock("GET", "/collections/v2")
        .match_query(mockito::Matcher::Any)
        .with_status(400)
        .create();
    failure(&home.run(&["photos", "album", "list"]));
    assert!(
        failure(&home.run(&["photos", "album", "list", "--offline"]))
            .contains("no local Photos data")
    );
    failed_sync.assert();
    failed_sync.remove();
    let key = Key::generate();
    let albums = server
        .mock("GET", "/collections/v2")
        .match_query(mockito::Matcher::Any)
        .with_body(json!({"collections": [collection(1, "Private album", &key)]}).to_string())
        .expect(2)
        .create();
    home.json(&["photos", "album", "list"]);
    let state = home.read_vault();
    let directory = home
        .dir
        .path()
        .join("accounts")
        .join(state["accounts"][0]["storage_id"].as_str().unwrap());
    let path = directory.join("data.db");
    let lock_path = directory.with_extension("lock");
    let connection = rusqlite::Connection::open(&path).unwrap();
    connection
        .pragma_update(None, "key", format!("x'{}'", "2a".repeat(32)))
        .unwrap();
    connection
        .query_row("SELECT count(*) FROM sqlite_master", [], |row| {
            row.get::<_, i64>(0)
        })
        .unwrap();
    let (file, _) = remote_file(10, &key, b"original");
    let files_page = page(&mut server, 1, 0, json!([file]), false)
        .expect(1)
        .create();
    let files = home.json(&["photos", "file", "list"]);
    assert!(directory.join("data.db-wal").exists());
    for filename in ["data.db", "data.db-wal"] {
        let bytes = fs::read(directory.join(filename)).unwrap();
        assert!(!bytes.is_empty());
        for plaintext in ["SQLite format 3", "Private album", "Edited 🌧.jpg"] {
            assert!(
                !bytes
                    .windows(plaintext.len())
                    .any(|window| window == plaintext.as_bytes())
            );
        }
    }
    drop(connection);
    let unkeyed = rusqlite::Connection::open(&path).unwrap();
    assert!(
        unkeyed
            .query_row("SELECT count(*) FROM sqlite_master", [], |row| row
                .get::<_, i64>(0))
            .is_err()
    );
    drop(unkeyed);
    albums.assert();
    files_page.assert();
    drop(server);
    assert_eq!(home.json(&["photos", "file", "list", "--offline"]), files);
    assert!(
        failure(&home.run(&[
            "photos",
            "file",
            "download",
            "10",
            "--output",
            "unused.jpg",
            "--offline"
        ]))
        .contains("download requires network access")
    );

    let mut wrong_key = state.clone();
    wrong_key["accounts"][0]["db_key"] = json!(vec![43u8; 32]);
    home.write_vault(&wrong_key);
    assert!(
        failure(&home.run(&["photos", "album", "list", "--offline"]))
            .contains("cannot open the encrypted database")
    );
    home.write_vault(&state);
    fs::remove_file(&lock_path).unwrap();
    assert_eq!(home.json(&["photos", "file", "list", "--offline"]), files);
    assert!(lock_path.is_file());
    home.json(&["account", "rename", "fixture", "renamed"]);
    assert_eq!(
        home.json(&[
            "photos",
            "file",
            "list",
            "--account",
            "renamed",
            "--offline"
        ]),
        files
    );
    let mut two_accounts = home.read_vault();
    let mut other = two_accounts["accounts"][0].clone();
    other["storage_id"] = json!("45b3495e-92de-43a1-a58b-e0b1e57d8c68");
    other["name"] = json!("other");
    other["user_id"] = json!(123);
    other["db_key"] = json!(vec![43u8; 32]);
    two_accounts["accounts"].as_array_mut().unwrap().push(other);
    home.write_vault(&two_accounts);
    assert!(
        failure(&home.run(&["photos", "album", "list", "--account", "other", "--offline"]))
            .contains("no local data")
    );
    assert!(
        !home
            .dir
            .path()
            .join("accounts")
            .join("45b3495e-92de-43a1-a58b-e0b1e57d8c68.lock")
            .exists()
    );
    let other_directory = home
        .dir
        .path()
        .join("accounts/45b3495e-92de-43a1-a58b-e0b1e57d8c68");
    fs::create_dir(&other_directory).unwrap();
    assert!(
        failure(&home.run(&["photos", "album", "list", "--account", "other", "--offline"]))
            .contains("unable to open database file")
    );
    assert!(!other_directory.join("data.db").exists());
    home.json(&[
        "account",
        "logout",
        "--account",
        "renamed",
        "--local",
        "--offline",
    ]);
    assert!(!directory.exists());
    assert!(!lock_path.exists());
}

#[test]
fn photos_lists_limit_output_and_stream_complete_results() {
    let mut server = mockito::Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    let key = Key::generate();
    let albums = (1..=150)
        .map(|id| collection(id, "Same album", &key))
        .collect::<Vec<_>>();
    let albums = server
        .mock("GET", "/collections/v2")
        .match_query(mockito::Matcher::Any)
        .with_body(json!({"collections": albums}).to_string())
        .expect(2)
        .create();
    let (file, _) = remote_file(1, &key, b"original");
    let files = (1..=150)
        .map(|id| {
            let mut file = file.clone();
            file["id"] = json!(id);
            file
        })
        .collect::<Vec<_>>();
    let files = page(&mut server, 1, 0, json!(files), false)
        .expect(1)
        .create();
    let output = success(home.run(&["photos", "album", "list", "--json"]));
    let listed: Vec<Value> = serde_json::from_slice(&output.stdout).unwrap();
    assert_eq!(listed.len(), 100);
    assert!(String::from_utf8_lossy(&output.stderr).contains("Showing first 100"));
    assert_eq!(
        home.json(&["photos", "file", "list", "--album", "1", "--limit", "1"])
            .as_array()
            .unwrap()
            .len(),
        1
    );
    albums.assert();
    files.assert();
    drop(server);

    for resource in ["album", "file"] {
        let mut base = vec!["--offline", "photos", resource, "list"];
        if resource == "file" {
            base.extend(["--album", "1"]);
        }
        for (extra, count, truncated) in [
            (vec![], 100, true),
            (vec!["--limit", "1"], 1, true),
            (vec!["--limit", "150"], 150, false),
            (vec!["--limit", "4294967295"], 150, false),
            (vec!["--all"], 150, false),
        ] {
            for as_json in [false, true] {
                let mut args = base.clone();
                args.extend(&extra);
                if as_json {
                    args.push("--json");
                }
                let output = success(home.run(&args));
                if as_json {
                    let values: Vec<Value> = serde_json::from_slice(&output.stdout).unwrap();
                    assert_eq!(values.len(), count);
                    assert_eq!(values[0]["id"], "1");
                    assert_eq!(values[count - 1]["id"], count.to_string());
                } else {
                    assert_eq!(
                        String::from_utf8_lossy(&output.stdout).lines().count(),
                        count + 1
                    );
                }
                assert_eq!(!output.stderr.is_empty(), truncated);
            }
        }
        for extra in [
            vec!["--limit", "0"],
            vec!["--limit", "-1"],
            vec!["--all", "--limit", "1"],
        ] {
            let mut args = base.clone();
            args.extend(extra);
            failure(&home.run(&args));
        }
    }
    for args in [
        vec!["--offline", "photos", "album", "view", "Same album"],
        vec![
            "--offline",
            "photos",
            "file",
            "view",
            "Edited 🌧.jpg",
            "--album",
            "1",
        ],
    ] {
        let output = home.run(&args);
        let error = failure(&output);
        assert!(output.stdout.is_empty());
        assert_eq!(
            error.lines().filter(|line| line.starts_with("  ")).count(),
            10
        );
        assert!(error.contains("More matches omitted"));
    }

    let connection = open_replica_db(&home);
    let encoded: String = connection
        .query_row("SELECT record FROM photos_files WHERE id=150", [], |r| {
            r.get(0)
        })
        .unwrap();
    let mut record: Value = serde_json::from_str(&encoded).unwrap();
    let public = serde_json::to_vec(&json!({"editedTime":i64::MAX})).unwrap();
    record["documents"]["public"] = json!(ente_core::b64::encode(&public));
    connection
        .execute(
            "UPDATE photos_files SET record=?1 WHERE id=150",
            [record.to_string()],
        )
        .unwrap();
    drop(connection);
    for (as_json, sorted) in [(false, false), (true, false), (false, true), (true, true)] {
        let mut args = vec![
            "--offline",
            "photos",
            "file",
            "list",
            "--album",
            "1",
            "--all",
        ];
        if as_json {
            args.push("--json");
        }
        if sorted {
            args.extend(["--sort", "date"]);
        }
        let output = home.run(&args);
        assert!(failure(&output).contains("timestamp is outside the supported range"));
        assert!(String::from_utf8_lossy(&output.stdout).contains("Edited 🌧.jpg"));
    }
}

#[test]
fn file_lists_handle_size_and_date_boundaries() {
    let mut server = mockito::Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    let key = Key::generate();
    let albums = server
        .mock("GET", "/collections/v2")
        .match_query(mockito::Matcher::Any)
        .with_body(json!({"collections": [collection(1, "Album", &key)]}).to_string())
        .create();
    let file = |id: i64, metadata: Value, public: Value, size: Option<u64>| {
        let (mut file, _) = remote_file_with(id, &key, b"original", &metadata, &public);
        if let Some(size) = size {
            file["info"] = json!({"fileSize": size});
        }
        file
    };
    let files = page(
        &mut server,
        1,
        0,
        json!([
            file(
                1,
                json!({"title": "Beach.jpg", "fileType": 0, "creationTime": 1_700_000_000_000_000i64,
                    "latitude": 60.0, "longitude": 2.0}),
                json!({}),
                Some(1126),
            ),
            file(
                2,
                json!({"title": "Clip.mp4", "fileType": 1, "creationTime": 1_717_200_000_000_000i64}),
                json!({}),
                Some(5_242_880),
            ),
            file(
                3,
                json!({"title": "Live.heic", "fileType": 2, "creationTime": 1_735_689_600_000_000i64}),
                json!({}),
                None,
            ),
            file(
                4,
                json!({"title": "Holiday.JPG", "fileType": 0, "creationTime": 1_262_304_000_000_000i64,
                    "latitude": 0.0, "longitude": 0.0}),
                json!({"editedTime": 1_710_028_800_000_000i64}),
                Some(1126),
            ),
            file(
                5,
                json!({"title": "Larger.jpg", "fileType": 0, "creationTime": 1_262_304_000_000_000i64}),
                json!({"dateTime": "1968-02-29T00:00:00"}),
                Some(1127),
            ),
        ]),
        false,
    )
    .expect(1)
    .create();
    let ids = |args: &[&str]| {
        let mut command = vec!["--offline", "photos", "file", "list"];
        command.extend(args);
        home.json(&command)
            .as_array()
            .unwrap()
            .iter()
            .map(|file| file["id"].as_str().unwrap().parse::<i64>().unwrap())
            .collect::<Vec<_>>()
    };

    let listed = home.json(&["photos", "file", "list"]);
    assert_eq!(listed[0]["sizeBytes"], 1126);
    assert_eq!(listed[2]["sizeBytes"], Value::Null);
    albums.assert();
    files.assert();
    drop(server);

    for (args, expected) in [
        (vec!["--since", "2024-06-01T00:00:00Z"], vec![2, 3]),
        (vec!["--before", "2024-06-01T00:00:00Z"], vec![1, 4, 5]),
        (vec!["--since", "2024-03-10T00:00:00Z"], vec![2, 3, 4]),
        (vec!["--year", "1968"], vec![5]),
        (vec!["--day", "1"], vec![2, 3]),
        (vec!["--year", "2024", "--day", "1"], vec![2]),
        (vec!["--month", "2", "--day", "29"], vec![5]),
        (vec!["--month", "2", "--since", "1970-01-01"], vec![]),
        (
            vec!["--year", "2024", "--month", "3", "--search", "jpg"],
            vec![4],
        ),
        (vec!["--search", "beach", "--month", "3"], vec![]),
        (vec!["--no-location"], vec![2, 3, 4, 5]),
        (vec!["--near", "60,3", "--radius", "60"], vec![1]),
        (vec!["--near", "60,3", "--radius", "50"], vec![]),
        (vec!["--near", "61,2", "--radius", "60"], vec![]),
        (vec!["--near", "0,0", "--radius", "1"], vec![]),
        (vec!["--near", "-1,-2.5", "--radius", "60"], vec![]),
        (
            vec!["--near", "60,2", "--radius", "1", "--no-location"],
            vec![],
        ),
        (vec!["--min-size", "5MB"], vec![2]),
        (vec!["--max-size", "5MB"], vec![1, 2, 4, 5]),
        (vec!["--min-size", "1.1KB"], vec![2, 5]),
        (vec!["--max-size", "1.1KB"], vec![1, 4]),
        (vec!["--sort", "size"], vec![2, 5, 1, 4, 3]),
        (vec!["--sort", "size", "--reverse"], vec![3, 1, 4, 5, 2]),
    ] {
        assert_eq!(ids(&args), expected, "{args:?}");
    }

    let output = success(home.run(&[
        "--offline",
        "photos",
        "file",
        "list",
        "--sort",
        "size",
        "--limit",
        "1",
    ]));
    let stdout = String::from_utf8_lossy(&output.stdout);
    let mut lines = stdout.lines();
    assert!(lines.next().unwrap().contains("SIZE"));
    assert!(lines.next().unwrap().starts_with("2 "));
    assert!(String::from_utf8_lossy(&output.stderr).contains("Showing first 1"));
    let output = success(home.run(&["--offline", "photos", "file", "view", "1"]));
    assert!(String::from_utf8_lossy(&output.stdout).contains("1.1 KB (1126 bytes)"));
    for (args, message) in [
        (vec!["--search", "  "], "supply search text"),
        (vec!["--month", "13"], "--month"),
        (vec!["--day", "32"], "--day"),
        (vec!["--month", "4", "--day", "31"], "--day"),
        (
            vec!["--year", "2023", "--month", "2", "--day", "29"],
            "--day",
        ),
        (vec!["--near", "1,2"], "--radius <KM>"),
        (vec!["--radius", "5"], "--near <LAT,LON>"),
        (vec!["--near", "1 2", "--radius", "5"], "use LAT,LON"),
        (vec!["--near", "1,", "--radius", "5"], "use LAT,LON"),
        (vec!["--near", "91,0", "--radius", "5"], "latitude must be"),
        (vec!["--near", "1,2", "--radius", "0"], "greater than zero"),
        (
            vec!["--near", "1,2", "--radius", "inf"],
            "greater than zero",
        ),
    ] {
        let mut command = vec!["--offline", "photos", "file", "list"];
        command.extend(args);
        let output = home.run(&command);
        assert_eq!(output.status.code(), Some(2), "{command:?}");
        assert!(failure(&output).contains(message), "{command:?}");
    }
}

pub(super) fn collection(id: i64, name: &str, key: &Key) -> Value {
    let wrapped = secretbox::encrypt(key.as_bytes(), &Key::from_bytes([0; 32]));
    json!({
        "id": id, "owner": {"id": 9007199254740993i64}, "name": name, "type": "album",
        "updationTime": 20, "encryptedKey": b64::encode(&wrapped.encrypted_data),
        "keyDecryptionNonce": b64::encode(wrapped.nonce.as_bytes()),
    })
}

pub(super) fn remote_file(id: i64, collection_key: &Key, original: &[u8]) -> (Value, Vec<u8>) {
    remote_file_with(
        id,
        collection_key,
        original,
        &json!({
            "title": "Original.jpg", "fileType": 0,
            "creationTime": 1_700_000_000_000_000i64,
            "modificationTime": 1_700_000_001_000_000i64,
            "latitude": 1.0, "longitude": 2.0, "hash": "original-hash"
        }),
        &json!({
            "editedName": "Edited 🌧.jpg", "editedTime": 1_788_220_800_000_000i64,
            "caption": 42, "lat": 12.5, "long": 0.0,
            "dateTime": "2026-09-01T05:30:00", "offsetTime": "+05:30",
        }),
    )
}

pub(super) fn remote_file_with(
    id: i64,
    collection_key: &Key,
    original: &[u8],
    metadata: &Value,
    public: &Value,
) -> (Value, Vec<u8>) {
    remote_file_with_key(
        id,
        collection_key,
        &Key::generate(),
        original,
        metadata,
        public,
    )
}

pub(super) fn remote_file_with_key(
    id: i64,
    collection_key: &Key,
    key: &Key,
    original: &[u8],
    metadata: &Value,
    public: &Value,
) -> (Value, Vec<u8>) {
    let wrapped = secretbox::encrypt(key.as_bytes(), collection_key);
    let metadata = blob::encrypt_json(metadata, key).unwrap();
    let public = blob::encrypt_json(public, key).unwrap();
    let private = blob::encrypt_json(&json!({"visibility": 1}), key).unwrap();
    let mut encrypted = Vec::new();
    let header =
        stream::encrypt_file(&mut std::io::Cursor::new(original), &mut encrypted, key).unwrap();
    (
        json!({
            "id": id, "ownerID": 9007199254740993i64, "collectionID": 1, "updationTime": 10,
            "encryptedKey": b64::encode(&wrapped.encrypted_data),
            "keyDecryptionNonce": b64::encode(wrapped.nonce.as_bytes()),
            "file": {"decryptionHeader": b64::encode(header.as_bytes())},
            "metadata": {"encryptedData": b64::encode(&metadata.encrypted_data),
                "decryptionHeader": b64::encode(metadata.decryption_header.as_bytes())},
            "pubMagicMetadata": {"data": b64::encode(&public.encrypted_data),
                "header": b64::encode(public.decryption_header.as_bytes())},
            "magicMetadata": {"data": b64::encode(&private.encrypted_data),
                "header": b64::encode(private.decryption_header.as_bytes())},
            "isDeleted": false
        }),
        encrypted,
    )
}

#[test]
fn file_dates_follow_the_photos_own_clock() {
    let mut server = mockito::Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    let key = Key::generate();
    let albums = server
        .mock("GET", "/collections/v2")
        .match_query(mockito::Matcher::Any)
        .with_body(json!({"collections": [collection(1, "Album", &key)]}).to_string())
        .create();
    let file = |id: i64, created: &str, public: Value| {
        let created = chrono::DateTime::parse_from_rfc3339(created)
            .unwrap()
            .timestamp_micros();
        let metadata = json!({"title": "Photo.jpg", "fileType": 0, "creationTime": created});
        remote_file_with(id, &key, b"original", &metadata, &public).0
    };
    let files = page(
        &mut server,
        1,
        0,
        json!([
            file(
                1,
                "2024-05-31T20:30:00Z",
                json!({"dateTime": "2024-06-01T05:30:00"})
            ),
            file(
                2,
                "2024-06-01T03:00:00Z",
                json!({"dateTime": "2024-05-31T22:00:00"})
            ),
            file(3, "2024-05-31T20:30:00Z", json!({})),
        ]),
        false,
    )
    .expect(1)
    .create();
    home.json(&["photos", "file", "list"]);
    albums.assert();
    files.assert();
    drop(server);

    let list = |zone: &str, args: &[&str]| {
        let mut command = vec!["--offline", "photos", "file", "list", "--json"];
        command.extend(args);
        let output = success(home.command(&command).env("TZ", zone).output().unwrap());
        serde_json::from_slice::<Value>(&output.stdout).unwrap()
    };
    let photo = &list("UTC", &[])[0];
    assert_eq!(photo["dateTime"], "2024-06-01T05:30:00");
    assert_eq!(photo["createdAt"], "2024-05-31T20:30:00.000000Z");
    assert_eq!(list("UTC", &[])[2]["dateTime"], Value::Null);
    #[cfg(unix)]
    {
        let ids = |zone: &str, args: &[&str]| {
            list(zone, args)
                .as_array()
                .unwrap()
                .iter()
                .map(|file| file["id"].as_str().unwrap().parse::<i64>().unwrap())
                .collect::<Vec<_>>()
        };
        let date = |zone: &str| {
            let list = ["--offline", "photos", "file", "list"];
            let output = success(home.command(&list).env("TZ", zone).output().unwrap());
            let table = String::from_utf8(output.stdout).unwrap();
            let row = table.lines().find(|row| row.starts_with("3 ")).unwrap();
            row.split_whitespace().nth(3).unwrap().to_owned()
        };
        assert_eq!(date("UTC"), "2024-05-31T20:30:00");
        assert_eq!(date("Asia/Kolkata"), "2024-06-01T02:00:00");
        assert_eq!(ids("UTC", &["--since", "2024-06-01"]), [1]);
        assert_eq!(ids("UTC", &["--before", "2024-06-01"]), [2, 3]);
        assert_eq!(ids("Asia/Kolkata", &["--since", "2024-06-01"]), [1, 3]);
        let june_first = ["--month", "6", "--day", "1"];
        assert_eq!(ids("UTC", &june_first), [1]);
        assert_eq!(ids("Asia/Kolkata", &june_first), [1, 3]);
        assert_eq!(
            ids("UTC", &["--year", "2024", "--month", "5", "--day", "31"]),
            [2, 3]
        );
        assert_eq!(ids("UTC", &["--since", "2024-05-31T21:00"]), [1, 2]);
        let instant = ["--since", "2024-05-31T20:00:00Z"];
        assert_eq!(ids("UTC", &instant), [1, 2, 3]);
        assert_eq!(ids("Asia/Kolkata", &instant), [1, 3]);
        assert_eq!(ids("Asia/Kolkata", &["--sort", "date"]), [1, 3, 2]);
    }
    let table = success(home.run(&["--offline", "photos", "file", "list"]));
    assert!(String::from_utf8_lossy(&table.stdout).contains("2024-06-01T05:30:00"));
    let view = success(home.run(&["--offline", "photos", "file", "view", "1"]));
    let view = String::from_utf8_lossy(&view.stdout);
    let row = |label: &str| view.lines().find(|line| line.starts_with(label)).unwrap();
    assert!(row("Date").ends_with("2024-06-01T05:30:00"));
    assert!(row("Created").ends_with("2024-05-31T20:30:00.000000Z"));
}

fn open_replica_db(home: &TestHome) -> rusqlite::Connection {
    let state = home.read_vault();
    let database = home
        .dir
        .path()
        .join("accounts")
        .join(state["accounts"][0]["storage_id"].as_str().unwrap())
        .join("data.db");
    let connection = rusqlite::Connection::open(database).unwrap();
    connection
        .pragma_update(None, "key", format!("x'{}'", "2a".repeat(32)))
        .unwrap();
    connection
}

pub(super) fn page(
    server: &mut mockito::ServerGuard,
    collection: i64,
    since: i64,
    mut diff: Value,
    more: bool,
) -> mockito::Mock {
    if let Some(items) = diff.as_array_mut() {
        for item in items {
            if let Some(object) = item.as_object_mut()
                && object.contains_key("collectionID")
            {
                object.insert("collectionID".into(), json!(collection));
            }
        }
    }
    server
        .mock("GET", "/collections/v2/diff")
        .match_query(mockito::Matcher::AllOf(vec![
            mockito::Matcher::UrlEncoded("collectionID".into(), collection.to_string()),
            mockito::Matcher::UrlEncoded("sinceTime".into(), since.to_string()),
        ]))
        .with_body(json!({"diff": diff, "hasMore": more}).to_string())
}
