use std::collections::BTreeSet;

use chrono::{Datelike, NaiveDate, Utc};
use mockito::{Matcher, Server, ServerGuard};

use super::{
    discover::{
        consent, fetch, library_file, matching_nothing, ml_directory, sealed, status, statuses,
    },
    files::{collection, page, remote_file_with_key},
    similar::people_without_records,
    *,
};

pub(super) fn today() -> NaiveDate {
    Utc::now().date_naive()
}

pub(super) fn is_today(date: NaiveDate) -> bool {
    today() == date
}

pub(super) fn taken_on(date: NaiveDate) -> i64 {
    date.and_hms_opt(12, 0, 0)
        .unwrap()
        .and_utc()
        .timestamp_micros()
}

pub(super) fn years_before(date: NaiveDate, years: i32) -> NaiveDate {
    date.with_year(date.year() - years).unwrap()
}

pub(super) fn file_ids(memory: &Value) -> BTreeSet<i64> {
    memory["files"]
        .as_array()
        .unwrap()
        .iter()
        .map(|file| file["id"].as_str().unwrap().parse().unwrap())
        .collect()
}

fn photo(id: i64, collection_key: &Key, created: i64, archived: bool) -> Value {
    photo_with(
        id,
        &format!("{id}.jpg"),
        collection_key,
        created,
        archived,
        &json!({}),
    )
}

fn photo_with(
    id: i64,
    title: &str,
    collection_key: &Key,
    created: i64,
    archived: bool,
    public: &Value,
) -> Value {
    let metadata = json!({"title": title, "fileType": 0, "creationTime": created});
    let (mut file, _) = remote_file_with_key(
        id,
        collection_key,
        &Key::generate(),
        b"original",
        &metadata,
        public,
    );
    if !archived {
        file.as_object_mut().unwrap().remove("magicMetadata");
    }
    file
}

#[test]
fn memory_list_tells_on_this_day_from_visible_files_without_ml() {
    let mut server = Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    let trips_key = Key::generate();
    let junk_key = Key::generate();
    let hidden_key = Key::generate();
    let screenshots_key = Key::generate();
    let mut hidden = collection(3, "Secret", &hidden_key);
    let visibility = blob::encrypt_json(&json!({"visibility": 2}), &hidden_key).unwrap();
    hidden["magicMetadata"] = json!({"data": b64::encode(&visibility.encrypted_data), "header": b64::encode(visibility.decryption_header.as_bytes())});
    server
        .mock("GET", "/collections/v2")
        .match_query(Matcher::Any)
        .with_body(
            json!({"collections": [
                collection(1, "Trips", &trips_key),
                collection(2, "WhatsApp Images", &junk_key),
                hidden,
                collection(4, "Screenshots", &screenshots_key),
            ]})
            .to_string(),
        )
        .create();
    let today = today();
    let four_years_ago = taken_on(years_before(today, 4));
    let eight_years_ago = taken_on(years_before(today, 8));
    let recorded = format!("{}T09:30:00", years_before(today, 4));
    let created_the_utc_day_before = four_years_ago - 13 * 3_600_000_000;
    page(
        &mut server,
        1,
        0,
        json!([
            photo_with(
                1,
                "1.jpg",
                &trips_key,
                created_the_utc_day_before,
                false,
                &json!({"dateTime": recorded})
            ),
            photo(2, &trips_key, four_years_ago + 1, false),
            photo(3, &trips_key, eight_years_ago, false),
            photo(4, &trips_key, eight_years_ago + 1, false),
            photo(5, &trips_key, eight_years_ago + 2, false),
            photo(6, &trips_key, eight_years_ago + 3, true),
            photo_with(
                9,
                "Screenshot_20220101-120000.png",
                &trips_key,
                four_years_ago + 4,
                false,
                &json!({})
            ),
        ]),
        false,
    )
    .create();
    page(
        &mut server,
        2,
        0,
        json!([photo(7, &junk_key, four_years_ago + 2, false)]),
        false,
    )
    .create();
    page(
        &mut server,
        3,
        0,
        json!([photo(8, &hidden_key, four_years_ago + 3, false)]),
        false,
    )
    .create();
    page(
        &mut server,
        4,
        0,
        json!([photo(10, &screenshots_key, four_years_ago + 5, false)]),
        false,
    )
    .create();
    home.json(&["photos", "file", "list"]);

    let output = home.run(&["--offline", "photos", "memories", "list", "--json"]);
    let listed_today = is_today(today);
    let errors = failure(&output);
    for expected in [
        "no local machine learning data; memories of people and themes are left out",
        "trips are approximate and named by year: location data has not been downloaded",
        "memories are incomplete",
    ] {
        assert!(errors.contains(expected), "{errors}");
    }
    let memories: Value = serde_json::from_slice(&output.stdout).unwrap();
    let memories = memories.as_array().unwrap();
    let shown: BTreeSet<i64> = memories.iter().flat_map(file_ids).collect();
    for left_out in [6, 8, 9, 10] {
        assert!(!shown.contains(&left_out), "{memories:?}");
    }
    if listed_today {
        let on_this_day = memories
            .iter()
            .find(|memory| memory["type"] == "onThisDay")
            .unwrap_or_else(|| panic!("{memories:?}"));
        assert_eq!(on_this_day["title"], "On this day");
        let ids = file_ids(on_this_day);
        assert_eq!(ids.len(), 3);
        assert!(ids.contains(&1) && ids.contains(&2));
        assert_eq!(ids.range(3..=5).count(), 1);
        let first = &on_this_day["files"][0];
        assert_eq!(
            first["name"],
            format!("{}.jpg", first["id"].as_str().unwrap())
        );
        assert!(first["createdAt"].as_str().unwrap().ends_with('Z'));
        let date_time = |id: &str| {
            let files = on_this_day["files"].as_array().unwrap();
            files.iter().find(|file| file["id"] == id).unwrap()["dateTime"].clone()
        };
        assert_eq!(date_time("1"), recorded);
        assert_eq!(date_time("2"), Value::Null);
    }

    let text = home.run(&["--offline", "photos", "memories", "list"]);
    let listed_today = is_today(today);
    failure(&text);
    let text = String::from_utf8(text.stdout).unwrap();
    if listed_today {
        assert!(text.contains("On this day (3 files)\nID"), "{text}");
    }
}

