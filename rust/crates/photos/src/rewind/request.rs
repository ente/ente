use std::collections::HashSet;

use super::input::{RewindFile, RewindFileType, RewindLocation, RewindPerson, RewindVisibility};
use crate::collections::{Collection, Kind as AlbumKind, Visibility};
use crate::files::{File, Kind as FileKind};
use crate::people::Person;

const SCREENSHOT_NAME: &str = "screenshot";
const JUNK_ALBUM_NAMES: [&str; 18] = [
    SCREENSHOT_NAME,
    "whatsapp",
    "telegram",
    "download",
    "facebook",
    "instagram",
    "messenger",
    "twitter",
    "reddit",
    "discord",
    "signal",
    "viber",
    "wechat",
    "line",
    "meme",
    "internet",
    "saved images",
    "document",
];

pub struct RewindAlbums {
    user_id: i64,
    hidden: HashSet<i64>,
    archived: HashSet<i64>,
    junk: HashSet<i64>,
    screenshots: HashSet<i64>,
    shared: HashSet<i64>,
    favourites: Option<i64>,
}

impl RewindAlbums {
    pub fn new<'a>(user_id: i64, albums: impl IntoIterator<Item = &'a Collection>) -> Self {
        let mut roles = Self {
            user_id,
            hidden: HashSet::new(),
            archived: HashSet::new(),
            junk: HashSet::new(),
            screenshots: HashSet::new(),
            shared: HashSet::new(),
            favourites: None,
        };
        for album in albums {
            let owned = album.owner_id == user_id;
            let hidden = matches!(album.visibility, Visibility::Hidden);
            let archived = matches!(album.visibility, Visibility::Archived);
            let name = album.name.to_lowercase();
            let listed = owned && !hidden && album.kind != AlbumKind::Uncategorized;
            let shareable = match album.kind {
                AlbumKind::Album | AlbumKind::Folder => true,
                AlbumKind::Quicklink => album.has_sharees,
                _ => false,
            };
            for (role, applies) in [
                (&mut roles.hidden, hidden),
                (&mut roles.archived, archived),
                (
                    &mut roles.junk,
                    listed && !archived && JUNK_ALBUM_NAMES.iter().any(|junk| name.contains(junk)),
                ),
                (
                    &mut roles.screenshots,
                    listed && name.contains(SCREENSHOT_NAME),
                ),
                (
                    &mut roles.shared,
                    shareable && !hidden && (album.has_sharees || album.has_public_link || !owned),
                ),
            ] {
                if applies {
                    role.insert(album.id);
                }
            }
            if owned && album.kind == AlbumKind::Favorites && roles.favourites.is_none() {
                roles.favourites = Some(album.id);
            }
        }
        roles
    }

    pub fn rewind_file(
        &self,
        file: &File,
        album_ids: &[i64],
        utc_offset_seconds: i32,
    ) -> Option<RewindFile> {
        let in_any = |albums: &HashSet<i64>| album_ids.iter().any(|id| albums.contains(id));
        (file.owner_id == self.user_id).then(|| RewindFile {
            id: file.id,
            creation_time: file.created_at_micros,
            local_date_time: file.date_time.clone(),
            offset_time: file.offset_time.clone(),
            edited_time: file.edited_time,
            utc_offset_seconds,
            file_type: match file.kind {
                FileKind::Image => RewindFileType::Image,
                FileKind::Video => RewindFileType::Video,
                FileKind::LivePhoto => RewindFileType::LivePhoto,
                FileKind::Unknown => RewindFileType::Other,
            },
            location: file.location.as_ref().map(|location| RewindLocation {
                latitude: location.latitude,
                longitude: location.longitude,
            }),
            visibility: match file.visibility {
                Some(Visibility::Hidden) => RewindVisibility::Hidden,
                _ if in_any(&self.hidden) => RewindVisibility::Hidden,
                Some(Visibility::Archived) => RewindVisibility::Archived,
                _ if in_any(&self.archived) => RewindVisibility::Archived,
                _ => RewindVisibility::Visible,
            },
            is_favourite: self
                .favourites
                .is_some_and(|favourites| album_ids.contains(&favourites)),
            is_junk: in_any(&self.junk),
            is_screenshot: in_any(&self.screenshots),
            shared_album_ids: album_ids
                .iter()
                .copied()
                .filter(|id| self.shared.contains(id))
                .collect(),
            like_count: 0,
        })
    }
}

