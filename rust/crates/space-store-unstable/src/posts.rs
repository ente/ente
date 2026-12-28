use std::path::Path;

use ente_space::{PostPhoto, PostPhotoAssetOptions, PostPhotoInput, PostVideoInput};
use serde::{Deserialize, Serialize};

use crate::{
    Person, SessionError, SessionResult, SpaceSession, pictures::photo_id, session::millis,
    thumbhash::thumb_hash,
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
    // Makes `bytes` the cover of this video.
    pub video: Option<NewVideo>,
}

// An MP4 file of at most 20 seconds and 15 MB.
pub struct NewVideo {
    pub path: String,
    pub duration_ms: u32,
}

impl NewPhoto {
    fn video(&self) -> SessionResult<Option<PostVideoInput>> {
        let Some(video) = &self.video else {
            return Ok(None);
        };
        let path = Path::new(&video.path);
        PostVideoInput::open(path, self.width, self.height, video.duration_ms)
            .map(Some)
            .map_err(|_| SessionError::Invalid)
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

    // The server keeps no read state for posts. A friend's post stays fresh until this is called,
    // which the app does once the person has looked at the feed.
    pub fn mark_feed_seen(&self) {
        let posts: Option<Vec<Post>> = self.store().get(FEED);
        if let Some(newest) = posts.iter().flatten().next() {
            self.store().put(NEWEST_SEEN, &newest.created_at_ms);
        }
    }

    pub async fn feed(&self, cursor: Option<String>) -> SessionResult<Feed> {
        let own = self.own_id().await?;
        let first = cursor.is_none();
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
            self.store().put(FEED, &posts);
            // Nothing is fresh on the first load ever.
            if seen.is_none() {
                let newest = posts.first().map_or(0, |post| post.created_at_ms);
                self.store().put(NEWEST_SEEN, &newest);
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

    // The feed mixes everyone's posts by time, so a friend who posts a lot pushes the person's own
    // off the pages loaded so far.
    pub async fn own_posts(&self, cursor: Option<String>) -> SessionResult<Feed> {
        let own = self.own_id().await?;
        let first = cursor.is_none();
        let edits = *self.own_posts_edits();
        let page = self
            .call(self.ctx().list_posts(&own, Some(&own), cursor, None))
            .await?;
        let posts = page
            .items
            .into_iter()
            .map(|post| self.opened(post))
            .collect::<SessionResult<Vec<_>>>()?;
        if first {
            // This page can be older than a post or a deletion made while it was on its way.
            let latest = self.own_posts_edits();
            if *latest == edits {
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
        self.opened(
            self.call(self.ctx().get_post(author, post, Some(&own)))
                .await?,
        )
    }

    pub async fn like(&self, author: &str, post: i64, like: bool) -> SessionResult<()> {
        let own = self.own_id().await?;
        if author == own {
            return Err(SessionError::Invalid);
        }
        self.call(self.ctx().like_post(&own, post, like)).await?;
        Ok(())
    }

    // The server keeps one post for each `request`. Sending the same photos and caption again
    // under the same one after a failure cannot post them twice; anything else needs a new one.
    pub async fn publish(
        &self,
        photos: &[NewPhoto],
        caption: Option<&str>,
        request: String,
    ) -> SessionResult<Post> {
        let own = self.own_id().await?;
        let videos = photos
            .iter()
            .map(NewPhoto::video)
            .collect::<SessionResult<Vec<_>>>()?;
        let uploads = photos
            .iter()
            .zip(videos)
            .map(|(photo, video)| PostPhotoInput {
                bytes: photo.bytes.clone(),
                options: PostPhotoAssetOptions {
                    width: Some(photo.width),
                    height: Some(photo.height),
                    thumb_hash: thumb_hash(&photo.bytes),
                    ..Default::default()
                },
                video,
            });
        let caption = caption.map(str::trim).filter(|caption| !caption.is_empty());
        let created = self
            .call(self.ctx().create_photo_post_with_request_id(
                &own,
                uploads,
                caption,
                Some(request),
            ))
            .await?;
        let post = self.opened(created)?;
        for (published, uploaded) in post.photos.iter().zip(photos) {
            self.store()
                .put_picture(&published.picture, &uploaded.bytes);
        }
        // Repeating a `request` gives back its post, which can be saved already and no longer the
        // newest.
        self.edit_own_posts(|saved| {
            saved.retain(|other| other.id != post.id);
            let newer = saved.partition_point(|other| other.created_at_ms > post.created_at_ms);
            saved.insert(newer, post.clone());
        });
        Ok(post)
    }

    pub async fn delete_post(&self, post: i64) -> SessionResult<()> {
        let own = self.own_id().await?;
        self.call(self.ctx().delete_post(&own, post)).await?;
        self.save_photos(post, &[]);
        self.edit_own_posts(|saved| saved.retain(|other| other.id != post));
        Ok(())
    }

    fn newest_seen(&self) -> Option<i64> {
        self.store().get(NEWEST_SEEN)
    }

    fn edit_own_posts(&self, edit: impl FnOnce(&mut Vec<Post>)) {
        let mut edits = self.own_posts_edits();
        *edits += 1;
        if let Some(mut posts) = self.store().get(OWN_POSTS) {
            edit(&mut posts);
            self.store().put(OWN_POSTS, &posts);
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
