use super::*;

fn waiting_requests(museum: &Museum, from: &Person, to: &Person) -> String {
    sql(
        museum,
        &format!(
            "SELECT count(*) FROM space_friend_requests \
             WHERE requester_space_id = '{}' AND target_space_id = '{}'",
            from.space_id, to.space_id
        ),
    )
}

async fn relationship(tab: &Tab, other: &Person) -> String {
    tab.get_relationship(&tab.space_id, &other.space_id)
        .await
        .unwrap()
        .relationship
}

#[test]
fn a_friend_request_waits_until_the_other_person_has_opened_space() -> TestResult {
    with_museum(async |museum| {
        let alice = Person::from_main(museum, "alice").await;
        let alice_tab = alice.opens_after_the_switch().await;
        alice_tab.post("new").await;

        let eve = Person::from_main(museum, "eve").await;
        let sent = alice_tab.requests(&eve).await;
        assert!(matches!(sent, Err(Error::FriendNotReady)));
        assert_eq!(waiting_requests(museum, &alice, &eve), "0");

        eve.tab().post_as_main("eve old").await;
        assert_eq!(eve.tab().requests_as_main(&alice).await, "requested");
        let accepted = alice_tab.accepts(&eve).await;
        assert!(matches!(accepted, Err(Error::FriendNotReady)));
        let added = alice_tab.requests(&eve).await;
        assert!(matches!(added, Err(Error::FriendNotReady)));
        assert_eq!(waiting_requests(museum, &eve, &alice), "1");
        assert_eq!(relationship(&alice_tab, &eve).await, "");

        let eve_tab = eve.opens_after_the_switch().await;
        assert_eq!(alice_tab.accepts(&eve).await?, "friend");
        assert!(has_share(museum, &alice, &eve, 2, PQ_SHARE));
        assert_eq!(eve.tab().posts_of(&alice).await, [true]);
        assert_eq!(eve.tab().name_of(&alice).await.as_deref(), Some("alice"));
        assert_eq!(alice.tab().posts_of(&eve).await, [true]);
        assert_eq!(alice.tab().name_of(&eve).await, None);
        eve_tab.home().await;
        assert!(has_share(museum, &eve, &alice, 2, PQ_SHARE));
        assert_eq!(alice.tab().name_of(&eve).await.as_deref(), Some("eve"));

        let gus = Person::from_main(museum, "gus").await;
        assert_eq!(gus.tab().requests(&alice).await?, "requested");
        assert!(has_key_pair(museum, &gus));
        assert_eq!(alice_tab.accepts(&gus).await?, "friend");
        assert!(has_share(museum, &alice, &gus, 2, PQ_SHARE));
        assert_eq!(gus.tab().posts_of(&alice).await, [true]);

        let frank = Person::from_main(museum, "frank").await;
        assert_eq!(frank.tab().requests_as_main(&alice).await, "requested");
        let requests = alice_tab.list_friend_requests(&alice.space_id).await?;
        alice_tab
            .delete_friend_request(&alice.space_id, requests[0].request_id)
            .await?;
        frank.opens_after_the_switch().await;
        alice.opens_after_the_switch().await;
        assert_eq!(waiting_requests(museum, &frank, &alice), "0");
        assert_eq!(relationship(&alice.tab(), &frank).await, "");
        assert_eq!(share(museum, &alice, &frank), "");
        Ok(())
    })
}

