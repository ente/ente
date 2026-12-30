use std::collections::BTreeMap;

use super::{
    AccountSpaceCtx, MESSAGE_KIND_POKE, MESSAGE_KIND_POST_REPLY, MESSAGE_KIND_REGULAR, pq,
    retain_content_error, validate_message_payload,
};
use crate::crypto::{decrypt_secretbox_payload, encrypt_secretbox_payload, generate_key};
use crate::error::{Error, Result};
use crate::models::{
    ConversationChatSummary, Conversations, Message, MessageActivity, MessageContent, MessagePage,
    MessagePayload, PostPhoto,
};
use crate::transport::{
    ConversationChatSummaryResponse, ConversationsResponse, CreateMessageRequest,
    LikeMessageResponse, MessageConversationActivity, MessagePageResponse, MessageResponse,
    PostResponse, SpaceActorResponse,
};
use ente_core::b64;
use futures_util::{StreamExt, stream};

const QUOTED_POSTS_AT_ONCE: usize = 8;

pub fn resolve_quoted_object_key<'a>(
    photos: &'a [PostPhoto],
    reply_object_key: Option<&str>,
) -> Option<&'a str> {
    let asset = match reply_object_key {
        Some(object_key) => photos
            .iter()
            .find(|photo| photo.asset.object_key == object_key),
        None => photos.first(),
    };
    asset.map(|photo| photo.asset.object_key.as_str())
}

pub enum QuotedPostPhotos {
    Photos(Vec<PostPhoto>),
    Missing,
    Unavailable,
}

