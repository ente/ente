use super::*;

async fn invited_by(museum: &Museum, name: &str, inviter: &Person) -> (Person, Tab) {
    let (account, session, slug) = Person::account(museum, name).await;
    let ctx = AccountSpaceCtx::open(session.clone()).unwrap();
    ctx.upgrade_space_keys().await.unwrap();
    let profile = space::profile_payload(name, "");
    let invite = Some(inviter.space_id.as_str());
    let created = ctx.create_space_with_referrer(&slug, &profile, invite);
    let space_id = created.await.unwrap().space_id;
    let onboarding = Tab {
        ctx,
        space_id: space_id.clone(),
    };
    let person = Person {
        account,
        session,
        space_id,
        slug,
    };
    (person, onboarding)
}

#[test]
fn a_new_person_is_ready_from_the_create_request() -> TestResult {
    with_museum(async |museum| {
        let alice = Person::from_main(museum, "alice").await;
        let alice_tab = alice.opens_after_the_switch().await;
        alice_tab.post("alice").await;

        let (erin, onboarding) = invited_by(museum, "erin", &alice).await;
        let pair = key_pair(museum, &erin);
        assert!(has_key_pair(museum, &erin));
        let saved = onboarding.list_owned_spaces().await?;
        assert!(!saved[0].pq_encrypted_secret_key.is_empty());
        let profile = space::profile_payload("erin", "");
        onboarding
            .update_space_profile_with_avatar(&erin.space_id, &profile, &photo("erin"))
            .await?;
        let submitted_again = erin.tab().create_space(&erin.slug, &profile).await;
        assert!(matches!(submitted_again, Err(Error::SpaceLimitReached)));
        let spaces = format!(
            "SELECT count(*) FROM spaces WHERE owner_id = {}",
            erin.account.user_id
        );
        assert_eq!(sql(museum, &spaces), "1");
        assert_eq!(key_pair(museum, &erin), pair);

        assert_eq!(onboarding.requests(&alice).await?, "requested");
        assert_eq!(alice_tab.accepts(&erin).await?, "friend");
        let hello = alice_tab.messages(&erin, "hello").await;
        assert_eq!(message_sizes(museum, &hello), PQ_MESSAGE);
        assert_eq!(onboarding.thread_with(&alice).await, ["hello"]);
        onboarding.post("erin first").await;
        let new_device = erin.signs_in_on_a_new_device(museum).await;
        let mut thread = vec!["hello"];
        for device in [onboarding, erin.tab(), new_device] {
            device.upgrade_space_keys().await?;
            device.home().await;
            assert_eq!(device.thread_with(&alice).await, thread);
            assert_eq!(device.posts_of(&alice).await, [true]);
            assert_eq!(device.posts_of(&erin).await, [true]);
            assert_eq!(device.name_of(&alice).await.as_deref(), Some("alice"));
            let reply = device.messages(&alice, "hello back").await;
            assert_eq!(message_sizes(museum, &reply), PQ_MESSAGE);
            thread.push("hello back");
        }
        assert_eq!(key_pair(museum, &erin), pair);
        assert_eq!(key_version(museum, &erin), "1");
        let seen = alice.tab();
        assert_eq!(seen.posts_of(&erin).await, [true]);
        assert_eq!(seen.image_of(&erin, "avatar").await, Some(photo("erin")));
        assert_eq!(seen.name_of(&erin).await.as_deref(), Some("erin"));
        assert_eq!(seen.thread_with(&erin).await, thread);

        let frank = Person::from_main(museum, "frank").await;
        frank.tab().post_as_main("frank old").await;
        let (gina, onboarding) = invited_by(museum, "gina", &frank).await;
        onboarding.post("gina first").await;
        let sent = onboarding.requests(&frank).await;
        #[cfg(feature = "pq-cutoff-preview")]
        {
            assert!(matches!(sent, Err(Error::FriendNotReady)));
            frank.opens_after_the_switch().await;
            assert_eq!(gina.tab().requests(&frank).await?, "requested");
        }
        #[cfg(not(feature = "pq-cutoff-preview"))]
        assert_eq!(sent?, "requested");
        assert_eq!(frank.tab().accepts(&gina).await?, "friend");
        assert_eq!(gina.tab().posts_of(&frank).await, [true]);
        assert_eq!(frank.tab().posts_of(&gina).await, [true]);
        assert_eq!(key_version(museum, &gina), "1");
        Ok(())
    })
}
