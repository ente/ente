use super::{
    AccountSpaceCtx, MAX_SPACE_AVATAR_PLAINTEXT_BYTES, decrypt_space_profile,
    ensure_space_upload_size, ensure_supported_photo_bytes, map_account_error, map_session_error,
    space_profile_without_payload,
};
use crate::crypto::encrypt_secretbox_payload;
use crate::error::{Error, Result};
use crate::models::{DecryptedSpaceProfile, SpaceProfile};
use crate::transport::{
    ProfileAvatarPayload, ProfileAvatarResponse, ProfileCoverPayload, SpaceKeyResponse,
    SpaceProfileResponse, UpdateSpaceProfileRequest, UpdateSpaceProfileResponse,
};
use ente_core::b64;

pub enum ProfileAvatarChange<'a> {
    Keep,
    Remove,
    Replace(&'a [u8]),
}

pub struct SavedSpaceProfile {
    pub space_id: String,
    pub avatar: Option<ProfileAvatarResponse>,
    pub avatar_replaced: bool,
}

fn validate_avatar_change(avatar: &ProfileAvatarChange<'_>) -> Result<()> {
    if let ProfileAvatarChange::Replace(bytes) = avatar {
        ensure_supported_photo_bytes(bytes)?;
        ensure_space_upload_size("avatar", bytes.len(), MAX_SPACE_AVATAR_PLAINTEXT_BYTES)?;
    }
    Ok(())
}

impl AccountSpaceCtx {
    pub async fn get_space_profile_raw(
        &self,
        space_id: &str,
        viewer_space_id: Option<&str>,
        version: Option<i32>,
    ) -> Result<SpaceProfileResponse> {
        let mut query = Vec::new();
        if let Some(value) = viewer_space_id.filter(|value| !value.trim().is_empty()) {
            query.push(("viewerSpaceId", value.to_owned()));
        }
        if let Some(value) = version {
            query.push(("version", value.to_string()));
        }
        let path = format!("/spaces/{space_id}/profile");
        Ok(self
            .api()
            .get(&path)
            .query(&query)
            .send()
            .await?
            .error_for_status()
            .map_err(map_session_error)?
            .json()
            .await?)
    }

    pub async fn get_space_profile_decrypted(
        &self,
        space_id: &str,
        viewer_space_id: Option<&str>,
        version: Option<i32>,
    ) -> Result<DecryptedSpaceProfile> {
        let profile = self
            .get_space_profile_raw(space_id, viewer_space_id, version)
            .await?;
        let space_key = self
            .resolve_space_key_for_version_for_viewer(
                space_id,
                viewer_space_id,
                Some(profile.version),
            )
            .await?;
        let space_key = space_key.ok_or_else(|| {
            Error::InvalidInput(format!(
                "no key available for space {space_id} version {}",
                profile.version
            ))
        })?;
        decrypt_space_profile(&profile, &space_key)
    }

    pub async fn get_space_profile_for_display(
        &self,
        space_id: &str,
        viewer_space_id: Option<&str>,
        version: Option<i32>,
    ) -> Result<DecryptedSpaceProfile> {
        let profile = self
            .get_space_profile_raw(space_id, viewer_space_id, version)
            .await?;
        let space_key = self
            .resolve_space_key_for_version_for_viewer(
                space_id,
                viewer_space_id,
                Some(profile.version),
            )
            .await?;
        let Some(space_key) = space_key else {
            return Ok(space_profile_without_payload(&profile));
        };
        match decrypt_space_profile(&profile, &space_key) {
            Ok(decrypted) => Ok(decrypted),
            Err(error) if error.is_content_error() => {
                log::warn!("Space profile {space_id} fell back to public fields: {error}");
                Ok(space_profile_without_payload(&profile))
            }
            Err(error) => Err(error),
        }
    }

    pub async fn update_space_profile(
        &self,
        space_id: &str,
        profile: &[u8],
        avatar: Option<ProfileAvatarPayload>,
        remove_avatar: bool,
    ) -> Result<UpdateSpaceProfileResponse> {
        self.update_space_profile_assets(space_id, profile, avatar, None, remove_avatar, false)
            .await
    }

    pub async fn update_space_profile_with_avatar(
        &self,
        space_id: &str,
        profile: &[u8],
        avatar_bytes: &[u8],
    ) -> Result<UpdateSpaceProfileResponse> {
        let space_key = self
            .resolve_owned_space_key(space_id)
            .await?
            .ok_or_else(|| {
                Error::InvalidInput(format!("space {space_id} is not owned by the account"))
            })?;
        let avatar = self
            .upload_avatar(space_id, &space_key, avatar_bytes)
            .await?;
        self.update_space_profile(space_id, profile, Some(avatar), false)
            .await
    }

    pub async fn update_space_profile_with_cover(
        &self,
        space_id: &str,
        profile: &[u8],
        cover_bytes: &[u8],
    ) -> Result<UpdateSpaceProfileResponse> {
        let space_key = self
            .resolve_owned_space_key(space_id)
            .await?
            .ok_or_else(|| {
                Error::InvalidInput(format!("space {space_id} is not owned by the account"))
            })?;
        let cover = self.upload_cover(space_id, &space_key, cover_bytes).await?;
        self.update_space_profile_assets(space_id, profile, None, Some(cover), false, false)
            .await
    }