impl AccountSpaceCtx {
    pub async fn resolve_quoted_post_photos(
        &self,
        viewer: &str,
        messages: &[Message],
    ) -> Result<BTreeMap<i64, QuotedPostPhotos>> {
        enum QuoteOutcome {
            Resolved(i64, QuotedPostPhotos),
            NotShared(i64, Box<PostResponse>),
        }

        // Skip deleted and unreadable messages before collecting quotes.
        // A post reply goes to the author of the post.
        let posts: BTreeMap<_, _> = messages
            .iter()
            .filter(|message| message.is_displayable())
            .filter_map(|message| {
                Some((message.reply_post_id?, message.recipient_space_id.clone()))
            })
            .collect();
        let fetches = posts.into_iter().map(|(post, author)| async move {
            let raw = match self.get_post_raw(&author, post, Some(viewer)).await {
                Ok(raw) => raw,
                Err(Error::SessionUnauthorized) => return Err(Error::SessionUnauthorized),
                Err(Error::Http(err)) if err.status_code() == Some(401) => {
                    return Err(Error::Http(err));
                }
                Err(Error::ProfileNotFound) => {
                    return Ok(QuoteOutcome::Resolved(post, QuotedPostPhotos::Missing));
                }
                Err(Error::Http(err)) if matches!(err.status_code(), Some(403 | 404)) => {
                    return Ok(QuoteOutcome::Resolved(post, QuotedPostPhotos::Missing));
                }
                Err(_) => return Ok(QuoteOutcome::Resolved(post, QuotedPostPhotos::Unavailable)),
            };
            match self
                .open_single_post_photos(raw.clone(), Some(viewer))
                .await
            {
                Ok(photos) => Ok(QuoteOutcome::Resolved(
                    post,
                    QuotedPostPhotos::Photos(photos),
                )),
                Err(Error::NotShared) => Ok(QuoteOutcome::NotShared(post, Box::new(raw))),
                Err(Error::SessionUnauthorized) => Err(Error::SessionUnauthorized),
                Err(Error::Http(err)) if err.status_code() == Some(401) => Err(Error::Http(err)),
                Err(_) => Ok(QuoteOutcome::Resolved(post, QuotedPostPhotos::Unavailable)),
            }
        });
        let outcomes = stream::iter(fetches)
            .buffer_unordered(QUOTED_POSTS_AT_ONCE)
            .collect::<Vec<_>>()
            .await
            .into_iter()
            .collect::<Result<Vec<_>>>()?;
        let mut resolved = BTreeMap::new();
        let mut not_shared = Vec::new();
        for outcome in outcomes {
            match outcome {
                QuoteOutcome::Resolved(post, outcome) => {
                    resolved.insert(post, outcome);
                }
                QuoteOutcome::NotShared(post, raw) => {
                    not_shared.push((post, *raw));
                }
            }
        }
        if !not_shared.is_empty() {
            let refreshed = match self.clear_friend_share_cache() {
                Ok(()) => self.list_decrypted_friend_shares_cached(viewer).await,
                Err(err) => Err(err),
            };
            match refreshed {
                Ok(_) => {
                    for (post, raw) in not_shared {
                        match self.open_single_post_photos(raw, Some(viewer)).await {
                            Ok(photos) => {
                                resolved.insert(post, QuotedPostPhotos::Photos(photos));
                            }
                            Err(Error::SessionUnauthorized) => {
                                return Err(Error::SessionUnauthorized);
                            }
                            Err(Error::Http(err)) if err.status_code() == Some(401) => {
                                return Err(Error::Http(err));
                            }
                            Err(_) => {
                                resolved.insert(post, QuotedPostPhotos::Unavailable);
                            }
                        }
                    }
                }
                Err(Error::SessionUnauthorized) => return Err(Error::SessionUnauthorized),
                Err(Error::Http(err)) if err.status_code() == Some(401) => {
                    return Err(Error::Http(err));
                }
                Err(_) => {
                    for (post, _) in not_shared {
                        resolved.insert(post, QuotedPostPhotos::Unavailable);
                    }
                }
            }
        }
        Ok(resolved)
    }
    pub async fn list_conversations(&self, space_id: &str) -> Result<Conversations> {
        let path = format!("/spaces/{space_id}/conversations");
        let response: ConversationsResponse = self
            .api()
            .get(&path)
            .send()
            .await?
            .error_for_status()?
            .json()
            .await?;
        let actors: Vec<_> = response.friends.iter().map(|value| &value.friend).collect();
        self.reload_friend_shares_missing(space_id, &actors).await?;
        let mut friends = Vec::with_capacity(response.friends.len());
        for friend in response.friends {
            friends.push(self.open_friend(friend).await?);
        }
        let mut chat_summaries = std::collections::BTreeMap::new();
        for (friend_space_id, summary) in response.chat_summaries {
            let mut summary = self.open_conversation_summary(space_id, summary).await?;
            if summary.latest_activity.kind == MESSAGE_KIND_POKE {
                let mut cursor = None;
                let message = loop {
                    let page = self
                        .list_message_thread(space_id, &friend_space_id, cursor, Some(100))
                        .await?;
                    if let Some(message) = page.items.into_iter().find(Message::is_displayable) {
                        break Some(message);
                    }
                    if page.next_cursor.is_empty() {
                        break None;
                    }
                    cursor = Some(page.next_cursor);
                };
                let Some(message) = message else {
                    continue;
                };
                let outgoing = message.sender_space_id == space_id;
                let activity_type = if message.kind == MESSAGE_KIND_POST_REPLY && !outgoing {
                    "post_reply"
                } else {
                    "message"
                };
                summary.latest_activity = MessageActivity {
                    id: format!("{activity_type}:{}", message.message_id),
                    activity_type: activity_type.into(),
                    kind: message.kind,
                    created_at: message.created_at,
                    outgoing,
                    message_id: Some(message.message_id),
                    content: message.content,
                    reaction: message.reaction,
                    post_id: message.reply_post_id,
                    post_space_id: message.reply_post_id.map(|_| message.recipient_space_id),
                };
            }
            chat_summaries.insert(friend_space_id, summary);
        }
        Ok(Conversations {
            friends,
            chat_summaries,
            latest_post_created_at: response.latest_post_created_at,
        })
    }

