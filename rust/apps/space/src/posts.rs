use std::{
    collections::BTreeSet,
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
        let (edits, photos_rev) = {
            let revs = self.cache_revisions();
            (revs.feed, revs.photos)
        };
        let page = self.call(self.ctx().list_feed(&own, cursor, None)).await?;
        let seen = self.newest_seen();
        let (mut posts, raw_photos) = open_page_items(page.items)?;
        for post in &mut posts {
            post.fresh =
                post.author.id != own && seen.is_some_and(|seen| post.created_at_ms > seen);
        }
        let mut revs = self.cache_edits();
        self.finish_page_locked(&mut revs, &mut posts, raw_photos, photos_rev);
        if first && revs.feed == edits {
            self.store().put(FEED, &posts);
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

    pub async fn own_posts(&self, cursor: Option<String>) -> SessionResult<Feed> {
        let own = self.own_id().await?;
        let first = cursor.is_none();
        let (edits, photos_rev) = {
            let revs = self.cache_revisions();
            (revs.own_posts, revs.photos)
        };
        let page = self
            .call(self.ctx().list_posts(&own, Some(&own), cursor, None))
            .await?;
        let (mut posts, raw_photos) = open_page_items(page.items)?;
        let mut revs = self.cache_edits();
        self.finish_page_locked(&mut revs, &mut posts, raw_photos, photos_rev);
        if first && revs.own_posts == edits {
            self.store().put(OWN_POSTS, &posts);
        }
        Ok(Feed {
            posts,
            next: Some(page.next_cursor).filter(|cursor| !cursor.is_empty()),
        })
    }

    fn finish_page_locked(
        &self,
        revs: &mut CacheRevisions,
        posts: &mut Vec<Post>,
        raw_photos: Vec<(i64, Vec<PostPhoto>)>,
        photos_rev: u64,
    ) {
        posts.retain(|post| !revs.is_post_evicted(post.id, &post.author.id, photos_rev));
        for (post_id, photos) in raw_photos {
            self.save_photos_locked(revs, post_id, &photos, Some(photos_rev));
        }
    }

    pub async fn post(&self, author: &str, post: i64) -> SessionResult<Post> {
        let own = self.own_id().await?;
        let photos_rev = self.cache_revisions().photos;
        match self
            .call(self.ctx().get_post_checked(author, post, Some(&own)))
            .await?
        {
            Some(loaded) => {
                let (post, photos) = open_post_parts(loaded)?;
                if let Some(photos) = photos {
                    let mut revs = self.cache_edits();
                    self.save_photos_locked(&mut revs, post.id, &photos, Some(photos_rev));
                }
                Ok(post)
            }
            None => {
                let mut revs = self.cache_edits();
                self.remove_cached_post_locked(&mut revs, post);
                Err(SessionError::NotFound)
            }
        }
    }

    pub async fn like(&self, author: &str, post: i64, like: bool) -> SessionResult<()> {
        let own = self.own_id().await?;
        if author == own {
            return Err(SessionError::Invalid);
        }
        self.call(self.ctx().like_post(&own, post, like)).await?;
        let mut revs = self.cache_edits();
        Self::edit_row(self.store(), &mut revs.feed, FEED, |saved| {
            if let Some(entry) = saved.iter_mut().find(|entry| entry.id == post) {
                entry.liked = like;
            }
        });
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
        let raw = self
            .call(
                self.ctx()
                    .publish_post(&own, publish_photos, caption, Some(request)),
            )
            .await?;
        let matches_upload = raw
            .content
            .as_ref()
            .is_ok_and(|content| content.matches_upload_positions(photos.len()));
        let (post, raw_photos) = open_post_parts(raw)?;
        // A retried `request` can return an older, already-cached post.
        let mut revs = self.cache_edits();
        if let Some(raw_photos) = raw_photos {
            self.save_photos_locked(&mut revs, post.id, &raw_photos, None);
        }
        if matches_upload {
            for (published, uploaded) in post.photos.iter().zip(photos) {
                self.store()
                    .put_picture(&published.picture, &uploaded.bytes);
            }
        }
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
        let mut revs = self.cache_edits();
        self.remove_cached_post_locked(&mut revs, post);
        Ok(())
    }

    pub(crate) fn cached_feed_authors_locked(&self, _revs: &CacheRevisions) -> BTreeSet<String> {
        self.store()
            .get::<Vec<Post>>(FEED)
            .into_iter()
            .flatten()
            .map(|post| post.author.id)
            .collect()
    }

    pub(crate) fn remove_author_posts_from_feed(&self, revs: &mut CacheRevisions, author: &str) {
        let removed_ids: Vec<i64> = self
            .store()
            .get::<Vec<Post>>(FEED)
            .into_iter()
            .flatten()
            .filter(|post| post.author.id == author)
            .map(|post| post.id)
            .collect();
        self.evict_author_posts_locked(revs, author, &removed_ids);
        Self::edit_row(self.store(), &mut revs.feed, FEED, |saved| {
            saved.retain(|post| post.author.id != author);
        });
    }

    pub(crate) fn remove_cached_post_locked(&self, revs: &mut CacheRevisions, post: i64) {
        self.clear_photos_locked(revs, post);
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
}

type OpenedPage = (Vec<Post>, Vec<(i64, Vec<PostPhoto>)>);

fn open_page_items(items: Vec<ente_space::Post>) -> SessionResult<OpenedPage> {
    let mut posts = Vec::with_capacity(items.len());
    let mut raw_photos = Vec::with_capacity(items.len());
    for raw in items {
        let (post, photos) = open_post_parts(raw)?;
        if let Some(photos) = photos {
            raw_photos.push((post.id, photos));
        }
        posts.push(post);
    }
    Ok((posts, raw_photos))
}

fn open_post_parts(post: ente_space::Post) -> SessionResult<(Post, Option<Vec<PostPhoto>>)> {
    let created_at_ms = millis(&post.created_at)?;
    let readable = post.content.is_ok();
    let (caption, photos, raw_photos) = match post.content {
        Ok(content) => {
            let photos = content
                .photos
                .iter()
                .map(|photo| Photo::new(post.post_id, photo))
                .collect();
            (content.caption, photos, Some(content.photos))
        }
        Err(_) => (None, Vec::new(), None),
    };
    Ok((
        Post {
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
        },
        raw_photos,
    ))
}

fn insert_newest(saved: &mut Vec<Post>, post: Post) {
    saved.retain(|other| other.id != post.id);
    let newer = saved.partition_point(|other| other.created_at_ms > post.created_at_ms);
    saved.insert(newer, post);
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::pictures::tests::{sample_photo, session};

    fn sample_post(id: i64, author: &str) -> Post {
        Post {
            id,
            author: Person {
                id: author.into(),
                username: author.into(),
                name: None,
                picture: None,
            },
            caption: None,
            photos: Vec::new(),
            created_at_ms: 0,
            liked: false,
            likes: 0,
            comments: 0,
            fresh: false,
            readable: true,
        }
    }

    #[test]
    fn finish_page_filters_evicted_posts_and_preserves_unaffected_metadata() {
        let (_dir, session) = session();
        let initial_rev = session.cache_edits().photos;
        let mut revs = session.cache_edits();
        session.clear_photos_locked(&mut revs, 1);
        session.evict_author_posts_locked(&mut revs, "gone", &[]);

        let mut posts = vec![
            sample_post(1, "kept"),
            sample_post(2, "gone"),
            sample_post(3, "kept"),
        ];
        let raw_photos = vec![
            (1, vec![sample_photo("kept", "obj-1")]),
            (2, vec![sample_photo("gone", "obj-2")]),
            (3, vec![sample_photo("kept", "obj-3")]),
        ];
        session.finish_page_locked(&mut revs, &mut posts, raw_photos, initial_rev);

        assert_eq!(
            posts.iter().map(|post| post.id).collect::<Vec<_>>(),
            vec![3]
        );
        assert!(session.saved_photos(1).unwrap().is_empty());
        assert!(session.saved_photos(2).is_none());
        assert_eq!(
            session.saved_photos(3).unwrap()[0].asset.object_key,
            "obj-3"
        );
    }
}
