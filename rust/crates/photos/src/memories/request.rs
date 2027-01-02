use std::collections::HashSet;

use ente_location::Coordinate;

use super::calendar::LocalDate;
use super::input::{MemoryFile, MemoryPerson};
use crate::collections::{Collection, Kind as AlbumKind, Visibility};
use crate::files::{File, Kind as FileKind};
use crate::people::Person;

pub(crate) const SCREENSHOT_ALBUM_NAME: &str = "screenshot";
const SCREENSHOT_NAMES: [&str; 2] = [SCREENSHOT_ALBUM_NAME, "screen shot"];
const JUNK_ALBUM_NAMES: [&str; 18] = [
    SCREENSHOT_ALBUM_NAME,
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

pub struct MemoryAlbums {
    user_id: i64,
    left_out: HashSet<i64>,
    junk: HashSet<i64>,
}

impl MemoryAlbums {
    pub fn new<'a>(user_id: i64, albums: impl IntoIterator<Item = &'a Collection>) -> Self {
        let mut roles = Self {
            user_id,
            left_out: HashSet::new(),
            junk: HashSet::new(),
        };
        for album in albums {
            if !matches!(album.visibility, Visibility::Visible) || is_screenshot_name(&album.name) {
                roles.left_out.insert(album.id);
            } else if album.owner_id == user_id
                && album.kind != AlbumKind::Uncategorized
                && is_junk_album_name(&album.name)
            {
                roles.junk.insert(album.id);
            }
        }
        roles
    }

    pub fn memory_file(
        &self,
        file: &File,
        album_ids: &[i64],
        local_time: i64,
    ) -> Option<MemoryFile> {
        let left_out = !matches!(file.visibility, None | Some(Visibility::Visible))
            || is_screenshot_name(&file.name)
            || album_ids.iter().any(|id| self.left_out.contains(id));
        (!left_out).then(|| MemoryFile {
            id: file.id,
            name: Some(file.name.clone()),
            creation_time: file.created_at_micros,
            local_date_time: file.date_time.clone(),
            local_time,
            collection_id: album_ids
                .iter()
                .find(|id| self.junk.contains(id))
                .or(album_ids.first())
                .copied(),
            location: file
                .location
                .as_ref()
                .map(|location| Coordinate::new(location.latitude, location.longitude)),
            shared: file.owner_id != self.user_id,
            is_video: file.kind == FileKind::Video,
        })
    }

    pub fn excluded_collection_ids(&self) -> Vec<i64> {
        let mut ids: Vec<i64> = self.junk.iter().copied().collect();
        ids.sort_unstable();
        ids
    }
}

#[derive(Debug, Default, PartialEq, Eq)]
pub struct MemoryPeople {
    pub people: Vec<MemoryPerson>,
    pub hidden_from_memories: Vec<String>,
    pub me_person_id: Option<String>,
}

pub fn memory_people<'a>(
    people: impl IntoIterator<Item = (&'a str, &'a Person)>,
    account_email: &str,
) -> MemoryPeople {
    let account_email = normalized_email(account_email);
    let mut memory_people = MemoryPeople::default();
    for (id, person) in people {
        if person.hidden_from_memories {
            memory_people.hidden_from_memories.push(id.to_owned());
            continue;
        }
        if memory_people.me_person_id.is_none()
            && account_email.is_some()
            && person.email.as_deref().and_then(normalized_email) == account_email
        {
            memory_people.me_person_id = Some(id.to_owned());
        }
        memory_people.people.push(MemoryPerson {
            id: id.to_owned(),
            is_ignored: person.hidden,
            birth_date: person.birth_date.as_deref().and_then(birth_date),
        });
    }
    memory_people
}

pub(crate) fn normalized_email(email: &str) -> Option<String> {
    let email = email.trim();
    (!email.is_empty()).then(|| email.to_lowercase())
}