pub fn rewind_people<'a>(
    people: impl IntoIterator<Item = (&'a str, &'a Person)>,
    account_email: &str,
) -> (Vec<RewindPerson>, Option<String>) {
    let account_email = normalized_email(account_email);
    let mut me = None;
    let people = people
        .into_iter()
        .map(|(id, person)| {
            if me.is_none()
                && account_email.is_some()
                && person.email.as_deref().and_then(normalized_email) == account_email
            {
                me = Some(id.to_owned());
            }
            RewindPerson {
                id: id.to_owned(),
                is_ignored: person.hidden,
                is_hidden_from_memories: person.hidden_from_memories,
            }
        })
        .collect();
    (people, me)
}

fn normalized_email(email: &str) -> Option<String> {
    let email = email.trim();
    (!email.is_empty()).then(|| email.to_lowercase())
}

#[cfg(test)]
mod tests {
    use ente_core::crypto::{Header, Key};

    use super::*;
    use crate::files::Location;

    const USER: i64 = 7;
    const FRIEND: i64 = 8;

    fn album(id: i64, name: &str, kind: AlbumKind, visibility: Visibility) -> Collection {
        Collection {
            id,
            key: Key::generate(),
            name: name.to_owned(),
            kind,
            visibility,
            owner_id: USER,
            has_sharees: false,
            has_public_link: false,
            updated_at_micros: 0,
        }
    }

    fn file(id: i64, owner_id: i64, kind: FileKind) -> File {
        File {
            id,
            owner_id,
            updated_at_micros: 0,
            name: format!("{id}.jpg"),
            kind,
            created_at_micros: id * 10,
            modified_at_micros: None,
            location: None,
            caption: None,
            edited_name: None,
            edited_time: None,
            hash: None,
            date_time: None,
            offset_time: None,
            duration_seconds: None,
            width: None,
            height: None,
            size: None,
            visibility: None,
            key: Key::generate(),
            header: Header::try_from_slice(&[0; Header::BYTES]).unwrap(),
        }
    }

    fn person(email: Option<&str>, hidden: bool, hidden_from_memories: bool) -> Person {
        Person {
            name: "Ada".to_owned(),
            hidden,
            hidden_from_memories,
            email: email.map(str::to_owned),
            clusters: Vec::new(),
            rejected_face_ids: Vec::new(),
            manually_assigned: Vec::new(),
        }
    }

    fn albums() -> RewindAlbums {
        let shared_with_link = Collection {
            has_public_link: true,
            ..album(5, "Party", AlbumKind::Album, Visibility::Visible)
        };
        let shared_with_friend = Collection {
            has_sharees: true,
            ..album(6, "Trip", AlbumKind::Folder, Visibility::Visible)
        };
        let from_friend = Collection {
            owner_id: FRIEND,
            ..album(7, "Their WhatsApp", AlbumKind::Album, Visibility::Visible)
        };
        let quick_link = Collection {
            has_public_link: true,
            ..album(8, "Link", AlbumKind::Quicklink, Visibility::Visible)
        };
        let hidden_shared = Collection {
            has_sharees: true,
            ..album(9, "Secret", AlbumKind::Album, Visibility::Hidden)
        };
        RewindAlbums::new(
            USER,
            &[
                album(1, "Favourites", AlbumKind::Favorites, Visibility::Visible),
                album(2, "WhatsApp Images", AlbumKind::Album, Visibility::Visible),
                album(3, "Screenshots", AlbumKind::Folder, Visibility::Visible),
                album(4, "Old screenshots", AlbumKind::Album, Visibility::Archived),
                shared_with_link,
                shared_with_friend,
                from_friend,
                quick_link,
                hidden_shared,
                album(10, "Hidden", AlbumKind::DefaultHidden, Visibility::Hidden),
                album(
                    11,
                    "Favourites too",
                    AlbumKind::Favorites,
                    Visibility::Visible,
                ),
            ],
        )
    }

