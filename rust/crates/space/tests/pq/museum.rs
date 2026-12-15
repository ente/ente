use super::*;

async fn body(tab: &Tab, path: &str) -> String {
    let response = tab.api().get(path).send().await.unwrap();
    response.error_for_status().unwrap().text().await.unwrap()
}

async fn put_reaction(tab: &Tab, message_id: &str, sender: usize, recipient: usize) -> u16 {
    let path = format!("/spaces/{}/messages/{message_id}/reaction", tab.space_id);
    let request = tab.api().put(&path).json(&serde_json::json!({
        "senderEncryptedReaction": b64::encode(&vec![7; sender]),
        "recipientEncryptedReaction": b64::encode(&vec![7; recipient]),
    }));
    request.send().await.unwrap().status()
}

#[test]
fn museum_keeps_the_first_key_pair_and_takes_it_only_from_the_owner() -> TestResult {
    with_museum(async |museum| {
        let alice = Person::from_main(museum, "alice").await;
        let bob = Person::from_main(museum, "bob").await;
        befriend_as_main(&alice, &bob).await;
        let post = alice.tab().post_as_main("old").await;
        assert_eq!(key_pair(museum, &alice), "|");

        let mut bob_on_alices_space = bob.tab();
        bob_on_alices_space.space_id = alice.space_id.clone();
        let pair = hpke::SecretKey::generate();
        assert_ne!(bob_on_alices_space.put_key_pair(&pair).await.0, 200);
        let mut session = alice.session.clone();
        session.space_session_token = None;
        let signed_out = Tab {
            ctx: AccountSpaceCtx::open(session)?,
            space_id: alice.space_id.clone(),
        };
        assert_eq!(signed_out.put_key_pair(&pair).await.0, 401);
        let path = format!("/spaces/{}/pq-key", alice.space_id);
        let public = b64::encode(pair.public_key().as_bytes());
        let secret = b64::encode(&[0; 72]);
        for invalid in [
            serde_json::json!({ "pqPublicKey": public }),
            serde_json::json!({ "pqEncryptedSecretKey": secret }),
            serde_json::json!({ "pqPublicKey": "not base64", "pqEncryptedSecretKey": secret }),
            serde_json::json!({ "pqPublicKey": "AAAA", "pqEncryptedSecretKey": secret }),
            serde_json::json!({ "pqPublicKey": public, "pqEncryptedSecretKey": "AAAA" }),
        ] {
            let request = alice.tab().api().put(&path).json(&invalid);
            assert_eq!(request.send().await?.status(), 400);
        }
        assert_eq!(key_pair(museum, &alice), "|");

        let (status, first) = alice.tab().put_key_pair(&pair).await;
        assert_eq!(status, 200);
        let saved = key_pair(museum, &alice);
        let another = hpke::SecretKey::generate();
        assert_eq!(alice.tab().put_key_pair(&another).await.0, 200);
        assert_eq!(key_pair(museum, &alice), saved);
        let seen = bob.tab().lookup_space_by_slug(&alice.slug).await?;
        assert_eq!(seen.pq_public_key, first);
        bob.gets_a_key_pair().await;
        let message = bob.tab().messages(&alice, "hello").await;
        assert_eq!(message_sizes(museum, &message), PQ_MESSAGE);
        assert_eq!(alice.tab().thread_with(&bob).await, ["hello"]);

        let bob_tab = bob.tab();
        let own = body(&bob_tab, "/account/space").await;
        assert!(own.contains("pqEncryptedSecretKey"));
        let about_alice = [
            format!("/space/public/by-slug/{}", alice.slug),
            format!("/spaces/{}/friends", bob.space_id),
            format!("/spaces/{}/friends/shares", bob.space_id),
            format!(
                "/spaces/{}/posts/{post}?viewerSpaceId={}",
                alice.space_id, bob.space_id
            ),
        ];
        for path in about_alice {
            let answer = body(&bob_tab, &path).await;
            assert!(answer.contains(&alice.space_id), "{path}");
            assert!(!answer.contains("ncryptedSecretKey"), "{path}");
        }

        let alice_tab = alice.tab();
        assert_eq!(put_reaction(&alice_tab, &message, 304, 1392).await, 400);
        assert_eq!(put_reaction(&alice_tab, &message, 1392, 304).await, 400);
        assert_eq!(put_reaction(&alice_tab, &message, 305, 305).await, 400);
        assert_eq!(put_reaction(&alice_tab, &message, 1393, 1393).await, 400);
        assert_eq!(message_sizes(museum, &message), PQ_MESSAGE);
        assert_eq!(put_reaction(&alice_tab, &message, 304, 304).await, 200);
        assert_eq!(put_reaction(&alice_tab, &message, 1392, 1392).await, 200);

        let roll_back = include_str!("../../../../../server/migrations/178_space_pq_keys.down.sql");
        assert!(museum.execute_sql(roll_back).is_err());
        assert_eq!(key_pair(museum, &alice), saved);
        Ok(())
    })
}

