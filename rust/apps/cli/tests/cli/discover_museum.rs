use reqwest::Method;

use super::{
    people::{api, set_consent},
    *,
};
use crate::discover::{encrypted_clip, matching_nothing, matching_only};

pub(super) async fn save_clip(
    origin: &str,
    owner: &AuthenticatedAccount,
    file_id: i64,
    key: &Key,
    embedding: &[f32],
) {
    let mut body = encrypted_clip(key, embedding);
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

#[test]
fn discover_lists_and_filters_files_against_museum() -> TestResult {
    Museum::run_async(|origin| async move {
        let email = format!("discover-{}@example.org", Uuid::new_v4());
        let owner = create_account(&origin, &email).await;
        let home = TestHome::new();
        login(&home, "photos", &email, &["--host", &origin]);
        let (trips, trips_key) = create_album(&origin, &owner, "Trips", "album").await;
        let (phone, phone_key) = create_album(&origin, &owner, "Phone", "album").await;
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
        let mut files = Vec::new();
        for (album, collection_key, title, file_type) in [
            (trips, &trips_key, "Receipt.jpg", 0),
            (trips, &trips_key, "Beach.jpg", 0),
            (trips, &trips_key, "Recording.mp4", 1),
            (phone, &phone_key, "Screenshot.png", 0),
            (hidden, &hidden_key, "Passport.jpg", 0),
        ] {
            let metadata = json!({"title": title, "fileType": file_type, "creationTime": 1_700_000_000_000_000i64});
            files.push(
                upload_fixture(
                    &origin,
                    &owner,
                    album,
                    collection_key,
                    title.as_bytes(),
                    metadata,
                )
                .await,
            );
        }
        let [
            (receipt, receipt_key),
            (beach, beach_key),
            (recording, recording_key),
            (screenshot, screenshot_key),
            (passport, passport_key),
        ] = &files[..]
        else {
            unreachable!()
        };
        let ids = |args: &[&str]| {
            let mut command = vec!["photos", "file", "list", "--json"];
            command.extend(args);
            serde_json::from_slice::<Value>(&success(home.run(&command)).stdout)
                .unwrap()
                .as_array()
                .unwrap()
                .iter()
                .map(|file| file["id"].as_str().unwrap().parse::<i64>().unwrap())
                .collect::<Vec<_>>()
        };
        let view = |name: &str, file_count: usize| json!({"name": name, "fileCount": file_count});
        let consent_off = "machine learning is off for this account";
        let not_synced = "no local machine learning data; run the command online first";

        assert!(failure(&home.run(&["photos", "discover", "list"])).contains(consent_off));
        assert!(
            failure(&home.run(&["--offline", "photos", "discover", "list"])).contains(not_synced)
        );
        set_consent(&origin, &owner, true).await;
        save_clip(
            &origin,
            &owner,
            *receipt,
            receipt_key,
            &matching_only("Receipts"),
        )
        .await;
        save_clip(&origin, &owner, *beach, beach_key, &matching_nothing()).await;
        save_clip(
            &origin,
            &owner,
            *recording,
            recording_key,
            &matching_only("Screenshots"),
        )
        .await;
        save_clip(
            &origin,
            &owner,
            *screenshot,
            screenshot_key,
            &matching_only("Screenshots"),
        )
        .await;
        save_clip(
            &origin,
            &owner,
            *passport,
            passport_key,
            &matching_only("Identity"),
        )
        .await;

        assert_eq!(
            home.json(&["photos", "discover", "list"]),
            json!([
                view("Identity", 1),
                view("Screenshots", 1),
                view("Receipts", 1)
            ])
        );
        assert_eq!(
            home.json(&["photos", "discover", "list", "--album", "Trips"]),
            json!([view("Receipts", 1)])
        );
        assert_eq!(ids(&["--discover", "RECEIPTS"]), [*receipt]);
        assert_eq!(ids(&["--discover", "screenshots"]), [*screenshot]);
        assert_eq!(ids(&["--discover", "identity"]), [*passport]);
        assert!(ids(&["--album", "Trips", "--discover", "Screenshots"]).is_empty());
        assert_eq!(
            ids(&["--discover", "receipts", "--type", "video"]),
            Vec::<i64>::new()
        );
        let output = success(home.run(&["photos", "discover", "list"]));
        let rows = String::from_utf8(output.stdout)
            .unwrap()
            .lines()
            .map(|line| line.split_whitespace().collect::<Vec<_>>().join(" "))
            .collect::<Vec<_>>();
        assert_eq!(
            rows,
            [
                "CATEGORY FILES",
                "Identity 1",
                "Screenshots 1",
                "Receipts 1"
            ]
        );

        let account = fs::read_dir(home.dir.path().join("accounts"))
            .unwrap()
            .map(|entry| entry.unwrap().path())
            .find(|path| path.is_dir())
            .unwrap();
        let directory = account.join("ml");
        let mut checked = 0;
        for entry in fs::read_dir(&directory).unwrap() {
            let path = entry.unwrap().path();
            if path.is_file() {
                let bytes = fs::read(&path).unwrap();
                assert!(!bytes.starts_with(b"SQLite format 3"), "{path:?}");
                assert!(
                    !bytes.windows(12).any(|window| window == b"CREATE TABLE"),
                    "{path:?}"
                );
                checked += 1;
            }
        }
        assert!(checked > 0);

        let offline = |args: &[&str]| {
            let mut command = vec!["--offline", "photos"];
            command.extend(args);
            home.json(&command)
        };
        assert_eq!(
            offline(&["file", "list", "--discover", "receipts"])
                .as_array()
                .unwrap()
                .len(),
            1
        );
        assert_eq!(
            offline(&["discover", "list"]),
            json!([
                view("Identity", 1),
                view("Screenshots", 1),
                view("Receipts", 1)
            ])
        );

        save_clip(
            &origin,
            &owner,
            *beach,
            beach_key,
            &matching_only("Receipts"),
        )
        .await;
        assert_eq!(
            home.json(&["photos", "discover", "list"]),
            json!([
                view("Receipts", 2),
                view("Identity", 1),
                view("Screenshots", 1)
            ])
        );
        assert_eq!(ids(&["--discover", "Receipts"]), {
            let mut expected = vec![*receipt, *beach];
            expected.sort_unstable();
            expected
        });

        set_consent(&origin, &owner, false).await;
        assert!(failure(&home.run(&["photos", "discover", "list"])).contains(consent_off));
        assert!(!directory.exists());
        assert!(
            failure(&home.run(&[
                "--offline",
                "photos",
                "file",
                "list",
                "--discover",
                "receipts"
            ]))
            .contains(not_synced)
        );
        Ok(())
    })
}
