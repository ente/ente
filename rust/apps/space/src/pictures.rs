use std::{fs, path::Path};

use ente_space::{PostPhoto, ProfileAvatarResponse};

use crate::{SessionError, SessionResult, SpaceSession};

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

impl SpaceSession {
    pub async fn picture(&self, id: &str) -> SessionResult<Vec<u8>> {
        let picture = parse(id).ok_or(SessionError::Invalid)?;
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
        self.store().put_picture(id, &bytes);
        Ok(bytes)
    }

    pub async fn save_video(&self, picture: &str, path: &Path) -> SessionResult<()> {
        let Some(Picture::Photo { post, object_key }) = parse(picture) else {
            return Err(SessionError::Invalid);
        };
        let video = self
            .saved_photo(post, object_key)?
            .video
            .ok_or(SessionError::Invalid)?;
        let own = self.own_id().await?;
        let bytes = self
            .call(self.ctx().download_post_asset(&video.asset, Some(&own)))
            .await?;
        fs::write(path, bytes).map_err(|_| SessionError::Failed)
    }

    pub(crate) fn save_photos(&self, post: i64, photos: &[PostPhoto]) {
        if let Some(previous) = self.saved_photos(post) {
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
        self.store().put(&photos_row(post), &photos);
    }

    pub(crate) fn clear_photos(&self, post: i64) {
        self.save_photos(post, &[]);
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
}