#[test]
fn rolling_the_migration_back_and_forward_leaves_space_working() -> TestResult {
    with_museum(async |museum| {
        let alice = Person::from_main(museum, "alice").await;
        let bob = Person::from_main(museum, "bob").await;
        befriend_as_main(&alice, &bob).await;
        alice.tab().post_as_main("old").await;
        let message = alice.tab().messages_as_main(&bob, "from before").await;
        bob.tab().reacts_as_main(&alice, &message, "👍").await;
        let stored =
            "SELECT md5(string_agg(m::text, ',' ORDER BY message_id)) FROM space_messages m";
        let before = sql(museum, stored);

        museum.execute_sql(include_str!(
            "../../../../../server/migrations/178_space_pq_keys.down.sql"
        ))?;
        museum.execute_sql(include_str!(
            "../../../../../server/migrations/178_space_pq_keys.up.sql"
        ))?;
        assert_eq!(sql(museum, stored), before);
        bob.gets_a_key_pair().await;
        alice.opens_after_the_switch().await.post("new").await;
        assert_eq!(bob.tab().posts_of(&alice).await, [true, true]);
        assert_eq!(bob.tab().thread_with(&alice).await, ["from before👍"]);
        Ok(())
    })
}

async fn post_json(tab: &Tab, path: &str, body: serde_json::Value) -> u16 {
    let request = tab.api().post(path).json(&body);
    request.send().await.unwrap().status()
}

async fn send_with_keys(tab: &Tab, to: &Person, sender: usize, recipient: usize) -> u16 {
    let path = format!("/spaces/{}/friends/{}/messages", tab.space_id, to.space_id);
    let body = serde_json::json!({
        "messageCipher": b64::encode(&[7; 60]),
        "senderEncryptedMessageKey": b64::encode(&vec![7; sender]),
        "recipientEncryptedMessageKey": b64::encode(&vec![7; recipient]),
    });
    post_json(tab, &path, body).await
}

async fn change_key_as_main(tab: &Tab, link: serde_json::Value) -> u16 {
    let root_key = tab.space_root_key();
    let current = tab.resolve_owned_space_key(&tab.space_id).await;
    let next = Key::generate();
    let mut body = serde_json::json!({
        "keyVersion": 1,
        "rootWrappedSpaceKey": lock(root_key, next.as_bytes()),
        "wrappedPrevKey": lock(next.as_bytes(), &current.unwrap().unwrap()),
        "encryptedProfile": lock(next.as_bytes(), b"{}"),
    });
    body.as_object_mut()
        .unwrap()
        .extend(link.as_object().unwrap().clone());
    post_json(tab, &format!("/spaces/{}/rotate", tab.space_id), body).await
}

async fn send_copies(tab: &Tab, key_version: i32, to: &[(&Person, usize)]) -> u16 {
    let shares: Vec<_> = to
        .iter()
        .map(|(friend, size)| {
            serde_json::json!({
                "friendSpaceId": friend.space_id,
                "friendSealedSpaceKey": b64::encode(&vec![7; *size]),
            })
        })
        .collect();
    let path = format!("/spaces/{}/friends/shares/refresh", tab.space_id);
    let body = serde_json::json!({ "keyVersion": key_version, "shares": shares });
    post_json(tab, &path, body).await
}

