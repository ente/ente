use super::*;

#[cfg(not(feature = "pq-cutoff-preview"))]
async fn send_once(tab: &Tab, object: &ente_space::PostObjectPayload, post_key: &[u8]) -> i64 {
    let objects = std::slice::from_ref(object);
    let request = Some("5f0c7a52-3a0e-4d59-9a53-1d0a1f6f8f10".to_owned());
    tab.create_post_with_request_id(&tab.space_id, objects, None, Some(post_key), request)
        .await
        .unwrap()
        .0
}

#[test]
fn the_key_changes_once_and_goes_only_to_friends_with_a_key_pair() -> TestResult {
    with_museum(async |museum| {
        let alice = Person::from_main(museum, "alice").await;
        let bob = Person::from_main(museum, "bob").await;
        let carol = Person::from_main(museum, "carol").await;
        let dan = Person::from_main(museum, "dan").await;
        for friend in [&bob, &carol, &dan] {
            befriend_as_main(&alice, friend).await;
        }
        befriend_as_main(&bob, &dan).await;
        let old_post = alice.tab().post_as_main("old").await;
        bob.tab().post_as_main("bob old").await;
        for person in [&alice, &bob, &carol] {
            person.gets_a_key_pair().await;
        }
        let dans_share = share(museum, &alice, &dan);

        let tab = alice.opens_after_the_switch().await;
        assert_eq!(key_version(museum, &alice), "2");
        assert!(has_share(museum, &alice, &bob, 2, PQ_SHARE));
        assert!(has_share(museum, &alice, &carol, 2, PQ_SHARE));
        assert_eq!(share(museum, &alice, &dan), dans_share);
        let first = tab.post("first").await;
        let second = tab.post("second").await;
        assert_eq!(post_key_version(museum, first), "2");
        assert_eq!(post_key_version(museum, second), "2");

        let bobs_share = share(museum, &alice, &bob);
        let again = alice.opens_after_the_switch().await;
        let profile = space::profile_payload("alice", "still here");
        again
            .update_space_profile(&alice.space_id, &profile, None, false)
            .await?;
        again.post("third").await;
        alice.opens_after_the_switch().await;
        assert_eq!(key_version(museum, &alice), "2");
        assert_eq!(share(museum, &alice, &bob), bobs_share);
        assert_eq!(share(museum, &alice, &dan), dans_share);

        let bob_tab = bob.tab();
        assert_eq!(bob_tab.posts_of(&alice).await, [true; 4]);
        assert_eq!(bob_tab.photo_of(&alice, old_post).await, Some(photo("old")));
        assert_eq!(
            bob_tab.photo_of(&alice, second).await,
            Some(photo("second"))
        );
        assert_eq!(bob_tab.name_of(&alice).await.as_deref(), Some("alice"));

        let dan_tab = dan.tab();
        assert_eq!(dan_tab.posts_of(&alice).await, [false, false, false, true]);
        assert_eq!(dan_tab.feed().await, [false, false, false, true, true]);
        assert_eq!(dan_tab.photo_of(&alice, first).await, None);
        assert_eq!(dan_tab.photo_of(&alice, old_post).await, Some(photo("old")));
        assert_eq!(dan_tab.name_of(&alice).await, None);
        assert_eq!(dan_tab.name_of(&bob).await.as_deref(), Some("bob"));

        assert_eq!(tab.posts_of(&bob).await, [true]);
        let bob_after = bob.opens_after_the_switch().await;
        bob_after.post("bob new").await;
        assert_eq!(alice.tab().posts_of(&bob).await, [true, true]);
        assert_eq!(dan.tab().posts_of(&bob).await, [false, true]);
        assert_eq!(bob.tab().posts_of(&alice).await, [true; 4]);

        let erin = Person::from_main(museum, "erin").await;
        erin.opens_after_the_switch().await;
        assert_eq!(tab.requests(&erin).await?, "requested");
        assert_eq!(erin.tab().accepts(&alice).await?, "friend");
        assert!(has_share(museum, &alice, &erin, 2, PQ_SHARE));
        assert!(has_share(museum, &erin, &alice, 2, PQ_SHARE));
        let erin_tab = erin.tab();
        let viewer = Some(erin.space_id.as_str());
        let newest = erin_tab
            .list_posts(&alice.space_id, viewer, None, Some(2))
            .await?;
        let cursor = Some(newest.next_cursor.clone());
        let older = erin_tab
            .list_posts(&alice.space_id, viewer, cursor, Some(2))
            .await?;
        assert_eq!([open_flags(newest), open_flags(older)].concat(), [true; 4]);
        assert_eq!(
            erin_tab.photo_of(&alice, old_post).await,
            Some(photo("old"))
        );
        Ok(())
    })
}

