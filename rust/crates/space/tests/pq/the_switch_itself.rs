use super::*;

#[test]
fn a_post_from_someone_who_never_opened_space_changes_the_key_first() -> TestResult {
    with_museum(async |museum| {
        let alice = Person::from_main(museum, "alice").await;
        let bob = Person::from_main(museum, "bob").await;
        let carol = Person::from_main(museum, "carol").await;
        befriend_as_main(&alice, &bob).await;
        befriend_as_main(&alice, &carol).await;
        bob.gets_a_key_pair().await;
        alice.tab().post_as_main("old").await;

        let tab = alice.tab();
        let first = tab.post("first").await;
        assert_eq!(key_version(museum, &alice), "2");
        assert_eq!(post_key_version(museum, first), "2");
        let second = tab.post("second").await;
        assert_eq!(post_key_version(museum, second), "2");
        assert_eq!(key_version(museum, &alice), "2");
        assert!(has_share(museum, &alice, &bob, 2, PQ_SHARE));
        assert_eq!(bob.tab().posts_of(&alice).await, [true; 3]);
        assert!(has_share(museum, &alice, &carol, 1, TODAYS_SHARE));
        assert_eq!(carol.tab().posts_of(&alice).await, [false, false, true]);
        let message = bob.tab().messages(&alice, "hello").await;
        assert_eq!(message_sizes(museum, &message), PQ_MESSAGE);
        Ok(())
    })
}

#[test]
fn a_message_a_friend_request_and_an_accept_change_the_key_first() -> TestResult {
    with_museum(async |museum| {
        let alice = Person::from_main(museum, "alice").await;
        let bob = Person::from_main(museum, "bob").await;
        let carol = Person::from_main(museum, "carol").await;
        let dave = Person::from_main(museum, "dave").await;
        let gina = Person::from_main(museum, "gina").await;
        for friend in [&alice, &carol, &dave] {
            befriend_as_main(friend, &bob).await;
        }
        bob.gets_a_key_pair().await;
        assert_eq!(gina.tab().requests_as_main(&dave).await, "requested");

        let sent = alice.tab().requests(&gina).await;
        assert!(matches!(sent, Err(Error::FriendNotReady)));
        assert_eq!(key_version(museum, &alice), "2");
        assert!(has_share(museum, &alice, &bob, 2, PQ_SHARE));
        assert_eq!(share(museum, &alice, &gina), "");

        let accepted = dave.tab().accepts(&gina).await;
        assert!(matches!(accepted, Err(Error::FriendNotReady)));
        assert_eq!(key_version(museum, &dave), "2");
        assert!(has_share(museum, &dave, &bob, 2, PQ_SHARE));
        gina.opens_after_the_switch().await;
        assert_eq!(dave.tab().accepts(&gina).await?, "friend");
        assert!(has_share(museum, &dave, &gina, 2, PQ_SHARE));

        let message = carol.tab().messages(&bob, "hello").await;
        assert_eq!(message_sizes(museum, &message), PQ_MESSAGE);
        assert_eq!(key_version(museum, &carol), "2");
        assert!(has_share(museum, &carol, &bob, 2, PQ_SHARE));
        carol.tab().post("carol").await;
        assert_eq!(bob.tab().posts_of(&carol).await, [true]);
        assert_eq!(bob.tab().thread_with(&carol).await, ["hello"]);
        Ok(())
    })
}

