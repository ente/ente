use super::*;

async fn two_photos(tab: &Tab, caption: &str) -> i64 {
    let photos = ["a", "b"].map(|side| PostPhotoInput {
        bytes: photo(&format!("{caption} {side}")),
        options: photo_options(),
        video: None,
    });
    tab.create_photo_post(&tab.space_id, photos.into_iter(), Some(caption))
        .await
        .unwrap()
        .post_id
}

async fn both_photos(tab: &Tab, owner: &Person, post_id: i64) -> Vec<Vec<u8>> {
    let post = tab
        .get_post(&owner.space_id, post_id, Some(&tab.space_id))
        .await
        .unwrap();
    let mut photos = Vec::new();
    for photo in post.content.unwrap().photos {
        let viewer = Some(tab.space_id.as_str());
        photos.push(tab.download_post_asset(&photo.asset, viewer).await.unwrap());
    }
    photos
}

#[test]
fn a_friend_given_the_new_key_still_opens_everything_from_before() -> TestResult {
    with_museum(async |museum| {
        let alice = Person::from_main(museum, "alice").await;
        let bob = Person::from_main(museum, "bob").await;
        let carol = Person::from_main(museum, "carol").await;
        let dan = Person::from_main(museum, "dan").await;
        let eve = Person::from_main(museum, "eve").await;
        for friend in [&bob, &carol, &dan] {
            befriend_as_main(&alice, friend).await;
        }
        let before = alice.tab();
        let profile = space::profile_payload("alice", "");
        before
            .update_space_profile_with_avatar(&alice.space_id, &profile, &photo("avatar"))
            .await?;
        before
            .update_space_profile_with_cover(&alice.space_id, &profile, &photo("cover"))
            .await?;
        let first = before.post_as_main("first").await;
        bob.tab()
            .comments(&alice, first, "bob-before", "before")
            .await;
        bob.gets_a_key_pair().await;
        carol.gets_a_key_pair().await;
        let dans_copy = share(museum, &alice, &dan);

        let alice_tab = alice.opens_after_the_switch().await;
        let second = two_photos(&alice_tab, "second").await;
        assert_eq!(post_key_version(museum, second), "2");
        alice_tab.rotate_space_key(&alice.space_id, None).await?;
        let alice_tab = alice.opens_after_the_switch().await;
        let third = two_photos(&alice_tab, "third").await;
        assert_eq!(post_key_version(museum, third), "3");
        assert_eq!(key_version(museum, &alice), "3");
        assert!(has_share(museum, &alice, &bob, 3, PQ_SHARE));
        assert!(has_share(museum, &alice, &carol, 3, PQ_SHARE));
        assert_eq!(share(museum, &alice, &dan), dans_copy);

        let second_photos = [photo("second a"), photo("second b")];
        let third_photos = [photo("third a"), photo("third b")];
        for reader in [&alice, &bob, &carol] {
            let device = reader.signs_in_on_a_new_device(museum).await;
            assert_eq!(device.posts_of(&alice).await, [true; 3]);
            assert_eq!(device.photo_of(&alice, first).await, Some(photo("first")));
            assert_eq!(both_photos(&device, &alice, second).await, second_photos);
            assert_eq!(both_photos(&device, &alice, third).await, third_photos);
            assert_eq!(device.comments_on(&alice, first).await, ["before"]);
            assert_eq!(
                device.image_of(&alice, "avatar").await,
                Some(photo("avatar"))
            );
            assert_eq!(device.image_of(&alice, "cover").await, Some(photo("cover")));
            assert_eq!(device.name_of(&alice).await.as_deref(), Some("alice"));
        }

        let dan_tab = dan.signs_in_on_a_new_device(museum).await;
        assert_eq!(dan_tab.posts_of(&alice).await, [false, false, true]);
        assert_eq!(dan_tab.photo_of(&alice, first).await, Some(photo("first")));
        assert_eq!(dan_tab.name_of(&alice).await, None);
        dan_tab
            .comments(&alice, first, "dan-after", "from dan")
            .await;
        let carol_tab = carol.tab();
        carol_tab
            .comments(&alice, third, "carol-new", "on third")
            .await;
        carol_tab.like_post(&carol.space_id, third, true).await?;
        alice_tab
            .set_comment_reaction(
                &alice.space_id,
                &alice.space_id,
                third,
                "carol-new",
                Some("🎉"),
            )
            .await?;
        for reader in [&alice, &bob, &carol, &dan] {
            let seen = reader.tab().comments_on(&alice, first).await;
            assert_eq!(seen, ["before", "from dan"]);
        }
        for reader in [&alice, &bob, &carol] {
            let seen = reader.tab().comments_on(&alice, third).await;
            assert_eq!(seen, ["on third🎉"]);
        }
        let likes = alice_tab.list_post_likes(&alice.space_id, third).await?;
        assert_eq!(likes.len(), 1);
        assert_eq!(likes[0].space_id, carol.space_id);

        let renamed = space::profile_payload("alice b", "");
        alice_tab
            .update_space_profile_with_avatar(&alice.space_id, &renamed, &photo("new avatar"))
            .await?;
        alice_tab
            .update_space_profile_with_cover(&alice.space_id, &renamed, &photo("new cover"))
            .await?;
        let bob_tab = bob.tab();
        assert_eq!(bob_tab.name_of(&alice).await.as_deref(), Some("alice b"));
        let avatar = bob_tab.image_of(&alice, "avatar").await;
        assert_eq!(avatar, Some(photo("new avatar")));
        let cover = bob_tab.image_of(&alice, "cover").await;
        assert_eq!(cover, Some(photo("new cover")));
        assert_eq!(dan.tab().name_of(&alice).await, None);

        let eve_tab = eve.opens_after_the_switch().await;
        let viewer = Some(eve.space_id.as_str());
        let post = eve_tab.get_post(&alice.space_id, first, viewer);
        assert!(matches!(post.await, Err(Error::Http(_))));
        let versions = eve_tab.list_space_key_versions(&alice.space_id, viewer);
        assert!(matches!(versions.await, Err(Error::Http(_))));
        let mut session = eve.session.clone();
        session.space_session_token = None;
        let signed_out = AccountSpaceCtx::open(session)?;
        let post = signed_out.get_post(&alice.space_id, first, None);
        assert!(matches!(post.await, Err(Error::Http(_))));
        assert_eq!(eve_tab.requests(&alice).await?, "requested");
        assert_eq!(alice_tab.accepts(&eve).await?, "friend");
        let eve_device = eve.signs_in_on_a_new_device(museum).await;
        assert_eq!(eve_device.posts_of(&alice).await, [true; 3]);
        assert_eq!(
            eve_device.photo_of(&alice, first).await,
            Some(photo("first"))
        );
        assert_eq!(
            both_photos(&eve_device, &alice, second).await,
            second_photos
        );
        assert_eq!(
            eve_device.comments_on(&alice, first).await,
            ["before", "from dan"]
        );
        Ok(())
    })
}
