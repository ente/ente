use std::collections::BTreeSet;

use chrono::Days;

use super::{
    people::{create_people_key, save_person, set_consent},
    rewind::{face_id, save_ml},
    *,
};
use crate::{
    discover::ml_directory,
    memories::{file_ids, is_today, taken_on, today, years_before},
};

const ME: usize = 0;
const ADA: usize = 1;
const GRACE: usize = 2;

fn titled<'a>(memories: &'a Value, title: &str) -> &'a Value {
    memories
        .as_array()
        .unwrap()
        .iter()
        .find(|memory| memory["title"] == title)
        .unwrap_or_else(|| panic!("{title} missing: {memories}"))
}

fn titles(memories: &Value) -> Vec<&str> {
    memories
        .as_array()
        .unwrap()
        .iter()
        .map(|memory| memory["title"].as_str().unwrap())
        .collect()
}

#[test]
fn memory_list_tells_birthdays_and_spotlights_against_museum() -> TestResult {
    Museum::run_async(|origin| async move {
        let email = format!("memories-{}@example.org", Uuid::new_v4());
        let owner = create_account(&origin, &email).await;
        let home = TestHome::new();
        login(&home, "photos", &email, &["--host", &origin]);
        set_consent(&origin, &owner, true).await;
        let (album, album_key) = create_album(&origin, &owner, "Family", "album").await;
        let today = today();
        let mut files: Vec<(i64, usize)> = Vec::new();
        for (position, person) in [ME, ADA, GRACE]
            .into_iter()
            .flat_map(|person| [person; 6])
            .enumerate()
        {
            let taken = today - Days::new(400 + 20 * position as u64);
            let metadata = json!({"title": format!("{position}.jpg"), "fileType": 0, "creationTime": taken_on(taken)});
            let (id, key) = upload_fixture(
                &origin,
                &owner,
                album,
                &album_key,
                &[position as u8; 64],
                metadata,
            )
            .await;
            let scene = if position == 1 { 0 } else { position };
            save_ml(&origin, &owner, id, &key, scene, &[person]).await;
            files.push((id, person));
        }
        let mut four_years_ago = BTreeSet::new();
        let mut eight_years_ago = BTreeSet::new();
        for (position, years) in (files.len()..).zip([4, 4, 8, 8, 8]) {
            let taken = years_before(today, years);
            let metadata = json!({"title": format!("{position}.jpg"), "fileType": 0, "creationTime": taken_on(taken)});
            let (id, key) = upload_fixture(
                &origin,
                &owner,
                album,
                &album_key,
                &[position as u8; 64],
                metadata,
            )
            .await;
            save_ml(&origin, &owner, id, &key, position, &[]).await;
            if years == 4 {
                four_years_ago.insert(id);
            } else {
                eight_years_ago.insert(id);
            }
        }
        let files_of = |person: usize| -> BTreeSet<i64> {
            files
                .iter()
                .filter(|(_, owner)| *owner == person)
                .map(|(id, _)| *id)
                .collect()
        };
        let people_key = create_people_key(&origin, &owner).await;
        let birth_date = |years| years_before(today, years).format("%Y-%m-%d").to_string();
        for (name, person, extra) in [
            ("Me", ME, json!({"email": email.to_uppercase()})),
            ("Ada", ADA, json!({"birthDate": birth_date(28)})),
            (
                "Grace",
                GRACE,
                json!({"birthDate": birth_date(32), "hideFromMemories": true}),
            ),
        ] {
            let faces: Vec<String> = files_of(person)
                .into_iter()
                .map(|id| face_id(id, person))
                .collect();
            let mut data = json!({
                "name": name,
                "assigned": [{"id": format!("cluster-{person}"), "faces": faces}],
            });
            data.as_object_mut()
                .unwrap()
                .extend(extra.as_object().unwrap().clone());
            save_person(&origin, &owner, &people_key, None, &data).await;
        }

        let memories = home.json(&["photos", "memories", "list"]);
        let listed_today = is_today(today);
        assert!(ml_directory(&home).exists());
        assert!(
            !titles(&memories)
                .iter()
                .any(|title| title.contains("Grace")),
            "{memories}"
        );
        if listed_today {
            let birthday = titled(&memories, "Ada is 28!");
            assert_eq!(birthday["type"], "people");
            assert_eq!(file_ids(birthday), files_of(ADA));
            let spotlight = titled(&memories, "Spotlight on yourself");
            assert_eq!(spotlight["type"], "people");
            let selected = file_ids(spotlight);
            assert_eq!(selected.len(), 5);
            assert!(selected.is_subset(&files_of(ME)));
            assert_ne!(
                selected.contains(&files[0].0),
                selected.contains(&files[1].0)
            );
            let day = file_ids(titled(&memories, "On this day"));
            assert_eq!(day, &four_years_ago | &eight_years_ago);
        }
        let offline = home.json(&["--offline", "photos", "memories", "list"]);
        if is_today(today) {
            assert_eq!(offline, memories);
        }
        let text =
            String::from_utf8(success(home.run(&["photos", "memories", "list"])).stdout).unwrap();
        if is_today(today) {
            assert!(text.contains("Ada is 28! (6 files)\nID"), "{text}");
        }

        let index = ml_directory(&home).join("ml.vecdb.clip");
        fs::remove_file(&index).unwrap();
        std::os::unix::fs::symlink(home.dir.path().join("missing").join("index"), &index).unwrap();
        let unindexed = home.run(&["--offline", "photos", "memories", "list", "--json"]);
        let errors = failure(&unindexed);
        for expected in [
            "cannot build the machine learning index",
            "memories of people and themes are left out",
            "memories are incomplete",
        ] {
            assert!(errors.contains(expected), "{errors}");
        }
        assert!(!ml_directory(&home).join("damaged").exists());
        let unindexed: Value = serde_json::from_slice(&unindexed.stdout).unwrap();

        set_consent(&origin, &owner, false).await;
        let without_ml = home.json(&["photos", "memories", "list"]);
        assert!(!ml_directory(&home).exists());
        assert!(
            without_ml
                .as_array()
                .unwrap()
                .iter()
                .all(|memory| memory["type"] != "people"),
            "{without_ml}"
        );
        if is_today(today) {
            let surviving = titled(&without_ml, "On this day");
            assert_eq!(surviving["type"], "onThisDay");
            let day = file_ids(surviving);
            assert_eq!(day.len(), 2);
            assert_eq!(day.intersection(&four_years_ago).count(), 1);
            assert_eq!(day.intersection(&eight_years_ago).count(), 1);
            assert_eq!(unindexed, without_ml);
        }
        Ok(())
    })
}
