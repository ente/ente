use std::{fs, io::Write, os::unix::fs::PermissionsExt, path::Path, time::Duration};

use ente_core::crypto::{Key, hash};
use ente_space::{SpaceCredential, SpaceKeyResponse};
use ente_space_store_unstable::{Error, SpaceStore};
use rusqlite::Connection;
use uuid::Uuid;

const TOKEN: &str = "space-session-token-0123456789abcdef";
const SLUG: &str = "a-slug-that-must-not-leak";
const OWNED: &str = "owned-spaces";

fn credential(root_key: &Key) -> SpaceCredential {
    SpaceCredential {
        session_token: TOKEN.to_owned(),
        root_key: Key::from_bytes(*root_key.as_bytes()),
    }
}

fn owned() -> Vec<SpaceKeyResponse> {
    vec![SpaceKeyResponse {
        space_id: "space-1".to_owned(),
        space_slug: SLUG.to_owned(),
        root_wrapped_space_key: "wrapped".to_owned(),
        public_key: "public".to_owned(),
        encrypted_secret_key: "secret".to_owned(),
        pq_encrypted_secret_key: String::new(),
        encrypted_profile: "profile".to_owned(),
        key_version: 1,
    }]
}

fn login_folder(root: &Path, login: Uuid) -> std::path::PathBuf {
    root.join("sessions").join(login.to_string())
}

fn holds(folder: &Path, needle: &[u8]) -> bool {
    fs::read_dir(folder)
        .unwrap_or_else(|error| panic!("login folder: {error}"))
        .map(|entry| {
            entry
                .and_then(|entry| fs::read(entry.path()))
                .unwrap_or_else(|error| panic!("store file: {error}"))
        })
        .any(|bytes| bytes.windows(needle.len()).any(|window| window == needle))
}

#[test]
fn a_saved_login_survives_a_relaunch_and_stays_sealed_on_disk() {
    let root = tempfile::tempdir().expect("root");
    let login = Uuid::new_v4();
    let vault_key = Key::generate();
    let root_key = Key::generate();
    let folder = login_folder(root.path(), login);

    let store = SpaceStore::open(root.path(), login, &vault_key).expect("open");
    assert_eq!(
        SpaceStore::path(root.path(), login),
        folder.join("space.db")
    );
    assert!(store.credential().expect("empty read").is_none());
    assert!(store.get::<Vec<SpaceKeyResponse>>(OWNED).is_none());
    store.save_credential(&credential(&root_key)).expect("save");
    store.put(OWNED, &owned());

    for needle in [TOKEN.as_bytes(), root_key.as_bytes(), SLUG.as_bytes()] {
        assert!(!holds(&folder, needle));
    }
    drop(store);
    for needle in [TOKEN.as_bytes(), root_key.as_bytes(), SLUG.as_bytes()] {
        assert!(!holds(&folder, needle));
    }

    let reopened = SpaceStore::open(root.path(), login, &vault_key).expect("reopen");
    let saved = reopened.credential().expect("read").expect("credential");
    assert!(saved.session_token == TOKEN);
    assert!(saved.root_key == root_key);
    let spaces = reopened.get::<Vec<SpaceKeyResponse>>(OWNED).expect("cache");
    assert_eq!(spaces[0].space_slug, SLUG);
}

#[test]
fn an_ended_session_is_remembered_until_the_next_one() {
    let root = tempfile::tempdir().expect("root");
    let login = Uuid::new_v4();
    let has_ended = || SpaceStore::has_ended(root.path(), login).expect("look");
    assert!(!has_ended());
    let store = SpaceStore::open(root.path(), login, &Key::generate()).expect("open");
    let saved = credential(&Key::generate());
    store.save_credential(&saved).expect("save");
    assert!(!has_ended());

    store.forget_credential(&SpaceCredential {
        session_token: "another".to_owned(),
        root_key: Key::generate(),
    });
    assert!(!has_ended());
    store.forget_credential(&saved);
    assert!(has_ended());
    store.save_credential(&saved).expect("save again");
    assert!(!has_ended());

    store.forget_credential(&saved);
    SpaceStore::remove(root.path(), login).expect("remove");
    store.forget_credential(&saved);
    assert!(!has_ended());
}