    pub async fn remove_space_profile_cover(
        &self,
        space_id: &str,
        profile: &[u8],
    ) -> Result<UpdateSpaceProfileResponse> {
        self.update_space_profile_assets(space_id, profile, None, None, false, true)
            .await
    }

    pub async fn remove_space_profile_avatar(
        &self,
        space_id: &str,
        profile: &[u8],
    ) -> Result<UpdateSpaceProfileResponse> {
        self.update_space_profile(space_id, profile, None, true)
            .await
    }

    pub async fn update_space_profile_assets(
        &self,
        space_id: &str,
        profile: &[u8],
        avatar: Option<ProfileAvatarPayload>,
        cover: Option<ProfileCoverPayload>,
        remove_avatar: bool,
        remove_cover: bool,
    ) -> Result<UpdateSpaceProfileResponse> {
        let space_key = self
            .resolve_owned_space_access(space_id)
            .await?
            .ok_or_else(|| {
                Error::InvalidInput(format!("space {space_id} is not owned by the account"))
            })?;
        let request = UpdateSpaceProfileRequest {
            key_version: space_key.key_version,
            encrypted_profile: b64::encode(&encrypt_secretbox_payload(
                &space_key.space_key,
                profile,
            )?),
            avatar,
            cover,
            remove_avatar,
            remove_cover,
        };
        let path = format!("/spaces/{space_id}/profile");
        let response = self
            .api()
            .post(&path)
            .json(&request)
            .send()
            .await?
            .error_for_status()
            .map_err(map_account_error)?
            .json()
            .await?;
        self.update_cached_owned_space_profile(space_id, request.encrypted_profile)?;
        Ok(response)
    }

    async fn update_space_profile_with_slug(
        &self,
        space_id: &str,
        current_slug: &str,
        new_slug: &str,
        name: &str,
        avatar: ProfileAvatarChange<'_>,
    ) -> Result<(UpdateSpaceProfileResponse, Option<Vec<SpaceKeyResponse>>)> {
        validate_avatar_change(&avatar)?;
        let mut slug = current_slug.to_owned();
        let mut refreshed_spaces = None;
        if slug != new_slug {
            slug = self.update_space_slug(space_id, new_slug).await?.space_slug;
            refreshed_spaces = Some(self.refresh_owned_spaces().await?);
        }
        let profile = SpaceProfile::payload(name, &slug);
        let updated = match avatar {
            ProfileAvatarChange::Keep => {
                self.update_space_profile(space_id, &profile, None, false)
                    .await?
            }
            ProfileAvatarChange::Remove => {
                self.remove_space_profile_avatar(space_id, &profile).await?
            }
            ProfileAvatarChange::Replace(picture) => {
                self.update_space_profile_with_avatar(space_id, &profile, picture)
                    .await?
            }
        };
        Ok((updated, refreshed_spaces))
    }

