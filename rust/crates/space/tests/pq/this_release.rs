use super::*;

fn key_and_shares(museum: &Museum, person: &Person) -> String {
    let space_id = &person.space_id;
    sql(
        museum,
        &format!(
            "SELECT current_version, md5(root_wrapped_space_key), \
             (SELECT string_agg(key_version || md5(friend_sealed_space_key), ',' ORDER BY friend_space_id) \
              FROM space_friend_shares WHERE space_id = '{space_id}') \
             FROM spaces WHERE space_id = '{space_id}'"
        ),
    )
}

#[test]
fn opening_space_adds_a_key_pair_and_changes_nothing_else() -> TestResult {
    with_museum(async |museum| {
        let alice = Person::from_main(museum, "alice").await;
        let bob = Person::from_main(museum, "bob").await;
        befriend_as_main(&alice, &bob).await;
        let old_post = alice.tab().post_as_main("old").await;
        let before = key_and_shares(museum, &alice);
        assert_eq!(key_pair(museum, &alice), "|");

        let tab = alice.tab();
        tab.upgrade_space_keys().await?;
        tab.home().await;
        let saved = tab.list_owned_spaces().await?;
        let pair = key_pair(museum, &alice);
        assert!(has_key_pair(museum, &alice));
        assert_eq!(key_and_shares(museum, &alice), before);
        let new_post = tab.post("new").await;
        assert_eq!(post_key_version(museum, new_post), "1");
        assert_eq!(bob.tab().name_of(&alice).await.as_deref(), Some("alice"));
        let renamed = space::profile_payload("alice a", "");
        tab.update_space_profile_with_avatar(&alice.space_id, &renamed, &photo("avatar"))
            .await?;

        for reopened in [alice.tab(), alice.tab_with(Some(saved))] {
            reopened.upgrade_space_keys().await?;
            reopened.home().await;
            reopened.post("again").await;
        }
        assert_eq!(key_pair(museum, &alice), pair);
        assert_eq!(key_and_shares(museum, &alice), before);

        let bob_tab = bob.tab();
        assert_eq!(bob_tab.posts_of(&alice).await, [true; 4]);
        assert_eq!(bob_tab.photo_of(&alice, old_post).await, Some(photo("old")));
        assert_eq!(bob_tab.photo_of(&alice, new_post).await, Some(photo("new")));
        assert_eq!(bob_tab.name_of(&alice).await.as_deref(), Some("alice a"));
        let avatar = bob_tab.image_of(&alice, "avatar").await;
        assert_eq!(avatar, Some(photo("avatar")));
        Ok(())
    })
}

#[test]
fn a_session_saved_before_this_release_takes_the_key_pair_museum_already_has() -> TestResult {
    with_museum(async |museum| {
        let alice = Person::from_main(museum, "alice").await;
        let bob = Person::from_main(museum, "bob").await;
        befriend_as_main(&alice, &bob).await;
        let saved_before = alice.tab().list_owned_spaces().await?;
        let laptop = alice.tab();
        laptop.upgrade_space_keys().await?;
        let pair = key_pair(museum, &alice);
        bob.tab().upgrade_space_keys().await?;

        let phone = alice.tab_with(Some(saved_before));
        phone.upgrade_space_keys().await?;
        assert_eq!(key_pair(museum, &alice), pair);
        let message = bob.tab().messages(&alice, "hello").await;
        assert_eq!(message_sizes(museum, &message), PQ_MESSAGE);
        for device in [&laptop, &phone] {
            assert_eq!(device.thread_with(&bob).await, ["hello"]);
        }
        let reply = phone.messages(&bob, "hello back").await;
        assert_eq!(message_sizes(museum, &reply), PQ_MESSAGE);
        assert_eq!(bob.tab().thread_with(&alice).await, ["hello", "hello back"]);
        Ok(())
    })
}

#[test]
fn friend_requests_and_new_spaces_keep_todays_key() -> TestResult {
    with_museum(async |museum| {
        let alice = Person::from_main(museum, "alice").await;
        alice.gets_a_key_pair().await;
        alice.tab().post_as_main("old").await;

        let carol = Person::from_main(museum, "carol").await;
        assert_eq!(alice.tab().requests(&carol).await?, "requested");
        assert_eq!(carol.tab().accepts(&alice).await?, "friend");
        let dave = Person::from_main(museum, "dave").await;
        assert_eq!(dave.tab().requests(&alice).await?, "requested");
        assert_eq!(alice.tab().accepts(&dave).await?, "friend");
        for friend in [&carol, &dave] {
            assert!(has_share(museum, &alice, friend, 1, TODAYS_SHARE));
            assert!(has_share(museum, friend, &alice, 1, TODAYS_SHARE));
            assert_eq!(friend.tab().posts_of(&alice).await, [true]);
        }

        let erin = Person::signs_up(museum, "erin").await;
        let pair = key_pair(museum, &erin);
        assert!(has_key_pair(museum, &erin));
        assert!(erin.tab().has_todays_key().await);
        let erin_tab = erin.tab();
        erin_tab.upgrade_space_keys().await?;
        erin_tab.home().await;
        erin_tab.post("erin").await;
        assert_eq!(key_version(museum, &erin), "1");
        assert_eq!(key_pair(museum, &erin), pair);
        befriend(&erin, &alice).await;
        assert!(has_share(museum, &alice, &erin, 1, TODAYS_SHARE));
        assert!(has_share(museum, &erin, &alice, 1, TODAYS_SHARE));
        assert_eq!(alice.tab().posts_of(&erin).await, [true]);
        assert_eq!(erin.tab().posts_of(&alice).await, [true]);
        let message = erin.tab().messages(&alice, "hello").await;
        assert_eq!(message_sizes(museum, &message), PQ_MESSAGE);
        assert_eq!(carol.tab().posts_of(&alice).await, [true]);
        Ok(())
    })
}
