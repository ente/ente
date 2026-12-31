use std::collections::BTreeMap;

use ente_space::{PostPhoto, QuotedPostPhotos, resolve_quoted_object_key};

use crate::{
    SessionError, SessionResult, SpaceSession,
    pictures::{object_key, photo_id},
    session::{CacheRevisions, millis},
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
    pub async fn messages(
        &self,
        friend: &str,
        mut before: Option<String>,
    ) -> SessionResult<Messages> {
        let own = self.own_id().await?;
        loop {
            let page = self
                .call(
                    self.ctx()
                        .list_message_thread(&own, friend, before, Some(PAGE)),
                )
                .await?;
            let quoted = self.quoted_photos(&own, &page.items).await?;
            let messages: Vec<Message> = page
                .items
                .into_iter()
                .rev()
                .filter_map(|message| open(&own, message, &quoted).transpose())
                .collect::<SessionResult<_>>()?;
            let earlier = Some(page.next_cursor).filter(|cursor| !cursor.is_empty());
            if !messages.is_empty() || earlier.is_none() {
                return Ok(Messages { messages, earlier });
            }
            before = earlier;
        }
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
        let photos_rev = self.cache_revisions().photos;
        let outcomes = self
            .call(self.ctx().resolve_quoted_post_photos(own, messages))
            .await?;
        let mut revs = self.cache_edits();
        Ok(self.apply_quoted_outcomes_locked(&mut revs, photos_rev, outcomes))
    }

    fn apply_quoted_outcomes_locked(
        &self,
        revs: &mut CacheRevisions,
        photos_rev: u64,
        outcomes: BTreeMap<i64, QuotedPostPhotos>,
    ) -> QuotedPhotos {
        let mut resolved = QuotedPhotos::new();
        let mut missing = Vec::new();
        // Save live quotes before clearing missing ones so a 404 bump cannot suppress live saves.
        for (post, outcome) in outcomes {
            match outcome {
                QuotedPostPhotos::Photos(photos) => {
                    self.save_photos_locked(revs, post, &photos, Some(photos_rev));
                    resolved.insert(post, photos);
                }
                QuotedPostPhotos::Missing => {
                    missing.push(post);
                    resolved.insert(post, Vec::new());
                }
                QuotedPostPhotos::Unavailable => {
                    resolved.insert(post, Vec::new());
                }
            }
        }
        for post in missing {
            self.remove_cached_post_locked(revs, post);
        }
        resolved
    }
}

fn open(
    own: &str,
    message: ente_space::Message,
    quoted: &QuotedPhotos,
) -> SessionResult<Option<Message>> {
    if !message.is_displayable() {
        return Ok(None);
    }
    let Ok(Some(content)) = message.content else {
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

#[cfg(test)]
mod tests {
    use super::*;
    use crate::pictures::tests::{sample_photo, session};

    #[test]
    fn quote_batch_saves_live_quotes_even_when_another_quote_is_missing() {
        let (_dir, session) = session();
        let missing_photo = sample_photo("friend-1", "old");
        let live_photo = sample_photo("friend-1", "live");
        let initial_rev = {
            let mut revs = session.cache_edits();
            let rev = revs.photos;
            session.save_photos_locked(&mut revs, 10, &[missing_photo], Some(rev));
            rev
        };
        let mut outcomes = BTreeMap::new();
        outcomes.insert(10, QuotedPostPhotos::Missing);
        outcomes.insert(11, QuotedPostPhotos::Photos(vec![live_photo]));
        let mut revs = session.cache_edits();
        let resolved = session.apply_quoted_outcomes_locked(&mut revs, initial_rev, outcomes);
        assert!(resolved[&10].is_empty());
        assert_eq!(resolved[&11].len(), 1);
        assert!(session.saved_photos(10).unwrap().is_empty());
        assert_eq!(session.saved_photos(11).unwrap().len(), 1);
    }
}