#[test]
fn requests_sent_before_the_switch_can_be_accepted_after_it() -> TestResult {
    with_museum(async |museum| {
        let jack = Person::from_main(museum, "jack").await;
        let kim = Person::from_main(museum, "kim").await;
        jack.gets_a_key_pair().await;
        kim.gets_a_key_pair().await;
        jack.tab().post_as_main("jack old").await;
        assert_eq!(jack.tab().requests_as_main(&kim).await, "requested");
        let jack_tab = jack.opens_after_the_switch().await;
        jack_tab.post("jack new").await;
        assert_eq!(kim.tab().accepts(&jack).await?, "friend");
        assert_eq!(kim.tab().posts_of(&jack).await, [false, true]);
        assert_eq!(jack.tab().name_of(&kim).await.as_deref(), Some("kim"));
        jack.opens_after_the_switch().await;
        assert_eq!(kim.tab().posts_of(&jack).await, [true, true]);
        assert_eq!(kim.tab().name_of(&jack).await.as_deref(), Some("jack"));

        let lea = Person::from_main(museum, "lea").await;
        let max = Person::from_main(museum, "max").await;
        lea.gets_a_key_pair().await;
        max.tab().post_as_main("max old").await;
        assert_eq!(lea.tab().requests_as_main(&max).await, "requested");
        assert_eq!(key_pair(museum, &max), "|");
        assert_eq!(max.tab().accepts(&lea).await?, "friend");
        assert!(has_key_pair(museum, &max));
        #[cfg(not(feature = "pq-cutoff-preview"))]
        assert!(has_share(museum, &max, &lea, 1, TODAYS_SHARE));
        #[cfg(feature = "pq-cutoff-preview")]
        assert!(has_share(museum, &max, &lea, 2, PQ_SHARE));
        assert_eq!(lea.tab().posts_of(&max).await, [true]);
        let max_tab = max.opens_after_the_switch().await;
        max_tab.post("max new").await;
        assert!(has_share(museum, &max, &lea, 2, PQ_SHARE));
        assert_eq!(lea.tab().posts_of(&max).await, [true, true]);
        let lea_tab = lea.opens_after_the_switch().await;
        lea_tab.post("lea new").await;
        assert!(has_share(museum, &lea, &max, 2, PQ_SHARE));
        assert_eq!(max.tab().posts_of(&lea).await, [true]);

        let nina = Person::from_main(museum, "nina").await;
        let omar = Person::from_main(museum, "omar").await;
        assert_eq!(nina.tab().requests_as_main(&omar).await, "requested");
        let omar_tab = omar.opens_after_the_switch().await;
        let too_early = omar_tab.accepts(&nina).await;
        assert!(matches!(too_early, Err(Error::FriendNotReady)));
        nina.opens_after_the_switch().await;
        assert_eq!(omar_tab.accepts(&nina).await?, "friend");
        omar_tab.post("omar new").await;
        assert_eq!(nina.tab().posts_of(&omar).await, [true]);
        Ok(())
    })
}

#[test]
fn crossing_requests_and_adding_someone_again_use_the_new_key() -> TestResult {
    with_museum(async |museum| {
        let harry = Person::from_main(museum, "harry").await;
        let iris = Person::from_main(museum, "iris").await;
        harry.tab().post_as_main("harry old").await;
        let harry_tab = harry.opens_after_the_switch().await;
        let iris_tab = iris.opens_after_the_switch().await;
        harry_tab.post("harry new").await;

        assert_eq!(harry_tab.requests(&iris).await?, "requested");
        assert_eq!(iris_tab.requests(&harry).await?, "friend");
        assert!(has_share(museum, &harry, &iris, 2, PQ_SHARE));
        assert!(has_share(museum, &iris, &harry, 2, PQ_SHARE));
        let shares = "SELECT count(*) FROM space_friend_shares";
        assert_eq!(sql(museum, shares), "2");
        assert_eq!(iris.tab().posts_of(&harry).await, [true, true]);

        harry_tab
            .unfriend_by_space(&harry.space_id, &iris.space_id)
            .await?;
        assert_eq!(sql(museum, shares), "0");
        let iris_again = iris.tab();
        let page = iris_again.list_posts(&harry.space_id, Some(&iris.space_id), None, None);
        assert!(matches!(page.await, Err(Error::Http(_))));
        assert_eq!(iris_again.requests(&harry).await?, "requested");
        assert_eq!(harry.tab().accepts(&iris).await?, "friend");
        assert!(has_share(museum, &harry, &iris, 2, PQ_SHARE));
        assert!(has_share(museum, &iris, &harry, 2, PQ_SHARE));
        assert_eq!(iris.tab().posts_of(&harry).await, [true, true]);

        let gina = Person::from_main(museum, "gina").await;
        assert_eq!(gina.tab().requests_as_main(&harry).await, "requested");
        let crossed = harry_tab.requests(&gina).await;
        assert!(matches!(crossed, Err(Error::FriendNotReady)));
        assert_eq!(waiting_requests(museum, &gina, &harry), "1");
        assert_eq!(relationship(&harry_tab, &gina).await, "");
        gina.opens_after_the_switch().await;
        assert_eq!(harry_tab.requests(&gina).await?, "friend");
        assert!(has_share(museum, &harry, &gina, 2, PQ_SHARE));
        gina.opens_after_the_switch().await;
        assert!(has_share(museum, &gina, &harry, 2, PQ_SHARE));
        assert_eq!(gina.tab().posts_of(&harry).await, [true, true]);
        Ok(())
    })
}

