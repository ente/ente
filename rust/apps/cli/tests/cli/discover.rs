use std::{
    ops::RangeInclusive,
    path::{Path, PathBuf},
};

use ente_photos::discover::{CATEGORIES, Category, text_embedding};
use flate2::{Compression, write::GzEncoder};
use mockito::{Matcher, Mock, Server};

use super::{
    files::{collection, page, remote_file_with_key},
    *,
};

fn category(title: &str) -> &'static Category {
    CATEGORIES
        .iter()
        .find(|category| category.title == title)
        .unwrap()
}

fn dot(a: &[f32], b: &[f32]) -> f32 {
    a.iter().zip(b).map(|(a, b)| a * b).sum()
}

fn remove_components(mut vector: Vec<f32>, basis: &[Vec<f32>]) -> Vec<f32> {
    for direction in basis {
        let projection = dot(&vector, direction);
        for (value, component) in vector.iter_mut().zip(direction) {
            *value -= projection * component;
        }
    }
    let norm = dot(&vector, &vector).sqrt();
    vector.into_iter().map(|value| value / norm).collect()
}

fn embedding_outside(excluded: Option<&str>, start: Vec<f32>) -> Vec<f32> {
    let mut basis: Vec<Vec<f32>> = Vec::new();
    for other in CATEGORIES
        .iter()
        .filter(|category| Some(category.title) != excluded)
    {
        let direction = remove_components(text_embedding(other.query).unwrap(), &basis);
        basis.push(direction);
    }
    remove_components(start, &basis)
}

pub(super) fn matching_only(title: &str) -> Vec<f32> {
    let target = text_embedding(category(title).query).unwrap();
    let embedding = embedding_outside(Some(title), target.clone());
    assert!(f64::from(dot(&embedding, &target)) > category(title).minimum_similarity + 0.1);
    embedding
}

pub(super) fn matching_nothing() -> Vec<f32> {
    let mut start = vec![0.0; 512];
    start[0] = 1.0;
    embedding_outside(None, start)
}

pub(super) fn encrypted_clip(key: &Key, embedding: &[f32]) -> Value {
    encrypted_ml_data(
        key,
        &json!({"clip": {"version": 1, "client": "ente-cli-discover-test", "embedding": embedding}}),
    )
}

pub(super) fn encrypted_ml_data(key: &Key, data: &Value) -> Value {
    let mut encoder = GzEncoder::new(Vec::new(), Compression::default());
    encoder.write_all(data.to_string().as_bytes()).unwrap();
    let encrypted = blob::encrypt(&encoder.finish().unwrap(), key).unwrap();
    json!({
        "encryptedData": b64::encode(&encrypted.encrypted_data),
        "decryptionHeader": b64::encode(encrypted.decryption_header.as_bytes()),
    })
}

pub(super) fn sealed(file_id: i64, key: &Key, embedding: &[f32]) -> Value {
    let mut sealed = encrypted_clip(key, embedding);
    sealed["fileID"] = json!(file_id);
    sealed
}

fn sealed_face(file_id: i64, key: &Key, embedding: &[f64]) -> Value {
    let face = json!({
        "faceID": format!("{file_id}_0_0_1_1"),
        "embedding": embedding,
        "score": 0.9,
        "blur": 120.0,
        "detection": {
            "box": {"x": 0.1, "y": 0.2, "width": 0.3, "height": 0.4},
            "landmarks": [
                {"x": 0.3, "y": 0.3},
                {"x": 0.7, "y": 0.3},
                {"x": 0.5, "y": 0.5},
                {"x": 0.35, "y": 0.7},
                {"x": 0.65, "y": 0.7},
            ],
        },
    });
    let data = json!({"face": {"version": 1, "client": "ente-cli-discover-test", "width": 4000, "height": 3000, "faces": [face]}});
    let mut sealed = encrypted_ml_data(key, &data);
    sealed["fileID"] = json!(file_id);
    sealed
}

pub(super) fn fetch(server: &mut Server, file_ids: &[i64], response: Value) -> Mock {
    server
        .mock("POST", "/files/data/fetch")
        .match_body(Matcher::Json(
            json!({"fileIDs": file_ids, "type": "mldata", "allowPartial": true}),
        ))
        .with_body(response.to_string())
        .expect(1)
        .create()
}

pub(super) fn library_file(id: i64, collection_key: &Key, key: &Key) -> Value {
    let metadata = json!({"title": format!("File {id}.jpg"), "fileType": 0, "creationTime": 1_700_000_000_000_000i64});
    remote_file_with_key(id, collection_key, key, b"original", &metadata, &json!({})).0
}

