use std::{collections::BTreeSet, fs, path::Path};

use ente_space::{PostPhoto, ProfileAvatarResponse};

use crate::{SessionError, SessionResult, SpaceSession, session::CacheRevisions};

enum Picture<'a> {
    Avatar {
        space: &'a str,
        object: &'a str,
        key_version: i32,
    },
    Photo {
        post: i64,
        object_key: &'a str,
    },
}

pub(crate) fn avatar_id(space: &str, avatar: &ProfileAvatarResponse) -> String {
    format!("avatar/{space}/{}/{}", avatar.object_id, avatar.key_version)
}

pub(crate) fn photo_id(post: i64, object_key: &str) -> String {
    format!("photo/{post}/{object_key}")
}

pub(crate) fn object_key(photo_id: &str) -> SessionResult<&str> {
    match parse(photo_id) {
        Some(Picture::Photo { object_key, .. }) => Ok(object_key),
        _ => Err(SessionError::Invalid),
    }
}

fn parse(id: &str) -> Option<Picture<'_>> {
    let (kind, rest) = id.split_once('/')?;
    match kind {
        "avatar" => {
            let (space, rest) = rest.split_once('/')?;
            let (object, key_version) = rest.split_once('/')?;
            Some(Picture::Avatar {
                space,
                object,
                key_version: key_version.parse().ok()?,
            })
        }
        "photo" => {
            let (post, object_key) = rest.split_once('/')?;
            Some(Picture::Photo {
                post: post.parse().ok()?,
                object_key,
            })
        }
        _ => None,
    }
}

fn photos_row(post: i64) -> String {
    format!("post-photos/1:{post}")
}

fn author_posts_row(author: &str) -> String {
    format!("author-posts/1:{author}")
}

fn author_avatars_row(author: &str) -> String {
    format!("author-avatars/1:{author}")
}

const INDEXED_AUTHORS: &str = "indexed-authors/1";

impl SpaceSession {
    pub async fn picture(&self, id: &str) -> SessionResult<Vec<u8>> {
        let picture = parse(id).ok_or(SessionError::Invalid)?;
        let (people_rev, own_avatar_rev, photo) = {
            let revs = self.cache_edits();
            let photo = match picture {
                Picture::Avatar { .. } => {
                    if let Some(bytes) = self.store().picture(id) {
                        return Ok(bytes);
                    }
                    None
                }
                Picture::Photo { post, object_key } => {
                    let photo = self.saved_photo(post, object_key)?;
                    if let Some(bytes) = self.store().picture(id) {
                        return Ok(bytes);
                    }
                    Some(photo)
                }
            };
            (revs.people, revs.own_avatar, photo)
        };
        let own = self.own_id().await?;
        let bytes = match picture {
            Picture::Avatar {
                space,
                object,
                key_version,
            } => {
                self.call(self.ctx().download_profile_asset(
                    space,
                    Some(&own),
                    "avatar",
                    object,
                    key_version,
                ))
                .await?
            }
            Picture::Photo { .. } => {
                let photo = photo.ok_or(SessionError::Invalid)?;
                self.call(self.ctx().download_post_asset(&photo.asset, Some(&own)))
                    .await?
            }
        };
        let mut revs = self.cache_edits();
        match picture {
            Picture::Photo { post, object_key } => {
                self.saved_photo(post, object_key)?;
                self.store().put_picture(id, &bytes);
            }
            Picture::Avatar { space, .. } => {
                if space == own {
                    if revs.own_avatar != own_avatar_rev {
                        return Err(SessionError::Invalid);
                    }
                } else if revs.people != people_rev && !self.cached_people_knows(space) {
                    return Err(SessionError::Invalid);
                }
                self.store().put_picture(id, &bytes);
                self.note_avatar_locked(&mut revs, space, id);
            }
        }
        Ok(bytes)
    }