#[test]
fn a_request_from_before_the_switch_ends_with_both_reading_everything() -> TestResult {
    with_museum(async |museum| {
        let alice = Person::from_main(museum, "alice").await;
        let eve = Person::from_main(museum, "eve").await;
        alice.tab().post_as_main("alice old").await;
        eve.tab().post_as_main("eve old").await;
        assert_eq!(alice.tab().requests_as_main(&eve).await, "requested");
        assert_eq!(alice.tab().requests_as_main(&eve).await, "requested");
        assert_eq!(waiting_requests(museum, &alice, &eve), "1");
        let alice_tab = alice.opens_after_the_switch().await;
        alice_tab.post("alice new").await;
        let sent = alice
            .signs_in_on_a_new_device(museum)
            .await
            .list_sent_friend_requests(&alice.space_id)
            .await?;
        assert_eq!(sent.len(), 1);

        let eve_tab = eve.opens_after_the_switch().await;
        eve_tab.post("eve new").await;
        let requests = eve_tab.list_friend_requests(&eve.space_id).await?;
        let request_id = requests[0].request_id;
        assert_eq!(eve_tab.accepts(&alice).await?, "friend");
        let again = eve_tab.confirm_friend_request(&eve.space_id, request_id);
        assert!(matches!(again.await, Err(Error::FriendRequestUnavailable)));
        assert_eq!(relationship(&eve_tab, &alice).await, "friend");
        assert_eq!(sql(museum, "SELECT count(*) FROM space_friend_shares"), "2");
        assert_eq!(alice.tab().posts_of(&eve).await, [true, true]);
        assert_eq!(alice.tab().name_of(&eve).await.as_deref(), Some("eve"));
        assert_eq!(eve.tab().posts_of(&alice).await, [false, true]);
        alice.opens_after_the_switch().await;
        assert_eq!(eve.tab().posts_of(&alice).await, [true, true]);
        assert_eq!(eve.tab().name_of(&alice).await.as_deref(), Some("alice"));

        let gil = Person::from_main(museum, "gil").await;
        let hana = Person::from_main(museum, "hana").await;
        gil.tab().post_as_main("gil old").await;
        assert_eq!(gil.tab().requests_as_main(&hana).await, "requested");
        let gil_tab = gil.opens_after_the_switch().await;
        gil_tab.post("gil new").await;
        let hana_tab = hana.opens_after_the_switch().await;
        hana_tab.post("hana new").await;
        assert_eq!(hana_tab.requests(&gil).await?, "friend");
        assert_eq!(gil.tab().posts_of(&hana).await, [true]);
        assert_eq!(hana.tab().posts_of(&gil).await, [false, true]);
        gil.opens_after_the_switch().await;
        assert_eq!(hana.tab().posts_of(&gil).await, [true, true]);

        let ivan = Person::from_main(museum, "ivan").await;
        let june = Person::from_main(museum, "june").await;
        assert_eq!(alice_tab.requests(&eve).await?, "friend");
        assert_eq!(ivan.tab().requests_as_main(&alice).await, "requested");
        let from_ivan = alice_tab.list_friend_requests(&alice.space_id).await?;
        ivan.tab()
            .delete_friend_request(&ivan.space_id, from_ivan[0].request_id)
            .await?;
        assert_eq!(waiting_requests(museum, &ivan, &alice), "0");
        assert_eq!(june.tab().requests_as_main(&alice).await, "requested");
        let from_june = alice_tab.list_friend_requests(&alice.space_id).await?;
        alice_tab
            .delete_friend_request(&alice.space_id, from_june[0].request_id)
            .await?;
        june.opens_after_the_switch().await;
        alice.opens_after_the_switch().await;
        assert_eq!(relationship(&alice.tab(), &june).await, "");
        assert_eq!(share(museum, &alice, &june), "");
        let june_tab = june.tab();
        let page = june_tab.list_posts(&alice.space_id, Some(&june.space_id), None, None);
        assert!(matches!(page.await, Err(Error::Http(_))));
        Ok(())
    })
}
