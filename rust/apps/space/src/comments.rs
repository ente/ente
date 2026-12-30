use crate::{Person, SessionResult, SpaceSession, session::millis};

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Comment {
    pub id: String,
    pub author: Person,
    pub text: String,
    pub created_at_ms: i64,
    pub can_delete: bool,
}

impl SpaceSession {
    pub async fn comments(&self, author: &str, post: i64) -> SessionResult<Vec<Comment>> {
        let own = self.own_id().await?;
        let items = self
            .call(self.ctx().list_all_comments(&own, author, post))
            .await?;
        items
            .into_iter()
            .filter_map(|comment| {
                let (Some(author), Some(text)) = (comment.author, comment.text) else {
                    return None;
                };
                Some(millis(&comment.created_at).map(|created_at_ms| Comment {
                    id: comment.comment_id,
                    author: author.into(),
                    text,
                    created_at_ms,
                    can_delete: comment.can_delete,
                }))
            })
            .collect()
    }

    // The server is idempotent by `id` for the same post and author.
    pub async fn add_comment(
        &self,
        author: &str,
        post: i64,
        id: &str,
        text: &str,
    ) -> SessionResult<()> {
        let own = self.own_id().await?;
        self.call(
            self.ctx()
                .create_comment_confirmed(&own, author, post, id, None, text),
        )
        .await
    }

    pub async fn delete_comment(&self, post: i64, comment: &str) -> SessionResult<()> {
        let own = self.own_id().await?;
        self.call(self.ctx().delete_comment(&own, post, comment))
            .await
    }
}
