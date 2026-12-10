use mockito::{Matcher, Server};

use super::{
    discover::{consent, fetch, library_file, sealed, status, statuses},
    files::{collection, page, remote_file_with_key},
    *,
};

fn tilted(distance: f32) -> Vec<f32> {
    let mut vector = vec![0.0; 512];
    vector[0] = 1.0 - distance;
    vector[1] = (1.0 - vector[0] * vector[0]).sqrt();
    vector
}

#[test]
fn similar_list_reports_photos_it_could_not_check() {
    let mut server = Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    let trips_key = Key::generate();
    let hidden_key = Key::generate();
    let mut hidden = collection(2, "Hidden", &hidden_key);
    let visibility = blob::encrypt_json(&json!({"visibility": 2}), &hidden_key).unwrap();
    hidden["magicMetadata"] = json!({"data": b64::encode(&visibility.encrypted_data), "header": b64::encode(visibility.decryption_header.as_bytes())});
    server
        .mock("GET", "/collections/v2")
        .match_query(Matcher::Any)
        .with_body(json!({"collections": [collection(1, "Trips", &trips_key), hidden]}).to_string())
        .create();
    let keys: Vec<Key> = (0..4).map(|_| Key::generate()).collect();
    let mut unreadable = library_file(4, &trips_key, &keys[3]);
    unreadable["encryptedKey"] = json!(b64::encode(&[7u8; 48]));
    page(
        &mut server,
        1,
        0,
        json!([
            library_file(1, &trips_key, &keys[0]),
            library_file(2, &trips_key, &keys[1]),
            unreadable
        ]),
        false,
    )
    .create();
    page(
        &mut server,
        2,
        0,
        json!([library_file(3, &hidden_key, &keys[2])]),
        false,
    )
    .create();
    let consent = consent(&mut server, true, 1);
    let people = server
        .mock("GET", "/user-entity/entity/diff")
        .match_query(Matcher::Any)
        .with_body(json!({"diff": []}).to_string())
        .expect(1)
        .create();
    let rows: Vec<Value> = (1..=4).map(|id| status(id, id, false)).collect();
    let synced = statuses(&mut server, 0, &rows, 1);
    let selected = fetch(
        &mut server,
        &[1, 2],
        json!({
            "data": [sealed(1, &keys[0], &tilted(0.0)), sealed(2, &keys[1], &tilted(0.0004))],
            "pendingIndexFileIDs": null,
            "errFileIDs": null,
        }),
    );
    let others = fetch(
        &mut server,
        &[3],
        json!({"data": [], "pendingIndexFileIDs": null, "errFileIDs": [3]}),
    );

    let output = home.run(&["photos", "similar", "list", "--json"]);
    let error = failure(&output);
    let groups: Value = serde_json::from_slice(&output.stdout).unwrap();
    assert_eq!(groups.as_array().unwrap().len(), 1, "{groups}");
    assert_eq!(groups[0]["tier"], "close");
    assert_eq!(
        groups[0]["files"]
            .as_array()
            .unwrap()
            .iter()
            .map(|file| file["id"].as_str().unwrap())
            .collect::<std::collections::BTreeSet<_>>(),
        ["1", "2"].into()
    );
    assert!(
        error.contains("machine learning data for some selected files could not be downloaded (1)"),
        "{error}"
    );
    assert!(error.contains("file 4: "), "{error}");
    assert!(!error.contains("file 3"), "{error}");
    assert!(
        error.contains("similar photos list is incomplete"),
        "{error}"
    );
    consent.assert();
    people.assert();
    synced.assert();
    selected.assert();
    others.assert();
}

#[test]
fn similar_thresholds_outside_the_app_range_are_rejected() {
    let home = TestHome::new();
    for threshold in ["0.009", "0.151", "close"] {
        let error = failure(&home.run(&["photos", "similar", "list", "--threshold", threshold]));
        assert!(error.contains("--threshold"), "{threshold}: {error}");
    }
}

fn tilted_away(distance: f32) -> Vec<f32> {
    let mut vector = vec![0.0; 512];
    vector[10] = 1.0 - distance;
    vector[11] = (1.0 - vector[10] * vector[10]).sqrt();
    vector
}

fn file_ids(groups: &Value) -> Vec<Vec<String>> {
    groups
        .as_array()
        .unwrap()
        .iter()
        .map(|group| {
            group["files"]
                .as_array()
                .unwrap()
                .iter()
                .map(|file| file["id"].as_str().unwrap().to_owned())
                .collect()
        })
        .collect()
}

