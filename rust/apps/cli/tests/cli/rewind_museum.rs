use std::collections::BTreeSet;

use chrono::NaiveDate;
use futures_util::StreamExt;
use reqwest::Method;

use super::{
    people::{api, create_people_key, save_person, set_consent},
    *,
};
use crate::discover::{encrypted_ml_data, ml_directory};

const ME: usize = 0;
const ADA: usize = 1;
const GRACE: usize = 2;
const ALAN: usize = 3;

fn micros(year: i32, month: u32, day: u32, minute: u32) -> i64 {
    NaiveDate::from_ymd_opt(year, month, day)
        .unwrap()
        .and_hms_opt(10, minute, 0)
        .unwrap()
        .and_utc()
        .timestamp_micros()
}

pub(super) fn face_id(file_id: i64, person: usize) -> String {
    format!("{file_id}_{person}")
}

pub(super) async fn save_ml(
    origin: &str,
    owner: &AuthenticatedAccount,
    file_id: i64,
    key: &Key,
    position: usize,
    people: &[usize],
) {
    let faces: Vec<Value> = people
        .iter()
        .map(|&person| {
            let x = 0.05 + 0.22 * person as f64;
            json!({
                "faceID": face_id(file_id, person),
                "embedding": vec![0.1; 192],
                "score": 0.9,
                "blur": 120.0,
                "detection": {
                    "box": {"x": x, "y": 0.2, "width": 0.2, "height": 0.3},
                    "landmarks": [
                        {"x": x + 0.05, "y": 0.3},
                        {"x": x + 0.15, "y": 0.3},
                        {"x": x + 0.1, "y": 0.35},
                        {"x": x + 0.06, "y": 0.42},
                        {"x": x + 0.14, "y": 0.42},
                    ],
                },
            })
        })
        .collect();
    let mut clip = vec![0.0f32; 512];
    clip[position] = 1.0;
    let data = json!({
        "face": {"version": 1, "client": "ente-cli-rewind-test", "width": 4000, "height": 3000, "faces": faces},
        "clip": {"version": 1, "client": "ente-cli-rewind-test", "embedding": clip},
    });
    let mut body = encrypted_ml_data(key, &data);
    body["fileID"] = json!(file_id);
    body["type"] = json!("mldata");
    api(Method::PUT, origin, owner, "/files/data")
        .json(&body)
        .send()
        .await
        .unwrap()
        .error_for_status()
        .unwrap();
}

fn file_ids(chapter: &Value) -> BTreeSet<i64> {
    chapter["fileIds"]
        .as_array()
        .unwrap()
        .iter()
        .map(|id| id.as_str().unwrap().parse().unwrap())
        .collect()
}

fn every_file_id(report: &Value) -> BTreeSet<i64> {
    let mut ids = BTreeSet::new();
    let mut pending = vec![&report["chapters"]];
    while let Some(value) = pending.pop() {
        match value {
            Value::Object(fields) => {
                for (name, field) in fields {
                    if name.ends_with("FileIds") || name == "fileIds" {
                        ids.extend(file_ids(&json!({"fileIds": field})));
                    } else {
                        pending.push(field);
                    }
                }
            }
            Value::Array(items) => pending.extend(items),
            _ => {}
        }
    }
    ids
}

