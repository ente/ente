use mockito::{Matcher, Server};

use super::{
    discover::{consent, encrypted_ml_data, fetch, library_file, status, statuses},
    files::{collection, page},
    people::{people_key, person},
    *,
};

const FACE_A: [f64; 4] = [0.5, -0.25, 0.125, 1.0];
const FACE_B: [f64; 4] = [-1.0, 0.75, 0.0, 0.25];

fn face(face_id: &str, embedding: &[f64]) -> Value {
    json!({
        "faceID": face_id,
        "embedding": embedding,
        "score": 0.9,
        "blur": 120.0,
        "detection": {
            "box": {"x": 0.1, "y": 0.2, "width": 0.3, "height": 0.4},
            "landmarks": landmarks(),
        },
    })
}

fn landmarks() -> Value {
    json!([
        {"x": 0.3, "y": 0.35},
        {"x": 0.7, "y": 0.3},
        {"x": 0.5, "y": 0.5},
        {"x": 0.35, "y": 0.7},
        {"x": 0.65, "y": 0.75},
    ])
}

fn sealed(file_id: i64, key: &Key, faces: Value, clip: &[f32]) -> Value {
    sealed_with_clip_version(file_id, key, faces, clip, 1)
}

fn sealed_with_clip_version(
    file_id: i64,
    key: &Key,
    faces: Value,
    clip: &[f32],
    clip_version: i64,
) -> Value {
    let client = "ente-cli-ml-export-test";
    let data = json!({
        "face": {"version": 1, "client": client, "width": 4000, "height": 3000, "faces": faces},
        "clip": {"version": clip_version, "client": client, "embedding": clip},
    });
    let mut sealed = encrypted_ml_data(key, &data);
    sealed["fileID"] = json!(file_id);
    sealed
}

fn clip(reversed: bool) -> Vec<f32> {
    let values = (0..512).map(|i| (i - 256) as f32 / 512.0);
    if reversed {
        values.rev().collect()
    } else {
        values.collect()
    }
}

fn lines(output: &Output) -> Vec<Value> {
    String::from_utf8(output.stdout.clone())
        .unwrap()
        .lines()
        .map(|line| serde_json::from_str(line).unwrap())
        .collect()
}

fn file_ids(lines: &[Value]) -> Vec<&str> {
    lines
        .iter()
        .map(|line| line["fileId"].as_str().unwrap())
        .collect()
}

fn exported_face(face_id: &str, person: Value) -> Value {
    json!({
        "faceId": face_id,
        "person": person,
        "box": {"x": 0.1, "y": 0.2, "width": 0.3, "height": 0.4},
        "landmarks": landmarks(),
        "score": 0.9,
        "blur": 120.0,
    })
}

fn assert_int8(embedding: &Value, original: &[f64]) {
    let scale = embedding["scale"].as_f64().unwrap();
    let values: Vec<i64> = embedding["values"]
        .as_array()
        .unwrap()
        .iter()
        .map(|value| value.as_i64().unwrap())
        .collect();
    assert_eq!(values.len(), original.len());
    assert_eq!(values.iter().map(|value| value.abs()).max(), Some(127));
    for (value, original) in values.iter().zip(original) {
        assert!(
            (*value as f64 * scale - original).abs() <= scale / 2.0 + 1e-6,
            "{value} * {scale} is not close to {original}"
        );
    }
}

fn float32_values(embedding: &Value) -> Vec<f32> {
    embedding
        .as_array()
        .unwrap()
        .iter()
        .map(|value| value.as_f64().unwrap() as f32)
        .collect()
}