    pub async fn list_message_thread(
        &self,
        viewer_space_id: &str,
        space_id: &str,
        cursor: Option<String>,
        limit: Option<i32>,
    ) -> Result<MessagePage> {
        let mut cursor = cursor;
        loop {
            let mut query = Vec::new();
            if let Some(value) = cursor.filter(|value| !value.trim().is_empty()) {
                query.push(("cursor", value));
            }
            if let Some(value) = limit {
                query.push(("limit", value.to_string()));
            }
            let path = format!("/spaces/{viewer_space_id}/friends/{space_id}/messages");
            let page: MessagePageResponse = self
                .api()
                .get(&path)
                .query(&query)
                .send()
                .await?
                .error_for_status()?
                .json()
                .await?;
            let mut items = Vec::with_capacity(page.items.len());
            for message in page.items {
                let message = self.open_message(viewer_space_id, message).await?;
                if message.kind != MESSAGE_KIND_POKE {
                    items.push(message);
                }
            }
            if !items.is_empty() || page.next_cursor.is_empty() {
                return Ok(MessagePage {
                    items,
                    next_cursor: page.next_cursor,
                });
            }
            cursor = Some(page.next_cursor);
        }
    }

    async fn open_message(
        &self,
        viewer_space_id: &str,
        message: MessageResponse,
    ) -> Result<Message> {
        let mut kind = message.kind.clone();
        let content = if message.is_deleted {
            Ok(None)
        } else if kind == "friend_added" {
            Ok(Some(MessageContent {
                text: message.text.clone(),
                reply_object_key: None,
            }))
        } else {
            self.decrypt_message(viewer_space_id, &message)
                .await
                .map(|payload| {
                    kind = payload.kind;
                    Some(MessageContent {
                        text: payload.text,
                        reply_object_key: payload.reply_object_key,
                    })
                })
        };
        let content = retain_content_error(content)?;
        let reaction = if message.is_deleted {
            Ok(None)
        } else {
            retain_content_error(
                self.open_message_reaction(
                    viewer_space_id,
                    &message.message_id,
                    &message.encrypted_reaction,
                    message.liked,
                )
                .await,
            )?
        };
        Ok(Message {
            reaction,
            message_id: message.message_id,
            kind,
            sender_space_id: message.sender_space_id,
            recipient_space_id: message.recipient_space_id,
            content,
            reply_post_id: message.reply_post_id,
            reply_message_id: message.reply_message_id,
            liked: message.liked,
            viewer_liked: message.viewer_liked,
            created_at: message.created_at,
            updated_at: message.updated_at,
        })
    }

    async fn open_sent_message(
        &self,
        space_id: &str,
        response: MessageResponse,
    ) -> Result<Message> {
        let message = self.open_message(space_id, response).await?;
        let content = message.content?;
        if content.is_none() {
            return Err(Error::InvalidInput("sent message is deleted".into()));
        }
        Ok(Message {
            content: Ok(content),
            ..message
        })
    }

    pub(super) async fn open_conversation_summary(
        &self,
        viewer_space_id: &str,
        summary: ConversationChatSummaryResponse,
    ) -> Result<ConversationChatSummary> {
        let mut unread_activities = Vec::with_capacity(summary.unread_activities.len());
        for activity in summary.unread_activities {
            unread_activities.push(
                self.open_message_activity(viewer_space_id, activity)
                    .await?,
            );
        }
        let latest_activity = self
            .open_message_activity(viewer_space_id, summary.latest_activity)
            .await?;
        for activity in &mut unread_activities {
            if activity.id == latest_activity.id && latest_activity.kind == MESSAGE_KIND_POKE {
                activity.kind = MESSAGE_KIND_POKE.to_owned();
            }
        }
        unread_activities.retain(|activity| activity.kind != MESSAGE_KIND_POKE);
        Ok(ConversationChatSummary {
            latest_activity,
            unread_activities,
        })
    }

