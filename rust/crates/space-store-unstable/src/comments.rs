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
        let mut comments = Vec::new();
        let mut cursor: Option<String> = None;
        loop {
            let page = self
                .call(
                    self.ctx()
                        .list_comments(&own, author, post, cursor.as_deref()),
                )
                .await?;
            for comment in page.items {
                if let (Some(author), Some(text)) = (comment.author, comment.text) {
                    comments.push(Comment {
                        id: comment.comment_id,
                        author: author.into(),
                        text,
                        created_at_ms: millis(&comment.created_at)?,
                        can_delete: comment.can_delete,
                    });
                }
            }
            if page.next_cursor.is_empty() {
                return Ok(comments);
            }
            cursor = Some(page.next_cursor);
        }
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
                .create_comment(&own, author, post, id, None, text),
        )
        .await
    }

    pub async fn delete_comment(&self, post: i64, comment: &str) -> SessionResult<()> {
        let own = self.own_id().await?;
        self.call(self.ctx().delete_comment(&own, post, comment))
            .await
    }
}