#[test]
fn ml_export_writes_own_files_with_faces_people_and_optional_embeddings() {
    let mut server = Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    let trips_key = Key::generate();
    server
        .mock("GET", "/collections/v2")
        .match_query(Matcher::Any)
        .with_body(json!({"collections": [collection(1, "Trips", &trips_key)]}).to_string())
        .create();
    let keys: Vec<Key> = (0..5).map(|_| Key::generate()).collect();
    let mut shared = library_file(4, &trips_key, &keys[3]);
    shared["ownerID"] = json!(42);
    page(
        &mut server,
        1,
        0,
        json!([
            library_file(1, &trips_key, &keys[0]),
            library_file(2, &trips_key, &keys[1]),
            library_file(3, &trips_key, &keys[2]),
            shared,
            library_file(5, &trips_key, &keys[4]),
        ]),
        false,
    )
    .create();
    let consent = consent(&mut server, true, 1);
    let people = Key::generate();
    let people_key = people_key(&mut server, &people);
    let ada = person(
        &people,
        "ada",
        10,
        &json!({"name": "Ada", "assigned": [{"id": "c1", "faces": ["1_1_1_1_1", "4_1_1_1_1"]}]}),
    );
    let grace = person(
        &people,
        "grace",
        20,
        &json!({"name": "Grace", "isHidden": true, "manuallyAssigned": [3, 4]}),
    );
    let ignored = person(
        &people,
        "ignored",
        5,
        &json!({"name": "", "isHidden": true, "assigned": [{"id": "c3", "faces": ["1_2_2_2_2"]}], "manuallyAssigned": [2, 5]}),
    );
    let bob = person(
        &people,
        "bob",
        30,
        &json!({"name": "Bob", "assigned": [{"id": "c4", "faces": ["1_2_2_2_2"]}]}),
    );
    let people_diff = server
        .mock("GET", "/user-entity/entity/diff")
        .match_query(Matcher::Any)
        .with_body(json!({"diff": [ada, grace, ignored, bob]}).to_string())
        .expect(1)
        .create();
    let synced = statuses(
        &mut server,
        0,
        &[status(1, 1, false), status(2, 2, false)],
        1,
    );
    let downloaded = fetch(
        &mut server,
        &[1, 2],
        json!({
            "data": [
                sealed(
                    1,
                    &keys[0],
                    json!([face("1_2_2_2_2", &FACE_B), face("1_1_1_1_1", &FACE_A)]),
                    &clip(false),
                ),
                sealed_with_clip_version(2, &keys[1], json!([]), &clip(true), 2),
            ],
            "pendingIndexFileIDs": null,
            "errFileIDs": null,
        }),
    );

    let output = success(home.run(&["photos", "ml", "export"]));
    let exported = lines(&output);
    let ada = json!({"id": "ada", "name": "Ada", "hidden": false});
    assert_eq!(
        exported,
        [
            json!({
                "fileId": "1",
                "people": [ada],
                "faces": [exported_face("1_1_1_1_1", ada), exported_face("1_2_2_2_2", Value::Null)],
            }),
            json!({"fileId": "2", "people": [], "faces": []}),
            json!({"fileId": "3", "people": [{"id": "grace", "name": "Grace", "hidden": true}], "faces": null}),
        ]
    );
    assert!(
        String::from_utf8_lossy(&output.stderr)
            .contains("Exported machine learning data for 3 files with 2 faces.")
    );
    consent.assert();
    people_key.assert();
    people_diff.assert();
    synced.assert();
    downloaded.assert();

    let int8 = lines(&success(home.run(&[
        "--offline",
        "photos",
        "ml",
        "export",
        "--embeddings",
    ])));
    assert_eq!(file_ids(&int8), ["1", "2", "3"]);
    assert_int8(&int8[0]["faces"][0]["embedding"], &FACE_A);
    assert_int8(&int8[0]["faces"][1]["embedding"], &FACE_B);
    for (line, reversed) in [(&int8[0], false), (&int8[1], true)] {
        let values: Vec<f64> = clip(reversed).into_iter().map(f64::from).collect();
        assert_int8(&line["clip"]["embedding"], &values);
    }
    assert_eq!(int8[1]["faces"], json!([]));
    assert_eq!(int8[2]["clip"], Value::Null);

    let float32 = lines(&success(home.run(&[
        "--offline",
        "photos",
        "ml",
        "export",
        "--embeddings",
        "--embedding-format",
        "float32",
    ])));
    assert_eq!(file_ids(&float32), ["1", "2", "3"]);
    let as_f32 = |values: &[f64]| values.iter().map(|&value| value as f32).collect::<Vec<_>>();
    assert_eq!(
        float32_values(&float32[0]["faces"][0]["embedding"]),
        as_f32(&FACE_A)
    );
    assert_eq!(
        float32_values(&float32[0]["faces"][1]["embedding"]),
        as_f32(&FACE_B)
    );
    assert_eq!(
        float32_values(&float32[0]["clip"]["embedding"]),
        clip(false)
    );
    assert_eq!(float32_values(&float32[1]["clip"]["embedding"]), clip(true));
    assert_eq!(float32[2]["clip"], Value::Null);
}