pub fn is_screenshot_name(name: &str) -> bool {
    let name = name.to_lowercase();
    SCREENSHOT_NAMES
        .iter()
        .any(|screenshot| name.contains(screenshot))
}

pub fn is_junk_album_name(name: &str) -> bool {
    let name = name.to_lowercase();
    JUNK_ALBUM_NAMES.iter().any(|junk| name.contains(junk))
}

fn birth_date(text: &str) -> Option<LocalDate> {
    let mut parts = text.split('-');
    let mut number = |digits: usize| {
        parts
            .next()
            .filter(|part| part.len() == digits && part.bytes().all(|byte| byte.is_ascii_digit()))?
            .parse()
            .ok()
    };
    let date = LocalDate::new(number(4)?, number(2)?, number(2)?);
    parts.next().is_none().then_some(date)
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

    fn file(id: i64, owner_id: i64) -> File {
        File {
            id,
            owner_id,
            updated_at_micros: 0,
            name: format!("{id}.jpg"),
            kind: FileKind::Image,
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
            thumbnail_header: None,
        }
    }

    fn person(email: Option<&str>, hidden_from_memories: bool, birth_date: Option<&str>) -> Person {
        Person {
            name: "Ada".to_owned(),
            hidden: false,
            hidden_from_memories,
            email: email.map(str::to_owned),
            birth_date: birth_date.map(str::to_owned),
            clusters: Vec::new(),
            rejected_face_ids: Vec::new(),
            manually_assigned: Vec::new(),
        }
    }

    fn albums() -> MemoryAlbums {
        let friends_whatsapp = Collection {
            owner_id: FRIEND,
            ..album(5, "WhatsApp", AlbumKind::Album, Visibility::Visible)
        };
        let friends_screen_shots = Collection {
            owner_id: FRIEND,
            ..album(8, "Screen Shots", AlbumKind::Album, Visibility::Visible)
        };
        MemoryAlbums::new(
            USER,
            &[
                album(1, "Trips", AlbumKind::Album, Visibility::Visible),
                album(2, "WhatsApp Images", AlbumKind::Folder, Visibility::Visible),
                album(3, "Old", AlbumKind::Album, Visibility::Archived),
                album(4, "Hidden", AlbumKind::DefaultHidden, Visibility::Hidden),
                friends_whatsapp,
                album(
                    6,
                    "Downloads",
                    AlbumKind::Uncategorized,
                    Visibility::Visible,
                ),
                album(7, "Screenshots", AlbumKind::Folder, Visibility::Visible),
                friends_screen_shots,
            ],
        )
    }

    #[test]
    fn files_in_archived_or_hidden_albums_or_marked_so_are_left_out() {
        let albums = albums();
        assert!(albums.memory_file(&file(1, USER), &[1], 0).is_some());
        assert!(albums.memory_file(&file(1, USER), &[1, 3], 0).is_none());
        assert!(albums.memory_file(&file(1, USER), &[4, 1], 0).is_none());
        for visibility in [Visibility::Archived, Visibility::Hidden] {
            let marked = File {
                visibility: Some(visibility),
                ..file(1, USER)
            };
            assert!(albums.memory_file(&marked, &[1], 0).is_none());
        }
        let visible = File {
            visibility: Some(Visibility::Visible),
            ..file(1, USER)
        };
        assert!(albums.memory_file(&visible, &[1], 0).is_some());
    }

    #[test]
    fn files_named_or_filed_as_screenshots_are_left_out() {
        let albums = albums();
        let screenshot = File {
            name: "Screenshot_20240501-101500.png".to_owned(),
            ..file(3, USER)
        };
        assert!(albums.memory_file(&file(1, USER), &[1], 0).is_some());
        assert!(albums.memory_file(&file(2, FRIEND), &[5], 0).is_some());
        assert!(albums.memory_file(&screenshot, &[1], 0).is_none());
        assert!(albums.memory_file(&file(1, USER), &[1, 7], 0).is_none());
        assert!(albums.memory_file(&file(1, USER), &[8], 0).is_none());
        assert!(albums.memory_file(&file(2, FRIEND), &[8], 0).is_none());
    }

    #[test]
    fn screenshot_names_match_either_spelling_in_any_case() {
        for name in [
            "Screenshot_20240501-101500.png",
            "Screen Shot 2019-03-02 at 10.15.00.png",
            "SCREENSHOTS",
        ] {
            assert!(is_screenshot_name(name), "{name}");
        }
        for name in ["IMG_1234.PNG", "Screens", "shot.jpg"] {
            assert!(!is_screenshot_name(name), "{name}");
        }
    }

    #[test]
    fn only_listed_albums_of_your_own_count_as_junk() {
        let albums = albums();
        assert_eq!(albums.excluded_collection_ids(), [2]);
        let collection = |album_ids: &[i64]| {
            albums
                .memory_file(&file(1, USER), album_ids, 0)
                .unwrap()
                .collection_id
        };
        assert_eq!(collection(&[1, 2]), Some(2));
        assert_eq!(collection(&[5, 1]), Some(5));
        assert_eq!(collection(&[6]), Some(6));
        assert_eq!(collection(&[]), None);
    }

    #[test]
    fn files_carry_their_capture_details_owner_and_kind() {
        let albums = albums();
        let own = File {
            date_time: Some("2024-05-01T10:00:00".to_owned()),
            location: Some(Location {
                latitude: 52.37,
                longitude: 4.89,
            }),
            ..file(3, USER)
        };
        assert_eq!(
            albums.memory_file(&own, &[1], 40),
            Some(MemoryFile {
                id: 3,
                name: Some("3.jpg".to_owned()),
                creation_time: 30,
                local_date_time: Some("2024-05-01T10:00:00".to_owned()),
                local_time: 40,
                collection_id: Some(1),
                location: Some(Coordinate::new(52.37, 4.89)),
                shared: false,
                is_video: false,
            })
        );
        let shared = albums.memory_file(&file(4, FRIEND), &[5], 0).unwrap();
        assert!(shared.shared);
        let video = File {
            kind: FileKind::Video,
            ..file(5, USER)
        };
        assert!(albums.memory_file(&video, &[1], 0).unwrap().is_video);
    }

    #[test]
    fn people_hidden_from_memories_are_kept_apart_and_never_me() {
        let me = person(Some(" Me@Example.org "), false, None);
        let hidden_me = person(Some("me@example.org"), true, None);
        let other = person(Some("other@example.org"), false, None);
        let people = memory_people(
            [("hidden", &hidden_me), ("other", &other), ("me", &me)],
            "me@example.ORG",
        );
        assert_eq!(people.me_person_id.as_deref(), Some("me"));
        assert_eq!(people.hidden_from_memories, ["hidden"]);
        let ids: Vec<&str> = people
            .people
            .iter()
            .map(|person| person.id.as_str())
            .collect();
        assert_eq!(ids, ["other", "me"]);
        assert_eq!(memory_people([("me", &me)], " ").me_person_id, None);
    }

    #[test]
    fn only_the_date_only_birth_dates_the_apps_write_are_read() {
        let read = |text: &str| {
            memory_people([("ada", &person(None, false, Some(text)))], "")
                .people
                .remove(0)
                .birth_date
        };
        assert_eq!(read("1990-05-17"), Some(LocalDate::new(1990, 5, 17)));
        assert_eq!(read("1990-02-30"), Some(LocalDate::new(1990, 3, 2)));
        for text in [
            "",
            "1990-5-17",
            "17-05-1990",
            "1990-05-17x",
            "1990-05-17-01",
            "199a-05-17",
            "1990/05/17",
            " 1990-05-17",
            "1990-05-17T00:00:00.000Z",
            "1990-05-17T23:30:00-02:00",
            "1990-05-17Tgarbage",
            "1990-05-17 08:00",
        ] {
            assert_eq!(read(text), None, "{text}");
        }
    }
}
