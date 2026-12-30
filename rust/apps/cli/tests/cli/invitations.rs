use ente_core::crypto::{SecretKey, sealed};
use mockito::Matcher;

use super::*;

#[test]
fn invitations_require_network_and_explicit_confirmation_before_login() {
    let home = TestHome::new();
    for (args, expected) in [
        (vec!["list", "--offline"], "require network access"),
        (vec!["approve", "42", "--no-input"], "Supply --yes"),
        (vec!["reject", "42"], "Supply --yes"),
        (
            vec!["reject", "42", "--auto-accept-future"],
            "unexpected argument",
        ),
        (vec!["approve", "42", "43"], "unexpected argument"),
        (vec!["approve", "0"], "invalid value"),
    ] {
        let mut command = vec!["photos", "album", "invitations"];
        command.extend(args);
        let error = failure(&home.run(&command));
        assert!(error.contains(expected), "{command:?}: {error}");
    }
    assert_eq!(fs::read_dir(home.dir.path()).unwrap().count(), 0);
}

#[test]
fn invitations_refresh_even_when_no_albums_change() {
    let mut server = mockito::Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    let list = ["photos", "album", "invitations", "list"];
    let album = files::collection(7, "Existing", &Key::generate());
    let first = server
        .mock("GET", "/collections/v2")
        .match_query(Matcher::UrlEncoded("sinceTime".into(), "0".into()))
        .with_body(json!({"collections": [album], "pendingShares": []}).to_string())
        .create();
    assert_eq!(home.json(&list), json!([]));
    first.assert();

    let next = server
        .mock("GET", "/collections/v2")
        .match_query(Matcher::AllOf(vec![
            Matcher::UrlEncoded("sinceTime".into(), album["updationTime"].to_string()),
            Matcher::UrlEncoded("includePendingShares".into(), "true".into()),
        ]))
        .with_body(
            json!({
                "collections": [], "pendingShares": [invitation(9007199254740995, "New")]
            })
            .to_string(),
        )
        .create();
    assert_eq!(home.json(&list)[0]["albumId"], "9007199254740995");
    next.assert();
}

#[test]
fn invitations_skip_albums_already_in_the_library() {
    let mut server = mockito::Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    let mut active = invitation(42, "Accepted elsewhere");
    active["updationTime"] = json!(20);
    let snapshot = server
        .mock("GET", "/collections/v2")
        .match_query(Matcher::UrlEncoded("includePendingShares".into(), "true".into()))
        .with_body(json!({
            "collections": [
                active,
                {"id": 43, "owner": {"id": 2}, "type": "album", "updationTime": 20, "isDeleted": true}
            ],
            "pendingShares": [active, invitation(43, "Still pending")]
        }).to_string())
        .expect(3)
        .create();

    let pending = home.json(&["photos", "album", "invitations", "list"]);
    assert_eq!(pending.as_array().unwrap().len(), 1);
    assert_eq!(pending[0]["albumId"], "43");
    assert_eq!(
        home.json(&["photos", "album", "list", "--offline"])[0]["id"],
        "42"
    );

    for action in ["approve", "reject"] {
        let error = failure(&home.run(&["photos", "album", "invitations", action, "42", "--yes"]));
        assert!(
            error.contains("no pending invitation matches 42"),
            "{error}"
        );
    }
    snapshot.assert();
}

