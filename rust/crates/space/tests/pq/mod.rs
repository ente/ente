mod devices;
mod friends;
mod history;
#[cfg(not(feature = "pq-cutoff-preview"))]
mod messages;
mod museum;
mod reading;
mod signups;
mod the_switch;
#[cfg(feature = "pq-cutoff-preview")]
mod the_switch_itself;
#[cfg(not(feature = "pq-cutoff-preview"))]
mod this_release;

use std::ops::Deref;

use ente_core::b64;
use ente_core::crypto::{Key, PublicKey, SecretKey, hpke, kdf, sealed, secretbox};
use ente_space::transport::{CreatePostRequest, CreatePostResponse};
use ente_space::{
    AccountSpaceCtx, Error, MessagePayload, OpenAccountSpaceCtxInput, PostObjectPayload, PostPage,
    PostPhotoAssetOptions, PostPhotoInput, SpaceKeyResponse,
};
use ente_test_support::{Museum, TestResult};

use crate::support::{auth, space};

const PHOTO: &[u8] = b"RIFF0000WEBP";
const TODAYS_SHARE: usize = 80;
const PQ_SHARE: usize = 1168;
const TODAYS_MESSAGE: &str = "80|80|0|0";
const TODAYS_MESSAGE_AND_EMOJI: &str = "80|80|304|304";
const PQ_MESSAGE: &str = "1168|1168|0|0";
const PQ_MESSAGE_AND_EMOJI: &str = "1168|1168|1392|1392";

fn with_museum(story: impl AsyncFnOnce(&Museum) -> TestResult) -> TestResult {
    Museum::run_with_env(&[("ENTE_INTERNAL_DISABLE_RATE_LIMIT", "true")], |museum| {
        tokio::runtime::Runtime::new()?.block_on(story(museum))
    })
}

fn photo(tag: &str) -> Vec<u8> {
    [PHOTO, tag.as_bytes()].concat()
}

fn photo_options() -> PostPhotoAssetOptions {
    PostPhotoAssetOptions {
        width: Some(320),
        height: Some(240),
        media_type: Some("image/webp".to_owned()),
        thumb_hash: None,
    }
}

fn lock(key: &[u8], value: &[u8]) -> String {
    b64::encode(&secretbox::encrypt_combined(
        value,
        &Key::try_from_slice(key).unwrap(),
    ))
}

fn open_flags(page: PostPage) -> Vec<bool> {
    page.items.iter().map(|post| post.content.is_ok()).collect()
}

fn sql(museum: &Museum, query: &str) -> String {
    museum.query_sql(query).unwrap().trim().to_owned()
}

fn key_version(museum: &Museum, person: &Person) -> String {
    let space_id = &person.space_id;
    sql(
        museum,
        &format!("SELECT current_version FROM spaces WHERE space_id = '{space_id}'"),
    )
}

fn post_key_version(museum: &Museum, post_id: i64) -> String {
    sql(
        museum,
        &format!("SELECT key_version FROM space_posts WHERE post_id = {post_id}"),
    )
}

fn key_pair(museum: &Museum, person: &Person) -> String {
    sql(
        museum,
        &format!(
            "SELECT md5(pq_public_key), md5(pq_encrypted_secret_key) FROM spaces WHERE space_id = '{}'",
            person.space_id
        ),
    )
}

fn has_key_pair(museum: &Museum, person: &Person) -> bool {
    let pair = key_pair(museum, person);
    pair.split('|').all(|half| !half.is_empty())
}

fn share(museum: &Museum, owner: &Person, friend: &Person) -> String {
    sql(
        museum,
        &format!(
            "SELECT key_version, length(friend_sealed_space_key), md5(friend_sealed_space_key) \
             FROM space_friend_shares WHERE space_id = '{}' AND friend_space_id = '{}'",
            owner.space_id, friend.space_id
        ),
    )
}

fn has_share(museum: &Museum, owner: &Person, friend: &Person, version: i32, size: usize) -> bool {
    share(museum, owner, friend).starts_with(&format!("{version}|{size}|"))
}