    pub async fn save_profile(
        &self,
        name: &str,
        username: &str,
        avatar: ProfileAvatarChange<'_>,
    ) -> Result<SavedSpaceProfile> {
        validate_avatar_change(&avatar)?;
        let name = name.trim();
        let existing = self.list_owned_spaces().await?.into_iter().next();
        let Some(space) = existing else {
            let created = match self
                .create_space(username, &SpaceProfile::payload(name, username))
                .await
            {
                Ok(created) => created,
                Err(Error::SpaceLimitReached) => {
                    let owned_spaces = self.refresh_owned_spaces().await?;
                    let Some(existing) = owned_spaces
                        .into_iter()
                        .next()
                        .filter(|space| space.space_slug.eq_ignore_ascii_case(username.trim()))
                    else {
                        return Err(Error::SpaceLimitReached);
                    };
                    let avatar_replaced = matches!(avatar, ProfileAvatarChange::Replace(_));
                    let (updated, _) = self
                        .update_space_profile_with_slug(
                            &existing.space_id,
                            &existing.space_slug,
                            &existing.space_slug,
                            name,
                            avatar,
                        )
                        .await?;
                    return Ok(SavedSpaceProfile {
                        space_id: existing.space_id,
                        avatar: updated.avatar,
                        avatar_replaced,
                    });
                }
                Err(error) => return Err(error),
            };
            self.refresh_owned_spaces().await?;
            let (avatar, avatar_replaced) = match avatar {
                ProfileAvatarChange::Replace(picture) => {
                    let payload = SpaceProfile::payload(name, &created.space_slug);
                    let updated = self
                        .update_space_profile_with_avatar(&created.space_id, &payload, picture)
                        .await?;
                    (updated.avatar, true)
                }
                ProfileAvatarChange::Keep | ProfileAvatarChange::Remove => (None, false),
            };
            return Ok(SavedSpaceProfile {
                space_id: created.space_id,
                avatar,
                avatar_replaced,
            });
        };

        let avatar_replaced = matches!(avatar, ProfileAvatarChange::Replace(_));
        let (updated, _) = self
            .update_space_profile_with_slug(
                &space.space_id,
                &space.space_slug,
                username,
                name,
                avatar,
            )
            .await?;
        Ok(SavedSpaceProfile {
            space_id: space.space_id,
            avatar: updated.avatar,
            avatar_replaced,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::client::test_support::{owned_space_response, test_account_ctx_with_space_root_key};
    use crate::crypto::generate_key;
    use serde_json::json;

    #[tokio::test]
    async fn save_profile_handles_space_limit_conflict_by_slug_match() {
        let mut server = mockito::Server::new_async().await;
        let root_key = generate_key();
        let space_key = generate_key();
        let ctx = test_account_ctx_with_space_root_key(&server.url(), root_key.clone());

        let initial_owned = server
            .mock("GET", "/account/space")
            .expect(1)
            .with_status(200)
            .with_body("[]")
            .create_async()
            .await;
        let create_conflict = server
            .mock("POST", "/account/space")
            .expect(1)
            .with_status(409)
            .with_body(json!({ "code": "CONFLICT" }).to_string())
            .create_async()
            .await;
        let refreshed_other = server
            .mock("GET", "/account/space")
            .expect(1)
            .with_status(200)
            .with_body(owned_space_response(
                &root_key,
                &space_key,
                "space_existing",
                "other_slug",
                1,
            ))
            .create_async()
            .await;
        let no_update = server
            .mock("POST", "/spaces/space_existing/profile")
            .expect(0)
            .create_async()
            .await;
        let err = ctx
            .save_profile("River", "river.otter", ProfileAvatarChange::Keep)
            .await;
        assert!(matches!(err, Err(Error::SpaceLimitReached)));
        initial_owned.assert_async().await;
        create_conflict.assert_async().await;
        refreshed_other.assert_async().await;
        no_update.assert_async().await;
        drop(refreshed_other);
        drop(no_update);
        drop(create_conflict);

        let ctx_same = test_account_ctx_with_space_root_key(&server.url(), root_key.clone());
        let initial_empty = server
            .mock("GET", "/account/space")
            .expect(1)
            .with_status(200)
            .with_body("[]")
            .create_async()
            .await;
        let create_conflict = server
            .mock("POST", "/account/space")
            .expect(1)
            .with_status(409)
            .with_body(json!({ "code": "CONFLICT" }).to_string())
            .create_async()
            .await;
        let refreshed_same = server
            .mock("GET", "/account/space")
            .expect(1)
            .with_status(200)
            .with_body(owned_space_response(
                &root_key,
                &space_key,
                "space_existing",
                "river.otter",
                1,
            ))
            .create_async()
            .await;
        let update_profile = server
            .mock("POST", "/spaces/space_existing/profile")
            .expect(1)
            .with_status(200)
            .with_body(json!({ "status": "ok", "version": 2 }).to_string())
            .create_async()
            .await;
        let saved = ctx_same
            .save_profile("River", "river.otter", ProfileAvatarChange::Keep)
            .await
            .unwrap();
        assert_eq!(saved.space_id, "space_existing");
        assert!(!saved.avatar_replaced);
        initial_empty.assert_async().await;
        create_conflict.assert_async().await;
        refreshed_same.assert_async().await;
        update_profile.assert_async().await;
    }

    #[tokio::test]
    async fn save_profile_validates_avatar_before_create_or_rename() {
        let mut server = mockito::Server::new_async().await;
        let root_key = generate_key();
        let space_key = generate_key();
        let ctx = test_account_ctx_with_space_root_key(&server.url(), root_key.clone());

        let create = server
            .mock("POST", "/account/space")
            .expect(0)
            .create_async()
            .await;
        let rename = server
            .mock("POST", "/spaces/space_existing/slug")
            .expect(0)
            .create_async()
            .await;
        let update = server
            .mock("POST", "/spaces/space_existing/profile")
            .expect(0)
            .create_async()
            .await;

        assert!(matches!(
            ctx.save_profile("River", "river.otter", ProfileAvatarChange::Replace(b"bad"))
                .await,
            Err(Error::InvalidInput(_))
        ));
        let mut oversized = vec![0xff, 0xd8, 0xff];
        oversized.resize(MAX_SPACE_AVATAR_PLAINTEXT_BYTES + 1, 0);
        assert!(matches!(
            ctx.save_profile(
                "River",
                "river.otter",
                ProfileAvatarChange::Replace(&oversized)
            )
            .await,
            Err(Error::InvalidInput(_))
        ));

        let ctx_existing = test_account_ctx_with_space_root_key(&server.url(), root_key.clone());
        let owned = server
            .mock("GET", "/account/space")
            .expect(0)
            .with_status(200)
            .with_body(owned_space_response(
                &root_key,
                &space_key,
                "space_existing",
                "old_slug",
                1,
            ))
            .create_async()
            .await;
        assert!(matches!(
            ctx_existing
                .save_profile("River", "new_slug", ProfileAvatarChange::Replace(b"bad"))
                .await,
            Err(Error::InvalidInput(_))
        ));

        create.assert_async().await;
        rename.assert_async().await;
        update.assert_async().await;
        owned.assert_async().await;
    }
}