#[test]
fn a_friend_who_was_away_catches_up_when_the_poster_next_opens_space() -> TestResult {
    with_museum(async |museum| {
        let alice = Person::from_main(museum, "alice").await;
        let bob = Person::from_main(museum, "bob").await;
        let carol = Person::from_main(museum, "carol").await;
        let dan = Person::from_main(museum, "dan").await;
        for friend in [&bob, &carol, &dan] {
            befriend_as_main(&alice, friend).await;
        }
        let old_post = alice.tab().post_as_main("old").await;

        let alice_tab = alice.opens_after_the_switch().await;
        let new_post = alice_tab.post("new").await;
        alice.opens_after_the_switch().await;
        alice.opens_after_the_switch().await;
        for friend in [&bob, &carol, &dan] {
            assert!(has_share(museum, &alice, friend, 1, TODAYS_SHARE));
        }
        alice_tab
            .unfriend_by_space(&alice.space_id, &dan.space_id)
            .await?;

        let bob_page = bob.opens_after_the_switch().await;
        assert_eq!(bob_page.posts_of(&alice).await, [false, true]);
        assert_eq!(bob_page.name_of(&alice).await, None);
        let bob_feed = bob.tab();
        assert_eq!(bob_feed.feed().await, [false, true]);
        let bob_post = bob.tab();
        assert_eq!(bob_post.photo_of(&alice, new_post).await, None);
        assert_eq!(
            bob_post.photo_of(&alice, old_post).await,
            Some(photo("old"))
        );
        assert!(has_share(museum, &alice, &bob, 1, TODAYS_SHARE));

        let message = bob_page.messages(&alice, "are you there").await;
        assert_eq!(message_sizes(museum, &message), PQ_MESSAGE);
        assert_eq!(alice.tab().thread_with(&bob).await, ["are you there"]);
        let reply = alice.tab().messages(&bob, "yes").await;
        assert_eq!(message_sizes(museum, &reply), PQ_MESSAGE);
        assert!(has_share(museum, &alice, &bob, 1, TODAYS_SHARE));

        alice.opens_after_the_switch().await;
        assert!(has_share(museum, &alice, &bob, 2, PQ_SHARE));
        assert_eq!(bob_page.posts_of(&alice).await, [true, true]);
        assert_eq!(bob_feed.feed().await, [true, true]);
        assert_eq!(
            bob_post.photo_of(&alice, new_post).await,
            Some(photo("new"))
        );
        let signed_in_again = bob.tab();
        assert_eq!(signed_in_again.posts_of(&alice).await, [true, true]);
        assert_eq!(
            signed_in_again.name_of(&alice).await.as_deref(),
            Some("alice")
        );
        let photo_from_before = signed_in_again.photo_of(&alice, old_post).await;
        assert_eq!(photo_from_before, Some(photo("old")));

        let bobs_share = share(museum, &alice, &bob);
        carol.opens_after_the_switch().await;
        assert_eq!(carol.tab().posts_of(&alice).await, [false, true]);
        alice.opens_after_the_switch().await;
        assert_eq!(carol.tab().posts_of(&alice).await, [true, true]);
        assert_eq!(share(museum, &alice, &bob), bobs_share);

        dan.opens_after_the_switch().await;
        alice.opens_after_the_switch().await;
        assert_eq!(share(museum, &alice, &dan), "");
        let dan_tab = dan.tab();
        let page = dan_tab.list_posts(&alice.space_id, Some(&dan.space_id), None, None);
        assert!(matches!(page.await, Err(Error::Http(_))));

        bob.tab().post("bob is back").await;
        assert_eq!(alice.tab().posts_of(&bob).await, [true]);
        Ok(())
    })
}

