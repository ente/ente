use std::{
    fs::File,
    io::{Read, Seek},
};

use ente_space::{
    MAX_POST_PHOTOS, MAX_SPACE_POST_PLAINTEXT_BYTES, PostPhoto, PostPhotoAssetOptions,
    PostVideoInput, PublishPhoto, ensure_supported_video, thumb_hash_jpeg,
};
use serde::{Deserialize, Serialize};

use crate::{
    Person, SessionError, SessionResult, SpaceSession,
    pictures::photo_id,
    session::{CacheRevisions, millis},
};

const FEED: &str = "feed/1";
const OWN_POSTS: &str = "own-posts/1";
const NEWEST_SEEN: &str = "newest-post-seen/1";

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Photo {
    pub picture: String,
    pub width: Option<i32>,
    pub height: Option<i32>,
    pub video: bool,
    pub thumb_hash: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Post {
    pub id: i64,
    pub author: Person,
    pub caption: Option<String>,
    pub photos: Vec<Photo>,
    pub created_at_ms: i64,
    pub liked: bool,
    // The server counts likes only for the author and sends everyone else 0.
    pub likes: i64,
    pub comments: i64,
    pub fresh: bool,
    pub readable: bool,
}

pub struct Feed {
    pub posts: Vec<Post>,
    pub next: Option<String>,
}

pub struct NewPhoto {
    pub bytes: Vec<u8>,
    pub width: i32,
    pub height: i32,
    pub video: Option<NewVideo>,
}

pub struct NewVideo {
    pub path: String,
    pub duration_ms: u32,
}

impl NewPhoto {
    fn video(&self) -> SessionResult<Option<(File, u32)>> {
        let Some(video) = &self.video else {
            return Ok(None);
        };
        let mut file = File::open(&video.path).map_err(|_| SessionError::Invalid)?;
        let size = file.metadata().map_err(|_| SessionError::Invalid)?.len();
        let mut start = [0; 12];
        file.read_exact(&mut start)
            .map_err(|_| SessionError::Invalid)?;
        ensure_supported_video(
            &start,
            usize::try_from(size).unwrap_or(usize::MAX),
            self.width,
            self.height,
            video.duration_ms,
        )
        .map_err(|_| SessionError::Invalid)?;
        file.rewind().map_err(|_| SessionError::Invalid)?;
        Ok(Some((file, video.duration_ms)))
    }
}

impl Photo {
    fn new(post: i64, photo: &PostPhoto) -> Self {
        let metadata = photo.metadata.as_ref();
        Self {
            picture: photo_id(post, &photo.asset.object_key),
            width: metadata.and_then(|metadata| metadata.width),
            height: metadata.and_then(|metadata| metadata.height),
            video: photo.video.is_some(),
            thumb_hash: metadata.and_then(|metadata| metadata.thumb_hash.clone()),
        }
    }
}

impl SpaceSession {
    pub fn cached_feed(&self) -> Option<Vec<Post>> {
        let seen = self.newest_seen();
        let mut posts: Option<Vec<Post>> = self.store().get(FEED);
        for post in posts.iter_mut().flatten() {
            post.fresh &= seen.is_some_and(|seen| post.created_at_ms > seen);
        }
        posts
    }

    pub fn mark_feed_seen(&self) {
        let posts: Option<Vec<Post>> = self.store().get(FEED);
        if let Some(newest) = posts.iter().flatten().next() {
            self.store().put(NEWEST_SEEN, &newest.created_at_ms);
        }
    }

    pub async fn feed(&self, cursor: Option<String>) -> SessionResult<Feed> {
        let own = self.own_id().await?;
        let first = cursor.is_none();
        let edits = self.cache_edits().feed;
        let page = self.call(self.ctx().list_feed(&own, cursor, None)).await?;
        let seen = self.newest_seen();
        let mut posts = Vec::with_capacity(page.items.len());
        for post in page.items {
            let mut post = self.opened(post)?;
            post.fresh =
                post.author.id != own && seen.is_some_and(|seen| post.created_at_ms > seen);
            posts.push(post);
        }
        if first {
            let revs = self.cache_edits();
            if revs.feed == edits {
                self.store().put(FEED, &posts);
                if seen.is_none() {
                    let newest = posts.first().map_or(0, |post| post.created_at_ms);
                    self.store().put(NEWEST_SEEN, &newest);
                }
            }
        }
        Ok(Feed {
            posts,
            next: Some(page.next_cursor).filter(|cursor| !cursor.is_empty()),
        })
    }

    pub fn cached_own_posts(&self) -> Option<Vec<Post>> {
        self.store().get(OWN_POSTS)
    }

    pub async fn own_posts(&self, cursor: Option<String>) -> SessionResult<Feed> {
        let own = self.own_id().await?;
        let first = cursor.is_none();
        let edits = self.cache_edits().own_posts;
        let page = self
            .call(self.ctx().list_posts(&own, Some(&own), cursor, None))
            .await?;
        let posts = page
            .items
            .into_iter()
            .map(|post| self.opened(post))
            .collect::<SessionResult<Vec<_>>>()?;
        if first {
            let revs = self.cache_edits();
            if revs.own_posts == edits {
                self.store().put(OWN_POSTS, &posts);
            }
        }
        Ok(Feed {
            posts,
            next: Some(page.next_cursor).filter(|cursor| !cursor.is_empty()),
        })
    }

    pub async fn post(&self, author: &str, post: i64) -> SessionResult<Post> {
        let own = self.own_id().await?;
        match self
            .call(self.ctx().get_post(author, post, Some(&own)))
            .await
        {
            Ok(loaded) => self.opened(loaded),
            Err(SessionError::NotFound) => {
                self.remove_cached_post(post);
                Err(SessionError::NotFound)
            }
            Err(error) => Err(error),
        }
    }

    pub async fn like(&self, author: &str, post: i64, like: bool) -> SessionResult<()> {
        let own = self.own_id().await?;
        if author == own {
            return Err(SessionError::Invalid);
        }
        self.call(self.ctx().like_post(&own, post, like)).await?;
        Ok(())
    }

    // Idempotency key: reuse `request` only to retry the same post.
    pub async fn publish(
        &self,
        photos: &[NewPhoto],
        caption: Option<&str>,
        request: String,
    ) -> SessionResult<Post> {
        if !(1..=MAX_POST_PHOTOS).contains(&photos.len()) {
            return Err(SessionError::Invalid);
        }
        let videos = photos
            .iter()
            .map(NewPhoto::video)
            .collect::<SessionResult<Vec<_>>>()?;
        let publish_photos = photos.iter().zip(videos).map(|(photo, video)| {
            let video = match video {
                Some((file, duration_ms)) => {
                    let mut bytes = Vec::new();
                    file.take(MAX_SPACE_POST_PLAINTEXT_BYTES as u64 + 1)
                        .read_to_end(&mut bytes)
                        .map_err(|_| ente_space::Error::InvalidInput("video read failed".into()))?;
                    Some(PostVideoInput { bytes, duration_ms })
                }
                None => None,
            };
            Ok(PublishPhoto {
                bytes: photo.bytes.clone(),
                options: PostPhotoAssetOptions {
                    width: Some(photo.width),
                    height: Some(photo.height),
                    thumb_hash: thumb_hash_jpeg(&photo.bytes),
                    ..Default::default()
                },
                video,
            })
        });
        let own = self.own_id().await?;
        let post = self
            .call(
                self.ctx()
                    .publish_post(&own, publish_photos, caption, Some(request)),
            )
            .await?;
        let post = self.opened(post)?;
        for (published, uploaded) in post.photos.iter().zip(photos) {
            self.store()
                .put_picture(&published.picture, &uploaded.bytes);
        }
        // A retried `request` can return an older, already-cached post.
        let mut revs = self.cache_edits();
        Self::edit_row(self.store(), &mut revs.own_posts, OWN_POSTS, |saved| {
            insert_newest(saved, post.clone());
        });
        Self::edit_row(self.store(), &mut revs.feed, FEED, |saved| {
            insert_newest(saved, post.clone());
        });
        Ok(post)
    }

    pub async fn delete_post(&self, post: i64) -> SessionResult<()> {
        let own = self.own_id().await?;
        self.call(self.ctx().delete_post(&own, post)).await?;
        self.remove_cached_post(post);
        Ok(())
    }

    pub(crate) fn remove_author_from_feed(&self, revs: &mut CacheRevisions, author: &str) {
        let removed_ids: Vec<i64> = self
            .store()
            .get::<Vec<Post>>(FEED)
            .into_iter()
            .flatten()
            .filter(|post| post.author.id == author)
            .map(|post| post.id)
            .collect();
        for post_id in removed_ids {
            self.clear_photos(post_id);
        }
        Self::edit_row(self.store(), &mut revs.feed, FEED, |saved| {
            saved.retain(|post| post.author.id != author);
        });
    }

    fn remove_cached_post(&self, post: i64) {
        self.clear_photos(post);
        let mut revs = self.cache_edits();
        Self::edit_row(self.store(), &mut revs.own_posts, OWN_POSTS, |saved| {
            saved.retain(|other| other.id != post);
        });
        Self::edit_row(self.store(), &mut revs.feed, FEED, |saved| {
            saved.retain(|other| other.id != post);
        });
    }

    fn newest_seen(&self) -> Option<i64> {
        self.store().get(NEWEST_SEEN)
    }

    fn edit_row(
        store: &crate::store::SpaceStore,
        rev: &mut u64,
        row: &str,
        edit: impl FnOnce(&mut Vec<Post>),
    ) {
        *rev += 1;
        if let Some(mut posts) = store.get(row) {
            edit(&mut posts);
            store.put(row, &posts);
        }
    }

    fn opened(&self, post: ente_space::Post) -> SessionResult<Post> {
        let created_at_ms = millis(&post.created_at)?;
        let readable = post.content.is_ok();
        let (caption, photos) = match post.content {
            Ok(content) => {
                let photos = content
                    .photos
                    .iter()
                    .map(|photo| Photo::new(post.post_id, photo))
                    .collect();
                self.save_photos(post.post_id, &content.photos);
                (content.caption, photos)
            }
            Err(_) => (None, Vec::new()),
        };
        Ok(Post {
            id: post.post_id,
            author: post.author.into(),
            caption,
            photos,
            created_at_ms,
            liked: post.viewer_liked,
            likes: post.like_count,
            comments: post.comment_count,
            fresh: false,
            readable,
        })
    }
}

fn insert_newest(saved: &mut Vec<Post>, post: Post) {
    saved.retain(|other| other.id != post.id);
    let newer = saved.partition_point(|other| other.created_at_ms > post.created_at_ms);
    saved.insert(newer, post);
}
