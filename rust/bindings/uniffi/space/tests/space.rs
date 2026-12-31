#![cfg(test)]
#![cfg(feature = "museum")]

use std::{
    fs,
    sync::{Arc, Mutex},
};

use accounts::{AccountStorage, RustLoginStore, StorageError};
use ente_core::{b64, crypto::hpke};
use ente_test_support::{HARDCODED_OTT, Museum, TestResult};
use image::{ExtendedColorType, codecs::jpeg::JpegEncoder};
use space::{
    AvatarChange, FriendState, NewPhoto, NewVideo, PushPlatform, SpaceError, SpaceLogin,
    decrypt_space_notification, generate_push_key, placeholder, space_remove, space_restore,
    space_sign_in,
};
use tempfile::TempDir;
use uuid::Uuid;

#[derive(Default)]
struct Memory {
    vault: Mutex<Option<Vec<u8>>>,
    key: Mutex<Option<Vec<u8>>>,
}

impl AccountStorage for Memory {
    fn read_vault(&self) -> Result<Option<Vec<u8>>, StorageError> {
        Ok(self.vault.lock().unwrap().clone())
    }

    fn write_vault(&self, bytes: Vec<u8>) -> Result<(), StorageError> {
        *self.vault.lock().unwrap() = Some(bytes);
        Ok(())
    }

    fn read_key(&self) -> Result<Option<Vec<u8>>, StorageError> {
        Ok(self.key.lock().unwrap().clone())
    }

    fn write_key(&self, bytes: Vec<u8>) -> Result<(), StorageError> {
        *self.key.lock().unwrap() = Some(bytes);
        Ok(())
    }
}

struct Device {
    logins: Arc<RustLoginStore>,
    folder: TempDir,
}

impl Device {
    fn new() -> Self {
        Self {
            logins: RustLoginStore::new(
                "io.ente.space".into(),
                "test".into(),
                "ente://passkey".into(),
                Arc::new(Memory::default()),
            ),
            folder: tempfile::tempdir().unwrap(),
        }
    }

    fn root(&self) -> String {
        self.folder.path().to_str().unwrap().into()
    }

    async fn sign_up(&self, email: &str, server: &str) -> String {
        let flow = self.logins.auth_flow();
        flow.signup(email.into(), Some(server.into()))
            .await
            .unwrap();
        flow.submit_code(HARDCODED_OTT.into()).await.unwrap();
        flow.submit_password("password".into()).await.unwrap();
        self.logins.snapshot().unwrap().selected.unwrap()
    }

    async fn open(&self, id: &str) -> Result<Arc<SpaceLogin>, SpaceError> {
        space_sign_in(self.logins.clone(), id.into(), self.root()).await
    }

    fn restore(&self, id: &str) -> Result<Option<Arc<SpaceLogin>>, SpaceError> {
        space_restore(self.logins.clone(), id.into(), self.root())
    }

    async fn revoke_at_server(&self, id: &str) {
        let opened = self
            .logins
            .inner()
            .session(Uuid::parse_str(id).unwrap())
            .unwrap();
        opened
            .session
            .api
            .post("/users/logout")
            .send()
            .await
            .unwrap()
            .error_for_status()
            .unwrap();
    }
}

fn photo_with(shade: u8) -> NewPhoto {
    let mut bytes = Vec::new();
    JpegEncoder::new(&mut bytes)
        .encode(&[shade; 12 * 8 * 3], 12, 8, ExtendedColorType::Rgb8)
        .unwrap();
    NewPhoto {
        bytes,
        width: 12,
        height: 8,
        video: None,
    }
}

fn photo() -> NewPhoto {
    photo_with(45)
}