async fn link_visitor(
    museum: &Museum,
    link: &ente_space::CreatedSpaceLink,
) -> ente_space::Result<ente_space::SpaceLinkCtx> {
    ente_space::SpaceLinkCtx::open(ente_space::OpenSpaceLinkCtxInput {
        base_url: museum.endpoint().to_owned(),
        space_slug: link.space_slug.clone(),
        access_key: link.access_key.clone(),
        user_agent: None,
        client_package: None,
        client_version: None,
    })
    .await
}

#[test]
fn museum_refuses_stale_and_oversized_writes_and_keeps_what_it_has() -> TestResult {
    with_museum(async |museum| {
        let alice = Person::from_main(museum, "alice").await;
        let bob = Person::from_main(museum, "bob").await;
        let carol = Person::from_main(museum, "carol").await;
        let dave = Person::from_main(museum, "dave").await;
        befriend_as_main(&alice, &bob).await;
        befriend_as_main(&alice, &carol).await;
        alice.tab().post_as_main("old").await;
        alice.gets_a_key_pair().await;
        bob.gets_a_key_pair().await;
        carol.gets_a_key_pair().await;

        let lookup = format!("{}/space/public/by-slug/{}", museum.endpoint(), alice.slug);
        let answer = ente_core::http::Http::new()?.get(&lookup).send().await?;
        let signed_out = answer.error_for_status()?.text().await?;
        assert!(signed_out.contains("pqPublicKey"));
        assert!(!signed_out.contains("ncryptedSecretKey"));
        assert!(!signed_out.contains("rootWrappedSpaceKey"));

        let tab = alice.tab();
        assert_eq!(send_with_keys(&tab, &bob, 1169, 1169).await, 400);
        assert_eq!(send_with_keys(&tab, &bob, 80, 80).await, 200);
        assert_eq!(send_with_keys(&tab, &bob, 1168, 1168).await, 200);

        let link = tab.get_or_create_space_link(&alice.space_id).await?;
        let wrong_link = serde_json::json!({
            "expectedLinkId": 987654321,
            "linkEncryptedSpaceKey": lock(tab.space_root_key(), b"key"),
        });
        assert_ne!(change_key_as_main(&tab, wrong_link).await, 200);
        assert_eq!(key_version(museum, &alice), "1");

        let after = alice.opens_after_the_switch().await;
        after.post("new").await;
        assert_eq!(key_version(museum, &alice), "2");
        let copies = [share(museum, &alice, &bob), share(museum, &alice, &carol)];
        assert!(has_share(museum, &alice, &bob, 2, PQ_SHARE));
        let from_version_one = serde_json::json!({});
        assert_eq!(change_key_as_main(&tab, from_version_one).await, 400);
        assert_eq!(key_version(museum, &alice), "2");

        after
            .unfriend_by_space(&alice.space_id, &carol.space_id)
            .await?;
        let to_someone_gone = [(&bob, PQ_SHARE), (&carol, PQ_SHARE)];
        assert_eq!(send_copies(&after, 2, &to_someone_gone).await, 400);
        let to_a_stranger = [(&bob, PQ_SHARE), (&dave, PQ_SHARE)];
        assert_eq!(send_copies(&after, 2, &to_a_stranger).await, 400);
        assert_eq!(send_copies(&after, 1, &[(&bob, TODAYS_SHARE)]).await, 400);
        assert_eq!(send_copies(&after, 3, &[(&bob, PQ_SHARE)]).await, 400);
        assert_eq!(share(museum, &alice, &bob), copies[0]);
        assert_eq!(share(museum, &alice, &carol), "");
        assert_eq!(share(museum, &alice, &dave), "");

        let visitor = link_visitor(museum, &link).await?;
        assert_eq!(visitor.list_posts().await?.items.len(), 2);
        assert_eq!(bob.tab().posts_of(&alice).await, [true, true]);

        let dave_tab = dave.tab();
        let daves_link = dave_tab.get_or_create_space_link(&dave.space_id).await?;
        let without_the_link = serde_json::json!({});
        assert_eq!(change_key_as_main(&dave_tab, without_the_link).await, 200);
        let visitor = link_visitor(museum, &daves_link).await;
        assert!(matches!(visitor, Err(Error::Http(_))));
        Ok(())
    })
}