    pub async fn save_video(&self, picture: &str, path: &Path) -> SessionResult<()> {
        let Some(Picture::Photo { post, object_key }) = parse(picture) else {
            return Err(SessionError::Invalid);
        };
        let video = {
            let _revs = self.cache_edits();
            self.saved_photo(post, object_key)?
                .video
                .ok_or(SessionError::Invalid)?
        };
        let own = self.own_id().await?;
        let bytes = self
            .call(self.ctx().download_post_asset(&video.asset, Some(&own)))
            .await?;
        let _revs = self.cache_edits();
        let _ = self
            .saved_photo(post, object_key)?
            .video
            .ok_or(SessionError::Invalid)?;
        fs::write(path, bytes).map_err(|_| SessionError::Failed)
    }

    pub(crate) fn save_photos_locked(
        &self,
        revs: &mut CacheRevisions,
        post: i64,
        photos: &[PostPhoto],
        expected_photos_rev: Option<u64>,
    ) {
        if let Some(rev) = expected_photos_rev
            && (revs
                .evicted_posts
                .get(&post)
                .is_some_and(|&evicted| evicted > rev)
                || photos.iter().any(|photo| {
                    revs.evicted_authors
                        .get(&photo.asset.space_id)
                        .is_some_and(|&evicted| evicted > rev)
                }))
        {
            return;
        }
        let previous = self.saved_photos(post);
        if let Some(previous) = &previous {
            for old in previous {
                if !photos
                    .iter()
                    .any(|current| current.asset.object_key == old.asset.object_key)
                {
                    self.store()
                        .remove_picture(&photo_id(post, &old.asset.object_key));
                }
            }
        }
        let old_authors: BTreeSet<String> = previous
            .into_iter()
            .flatten()
            .map(|photo| photo.asset.space_id)
            .collect();
        let new_authors: BTreeSet<String> = photos
            .iter()
            .map(|photo| photo.asset.space_id.clone())
            .collect();
        for removed_author in old_authors.difference(&new_authors) {
            self.update_author_posts(removed_author, |posts| {
                posts.remove(&post);
            });
        }
        for added_author in new_authors.difference(&old_authors) {
            self.update_author_posts(added_author, |posts| {
                posts.insert(post);
            });
        }
        self.store().put(&photos_row(post), &photos);
    }

    pub(crate) fn clear_photos_locked(&self, revs: &mut CacheRevisions, post: i64) {
        revs.photos += 1;
        revs.evicted_posts.insert(post, revs.photos);
        self.save_photos_locked(revs, post, &[], None);
    }

    pub(crate) fn note_avatar_locked(&self, _revs: &mut CacheRevisions, space: &str, id: &str) {
        let row = author_avatars_row(space);
        let mut avatars: BTreeSet<String> = self.store().get(&row).unwrap_or_default();
        if avatars.insert(id.to_owned()) {
            self.store().put(&row, &avatars);
            self.update_indexed_authors(space, true);
        }
    }

    pub(crate) fn indexed_authors_locked(&self, _revs: &CacheRevisions) -> BTreeSet<String> {
        self.store().get(INDEXED_AUTHORS).unwrap_or_default()
    }

    pub(crate) fn evict_author_posts_locked(
        &self,
        revs: &mut CacheRevisions,
        author: &str,
        feed_post_ids: &[i64],
    ) {
        revs.photos += 1;
        revs.evicted_authors.insert(author.to_owned(), revs.photos);
        let posts_row = author_posts_row(author);
        let mut posts: BTreeSet<i64> = self.store().get(&posts_row).unwrap_or_default();
        posts.extend(feed_post_ids.iter().copied());
        for post_id in posts {
            self.save_photos_locked(revs, post_id, &[], None);
        }
        self.store().put(&posts_row, &BTreeSet::<i64>::new());
        let avatars: BTreeSet<String> = self
            .store()
            .get(&author_avatars_row(author))
            .unwrap_or_default();
        if avatars.is_empty() {
            self.update_indexed_authors(author, false);
        }
    }

