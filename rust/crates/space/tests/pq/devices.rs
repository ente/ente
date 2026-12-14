use super::*;

fn as_main_saved_it(spaces: &[SpaceKeyResponse]) -> Vec<SpaceKeyResponse> {
    let mut saved = serde_json::to_value(spaces).unwrap();
    for space in saved.as_array_mut().unwrap() {
        space
            .as_object_mut()
            .unwrap()
            .remove("pqEncryptedSecretKey");
    }
    serde_json::from_value(saved).unwrap()
}

fn stored_messages(museum: &Museum, ids: &[&str]) -> String {
    let ids = ids.join("','");
    sql(
        museum,
        &format!(
            "SELECT string_agg(md5(row(m.*)::text), ',' ORDER BY message_id) \
             FROM space_messages m WHERE message_id IN ('{ids}')"
        ),
    )
}

fn shares_of(museum: &Museum, person: &Person) -> String {
    let space_id = &person.space_id;
    sql(
        museum,
        &format!(
            "SELECT string_agg(key_version || md5(friend_sealed_space_key), ',' ORDER BY friend_space_id) \
             FROM space_friend_shares WHERE space_id = '{space_id}'"
        ),
    )
}

#[test]
fn a_device_with_an_older_saved_record_keeps_the_key_pair_museum_has() -> TestResult {
    with_museum(async |museum| {
        let alice = Person::from_main(museum, "alice").await;
        let bob = Person::from_main(museum, "bob").await;
        befriend_as_main(&alice, &bob).await;
        let old_post = alice.tab().post_as_main("old").await;
        bob.tab().post_as_main("bob old").await;
        let from_main = as_main_saved_it(&alice.tab().list_owned_spaces().await?);

        let reply_was_lost = alice.tab();
        let first = hpke::SecretKey::generate();
        assert_eq!(reply_was_lost.put_key_pair(&first).await.0, 200);
        let pair = key_pair(museum, &alice);
        bob.gets_a_key_pair().await;
        let hello = bob.tab().messages(&alice, "hello").await;
        assert_eq!(message_sizes(museum, &hello), PQ_MESSAGE);
        let mut thread = vec!["hello".to_owned()];

        #[cfg(not(feature = "pq-cutoff-preview"))]
        for (saved, text) in [(None, "phone"), (Some(from_main.clone()), "laptop")] {
            let device = alice.tab_with(saved);
            device.opens_before_the_switch().await;
            assert_eq!(key_pair(museum, &alice), pair);
            assert_eq!(device.thread_with(&bob).await, thread);
            let sent = device.messages(&bob, text).await;
            assert_eq!(message_sizes(museum, &sent), PQ_MESSAGE);
            thread.push(text.to_owned());
            thread.sort();
            assert_eq!(key_version(museum, &alice), "1");
        }
        let from_first_release = alice.tab().list_owned_spaces().await?;

        let bob_tab = bob.opens_after_the_switch().await;
        bob_tab.post("bob new").await;
        let renamed = space::profile_payload("alice a", "");
        alice
            .tab()
            .update_space_profile(&alice.space_id, &renamed, None, false)
            .await?;
        let closed_too_soon = alice.tab_with(Some(from_main.clone()));
        closed_too_soon.switch().await?;
        assert_eq!(key_version(museum, &alice), "2");
        assert!(has_share(museum, &alice, &bob, 2, PQ_SHARE));
        let bobs_copy = share(museum, &alice, &bob);
        let old_tab = alice.tab_with(Some(from_main.clone()));
        let from_old_tab = old_tab.messages(&bob, "old tab").await;
        assert_eq!(message_sizes(museum, &from_old_tab), PQ_MESSAGE);
        thread.push("old tab".to_owned());
        thread.sort();

        let mut posts = 1;
        let records = [
            (from_main.clone(), "first"),
            (from_first_release, "second"),
            (from_main, "third"),
        ];
        for (saved, text) in records {
            let laptop = alice.reopens_with(saved).await;
            assert_eq!(key_pair(museum, &alice), pair);
            assert_eq!(key_version(museum, &alice), "2");
            assert_eq!(share(museum, &alice, &bob), bobs_copy);

            assert_eq!(laptop.thread_with(&bob).await, thread);
            assert_eq!(laptop.posts_of(&bob).await, [true, true]);
            assert_eq!(laptop.posts_of(&alice).await, vec![true; posts]);
            assert_eq!(laptop.name_of(&bob).await.as_deref(), Some("bob"));
            let post = laptop.post(text).await;
            assert_eq!(post_key_version(museum, post), "2");
            posts += 1;
            let sent = laptop.messages(&bob, text).await;
            assert_eq!(message_sizes(museum, &sent), PQ_MESSAGE);
            thread.push(text.to_owned());
            thread.sort();
        }

        let bob_again = bob.signs_in_on_a_new_device(museum).await;
        bob_again.switch().await?;
        assert_eq!(bob_again.posts_of(&alice).await, vec![true; posts]);
        assert_eq!(
            bob_again.photo_of(&alice, old_post).await,
            Some(photo("old"))
        );
        assert_eq!(bob_again.thread_with(&alice).await, thread);
        assert_eq!(bob_again.name_of(&alice).await.as_deref(), Some("alice a"));
        let alice_again = alice.signs_in_on_a_new_device(museum).await;
        alice_again.switch().await?;
        assert_eq!(alice_again.thread_with(&bob).await, thread);
        assert_eq!(alice_again.posts_of(&alice).await, vec![true; posts]);
        assert_eq!(key_pair(museum, &alice), pair);
        assert_eq!(key_version(museum, &alice), "2");
        Ok(())
    })
}

