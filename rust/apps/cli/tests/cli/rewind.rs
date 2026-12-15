use mockito::{Matcher, Server};

use super::{
    discover::{consent, library_file, status, statuses},
    files::{collection, page},
    similar::people_without_records,
    *,
};

#[test]
fn an_unreadable_album_stops_rewind_before_any_report() {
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
        json!([library_file(1, &trips_key, &Key::generate())]),
        false,
    )
    .create();
    consent(&mut server, true, 1);
    people_without_records(&mut server);
    statuses(&mut server, 0, &[status(1, 1, false)], 1);

    let output = home.run(&["photos", "rewind", "--year", "2025", "--json"]);
    let error = failure(&output);
    assert!(
        error.contains("cannot compute Rewind: album 9 is unavailable"),
        "{error}"
    );
    assert!(output.stdout.is_empty());
}