    #[test]
    fn files_take_their_flags_from_the_albums_they_are_in() {
        let albums = albums();
        let flags = |album_ids: &[i64]| {
            let file = albums
                .rewind_file(&file(1, USER, FileKind::Image), album_ids, 0)
                .unwrap();
            (
                file.visibility,
                file.is_favourite,
                file.is_junk,
                file.is_screenshot,
                file.shared_album_ids,
            )
        };

        assert_eq!(
            flags(&[1]),
            (RewindVisibility::Visible, true, false, false, vec![])
        );
        assert!(!flags(&[11]).1);
        assert_eq!(
            flags(&[2]),
            (RewindVisibility::Visible, false, true, false, vec![])
        );
        assert_eq!(
            flags(&[3]),
            (RewindVisibility::Visible, false, true, true, vec![])
        );
        assert_eq!(
            flags(&[4]),
            (RewindVisibility::Archived, false, false, true, vec![])
        );
        assert_eq!(
            flags(&[5, 6, 7, 8, 9]),
            (RewindVisibility::Hidden, false, false, false, vec![5, 6, 7])
        );
        assert_eq!(flags(&[4, 10]).0, RewindVisibility::Hidden);
    }

    #[test]
    fn file_visibility_wins_over_visible_albums() {
        let albums = albums();
        for (visibility, expected) in [
            (Visibility::Archived, RewindVisibility::Archived),
            (Visibility::Hidden, RewindVisibility::Hidden),
        ] {
            let mut photo = file(1, USER, FileKind::Image);
            photo.visibility = Some(visibility);
            assert_eq!(
                albums.rewind_file(&photo, &[1], 0).unwrap().visibility,
                expected
            );
        }
        let mut archived = file(1, USER, FileKind::Image);
        archived.visibility = Some(Visibility::Archived);
        assert_eq!(
            albums.rewind_file(&archived, &[10], 0).unwrap().visibility,
            RewindVisibility::Hidden
        );
    }

    #[test]
    fn only_own_files_are_kept_with_their_metadata() {
        let albums = albums();
        assert!(
            albums
                .rewind_file(&file(1, FRIEND, FileKind::Image), &[7], 0)
                .is_none()
        );
        let mut video = file(2, USER, FileKind::Video);
        video.date_time = Some("2026-05-03T10:00:00".to_owned());
        video.location = Some(Location {
            latitude: 52.37,
            longitude: 4.89,
        });
        assert_eq!(
            albums.rewind_file(&video, &[], 3600),
            Some(RewindFile {
                id: 2,
                creation_time: 20,
                local_date_time: Some("2026-05-03T10:00:00".to_owned()),
                offset_time: None,
                edited_time: None,
                utc_offset_seconds: 3600,
                file_type: RewindFileType::Video,
                location: Some(RewindLocation {
                    latitude: 52.37,
                    longitude: 4.89,
                }),
                visibility: RewindVisibility::Visible,
                is_favourite: false,
                is_junk: false,
                is_screenshot: false,
                shared_album_ids: vec![],
                like_count: 0,
            })
        );
        for (kind, expected) in [
            (FileKind::Image, RewindFileType::Image),
            (FileKind::LivePhoto, RewindFileType::LivePhoto),
            (FileKind::Unknown, RewindFileType::Other),
        ] {
            assert_eq!(
                albums
                    .rewind_file(&file(3, USER, kind), &[], 0)
                    .unwrap()
                    .file_type,
                expected
            );
        }
    }

    #[test]
    fn me_is_the_first_person_with_the_account_email() {
        let stranger = person(Some("grace@example.org"), false, false);
        let me = person(Some("  Ada@Example.org "), false, true);
        let duplicate = person(Some("ada@example.org"), true, false);
        let nameless = person(None, false, false);
        let people = [
            ("stranger", &stranger),
            ("nameless", &nameless),
            ("me", &me),
            ("duplicate", &duplicate),
        ];

        let (persons, me_person_id) = rewind_people(people, "ADA@example.org");
        assert_eq!(me_person_id.as_deref(), Some("me"));
        assert_eq!(
            persons,
            [
                ("stranger", false, false),
                ("nameless", false, false),
                ("me", false, true),
                ("duplicate", true, false),
            ]
            .map(|(id, is_ignored, is_hidden_from_memories)| RewindPerson {
                id: id.to_owned(),
                is_ignored,
                is_hidden_from_memories,
            })
        );
        assert_eq!(rewind_people(people, " ").1, None);
        let blank = person(Some(""), false, false);
        assert_eq!(rewind_people([("blank", &blank)], "").1, None);
    }
}