#[test]
fn two_devices_opening_at_once_end_on_one_key_pair_and_one_key() -> TestResult {
    with_museum(async |museum| {
        let alice = Person::from_main(museum, "alice").await;
        let bob = Person::from_main(museum, "bob").await;
        befriend_as_main(&alice, &bob).await;
        bob.gets_a_key_pair().await;
        alice.tab().post_as_main("old").await;

        let (laptop, phone) = (alice.tab(), alice.tab());
        let (first, second) = tokio::join!(laptop.switch(), phone.switch());
        assert!(first.is_ok() || second.is_ok());
        assert_eq!(key_version(museum, &alice), "2");
        laptop.home().await;
        phone.home().await;
        let from_laptop = laptop.post("laptop").await;
        let from_phone = phone.post("phone").await;
        assert_eq!(post_key_version(museum, from_laptop), "2");
        assert_eq!(post_key_version(museum, from_phone), "2");
        assert_eq!(key_version(museum, &alice), "2");

        let bob_tab = bob.tab();
        assert_eq!(bob_tab.posts_of(&alice).await, [true; 3]);
        assert_eq!(alice.tab().posts_of(&alice).await, [true; 3]);
        let message = bob_tab.messages(&alice, "hello").await;
        assert_eq!(message_sizes(museum, &message), PQ_MESSAGE);
        for device in [&laptop, &phone, &alice.tab()] {
            assert_eq!(device.thread_with(&bob).await, ["hello"]);
        }
        Ok(())
    })
}

