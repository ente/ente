pub use ente_push::space::{PushEvent, PushKind, PushRefresh, PushTarget};

#[uniffi::remote(Enum)]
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

#[uniffi::remote(Enum)]
pub enum PushRefresh {
    Feed,
    Post,
    Comments,
    Messages,
    People,
}

#[uniffi::remote(Enum)]
pub enum PushTarget {
    Post,
    Chat,
    Poke,
    Friends,
    Home,
}

#[uniffi::remote(Record)]
pub struct PushEvent {
    pub kind: PushKind,
    pub refresh: PushRefresh,
    pub target: PushTarget,
    pub actor_space_id: String,
    pub actor_slug: String,
    pub post_space_id: Option<String>,
    pub post_id: Option<i64>,
}
