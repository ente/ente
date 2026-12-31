use ente_core::push::{self, PushApp};
use serde::Deserialize;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PushKind {
    PostCreated,
    PostLiked,
    Comment,
    CommentReply,
    CommentReaction,
    MessageSent,
    PostReplied,
    MessageLiked,
    PokeSent,
    FriendRequested,
    FriendAdded,
    Unknown,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PushRefresh {
    Feed,
    Post,
    Comments,
    Messages,
    People,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PushTarget {
    Post,
    Chat,
    Poke,
    Friends,
    Home,
}

#[derive(Debug)]
pub struct PushEvent {
    pub kind: PushKind,
    pub refresh: PushRefresh,
    pub target: PushTarget,
    pub actor_space_id: String,
    pub actor_slug: String,
    pub post_space_id: Option<String>,
    pub post_id: Option<i64>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Payload {
    v: u32,
    kind: String,
    actor_space_id: String,
    actor_slug: Option<String>,
    post_space_id: Option<String>,
    post_id: Option<i64>,
}

pub fn decrypt(ciphertext: &[u8], private_key: &[u8]) -> Option<PushEvent> {
    use PushKind::*;
    use PushRefresh::{Comments, Feed, Messages, People};
    use PushTarget::{Chat, Friends, Home, Poke, Post};

    let plaintext = push::open(ciphertext, private_key, PushApp::Space).ok()?;
    let payload: Payload = serde_json::from_slice(&plaintext).ok()?;
    if payload.v != 1 || payload.actor_space_id.trim().is_empty() {
        return None;
    }
    let (kind, refresh, target) = match payload.kind.as_str() {
        "post_created" => (PostCreated, Feed, Post),
        "post_liked" => (PostLiked, PushRefresh::Post, Post),
        "comment" => (Comment, Comments, Post),
        "comment_reply" => (CommentReply, Comments, Post),
        "comment_reaction" => (CommentReaction, Comments, Post),
        "message_sent" => (MessageSent, Messages, Chat),
        "post_replied" => (PostReplied, Messages, Chat),
        "message_liked" => (MessageLiked, Messages, Chat),
        "poke_sent" => (PokeSent, Feed, Poke),
        "friend_requested" => (FriendRequested, People, Friends),
        "friend_added" => (FriendAdded, People, Chat),
        kind if kind.trim().is_empty() => return None,
        _ => (Unknown, Feed, Home),
    };
    Some(PushEvent {
        kind,
        refresh,
        target,
        actor_space_id: payload.actor_space_id,
        actor_slug: payload
            .actor_slug
            .filter(|slug| !slug.trim().is_empty())
            .unwrap_or_default(),
        post_space_id: payload.post_space_id.filter(|id| !id.trim().is_empty()),
        post_id: payload.post_id.filter(|id| *id > 0),
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use ente_core::crypto::hpke;

    #[test]
    fn key_generation_and_round_trip() {
        let pair = push::generate_key();
        let private_key = pair.secret_key.as_bytes();
        let public_key = pair.public_key.as_bytes();
        assert_eq!(private_key.len(), hpke::SecretKey::BYTES);
        assert_eq!(public_key.len(), hpke::PublicKey::BYTES);

        let plaintext = b"{\"v\":1,\"kind\":\"poke_sent\",\"actorSpaceId\":\"space_a\"}";
        let sealed = hpke::seal(plaintext, &pair.public_key, b"ente-space-push-v1", &[]).unwrap();

        let opened = decrypt(&sealed, private_key).unwrap();
        assert_eq!(opened.kind, PushKind::PokeSent);
        assert_eq!(opened.actor_space_id, "space_a");

        let wrong_info = hpke::seal(plaintext, &pair.public_key, b"ente-push", &[]).unwrap();
        assert!(decrypt(&wrong_info, private_key).is_none());

        let other = push::generate_key();
        assert!(decrypt(&sealed, other.secret_key.as_bytes()).is_none());
        assert!(decrypt(&sealed, &[0u8; 31]).is_none());
        assert!(decrypt(&sealed[..hpke::OVERHEAD], private_key).is_none());
        assert!(decrypt(&vec![0u8; push::MAX_CIPHERTEXT_BYTES + 1], private_key).is_none());
    }
}