#[test]
fn an_unreadable_album_stops_the_memory_list_before_any_memory() {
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
    page(
        &mut server,
        1,
        0,
        json!([photo(
            1,
            &trips_key,
            taken_on(years_before(today(), 4)),
            false
        )]),
        false,
    )
    .create();
    let consent = consent(&mut server, false, 1);

    let output = home.run(&["photos", "memories", "list", "--json"]);
    let error = failure(&output);
    assert!(
        error.contains("cannot list memories: album 9 is unavailable"),
        "{error}"
    );
    assert!(output.stdout.is_empty());
    consent.assert();
}

fn library(server: &mut ServerGuard, trips_key: &Key, files: Vec<Value>) {
    server
        .mock("GET", "/collections/v2")
        .match_query(Matcher::Any)
        .with_body(json!({"collections": [collection(1, "Trips", trips_key)]}).to_string())
        .create();
    page(server, 1, 0, Value::Array(files), false).create();
}

#[test]
fn memory_list_samples_twenty_files_across_the_anniversary() {
    let mut server = Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    let key = Key::generate();
    let created = taken_on(years_before(today().succ_opt().unwrap(), 4));
    let files = (1..=60)
        .map(|id| photo(id, &key, created + id * 60_000_000, false))
        .collect();
    library(&mut server, &key, files);
    home.json(&["photos", "file", "list"]);

    let output = home.run(&["--offline", "photos", "memories", "list", "--json"]);
    assert!(failure(&output).contains("memories are incomplete"));
    let memories: Vec<Value> = serde_json::from_slice(&output.stdout).unwrap();
    let anniversary = memories
        .iter()
        .find(|memory| memory["type"] == "yearsAgo")
        .unwrap_or_else(|| panic!("{memories:?}"));
    assert_eq!(anniversary["files"].as_array().unwrap().len(), 20);
    let ids = file_ids(anniversary);
    assert_eq!(ids.len(), 20);
    assert!(ids.iter().any(|&id| id <= 10), "{ids:?}");
    assert!(ids.iter().any(|&id| id > 50), "{ids:?}");
}

