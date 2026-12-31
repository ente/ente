use std::collections::BTreeMap;

use serde::{Deserialize, Serialize};
use zeroize::ZeroizeOnDrop;

use crate::Result;
use crate::transport::{
    ProfileAvatarResponse, ProfileCoverResponse, SpaceActorResponse, SpaceFriendRequestResponse,
    SpaceKeyResponse, SpaceSentFriendRequestResponse,
};

#[derive(Clone)]
pub struct OpenAccountSpaceCtxInput {
    pub base_url: String,
    pub space_session_token: Option<String>,
    pub space_root_key: Vec<u8>,
    pub initial_owned_spaces: Option<Vec<SpaceKeyResponse>>,
    pub user_agent: Option<String>,
    pub client_package: Option<String>,
    pub client_version: Option<String>,
}

#[derive(Clone)]
pub struct OpenSpaceLinkCtxInput {
    pub base_url: String,
    pub space_slug: String,
    pub access_key: String,
    pub user_agent: Option<String>,
    pub client_package: Option<String>,
    pub client_version: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CreatedSpaceLink {
    pub space_id: String,
    pub space_slug: String,
    pub access_key: String,
}

#[derive(Clone)]
pub struct CreatedSpace {
    pub space_id: String,
    pub space_slug: String,
    pub key_version: i32,
    pub space_key: Vec<u8>,
    pub root_wrapped_space_key: String,
    pub encrypted_profile: String,
}

#[derive(Debug, Clone)]
pub struct DecryptedSpaceProfile {
    pub space_id: String,
    pub space_slug: String,
    pub version: i32,
    pub friends: i64,
    pub profile: Option<SpaceProfile>,
    pub avatar: Option<ProfileAvatarResponse>,
    pub cover: Option<ProfileCoverResponse>,
    pub updated_at: Option<String>,
}

pub struct Post {
    pub post_id: i64,
    pub space_id: String,
    pub space_slug: String,
    pub author: SpaceActor,
    pub content: Result<PostContent>,
    pub created_at: String,
    pub viewer_liked: bool,
    pub comment_count: i64,
    pub like_count: i64,
}

pub struct SpaceActor {
    pub space_id: String,
    pub space_slug: String,
    pub public_key: String,
    pub pq_public_key: String,
    pub key_version: i32,
    pub profile: Result<Option<SpaceProfile>>,
    pub avatar: Option<ProfileAvatarResponse>,
}

impl SpaceActor {
    pub(crate) fn from_response(
        actor: SpaceActorResponse,
        profile: Result<Option<SpaceProfile>>,
    ) -> Self {
        Self {
            space_id: actor.space_id,
            space_slug: actor.space_slug,
            public_key: actor.public_key,
            pq_public_key: actor.pq_public_key,
            key_version: actor.key_version,
            profile,
            avatar: actor.avatar,
        }
    }
}

pub struct SpaceFriend {
    pub friend: SpaceActor,
    pub share_key_version: i32,
    pub created_at: String,
}

pub struct SpaceFriendWithChat {
    pub friend: SpaceFriend,
    pub chat: Option<ConversationChatSummary>,
}

pub struct SpacePeople {
    pub friends: Vec<SpaceFriendWithChat>,
    pub requests: Vec<SpaceFriendRequest>,
    pub sent: Vec<SpaceSentFriendRequest>,
}

pub struct SpaceFriendRequest {
    pub request_id: i64,
    pub requester: SpaceActor,
    pub created_at: String,
}

impl From<SpaceFriendRequestResponse> for SpaceFriendRequest {
    fn from(request: SpaceFriendRequestResponse) -> Self {
        Self {
            request_id: request.request_id,
            requester: SpaceActor::from_response(request.requester, Ok(None)),
            created_at: request.created_at,
        }
    }
}

pub struct SpaceSentFriendRequest {
    pub request_id: i64,
    pub target: SpaceActor,
    pub created_at: String,
}

impl From<SpaceSentFriendRequestResponse> for SpaceSentFriendRequest {
    fn from(request: SpaceSentFriendRequestResponse) -> Self {
        Self {
            request_id: request.request_id,
            target: SpaceActor::from_response(request.target, Ok(None)),
            created_at: request.created_at,
        }
    }
}

pub struct PostContent {
    pub caption: Option<String>,
    pub photos: Vec<PostPhoto>,
}

impl PostContent {
    pub fn matches_upload_positions(&self, uploaded_count: usize) -> bool {
        // Go serializes position 0 with omitempty, so it arrives as None.
        self.photos.len() == uploaded_count
            && self.photos.iter().enumerate().all(|(index, photo)| {
                usize::try_from(photo.position.unwrap_or(0)).ok() == Some(index)
            })
    }
}

#[derive(Serialize, Deserialize, PartialEq, Eq)]
pub struct PostPhoto {
    pub video: Option<PostVideo>,
    pub asset: PostAsset,
    pub position: Option<i32>,
    pub metadata: Option<PostObjectMetadata>,
}

#[derive(Serialize, Deserialize, PartialEq, Eq)]
pub struct PostAsset {
    pub space_id: String,
    pub post_id: i64,
    pub object_key: String,
    pub encrypted_post_key: String,
    pub key_version: i32,
    pub size: Option<i64>,
}

#[derive(Serialize, Deserialize, PartialEq, Eq)]
pub struct PostVideo {
    pub asset: PostAsset,
    pub duration_ms: u32,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct SpaceProfile {
    pub full_name: Option<String>,
    pub display_name: Option<String>,
}

impl SpaceProfile {
    pub fn preferred_name(&self) -> Option<&str> {
        self.full_name.as_deref().or(self.display_name.as_deref())
    }