#[test]
fn album_runs_keep_favorites_and_skip_photos_in_hidden_albums() {
    let mut server = Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    let trips_key = Key::generate();
    let hidden_key = Key::generate();
    let favorites_key = Key::generate();
    let mut hidden = collection(2, "Hidden", &hidden_key);
    let visibility = blob::encrypt_json(&json!({"visibility": 2}), &hidden_key).unwrap();
    hidden["magicMetadata"] = json!({"data": b64::encode(&visibility.encrypted_data), "header": b64::encode(visibility.decryption_header.as_bytes())});
    let mut favorites = collection(3, "Favorites", &favorites_key);
    favorites["type"] = json!("favorites");
    server
        .mock("GET", "/collections/v2")
        .match_query(Matcher::Any)
        .with_body(
            json!({"collections": [collection(1, "Trips", &trips_key), hidden, favorites]})
                .to_string(),
        )
        .create();
    let keys: Vec<Key> = (0..5).map(|_| Key::generate()).collect();
    let dated = remote_file_with_key(
        2,
        &trips_key,
        &keys[1],
        b"original",
        &json!({"title": "File 2.jpg", "fileType": 0, "creationTime": 1_700_000_000_000_000i64}),
        &json!({"dateTime": "2023-11-14T09:30:00"}),
    )
    .0;
    page(
        &mut server,
        1,
        0,
        json!([
            library_file(1, &trips_key, &keys[0]),
            dated,
            library_file(5, &trips_key, &keys[4])
        ]),
        false,
    )
    .create();
    page(
        &mut server,
        3,
        0,
        json!([library_file(1, &favorites_key, &keys[0])]),
        false,
    )
    .create();
    page(
        &mut server,
        2,
        0,
        json!([
            library_file(3, &hidden_key, &keys[2]),
            library_file(4, &hidden_key, &keys[3]),
            library_file(5, &hidden_key, &keys[4])
        ]),
        false,
    )
    .create();
    for album in 1..=3 {
        page(&mut server, album, 10, json!([]), false).create();
    }
    let consent = consent(&mut server, true, 3);
    let people = server
        .mock("GET", "/user-entity/entity/diff")
        .match_query(Matcher::Any)
        .with_body(json!({"diff": []}).to_string())
        .expect(3)
        .create();
    let rows: Vec<Value> = (1..=5).map(|id| status(id, id, false)).collect();
    let synced = statuses(&mut server, 0, &rows, 1);
    let caught_up = statuses(&mut server, 5, &[], 2);
    let trips = fetch(
        &mut server,
        &[1, 2],
        json!({
            "data": [sealed(1, &keys[0], &tilted(0.0)), sealed(2, &keys[1], &tilted(0.0004))],
            "pendingIndexFileIDs": null,
            "errFileIDs": null,
        }),
    );
    let hidden_files = fetch(
        &mut server,
        &[3, 4, 5],
        json!({
            "data": [
                sealed(3, &keys[2], &tilted_away(0.0)),
                sealed(4, &keys[3], &tilted_away(0.0003)),
                sealed(5, &keys[4], &tilted(0.0002))
            ],
            "pendingIndexFileIDs": null,
            "errFileIDs": null,
        }),
    );

    let in_trips = home.json(&["photos", "similar", "list", "--album", "Trips"]);
    assert_eq!(file_ids(&in_trips), [["1", "2"]], "{in_trips}");
    assert_eq!(in_trips[0]["files"][0]["favorite"], true, "{in_trips}");
    assert_eq!(in_trips[0]["files"][1]["favorite"], false, "{in_trips}");
    assert_eq!(
        in_trips[0]["files"][1]["dateTime"], "2023-11-14T09:30:00",
        "{in_trips}"
    );
    assert_eq!(
        home.json(&["photos", "similar", "list", "--album", "Hidden"]),
        json!([])
    );
    assert_eq!(
        file_ids(&home.json(&["photos", "similar", "list"])),
        [["1", "2"]]
    );
    consent.assert();
    people.assert();
    synced.assert();
    caught_up.assert();
    trips.assert();
    hidden_files.assert();
}

#[test]
fn discover_results_do_not_depend_on_running_similar_first() {
    let mut server = Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    let trips_key = Key::generate();
    let key = Key::generate();
    server
        .mock("GET", "/collections/v2")
        .match_query(Matcher::Any)
        .with_body(json!({"collections": [collection(1, "Trips", &trips_key)]}).to_string())
        .create();
    page(
        &mut server,
        1,
        0,
        json!([library_file(1, &trips_key, &key)]),
        false,
    )
    .create();
    page(&mut server, 1, 10, json!([]), false).create();
    let consent = consent(&mut server, true, 3);
    server
        .mock("GET", "/user-entity/entity/diff")
        .match_query(Matcher::Any)
        .with_body(json!({"diff": []}).to_string())
        .create();
    let synced = statuses(&mut server, 0, &[status(1, 1, false)], 1);
    let caught_up = statuses(&mut server, 1, &[], 2);
    let mut embedding = vec![0.0f32; 512];
    embedding[0] = -0.929_554_6;
    embedding[15] = 0.368_684_4;
    let downloaded = fetch(
        &mut server,
        &[1],
        json!({"data": [sealed(1, &key, &embedding)], "pendingIndexFileIDs": null, "errFileIDs": null}),
    );

    let first = home.json(&["photos", "discover", "list"]);
    assert_eq!(home.json(&["photos", "similar", "list"]), json!([]));
    assert_eq!(home.json(&["photos", "discover", "list"]), first);
    consent.assert();
    synced.assert();
    caught_up.assert();
    downloaded.assert();
}