fn damage_table(directory: &Path, table: &str) {
    let path = directory.join("ml.db");
    let connection = rusqlite::Connection::open(&path).unwrap();
    connection
        .pragma_update(None, "key", format!("x'{}'", "2a".repeat(32)))
        .unwrap();
    connection
        .query_row("PRAGMA wal_checkpoint(TRUNCATE)", [], |_| Ok(()))
        .unwrap();
    let root: i64 = connection
        .query_row(
            "SELECT rootpage FROM sqlite_master WHERE name=?1",
            [table],
            |row| row.get(0),
        )
        .unwrap();
    let page_size: String = connection
        .query_row("PRAGMA cipher_page_size", [], |row| row.get(0))
        .unwrap();
    let root = usize::try_from(root).unwrap();
    let page_size: usize = page_size.parse().unwrap();
    drop(connection);
    let mut bytes = fs::read(&path).unwrap();
    bytes[(root - 1) * page_size..root * page_size].fill(0xa5);
    fs::write(&path, bytes).unwrap();
}

fn albums(server: &mut Server, hits: usize) -> Mock {
    server
        .mock("GET", "/collections/v2")
        .match_query(Matcher::Any)
        .with_body(json!({"collections": []}).to_string())
        .expect(hits)
        .create()
}

pub(super) fn consent(server: &mut Server, granted: bool, hits: usize) -> Mock {
    server
        .mock("GET", "/remote-store/feature-flags")
        .with_body(json!({"faceSearchEnabled": granted}).to_string())
        .expect(hits)
        .create()
}

pub(super) fn statuses(server: &mut Server, since: i64, rows: &[Value], hits: usize) -> Mock {
    server
        .mock("POST", "/files/data/status-diff")
        .match_body(Matcher::Json(json!({"lastUpdatedAt": since})))
        .with_body(json!({"diff": rows}).to_string())
        .expect(hits)
        .create()
}

fn failing_statuses(server: &mut Server, since: i64) -> Mock {
    server
        .mock("POST", "/files/data/status-diff")
        .match_body(Matcher::Json(json!({"lastUpdatedAt": since})))
        .with_status(400)
        .expect(1)
        .create()
}

pub(super) fn status(file_id: i64, updated_at: i64, deleted: bool) -> Value {
    json!({"fileID": file_id, "type": "mldata", "isDeleted": deleted, "updatedAt": updated_at, "size": 1_000})
}

fn removals(updated_at: RangeInclusive<i64>) -> Vec<Value> {
    updated_at.map(|n| status(n, n, true)).collect()
}

pub(super) fn ml_directory(home: &TestHome) -> PathBuf {
    fs::read_dir(home.dir.path().join("accounts"))
        .unwrap()
        .map(|entry| entry.unwrap().path())
        .find(|path| path.is_dir())
        .unwrap()
        .join("ml")
}

#[test]
fn discover_sync_restarts_an_unfinished_first_sync_and_then_resumes_from_its_cursor() {
    let mut server = Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    let albums = albums(&mut server, 2);
    let consent = consent(&mut server, true, 4);
    let not_synced = "no local machine learning data; run the command online first";
    let first_page = removals(1..=5000);
    let full = statuses(&mut server, 0, &first_page, 2);
    let cut_off = failing_statuses(&mut server, 4999);

    failure(&home.run(&["photos", "discover", "list"]));
    assert!(failure(&home.run(&["--offline", "photos", "discover", "list"])).contains(not_synced));
    cut_off.assert();
    cut_off.remove();
    let rest = statuses(&mut server, 4999, &[first_page[4999].clone()], 1);

    assert_eq!(home.json(&["photos", "discover", "list"]), json!([]));
    assert_eq!(
        home.json(&["--offline", "photos", "discover", "list"]),
        json!([])
    );
    assert_eq!(
        home.json(&[
            "--offline",
            "photos",
            "file",
            "list",
            "--discover",
            "screenshots"
        ]),
        json!([])
    );

    let later = statuses(&mut server, 5000, &removals(5001..=10000), 1);
    let later_cut_off = failing_statuses(&mut server, 9999);
    failure(&home.run(&["photos", "discover", "list"]));
    assert_eq!(
        home.json(&["--offline", "photos", "discover", "list"]),
        json!([])
    );
    later_cut_off.assert();
    later_cut_off.remove();
    let resumed = statuses(&mut server, 9999, &[], 1);
    assert_eq!(home.json(&["photos", "discover", "list"]), json!([]));

    albums.assert();
    consent.assert();
    full.assert();
    rest.assert();
    later.assert();
    resumed.assert();
}

