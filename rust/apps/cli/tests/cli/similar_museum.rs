use super::{
    discover::save_clip,
    people::{create_people_key, save_person, set_consent},
    *,
};

fn tilted(base: usize, toward: usize, distance: f32) -> Vec<f32> {
    let mut vector = vec![0.0; 512];
    vector[base] = 1.0 - distance;
    vector[toward] = (1.0 - vector[base] * vector[base]).sqrt();
    vector
}

#[test]
fn similar_list_groups_photos_against_museum() -> TestResult {
    Museum::run_async(|origin| async move {
        let email = format!("similar-{}@example.org", Uuid::new_v4());
        let owner = create_account(&origin, &email).await;
        let home = TestHome::new();
        login(&home, "photos", &email, &["--host", &origin]);
        let consent_off = "machine learning is off for this account; turn it on in the Ente Photos app under Settings > Machine learning to find similar photos";
        assert!(failure(&home.run(&["photos", "similar", "list"])).contains(consent_off));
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
        let mut files = Vec::new();
        for (album, collection_key, title, file_type, hour, bytes, embedding) in [
            (trips, &trips_key, "Copy.jpg", 0, 4, 300, tilted(0, 1, 0.0)),
            (
                favorites,
                &favorites_key,
                "Favorite copy.jpg",
                0,
                5,
                100,
                tilted(0, 1, 0.0003),
            ),
            (
                hidden,
                &hidden_key,
                "Hidden copy.jpg",
                0,
                6,
                100,
                tilted(0, 2, 0.0002),
            ),
            (
                trips,
                &trips_key,
                "Clip.mp4",
                1,
                7,
                100,
                tilted(10, 11, 0.0),
            ),
            (
                trips,
                &trips_key,
                "Frame.jpg",
                0,
                8,
                100,
                tilted(10, 11, 0.0004),
            ),
            (
                trips,
                &trips_key,
                "Ada 1.jpg",
                0,
                1,
                400,
                tilted(20, 21, 0.0),
            ),
            (
                trips,
                &trips_key,
                "Ada 2.jpg",
                0,
                2,
                200,
                tilted(20, 21, 0.03),
            ),
            (
                trips,
                &trips_key,
                "Stranger.jpg",
                0,
                3,
                100,
                tilted(20, 22, 0.01),
            ),
            (
                trips,
                &trips_key,
                "Back 1.jpg",
                0,
                9,
                50,
                tilted(30, 31, 0.0),
            ),
            (
                trips,
                &trips_key,
                "Back 2.jpg",
                0,
                10,
                50,
                tilted(30, 31, 0.01),
            ),
        ] {
            let created = 1_700_000_000_000_000i64 + hour * 3_600_000_000;
            let metadata = json!({"title": title, "fileType": file_type, "creationTime": created});
            let (id, key) = upload_fixture(
                &origin,
                &owner,
                album,
                collection_key,
                &vec![b'x'; bytes],
                metadata,
            )
            .await;
            save_clip(&origin, &owner, id, &key, &embedding).await;
            files.push(id);
        }
        let [
            copy,
            favorite_copy,
            _,
            _,
            _,
            ada_1,
            ada_2,
            _,
            back_1,
            back_2,
        ] = files[..]
        else {
            unreachable!()
        };
        let people_key = create_people_key(&origin, &owner).await;
        save_person(
            &origin,
            &owner,
            &people_key,
            None,
            &json!({
                "name": "Ada",
                "assigned": [{"id": "cluster-ada", "faces": [format!("{ada_1}_0"), format!("{ada_2}_0")]}],
                "manuallyAssigned": [back_2],
            }),
        )
        .await;

        let groups = |args: &[&str]| {
            let mut command = vec!["photos", "similar", "list"];
            command.extend(args);
            home.json(&command)
        };
        let members = |groups: &Value| {
            groups
                .as_array()
                .unwrap()
                .iter()
                .map(|group| {
                    let ids = group["files"]
                        .as_array()
                        .unwrap()
                        .iter()
                        .map(|file| file["id"].as_str().unwrap().parse::<i64>().unwrap())
                        .collect::<Vec<_>>();
                    (group["tier"].as_str().unwrap().to_owned(), ids)
                })
                .collect::<Vec<_>>()
        };
        let ada = ("related".to_owned(), vec![ada_1, ada_2]);
        let copies = ("close".to_owned(), vec![favorite_copy, copy]);
        let backs = ("similar".to_owned(), vec![back_1, back_2]);
        let by_size = vec![ada.clone(), copies.clone(), backs.clone()];

        let listed = groups(&[]);
        assert_eq!(members(&listed), by_size);
        let related = &listed[0];
        let distance = related["distance"].as_f64().unwrap();
        assert!((0.029..0.031).contains(&distance), "{related}");
        assert_eq!(
            related["sizeBytes"],
            related["files"][0]["sizeBytes"].as_u64().unwrap()
                + related["files"][1]["sizeBytes"].as_u64().unwrap()
        );
        assert_eq!(
            listed[1]["files"][0],
            json!({
                "id": favorite_copy.to_string(),
                "name": "Favorite copy.jpg",
                "createdAt": "2023-11-15T03:13:20.000000Z",
                "dateTime": null,
                "sizeBytes": listed[1]["files"][0]["sizeBytes"],
                "favorite": true,
            })
        );
        assert_eq!(listed[1]["files"][1]["favorite"], false);
        assert_eq!(members(&groups(&["--exact"])), by_size);
        assert_eq!(
            members(&groups(&["--sort", "date"])),
            [backs.clone(), copies.clone(), ada.clone()]
        );
        assert_eq!(
            members(&groups(&["--sort", "count"])),
            [copies.clone(), backs.clone(), ada.clone()]
        );
        assert_eq!(
            members(&groups(&["--threshold", "0.02"])),
            [copies.clone(), backs.clone()]
        );
        assert_eq!(
            members(&groups(&["--album", "Trips"])),
            [ada.clone(), backs.clone()]
        );
        assert_eq!(groups(&["--album", "Hidden"]), json!([]));
        assert_eq!(
            home.json(&["--offline", "photos", "similar", "list"]),
            listed
        );

        let output = success(home.run(&["photos", "similar", "list", "--limit", "1"]));
        let text = String::from_utf8(output.stdout).unwrap();
        let lines: Vec<&str> = text.lines().collect();
        assert!(
            lines[0].starts_with("Group 1: 2 photos, related (distance 0.0"),
            "{text}"
        );
        assert!(lines[1].starts_with("ID"), "{text}");
        assert_eq!(lines.len(), 4, "{text}");
        assert!(String::from_utf8_lossy(&output.stderr).contains("Showing first 1 results"));

        set_consent(&origin, &owner, false).await;
        assert!(failure(&home.run(&["photos", "similar", "list"])).contains(consent_off));
        assert!(
            failure(&home.run(&["--offline", "photos", "similar", "list"]))
                .contains("no local people data; run the command online first")
        );
        Ok(())
    })
}