#[test]
fn unreadable_invitations_do_not_hide_other_invitations_or_albums() {
    let mut server = mockito::Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    let mut broken = invitation(41, "Broken");
    broken["encryptedKey"] = json!("broken");
    let snapshot = server
        .mock("GET", "/collections/v2")
        .match_query(Matcher::AllOf(vec![
            Matcher::UrlEncoded("includePendingShares".into(), "true".into()),
            Matcher::UrlEncoded("pq".into(), "true".into()),
        ]))
        .with_body(
            json!({
                "collections": [files::collection(7, "Existing", &Key::generate())],
                "pendingShares": [
                    null, broken, invitation(44, "Ambiguous"),
                    invitation(42, "New\nYear"), invitation(43, "Trip")
                ]
            })
            .to_string()
            .replace(r#""id":44"#, r#""id":45,"id":44"#),
        )
        .expect(5)
        .create();
    let list = ["photos", "album", "invitations", "list"];
    let output = home.run(&[&list[..], &["--all", "--json"]].concat());
    let error = failure(&output);
    assert!(
        error.contains("3 album invitations could not be read and remain pending"),
        "{error}"
    );
    let rows: Value = serde_json::from_slice(&output.stdout).unwrap();
    assert_eq!(rows.as_array().unwrap().len(), 2);
    assert_eq!(
        rows[0],
        json!({
            "albumId": "42", "albumName": "New\nYear", "inviterId": "3", "inviterEmail": "admin@example.org"
        })
    );
    let output = home.run(&[&list[..], &["--limit", "1"]].concat());
    let table = String::from_utf8(output.stdout).unwrap();
    assert!(
        table.contains("New\\nYear") && !table.contains("Trip"),
        "{table}"
    );
    let albums = home.json(&["photos", "album", "list", "--offline"]);
    assert_eq!(albums.as_array().unwrap().len(), 1);
    assert_eq!(albums[0]["name"], "Existing");
    let decisions = server
        .mock(
            "POST",
            Matcher::Regex("^/collections/share-requests/".into()),
        )
        .expect(0)
        .create();
    for (action, id) in [("approve", "41"), ("reject", "41"), ("approve", "44")] {
        let error = failure(&home.run(&["photos", "album", "invitations", action, id, "--yes"]));
        assert!(
            error.contains(&format!("no pending invitation matches {id}")),
            "{error}"
        );
    }
    decisions.assert();
    snapshot.assert();
}

#[test]
fn invitation_decisions_use_the_inviting_admin_and_detect_a_withdrawn_album() {
    let mut server = mockito::Server::new();
    let home = TestHome::new();
    home.seed(&server.url());
    let snapshot = server
        .mock("GET", "/collections/v2")
        .match_query(Matcher::UrlEncoded(
            "includePendingShares".into(),
            "true".into(),
        ))
        .with_body(
            json!({"collections": [], "pendingShares": [invitation(42, "Trip")]}).to_string(),
        )
        .expect(5)
        .create();
    let approve = server
        .mock("POST", "/collections/share-requests/accept")
        .match_body(Matcher::Json(json!({
            "inviterUserID": 3, "collectionIDs": [42], "autoAcceptFuture": true
        })))
        .expect(2)
        .create();
    let reject = server
        .mock("POST", "/collections/share-requests/decline")
        .match_body(Matcher::Json(
            json!({"inviterUserID": 3, "collectionIDs": [42]}),
        ))
        .expect(2)
        .create();
    let command = [
        "photos",
        "album",
        "invitations",
        "approve",
        "42",
        "--auto-accept-future",
    ];
    let preview = success(home.run(&[&command[..], &["--dry-run"]].concat()));
    let preview = String::from_utf8(preview.stdout).unwrap();
    assert!(
        preview.contains("admin@example.org") && preview.contains("future albums"),
        "{preview}"
    );
    let rejected = home.json(&["photos", "album", "invitations", "reject", "42", "--yes"]);
    assert_eq!(
        rejected,
        json!({
            "dryRun": false, "action": "reject", "albumId": "42", "inviterId": "3", "autoAcceptFuture": false
        })
    );
    let sent = success(home.run(&["photos", "album", "invitations", "reject", "42", "--yes"]));
    assert!(String::from_utf8_lossy(&sent.stdout).contains("Sent a rejection for"));
    let refresh = server
        .mock("GET", "/collections/v2")
        .match_query(Matcher::Exact("sinceTime=0&pq=true".into()))
        .with_body(json!({"collections": []}).to_string())
        .expect(1)
        .create();
    let approve_args = [&command[..], &["--yes"]].concat();
    let error = failure(&home.run(&approve_args));
    assert!(error.contains("unavailable after approval"), "{error}");
    refresh.assert();
    refresh.remove();

    let album = files::collection(42, "Trip", &Key::generate());
    let joined = server
        .mock("GET", "/collections/v2")
        .match_query(Matcher::Exact("sinceTime=0&pq=true".into()))
        .with_body(json!({"collections": [album]}).to_string())
        .create();
    let sent = success(home.run(&approve_args));
    assert_eq!(
        String::from_utf8(sent.stdout).unwrap().trim(),
        r#"Sent a request to approve the invitation to "Trip" from admin@example.org and automatically accept future albums from this inviter."#
    );
    snapshot.assert();
    approve.assert();
    reject.assert();
    joined.assert();
}

fn invitation(id: i64, name: &str) -> Value {
    let secret = SecretKey::try_from_slice(&[0; 32]).unwrap();
    let sealed = sealed::seal(Key::generate().as_bytes(), &secret.public_key()).unwrap();
    json!({
        "id": id, "name": name, "type": "album",
        "owner": {"id": 2, "email": "owner@example.org"},
        "invitedBy": {"id": 3, "email": "admin@example.org"},
        "encryptedKey": b64::encode(&sealed)
    })
}