#[test]
fn account_tokens_restore_and_expire_per_login() -> TestResult {
    Museum::run_async(|server| async move {
        let device = Device::new();
        let first = device.sign_up("otter@example.org", &server).await;
        assert!(device.restore(&first)?.is_none());
        let login = device.open(&first).await?;
        assert!(login.space().await?.is_none());
        assert!(login.username_available("river.otter".into()).await?);
        let profile = login
            .save_profile("Otter".into(), "river.otter".into(), AvatarChange::Keep)
            .await?;
        let renamed = login
            .save_profile(
                "River".into(),
                "riverotter".into(),
                AvatarChange::Replace {
                    picture: photo().bytes,
                },
            )
            .await?;
        assert_eq!(renamed.id, profile.id);
        assert_eq!(renamed.username, "riverotter");
        drop(login);
        let restored = device.restore(&first)?.unwrap();
        let first_avatar = renamed.picture.clone().unwrap();
        assert_eq!(restored.cached_space().as_ref(), Some(&renamed));
        assert_eq!(restored.picture(first_avatar.clone()).await?, photo().bytes);
        let replaced = restored
            .save_profile(
                "River".into(),
                "riverotter".into(),
                AvatarChange::Replace {
                    picture: photo_with(90).bytes,
                },
            )
            .await?;
        let second_avatar = replaced.picture.clone().unwrap();
        assert_ne!(first_avatar, second_avatar);
        assert!(restored.picture(first_avatar).await.is_err());
        assert_eq!(
            restored.picture(second_avatar.clone()).await?,
            photo_with(90).bytes
        );
        let updated = restored
            .save_profile("River".into(), "riverotter".into(), AvatarChange::Remove)
            .await?;
        assert!(updated.picture.is_none());
        assert!(restored.picture(second_avatar.clone()).await.is_err());
        assert!(
            device
                .restore(&first)?
                .unwrap()
                .picture(second_avatar)
                .await
                .is_err()
        );
        let devices = device.logins.devices(first.clone()).await?;
        assert_eq!(devices.len(), 1);
        assert!(devices[0].current);
        let other = device.sign_up("heron@example.org", &server).await;
        assert!(device.restore(&other)?.is_none());
        let second = device.open(&other).await?;
        assert!(second.cached_space().is_none());
        assert!(second.space().await?.is_none());
        space_remove(other.clone(), device.root())?;
        assert!(device.restore(&other)?.is_none());
        assert_eq!(
            device.restore(&first)?.unwrap().cached_space(),
            Some(updated)
        );

        device.revoke_at_server(&first).await;
        assert!(matches!(restored.space().await, Err(SpaceError::SignedOut)));
        assert!(matches!(device.restore(&first), Err(SpaceError::SignedOut)));
        let snapshot = device.logins.snapshot()?;
        assert_eq!(snapshot.selected.as_ref(), Some(&other));
        assert!(
            snapshot
                .logins
                .iter()
                .find(|login| login.id == first)
                .unwrap()
                .paused
        );
        assert!(second.space().await?.is_none());

        device.revoke_at_server(&other).await;
        assert!(matches!(
            device.open(&other).await,
            Err(SpaceError::SignedOut)
        ));
        assert!(
            device
                .logins
                .snapshot()?
                .logins
                .iter()
                .all(|login| login.paused)
        );
        Ok(())
    })
}

#[test]
fn share_with_a_friend_using_saved_accounts() -> TestResult {
    Museum::run_with_env(&[("ENTE_INTERNAL_DISABLE_RATE_LIMIT", "true")], |museum| {
        tokio::runtime::Runtime::new()?.block_on(share(museum))
    })
}