    async fn open_message_activity(
        &self,
        viewer_space_id: &str,
        activity: MessageConversationActivity,
    ) -> Result<MessageActivity> {
        let mut kind = activity.kind.clone();
        let content = if activity.message_cipher.trim().is_empty()
            || activity.encrypted_message_key.trim().is_empty()
            || activity.message_id.is_none()
        {
            Ok(None)
        } else {
            let server_kind = if kind.trim().is_empty() {
                MESSAGE_KIND_REGULAR
            } else {
                &kind
            };
            self.decrypt_message_fields(
                viewer_space_id,
                server_kind,
                &activity.encrypted_message_key,
                &activity.message_cipher,
            )
            .await
            .map(|payload| {
                kind = payload.kind;
                Some(MessageContent {
                    text: payload.text,
                    reply_object_key: payload.reply_object_key,
                })
            })
        };
        let content = retain_content_error(content)?;
        let reaction = retain_content_error(
            self.open_message_reaction(
                viewer_space_id,
                activity.message_id.as_deref().unwrap_or_default(),
                &activity.encrypted_reaction,
                activity.activity_type == "message_like",
            )
            .await,
        )?;
        Ok(MessageActivity {
            reaction,
            id: activity.id,
            activity_type: activity.activity_type,
            kind,
            created_at: activity.created_at,
            outgoing: activity.outgoing,
            message_id: activity.message_id,
            content,
            post_id: activity.post_id,
            post_space_id: activity.post_space_id,
        })
    }

    pub async fn send_message(
        &self,
        sender_space_id: &str,
        space_id: &str,
        text: &str,
    ) -> Result<Message> {
        self.send_direct_message(
            sender_space_id,
            space_id,
            MessagePayload {
                version: 1,
                kind: MESSAGE_KIND_REGULAR.to_owned(),
                text: text.to_owned(),
                reply_object_key: None,
            },
            None,
        )
        .await
    }

    async fn send_direct_message(
        &self,
        sender_space_id: &str,
        space_id: &str,
        payload: MessagePayload,
        notification_kind: Option<&str>,
    ) -> Result<Message> {
        let friend = self
            .friend_actor_for_space(sender_space_id, space_id)
            .await?;
        let request = self
            .message_request_for_payload(
                sender_space_id,
                &friend,
                &payload,
                None,
                notification_kind.map(str::to_owned),
            )
            .await?;
        let path = format!("/spaces/{sender_space_id}/friends/{space_id}/messages");
        let response = self
            .api()
            .post(&path)
            .json(&request)
            .send()
            .await?
            .error_for_status()?
            .json()
            .await?;
        self.open_sent_message(sender_space_id, response).await
    }

    pub async fn reply_to_message(
        &self,
        sender_space_id: &str,
        space_id: &str,
        message_id: &str,
        text: &str,
    ) -> Result<Message> {
        let reply_message_id = message_id.trim();
        if reply_message_id.is_empty() {
            return Err(Error::InvalidInput("message id is required".into()));
        }
        let friend = self
            .friend_actor_for_space(sender_space_id, space_id)
            .await?;
        let payload = MessagePayload {
            version: 1,
            kind: MESSAGE_KIND_REGULAR.to_owned(),
            text: text.to_owned(),
            reply_object_key: None,
        };
        let request = self
            .message_request_for_payload(
                sender_space_id,
                &friend,
                &payload,
                Some(reply_message_id),
                None,
            )
            .await?;
        let path = format!("/spaces/{sender_space_id}/friends/{space_id}/messages");
        let response = self
            .api()
            .post(&path)
            .json(&request)
            .send()
            .await?
            .error_for_status()?
            .json()
            .await?;
        self.open_sent_message(sender_space_id, response).await
    }

    pub async fn reply_to_post(
        &self,
        sender_space_id: &str,
        post_space_id: &str,
        post_id: i64,
        text: &str,
        object_key: Option<&str>,
    ) -> Result<Message> {
        let post = self
            .get_post_raw(post_space_id, post_id, Some(sender_space_id))
            .await?;
        if self
            .resolve_owned_space_access(&post.space_id)
            .await?
            .is_some()
        {
            return Err(Error::InvalidInput("cannot reply to your own post".into()));
        }
        if post.author.public_key.trim().is_empty() {
            return Err(Error::InvalidInput(
                "post author public key is missing".into(),
            ));
        }
        if let Some(object_key) = object_key
            && !post
                .objects
                .iter()
                .any(|object| object.object_key == object_key)
        {
            return Err(Error::InvalidInput("photo does not belong to post".into()));
        }
        let payload = MessagePayload {
            version: 1,
            kind: MESSAGE_KIND_POST_REPLY.to_owned(),
            text: text.to_owned(),
            reply_object_key: object_key.map(str::to_owned),
        };
        let request = self
            .message_request_for_payload(sender_space_id, &post.author, &payload, None, None)
            .await?;
        let path = format!("/spaces/{sender_space_id}/posts/{post_id}/reply");
        let response = self
            .api()
            .post(&path)
            .json(&request)
            .send()
            .await?
            .error_for_status()?
            .json()
            .await?;
        self.open_sent_message(sender_space_id, response).await
    }

