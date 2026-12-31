uniffi::setup_scaffolding!("space");
accounts::uniffi_reexport_scaffolding!();

mod push;
pub use push::*;

use std::{path::Path, sync::Arc};

use accounts::RustLoginStore;
pub use ente_space::{UsernameProblem, models::ChatSummary};
use ente_space_native::SpaceSession;
pub use ente_space_native::{
    AvatarChange, Comment, CommentReaction, Feed, Friend, FriendRequest, FriendState, LastMessage,
    Message, Messages, NewPhoto, NewVideo, People, Person, Photo, Placeholder, Post, PushPlatform,
    Quote, SessionError as SpaceError,
};
use uuid::Uuid;

#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Record)]
pub struct SpaceLimits {
    pub max_post_photos: u32,
    pub max_text_chars: u32,
    pub max_video_bytes: u64,
    pub max_video_duration_ms: u32,
    pub min_clip_duration_ms: u32,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Record)]
pub struct Dimensions {
    pub width: u32,
    pub height: u32,
}

#[uniffi::remote(Enum)]
pub enum UsernameProblem {
    Short,
    Long,
    Characters,
    Reserved,
}

#[uniffi::remote(Enum)]
pub enum AvatarChange {
    Keep,
    Remove,
    Replace { picture: Vec<u8> },
}

#[uniffi::remote(Record)]
pub struct Person {
    pub id: String,
    pub username: String,
    pub name: Option<String>,
    pub picture: Option<String>,
}

#[uniffi::remote(Record)]
pub struct Photo {
    pub picture: String,
    pub width: Option<i32>,
    pub height: Option<i32>,
    pub video: bool,
    pub thumb_hash: Option<String>,
}

#[uniffi::remote(Record)]
pub struct Post {
    pub id: i64,
    pub author: Person,
    pub caption: Option<String>,
    pub photos: Vec<Photo>,
    pub created_at_ms: i64,
    pub liked: bool,
    pub likes: i64,
    pub comments: i64,
    pub fresh: bool,
    pub readable: bool,
}

#[uniffi::remote(Record)]
pub struct Feed {
    pub posts: Vec<Post>,
    pub next: Option<String>,
}

#[uniffi::remote(Record)]
pub struct NewPhoto {
    pub bytes: Vec<u8>,
    pub width: i32,
    pub height: i32,
    pub video: Option<NewVideo>,
}

#[uniffi::remote(Record)]
pub struct NewVideo {
    pub path: String,
    pub duration_ms: u32,
}

#[uniffi::remote(Record)]
pub struct Friend {
    pub person: Person,
    pub unread: bool,
    pub last: Option<LastMessage>,
    pub chat: Option<ChatSummary>,
}

#[uniffi::remote(Record)]
pub struct ChatSummary {
    pub message_id: Option<String>,
    pub reaction: Option<String>,
    pub has_unread_activity: bool,
}

#[uniffi::export]
pub fn chat_needs_reload(
    summary: Option<ChatSummary>,
    latest_id: Option<String>,
    reaction: Option<String>,
    target_outside_page: bool,
) -> bool {
    ChatSummary::needs_reload(
        summary.as_ref(),
        latest_id.as_deref(),
        reaction.as_deref(),
        target_outside_page,
    )
}

#[uniffi::remote(Record)]
pub struct LastMessage {
    pub text: Option<String>,
    pub mine: bool,
    pub reaction: Option<String>,
    pub created_at_ms: i64,
}

#[uniffi::remote(Record)]
pub struct FriendRequest {
    pub id: i64,
    pub person: Person,
}

#[uniffi::remote(Record)]
pub struct People {
    pub friends: Vec<Friend>,
    pub requests: Vec<FriendRequest>,
    pub sent: Vec<FriendRequest>,
}

#[uniffi::remote(Enum)]
pub enum FriendState {
    Friends,
    Requested,
}

#[uniffi::remote(Record)]
pub struct CommentReaction {
    pub actor: Person,
    pub emoji: String,
    pub mine: bool,
}

#[uniffi::remote(Record)]
pub struct Comment {
    pub id: String,
    pub author: Person,
    pub text: String,
    pub created_at_ms: i64,
    pub can_delete: bool,
    pub reactions: Vec<CommentReaction>,
}

#[uniffi::remote(Record)]
pub struct Quote {
    pub post: i64,
    pub picture: Option<String>,
}

#[uniffi::remote(Record)]
pub struct Message {
    pub id: String,
    pub mine: bool,
    pub text: String,
    pub quote: Option<Quote>,
    pub reaction: Option<String>,
    pub created_at_ms: i64,
}

#[uniffi::remote(Record)]
pub struct Messages {
    pub messages: Vec<Message>,
    pub earlier: Option<String>,
}

#[uniffi::remote(Record)]
pub struct Placeholder {
    pub rgba: Vec<u8>,
    pub width: u32,
    pub height: u32,
}