#[test]
fn signing_out_and_in_on_a_new_device_brings_everything_back() -> TestResult {
    with_museum(async |museum| {
        let alice = Person::from_main(museum, "alice").await;
        let bob = Person::from_main(museum, "bob").await;
        befriend_as_main(&alice, &bob).await;
        let before = alice.tab();
        let profile = space::profile_payload("alice", "");
        before
            .update_space_profile_with_avatar(&alice.space_id, &profile, &photo("avatar"))
            .await?;
        before
            .update_space_profile_with_cover(&alice.space_id, &profile, &photo("cover"))
            .await?;
        let old_post = before.post_as_main("old").await;
        let bobs_old_post = bob.tab().post_as_main("bob old").await;
        bob.tab()
            .comments(&alice, old_post, "bob-before", "before")
            .await;
        let from_before = before.messages_as_main(&bob, "from before").await;
        bob.tab().reacts_as_main(&alice, &from_before, "👍").await;
        let back_then = bob.tab().messages_as_main(&alice, "back then").await;
        before
            .like_message(&alice.space_id, &back_then, true)
            .await?;
        assert_eq!(
            message_sizes(museum, &from_before),
            TODAYS_MESSAGE_AND_EMOJI
        );
        let kept = [from_before.as_str(), back_then.as_str()];
        let stored = stored_messages(museum, &kept);
        let stored_back_then = stored_messages(museum, &kept[1..]);
        let mut thread = vec!["from before👍".to_owned(), "back then❤️".to_owned()];

        alice.gets_a_key_pair().await;
        bob.gets_a_key_pair().await;
        let pair = key_pair(museum, &alice);
        let bobs_pair = key_pair(museum, &bob);
        let pq = alice.tab().messages(&bob, "pq").await;
        bob.tab().reacts(&alice, &pq, Some("🎉")).await;
        assert_eq!(message_sizes(museum, &pq), PQ_MESSAGE_AND_EMOJI);
        let pq_back = bob
            .tab()
            .reply_to_message(&bob.space_id, &alice.space_id, &pq, "pq back")
            .await?;
        alice
            .tab()
            .reacts(&bob, &pq_back.message_id, Some("🔥"))
            .await;
        let about_post = bob
            .tab()
            .reply_to_post(&bob.space_id, &alice.space_id, old_post, "your photo", None)
            .await?;
        assert_eq!(message_sizes(museum, &about_post.message_id), PQ_MESSAGE);
        thread.extend(["pq🎉", "pq back🔥", "your photo"].map(str::to_owned));
        thread.sort();

        let first_device = alice.tab();
        first_device.thread_with(&bob).await;
        first_device.signs_out().await;
        let feed = first_device.list_feed(&alice.space_id, None, None).await;
        assert!(matches!(feed, Err(Error::Http(_))));
        let phone = alice.signs_in_on_a_new_device(museum).await;
        phone.opens_before_the_switch().await;
        assert_eq!(key_pair(museum, &alice), pair);
        assert_eq!(phone.thread_with(&bob).await, thread);
        assert_eq!(phone.posts_of(&alice).await, [true]);
        assert_eq!(phone.posts_of(&bob).await, [true]);
        assert_eq!(
            phone.image_of(&alice, "avatar").await,
            Some(photo("avatar"))
        );
        assert_eq!(phone.image_of(&alice, "cover").await, Some(photo("cover")));
        assert_eq!(phone.name_of(&alice).await.as_deref(), Some("alice"));
        let from_phone = phone.messages(&bob, "from the phone").await;
        assert_eq!(message_sizes(museum, &from_phone), PQ_MESSAGE);
        thread.push("from the phone".to_owned());
        thread.sort();
        assert_eq!(stored_messages(museum, &kept), stored);

        phone.switch().await?;
        phone.home().await;
        let new_post = phone.post("new").await;
        let bob_tab = bob.opens_after_the_switch().await;
        let bobs_new_post = bob_tab.post("bob new").await;
        let after = bob_tab.messages(&alice, "after").await;
        phone.reacts(&bob, &after, Some("👍")).await;
        assert_eq!(message_sizes(museum, &after), PQ_MESSAGE_AND_EMOJI);
        bob_tab.reacts(&alice, &from_before, Some("😂")).await;
        thread.retain(|line| line != "from before👍");
        thread.extend(["after👍", "from before😂"].map(str::to_owned));
        thread.sort();
        bob_tab
            .comments(&alice, old_post, "bob-after", "after")
            .await;
        let shares = [shares_of(museum, &alice), shares_of(museum, &bob)];
        assert!(has_share(museum, &alice, &bob, 2, PQ_SHARE));
        assert!(has_share(museum, &bob, &alice, 2, PQ_SHARE));

        phone.signs_out().await;
        bob_tab.signs_out().await;
        let mut posts = [2, 2];
        for (who, (person, friend)) in [(&alice, &bob), (&bob, &alice)].into_iter().enumerate() {
            let device = person.signs_in_on_a_new_device(museum).await;
            device.switch().await?;
            device.home().await;
            assert_eq!(device.thread_with(friend).await, thread);
            assert_eq!(device.feed().await, vec![true; posts[0] + posts[1]]);
            assert_eq!(device.posts_of(&alice).await, vec![true; posts[0]]);
            assert_eq!(device.posts_of(&bob).await, vec![true; posts[1]]);
            assert_eq!(device.photo_of(&alice, old_post).await, Some(photo("old")));
            assert_eq!(device.photo_of(&alice, new_post).await, Some(photo("new")));
            let bobs_old = device.photo_of(&bob, bobs_old_post).await;
            assert_eq!(bobs_old, Some(photo("bob old")));
            let bobs_new = device.photo_of(&bob, bobs_new_post).await;
            assert_eq!(bobs_new, Some(photo("bob new")));
            assert_eq!(
                device.comments_on(&alice, old_post).await,
                ["after", "before"]
            );
            assert_eq!(
                device.image_of(&alice, "avatar").await,
                Some(photo("avatar"))
            );
            assert_eq!(device.image_of(&alice, "cover").await, Some(photo("cover")));
            assert_eq!(device.name_of(&alice).await.as_deref(), Some("alice"));
            assert_eq!(device.name_of(&bob).await.as_deref(), Some("bob"));
            let text = format!("{} again", person.slug);
            let sent = device.messages(friend, &text).await;
            assert_eq!(message_sizes(museum, &sent), PQ_MESSAGE);
            let again = device.post(&text).await;
            assert_eq!(post_key_version(museum, again), "2");
            posts[who] += 1;
            thread.push(text);
            thread.sort();
        }
        assert_eq!(key_pair(museum, &alice), pair);
        assert_eq!(key_pair(museum, &bob), bobs_pair);
        assert_eq!(key_version(museum, &alice), "2");
        assert_eq!(key_version(museum, &bob), "2");
        assert_eq!([shares_of(museum, &alice), shares_of(museum, &bob)], shares);
        assert_eq!(stored_messages(museum, &kept[1..]), stored_back_then);
        Ok(())
    })
}