#[test]
fn rewind_reports_a_year_against_museum() -> TestResult {
    Museum::run_async(|origin| async move {
        let email = format!("rewind-{}@example.org", Uuid::new_v4());
        let owner = create_account(&origin, &email).await;
        let home = TestHome::new();
        login(&home, "photos", &email, &["--host", &origin]);
        set_consent(&origin, &owner, true).await;

        let (trips, trips_key) = create_album(&origin, &owner, "Trips", "album").await;
        let (favorites, favorites_key) =
            create_album(&origin, &owner, "Favorites", "favorites").await;
        let (hidden, hidden_key) = create_album(&origin, &owner, "Hidden", "album").await;
        set_album_metadata(
            &origin,
            &owner,
            hidden,
            &hidden_key,
            "magic-metadata",
            json!({"visibility": 2}),
        )
        .await;

        let mut uploads = Vec::new();
        for minute in 0..10 {
            uploads.push((
                trips,
                &trips_key,
                micros(2025, 6, 14, minute),
                vec![ME, ADA, GRACE, ALAN],
            ));
        }
        for month in 2..=4 {
            uploads.push((
                favorites,
                &favorites_key,
                micros(2025, month, 1, 0),
                vec![ME, GRACE],
            ));
        }
        uploads.push((hidden, &hidden_key, micros(2025, 6, 14, 30), vec![ADA]));
        uploads.push((trips, &trips_key, micros(2024, 12, 31, 0), vec![ADA]));
        let mut files = Vec::new();
        for (position, (album, collection_key, created, people)) in uploads.into_iter().enumerate()
        {
            let metadata =
                json!({"title": format!("{position}.jpg"), "fileType": 0, "creationTime": created});
            let (id, key) = upload_fixture(
                &origin,
                &owner,
                album,
                collection_key,
                &[position as u8; 64],
                metadata,
            )
            .await;
            save_ml(&origin, &owner, id, &key, position, &people).await;
            files.push((id, people));
        }
        let group: Vec<i64> = files[..10].iter().map(|(id, _)| *id).collect();
        let favorites: BTreeSet<i64> = files[10..13].iter().map(|(id, _)| *id).collect();
        let hidden_photo = files[13].0;
        let last_year = files[14].0;
        let faces_of = |person: usize| -> Vec<String> {
            files
                .iter()
                .filter(|(_, people)| people.contains(&person))
                .map(|(id, _)| face_id(*id, person))
                .collect()
        };

        let people_key = create_people_key(&origin, &owner).await;
        let mut person_ids = Vec::new();
        for (name, person, extra) in [
            ("Me", ME, json!({"email": email.to_uppercase()})),
            ("Ada", ADA, json!({})),
            (
                "Grace",
                GRACE,
                json!({"rejectedFaceIDs": faces_of(GRACE)[10..]}),
            ),
            ("Alan", ALAN, json!({"hideFromMemories": false})),
        ] {
            let mut data = json!({
                "name": name,
                "assigned": [{"id": format!("cluster-{person}"), "faces": faces_of(person)}],
            });
            data.as_object_mut()
                .unwrap()
                .extend(extra.as_object().unwrap().clone());
            person_ids.push(save_person(&origin, &owner, &people_key, None, &data).await);
        }

        let report = home.json(&["photos", "rewind", "--year", "2025"]);
        assert!(ml_directory(&home).exists());
        assert_eq!(report["year"], 2025);
        assert_eq!(report["mlCoveragePercent"], 100);
        let chapters = &report["chapters"];
        assert_eq!(chapters["totals"]["files"], 14);
        assert_eq!(chapters["busiestDay"]["date"], "2025-06-14");
        assert_eq!(chapters["busiestDay"]["fileCount"], 10);
        assert!(file_ids(&chapters["busiestDay"]).is_subset(&group.iter().copied().collect()));
        assert_eq!(chapters["favorites"]["fileCount"], 3);
        assert_eq!(file_ids(&chapters["favorites"]), favorites);
        assert_eq!(file_ids(&chapters["finale"]), favorites);
        assert!(file_ids(&chapters["scrapbook"]).len() >= 6);
        for missing in [
            "color",
            "places",
            "spots",
            "weeklyHabit",
            "tour",
            "newFaces",
        ] {
            assert!(chapters[missing].is_null(), "{missing}: {report}");
        }
        let racers = chapters["peopleRace"]["people"].as_array().unwrap();
        let mut named: Vec<(&str, &str)> = racers
            .iter()
            .map(|racer| {
                assert_eq!(racer["fileCount"], 10, "{racer}");
                assert_eq!(
                    racer["monthlyCounts"],
                    json!([0, 0, 0, 0, 0, 10, 10, 10, 10, 10, 10, 10])
                );
                assert!(!racer["faceIds"].as_array().unwrap().is_empty());
                (
                    racer["name"].as_str().unwrap(),
                    racer["personId"].as_str().unwrap(),
                )
            })
            .collect();
        named.sort_unstable();
        assert_eq!(
            named,
            [
                ("Ada", person_ids[ADA].as_str()),
                ("Alan", person_ids[ALAN].as_str()),
                ("Grace", person_ids[GRACE].as_str()),
            ]
        );
        let shown = every_file_id(&report);
        assert!(!shown.contains(&hidden_photo), "{report}");
        assert!(!shown.contains(&last_year), "{report}");

        assert_eq!(
            home.json(&["--offline", "photos", "rewind", "--year", "2025"]),
            report
        );
        let text =
            String::from_utf8(success(home.run(&["photos", "rewind", "--year", "2025"])).stdout)
                .unwrap();
        let field = |name: &str| {
            text.lines()
                .find_map(|line| line.strip_prefix(name))
                .map(str::trim)
                .unwrap_or_else(|| panic!("{name} missing: {text}"))
        };
        assert_eq!(field("Year"), "2025");
        assert!(field("Files").starts_with("14"));
        assert_eq!(field("Busiest day"), "2025-06-14 (10 files)");
        assert_eq!(field("Favorites"), "3 files");
        assert!(field("People race").contains("Ada (10)"));
        assert_eq!(field("ML coverage"), "100%");
        let empty = success(home.run(&["photos", "rewind", "--year", "2023"]));
        assert_eq!(
            String::from_utf8(empty.stdout).unwrap(),
            "Nothing to show for 2023.\n"
        );
        assert!(failure(&home.run(&["photos", "rewind", "--year", "9999"])).contains("1..=9998"));

        api(Method::POST, &origin, &owner, "/user-entity/entity")
            .json(&json!({
                "type": "cgroup",
                "encryptedData": b64::encode(&[7u8; 64]),
                "header": b64::encode(&[9u8; 24]),
            }))
            .send()
            .await
            .unwrap()
            .error_for_status()
            .unwrap();
        let stale_people = home.run(&["photos", "rewind", "--year", "2025", "--json"]);
        assert!(failure(&stale_people).contains("cannot refresh people"));
        assert_eq!(
            serde_json::from_slice::<Value>(&stale_people.stdout).unwrap(),
            report
        );

        set_consent(&origin, &owner, false).await;
        let without_ml = home.json(&["photos", "rewind", "--year", "2025"]);
        assert!(without_ml["mlCoveragePercent"].is_null());
        assert!(without_ml["chapters"]["peopleRace"].is_null());
        assert_eq!(without_ml["chapters"]["totals"]["files"], 14);
        assert_eq!(without_ml["chapters"]["busiestDay"]["fileCount"], 10);
        assert!(!ml_directory(&home).exists());
        assert_eq!(
            home.json(&["--offline", "photos", "rewind", "--year", "2025"]),
            without_ml
        );

        let fresh = TestHome::new();
        login(&fresh, "photos", &email, &["--host", &origin]);
        fresh.json(&["photos", "file", "list"]);
        let unplaced = fresh.run(&["--offline", "photos", "rewind", "--year", "2025", "--json"]);
        let errors = failure(&unplaced);
        assert!(
            errors.contains("no local machine learning data"),
            "{errors}"
        );
        assert!(
            errors.contains("places and tour are left out: location data has not been downloaded"),
            "{errors}"
        );
        assert_eq!(
            serde_json::from_slice::<Value>(&unplaced.stdout).unwrap(),
            without_ml
        );
        Ok(())
    })
}