async fn share(museum: &Museum) -> TestResult {
    let device = Device::new();
    let otter = device.sign_up("otter@example.org", museum.endpoint()).await;
    let heron = device.sign_up("heron@example.org", museum.endpoint()).await;
    let a = device.open(&otter).await?;
    let b = device.open(&heron).await?;
    let a_id = a
        .save_profile("River".into(), "river.otter".into(), AvatarChange::Keep)
        .await?
        .id;
    let b_id = b
        .save_profile("Blue".into(), "blue_heron".into(), AvatarChange::Keep)
        .await?
        .id;
    assert_eq!(
        a.add_friend("blue_heron".into()).await?,
        FriendState::Requested
    );
    let sent = a.people().await?.sent.remove(0);
    a.remove_request(sent.id).await?;
    assert!(a.cached_people().unwrap().sent.is_empty());
    assert!(b.people().await?.requests.is_empty());
    a.add_friend("blue_heron".into()).await?;
    let request = b.people().await?.requests.remove(0);
    assert_eq!(request.person.id, a_id);
    b.accept_request(request.id).await?;
    let cached_b = b.cached_people().unwrap();
    assert!(cached_b.requests.is_empty());
    assert_eq!(cached_b.friends[0].person.id, a_id);
    let restored_b = device.restore(&heron)?.unwrap().cached_people().unwrap();
    assert!(restored_b.requests.is_empty());
    assert_eq!(restored_b.friends[0].person.id, a_id);
    let people = a.people().await?;
    assert_eq!(people.friends[0].person.id, b_id);
    assert_eq!(
        device.restore(&otter)?.unwrap().cached_people(),
        Some(people)
    );

    let path = device.folder.path().join("clip.mp4");
    let clip = || NewPhoto {
        video: Some(NewVideo {
            path: path.to_str().unwrap().into(),
            duration_ms: 1000,
        }),
        ..photo()
    };
    fs::write(&path, b"invalid clip")?;
    assert!(matches!(
        a.publish(vec![photo(), clip()], None, "invalid".into())
            .await,
        Err(SpaceError::Invalid)
    ));
    assert_eq!(
        museum
            .query_sql("SELECT count(*) FROM space_temp_objects")?
            .trim(),
        "0"
    );
    let bytes = b"\0\0\0\x18ftypisom\0\0\x02\0isomiso2";
    fs::write(&path, bytes)?;
    assert!(a.own_posts(None).await?.posts.is_empty());
    let publish = || {
        a.publish(
            vec![clip(), photo()],
            Some("  Lake  ".into()),
            "lake".into(),
        )
    };
    let post = publish().await?;
    assert_eq!(post.caption.as_deref(), Some("Lake"));
    assert_eq!(publish().await?, post);
    assert_eq!(a.cached_own_posts().unwrap(), std::slice::from_ref(&post));
    assert!(post.photos[0].video);
    assert!(!post.photos[1].video);
    assert!(placeholder(post.photos[0].thumb_hash.clone().unwrap()).is_some());
    let feed = b.feed(None).await?;
    assert_eq!(feed.posts[0].photos, post.photos);
    b.mark_feed_seen();
    let b = device.restore(&heron)?.unwrap();
    assert!(!b.cached_feed().unwrap()[0].fresh);
    let cover = post.photos[0].picture.clone();
    museum.object_store().interrupt_reads(1);
    assert!(matches!(
        b.picture(cover.clone()).await,
        Err(SpaceError::Network)
    ));
    assert_eq!(b.picture(cover.clone()).await?, photo().bytes);
    let saved = device.folder.path().join("saved.mp4");
    b.save_video(cover.clone(), saved.to_str().unwrap().into())
        .await?;
    assert_eq!(fs::read(saved)?, bytes);

    b.like(a_id.clone(), post.id, true).await?;
    assert!(b.cached_feed().unwrap()[0].liked);
    assert_eq!(a.post(a_id.clone(), post.id).await?.likes, 1);
    b.add_comment(a_id.clone(), post.id, "comment".into(), "Where?".into())
        .await?;
    let comment = a.comments(a_id.clone(), post.id).await?.remove(0);
    assert_eq!(comment.author.id, b_id);
    assert!(comment.can_delete);
    assert!(comment.reactions.is_empty());
    a.react_to_comment(a_id.clone(), post.id, comment.id.clone(), Some("❤️".into()))
        .await?;
    b.react_to_comment(a_id.clone(), post.id, comment.id.clone(), Some("👍".into()))
        .await?;
    let a_reactions = a.comments(a_id.clone(), post.id).await?.remove(0).reactions;
    let b_reactions = b.comments(a_id.clone(), post.id).await?.remove(0).reactions;
    assert_eq!(a_reactions.len(), 2);
    assert_eq!(b_reactions.len(), 2);
    let a_own = a_reactions.iter().find(|r| r.actor.id == a_id).unwrap();
    assert_eq!(a_own.emoji, "❤️");
    assert!(a_own.mine);
    let a_friend = a_reactions.iter().find(|r| r.actor.id == b_id).unwrap();
    assert_eq!(a_friend.emoji, "👍");
    assert!(!a_friend.mine);
    assert_eq!(a_friend.actor.name.as_deref(), Some("Blue"));
    let b_own = b_reactions.iter().find(|r| r.actor.id == b_id).unwrap();
    assert_eq!(b_own.emoji, "👍");
    assert!(b_own.mine);
    let b_friend = b_reactions.iter().find(|r| r.actor.id == a_id).unwrap();
    assert_eq!(b_friend.emoji, "❤️");
    assert!(!b_friend.mine);
    assert_eq!(b_friend.actor.name.as_deref(), Some("River"));
    a.react_to_comment(a_id.clone(), post.id, comment.id.clone(), Some("😂".into()))
        .await?;
    let switched = a.comments(a_id.clone(), post.id).await?.remove(0).reactions;
    assert_eq!(switched.len(), 2);
    assert_eq!(
        switched.iter().find(|r| r.actor.id == a_id).unwrap().emoji,
        "😂"
    );
    assert!(
        b.remove_comment_reaction(post.id, comment.id.clone(), a_id.clone())
            .await
            .is_err()
    );
    let after_denied = a.comments(a_id.clone(), post.id).await?.remove(0).reactions;
    assert_eq!(after_denied.len(), 2);
    assert_eq!(
        after_denied
            .iter()
            .find(|r| r.actor.id == a_id)
            .unwrap()
            .emoji,
        "😂"
    );
    a.react_to_comment(a_id.clone(), post.id, comment.id.clone(), None)
        .await?;
    let cleared = a.comments(a_id.clone(), post.id).await?.remove(0).reactions;
    assert_eq!(cleared.len(), 1);
    assert_eq!(cleared[0].actor.id, b_id);
    assert_eq!(cleared[0].emoji, "👍");
    a.remove_comment_reaction(post.id, comment.id.clone(), b_id.clone())
        .await?;
    assert!(
        a.comments(a_id.clone(), post.id)
            .await?
            .remove(0)
            .reactions
            .is_empty()
    );
    assert!(
        b.comments(a_id.clone(), post.id)
            .await?
            .remove(0)
            .reactions
            .is_empty()
    );
    a.delete_comment(post.id, comment.id).await?;
    assert!(b.comments(a_id.clone(), post.id).await?.is_empty());
    let reply = b
        .reply_to_post(a_id.clone(), post.id, Some(cover.clone()), "Nice!".into())
        .await?;
    let received = a.messages(b_id.clone(), None).await?.messages.remove(0);
    assert_eq!(received.id, reply.id);
    assert_eq!(received.quote.unwrap().picture, Some(cover.clone()));
    a.react(b_id.clone(), received.id.clone(), Some("👍".into()))
        .await?;
    assert_eq!(
        b.messages(a_id.clone(), None)
            .await?
            .messages
            .iter()
            .find(|message| message.id == reply.id)
            .unwrap()
            .reaction
            .as_deref(),
        Some("👍")
    );
    let b_people = b.people().await?;
    assert!(!b_people.friends[0].unread);
    assert_eq!(
        b_people.friends[0]
            .last
            .as_ref()
            .and_then(|last| last.reaction.as_deref()),
        Some("👍")
    );
    a.react(b_id.clone(), received.id.clone(), Some("❤️".into()))
        .await?;
    assert_eq!(
        b.messages(a_id.clone(), None)
            .await?
            .messages
            .iter()
            .find(|message| message.id == reply.id)
            .unwrap()
            .reaction
            .as_deref(),
        Some("❤️")
    );
    a.react(b_id.clone(), received.id, None).await?;
    assert!(
        b.messages(a_id.clone(), None)
            .await?
            .messages
            .iter()
            .find(|message| message.id == reply.id)
            .unwrap()
            .reaction
            .is_none()
    );
    a.send_message(b_id.clone(), "Thanks".into()).await?;
    assert!(b.people().await?.friends[0].unread);
    b.mark_read(a_id.clone()).await?;
    assert!(!b.cached_people().unwrap().friends[0].unread);
    assert!(
        !device
            .restore(&heron)?
            .unwrap()
            .cached_people()
            .unwrap()
            .friends[0]
            .unread
    );
    b.poke(a_id.clone()).await?;
    assert_eq!(a.feed(None).await?.posts[0].id, post.id);
    a.delete_post(post.id).await?;
    assert!(a.cached_own_posts().unwrap().is_empty());
    assert!(a.cached_feed().unwrap().is_empty());
    assert!(matches!(
        a.picture(cover.clone()).await,
        Err(SpaceError::Invalid)
    ));
    let reloaded = b.messages(a_id.clone(), None).await?.messages;
    assert_eq!(
        reloaded
            .iter()
            .find(|message| message.id == reply.id)
            .unwrap()
            .quote
            .as_ref()
            .unwrap()
            .picture,
        None
    );
    assert!(matches!(
        b.picture(cover.clone()).await,
        Err(SpaceError::Invalid)
    ));
    assert!(matches!(
        b.post(a_id.clone(), post.id).await,
        Err(SpaceError::NotFound)
    ));
    assert!(b.cached_feed().unwrap().is_empty());
    assert!(matches!(b.picture(cover).await, Err(SpaceError::Invalid)));
    assert!(b.feed(None).await?.posts.is_empty());
    let b_post = b
        .publish(vec![photo()], Some("Heron".into()), "heron-post".into())
        .await?;
    let b_cover = b_post.photos[0].picture.clone();
    assert_eq!(a.feed(None).await?.posts[0].id, b_post.id);
    assert_eq!(a.picture(b_cover.clone()).await?, photo().bytes);
    a.unfriend(b_id).await?;
    assert!(a.cached_people().unwrap().friends.is_empty());
    assert!(a.cached_feed().unwrap().is_empty());
    assert!(matches!(a.picture(b_cover).await, Err(SpaceError::Invalid)));
    assert!(b.people().await?.friends.is_empty());
    device.logins.logout(heron)?.unwrap().revoke().await?;
    assert!(matches!(b.space().await, Err(SpaceError::SignedOut)));
    Ok(())
}

