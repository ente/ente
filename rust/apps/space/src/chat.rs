use std::collections::BTreeMap;

use ente_space::{PostPhoto, resolve_quoted_object_key};

use crate::{
    SessionError, SessionResult, SpaceSession,
    pictures::{object_key, photo_id},
    session::millis,
};

const PAGE: i32 = 100;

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
    // Only the recipient can react to a message.
    pub reaction: Option<String>,
    pub created_at_ms: i64,
}

pub struct Messages {
    pub messages: Vec<Message>,
    pub earlier: Option<String>,
}

type QuotedPhotos = BTreeMap<i64, Vec<PostPhoto>>;

impl SpaceSession {
    pub async fn messages(&self, friend: &str, before: Option<String>) -> SessionResult<Messages> {
        let own = self.own_id().await?;
        let page = self
            .call(
                self.ctx()
                    .list_message_thread(&own, friend, before, Some(PAGE)),
            )
            .await?;
        let quoted = self.quoted_photos(&own, &page.items).await?;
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
        self.sent(&own, sent)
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
        self.sent(&own, sent)
    }

    pub async fn react(
        &self,
        friend: &str,
        message: &str,
        emoji: Option<&str>,
    ) -> SessionResult<()> {
        let own = self.own_id().await?;
        self.call(
            self.ctx()
                .set_message_reaction(&own, friend, message, emoji),
        )
        .await
    }

    fn sent(&self, own: &str, message: ente_space::Message) -> SessionResult<Message> {
        let mut quoted = QuotedPhotos::new();
        if let Some(post) = message.reply_post_id {
            quoted.insert(post, self.saved_photos(post).unwrap_or_default());
        }
        open(own, message, &quoted)?.ok_or(SessionError::Failed)
    }

    async fn quoted_photos(
        &self,
        own: &str,
        messages: &[ente_space::Message],
    ) -> SessionResult<QuotedPhotos> {
        let photos_rev = self.cache_edits().photos;
        self.call(
            self.ctx()
                .resolve_quoted_post_photos(own, messages, |post, photos| {
                    let mut revs = self.cache_edits();
                    if photos.is_empty() {
                        self.remove_cached_post_locked(&mut revs, post);
                    } else {
                        self.save_photos_locked(&mut revs, post, photos, Some(photos_rev));
                    }
                }),
        )
        .await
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
        let photos = quoted.get(&post).map(Vec::as_slice).unwrap_or(&[]);
        let picture = resolve_quoted_object_key(photos, content.reply_object_key.as_deref())
            .map(|object_key| photo_id(post, object_key));
        Quote { post, picture }
    });
    Ok(Some(Message {
        id: message.message_id,
        mine: message.sender_space_id == own,
        text: content.text,
        quote,
        reaction: message.reaction.ok().flatten(),
        created_at_ms: millis(&message.created_at)?,
    }))
}