#[test]
fn a_tab_left_open_and_a_saved_session_move_to_the_new_key() -> TestResult {
    with_museum(async |museum| {
        let alice = Person::from_main(museum, "alice").await;
        let bob = Person::from_main(museum, "bob").await;
        let carol = Person::from_main(museum, "carol").await;
        let eve = Person::from_main(museum, "eve").await;
        befriend_as_main(&alice, &bob).await;
        alice.gets_a_key_pair().await;
        bob.gets_a_key_pair().await;
        eve.gets_a_key_pair().await;
        assert_eq!(eve.tab().requests_as_main(&alice).await, "requested");
        let old_post = alice.tab().post_as_main("old").await;

        let left_open = alice.tab();
        left_open.home().await;
        let saved = left_open.list_owned_spaces().await?;
        let bob_page = bob.tab();
        assert_eq!(bob_page.posts_of(&alice).await, [true]);
        let bob_feed = bob.tab();
        assert_eq!(bob_feed.feed().await, [true]);
        let bob_post = bob.tab();
        assert_eq!(
            bob_post.photo_of(&alice, old_post).await,
            Some(photo("old"))
        );
        #[cfg(not(feature = "pq-cutoff-preview"))]
        let (uploaded, uploaded_key) = left_open.uploads("uploaded before").await;
        #[cfg(not(feature = "pq-cutoff-preview"))]
        let (sent, sent_key) = left_open.uploads("sent before").await;
        #[cfg(not(feature = "pq-cutoff-preview"))]
        let sent_before = send_once(&left_open, &sent, &sent_key).await;

        let phone = alice.opens_after_the_switch().await;
        let from_phone = phone.post("phone").await;
        let mut posts = 2;

        let renamed = space::profile_payload("alice from the open tab", "");
        let edit = left_open.update_space_profile(&alice.space_id, &renamed, None, false);
        assert!(matches!(edit.await, Err(Error::Http(_))));
        assert_eq!(bob.tab().name_of(&alice).await.as_deref(), Some("alice"));
        #[cfg(not(feature = "pq-cutoff-preview"))]
        {
            let with_the_old_key = left_open.requests(&carol).await;
            assert!(matches!(with_the_old_key, Err(Error::Http(_))));
            let accepted = left_open.accepts(&eve).await;
            assert!(matches!(accepted, Err(Error::Http(_))));
        }
        #[cfg(feature = "pq-cutoff-preview")]
        {
            let first_try = left_open.send_message(&alice.space_id, &bob.space_id, "open tab");
            assert!(matches!(first_try.await, Err(Error::Http(_))));
            let second_try = left_open.messages(&bob, "open tab").await;
            assert_eq!(message_sizes(museum, &second_try), PQ_MESSAGE);
            let to_carol = left_open.requests(&carol).await;
            assert!(matches!(to_carol, Err(Error::FriendNotReady)));
            assert_eq!(left_open.accepts(&eve).await?, "friend");
        }

        #[cfg(not(feature = "pq-cutoff-preview"))]
        {
            let objects = std::slice::from_ref(&uploaded);
            let published =
                left_open.create_post(&alice.space_id, objects, None, Some(&uploaded_key));
            let from_open_tab = published.await?.0;
            assert_eq!(post_key_version(museum, from_open_tab), "2");
            let seen = bob_post.photo_of(&alice, from_open_tab).await;
            assert_eq!(seen, Some(photo("uploaded before")));
            assert_eq!(send_once(&left_open, &sent, &sent_key).await, sent_before);
            posts += 2;
        }

        let reopened = alice.tab_with(Some(saved));
        let _ = reopened.upgrade_space_keys().await;
        reopened.home().await;
        let from_reopened = reopened.post("reopened").await;
        assert_eq!(post_key_version(museum, from_reopened), "2");
        posts += 1;
        assert_eq!(key_version(museum, &alice), "2");
        let stored = format!(
            "SELECT count(*) FROM space_posts WHERE space_id = '{}'",
            alice.space_id
        );
        assert_eq!(sql(museum, &stored), posts.to_string());

        assert_eq!(bob_page.posts_of(&alice).await, vec![true; posts]);
        assert_eq!(bob_feed.feed().await, vec![true; posts]);
        assert_eq!(
            bob_post.photo_of(&alice, from_phone).await,
            Some(photo("phone"))
        );
        assert_eq!(left_open.posts_of(&alice).await, vec![true; posts]);
        assert_eq!(reopened.posts_of(&alice).await, vec![true; posts]);

        let after_a_reload = alice.tab().requests(&carol).await;
        assert!(matches!(after_a_reload, Err(Error::FriendNotReady)));
        assert_eq!(share(museum, &alice, &carol), "");
        #[cfg(not(feature = "pq-cutoff-preview"))]
        assert_eq!(alice.tab().accepts(&eve).await?, "friend");
        assert_eq!(eve.tab().posts_of(&alice).await, vec![true; posts]);
        Ok(())
    })
}

#[test]
fn a_space_with_nothing_in_it_changes_its_key_too() -> TestResult {
    with_museum(async |museum| {
        let alice = Person::from_main_with(museum, "alice", b"").await;
        let bob = Person::from_main(museum, "bob").await;
        bob.gets_a_key_pair().await;

        let tab = alice.opens_after_the_switch().await;
        assert_eq!(key_version(museum, &alice), "2");
        alice.opens_after_the_switch().await;
        assert_eq!(key_version(museum, &alice), "2");
        assert_eq!(tab.requests(&bob).await?, "requested");
        assert_eq!(bob.tab().accepts(&alice).await?, "friend");
        tab.post("first").await;
        assert_eq!(bob.tab().posts_of(&alice).await, [true]);
        assert_eq!(bob.tab().name_of(&alice).await, None);
        let named = space::profile_payload("alice", "");
        tab.update_space_profile(&alice.space_id, &named, None, false)
            .await?;
        assert_eq!(bob.tab().name_of(&alice).await.as_deref(), Some("alice"));
        Ok(())
    })
}