    pub(crate) fn evict_author_avatars_locked(&self, _revs: &mut CacheRevisions, author: &str) {
        let avatars_row = author_avatars_row(author);
        let avatars: BTreeSet<String> = self.store().get(&avatars_row).unwrap_or_default();
        for avatar in avatars {
            self.store().remove_picture(&avatar);
        }
        self.store().put(&avatars_row, &BTreeSet::<String>::new());
        let posts: BTreeSet<i64> = self
            .store()
            .get(&author_posts_row(author))
            .unwrap_or_default();
        if posts.is_empty() {
            self.update_indexed_authors(author, false);
        }
    }

    #[cfg(test)]
    pub(crate) fn evict_author_locked(
        &self,
        revs: &mut CacheRevisions,
        author: &str,
        feed_post_ids: &[i64],
    ) {
        self.evict_author_posts_locked(revs, author, feed_post_ids);
        self.evict_author_avatars_locked(revs, author);
    }

    pub(crate) fn saved_photos(&self, post: i64) -> Option<Vec<PostPhoto>> {
        self.store().get(&photos_row(post))
    }

    fn saved_photo(&self, post: i64, object_key: &str) -> SessionResult<PostPhoto> {
        self.saved_photos(post)
            .into_iter()
            .flatten()
            .find(|photo| photo.asset.object_key == object_key)
            .ok_or(SessionError::Invalid)
    }

    fn update_author_posts(&self, author: &str, edit: impl FnOnce(&mut BTreeSet<i64>)) {
        let row = author_posts_row(author);
        let mut posts: BTreeSet<i64> = self.store().get(&row).unwrap_or_default();
        edit(&mut posts);
        let has_posts = !posts.is_empty();
        self.store().put(&row, &posts);
        if has_posts {
            self.update_indexed_authors(author, true);
        } else {
            let avatars: BTreeSet<String> = self
                .store()
                .get(&author_avatars_row(author))
                .unwrap_or_default();
            if avatars.is_empty() {
                self.update_indexed_authors(author, false);
            }
        }
    }