#[test]
fn rewind_names_only_people_first_photographed_that_year_as_new_faces() -> TestResult {
    Museum::run_async(|origin| async move {
        let email = format!("rewind-new-faces-{}@example.org", Uuid::new_v4());
        let owner = create_account(&origin, &email).await;
        let home = TestHome::new();
        login(&home, "photos", &email, &["--host", &origin]);
        set_consent(&origin, &owner, true).await;
        let (album, album_key) = create_album(&origin, &owner, "Year", "album").await;
        let (returning, newcomer) = (ADA, GRACE);
        let captures = (0..100)
            .map(|index| {
                (
                    micros(2025, 3, 1 + index % 10, index / 10),
                    vec![returning, newcomer],
                )
            })
            .chain([(micros(2024, 6, 1, 0), vec![returning])]);
        let files: Vec<(i64, Vec<usize>)> =
            futures_util::stream::iter(captures.into_iter().enumerate())
                .map(|(position, (created, people))| {
                    let (origin, owner, album_key) = (&origin, &owner, &album_key);
                    async move {
                        let metadata = json!({"title": format!("{position}.jpg"), "fileType": 0, "creationTime": created});
                        let (id, key) = upload_fixture(
                            origin,
                            owner,
                            album,
                            album_key,
                            &[position as u8; 64],
                            metadata,
                        )
                        .await;
                        save_ml(origin, owner, id, &key, position, &people).await;
                        (id, people)
                    }
                })
                .buffer_unordered(8)
                .collect()
                .await;
        let people_key = create_people_key(&origin, &owner).await;
        let mut newcomer_id = String::new();
        for (name, person) in [("Ada", returning), ("Grace", newcomer)] {
            let faces: Vec<String> = files
                .iter()
                .filter(|(_, people)| people.contains(&person))
                .map(|(id, _)| face_id(*id, person))
                .collect();
            let data = json!({
                "name": name,
                "assigned": [{"id": format!("cluster-{person}"), "faces": faces}],
            });
            let id = save_person(&origin, &owner, &people_key, None, &data).await;
            if person == newcomer {
                newcomer_id = id;
            }
        }

        let report = home.json(&["photos", "rewind", "--year", "2025"]);
        assert_eq!(report["mlCoveragePercent"], 100);
        let new_faces = &report["chapters"]["newFaces"];
        assert_eq!(new_faces["count"], 1, "{report}");
        let faces = new_faces["faces"].as_array().unwrap();
        assert_eq!(faces.len(), 1, "{report}");
        assert_eq!(faces[0]["name"], "Grace");
        assert_eq!(faces[0]["personId"], newcomer_id.as_str());
        assert!(!faces[0]["faceIds"].as_array().unwrap().is_empty());
        Ok(())
    })
}
