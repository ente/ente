use ente_space::{OpenSpaceLinkCtxInput, SpaceLinkCtx};

use super::*;

async fn link_visitor(
    museum: &Museum,
    slug: &str,
    access_key: &str,
) -> ente_space::Result<SpaceLinkCtx> {
    SpaceLinkCtx::open(OpenSpaceLinkCtxInput {
        base_url: museum.endpoint().to_owned(),
        space_slug: slug.to_owned(),
        access_key: access_key.to_owned(),
        user_agent: None,
        client_package: None,
        client_version: None,
    })
    .await
}

#[test]
fn what_was_there_before_stays_readable_and_strangers_stay_out() -> TestResult {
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
        let old_post = before.post_as_main("old").await;
        bob.tab()
            .create_comment(
                &bob.space_id,
                &alice.space_id,
                old_post,
                "bob-before",
                None,
                "before",
            )
            .await?;
        let replaced_link = before.get_or_create_space_link(&alice.space_id).await?;
        let link = before.rotate_space_link(&alice.space_id).await?;
        for person in [&alice, &bob, &carol] {
            person.gets_a_key_pair().await;
        }

        let alice_tab = alice.opens_after_the_switch().await;
        let new_post = alice_tab.post("new").await;
        alice_tab
            .update_post_caption(&alice.space_id, old_post, Some(b"edited"))
            .await?;
        carol
            .tab()
            .create_comment(
                &carol.space_id,
                &alice.space_id,
                old_post,
                "carol-after",
                Some("bob-before"),
                "after",
            )
            .await?;
        alice_tab
            .set_comment_reaction(
                &alice.space_id,
                &alice.space_id,
                old_post,
                "bob-before",
                Some("🎉"),
            )
            .await?;
        bob.tab()
            .create_comment(
                &bob.space_id,
                &alice.space_id,
                new_post,
                "bob-new",
                None,
                "on new",
            )
            .await?;

        for reader in [&alice, &bob, &carol, &dan] {
            assert_eq!(
                reader.tab().comments_on(&alice, old_post).await,
                ["after", "before🎉"]
            );
            let tab = reader.tab();
            assert_eq!(tab.photo_of(&alice, old_post).await, Some(photo("old")));
            let post = tab.get_post(&alice.space_id, old_post, Some(&reader.space_id));
            assert_eq!(post.await?.content?.caption.as_deref(), Some("edited"));
        }
        for reader in [&alice, &bob, &carol] {
            assert_eq!(reader.tab().comments_on(&alice, new_post).await, ["on new"]);
            assert_eq!(
                reader.tab().photo_of(&alice, new_post).await,
                Some(photo("new"))
            );
        }
        assert_eq!(dan.tab().posts_of(&alice).await, [false, true]);
        let activity = bob
            .tab()
            .list_notifications(&bob.space_id, None, None)
            .await?;
        let from_alice = activity.items.iter().flat_map(|item| &item.actors);
        let names: Vec<_> = from_alice
            .filter(|actor| actor.space_id == alice.space_id)
            .map(|actor| matches!(actor.profile, Ok(Some(_))))
            .collect();
        assert_eq!(names, [true, true]);

        assert_eq!(
            bob.tab().image_of(&alice, "avatar").await,
            Some(photo("avatar"))
        );
        let renamed = space::profile_payload("alice b", "");
        alice_tab
            .update_space_profile(&alice.space_id, &renamed, None, false)
            .await?;
        assert_eq!(bob.tab().name_of(&alice).await.as_deref(), Some("alice b"));
        assert_eq!(
            bob.tab().image_of(&alice, "avatar").await,
            Some(photo("avatar"))
        );
        assert_eq!(
            alice.tab().image_of(&alice, "avatar").await,
            Some(photo("avatar"))
        );

        let eve_tab = eve.opens_after_the_switch().await;
        let profile =
            eve_tab.get_space_profile_for_display(&alice.space_id, Some(&eve.space_id), None);
        assert!(matches!(profile.await, Err(Error::Http(_))));
        let page = eve_tab.list_posts(&alice.space_id, Some(&eve.space_id), None, None);
        assert!(matches!(page.await, Err(Error::Http(_))));
        let post = eve_tab.get_post(&alice.space_id, new_post, Some(&eve.space_id));
        assert!(matches!(post.await, Err(Error::Http(_))));
        let discussion = eve_tab.list_comments(&eve.space_id, &alice.space_id, old_post, None);
        assert!(matches!(discussion.await, Err(Error::Http(_))));

        let previous = link_visitor(museum, &replaced_link.space_slug, &replaced_link.access_key);
        assert!(matches!(previous.await, Err(Error::Http(_))));
        let mistyped: String = link.access_key.chars().rev().collect();
        let wrong_key = link_visitor(museum, &link.space_slug, &mistyped);
        assert!(matches!(wrong_key.await, Err(Error::Http(_))));
        let visitor = link_visitor(museum, &link.space_slug, &link.access_key).await?;
        let name = visitor
            .profile()
            .profile
            .as_ref()
            .unwrap()
            .display_name
            .as_deref();
        assert_eq!(name, Some("alice b"));
        let posts = visitor.list_posts().await?;
        let mut photos = Vec::new();
        for post in posts.items {
            let asset = &post.content?.photos[0].asset;
            photos.push(visitor.download_post_asset(asset).await?);
        }
        assert_eq!(photos, [photo("new"), photo("old")]);
        Ok(())
    })
}