#[test]
fn a_credential_opens_only_for_its_own_login_and_vault_key() {
    let root = tempfile::tempdir().expect("root");
    let login = Uuid::new_v4();
    let vault_key = Key::generate();
    SpaceStore::open(root.path(), login, &vault_key)
        .expect("open")
        .save_credential(&credential(&Key::generate()))
        .expect("save");

    let wrong_key = SpaceStore::open(root.path(), login, &Key::generate()).expect("open");
    assert!(matches!(wrong_key.credential(), Err(Error::Unreadable)));

    let other = Uuid::new_v4();
    let moved = SpaceStore::open(root.path(), other, &vault_key).expect("open other");
    assert!(moved.credential().expect("read").is_none());
    fs::copy(
        login_folder(root.path(), login).join("vault"),
        login_folder(root.path(), other).join("vault"),
    )
    .expect("copy");
    assert!(matches!(moved.credential(), Err(Error::Unreadable)));
}

#[test]
fn a_removal_that_stops_half_way_has_already_taken_the_credential() {
    let root = tempfile::tempdir().expect("root");
    let login = Uuid::new_v4();
    let vault_key = Key::generate();
    let store = SpaceStore::open(root.path(), login, &vault_key).expect("open");
    store
        .save_credential(&credential(&Key::generate()))
        .expect("save");
    // Folders are emptied in no fixed order, so one that cannot be is nearly always met before the
    // credential when there are this many.
    let stuck = |mode| {
        for count in 0..100 {
            let folder = login_folder(root.path(), login).join(count.to_string());
            fs::create_dir_all(folder.join("file")).expect("folder");
            fs::set_permissions(folder, fs::Permissions::from_mode(mode)).expect("mode");
        }
    };
    stuck(0o500);

    assert!(SpaceStore::remove(root.path(), login).is_err());
    assert!(!SpaceStore::has_credential(root.path(), login).expect("look"));

    stuck(0o700);
    SpaceStore::remove(root.path(), login).expect("remove");
    assert!(!login_folder(root.path(), login).exists());
    SpaceStore::remove(root.path(), login).expect("remove missing");
}

#[test]
fn a_changed_or_damaged_database_starts_again_and_keeps_the_credential() {
    let root = tempfile::tempdir().expect("root");
    let login = Uuid::new_v4();
    let vault_key = Key::generate();
    let root_key = Key::generate();
    let path = SpaceStore::path(root.path(), login);
    let fill = || {
        let store = SpaceStore::open(root.path(), login, &vault_key).expect("open");
        store.put(OWNED, &owned());
        assert!(store.get::<Vec<SpaceKeyResponse>>(OWNED).is_some());
    };
    let reopened_empty_with_credential = || {
        let store = SpaceStore::open(root.path(), login, &vault_key).expect("reopen");
        assert!(store.get::<Vec<SpaceKeyResponse>>(OWNED).is_none());
        let saved = store.credential().expect("read").expect("credential");
        assert!(saved.root_key == root_key);
    };

    SpaceStore::open(root.path(), login, &vault_key)
        .expect("open")
        .save_credential(&credential(&root_key))
        .expect("save");

    fill();
    Connection::open(&path)
        .expect("raw")
        .pragma_update(None, "user_version", 7)
        .expect("another schema");
    reopened_empty_with_credential();

    fill();
    fs::write(&path, b"not a database").expect("damage");
    reopened_empty_with_credential();

    // The header is on the first page, so these open and fail once they are read.
    fill();
    let whole = fs::read(&path).expect("database");
    let mut overwritten = whole.clone();
    overwritten[4096..].fill(0xff);
    for damage in [&whole[..4096], &overwritten] {
        fs::write(&path, damage).expect("damage");
        reopened_empty_with_credential();
        fs::write(&path, damage).expect("damage");
        fill();
        let refilled = SpaceStore::open(root.path(), login, &vault_key).expect("reopen");
        assert!(refilled.get::<Vec<SpaceKeyResponse>>(OWNED).is_some());
    }
}