#[test]
fn album_exports_report_files_whose_data_could_not_be_downloaded() {
    let mut server = Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    let trips_key = Key::generate();
    let other_key = Key::generate();
    server
        .mock("GET", "/collections/v2")
        .match_query(Matcher::Any)
        .with_body(
            json!({"collections": [collection(1, "Trips", &trips_key), collection(2, "Other", &other_key)]})
                .to_string(),
        )
        .create();
    let keys: Vec<Key> = (0..2).map(|_| Key::generate()).collect();
    page(
        &mut server,
        1,
        0,
        json!([
            library_file(1, &trips_key, &keys[0]),
            library_file(2, &trips_key, &keys[1]),
        ]),
        false,
    )
    .create();
    consent(&mut server, true, 1);
    server
        .mock("GET", "/user-entity/entity/diff")
        .match_query(Matcher::Any)
        .with_body(json!({"diff": []}).to_string())
        .create();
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
    let selected = fetch(
        &mut server,
        &[1, 2],
        json!({
            "data": [sealed(1, &keys[0], json!([face("1_1_1_1_1", &FACE_A)]), &clip(false))],
            "pendingIndexFileIDs": null,
            "errFileIDs": [2],
        }),
    );

    let output = home.run(&["photos", "ml", "export", "--album", "Trips"]);
    let error = failure(&output);
    let exported = lines(&output);
    assert_eq!(file_ids(&exported), ["1"]);
    assert_eq!(
        exported[0]["faces"],
        json!([exported_face("1_1_1_1_1", Value::Null)])
    );
    assert!(
        error.contains("machine learning data for some selected files could not be downloaded (1)"),
        "{error}"
    );
    assert!(
        error.contains("machine learning export is incomplete"),
        "{error}"
    );
    assert!(!error.contains("cannot download"), "{error}");
    selected.assert();
}

fn unreadable(mut file: Value) -> Value {
    file["encryptedKey"] = json!(b64::encode(&[7u8; 48]));
    file
}