pub(super) fn people_without_records(server: &mut Server) {
    server
        .mock("GET", "/user-entity/entity/diff")
        .match_query(Matcher::Any)
        .with_body(json!({"diff": []}).to_string())
        .create();
}

#[test]
fn an_unreadable_album_stops_the_list_before_any_group() {
    let mut server = Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    let trips_key = Key::generate();
    let mut mystery = collection(9, "Mystery", &Key::generate());
    mystery["type"] = json!("mystery");
    server
        .mock("GET", "/collections/v2")
        .match_query(Matcher::Any)
        .with_body(
            json!({"collections": [collection(1, "Trips", &trips_key), mystery]}).to_string(),
        )
        .create();
    let keys: Vec<Key> = (0..2).map(|_| Key::generate()).collect();
    page(
        &mut server,
        1,
        0,
        json!([
            library_file(1, &trips_key, &keys[0]),
            library_file(2, &trips_key, &keys[1])
        ]),
        false,
    )
    .create();
    consent(&mut server, true, 1);
    people_without_records(&mut server);
    statuses(
        &mut server,
        0,
        &[status(1, 1, false), status(2, 2, false)],
        1,
    );

    let output = home.run(&["photos", "similar", "list", "--album", "Trips"]);
    let error = failure(&output);
    assert!(
        error.contains("cannot list similar photos: album 9 is unavailable"),
        "{error}"
    );
    assert!(output.stdout.is_empty());
}

fn assert_offline_album_run_needs(later_album: impl FnOnce(&Key) -> Value, name: &str) {
    let mut server = Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    let trips_key = Key::generate();
    let later_key = Key::generate();
    let trips_only = server
        .mock("GET", "/collections/v2")
        .match_query(Matcher::Any)
        .with_body(json!({"collections": [collection(1, "Trips", &trips_key)]}).to_string())
        .create();
    let keys: Vec<Key> = (0..2).map(|_| Key::generate()).collect();
    page(
        &mut server,
        1,
        0,
        json!([
            library_file(1, &trips_key, &keys[0]),
            library_file(2, &trips_key, &keys[1])
        ]),
        false,
    )
    .create();
    consent(&mut server, true, 1);
    people_without_records(&mut server);
    statuses(
        &mut server,
        0,
        &[status(1, 1, false), status(2, 2, false)],
        1,
    );
    fetch(
        &mut server,
        &[1, 2],
        json!({
            "data": [sealed(1, &keys[0], &tilted(0.0)), sealed(2, &keys[1], &tilted(0.0004))],
            "pendingIndexFileIDs": null,
            "errFileIDs": null,
        }),
    );

    assert_eq!(
        file_ids(&home.json(&["photos", "similar", "list", "--album", "Trips"])),
        [["1", "2"]]
    );
    trips_only.remove();
    server
        .mock("GET", "/collections/v2")
        .match_query(Matcher::Any)
        .with_body(
            json!({"collections": [collection(1, "Trips", &trips_key), later_album(&later_key)]})
                .to_string(),
        )
        .create();
    success(home.run(&["photos", "album", "list"]));

    let error = failure(&home.run(&["--offline", "photos", "similar", "list", "--album", "Trips"]));
    assert!(
        error.contains(&format!(
            "files for album {name:?} have not finished syncing; run the command online first"
        )),
        "{error}"
    );
}

#[test]
fn offline_album_runs_need_every_hidden_album_synced() {
    assert_offline_album_run_needs(
        |key| {
            let mut secret = collection(2, "Secret", key);
            let visibility = blob::encrypt_json(&json!({"visibility": 2}), key).unwrap();
            secret["magicMetadata"] = json!({"data": b64::encode(&visibility.encrypted_data), "header": b64::encode(visibility.decryption_header.as_bytes())});
            secret
        },
        "Secret",
    );
}

#[test]
fn offline_album_runs_need_favorites_synced() {
    assert_offline_album_run_needs(
        |key| {
            let mut favorites = collection(3, "Favorites", key);
            favorites["type"] = json!("favorites");
            favorites
        },
        "Favorites",
    );
}