#[test]
fn a_message_to_a_friend_without_a_key_pair_is_refused() -> TestResult {
    with_museum(async |museum| {
        let alice = Person::from_main(museum, "alice").await;
        let bob = Person::from_main(museum, "bob").await;
        befriend_as_main(&alice, &bob).await;
        let post = bob.tab().post_as_main("old").await;
        let old = bob.tab().messages_as_main(&alice, "old").await;

        let tab = alice.opens_after_the_switch().await;
        let (me, them) = (&alice.space_id, &bob.space_id);
        let message = tab.send_message(me, them, "hello").await;
        assert!(matches!(message, Err(Error::FriendNotReady)));
        let reply = tab.reply_to_message(me, them, &old, "reply").await;
        assert!(matches!(reply, Err(Error::FriendNotReady)));
        let about_post = tab.reply_to_post(me, them, post, "nice photo", None);
        assert!(matches!(about_post.await, Err(Error::FriendNotReady)));
        let emoji = tab.set_message_reaction(me, them, &old, Some("👍")).await;
        assert!(matches!(emoji, Err(Error::FriendNotReady)));
        assert_eq!(sql(museum, "SELECT count(*) FROM space_messages"), "1");
        assert_eq!(message_sizes(museum, &old), TODAYS_MESSAGE);

        bob.opens_after_the_switch().await;
        let hello = tab.messages(&bob, "hello").await;
        assert_eq!(message_sizes(museum, &hello), PQ_MESSAGE);
        tab.reacts(&bob, &old, Some("👍")).await;
        assert_eq!(message_sizes(museum, &old), "80|80|1392|1392");
        assert_eq!(bob.tab().thread_with(&alice).await, ["hello", "old👍"]);
        Ok(())
    })
}

#[test]
fn a_space_made_after_the_switch_starts_on_a_pq_key_and_never_changes_it() -> TestResult {
    with_museum(async |museum| {
        let erin = Person::signs_up(museum, "erin").await;
        let frank = Person::signs_up(museum, "frank").await;
        assert!(!erin.tab().has_todays_key().await);
        befriend(&erin, &frank).await;
        assert!(has_share(museum, &erin, &frank, 1, PQ_SHARE));
        assert!(has_share(museum, &frank, &erin, 1, PQ_SHARE));
        let erins_share = share(museum, &erin, &frank);

        for _ in 0..2 {
            let tab = erin.opens_after_the_switch().await;
            tab.post("erin").await;
        }
        assert_eq!(key_version(museum, &erin), "1");
        assert_eq!(share(museum, &erin, &frank), erins_share);
        assert_eq!(frank.tab().posts_of(&erin).await, [true, true]);
        assert_eq!(frank.tab().name_of(&erin).await.as_deref(), Some("erin"));
        let message = frank.tab().messages(&erin, "hello").await;
        erin.tab().reacts(&frank, &message, Some("👍")).await;
        assert_eq!(message_sizes(museum, &message), PQ_MESSAGE_AND_EMOJI);

        let gina = Person::from_main(museum, "gina").await;
        let sent = erin.tab().requests(&gina).await;
        assert!(matches!(sent, Err(Error::FriendNotReady)));
        gina.opens_after_the_switch().await;
        assert_eq!(erin.tab().requests(&gina).await?, "requested");
        assert_eq!(gina.tab().accepts(&erin).await?, "friend");
        assert_eq!(gina.tab().posts_of(&erin).await, [true, true]);
        Ok(())
    })
}

#[test]
fn a_session_saved_before_the_switch_finds_the_key_already_changed() -> TestResult {
    with_museum(async |museum| {
        let alice = Person::from_main(museum, "alice").await;
        let bob = Person::from_main(museum, "bob").await;
        befriend_as_main(&alice, &bob).await;
        alice.gets_a_key_pair().await;
        bob.gets_a_key_pair().await;
        let saved = alice.tab().list_owned_spaces().await?;
        alice.opens_after_the_switch().await;

        let laptop = alice.tab_with(Some(saved));
        assert!(matches!(
            laptop.upgrade_space_keys().await,
            Err(Error::Http(_))
        ));
        laptop.upgrade_space_keys().await?;
        laptop.home().await;
        let post = laptop.post("laptop").await;
        assert_eq!(post_key_version(museum, post), "2");
        assert_eq!(key_version(museum, &alice), "2");
        assert_eq!(bob.tab().posts_of(&alice).await, [true]);
        Ok(())
    })
}