#[test]
fn a_cache_the_disk_refuses_lasts_until_the_store_closes() {
    let root = tempfile::tempdir().expect("root");
    let login = Uuid::new_v4();
    let vault_key = Key::generate();
    let root_key = Key::generate();
    let folder = login_folder(root.path(), login);
    let open = || SpaceStore::open(root.path(), login, &vault_key).expect("open");
    let store = open();
    store.save_credential(&credential(&root_key)).expect("save");
    store.put(OWNED, &"before");

    let raw = Connection::open(SpaceStore::path(root.path(), login)).expect("raw");
    raw.execute_batch(
        "CREATE TABLE tries (name TEXT);
         CREATE TRIGGER full BEFORE INSERT ON cache BEGIN
             INSERT INTO tries VALUES (new.name);
             SELECT RAISE(FAIL, 'full');
         END",
    )
    .expect("refuse writes");
    fs::write(folder.join("pictures"), b"in the way").expect("refuse pictures");
    store.put(OWNED, &"after");
    store.put_picture("one", b"one");
    assert_eq!(store.get::<String>(OWNED).as_deref(), Some("after"));
    assert!(store.picture("one").is_none());
    let tries: i64 = raw
        .query_row("SELECT count(*) FROM tries", [], |row| row.get(0))
        .expect("tries");
    assert_eq!(tries, 1);
    drop((store, raw));
    assert_eq!(open().get::<String>(OWNED).as_deref(), Some("before"));

    let database = SpaceStore::path(root.path(), login);
    fs::remove_file(&database).expect("remove");
    fs::create_dir(&database).expect("in the way");
    let store = open();
    store.put(OWNED, &"memory");
    assert_eq!(store.get::<String>(OWNED).as_deref(), Some("memory"));
    let saved = store.credential().expect("read").expect("credential");
    assert!(saved.root_key == root_key);
}

#[test]
fn a_picture_that_arrives_late_does_not_bring_a_removed_login_back() {
    let root = tempfile::tempdir().expect("root");
    let vault_key = Key::generate();
    for _ in 0..20 {
        let login = Uuid::new_v4();
        let folder = login_folder(root.path(), login);
        let store = SpaceStore::open(root.path(), login, &vault_key).expect("open");
        std::thread::scope(|scope| {
            scope.spawn(|| {
                for count in 0..200 {
                    store.put_picture(&count.to_string(), b"picture");
                }
            });
            SpaceStore::remove(root.path(), login).expect("remove");
        });
        store.put_picture("late", b"picture");
        store.put(OWNED, &"late");
        assert!(!folder.exists());
    }
}

#[test]
fn pictures_survive_a_relaunch_and_stay_sealed_on_disk() {
    let root = tempfile::tempdir().expect("root");
    let login = Uuid::new_v4();
    let vault_key = Key::generate();
    let pictures = login_folder(root.path(), login).join("pictures");
    let store = SpaceStore::open(root.path(), login, &vault_key).expect("open");
    assert!(store.picture("one").is_none());
    store.put_picture("one", SLUG.as_bytes());
    store.put_picture("two", b"two");
    assert!(!holds(&pictures, SLUG.as_bytes()));
    drop(store);

    let reopened = SpaceStore::open(root.path(), login, &vault_key).expect("reopen");
    assert_eq!(reopened.picture("one").as_deref(), Some(SLUG.as_bytes()));

    let files: Vec<_> = fs::read_dir(&pictures)
        .expect("pictures")
        .map(|entry| entry.expect("picture").path())
        .collect();
    let [first, second] = files.as_slice() else {
        panic!("expected two pictures");
    };
    fs::copy(first, second).expect("swap");
    fs::write(first, b"damaged").expect("damage");
    assert!(reopened.picture("one").is_none());
    assert!(reopened.picture("two").is_none());

    SpaceStore::remove(root.path(), login).expect("remove");
    assert!(!pictures.exists());
}

#[test]
fn a_folder_that_cannot_be_looked_into_is_not_taken_for_an_empty_one() {
    let root = tempfile::tempdir().expect("root");
    let login = Uuid::new_v4();
    assert!(!SpaceStore::has_credential(root.path(), login).expect("nothing yet"));
    fs::write(root.path().join("sessions"), b"in the way").expect("in the way");
    assert!(SpaceStore::has_credential(root.path(), login).is_err());
}