    fn update_indexed_authors(&self, author: &str, present: bool) {
        let mut authors: BTreeSet<String> = self.store().get(INDEXED_AUTHORS).unwrap_or_default();
        let changed = if present {
            authors.insert(author.to_owned())
        } else {
            authors.remove(author)
        };
        if changed {
            self.store().put(INDEXED_AUTHORS, &authors);
        }
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use crate::store::SpaceStore;
    use ente_core::{
        crypto::Key,
        http::{Api, ApiConfig, Http},
    };
    use ente_space::{AccountSpaceCtx, PostAsset};
    use uuid::Uuid;

    #[derive(Default)]
    struct DummyStorage;

    impl ente_accounts::store::Storage for DummyStorage {
        fn read_vault(&self) -> ente_accounts::store::Result<Option<Vec<u8>>> {
            Ok(None)
        }
        fn write_vault(&self, _bytes: &[u8]) -> ente_accounts::store::Result<()> {
            Ok(())
        }
        fn read_key(&self) -> ente_accounts::store::Result<Option<Vec<u8>>> {
            Ok(None)
        }
        fn write_key(&self, _bytes: &[u8]) -> ente_accounts::store::Result<()> {
            Ok(())
        }
    }

    pub(crate) fn session() -> (tempfile::TempDir, SpaceSession) {
        let dir = tempfile::tempdir().unwrap();
        let store = SpaceStore::open(dir.path(), Uuid::new_v4(), &Key::generate()).unwrap();
        let http = Http::new().unwrap();
        let api = Api::new(http, ApiConfig::new("http://127.0.0.1:9".into()));
        let logins = ente_accounts::store::LoginStore::new(
            ente_accounts::store::Client {
                package: "io.ente.space".into(),
                version: "test".into(),
            },
            "ente://passkey".into(),
            Box::new(DummyStorage),
        );
        let session = SpaceSession::for_test(
            AccountSpaceCtx::open_with_api(api, vec![0; Key::BYTES], None),
            logins,
            store,
        );
        (dir, session)
    }

    pub(crate) fn sample_photo(author: &str, object_key: &str) -> PostPhoto {
        PostPhoto {
            video: None,
            asset: PostAsset {
                space_id: author.into(),
                post_id: 99,
                object_key: object_key.into(),
                encrypted_post_key: String::new(),
                key_version: 1,
                size: None,
            },
            position: None,
            metadata: None,
        }
    }

    #[test]
    fn evicting_author_removes_indexed_photos_outside_feed_and_blocks_stale_writes() {
        let (_dir, session) = session();
        let photo = sample_photo("friend-1", "obj-99");
        let pic = photo_id(99, "obj-99");
        let avatar = "avatar/friend-1/av-1/1";
        let initial_rev = {
            let mut revs = session.cache_edits();
            let rev = revs.photos;
            session.save_photos_locked(&mut revs, 99, std::slice::from_ref(&photo), Some(rev));
            session.store().put_picture(&pic, b"bytes");
            session.store().put_picture(avatar, b"avatar");
            session.note_avatar_locked(&mut revs, "friend-1", avatar);
            rev
        };
        assert_eq!(
            session.store().picture(&pic).as_deref(),
            Some(&b"bytes"[..])
        );
        assert_eq!(
            session.store().picture(avatar).as_deref(),
            Some(&b"avatar"[..])
        );

        let mut revs = session.cache_edits();
        session.evict_author_locked(&mut revs, "friend-1", &[]);
        assert!(session.store().picture(&pic).is_none());
        assert!(session.store().picture(avatar).is_none());
        assert!(session.saved_photos(99).unwrap().is_empty());

        session.save_photos_locked(&mut revs, 99, &[photo], Some(initial_rev));
        assert!(session.saved_photos(99).unwrap().is_empty());
    }

    #[test]
    fn author_eviction_preserves_unaffected_posts_and_blocks_uncached_evicted_author() {
        let (_dir, session) = session();
        let initial_rev = session.cache_edits().photos;
        let evicted_cached = sample_photo("friend-1", "obj-1");
        let evicted_new = sample_photo("friend-1", "obj-2");
        let unaffected = sample_photo("friend-2", "obj-3");
        let mut revs = session.cache_edits();
        session.save_photos_locked(&mut revs, 10, std::slice::from_ref(&evicted_cached), None);

        session.evict_author_posts_locked(&mut revs, "friend-1", &[]);
        session.save_photos_locked(&mut revs, 10, &[evicted_cached], Some(initial_rev));
        session.save_photos_locked(&mut revs, 11, &[evicted_new], Some(initial_rev));
        session.save_photos_locked(
            &mut revs,
            12,
            std::slice::from_ref(&unaffected),
            Some(initial_rev),
        );

        assert!(session.saved_photos(10).unwrap().is_empty());
        assert!(session.saved_photos(11).is_none());
        assert_eq!(
            session.saved_photos(12).unwrap()[0].asset.object_key,
            unaffected.asset.object_key
        );
    }

    #[test]
    fn clearing_one_post_preserves_other_posts_from_same_author() {
        let (_dir, session) = session();
        let initial_rev = session.cache_edits().photos;
        let removed = sample_photo("friend-1", "obj-1");
        let kept = sample_photo("friend-1", "obj-2");
        let mut revs = session.cache_edits();

        session.clear_photos_locked(&mut revs, 20);
        session.save_photos_locked(&mut revs, 20, &[removed], Some(initial_rev));
        session.save_photos_locked(
            &mut revs,
            21,
            std::slice::from_ref(&kept),
            Some(initial_rev),
        );

        assert!(session.saved_photos(20).unwrap().is_empty());
        assert_eq!(
            session.saved_photos(21).unwrap()[0].asset.object_key,
            kept.asset.object_key
        );
    }
}