fn message_sizes(museum: &Museum, message_id: &str) -> String {
    sql(
        museum,
        &format!(
            "SELECT length(sender_encrypted_message_key), length(recipient_encrypted_message_key), \
             coalesce(length(sender_encrypted_reaction), 0), \
             coalesce(length(recipient_encrypted_reaction), 0) \
             FROM space_messages WHERE message_id = '{message_id}'"
        ),
    )
}

async fn befriend(one: &Person, other: &Person) {
    assert_eq!(one.tab().requests(other).await.unwrap(), "requested");
    assert_eq!(other.tab().accepts(one).await.unwrap(), "friend");
}

async fn befriend_as_main(one: &Person, other: &Person) {
    assert_eq!(one.tab().requests_as_main(other).await, "requested");
    assert_eq!(other.tab().accepts_as_main(one).await, "friend");
}

fn seal(public_key: &str, value: &[u8]) -> String {
    let public_key = PublicKey::try_from_slice(&b64::decode(public_key).unwrap()).unwrap();
    b64::encode(&sealed::seal(value, &public_key).unwrap())
}

struct Person {
    account: auth::TestAccount,
    session: OpenAccountSpaceCtxInput,
    space_id: String,
    slug: String,
}

impl Person {
    async fn account(
        museum: &Museum,
        name: &str,
    ) -> (auth::TestAccount, OpenAccountSpaceCtxInput, String) {
        let account = auth::create_account(museum.endpoint(), name).await;
        let slug = format!("{name}_{}", account.user_id);
        let session = space::sign_in(museum.endpoint(), &account).await;
        (account, session, slug)
    }

    async fn from_main(museum: &Museum, name: &str) -> Person {
        Self::from_main_with(museum, name, &space::profile_payload(name, "")).await
    }

    async fn from_main_with(museum: &Museum, name: &str, profile: &[u8]) -> Person {
        let (account, session, slug) = Self::account(museum, name).await;
        let ctx = AccountSpaceCtx::open(session.clone()).unwrap();
        let space_key = Key::generate();
        let identity = SecretKey::generate();
        let root_key = ctx.space_root_key();
        let space: SpaceKeyResponse = ctx
            .api()
            .post("/account/space")
            .json(&serde_json::json!({
                "spaceSlug": slug,
                "rootWrappedSpaceKey": lock(root_key, space_key.as_bytes()),
                "publicKey": b64::encode(identity.public_key().as_bytes()),
                "encryptedSecretKey": lock(root_key, identity.as_bytes()),
                "encryptedProfile": lock(space_key.as_bytes(), profile),
            }))
            .send()
            .await
            .unwrap()
            .error_for_status()
            .unwrap()
            .json()
            .await
            .unwrap();
        Person {
            account,
            session,
            space_id: space.space_id,
            slug,
        }
    }

    async fn signs_up(museum: &Museum, name: &str) -> Person {
        let (account, session, slug) = Self::account(museum, name).await;
        let ctx = AccountSpaceCtx::open(session.clone()).unwrap();
        let profile = space::profile_payload(name, "");
        let space = ctx.create_space(&slug, &profile).await.unwrap();
        Person {
            account,
            session,
            space_id: space.space_id,
            slug,
        }
    }

    fn tab(&self) -> Tab {
        self.tab_with(None)
    }

    fn tab_with(&self, saved: Option<Vec<SpaceKeyResponse>>) -> Tab {
        let mut session = self.session.clone();
        session.initial_owned_spaces = saved;
        Tab {
            ctx: AccountSpaceCtx::open(session).unwrap(),
            space_id: self.space_id.clone(),
        }
    }

    async fn signs_in_on_a_new_device(&self, museum: &Museum) -> Tab {
        let account = auth::log_in_again(museum.endpoint(), &self.account).await;
        let session = space::sign_in(museum.endpoint(), &account).await;
        Tab {
            ctx: AccountSpaceCtx::open(session).unwrap(),
            space_id: self.space_id.clone(),
        }
    }

    async fn reopens_with(&self, saved: Vec<SpaceKeyResponse>) -> Tab {
        let tab = self.tab_with(Some(saved));
        let _ = tab.switch().await;
        tab.home().await;
        tab
    }