#[test]
fn an_ended_login_never_takes_a_newer_credential_with_it() {
    let root = tempfile::tempdir().expect("root");
    let login = Uuid::new_v4();
    let vault_key = Key::generate();
    let (old_key, new_key) = (Key::generate(), Key::generate());
    let ended = SpaceStore::open(root.path(), login, &vault_key).expect("open ended");
    let newer = SpaceStore::open(root.path(), login, &vault_key).expect("open newer");
    let old = SpaceCredential {
        session_token: "old".to_owned(),
        root_key: old_key,
    };
    ended.save_credential(&old).expect("save old");

    // Reading a pipe waits for what is written to it, which stops the ended login between looking
    // at the credential and removing it.
    let vault = login_folder(root.path(), login).join("vault");
    let sealed = fs::read(&vault).expect("vault");
    fs::remove_file(&vault).expect("remove");
    let made = std::process::Command::new("mkfifo").arg(&vault).status();
    assert!(made.expect("mkfifo").success());
    std::thread::scope(|scope| {
        scope.spawn(|| ended.forget_credential(&old));
        let mut pipe = fs::File::options().write(true).open(&vault).expect("pipe");
        let saving = scope.spawn(|| newer.save_credential(&credential(&new_key)).expect("save"));
        std::thread::sleep(Duration::from_millis(300));
        assert!(!saving.is_finished());
        pipe.write_all(&sealed).expect("old credential");
    });
    let saved = newer.credential().expect("read").expect("credential");
    assert!(saved.root_key == new_key);
}

#[test]
fn checking_the_folder_does_not_disturb_a_credential_being_saved() {
    let root = tempfile::tempdir().expect("root");
    let login = Uuid::new_v4();
    let vault_key = Key::generate();
    let root_key = Key::generate();
    let saving = SpaceStore::open(root.path(), login, &vault_key).expect("open saving");
    let checking = SpaceStore::open(root.path(), login, &vault_key).expect("open checking");
    std::thread::scope(|scope| {
        scope.spawn(|| {
            for _ in 0..100 {
                saving
                    .save_credential(&credential(&root_key))
                    .expect("save");
                let saved = saving.credential().expect("read").expect("credential");
                assert!(saved.root_key == root_key);
            }
        });
        scope.spawn(|| {
            for _ in 0..100 {
                checking.check_writable().expect("writable");
            }
        });
    });
}

#[test]
fn a_cache_row_does_not_open_as_a_credential_or_a_picture() {
    let root = tempfile::tempdir().expect("root");
    let login = Uuid::new_v4();
    let folder = login_folder(root.path(), login);
    let store = SpaceStore::open(root.path(), login, &Key::generate()).expect("open");
    store.put("vault/1", &SLUG);
    store.put("picture/1:one", &SLUG);
    let raw = Connection::open(SpaceStore::path(root.path(), login)).expect("raw");
    let row = |name: &str| -> Vec<u8> {
        raw.query_row("SELECT sealed FROM cache WHERE name = ?1", [name], |row| {
            row.get(0)
        })
        .expect("row")
    };
    fs::write(folder.join("vault"), row("vault/1")).expect("copy");
    fs::create_dir(folder.join("pictures")).expect("pictures");
    let picture = folder
        .join("pictures")
        .join(hex::encode(hash::sha256(b"one")));
    fs::write(picture, row("picture/1:one")).expect("copy");
    assert!(matches!(store.credential(), Err(Error::Unreadable)));
    assert!(store.picture("one").is_none());
}

#[test]
fn a_credential_cut_short_or_altered_does_not_open() {
    let root = tempfile::tempdir().expect("root");
    let login = Uuid::new_v4();
    let vault_key = Key::generate();
    let store = SpaceStore::open(root.path(), login, &vault_key).expect("open");
    store
        .save_credential(&credential(&Key::generate()))
        .expect("save");
    let vault = login_folder(root.path(), login).join("vault");
    let sealed = fs::read(&vault).expect("vault");

    for len in 0..sealed.len() {
        fs::write(&vault, &sealed[..len]).expect("cut");
        assert!(
            matches!(store.credential(), Err(Error::Unreadable)),
            "{len}"
        );
    }
    let mut altered = sealed;
    altered[0] ^= 0xff;
    fs::write(&vault, &altered).expect("alter");
    assert!(matches!(store.credential(), Err(Error::Unreadable)));
}