#[test]
fn unreadable_and_unexportable_files_are_reported_while_the_rest_is_written() {
    let mut server = Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    let trips_key = Key::generate();
    server
        .mock("GET", "/collections/v2")
        .match_query(Matcher::Any)
        .with_body(json!({"collections": [collection(1, "Trips", &trips_key)]}).to_string())
        .create();
    let keys: Vec<Key> = (0..5).map(|_| Key::generate()).collect();
    let mut shared = unreadable(library_file(4, &trips_key, &keys[3]));
    shared["ownerID"] = json!(42);
    page(
        &mut server,
        1,
        0,
        json!([
            library_file(1, &trips_key, &keys[0]),
            library_file(2, &trips_key, &keys[1]),
            unreadable(library_file(3, &trips_key, &keys[2])),
            shared,
            unreadable(library_file(5, &trips_key, &keys[4])),
        ]),
        false,
    )
    .create();
    consent(&mut server, true, 1);
    let people = Key::generate();
    people_key(&mut server, &people);
    let ada = person(
        &people,
        "ada",
        10,
        &json!({"name": "Ada", "manuallyAssigned": [4]}),
    );
    let ignored = person(
        &people,
        "ignored",
        20,
        &json!({"name": "(ignored)", "manuallyAssigned": [5]}),
    );
    server
        .mock("GET", "/user-entity/entity/diff")
        .match_query(Matcher::Any)
        .with_body(json!({"diff": [ada, ignored]}).to_string())
        .create();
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
    let downloaded = fetch(
        &mut server,
        &[1, 2],
        json!({
            "data": [
                sealed(1, &keys[0], json!([face("1_1_1_1_1", &FACE_A)]), &clip(false)),
                sealed(2, &keys[1], json!([face("2_1_1_1_\u{1b}1", &[1e39, 0.5])]), &clip(true)),
            ],
            "pendingIndexFileIDs": null,
            "errFileIDs": null,
        }),
    );

    let output = home.run(&[
        "photos",
        "ml",
        "export",
        "--embeddings",
        "--embedding-format",
        "float32",
    ]);
    let error = failure(&output);
    assert_eq!(file_ids(&lines(&output)), ["1"]);
    assert!(
        error.contains(
            "file 2: face 2_1_1_1_\\u{1b}1: the embedding has values outside the 32-bit float range"
        ),
        "{error}"
    );
    assert!(!error.contains('\u{1b}'), "{error}");
    assert!(error.contains("file 3: "), "{error}");
    assert!(!error.contains("file 4"), "{error}");
    assert!(!error.contains("file 5"), "{error}");
    assert!(
        error.contains("machine learning data for some selected files could not be downloaded (1)"),
        "{error}"
    );
    assert!(
        error.contains("machine learning export is incomplete"),
        "{error}"
    );
    downloaded.assert();

    let output = home.run(&["--offline", "photos", "ml", "export", "--embeddings"]);
    let error = failure(&output);
    assert_eq!(file_ids(&lines(&output)), ["1"]);
    assert!(error.contains("file 2: face 2_1_1_1_\\u{1b}1: "), "{error}");

    let output = home.run(&["--offline", "photos", "ml", "export"]);
    let error = failure(&output);
    assert_eq!(file_ids(&lines(&output)), ["1", "2"]);
    assert!(!error.contains("file 2"), "{error}");
    assert!(error.contains("file 3: "), "{error}");
}

#[test]
fn a_failed_people_refresh_stops_the_export_before_any_output() {
    let mut server = Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    let trips_key = Key::generate();
    server
        .mock("GET", "/collections/v2")
        .match_query(Matcher::Any)
        .with_body(json!({"collections": [collection(1, "Trips", &trips_key)]}).to_string())
        .create();
    let key = Key::generate();
    page(
        &mut server,
        1,
        0,
        json!([library_file(1, &trips_key, &key)]),
        false,
    )
    .create();
    consent(&mut server, true, 2);
    let people = Key::generate();
    people_key(&mut server, &people);
    let ada = person(
        &people,
        "ada",
        10,
        &json!({"name": "Ada", "assigned": [{"id": "c1", "faces": ["1_1_1_1_1"]}]}),
    );
    let people_diff = server
        .mock("GET", "/user-entity/entity/diff")
        .match_query(Matcher::Any)
        .with_body(json!({"diff": [ada]}).to_string())
        .expect(1)
        .create();
    statuses(&mut server, 0, &[status(1, 1, false)], 1);
    fetch(
        &mut server,
        &[1],
        json!({
            "data": [sealed(1, &key, json!([face("1_1_1_1_1", &FACE_A)]), &clip(false))],
            "pendingIndexFileIDs": null,
            "errFileIDs": null,
        }),
    );
    assert_eq!(
        file_ids(&lines(&success(home.run(&["photos", "ml", "export"])))),
        ["1"]
    );
    people_diff.assert();
    people_diff.remove();
    let failing = server
        .mock("GET", "/user-entity/entity/diff")
        .match_query(Matcher::Any)
        .with_status(400)
        .expect(1)
        .create();

    let output = home.run(&["photos", "ml", "export"]);
    failure(&output);
    assert!(output.stdout.is_empty());
    failing.assert();
}

#[test]
fn ml_export_needs_machine_learning_on() {
    let mut server = Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    let consent = consent(&mut server, false, 1);

    let error = failure(&home.run(&["photos", "ml", "export"]));
    assert!(
        error.contains(
            "machine learning is off for this account; turn it on in the Ente Photos app under Settings > Machine learning to export machine learning data"
        ),
        "{error}"
    );
    consent.assert();
}