    async fn gets_a_key_pair(&self) {
        let tab = self.tab();
        #[cfg(not(feature = "pq-cutoff-preview"))]
        tab.upgrade_space_keys().await.unwrap();
        #[cfg(feature = "pq-cutoff-preview")]
        assert_eq!(tab.put_key_pair(&hpke::SecretKey::generate()).await.0, 200);
    }

    async fn opens_after_the_switch(&self) -> Tab {
        let tab = self.tab();
        tab.switch().await.unwrap();
        tab.home().await;
        tab
    }
}

struct Tab {
    ctx: AccountSpaceCtx,
    space_id: String,
}

impl Deref for Tab {
    type Target = AccountSpaceCtx;

    fn deref(&self) -> &AccountSpaceCtx {
        &self.ctx
    }
}

impl Tab {
    async fn put_key_pair(&self, secret: &hpke::SecretKey) -> (u16, String) {
        let root_key = Key::try_from_slice(self.space_root_key()).unwrap();
        let lock = kdf::hkdf_sha256(&root_key, "ente-space-pq-identity-kek");
        let public_key = b64::encode(secret.public_key().as_bytes());
        let response = self
            .api()
            .put(&format!("/spaces/{}/pq-key", self.space_id))
            .json(&serde_json::json!({
                "pqPublicKey": public_key,
                "pqEncryptedSecretKey":
                    b64::encode(&secretbox::encrypt_combined(secret.as_bytes(), &lock)),
            }))
            .send()
            .await
            .unwrap();
        (response.status(), public_key)
    }

    async fn signs_out(&self) {
        let signed_out = self.api().delete("/account/space/sessions/current");
        signed_out.send().await.unwrap().error_for_status().unwrap();
    }

    async fn opens_before_the_switch(&self) {
        #[cfg(not(feature = "pq-cutoff-preview"))]
        self.upgrade_space_keys().await.unwrap();
        self.home().await;
    }

    async fn has_todays_key(&self) -> bool {
        let spaces = self.list_owned_spaces().await.unwrap();
        let locked = b64::decode(&spaces[0].root_wrapped_space_key).unwrap();
        let root_key = Key::try_from_slice(self.space_root_key()).unwrap();
        secretbox::decrypt_combined(&locked, &root_key).is_ok()
    }

    async fn switch(&self) -> Result<(), Error> {
        self.upgrade_space_keys().await?;
        #[cfg(not(feature = "pq-cutoff-preview"))]
        if self.has_todays_key().await {
            self.rotate_space_key(&self.space_id, None).await?;
            self.list_space_friends(&self.space_id).await?;
        }
        Ok(())
    }

    async fn home(&self) {
        self.feed().await;
        self.list_space_friends(&self.space_id).await.unwrap();
    }

    async fn post(&self, caption: &str) -> i64 {
        let photo = PostPhotoInput {
            bytes: photo(caption),
            options: photo_options(),
        };
        self.create_photo_post(&self.space_id, [photo].into_iter(), Some(caption))
            .await
            .unwrap()
            .post_id
    }

    async fn uploads(&self, tag: &str) -> (PostObjectPayload, Vec<u8>) {
        let post_key = self.generate_post_key();
        let mut object = self
            .upload_post_photo_asset(&self.space_id, &post_key, &photo(tag), photo_options())
            .await
            .unwrap();
        object.position = Some(0);
        (object, post_key)
    }

    async fn post_as_main(&self, tag: &str) -> i64 {
        let space_key = self
            .resolve_owned_space_key(&self.space_id)
            .await
            .unwrap()
            .unwrap();
        let (object, post_key) = self.uploads(tag).await;
        self.api()
            .post(&format!("/spaces/{}/posts", self.space_id))
            .json(&CreatePostRequest {
                client_request_id: None,
                encrypted_post_key: lock(&space_key, &post_key),
                key_version: 1,
                caption_cipher: None,
                objects: vec![object],
            })
            .send()
            .await
            .unwrap()
            .error_for_status()
            .unwrap()
            .json::<CreatePostResponse>()
            .await
            .unwrap()
            .post_id
    }