#[test]
fn unreadable_discover_data_is_downloaded_again() {
    let mut server = Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    let albums = albums(&mut server, 3);
    let consent = consent(&mut server, true, 3);
    let first = statuses(&mut server, 0, &[status(7, 70, false)], 2);

    let listed = success(home.run(&["photos", "discover", "list"]));
    assert_eq!(listed.stdout, b"No Discover categories.\n");
    let directory = ml_directory(&home);
    for entry in fs::read_dir(&directory).unwrap() {
        let path = entry.unwrap().path();
        if path.is_file() {
            let bytes = fs::read(&path).unwrap();
            assert!(!bytes.starts_with(b"SQLite format 3"), "{path:?}");
            assert!(
                !bytes.windows(12).any(|window| window == b"CREATE TABLE"),
                "{path:?}"
            );
        }
    }
    for journal in ["ml.db-wal", "ml.db-shm"] {
        let _ = fs::remove_file(directory.join(journal));
    }
    fs::write(directory.join("ml.db"), b"not a database").unwrap();

    let error = failure(&home.run(&["--offline", "photos", "discover", "list"]));
    assert!(
        error.contains(
            "cannot open the local machine learning data; run the command online to download it again"
        ),
        "{error}"
    );
    let replaced = success(home.run(&["photos", "discover", "list", "--json"]));
    assert!(
        String::from_utf8_lossy(&replaced.stderr)
            .contains("cannot open the local machine learning data"),
    );
    assert!(String::from_utf8_lossy(&replaced.stderr).contains("downloading it again"));
    assert_eq!(
        serde_json::from_slice::<Value>(&replaced.stdout).unwrap(),
        json!([])
    );
    first.assert();
    let caught_up = statuses(&mut server, 70, &[], 1);
    assert_eq!(home.json(&["photos", "discover", "list"]), json!([]));

    albums.assert();
    consent.assert();
    caught_up.assert();
}

#[test]
fn an_emptied_discover_store_is_downloaded_again() {
    let mut server = Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    let album_key = Key::generate();
    let key = Key::generate();
    server
        .mock("GET", "/collections/v2")
        .match_query(Matcher::Any)
        .with_body(json!({"collections": [collection(1, "Trips", &album_key)]}).to_string())
        .create();
    page(
        &mut server,
        1,
        0,
        json!([library_file(1, &album_key, &key)]),
        false,
    )
    .create();
    page(&mut server, 1, 10, json!([]), false).create();
    let consent = consent(&mut server, true, 2);
    let first = statuses(&mut server, 0, &[status(1, 1, false)], 2);
    let download = server
        .mock("POST", "/files/data/fetch")
        .match_body(Matcher::Json(
            json!({"fileIDs": [1], "type": "mldata", "allowPartial": true}),
        ))
        .with_body(json!({"data": [sealed(1, &key, &matching_only("Receipts"))]}).to_string())
        .expect(2)
        .create();
    let receipts = json!([{"name": "Receipts", "fileCount": 1}]);

    assert_eq!(home.json(&["photos", "discover", "list"]), receipts);
    let directory = ml_directory(&home);
    for journal in ["ml.db-wal", "ml.db-shm"] {
        let _ = fs::remove_file(directory.join(journal));
    }
    fs::write(directory.join("ml.db"), b"").unwrap();

    let error = failure(&home.run(&["--offline", "photos", "discover", "list"]));
    assert!(
        error.contains(
            "cannot open the local machine learning data; run the command online to download it again"
        ),
        "{error}"
    );
    let replaced = success(home.run(&["photos", "discover", "list", "--json"]));
    assert!(String::from_utf8_lossy(&replaced.stderr).contains("downloading it again"));
    assert_eq!(
        serde_json::from_slice::<Value>(&replaced.stdout).unwrap(),
        receipts
    );
    consent.assert();
    first.assert();
    download.assert();
}

#[test]
fn discover_categories_are_checked_before_storage_or_network() {
    let home = TestHome::new();

    let error = failure(&home.run(&["photos", "file", "list", "--discover", "sunsets"]));
    assert!(
        error.contains("invalid value 'sunsets' for '--discover <CATEGORY>'"),
        "{error}"
    );
    assert!(error.contains("\"QR Codes\""), "{error}");
    let error = failure(&home.run(&[
        "--offline",
        "photos",
        "file",
        "list",
        "--discover",
        "qr codes",
    ]));
    assert!(!error.contains("invalid value"), "{error}");
    assert!(!home.dir.path().join("accounts").exists());
}

