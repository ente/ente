use super::*;

#[test]
fn album_invitations_list_approve_and_reject_against_museum() -> TestResult {
    Museum::run(|museum| {
        tokio::runtime::Runtime::new()?.block_on(async {
            let origin = museum.endpoint();
            let owner_email = format!("owner-{}@example.org", Uuid::new_v4());
            let email = format!("recipient-{}@example.org", Uuid::new_v4());
            let owner = create_account(origin, &owner_email).await;
            let recipient = create_account(origin, &email).await;
            museum.execute_sql(&format!(
                "INSERT INTO remote_store (user_id, key_name, key_value) VALUES ({}, 'internalUser', 'true')",
                recipient.user_id
            ))?;
            let invite = async |name: &str| -> TestResult<String> {
                let (id, key) = create_album(origin, &owner, name, "album").await;
                share_album(origin, &owner, &recipient, &email, id, &key).await?;
                Ok(id.to_string())
            };
            let home = TestHome::new();
            login(&home, "photos", &email, &["--host", origin, "--no-input"]);
            let list = ["photos", "album", "invitations", "list"];
            let trip = invite("Trip").await?;
            let work = invite("Work").await?;
            let pending = home.json(&list);
            let invitations = pending.as_array().unwrap();
            assert_eq!(invitations.len(), 2);
            for (id, name) in [(&trip, "Trip"), (&work, "Work")] {
                assert!(invitations.contains(&json!({
                    "albumId": id, "albumName": name,
                    "inviterId": owner.user_id.to_string(), "inviterEmail": owner_email
                })));
            }
            assert_eq!(home.json(&["photos", "album", "list"]), json!([]));
            let destination = tempfile::tempdir()?;
            let export = ["photos", "export", destination.path().to_str().unwrap()];
            home.json(&export);
            assert!(!destination.path().join("Trip").exists());

            let preview = home.json(&[
                "photos", "album", "invitations", "approve", &trip, "--dry-run", "--no-input",
            ]);
            assert_eq!(preview["dryRun"], true);
            assert_eq!(home.json(&list).as_array().unwrap().len(), 2);
            let approved = home.json(&[
                "photos", "album", "invitations", "approve", &trip, "--yes", "--no-input",
            ]);
            assert_eq!(approved, json!({
                "dryRun": false, "action": "approve", "albumId": trip,
                "inviterId": owner.user_id.to_string(), "autoAcceptFuture": false
            }));
            let albums = home.json(&["photos", "album", "list", "--offline"]);
            assert_eq!(albums.as_array().unwrap().len(), 1);
            assert_eq!(albums[0]["id"], trip);
            let pending = home.json(&list);
            assert_eq!(pending.as_array().unwrap().len(), 1);
            assert_eq!(pending[0]["albumId"], work);

            let rejected = home.json(&[
                "photos", "album", "invitations", "reject", &work, "--yes", "--no-input",
            ]);
            assert_eq!(rejected["action"], "reject");
            assert_eq!(home.json(&list), json!([]));
            assert_eq!(home.json(&["photos", "album", "list"]), albums);
            home.json(&export);
            assert!(destination.path().join("Trip/metadata.json").is_file());
            assert!(!destination.path().join("Work").exists());
            let error = failure(&home.run(&[
                "photos", "album", "invitations", "approve", &work, "--yes",
            ]));
            assert!(error.contains("no pending invitation matches"), "{error}");

            let family = invite("Family").await?;
            assert_eq!(home.json(&list)[0]["albumId"], family);
            let approved = home.json(&[
                "photos", "album", "invitations", "approve", &family, "--auto-accept-future", "--yes",
            ]);
            assert_eq!(approved["autoAcceptFuture"], true);
            let next = invite("Next").await?;
            assert_eq!(home.json(&list), json!([]));
            assert_eq!(home.json(&["photos", "album", "view", &next])["name"], "Next");
            Ok(())
        })
    })
}