    async fn sends_as_main(&self, method: &str, path: &str, body: serde_json::Value) -> String {
        let request = match method {
            "PUT" => self.api().put(path),
            _ => self.api().post(path),
        };
        let response = request.json(&body).send().await.unwrap();
        response.error_for_status().unwrap().text().await.unwrap()
    }

    async fn own_key_as_main(&self) -> (Vec<u8>, SpaceKeyResponse) {
        let space_key = self.resolve_owned_space_key(&self.space_id).await;
        let space = self.list_owned_spaces().await.unwrap().remove(0);
        (space_key.unwrap().unwrap(), space)
    }

    async fn requests_as_main(&self, other: &Person) -> String {
        let (space_key, space) = self.own_key_as_main().await;
        let target = self.lookup_space_by_slug(&other.slug).await.unwrap();
        let body = serde_json::json!({
            "targetSpaceId": other.space_id,
            "requesterFriendSealedSpaceKey": seal(&target.public_key, &space_key),
            "requesterKeyVersion": space.key_version,
        });
        let path = format!("/spaces/{}/friends/add", self.space_id);
        let answer = self.sends_as_main("POST", &path, body).await;
        serde_json::from_str::<serde_json::Value>(&answer).unwrap()["status"]
            .as_str()
            .unwrap()
            .to_owned()
    }

    async fn accepts_as_main(&self, other: &Person) -> String {
        let (space_key, space) = self.own_key_as_main().await;
        let requests = self.list_friend_requests(&self.space_id).await.unwrap();
        let request = requests
            .iter()
            .find(|request| request.requester.space_id == other.space_id)
            .expect("a waiting friend request");
        let body = serde_json::json!({
            "targetFriendSealedSpaceKey": seal(&request.requester.public_key, &space_key),
            "targetKeyVersion": space.key_version,
        });
        let path = format!(
            "/spaces/{}/friends/requests/{}/confirm",
            self.space_id, request.request_id
        );
        let answer = self.sends_as_main("POST", &path, body).await;
        serde_json::from_str::<serde_json::Value>(&answer).unwrap()["status"]
            .as_str()
            .unwrap()
            .to_owned()
    }

    async fn messages_as_main(&self, to: &Person, text: &str) -> String {
        let (_, space) = self.own_key_as_main().await;
        let recipient = self.lookup_space_by_slug(&to.slug).await.unwrap();
        let message_key = Key::generate();
        let payload = serde_json::to_vec(&MessagePayload {
            version: 1,
            kind: "regular".to_owned(),
            text: text.to_owned(),
            reply_object_key: None,
        });
        let body = serde_json::json!({
            "messageCipher": lock(message_key.as_bytes(), &payload.unwrap()),
            "senderEncryptedMessageKey": seal(&space.public_key, message_key.as_bytes()),
            "recipientEncryptedMessageKey": seal(&recipient.public_key, message_key.as_bytes()),
        });
        let path = format!("/spaces/{}/friends/{}/messages", self.space_id, to.space_id);
        let answer = self.sends_as_main("POST", &path, body).await;
        serde_json::from_str::<serde_json::Value>(&answer).unwrap()["messageId"]
            .as_str()
            .unwrap()
            .to_owned()
    }

    async fn reacts_as_main(&self, sender: &Person, message_id: &str, emoji: &str) {
        let (_, space) = self.own_key_as_main().await;
        let sender = self.lookup_space_by_slug(&sender.slug).await.unwrap();
        let reaction = serde_json::json!({ "messageId": message_id, "emoji": emoji });
        let mut payload = serde_json::to_vec(&reaction).unwrap();
        payload.resize(256, b' ');
        let body = serde_json::json!({
            "senderEncryptedReaction": seal(&sender.public_key, &payload),
            "recipientEncryptedReaction": seal(&space.public_key, &payload),
        });
        let path = format!("/spaces/{}/messages/{message_id}/reaction", self.space_id);
        self.sends_as_main("PUT", &path, body).await;
    }

    async fn feed(&self) -> Vec<bool> {
        open_flags(self.list_feed(&self.space_id, None, None).await.unwrap())
    }

