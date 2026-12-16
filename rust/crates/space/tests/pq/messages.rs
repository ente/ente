use super::*;

const FAMILY: &str = "👨‍👩‍👧‍👦";
const TODAYS_MESSAGE: &str = "80|80|0|0";

#[test]
fn messages_and_emoji_use_pq_only_when_both_people_have_a_key_pair() -> TestResult {
    with_museum(async |museum| {
        let alice = Person::from_main(museum, "alice").await;
        let bob = Person::from_main(museum, "bob").await;
        let carol = Person::from_main(museum, "carol").await;
        let dave = Person::from_main(museum, "dave").await;
        befriend_as_main(&alice, &bob).await;
        befriend_as_main(&alice, &carol).await;
        befriend_as_main(&alice, &dave).await;
        let post = alice.tab().post_as_main("old").await;
        let long = "é".repeat(1000);

        let neither = alice.tab().messages_as_main(&bob, "neither").await;
        bob.tab().reacts_as_main(&alice, &neither, "👍").await;
        assert_eq!(message_sizes(museum, &neither), TODAYS_MESSAGE_AND_EMOJI);
        assert_eq!(key_pair(museum, &alice), "|");

        let only_alice = alice.tab().messages(&bob, "only alice").await;
        assert!(has_key_pair(museum, &alice));
        bob.tab().reacts_as_main(&alice, &only_alice, "🎉").await;
        assert_eq!(message_sizes(museum, &only_alice), TODAYS_MESSAGE_AND_EMOJI);
        let only_alice_back = bob.tab().messages_as_main(&alice, "only alice, back").await;
        alice.tab().reacts(&bob, &only_alice_back, Some("🎉")).await;
        let sizes = message_sizes(museum, &only_alice_back);
        assert_eq!(sizes, TODAYS_MESSAGE_AND_EMOJI);
        let deleted = alice.tab().messages(&bob, "deleted").await;
        let liked = alice.tab().messages(&bob, "liked").await;
        bob.tab().like_message(&bob.space_id, &liked, true).await?;
        let todays_long = alice.tab().messages(&carol, &long).await;
        carol
            .tab()
            .reacts_as_main(&alice, &todays_long, FAMILY)
            .await;
        assert_eq!(
            message_sizes(museum, &todays_long),
            TODAYS_MESSAGE_AND_EMOJI
        );
        assert_eq!(
            carol.tab().thread_with(&alice).await,
            [format!("{long}{FAMILY}")]
        );

        let open_since_before = alice.tab();
        open_since_before.thread_with(&bob).await;
        bob.gets_a_key_pair().await;
        let both = alice.tab().messages(&bob, "both").await;
        bob.tab().reacts(&alice, &both, Some("👍")).await;
        assert_eq!(message_sizes(museum, &both), PQ_MESSAGE_AND_EMOJI);
        let both_back = bob.tab().messages(&alice, &long).await;
        alice.tab().reacts(&bob, &both_back, Some(FAMILY)).await;
        assert_eq!(message_sizes(museum, &both_back), PQ_MESSAGE_AND_EMOJI);
        let from_open_tab = open_since_before
            .messages(&bob, "from a tab left open")
            .await;
        assert_eq!(message_sizes(museum, &from_open_tab), PQ_MESSAGE);

        bob.tab().reacts(&alice, &neither, Some("🔥")).await;
        assert_eq!(message_sizes(museum, &neither), "80|80|1392|1392");
        bob.tab().reacts(&alice, &both, Some("😂")).await;
        assert!(
            alice
                .tab()
                .thread_with(&bob)
                .await
                .contains(&"both😂".to_owned())
        );
        bob.tab().reacts(&alice, &both, None).await;
        assert_eq!(message_sizes(museum, &both), PQ_MESSAGE);

        let alice_tab = alice.tab();
        let reply = alice_tab
            .reply_to_message(&alice.space_id, &bob.space_id, &only_alice_back, "reply")
            .await?;
        assert_eq!(message_sizes(museum, &reply.message_id), PQ_MESSAGE);
        let about_post = bob
            .tab()
            .reply_to_post(&bob.space_id, &alice.space_id, post, "nice photo", None)
            .await?;
        assert_eq!(message_sizes(museum, &about_post.message_id), PQ_MESSAGE);
        alice_tab.delete_message(&alice.space_id, &deleted).await?;

        let mut thread = [
            "neither🔥".to_owned(),
            "only alice🎉".to_owned(),
            "only alice, back🎉".to_owned(),
            "liked❤️".to_owned(),
            "both".to_owned(),
            format!("{long}{FAMILY}"),
            "from a tab left open".to_owned(),
            "reply".to_owned(),
            "nice photo".to_owned(),
        ];
        thread.sort();
        assert_eq!(alice.tab().thread_with(&bob).await, thread);
        assert_eq!(bob.tab().thread_with(&alice).await, thread);
        assert_eq!(open_since_before.thread_with(&bob).await, thread);
        let inbox = bob.tab().list_conversations(&bob.space_id).await?;
        let latest = &inbox.chat_summaries[&alice.space_id].latest_activity;
        assert!(matches!(latest.content, Ok(Some(_))));

        alice.opens_after_the_switch().await;
        bob.opens_after_the_switch().await;
        assert_eq!(alice.tab().thread_with(&bob).await, thread);
        assert_eq!(bob.tab().thread_with(&alice).await, thread);
        let after = bob.tab().messages(&alice, "after").await;
        alice.tab().reacts(&bob, &after, Some("👍")).await;
        assert_eq!(message_sizes(museum, &after), PQ_MESSAGE_AND_EMOJI);
        let to_carol = alice.tab().messages(&carol, "after").await;
        assert_eq!(message_sizes(museum, &to_carol), TODAYS_MESSAGE);
        let with_carol = ["after".to_owned(), format!("{long}{FAMILY}")];
        assert_eq!(carol.tab().thread_with(&alice).await, with_carol);

        assert_eq!(key_pair(museum, &carol), "|");
        carol.tab().reacts(&alice, &to_carol, Some("👍")).await;
        assert!(has_key_pair(museum, &carol));
        assert_eq!(message_sizes(museum, &to_carol), "80|80|1392|1392");
        assert_eq!(key_pair(museum, &dave), "|");
        let from_dave = dave.tab().messages(&alice, "from dave").await;
        assert!(has_key_pair(museum, &dave));
        assert_eq!(message_sizes(museum, &from_dave), PQ_MESSAGE);
        assert_eq!(alice.tab().thread_with(&dave).await, ["from dave"]);
        assert_eq!(dave.tab().thread_with(&alice).await, ["from dave"]);
        let with_carol = ["after👍".to_owned(), format!("{long}{FAMILY}")];
        assert_eq!(alice.tab().thread_with(&carol).await, with_carol);
        assert_eq!(carol.tab().thread_with(&alice).await, with_carol);
        Ok(())
    })
}