#[test]
fn downloads_retry_unreadable_data_and_report_only_the_selected_files() {
    let mut server = Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    let trips_key = Key::generate();
    let phone_key = Key::generate();
    let albums = server
        .mock("GET", "/collections/v2")
        .match_query(Matcher::Any)
        .with_body(
            json!({"collections": [
                collection(1, "Trips", &trips_key),
                collection(2, "Phone", &phone_key)
            ]})
            .to_string(),
        )
        .expect(7)
        .create();
    let keys: Vec<(i64, Key)> = (1..=201).map(|id| (id, Key::generate())).collect();
    let key = |id: i64| &keys[usize::try_from(id - 1).unwrap()].1;
    let in_phone = |id: i64| id == 2 || id == 4;
    let files = |album: i64, collection_key: &Key| {
        keys.iter()
            .filter(|(id, _)| in_phone(*id) == (album == 2))
            .map(|(id, key)| library_file(*id, collection_key, key))
            .collect::<Vec<_>>()
    };
    let mut trips_files = files(1, &trips_key);
    let mut unreadable = library_file(202, &trips_key, &Key::generate());
    unreadable["encryptedKey"] = json!(b64::encode(&[7u8; 48]));
    trips_files.push(unreadable);
    page(&mut server, 1, 0, json!(trips_files), false).create();
    page(&mut server, 2, 0, json!(files(2, &phone_key)), false).create();
    page(&mut server, 1, 10, json!([]), false).create();
    page(&mut server, 2, 10, json!([]), false).create();
    let consent = consent(&mut server, true, 7);
    let rows: Vec<Value> = (1..=201).map(|id| status(id, id, false)).collect();
    let first_statuses = statuses(&mut server, 0, &rows, 1);
    let caught_up = statuses(&mut server, 201, &[], 4);
    let wrong_key = Key::generate();
    let first_batch = fetch(
        &mut server,
        &(1..=200).collect::<Vec<_>>(),
        json!({
            "data": [sealed(1, key(1), &matching_only("Receipts")), sealed(2, &wrong_key, &matching_nothing())],
            "pendingIndexFileIDs": [3],
            "errFileIDs": [4],
        }),
    );
    let second_batch = fetch(
        &mut server,
        &[201],
        json!({"data": [], "pendingIndexFileIDs": null, "errFileIDs": null}),
    );
    let view = |name: &str, file_count: usize| json!({"name": name, "fileCount": file_count});
    let listed = |output: &Output| serde_json::from_slice::<Value>(&output.stdout).unwrap();

    let output = home.run(&["photos", "discover", "list", "--json"]);
    let error = failure(&output);
    assert_eq!(listed(&output), json!([view("Receipts", 1)]));
    assert!(
        error.contains("Downloading machine learning data for 201 files."),
        "{error}"
    );
    assert!(
        error.contains("file 2: cannot read machine learning data"),
        "{error}"
    );
    assert!(
        error.contains("file 4: the server could not return machine learning data"),
        "{error}"
    );
    assert!(error.contains("Discover list is incomplete"), "{error}");
    first_statuses.assert();
    first_batch.assert();
    second_batch.assert();

    let failing_fetch = server
        .mock("POST", "/files/data/fetch")
        .match_body(Matcher::Json(
            json!({"fileIDs": [2, 4], "type": "mldata", "allowPartial": true}),
        ))
        .with_status(400)
        .expect(2)
        .create();
    let output = success(home.run(&["photos", "discover", "list", "--album", "Trips", "--json"]));
    assert_eq!(listed(&output), json!([view("Receipts", 1)]));
    assert!(
        String::from_utf8_lossy(&output.stderr).contains("cannot download machine learning data")
    );
    let output = home.run(&["photos", "discover", "list", "--json"]);
    let error = failure(&output);
    assert_eq!(listed(&output), json!([view("Receipts", 1)]));
    assert!(
        error.contains("cannot download machine learning data"),
        "{error}"
    );
    assert!(error.contains("Discover list is incomplete"), "{error}");
    failing_fetch.assert();
    failing_fetch.remove();

    let retried = fetch(
        &mut server,
        &[2, 4],
        json!({"data": [sealed(2, &wrong_key, &matching_nothing())], "errFileIDs": [4]}),
    );
    let output = success(home.run(&["photos", "discover", "list", "--album", "Trips", "--json"]));
    assert_eq!(listed(&output), json!([view("Receipts", 1)]));
    assert!(
        output.stderr.is_empty(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    retried.assert();
    retried.remove();

    let output = success(home.run(&[
        "--offline",
        "photos",
        "discover",
        "list",
        "--album",
        "Trips",
        "--json",
    ]));
    assert_eq!(listed(&output), json!([view("Receipts", 1)]));
    assert!(
        output.stderr.is_empty(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    let output = home.run(&["--offline", "photos", "discover", "list", "--json"]);
    let error = failure(&output);
    assert_eq!(listed(&output), json!([view("Receipts", 1)]));
    assert!(
        error.contains("machine learning data for some selected files has not been downloaded (2)"),
        "{error}"
    );

    let recovered = fetch(
        &mut server,
        &[2, 4],
        json!({"data": [sealed(2, key(2), &matching_only("Screenshots"))], "pendingIndexFileIDs": [4]}),
    );
    assert_eq!(
        home.json(&["photos", "discover", "list"]),
        json!([view("Screenshots", 1), view("Receipts", 1)])
    );
    recovered.assert();
    caught_up.assert();
    caught_up.remove();

    let removed = statuses(&mut server, 201, &[status(1, 202, true)], 1);
    let after_removal = statuses(&mut server, 202, &[], 1);
    assert_eq!(
        home.json(&["photos", "discover", "list"]),
        json!([view("Screenshots", 1)])
    );
    assert_eq!(
        home.json(&["photos", "file", "list", "--discover", "receipts"]),
        json!([])
    );
    removed.assert();
    after_removal.assert();
    albums.assert();
    consent.assert();
}

#[test]
fn revoked_consent_removes_people_and_discover_data() {
    let mut server = Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    let albums = albums(&mut server, 2);
    let empty = statuses(&mut server, 0, &[], 2);
    let granted = consent(&mut server, true, 1);
    let not_synced = "no local machine learning data; run the command online first";

    assert_eq!(home.json(&["photos", "discover", "list"]), json!([]));
    assert!(ml_directory(&home).exists());
    granted.assert();
    granted.remove();
    let revoked = consent(&mut server, false, 1);
    let error = failure(&home.run(&[
        "photos",
        "file",
        "list",
        "--person",
        "Ada",
        "--discover",
        "receipts",
    ]));
    assert!(
        error.contains("machine learning is off for this account; turn it on in the Ente Photos app under Settings > Machine learning to use Discover"),
        "{error}"
    );
    assert!(!ml_directory(&home).exists());
    assert!(failure(&home.run(&["--offline", "photos", "discover", "list"])).contains(not_synced));
    assert!(
        failure(&home.run(&["--offline", "photos", "people", "list"]))
            .contains("no local people data; run the command online first")
    );
    revoked.assert();
    revoked.remove();

    let granted = consent(&mut server, true, 1);
    assert_eq!(home.json(&["photos", "discover", "list"]), json!([]));
    granted.assert();
    granted.remove();
    let revoked = consent(&mut server, false, 1);
    let error = failure(&home.run(&["photos", "people", "list"]));
    assert!(error.contains("to see people"), "{error}");
    assert!(!ml_directory(&home).exists());
    revoked.assert();
    albums.assert();
    empty.assert();
}

#[cfg(unix)]
#[test]
fn discover_continues_when_only_the_index_cannot_be_updated() {
    let mut server = Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    let album_key = Key::generate();
    let keys: Vec<Key> = (0..2).map(|_| Key::generate()).collect();
    let albums = server
        .mock("GET", "/collections/v2")
        .match_query(Matcher::Any)
        .with_body(json!({"collections": [collection(1, "Trips", &album_key)]}).to_string())
        .create();
    page(
        &mut server,
        1,
        0,
        json!([library_file(1, &album_key, &keys[0])]),
        false,
    )
    .create();
    page(
        &mut server,
        1,
        10,
        json!([library_file(2, &album_key, &keys[1])]),
        false,
    )
    .create();
    let consent = consent(&mut server, true, 2);
    let first = statuses(&mut server, 0, &[status(1, 1, false)], 1);
    let update = statuses(&mut server, 1, &[status(2, 2, false)], 1);
    let receipts = |id: i64, key: &Key| json!({"data": [sealed(id, key, &matching_only("Receipts"))], "pendingIndexFileIDs": null, "errFileIDs": null});
    let first_fetch = fetch(&mut server, &[1], receipts(1, &keys[0]));
    let update_fetch = fetch(&mut server, &[2], receipts(2, &keys[1]));

    assert_eq!(
        home.json(&["photos", "discover", "list"]),
        json!([{"name": "Receipts", "fileCount": 1}])
    );
    let lock = ml_directory(&home).join("ml.vecdb.clip.lock");
    fs::remove_file(&lock).unwrap();
    std::os::unix::fs::symlink(home.dir.path().join("missing").join("lock"), &lock).unwrap();
    albums.remove();
    let mut changed = collection(1, "Trips", &album_key);
    changed["updationTime"] = json!(30);
    server
        .mock("GET", "/collections/v2")
        .match_query(Matcher::Any)
        .with_body(json!({"collections": [changed]}).to_string())
        .create();

    let output = success(home.run(&["photos", "discover", "list", "--json"]));
    let stderr = String::from_utf8_lossy(&output.stderr);
    assert!(
        stderr.contains("cannot update the machine learning index"),
        "{stderr}"
    );
    assert_eq!(
        serde_json::from_slice::<Value>(&output.stdout).unwrap(),
        json!([{"name": "Receipts", "fileCount": 2}])
    );
    assert!(!ml_directory(&home).join("damaged").exists());
    consent.assert();
    first.assert();
    update.assert();
    first_fetch.assert();
    update_fetch.assert();
}

#[cfg(unix)]
#[test]
fn discover_searches_the_stored_data_when_the_index_cannot_be_built() {
    let mut server = Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    let album_key = Key::generate();
    let key = Key::generate();
    server
        .mock("GET", "/collections/v2")
        .match_query(Matcher::Any)
        .with_body(json!({"collections": [collection(1, "Trips", &album_key)]}).to_string())
        .create();
    page(
        &mut server,
        1,
        0,
        json!([library_file(1, &album_key, &key)]),
        false,
    )
    .create();
    let consent = consent(&mut server, true, 1);
    let synced = statuses(&mut server, 0, &[status(1, 1, false)], 1);
    let downloaded = fetch(
        &mut server,
        &[1],
        json!({"data": [sealed(1, &key, &matching_only("Receipts"))], "pendingIndexFileIDs": null, "errFileIDs": null}),
    );
    success(home.run(&["photos", "album", "list"]));
    let directory = ml_directory(&home);
    fs::create_dir_all(&directory).unwrap();
    std::os::unix::fs::symlink(
        home.dir.path().join("missing").join("index"),
        directory.join("ml.vecdb.clip"),
    )
    .unwrap();

    let output = success(home.run(&["photos", "discover", "list", "--json"]));
    let stderr = String::from_utf8_lossy(&output.stderr);
    assert!(
        stderr.contains("cannot build the machine learning index"),
        "{stderr}"
    );
    assert_eq!(
        serde_json::from_slice::<Value>(&output.stdout).unwrap(),
        json!([{"name": "Receipts", "fileCount": 1}])
    );
    assert!(!directory.join("damaged").exists());
    consent.assert();
    synced.assert();
    downloaded.assert();
}

#[test]
fn an_unusable_discover_index_is_downloaded_again() {
    let mut server = Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    let albums = albums(&mut server, 3);
    let consent = consent(&mut server, true, 3);
    let empty = statuses(&mut server, 0, &[], 3);

    assert_eq!(home.json(&["photos", "discover", "list"]), json!([]));
    let index = ml_directory(&home).join("ml.vecdb.clip");
    fs::remove_file(&index).unwrap();
    fs::create_dir(&index).unwrap();

    let error = failure(&home.run(&["photos", "discover", "list"]));
    assert!(
        error.contains(
            "the local machine learning data is damaged; run the command online to download it again"
        ),
        "{error}"
    );
    let replaced = success(home.run(&["photos", "discover", "list", "--json"]));
    assert!(String::from_utf8_lossy(&replaced.stderr).contains("downloading it again"));
    assert_eq!(
        serde_json::from_slice::<Value>(&replaced.stdout).unwrap(),
        json!([])
    );
    assert!(index.is_file());
    albums.assert();
    consent.assert();
    empty.assert();
}

#[test]
fn damaged_discover_data_is_downloaded_again() {
    let mut server = Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    let albums = albums(&mut server, 2);
    let consent = consent(&mut server, true, 3);
    let empty = statuses(&mut server, 0, &[], 2);

    assert_eq!(home.json(&["photos", "discover", "list"]), json!([]));
    damage_table(&ml_directory(&home), "ml_store_meta");

    let error = failure(&home.run(&["photos", "discover", "list"]));
    assert!(
        error.contains(
            "the local machine learning data is damaged; run the command online to download it again"
        ),
        "{error}"
    );
    let error = failure(&home.run(&["--offline", "photos", "discover", "list"]));
    assert!(
        error.contains("cannot open the local machine learning data"),
        "{error}"
    );
    let replaced = success(home.run(&["photos", "discover", "list", "--json"]));
    assert!(String::from_utf8_lossy(&replaced.stderr).contains("downloading it again"));
    assert_eq!(
        serde_json::from_slice::<Value>(&replaced.stdout).unwrap(),
        json!([])
    );
    albums.assert();
    consent.assert();
    empty.assert();
}

#[test]
fn undecryptable_files_with_pending_discover_data_keep_results_incomplete() {
    let mut server = Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    let album_key = Key::generate();
    server
        .mock("GET", "/collections/v2")
        .match_query(Matcher::Any)
        .with_body(json!({"collections": [collection(1, "Trips", &album_key)]}).to_string())
        .create();
    let first_key = Key::generate();
    let second_key = Key::generate();
    let mut undecryptable = library_file(3, &album_key, &Key::generate());
    undecryptable["encryptedKey"] = json!(b64::encode(&[7u8; 48]));
    page(
        &mut server,
        1,
        0,
        json!([
            library_file(1, &album_key, &first_key),
            library_file(2, &album_key, &second_key),
            undecryptable
        ]),
        false,
    )
    .create();
    page(&mut server, 1, 10, json!([]), false).create();
    consent(&mut server, true, 4);
    statuses(
        &mut server,
        0,
        &[
            status(1, 1, false),
            status(2, 2, false),
            status(3, 3, false),
        ],
        1,
    );
    statuses(&mut server, 3, &[], 3);
    let readable = fetch(
        &mut server,
        &[1, 2],
        json!({"data": [
            sealed(1, &first_key, &matching_only("Receipts")),
            sealed(2, &second_key, &matching_only("Receipts"))
        ]}),
    );
    let ids = |output: &Output| -> Vec<String> {
        serde_json::from_slice::<Value>(&output.stdout)
            .unwrap()
            .as_array()
            .unwrap()
            .iter()
            .map(|file| file["id"].as_str().unwrap().to_owned())
            .collect()
    };

    let output = home.run(&["photos", "discover", "list", "--json"]);
    let error = failure(&output);
    assert_eq!(
        serde_json::from_slice::<Value>(&output.stdout).unwrap(),
        json!([{"name": "Receipts", "fileCount": 2}])
    );
    assert!(error.contains("file 3:"), "{error}");
    assert!(
        error.contains("machine learning data for some selected files could not be downloaded (1)"),
        "{error}"
    );
    assert!(error.contains("Discover list is incomplete"), "{error}");
    readable.assert();

    let output = home.run(&["photos", "file", "list", "--discover", "receipts", "--json"]);
    let error = failure(&output);
    assert_eq!(ids(&output), ["1", "2"]);
    assert!(error.contains("file 3:"), "{error}");
    assert!(error.contains("file results are incomplete"), "{error}");

    for sorted in [false, true] {
        let mut command = vec![
            "photos",
            "file",
            "list",
            "--discover",
            "receipts",
            "--limit",
            "1",
            "--json",
        ];
        if sorted {
            command.extend(["--sort", "date"]);
        }
        let output = home.run(&command);
        let error = failure(&output);
        assert_eq!(ids(&output).len(), 1, "{command:?}");
        assert!(error.contains("file results are incomplete"), "{error}");
    }
}

#[test]
fn selected_files_are_fetched_apart_from_other_albums() {
    let mut server = Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    let trips_key = Key::generate();
    let phone_key = Key::generate();
    server
        .mock("GET", "/collections/v2")
        .match_query(Matcher::Any)
        .with_body(
            json!({"collections": [
                collection(1, "Trips", &trips_key),
                collection(2, "Phone", &phone_key)
            ]})
            .to_string(),
        )
        .create();
    let receipt_key = Key::generate();
    page(
        &mut server,
        1,
        0,
        json!([library_file(1, &trips_key, &receipt_key)]),
        false,
    )
    .create();
    page(
        &mut server,
        2,
        0,
        json!([library_file(2, &phone_key, &Key::generate())]),
        false,
    )
    .create();
    page(&mut server, 1, 10, json!([]), false).create();
    page(&mut server, 2, 10, json!([]), false).create();
    consent(&mut server, true, 1);
    statuses(
        &mut server,
        0,
        &[status(1, 1, false), status(2, 2, false)],
        1,
    );
    let selected = fetch(
        &mut server,
        &[1],
        json!({"data": [sealed(1, &receipt_key, &matching_only("Receipts"))]}),
    );
    let outside = server
        .mock("POST", "/files/data/fetch")
        .match_body(Matcher::Json(
            json!({"fileIDs": [2], "type": "mldata", "allowPartial": true}),
        ))
        .with_status(400)
        .expect(1)
        .create();

    assert_eq!(
        home.json(&["photos", "file", "list"])
            .as_array()
            .unwrap()
            .len(),
        2
    );
    let output = success(home.run(&["photos", "discover", "list", "--album", "Trips", "--json"]));
    assert_eq!(
        serde_json::from_slice::<Value>(&output.stdout).unwrap(),
        json!([{"name": "Receipts", "fileCount": 1}])
    );
    assert!(
        String::from_utf8_lossy(&output.stderr).contains("cannot download machine learning data")
    );
    selected.assert();
    outside.assert();
}

#[test]
fn revoked_consent_removes_discover_data_when_data_db_cannot_open() {
    let mut server = Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    albums(&mut server, 1);
    statuses(&mut server, 0, &[], 1);
    let granted = consent(&mut server, true, 1);

    assert_eq!(home.json(&["photos", "discover", "list"]), json!([]));
    let directory = ml_directory(&home);
    assert!(directory.exists());
    let connection =
        rusqlite::Connection::open(directory.parent().unwrap().join("data.db")).unwrap();
    connection
        .pragma_update(None, "key", format!("x'{}'", "2a".repeat(32)))
        .unwrap();
    connection.pragma_update(None, "user_version", 99).unwrap();
    drop(connection);
    granted.assert();
    granted.remove();
    let revoked = consent(&mut server, false, 1);

    let error = failure(&home.run(&["photos", "discover", "list"]));
    assert!(
        error.contains("machine learning is off for this account"),
        "{error}"
    );
    assert!(error.contains("database version 99 is newer"), "{error}");
    assert!(!directory.exists());
    revoked.assert();
}

#[test]
fn oversized_discover_data_is_stored_in_bounded_steps() {
    let mut server = Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    let album_key = Key::generate();
    server
        .mock("GET", "/collections/v2")
        .match_query(Matcher::Any)
        .with_body(json!({"collections": [collection(1, "Trips", &album_key)]}).to_string())
        .create();
    let keys: Vec<Key> = (0..13).map(|_| Key::generate()).collect();
    let files: Vec<Value> = keys
        .iter()
        .zip(1..)
        .map(|(key, id)| library_file(id, &album_key, key))
        .collect();
    page(&mut server, 1, 0, json!(files), false).create();
    page(&mut server, 1, 10, json!([]), false).create();
    consent(&mut server, true, 2);
    statuses(
        &mut server,
        0,
        &(1..=13).map(|id| status(id, id, false)).collect::<Vec<_>>(),
        1,
    );
    statuses(&mut server, 13, &[], 1);
    let large = vec![0.0; 95_000];
    let mut data: Vec<Value> = keys[..12]
        .iter()
        .zip(1..)
        .map(|(key, id)| sealed_face(id, key, &large))
        .collect();
    data.push(sealed(13, &keys[12], &matching_only("Receipts")));
    let download = fetch(
        &mut server,
        &(1..=13).collect::<Vec<_>>(),
        json!({ "data": data }),
    );
    let receipts = json!([{"name": "Receipts", "fileCount": 1}]);

    assert_eq!(home.json(&["photos", "discover", "list"]), receipts);
    assert_eq!(home.json(&["photos", "discover", "list"]), receipts);
    download.assert();
}

#[test]
fn large_discover_data_is_fetched_a_few_files_at_a_time() {
    let mut server = Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    let album_key = Key::generate();
    server
        .mock("GET", "/collections/v2")
        .match_query(Matcher::Any)
        .with_body(json!({"collections": [collection(1, "Trips", &album_key)]}).to_string())
        .create();
    let keys: Vec<Key> = (0..4).map(|_| Key::generate()).collect();
    let files: Vec<Value> = keys
        .iter()
        .zip(1..)
        .map(|(key, id)| library_file(id, &album_key, key))
        .collect();
    page(&mut server, 1, 0, json!(files), false).create();
    page(&mut server, 1, 10, json!([]), false).create();
    consent(&mut server, true, 1);
    let rows: Vec<Value> = [10 << 20, 10 << 20, 6 << 20, 1_000]
        .into_iter()
        .zip(1..)
        .map(|(size, id)| {
            let mut row = status(id, id, false);
            row["size"] = json!(size);
            row
        })
        .collect();
    statuses(&mut server, 0, &rows, 1);
    let receipts = matching_only("Receipts");
    let data: Vec<Value> = keys
        .iter()
        .zip(1..)
        .map(|(key, id)| sealed(id, key, &receipts))
        .collect();
    let file_ids: Vec<i64> = (1..=4).collect();
    let downloads: Vec<Mock> = [0..1, 1..3, 3..4]
        .into_iter()
        .map(|batch| {
            fetch(
                &mut server,
                &file_ids[batch.clone()],
                json!({ "data": &data[batch] }),
            )
        })
        .collect();

    assert_eq!(
        home.json(&["photos", "discover", "list"]),
        json!([{"name": "Receipts", "fileCount": 4}])
    );
    for download in downloads {
        download.assert();
    }
}

#[test]
fn missing_discover_data_counts_only_files_the_list_could_show() {
    let mut server = Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    let album_key = Key::generate();
    server
        .mock("GET", "/collections/v2")
        .match_query(Matcher::Any)
        .with_body(json!({"collections": [collection(1, "Trips", &album_key)]}).to_string())
        .create();
    let keys: Vec<Key> = (0..3).map(|_| Key::generate()).collect();
    let file = |id: i64, file_type: i64, created_micros: i64| {
        let metadata = json!({"title": format!("File {id}"), "fileType": file_type, "creationTime": created_micros});
        remote_file_with_key(
            id,
            &album_key,
            &keys[usize::try_from(id - 1).unwrap()],
            b"original",
            &metadata,
            &json!({}),
        )
        .0
    };
    page(
        &mut server,
        1,
        0,
        json!([
            file(1, 0, 1_700_000_000_000_000),
            file(2, 1, 1_700_000_000_000_000),
            file(3, 0, 1_600_000_000_000_000)
        ]),
        false,
    )
    .create();
    page(&mut server, 1, 10, json!([]), false).create();
    consent(&mut server, true, 2);
    let first_statuses = statuses(
        &mut server,
        0,
        &[
            status(1, 1, false),
            status(2, 2, false),
            status(3, 3, false),
        ],
        1,
    );
    let caught_up = statuses(&mut server, 3, &[], 1);
    let first_fetch = fetch(
        &mut server,
        &[1, 2, 3],
        json!({"data": [sealed(1, &keys[0], &matching_only("Screenshots"))], "errFileIDs": [2, 3]}),
    );
    let retry = fetch(
        &mut server,
        &[2, 3],
        json!({"data": [], "errFileIDs": [2, 3]}),
    );
    let ids = |output: &Output| -> Vec<String> {
        serde_json::from_slice::<Value>(&output.stdout)
            .unwrap()
            .as_array()
            .unwrap()
            .iter()
            .map(|file| file["id"].as_str().unwrap().to_owned())
            .collect()
    };

    let output = home.run(&[
        "photos",
        "file",
        "list",
        "--album",
        "Trips",
        "--discover",
        "screenshots",
        "--json",
    ]);
    let error = failure(&output);
    assert_eq!(ids(&output), ["1"]);
    assert!(
        error.contains("machine learning data for some selected files could not be downloaded (1)"),
        "{error}"
    );
    assert!(error.contains("file results are incomplete"), "{error}");

    let output = success(home.run(&[
        "photos",
        "file",
        "list",
        "--discover",
        "screenshots",
        "--since",
        "2021-01-01",
        "--json",
    ]));
    assert_eq!(ids(&output), ["1"]);
    let error = String::from_utf8_lossy(&output.stderr);
    assert!(!error.contains("could not be downloaded"), "{error}");
    let output = success(home.run(&[
        "--offline",
        "photos",
        "file",
        "list",
        "--discover",
        "screenshots",
        "--month",
        "11",
        "--json",
    ]));
    assert_eq!(ids(&output), ["1"]);
    first_statuses.assert();
    caught_up.assert();
    first_fetch.assert();
    retry.assert();
}