    async fn posts_of(&self, owner: &Person) -> Vec<bool> {
        open_flags(
            self.list_posts(&owner.space_id, Some(&self.space_id), None, None)
                .await
                .unwrap(),
        )
    }

    async fn photo_of(&self, owner: &Person, post_id: i64) -> Option<Vec<u8>> {
        let post = self
            .get_post(&owner.space_id, post_id, Some(&self.space_id))
            .await
            .ok()?;
        let asset = &post.content.ok()?.photos[0].asset;
        Some(
            self.download_post_asset(asset, Some(&self.space_id))
                .await
                .unwrap(),
        )
    }

    async fn image_of(&self, owner: &Person, kind: &str) -> Option<Vec<u8>> {
        let viewer = Some(self.space_id.as_str());
        let profile = self
            .get_space_profile_for_display(&owner.space_id, viewer, None)
            .await
            .unwrap();
        let (object_id, key_version) = match kind {
            "avatar" => profile.avatar.map(|a| (a.object_id, a.key_version))?,
            _ => profile.cover.map(|c| (c.object_id, c.key_version))?,
        };
        self.download_profile_asset(&owner.space_id, viewer, kind, &object_id, key_version)
            .await
            .ok()
    }

    async fn comments_on(&self, owner: &Person, post_id: i64) -> Vec<String> {
        let page = self
            .list_comments(&self.space_id, &owner.space_id, post_id, None)
            .await
            .unwrap();
        let mut lines = Vec::new();
        for comment in page.items {
            let text = comment.text.unwrap_or_else(|| "(unavailable)".to_owned());
            let emoji: String = comment
                .reactions
                .iter()
                .map(|reaction| reaction.emoji.as_str())
                .collect();
            lines.push(format!("{text}{emoji}"));
        }
        lines.sort();
        lines
    }

    async fn comments(&self, owner: &Person, post_id: i64, id: &str, text: &str) {
        self.create_comment(&self.space_id, &owner.space_id, post_id, id, None, text)
            .await
            .unwrap();
    }

    async fn name_of(&self, person: &Person) -> Option<String> {
        self.get_space_profile_for_display(&person.space_id, Some(&self.space_id), None)
            .await
            .unwrap()
            .profile
            .and_then(|profile| profile.display_name)
    }

    async fn requests(&self, other: &Person) -> Result<String, Error> {
        let sent = self
            .request_friend_by_username(&self.space_id, &other.slug)
            .await?;
        Ok(sent.status)
    }

    async fn accepts(&self, other: &Person) -> Result<String, Error> {
        let requests = self.list_friend_requests(&self.space_id).await?;
        let request = requests
            .iter()
            .find(|request| request.requester.space_id == other.space_id)
            .expect("a waiting friend request");
        let accepted = self
            .confirm_friend_request(&self.space_id, request.request_id)
            .await?;
        Ok(accepted.status)
    }

    async fn messages(&self, to: &Person, text: &str) -> String {
        self.send_message(&self.space_id, &to.space_id, text)
            .await
            .unwrap()
            .message_id
    }

    async fn reacts(&self, sender: &Person, message_id: &str, emoji: Option<&str>) {
        self.set_message_reaction(&self.space_id, &sender.space_id, message_id, emoji)
            .await
            .unwrap();
    }

    async fn thread_with(&self, other: &Person) -> Vec<String> {
        let mut lines = Vec::new();
        let mut cursor = None;
        loop {
            let page = self
                .list_message_thread(&self.space_id, &other.space_id, cursor, Some(3))
                .await
                .unwrap();
            for message in page.items {
                let text = match message.content {
                    Ok(Some(content)) => content.text,
                    Ok(None) => "(deleted)".to_owned(),
                    Err(_) => "(unavailable)".to_owned(),
                };
                let emoji = match message.reaction {
                    Ok(emoji) => emoji.unwrap_or_default(),
                    Err(_) => "(unavailable)".to_owned(),
                };
                lines.push(format!("{text}{emoji}"));
            }
            if page.next_cursor.is_empty() {
                break;
            }
            cursor = Some(page.next_cursor);
        }
        lines.sort();
        lines
    }
}
