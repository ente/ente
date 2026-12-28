use std::collections::BTreeMap;

use futures_util::{StreamExt, stream};

use crate::{
    SessionError, SessionResult, SpaceSession,
    pictures::{object_key, photo_id},
    session::millis,
};

const PAGE: i32 = 100;
const QUOTES_AT_ONCE: usize = 8;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Quote {
    pub post: i64,
    pub picture: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Message {
    pub id: String,
    pub mine: bool,
    pub text: String,
    pub quote: Option<Quote>,
    // Only the person a message was sent to can leave a heart on it.
    pub loved: bool,
    pub created_at_ms: i64,
}

pub struct Messages {
    pub messages: Vec<Message>,
    pub earlier: Option<String>,
}

type QuotedPhotos = BTreeMap<i64, Vec<String>>;

impl SpaceSession {
    pub async fn messages(&self, friend: &str, before: Option<String>) -> SessionResult<Messages> {
        let own = self.own_id().await?;
        let page = self
            .call(
                self.ctx()
                    .list_message_thread(&own, friend, before, Some(PAGE)),
            )
            .await?;
        let quoted = self.quoted_photos(&own, &page.items).await;
        Ok(Messages {
            messages: page
                .items
                .into_iter()
                .rev()
                .filter_map(|message| open(&own, message, &quoted).transpose())
                .collect::<SessionResult<_>>()?,
            earlier: Some(page.next_cursor).filter(|cursor| !cursor.is_empty()),
        })
    }

    pub async fn send_message(&self, friend: &str, text: &str) -> SessionResult<Message> {
        let own = self.own_id().await?;
        let sent = self
            .call(self.ctx().send_message(&own, friend, text))
            .await?;
        self.sent(&own, sent).await
    }

    pub async fn reply_to_post(
        &self,
        author: &str,
        post: i64,
        picture: Option<&str>,
        text: &str,
    ) -> SessionResult<Message> {
        let own = self.own_id().await?;
        let object_key = picture.map(object_key).transpose()?;
        let sent = self
            .call(
                self.ctx()
                    .reply_to_post(&own, author, post, text, object_key),
            )
            .await?;
        self.sent(&own, sent).await
    }

    pub async fn love(&self, message: &str, love: bool) -> SessionResult<()> {
        let own = self.own_id().await?;
        self.call(self.ctx().like_message(&own, message, love))
            .await?;
        Ok(())
    }

    async fn sent(&self, own: &str, message: ente_space::Message) -> SessionResult<Message> {
        let quoted = self
            .quoted_photos(own, std::slice::from_ref(&message))
            .await;
        open(own, message, &quoted)?.ok_or(SessionError::Failed)
    }

    async fn quoted_photos(&self, own: &str, messages: &[ente_space::Message]) -> QuotedPhotos {
        // A post reply goes to the author of the post.
        let posts: BTreeMap<_, _> = messages
            .iter()
            .filter_map(|message| Some((message.reply_post_id?, &message.recipient_space_id)))
            .collect();
        let photos: Vec<_> = posts
            .into_iter()
            .map(|(post, author)| self.object_keys(own, author, post))
            .collect();
        stream::iter(photos)
            .buffer_unordered(QUOTES_AT_ONCE)
            .collect()
            .await
    }

    // Empty when the post is gone or cannot be read, so that its thread still opens.
    async fn object_keys(&self, own: &str, author: &str, post: i64) -> (i64, Vec<String>) {
        let photos = match self.saved_photos(post) {
            Some(photos) => photos,
            None => {
                let fetched = self
                    .call(self.ctx().get_post(author, post, Some(own)))
                    .await;
                match fetched.ok().and_then(|fetched| fetched.content.ok()) {
                    Some(content) => {
                        self.save_photos(post, &content.photos);
                        content.photos
                    }
                    None => Vec::new(),
                }
            }
        };
        let keys = photos
            .into_iter()
            .map(|photo| photo.asset.object_key)
            .collect();
        (post, keys)
    }
}

fn open(
    own: &str,
    message: ente_space::Message,
    quoted: &QuotedPhotos,
) -> SessionResult<Option<Message>> {
    let (Ok(Some(content)), "regular" | "post_reply") = (message.content, message.kind.as_str())
    else {
        return Ok(None);
    };
    let quote = message.reply_post_id.map(|post| {
        let photos = &quoted[&post];
        let photo = match &content.reply_object_key {
            Some(object_key) => photos.iter().find(|photo| *photo == object_key),
            None => photos.first(),
        };
        Quote {
            post,
            picture: photo.map(|object_key| photo_id(post, object_key)),
        }
    });
    Ok(Some(Message {
        id: message.message_id,
        mine: message.sender_space_id == own,
        text: content.text,
        quote,
        loved: message.liked,
        created_at_ms: millis(&message.created_at)?,
    }))
}