    async fn decrypt_message(
        &self,
        space_id: &str,
        message: &MessageResponse,
    ) -> Result<MessagePayload> {
        if message.is_deleted {
            return Err(Error::InvalidInput("message is deleted".into()));
        }
        self.decrypt_message_fields(
            space_id,
            &message.kind,
            &message.encrypted_message_key,
            &message.message_cipher,
        )
        .await
    }

    pub(super) async fn decrypt_message_fields(
        &self,
        space_id: &str,
        kind: &str,
        encrypted_message_key: &str,
        message_cipher: &str,
    ) -> Result<MessagePayload> {
        let message_key = self
            .open_sealed(space_id, encrypted_message_key, pq::MESSAGE_KEY_INFO)
            .await?;
        let packed_message = b64::decode(message_cipher)?;
        let plaintext = decrypt_secretbox_payload(&message_key, &packed_message)?;
        let mut payload: MessagePayload = serde_json::from_slice(&plaintext)
            .map_err(|err| Error::InvalidInput(format!("invalid message payload: {err}")))?;
        if kind != MESSAGE_KIND_REGULAR || payload.kind != MESSAGE_KIND_POKE {
            payload.kind = kind.to_owned();
        }
        Ok(payload)
    }

    pub async fn like_message(
        &self,
        space_id: &str,
        message_id: &str,
        like: bool,
    ) -> Result<LikeMessageResponse> {
        let message_id = message_id.trim();
        if message_id.is_empty() {
            return Err(Error::InvalidInput("message id is required".into()));
        }
        let path = format!("/spaces/{space_id}/messages/{message_id}/like");
        if like {
            Ok(self
                .api()
                .put(&path)
                .json(&serde_json::json!({}))
                .send()
                .await?
                .error_for_status()?
                .json()
                .await?)
        } else {
            Ok(self
                .api()
                .delete(&path)
                .send()
                .await?
                .error_for_status()?
                .json()
                .await?)
        }
    }

    pub async fn delete_message(&self, space_id: &str, message_id: &str) -> Result<()> {
        let message_id = message_id.trim();
        if message_id.is_empty() {
            return Err(Error::InvalidInput("message id is required".into()));
        }
        let path = format!("/spaces/{space_id}/messages/{message_id}");
        self.api().delete(&path).send().await?.error_for_status()?;
        Ok(())
    }

    pub(crate) async fn friend_actor_for_space(
        &self,
        sender_space_id: &str,
        space_id: &str,
    ) -> Result<SpaceActorResponse> {
        let friends = self.list_space_friends_raw(sender_space_id).await?;
        friends
            .into_iter()
            .map(|value| value.friend)
            .find(|friend| friend.space_id == space_id)
            .ok_or(Error::NotShared)
    }