    // The web client writes the name under both keys and repeats the username.
    pub fn payload(name: &str, username: &str) -> Vec<u8> {
        serde_json::json!({ "displayName": name, "fullName": name, "username": username })
            .to_string()
            .into_bytes()
    }

    pub fn from_bytes(bytes: &[u8]) -> Result<Self> {
        if bytes.iter().all(u8::is_ascii_whitespace) {
            return Ok(Self::default());
        }
        let value: serde_json::Value = serde_json::from_slice(bytes).map_err(|error| {
            crate::Error::InvalidInput(format!("invalid profile JSON: {error}"))
        })?;
        let fields = value
            .as_object()
            .ok_or_else(|| crate::Error::InvalidInput("profile must be a JSON object".into()))?;
        let text = |key| {
            fields
                .get(key)
                .and_then(serde_json::Value::as_str)
                .map(str::trim)
                .filter(|value| !value.is_empty())
                .map(str::to_owned)
        };
        Ok(Self {
            full_name: text("fullName"),
            display_name: text("displayName"),
        })
    }
}

pub struct PostPage {
    pub items: Vec<Post>,
    pub next_cursor: String,
}

pub struct Message {
    pub message_id: String,
    pub kind: String,
    pub sender_space_id: String,
    pub recipient_space_id: String,
    pub content: Result<Option<MessageContent>>,
    pub reaction: Result<Option<String>>,
    pub reply_post_id: Option<i64>,
    pub reply_message_id: Option<String>,
    pub liked: bool,
    pub viewer_liked: bool,
    pub created_at: String,
    pub updated_at: String,
}

impl Message {
    pub fn is_displayable(&self) -> bool {
        matches!(self.content, Ok(Some(_)))
            && matches!(
                self.kind.as_str(),
                crate::client::MESSAGE_KIND_REGULAR | crate::client::MESSAGE_KIND_POST_REPLY
            )
    }
}

pub struct MessageContent {
    pub text: String,
    pub reply_object_key: Option<String>,
}

pub struct MessagePage {
    pub items: Vec<Message>,
    pub next_cursor: String,
}

pub struct Notification {
    pub post_space_id: Option<String>,
    pub post_owner_slug: Option<String>,
    pub comment_id: Option<String>,
    pub reply_to_id: Option<String>,
    pub notification_id: String,
    pub notification_ids: Vec<String>,
    pub kind: String,
    pub actors: Vec<SpaceActor>,
    pub actor_count: i64,
    pub post_id: Option<i64>,
    pub friend_request_id: Option<i64>,
    pub created_at: String,
    pub unread: bool,
}

pub struct NotificationPage {
    pub latest_post_created_at: Option<String>,
    pub items: Vec<Notification>,
    pub next_cursor: String,
}

pub struct MessageActivity {
    pub id: String,
    pub activity_type: String,
    pub kind: String,
    pub created_at: String,
    pub outgoing: bool,
    pub message_id: Option<String>,
    pub content: Result<Option<MessageContent>>,
    pub reaction: Result<Option<String>>,
    pub post_id: Option<i64>,
    pub post_space_id: Option<String>,
}

pub struct ConversationChatSummary {
    pub latest_activity: MessageActivity,
    pub unread_activities: Vec<MessageActivity>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ChatSummary {
    pub message_id: Option<String>,
    pub reaction: Option<String>,
    pub has_unread_activity: bool,
}

impl ChatSummary {
    pub fn needs_reload(
        summary: Option<&Self>,
        latest_id: Option<&str>,
        reaction: Option<&str>,
        target_outside_page: bool,
    ) -> bool {
        let Some(summary) = summary else {
            return latest_id.is_some();
        };
        if summary.has_unread_activity {
            return true;
        }
        match (summary.message_id.as_deref(), summary.reaction.as_deref()) {
            (None, _) => false,
            (_, Some(emoji)) => !target_outside_page && reaction != Some(emoji),
            (Some(id), None) => latest_id != Some(id) || reaction.is_some(),
        }
    }
}

impl ConversationChatSummary {
    pub fn has_unread(&self) -> bool {
        self.unread_activities.iter().any(|activity| {
            activity.activity_type != "message_like"
                && activity.kind != crate::client::MESSAGE_KIND_POKE
        })
    }
}

pub struct Conversations {
    pub friends: Vec<SpaceFriend>,
    pub chat_summaries: BTreeMap<String, ConversationChatSummary>,
    pub latest_post_created_at: Option<String>,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct PostObjectMetadata {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub duration_ms: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub variant: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub blur_hash: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub thumb_hash: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub width: Option<i32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub height: Option<i32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub media_type: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct MessagePayload {
    pub version: i32,
    pub kind: String,
    pub text: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reply_object_key: Option<String>,
}

#[derive(Clone, ZeroizeOnDrop)]
pub struct DecryptedFriendShare {
    pub friend: String,
    pub space_id: String,
    pub space_slug: String,
    pub space_key: Vec<u8>,
    pub key_version: i32,
}

#[derive(Clone)]
pub struct HydratedKeys {
    pub owned: Vec<(String, Vec<u8>)>,
    pub friends: Vec<DecryptedFriendShare>,
}

pub struct CommentReaction {
    pub actor: SpaceActor,
    pub emoji: String,
    pub is_own: bool,
}

pub struct Comment {
    pub comment_id: String,
    pub unread_notification_ids: Vec<String>,
    pub author: Option<SpaceActor>,
    pub parent_id: String,
    pub reply_to_id: String,
    pub text: Option<String>,
    pub deleted: bool,
    pub created_at: String,
    pub can_delete: bool,
    pub reactions: Vec<CommentReaction>,
}

pub struct CommentPage {
    pub items: Vec<Comment>,
    pub next_cursor: String,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn profile_names_are_optional_trimmed_strings() {
        let profile = SpaceProfile::from_bytes(
            br#"{"fullName":" Alice ","displayName":" A ","bio":"hello"}"#,
        )
        .unwrap();
        assert_eq!(profile.full_name.as_deref(), Some("Alice"));
        assert_eq!(profile.display_name.as_deref(), Some("A"));
        assert_eq!(profile.preferred_name(), Some("Alice"));
        assert_eq!(
            SpaceProfile {
                full_name: None,
                display_name: Some("A".into()),
            }
            .preferred_name(),
            Some("A")
        );
        assert_eq!(SpaceProfile::default().preferred_name(), None);
        for bytes in [b" ".as_slice(), br#"{"fullName":42,"displayName":" "}"#] {
            assert_eq!(
                SpaceProfile::from_bytes(bytes).unwrap(),
                SpaceProfile::default()
            );
        }
    }

    #[test]
    fn invalid_profile_payload_is_a_content_error() {
        for bytes in [b"{".as_slice(), b"null", b"[]", &[0xff]] {
            assert!(
                SpaceProfile::from_bytes(bytes)
                    .unwrap_err()
                    .is_content_error()
            );
        }
    }

    #[test]
    fn upload_position_matching_treats_omitted_position_as_zero() {
        let content = |positions: &[Option<i32>]| PostContent {
            caption: None,
            photos: positions
                .iter()
                .map(|&position| PostPhoto {
                    video: None,
                    asset: PostAsset {
                        space_id: "author".into(),
                        post_id: 1,
                        object_key: "key".into(),
                        encrypted_post_key: String::new(),
                        key_version: 1,
                        size: None,
                    },
                    position,
                    metadata: None,
                })
                .collect(),
        };
        assert!(content(&[None, Some(1)]).matches_upload_positions(2));
        assert!(content(&[Some(0), Some(1)]).matches_upload_positions(2));
        assert!(!content(&[Some(1)]).matches_upload_positions(2));
        assert!(!content(&[Some(1), Some(2)]).matches_upload_positions(2));
        assert!(!content(&[None, Some(2)]).matches_upload_positions(2));
    }

    #[test]
    fn conversation_has_unread_excludes_reactions_and_pokes() {
        let activity = |activity_type: &str, kind: &str| MessageActivity {
            id: "id".into(),
            activity_type: activity_type.into(),
            kind: kind.into(),
            created_at: "2026-08-01T00:00:00Z".into(),
            outgoing: false,
            message_id: None,
            content: Ok(None),
            reaction: Ok(None),
            post_id: None,
            post_space_id: None,
        };
        let summary = |unread_activities: Vec<MessageActivity>| ConversationChatSummary {
            latest_activity: activity("message", "regular"),
            unread_activities,
        };

        assert!(!summary(vec![activity("message_like", "regular")]).has_unread());
        assert!(!summary(vec![activity("message", "poke")]).has_unread());
        assert!(
            !summary(vec![
                activity("message", "poke"),
                activity("message_like", "regular"),
            ])
            .has_unread()
        );
        assert!(
            summary(vec![
                activity("message_like", "regular"),
                activity("message", "regular"),
            ])
            .has_unread()
        );
    }
}