#[test]
fn memories_need_no_machine_learning_data_for_screenshots() {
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
    let today = today();
    let four_years_ago = taken_on(years_before(today, 4));
    let eight_years_ago = taken_on(years_before(today, 8));
    let (mut indexed, _) = remote_file_with_key(
        1,
        &trips_key,
        &key,
        b"original",
        &json!({"title": "1.jpg", "fileType": 0, "creationTime": four_years_ago}),
        &json!({}),
    );
    indexed.as_object_mut().unwrap().remove("magicMetadata");
    page(
        &mut server,
        1,
        0,
        json!([
            indexed,
            photo_with(
                2,
                "Screenshot_20221209-120000.png",
                &trips_key,
                four_years_ago + 1,
                false,
                &json!({})
            ),
            photo(3, &trips_key, four_years_ago + 60_000_000, false),
            photo(4, &trips_key, eight_years_ago, false),
            photo(5, &trips_key, eight_years_ago + 60_000_000, false),
            photo(6, &trips_key, eight_years_ago + 120_000_000, false),
        ]),
        false,
    )
    .create();
    let consent = consent(&mut server, true, 2);
    people_without_records(&mut server);
    let synced = statuses(
        &mut server,
        0,
        &[status(1, 1, false), status(2, 2, false)],
        1,
    );
    let downloaded = fetch(
        &mut server,
        &[1, 2],
        json!({"data": [sealed(1, &key, &matching_nothing())], "errFileIDs": [2]}),
    );
    success(home.run(&["photos", "people", "list"]));
    let discover = failure(&home.run(&["photos", "discover", "list"]));
    assert!(
        discover
            .contains("machine learning data for some selected files could not be downloaded (1)"),
        "{discover}"
    );

    let output = home.run(&["--offline", "photos", "memories", "list", "--json"]);
    let listed_today = is_today(today);

    let errors = failure(&output);
    assert!(
        !errors.contains("machine learning data for some selected files"),
        "{errors}"
    );
    assert!(
        errors.contains("location data has not been downloaded"),
        "{errors}"
    );
    if listed_today {
        let memories: Value = serde_json::from_slice(&output.stdout).unwrap();
        let on_this_day = memories
            .as_array()
            .unwrap()
            .iter()
            .find(|memory| memory["type"] == "onThisDay")
            .unwrap_or_else(|| panic!("{memories}"));
        assert_eq!(file_ids(on_this_day), BTreeSet::from([1, 3, 4, 5, 6]));
    }
    consent.assert();
    synced.assert();
    downloaded.assert();
}

#[test]
fn an_unfinished_first_machine_learning_sync_stops_offline_memories() {
    let mut server = Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    let trips_key = Key::generate();
    library(
        &mut server,
        &trips_key,
        vec![library_file(1, &trips_key, &Key::generate())],
    );
    let consent = consent(&mut server, true, 2);
    people_without_records(&mut server);
    let listing = server
        .mock("POST", "/files/data/status-diff")
        .with_status(400)
        .expect(1)
        .create();
    success(home.run(&["photos", "people", "list"]));
    failure(&home.run(&["photos", "discover", "list"]));
    assert!(ml_directory(&home).join("ml.db").exists());

    let output = home.run(&["--offline", "photos", "memories", "list", "--json"]);
    let error = failure(&output);
    assert!(
        error.contains("no local machine learning data; run the command online first"),
        "{error}"
    );
    assert!(output.stdout.is_empty());
    consent.assert();
    listing.assert();
}

#[test]
fn machine_learning_data_without_people_stops_offline_memories() {
    let mut server = Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    let trips_key = Key::generate();
    let key = Key::generate();
    library(
        &mut server,
        &trips_key,
        vec![library_file(1, &trips_key, &key)],
    );
    let consent = consent(&mut server, true, 1);
    let synced = statuses(&mut server, 0, &[status(1, 1, false)], 1);
    let downloaded = fetch(
        &mut server,
        &[1],
        json!({"data": [sealed(1, &key, &matching_nothing())], "pendingIndexFileIDs": null, "errFileIDs": null}),
    );
    success(home.run(&["photos", "discover", "list"]));

    let output = home.run(&["--offline", "photos", "memories", "list", "--json"]);
    let error = failure(&output);
    assert!(
        error.contains("no local people data; run the command online first"),
        "{error}"
    );
    assert!(output.stdout.is_empty());
    consent.assert();
    synced.assert();
    downloaded.assert();
}