#[uniffi::remote(Enum)]
pub enum PushPlatform {
    Ios,
    Android,
}

#[derive(Clone, PartialEq, Eq, uniffi::Record)]
pub struct PushKeyPair {
    pub private_key: Vec<u8>,
    pub public_key: Vec<u8>,
}

impl std::fmt::Debug for PushKeyPair {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("PushKeyPair")
            .field("private_key", &"[REDACTED]")
            .field("public_key_len", &self.public_key.len())
            .finish()
    }
}

#[uniffi::remote(Error)]
pub enum SpaceError {
    SignedOut,
    Unreadable,
    Locked,
    UsernameTaken,
    UsernameReserved,
    UsernameInvalid,
    SpaceExists,
    NotFound,
    FriendLimit,
    FriendNotReady,
    SelfFriend,
    PostLimit,
    Network,
    Invalid,
    Failed,
}

#[derive(uniffi::Object)]
pub struct SpaceLogin(SpaceSession);

fn parse_login(id: &str) -> Result<Uuid, SpaceError> {
    Uuid::parse_str(id).map_err(|_| SpaceError::Invalid)
}

#[uniffi::export(async_runtime = "tokio")]
pub async fn space_sign_in(
    logins: Arc<RustLoginStore>,
    login_id: String,
    root: String,
) -> Result<Arc<SpaceLogin>, SpaceError> {
    let session =
        SpaceSession::open(logins.inner(), parse_login(&login_id)?, Path::new(&root)).await?;
    Ok(Arc::new(SpaceLogin(session)))
}

#[uniffi::export]
pub fn space_restore(
    logins: Arc<RustLoginStore>,
    login_id: String,
    root: String,
) -> Result<Option<Arc<SpaceLogin>>, SpaceError> {
    Ok(
        SpaceSession::open_cached(logins.inner(), parse_login(&login_id)?, Path::new(&root))?
            .map(|session| Arc::new(SpaceLogin(session))),
    )
}

#[uniffi::export]
pub fn space_remove(login_id: String, root: String) -> Result<(), SpaceError> {
    SpaceSession::remove(Path::new(&root), parse_login(&login_id)?)
}

#[uniffi::export]
pub fn is_valid_emoji(emoji: String) -> bool {
    ente_space::is_valid_emoji(&emoji)
}

#[uniffi::export]
pub fn placeholder(thumb_hash: String) -> Option<Placeholder> {
    ente_space_native::placeholder(&thumb_hash)
}

#[uniffi::export]
pub fn generate_push_key() -> PushKeyPair {
    let pair = ente_space_native::generate_push_key();
    PushKeyPair {
        private_key: pair.secret_key.as_bytes().to_vec(),
        public_key: pair.public_key.as_bytes().to_vec(),
    }
}

#[uniffi::export]
pub fn decrypt_space_notification(
    ciphertext: Vec<u8>,
    private_key: Vec<u8>,
) -> Result<PushEvent, SpaceError> {
    ente_push::space::decrypt(&ciphertext, &private_key).ok_or(SpaceError::Invalid)
}

#[uniffi::export]
pub fn validate_username(username: String) -> Option<UsernameProblem> {
    ente_space::validate_username(&username)
}

#[uniffi::export]
pub fn sanitize_username(typed: String) -> String {
    ente_space::sanitize_username(&typed)
}

#[uniffi::export]
pub fn clip_dimensions(width: u32, height: u32) -> Dimensions {
    let (width, height) = ente_space::clip_dimensions(width, height);
    Dimensions { width, height }
}

#[uniffi::export]
pub fn space_limits() -> SpaceLimits {
    SpaceLimits {
        max_post_photos: ente_space::MAX_POST_PHOTOS as u32,
        max_text_chars: ente_space::MAX_SPACE_MESSAGE_TEXT_CHARS as u32,
        max_video_bytes: ente_space::MAX_SPACE_POST_PLAINTEXT_BYTES as u64,
        max_video_duration_ms: ente_space::MAX_VIDEO_DURATION_MS,
        min_clip_duration_ms: ente_space::MIN_CLIP_DURATION_MS,
    }
}

#[uniffi::export]
impl SpaceLogin {
    pub fn cached_space(&self) -> Option<Person> {
        self.0.cached_space()
    }

    pub fn cached_feed(&self) -> Option<Vec<Post>> {
        self.0.cached_feed()
    }

    pub fn mark_feed_seen(&self) {
        self.0.mark_feed_seen();
    }

    pub fn cached_own_posts(&self) -> Option<Vec<Post>> {
        self.0.cached_own_posts()
    }

    pub fn cached_people(&self) -> Option<People> {
        self.0.cached_people()
    }
}