    async fn message_request_for_payload(
        &self,
        sender_space_id: &str,
        recipient: &SpaceActorResponse,
        payload: &MessagePayload,
        reply_message_id: Option<&str>,
        notification_kind: Option<String>,
    ) -> Result<CreateMessageRequest> {
        let message_key = generate_key();
        let plaintext = serde_json::to_vec(payload)
            .map_err(|err| Error::InvalidInput(format!("invalid message payload: {err}")))?;
        validate_message_payload(payload, plaintext.len())?;
        let (sender_encrypted_message_key, recipient_encrypted_message_key) = self
            .seal_for_both(
                sender_space_id,
                recipient,
                &message_key,
                pq::MESSAGE_KEY_INFO,
            )
            .await?;
        Ok(CreateMessageRequest {
            message_id: None,
            message_cipher: b64::encode(&encrypt_secretbox_payload(&message_key, &plaintext)?),
            sender_encrypted_message_key,
            recipient_encrypted_message_key,
            reply_message_id: reply_message_id.map(ToOwned::to_owned),
            notification_kind,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::client::test_support::test_account_ctx;

    fn quoted_message(post_id: i64) -> Message {
        Message {
            message_id: format!("msg-{post_id}"),
            kind: MESSAGE_KIND_POST_REPLY.into(),
            sender_space_id: "viewer".into(),
            recipient_space_id: "author".into(),
            content: Ok(Some(MessageContent {
                text: "hi".into(),
                reply_object_key: None,
            })),
            reply_post_id: Some(post_id),
            reply_message_id: None,
            liked: false,
            viewer_liked: false,
            created_at: "2026-08-01T00:00:00Z".into(),
            updated_at: "2026-08-01T00:00:00Z".into(),
            reaction: Ok(None),
        }
    }

    #[tokio::test]
    async fn quoted_post_resolution_propagates_auth_and_clears_only_authoritative_misses() {
        let mut server = mockito::Server::new_async().await;
        let ctx = test_account_ctx(&server.url());
        let unauthorized = server
            .mock("GET", "/spaces/author/posts/1")
            .match_query(mockito::Matcher::UrlEncoded(
                "viewerSpaceId".into(),
                "viewer".into(),
            ))
            .with_status(401)
            .create_async()
            .await;
        let result = ctx
            .resolve_quoted_post_photos("viewer", &[quoted_message(1)])
            .await;
        assert!(matches!(result, Err(Error::Http(err)) if err.status_code() == Some(401)));
        unauthorized.assert_async().await;

        let deleted_msg = Message {
            content: Ok(None),
            ..quoted_message(9)
        };
        let unreadable_msg = Message {
            content: Err(Error::NotShared),
            ..quoted_message(10)
        };
        let skipped = server
            .mock("GET", "/spaces/author/posts/9")
            .expect(0)
            .create_async()
            .await;
        let skipped_unreadable = server
            .mock("GET", "/spaces/author/posts/10")
            .expect(0)
            .create_async()
            .await;
        let missing = server
            .mock("GET", "/spaces/author/posts/2")
            .match_query(mockito::Matcher::UrlEncoded(
                "viewerSpaceId".into(),
                "viewer".into(),
            ))
            .with_status(404)
            .create_async()
            .await;
        let transient = server
            .mock("GET", "/spaces/author/posts/3")
            .match_query(mockito::Matcher::UrlEncoded(
                "viewerSpaceId".into(),
                "viewer".into(),
            ))
            .with_status(500)
            .create_async()
            .await;
        let unshared_body = serde_json::json!({
            "postId": 4,
            "spaceId": "author",
            "spaceSlug": "author",
            "author": { "spaceId": "author", "spaceSlug": "author", "publicKey": "", "keyVersion": 1 },
            "encryptedPostKey": "",
            "keyVersion": 1,
            "objects": [],
            "createdAt": "2026-08-01T00:00:00Z",
            "viewerLiked": false,
            "commentCount": 0,
            "likeCount": 0
        });
        let unshared = server
            .mock("GET", "/spaces/author/posts/4")
            .match_query(mockito::Matcher::UrlEncoded(
                "viewerSpaceId".into(),
                "viewer".into(),
            ))
            .with_status(200)
            .with_body(unshared_body.to_string())
            .create_async()
            .await;
        let unshared_second = server
            .mock("GET", "/spaces/author/posts/5")
            .match_query(mockito::Matcher::UrlEncoded(
                "viewerSpaceId".into(),
                "viewer".into(),
            ))
            .with_status(200)
            .with_body({
                let mut body = unshared_body;
                body["postId"] = serde_json::json!(5);
                body.to_string()
            })
            .create_async()
            .await;
        let owned = server
            .mock("GET", "/account/space")
            .expect_at_least(1)
            .with_status(200)
            .with_body("[]")
            .create_async()
            .await;
        let warm_shares = server
            .mock("GET", "/spaces/viewer/friends/shares")
            .expect(1)
            .with_status(200)
            .with_body("[]")
            .create_async()
            .await;
        ctx.list_decrypted_friend_shares_cached("viewer")
            .await
            .unwrap();
        warm_shares.assert_async().await;
        drop(warm_shares);
        let shares = server
            .mock("GET", "/spaces/viewer/friends/shares")
            .expect(1)
            .with_status(200)
            .with_body("[]")
            .create_async()
            .await;
        let resolved = ctx
            .resolve_quoted_post_photos(
                "viewer",
                &[
                    deleted_msg,
                    unreadable_msg,
                    quoted_message(2),
                    quoted_message(3),
                    quoted_message(4),
                    quoted_message(5),
                ],
            )
            .await
            .unwrap();
        assert!(matches!(resolved[&2], QuotedPostPhotos::Missing));
        assert!(matches!(resolved[&3], QuotedPostPhotos::Unavailable));
        assert!(matches!(resolved[&4], QuotedPostPhotos::Unavailable));
        assert!(matches!(resolved[&5], QuotedPostPhotos::Unavailable));
        assert!(!resolved.contains_key(&9));
        assert!(!resolved.contains_key(&10));
        skipped.assert_async().await;
        skipped_unreadable.assert_async().await;
        missing.assert_async().await;
        transient.assert_async().await;
        unshared.assert_async().await;
        unshared_second.assert_async().await;
        owned.assert_async().await;
        shares.assert_async().await;
    }

    #[tokio::test]
    async fn quoted_post_batch_resolves_live_photos_alongside_missing() {
        use crate::client::test_support::{
            owned_space_response, test_account_ctx_with_space_root_key,
        };
        let mut server = mockito::Server::new_async().await;
        let root_key = generate_key();
        let space_key = generate_key();
        let post_key = generate_key();
        let ctx = test_account_ctx_with_space_root_key(&server.url(), root_key.clone());
        let owned = server
            .mock("GET", "/account/space")
            .with_status(200)
            .with_body(owned_space_response(
                &root_key, &space_key, "viewer", "viewer", 1,
            ))
            .create_async()
            .await;
        let missing = server
            .mock("GET", "/spaces/author/posts/2")
            .match_query(mockito::Matcher::UrlEncoded(
                "viewerSpaceId".into(),
                "viewer".into(),
            ))
            .with_status(404)
            .create_async()
            .await;
        let live = server
            .mock("GET", "/spaces/viewer/posts/6")
            .match_query(mockito::Matcher::UrlEncoded(
                "viewerSpaceId".into(),
                "viewer".into(),
            ))
            .with_status(200)
            .with_body(
                serde_json::json!({
                    "postId": 6,
                    "spaceId": "viewer",
                    "spaceSlug": "viewer",
                    "author": { "spaceId": "viewer", "spaceSlug": "viewer", "publicKey": "", "keyVersion": 1 },
                    "encryptedPostKey": b64::encode(&encrypt_secretbox_payload(&space_key, &post_key).unwrap()),
                    "keyVersion": 1,
                    "objects": [{ "objectKey": "obj-live" }],
                    "createdAt": "2026-08-01T00:00:00Z",
                    "viewerLiked": false,
                    "commentCount": 0,
                    "likeCount": 0
                })
                .to_string(),
            )
            .create_async()
            .await;
        let live_msg = Message {
            recipient_space_id: "viewer".into(),
            ..quoted_message(6)
        };
        let resolved = ctx
            .resolve_quoted_post_photos("viewer", &[quoted_message(2), live_msg])
            .await
            .unwrap();
        assert!(matches!(resolved[&2], QuotedPostPhotos::Missing));
        match &resolved[&6] {
            QuotedPostPhotos::Photos(photos) => {
                assert_eq!(photos.len(), 1);
                assert_eq!(photos[0].asset.object_key, "obj-live");
            }
            _ => panic!("expected Photos"),
        }
        owned.assert_async().await;
        missing.assert_async().await;
        live.assert_async().await;
    }

    #[tokio::test]
    async fn list_conversations_skips_non_displayable_messages_when_replacing_poke() {
        let mut server = mockito::Server::new_async().await;
        let ctx = crate::client::test_support::test_account_ctx(&server.url());
        let key = generate_key();
        let encrypted_key = b64::encode(
            &crate::crypto::seal_with_public_key(
                &key,
                &crate::client::test_support::test_public_key(&ctx),
            )
            .unwrap(),
        );
        let poke = |id: &str, sender: &str| {
            serde_json::json!({
                "id": id,
                "type": "message",
                "kind": "poke",
                "createdAt": "2026-08-01T00:00:00Z",
                "outgoing": false,
                "messageId": id,
                "senderSpaceId": sender,
                "recipientSpaceId": "space_owner_main",
                "messageCipher": "",
                "encryptedReaction": "",
                "encryptedMessageKey": ""
            })
        };
        let conversations = server
            .mock("GET", "/spaces/space_owner_main/conversations")
            .expect(1)
            .with_status(200)
            .with_body(
                serde_json::json!({
                    "friends": [],
                    "chatSummaries": {
                        "friend-with-history": {
                            "latestActivity": poke("poke-1", "friend-with-history"),
                            "unreadActivities": []
                        },
                        "friend-only-event": {
                            "latestActivity": poke("poke-2", "friend-only-event"),
                            "unreadActivities": []
                        }
                    }
                })
                .to_string(),
            )
            .create_async()
            .await;
        let valid_cipher = b64::encode(
            &encrypt_secretbox_payload(&key, br#"{"version":1,"kind":"regular","text":"hello"}"#)
                .unwrap(),
        );
        let corrupt_cipher = b64::encode(&encrypt_secretbox_payload(&key, b"not-json").unwrap());
        let history_thread = server
            .mock(
                "GET",
                "/spaces/space_owner_main/friends/friend-with-history/messages",
            )
            .match_query(mockito::Matcher::Any)
            .expect(1)
            .with_status(200)
            .with_body(
                serde_json::json!({
                    "items": [
                        {
                            "messageId": "event-1",
                            "senderSpaceId": "friend-with-history",
                            "recipientSpaceId": "space_owner_main",
                            "kind": "friend_added",
                            "text": "You are now friends",
                            "createdAt": "2026-08-01T00:00:03Z",
                            "updatedAt": "2026-08-01T00:00:03Z"
                        },
                        {
                            "messageId": "corrupt-1",
                            "senderSpaceId": "friend-with-history",
                            "recipientSpaceId": "space_owner_main",
                            "kind": "regular",
                            "messageCipher": corrupt_cipher,
                            "encryptedMessageKey": encrypted_key,
                            "createdAt": "2026-08-01T00:00:02Z",
                            "updatedAt": "2026-08-01T00:00:02Z"
                        },
                        {
                            "messageId": "msg-1",
                            "senderSpaceId": "friend-with-history",
                            "recipientSpaceId": "space_owner_main",
                            "kind": "regular",
                            "messageCipher": valid_cipher,
                            "encryptedMessageKey": encrypted_key,
                            "createdAt": "2026-08-01T00:00:01Z",
                            "updatedAt": "2026-08-01T00:00:01Z"
                        }
                    ],
                    "nextCursor": ""
                })
                .to_string(),
            )
            .create_async()
            .await;
        let event_only_thread = server
            .mock(
                "GET",
                "/spaces/space_owner_main/friends/friend-only-event/messages",
            )
            .match_query(mockito::Matcher::Any)
            .expect(1)
            .with_status(200)
            .with_body(
                serde_json::json!({
                    "items": [
                        {
                            "messageId": "event-2",
                            "senderSpaceId": "friend-only-event",
                            "recipientSpaceId": "space_owner_main",
                            "kind": "friend_added",
                            "text": "You are now friends",
                            "createdAt": "2026-08-01T00:00:01Z",
                            "updatedAt": "2026-08-01T00:00:01Z"
                        }
                    ],
                    "nextCursor": ""
                })
                .to_string(),
            )
            .create_async()
            .await;

        let loaded = ctx.list_conversations("space_owner_main").await.unwrap();
        assert!(!loaded.chat_summaries.contains_key("friend-only-event"));
        let replaced = &loaded.chat_summaries["friend-with-history"].latest_activity;
        assert_eq!(replaced.message_id.as_deref(), Some("msg-1"));
        assert_eq!(
            replaced.content.as_ref().unwrap().as_ref().unwrap().text,
            "hello"
        );
        conversations.assert_async().await;
        history_thread.assert_async().await;
        event_only_thread.assert_async().await;
    }
}