#[test]
fn space_push_token_lifecycle() -> TestResult {
    Museum::run(|museum| {
        tokio::runtime::Runtime::new()?.block_on(async {
            let server = museum.endpoint().to_owned();
            let device = Device::new();
            let user = device.sign_up("push-native@example.org", &server).await;
            let login = device.open(&user).await?;

            let pair = generate_push_key();
            assert_eq!(pair.private_key.len(), hpke::SecretKey::BYTES);
            assert_eq!(pair.public_key.len(), hpke::PublicKey::BYTES);
            let debug = format!("{pair:?}");
            assert!(debug.contains("[REDACTED]"));
            assert!(!debug.contains(&format!("{:?}", pair.private_key)));

            login
                .register_push_token(
                    "fcm-e2e-1".into(),
                    PushPlatform::Android,
                    pair.public_key.clone(),
                )
                .await?;

            let registered = museum.query_sql(
                "SELECT p.fcm_token, p.platform, t.app, replace(encode(p.notification_public_key, 'base64'), E'\\n', '') \
                 FROM push_tokens p \
                 JOIN tokens t ON t.token_hash = p.session_token_hash AND t.user_id = p.user_id \
                 WHERE t.is_deleted = false",
            )?;
            let lines: Vec<&str> = registered.lines().collect();
            assert_eq!(lines.len(), 1, "expected one active push_tokens row: {registered}");
            let parts: Vec<&str> = lines[0].split('|').collect();
            assert_eq!(parts.len(), 4, "unexpected row format: {registered}");
            assert_eq!(parts[0], "fcm-e2e-1");
            assert_eq!(parts[1], "android");
            assert_eq!(parts[2], "space");
            let stored_public_key = b64::decode(parts[3])?;
            assert_eq!(stored_public_key, pair.public_key);

            // Decrypting a 512-byte space-padded envelope sealed to the DB-stored public key succeeds.
            let mut padded =
                br#"{"v":1,"kind":"message_sent","actorSpaceId":"space_a","actorSlug":"alice"}"#
                    .to_vec();
            padded.resize(512, b' ');
            let public_key = hpke::PublicKey::try_from_slice(&stored_public_key)?;
            let sealed = hpke::seal(&padded, &public_key, b"ente-space-push-v1", &[])?;
            assert_eq!(
                decrypt_space_notification(sealed, pair.private_key.clone())?.kind,
                space::PushKind::MessageSent
            );

            for bad_token in ["   ", "bad token"] {
                assert!(matches!(
                    login
                        .register_push_token(
                            bad_token.into(),
                            PushPlatform::Android,
                            pair.public_key.clone()
                        )
                        .await,
                    Err(SpaceError::Invalid)
                ));
            }
            assert!(matches!(
                login
                    .register_push_token("fcm-bad-key".into(), PushPlatform::Ios, vec![0u8; 16])
                    .await,
                Err(SpaceError::Invalid)
            ));
            assert_eq!(
                museum.query_sql(
                    "SELECT fcm_token, platform FROM push_tokens ORDER BY fcm_token"
                )?,
                "fcm-e2e-1|android"
            );

            // Rotating the FCM token on the same Space session replaces the prior row.
            login
                .register_push_token(
                    "fcm-e2e-2".into(),
                    PushPlatform::Ios,
                    pair.public_key.clone(),
                )
                .await?;
            assert_eq!(
                museum.query_sql(
                    "SELECT fcm_token, platform FROM push_tokens ORDER BY fcm_token"
                )?,
                "fcm-e2e-2|ios"
            );

            login.unregister_push_token().await?;
            assert_eq!(museum.query_sql("SELECT count(*) FROM push_tokens")?, "0");

            // Revoking the session causes push endpoints to return SignedOut.
            device.revoke_at_server(&user).await;
            assert!(matches!(
                login
                    .register_push_token(
                        "fcm-after-revoke".into(),
                        PushPlatform::Ios,
                        pair.public_key
                    )
                    .await,
                Err(SpaceError::SignedOut)
            ));
            assert!(matches!(
                login.unregister_push_token().await,
                Err(SpaceError::SignedOut)
            ));
            Ok(())
        })
    })
}