#[uniffi::export(async_runtime = "tokio")]
impl SpaceLogin {
    pub async fn space(&self) -> Result<Option<Person>, SpaceError> {
        self.0.space().await
    }

    pub async fn username_available(&self, username: String) -> Result<bool, SpaceError> {
        self.0.username_available(&username).await
    }

    pub async fn save_profile(
        &self,
        name: String,
        username: String,
        avatar: AvatarChange,
    ) -> Result<Person, SpaceError> {
        self.0.save_profile(&name, &username, avatar).await
    }

    pub async fn feed(&self, cursor: Option<String>) -> Result<Feed, SpaceError> {
        self.0.feed(cursor).await
    }

    pub async fn own_posts(&self, cursor: Option<String>) -> Result<Feed, SpaceError> {
        self.0.own_posts(cursor).await
    }

    pub async fn post(&self, author: String, post: i64) -> Result<Post, SpaceError> {
        self.0.post(&author, post).await
    }

    pub async fn like(&self, author: String, post: i64, like: bool) -> Result<(), SpaceError> {
        self.0.like(&author, post, like).await
    }

    pub async fn publish(
        &self,
        photos: Vec<NewPhoto>,
        caption: Option<String>,
        request: String,
    ) -> Result<Post, SpaceError> {
        self.0.publish(&photos, caption.as_deref(), request).await
    }

    pub async fn delete_post(&self, post: i64) -> Result<(), SpaceError> {
        self.0.delete_post(post).await
    }

    pub async fn people(&self) -> Result<People, SpaceError> {
        self.0.people().await
    }

    pub async fn add_friend(&self, username: String) -> Result<FriendState, SpaceError> {
        self.0.add_friend(&username).await
    }

    pub async fn accept_request(&self, request: i64) -> Result<(), SpaceError> {
        self.0.accept_request(request).await
    }

    pub async fn remove_request(&self, request: i64) -> Result<(), SpaceError> {
        self.0.remove_request(request).await
    }

    pub async fn unfriend(&self, friend: String) -> Result<(), SpaceError> {
        self.0.unfriend(&friend).await
    }

    pub async fn mark_read(&self, friend: String) -> Result<(), SpaceError> {
        self.0.mark_read(&friend).await
    }

    pub async fn poke(&self, friend: String) -> Result<(), SpaceError> {
        self.0.poke(&friend).await
    }

    pub async fn comments(&self, author: String, post: i64) -> Result<Vec<Comment>, SpaceError> {
        self.0.comments(&author, post).await
    }

    pub async fn add_comment(
        &self,
        author: String,
        post: i64,
        id: String,
        text: String,
    ) -> Result<(), SpaceError> {
        self.0.add_comment(&author, post, &id, &text).await
    }

    pub async fn delete_comment(&self, post: i64, comment: String) -> Result<(), SpaceError> {
        self.0.delete_comment(post, &comment).await
    }

    pub async fn react_to_comment(
        &self,
        author: String,
        post: i64,
        comment: String,
        emoji: Option<String>,
    ) -> Result<(), SpaceError> {
        self.0
            .react_to_comment(&author, post, &comment, emoji.as_deref())
            .await
    }

    pub async fn remove_comment_reaction(
        &self,
        post: i64,
        comment: String,
        actor: String,
    ) -> Result<(), SpaceError> {
        self.0.remove_comment_reaction(post, &comment, &actor).await
    }

    pub async fn messages(
        &self,
        friend: String,
        before: Option<String>,
    ) -> Result<Messages, SpaceError> {
        self.0.messages(&friend, before).await
    }

    pub async fn send_message(&self, friend: String, text: String) -> Result<Message, SpaceError> {
        self.0.send_message(&friend, &text).await
    }

    pub async fn reply_to_post(
        &self,
        author: String,
        post: i64,
        picture: Option<String>,
        text: String,
    ) -> Result<Message, SpaceError> {
        self.0
            .reply_to_post(&author, post, picture.as_deref(), &text)
            .await
    }

    pub async fn react(
        &self,
        friend: String,
        message: String,
        emoji: Option<String>,
    ) -> Result<(), SpaceError> {
        self.0.react(&friend, &message, emoji.as_deref()).await
    }

    pub async fn picture(&self, id: String) -> Result<Vec<u8>, SpaceError> {
        self.0.picture(&id).await
    }

    pub async fn save_video(&self, picture: String, path: String) -> Result<(), SpaceError> {
        self.0.save_video(&picture, Path::new(&path)).await
    }

    pub async fn register_push_token(
        &self,
        fcm_token: String,
        platform: PushPlatform,
        public_key: Vec<u8>,
    ) -> Result<(), SpaceError> {
        self.0
            .register_push_token(&fcm_token, platform, &public_key)
            .await
    }

    pub async fn unregister_push_token(&self) -> Result<(), SpaceError> {
        self.0.unregister_push_token().await
    }
}
