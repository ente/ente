mod discover;
mod duplicates;
mod export;
mod invitations;
mod memories;
pub mod ml;
mod ml_export;
mod pending;
pub mod people;
mod places;
pub mod replica;
mod rewind;
mod similar;

use std::{
    cmp::Ordering,
    io::{Seek, Write},
    path::Path,
};

use anyhow::{Context, Result, anyhow, ensure};
use chrono::{DateTime, Local, Offset, TimeZone};
use ente_core::Session;
use ente_location::Coordinate;
use ente_photos::{
    files::{self, File, Kind},
    metadata::photo_local_time,
    ml_consent,
};
use serde_json::json;

use crate::{
    api,
    args::{
        AlbumCommand, App, DiscoverCommand, FileCommand, FileQuery, FileSort, FileType,
        MemoriesCommand, MlCommand, Options, PeopleCommand, PhotosCommand, PlaceCommand,
        SimilarCommand,
    },
    core_db::SqliteResult,
    db, home,
    output::{self, AlbumView, FileView, MAX_CANDIDATES, select},
    usage,
};
use replica::Replica;

pub async fn run(command: PhotosCommand, selected: Option<&str>, options: &Options) -> Result<()> {
    match command {
        PhotosCommand::Api(args) => return api::run(App::Photos, args, selected, options).await,
        PhotosCommand::Export(args) => return export::run(args, selected, options).await,
        PhotosCommand::Usage => return usage::photos(selected, options).await,
        PhotosCommand::Duplicates { ref command } => duplicates::validate(command, options)?,
        PhotosCommand::Album {
            command: AlbumCommand::Invitation { ref command },
        } => invitations::validate(command, options)?,
        PhotosCommand::Album {
            command: AlbumCommand::Pending { ref command },
        } => pending::validate(command, options)?,
        PhotosCommand::File {
            command: FileCommand::List { ref query, .. },
            ..
        } if !query.date().is_valid() => clap::Error::raw(
            clap::error::ErrorKind::ValueValidation,
            "--day is out of range for the selected month\n",
        )
        .exit(),
        _ => {}
    }
    ensure!(
        !options.offline
            || !matches!(
                &command,
                PhotosCommand::File {
                    command: FileCommand::Download { .. },
                    ..
                }
            ),
        "download requires network access"
    );
    let (account, home) = home::open_account(selected, !options.offline)?;
    let session = api::session(&account, App::Photos, !options.offline).await?;
    let ml_optional = matches!(
        command,
        PhotosCommand::Rewind(_) | PhotosCommand::Memories { .. }
    );
    let mut ml_used = !options.offline || !ml_optional || ml::exists(&home.path);
    if !ml_used {
        eprintln!(
            "no local machine learning data; {}",
            left_out_without_ml(&command)
        );
    }
    if !options.offline
        && (needs_people(&command) || needs_ml(&command))
        && !ml_consent::granted(&session).await?
    {
        let removed = ml::remove(&home.path);
        let forgotten =
            db::open(&home.path, &account.db_key, true).and_then(|mut db| people::forget(&mut db));
        let failures: Vec<_> = [removed, forgotten]
            .into_iter()
            .filter_map(Result::err)
            .collect();
        for error in &failures {
            eprintln!("{error:#}");
        }
        ensure!(
            ml_optional,
            "machine learning is off for this account; turn it on in the Ente Photos app under Settings > Machine learning to {}",
            consent_purpose(&command)
        );
        ensure!(
            failures.is_empty(),
            "machine learning is off for this account, but the people and machine learning data on this device could not be removed"
        );
        ml_used = false;
    }
    let people_needed = ml_used && needs_people(&command);
    let ml_needed = ml_used && needs_ml(&command);
    let mut db = db::open(&home.path, &account.db_key, !options.offline)?;
    let mut people_refresh_failed = false;
    if people_needed {
        match people::sync(&mut db, &session, options).await {
            Err(error) if ml_optional && !options.offline => {
                eprintln!("cannot refresh people: {error:#}");
                people_refresh_failed = true;
            }
            synced => synced?,
        }
    }
    let mut cache = if ml_needed {
        Some(ml::sync(&home.path, &account.db_key, &session, options).await?)
    } else {
        None
    };
    let mut replica = Replica::new(&mut db, session.user_id);
    if let PhotosCommand::Album {
        command: AlbumCommand::Invitation { command },
    } = command
    {
        return invitations::run(command, &session, &mut replica, options).await;
    }
    if !options.offline {
        replica.sync_collections(&session).await?;
        replica.retry_failed_albums(&session)?;
    } else {
        ensure!(
            replica.collections_cursor()?.is_some(),
            "no local Photos data; run the command online first"
        );
    }
    match command {
        PhotosCommand::Api(_) | PhotosCommand::Export(_) | PhotosCommand::Usage => unreachable!(),
        PhotosCommand::Album { command } => album(command, &session, &replica, options).await,
        PhotosCommand::Duplicates { command } => {
            duplicates::run(command, &session, &mut replica, options).await
        }
        PhotosCommand::File { album, command } => {
            file(
                command,
                album.as_deref(),
                cache.as_mut(),
                &session,
                &mut replica,
                options,
            )
            .await
        }
        PhotosCommand::People { album, command } => {
            person(command, album.as_deref(), &session, &mut replica, options).await
        }
        PhotosCommand::Place { album, command } => {
            place(command, album.as_deref(), &session, &mut replica, options).await
        }
        PhotosCommand::Discover { album, command } => {
            let Some(cache) = cache.as_mut() else {
                unreachable!()
            };
            discover(
                command,
                album.as_deref(),
                cache,
                &session,
                &mut replica,
                options,
            )
            .await
        }
        PhotosCommand::Similar { album, command } => {
            let Some(cache) = cache.as_mut() else {
                unreachable!()
            };
            similar(
                command,
                album.as_deref(),
                cache,
                &session,
                &mut replica,
                options,
            )
            .await
        }
        PhotosCommand::Ml { album, command } => {
            let Some(cache) = cache.as_mut() else {
                unreachable!()
            };
            export_ml(
                command,
                album.as_deref(),
                cache,
                &session,
                &mut replica,
                options,
            )
            .await
        }
        PhotosCommand::Memories {
            command: MemoriesCommand::List(args),
        } => {
            memories::list(
                &args,
                &account.email,
                people_refresh_failed,
                cache.as_mut(),
                &session,
                &mut replica,
                options,
            )
            .await
        }
        PhotosCommand::Rewind(args) => {
            rewind::report(
                &args,
                &account.email,
                people_refresh_failed,
                cache.as_mut(),
                &session,
                &mut replica,
                options,
            )
            .await
        }
    }
}

fn left_out_without_ml(command: &PhotosCommand) -> &'static str {
    match command {
        PhotosCommand::Memories { .. } => "memories of people and themes are left out",
        _ => "Rewind leaves out the chapters that need it",
    }
}

fn consent_purpose(command: &PhotosCommand) -> &'static str {
    match command {
        PhotosCommand::Similar { .. } => "find similar photos",
        PhotosCommand::Ml { .. } => "export machine learning data",
        _ if needs_ml(command) => "use Discover",
        _ => "see people",
    }
}

fn needs_ml(command: &PhotosCommand) -> bool {
    match command {
        PhotosCommand::Discover { .. }
        | PhotosCommand::Similar { .. }
        | PhotosCommand::Ml { .. }
        | PhotosCommand::Memories { .. }
        | PhotosCommand::Rewind(_) => true,
        PhotosCommand::File {
            command: FileCommand::List { query, .. },
            ..
        } => query.discover.is_some(),
        _ => false,
    }
}

fn needs_people(command: &PhotosCommand) -> bool {
    match command {
        PhotosCommand::People { .. }
        | PhotosCommand::Similar { .. }
        | PhotosCommand::Ml { .. }
        | PhotosCommand::Memories { .. }
        | PhotosCommand::Rewind(_) => true,
        PhotosCommand::File {
            command: FileCommand::List { query, .. },
            ..
        } => query.person.is_some(),
        _ => false,
    }
}

async fn album(
    command: AlbumCommand,
    session: &Session,
    replica: &Replica<'_>,
    options: &Options,
) -> Result<()> {
    match command {
        AlbumCommand::Invitation { .. } => unreachable!(),
        AlbumCommand::Pending { command } => pending::run(command, session, replica, options).await,
        AlbumCommand::List(args) => replica.collections(None, None, |rows| {
            let mut incomplete = false;
            let albums = rows.filter_map(|row| {
                let entry = match row {
                    Ok(entry) => entry,
                    Err(error) => return Some(Err(error.into())),
                };
                match entry.value.and_then(AlbumView::try_from) {
                    Ok(album) => Some(Ok(album)),
                    Err(error) => {
                        eprintln!("album {}: {error:#}", entry.id);
                        incomplete = true;
                        None
                    }
                }
            });
            output::albums(albums, &args, options.json)?;
            ensure!(!incomplete, "album list is incomplete");
            Ok(())
        }),
        AlbumCommand::View { album } => {
            let album =
                replica.collections(Some(&album), Some((MAX_CANDIDATES + 1) as i64), |rows| {
                    select(
                        rows.collect::<SqliteResult<Vec<_>>>()?,
                        &album,
                        "album",
                        "Use an ID.",
                        |a| (a.id, a.name.as_deref().unwrap_or("unavailable").to_owned()),
                    )
                })?;
            let album = album
                .value
                .and_then(AlbumView::try_from)
                .with_context(|| format!("album {}", album.id))?;
            if options.json {
                output::json(&album)
            } else {
                output::album(&album)
            }
        }
    }
}

async fn sync_files(
    album: Option<&str>,
    session: &Session,
    replica: &mut Replica<'_>,
    options: &Options,
) -> Result<(Option<i64>, bool)> {
    let mut incomplete = false;
    let albums =
        replica.collections(album, album.map(|_| (MAX_CANDIDATES + 1) as i64), |rows| {
            if let Some(selector) = album {
                let entry = select(
                    rows.collect::<SqliteResult<Vec<_>>>()?,
                    selector,
                    "album",
                    "Use an ID.",
                    |a| (a.id, a.name.as_deref().unwrap_or("unavailable").to_owned()),
                )?;
                Ok(vec![
                    entry.value.with_context(|| format!("album {}", entry.id))?,
                ])
            } else {
                let mut albums = Vec::new();
                for row in rows {
                    let entry = row?;
                    match entry.value {
                        Ok(album) => albums.push(album),
                        Err(error) => {
                            eprintln!("album {}: {error:#}", entry.id);
                            incomplete = true;
                        }
                    }
                }
                Ok(albums)
            }
        })?;
    if options.offline {
        for album in &albums {
            ensure!(
                replica.files_synced_to(album.id)?.is_some(),
                "files for album {:?} have not finished syncing; run the command online first",
                album.name
            );
        }
    } else {
        replica.sync_files(session, &albums).await?;
    }
    Ok((album.map(|_| albums[0].id), incomplete))
}

async fn file(
    command: FileCommand,
    album: Option<&str>,
    cache: Option<&mut ml::Cache>,
    session: &Session,
    replica: &mut Replica<'_>,
    options: &Options,
) -> Result<()> {
    let (album_id, mut incomplete) = sync_files(album, session, replica, options).await?;
    let person_files = match &command {
        FileCommand::List { query, .. } => query
            .person
            .as_deref()
            .map(|selector| people::file_ids(replica.db, selector))
            .transpose()?,
        _ => None,
    };
    let discovered = if let (FileCommand::List { query, .. }, Some(cache)) = (&command, cache)
        && let Some(category) = query.discover
    {
        let scope = replica.file_ids(album_id)?;
        cache.download(replica, &scope, session, options).await?;
        let candidates = scope
            .into_iter()
            .filter(|id| person_files.as_ref().is_none_or(|ids| ids.contains(id)))
            .collect();
        Some(discover::Selection::new(cache, category, &candidates)?)
    } else {
        None
    };
    let placed = match &command {
        FileCommand::List { query, .. } if query.place.is_some() || query.country.is_some() => {
            let index = places::open(options.offline).await?;
            let located = located(replica, album_id, |_, _| {})?;
            Some(places::matching(&index, query, &located)?)
        }
        _ => None,
    };
    let find = |selector: &str| {
        let entry = replica.files(
            album_id,
            Some(selector),
            Some((MAX_CANDIDATES + 1) as i64),
            |rows| {
                select(
                    rows.collect::<SqliteResult<Vec<_>>>()?,
                    selector,
                    "file",
                    "Use an ID.",
                    |e| (e.id, e.name.as_deref().unwrap_or("unavailable").to_owned()),
                )
            },
        )?;
        let file = entry.file.with_context(|| format!("file {}", entry.id))?;
        Ok::<_, anyhow::Error>((file, entry.album_ids))
    };
    let selected = |query: &FileQuery, file: &File, photo_time: i64| {
        matches(query, file, photo_time) && placed.as_ref().is_none_or(|ids| ids.contains(&file.id))
    };
    if let (FileCommand::List { query, .. }, Some(selection)) = (&command, &discovered) {
        let missing = selection.missing(replica, album_id, |file| {
            selected(query, file, photo_time(file))
        })?;
        incomplete |= ml::report_missing(missing, options);
    }
    match command {
        FileCommand::List { query, list } => replica.files(album_id, None, None, |rows| {
            let files = rows.filter_map(|row| {
                let entry = match row {
                    Ok(entry) => entry,
                    Err(error) => return Some(Err(error.into())),
                };
                if person_files
                    .as_ref()
                    .is_some_and(|ids| !ids.contains(&entry.id))
                    || discovered
                        .as_ref()
                        .is_some_and(|selection| !selection.may_include(entry.id))
                {
                    return None;
                }
                let listed = entry.file.and_then(|file| {
                    let photo_time = photo_time(&file);
                    if !selected(&query, &file, photo_time)
                        || discovered
                            .as_ref()
                            .is_some_and(|selection| !selection.includes(&file))
                    {
                        return Ok(None);
                    }
                    let key = SortKey {
                        photo_time,
                        size: file.size,
                    };
                    FileView::new(file, &entry.album_ids, photo_time).map(|view| Some((key, view)))
                });
                match listed {
                    Ok(listed) => listed.map(Ok),
                    Err(error) => {
                        eprintln!("file {}: {error:#}", entry.id);
                        incomplete = true;
                        None
                    }
                }
            });
            let Some(sort) = query.sort else {
                return output::files(
                    files.map(|row| row.map(|(_, view)| view)),
                    &list,
                    options.json,
                );
            };
            let mut files = files.collect::<Result<Vec<_>>>()?;
            files.sort_by(|(a, _), (b, _)| compare(sort, query.reverse, a, b));
            output::files(
                files.into_iter().map(|(_, view)| Ok(view)),
                &list,
                options.json,
            )
        }),
        FileCommand::View { file } => {
            let (file, album_ids) = find(&file)?;
            let id = file.id;
            let photo_time = photo_time(&file);
            let view = FileView::new(file, &album_ids, photo_time)
                .with_context(|| format!("file {id}"))?;
            if options.json {
                output::json(&view)
            } else {
                output::file(&view)
            }
        }
        FileCommand::Download {
            file,
            output,
            thumbnail,
        } => {
            ensure!(
                !incomplete,
                "album lookup is incomplete; select an available album with --album before downloading"
            );
            let (file, _) = find(&file)?;
            let parent = output
                .parent()
                .filter(|p| !p.as_os_str().is_empty())
                .unwrap_or(Path::new("."));
            let mut temporary = tempfile::NamedTempFile::new_in(parent)
                .with_context(|| format!("cannot prepare download to {}", output.display()))?;
            if thumbnail {
                let header = file
                    .thumbnail_header
                    .as_ref()
                    .with_context(|| format!("file {} has no usable thumbnail", file.id))?;
                let decrypted = files::download_thumbnail(session, file.id, &file.key, header)
                    .await
                    .map_err(|error| match error {
                        files::Error::ThumbnailApiUnavailable => anyhow!(
                            "{error}\nThumbnail downloads require the v3 API. Update your Ente server or check its proxy configuration."
                        ),
                        other => anyhow::Error::new(other),
                    })
                    .with_context(|| format!("cannot download thumbnail for file {}", file.id))?;
                temporary.as_file_mut().write_all(&decrypted)?;
            } else {
                files::download(session, file.id, &file.key, &file.header, || {
                    let file = temporary.as_file_mut();
                    file.set_len(0)?;
                    file.rewind()?;
                    file.try_clone()
                })
                .await
                .with_context(|| format!("cannot download file {}", file.id))?;
            }
            let bytes = temporary.as_file().metadata()?.len();
            temporary
                .persist_noclobber(&output)
                .map_err(|error| error.error)
                .with_context(|| format!("cannot save download to {}", output.display()))?;
            let prefix = if thumbnail { "thumbnail for " } else { "" };
            output::action(
                options.json,
                &json!({ "id": file.id.to_string(), "output": output.to_string_lossy(), "bytes": bytes }),
                &format!(
                    "Downloaded {prefix}{:?} to {}.",
                    file.name,
                    output.display()
                ),
            )
        }
    }?;
    ensure!(!incomplete, "file results are incomplete");
    Ok(())
}

async fn person(
    command: PeopleCommand,
    album: Option<&str>,
    session: &Session,
    replica: &mut Replica<'_>,
    options: &Options,
) -> Result<()> {
    let (album_id, incomplete) = sync_files(album, session, replica, options).await?;
    let PeopleCommand::List(list) = command;
    people::list(replica, album_id, incomplete, &list, options.json)
}

async fn discover(
    command: DiscoverCommand,
    album: Option<&str>,
    cache: &mut ml::Cache,
    session: &Session,
    replica: &mut Replica<'_>,
    options: &Options,
) -> Result<()> {
    let (album_id, mut incomplete) = sync_files(album, session, replica, options).await?;
    let scope = replica.file_ids(album_id)?;
    cache.download(replica, &scope, session, options).await?;
    let missing = cache.pending()?.intersection(&scope).count();
    incomplete |= ml::report_missing(missing, options);
    let DiscoverCommand::List(list) = command;
    discover::list(cache, replica, album_id, incomplete, &list, options.json)
}

async fn similar(
    command: SimilarCommand,
    album: Option<&str>,
    cache: &mut ml::Cache,
    session: &Session,
    replica: &mut Replica<'_>,
    options: &Options,
) -> Result<()> {
    let (album_id, incomplete) = sync_files(album, session, replica, options).await?;
    let SimilarCommand::List(args) = command;
    similar::list(
        &args, album_id, incomplete, cache, session, replica, options,
    )
    .await
}

async fn export_ml(
    command: MlCommand,
    album: Option<&str>,
    cache: &mut ml::Cache,
    session: &Session,
    replica: &mut Replica<'_>,
    options: &Options,
) -> Result<()> {
    let (album_id, incomplete) = sync_files(album, session, replica, options).await?;
    let MlCommand::Export(args) = command;
    ml_export::run(
        &args, album_id, incomplete, cache, session, replica, options,
    )
    .await
}

async fn place(
    command: PlaceCommand,
    album: Option<&str>,
    session: &Session,
    replica: &mut Replica<'_>,
    options: &Options,
) -> Result<()> {
    let (album_id, mut incomplete) = sync_files(album, session, replica, options).await?;
    let PlaceCommand::List { countries, list } = command;
    let index = places::open(options.offline).await?;
    let located = located(replica, album_id, |id, error| {
        eprintln!("file {id}: {error:#}");
        incomplete = true;
    })?;
    let coordinates = located
        .into_iter()
        .map(|(_, coordinate)| coordinate)
        .collect::<Vec<_>>();
    places::list(&index, &coordinates, countries, &list, options.json)?;
    ensure!(!incomplete, "place results are incomplete");
    Ok(())
}

fn located(
    replica: &Replica<'_>,
    album_id: Option<i64>,
    mut failed: impl FnMut(i64, anyhow::Error),
) -> Result<Vec<(i64, Coordinate)>> {
    replica.files(album_id, None, None, |rows| {
        let mut located = Vec::new();
        for row in rows {
            let entry = row?;
            match entry.file {
                Ok(file) => located
                    .extend(places::coordinate(&file).map(|coordinate| (file.id, coordinate))),
                Err(error) => failed(entry.id, error),
            }
        }
        Ok(located)
    })
}

struct SortKey {
    photo_time: i64,
    size: Option<u64>,
}

fn photo_time(file: &File) -> i64 {
    photo_local_time(
        file.created_at_micros,
        file.date_time.as_deref(),
        local_offset_seconds(file.created_at_micros),
    )
}

fn local_offset_seconds(micros: i64) -> i32 {
    DateTime::from_timestamp_micros(micros).map_or(0, |time| {
        Local
            .offset_from_utc_datetime(&time.naive_utc())
            .fix()
            .local_minus_utc()
    })
}

fn matches(query: &FileQuery, file: &File, photo_time: i64) -> bool {
    (query.types.is_empty() || query.types.iter().any(|&kind| file_kind(kind) == file.kind))
        && query.since.is_none_or(|since| photo_time >= since)
        && query.before.is_none_or(|before| photo_time < before)
        && query.date().matches(photo_time)
        && (!query.no_location || file.location.is_none())
        && query
            .near
            .zip(query.radius)
            .is_none_or(|(center, radius_km)| {
                places::coordinate(file)
                    .is_some_and(|point| point.is_within_radius_km(center, radius_km))
            })
        && query
            .min_size
            .is_none_or(|min| file.size.is_some_and(|size| size >= min))
        && query
            .max_size
            .is_none_or(|max| file.size.is_some_and(|size| size <= max))
        && query
            .search
            .as_deref()
            .is_none_or(|text| contains_words(file, text))
}

fn file_kind(kind: FileType) -> Kind {
    match kind {
        FileType::Image => Kind::Image,
        FileType::Video => Kind::Video,
        FileType::LivePhoto => Kind::LivePhoto,
    }
}

fn contains_words(file: &File, text: &str) -> bool {
    let name = file.name.to_lowercase();
    let caption = file.caption.as_deref().unwrap_or_default().to_lowercase();
    text.to_lowercase()
        .split_whitespace()
        .all(|word| name.contains(word) || caption.contains(word))
}

fn compare(sort: FileSort, reverse: bool, a: &SortKey, b: &SortKey) -> Ordering {
    let newest_or_largest_first = match sort {
        FileSort::Date => b.photo_time.cmp(&a.photo_time),
        FileSort::Size => b.size.cmp(&a.size),
    };
    if reverse {
        newest_or_largest_first.reverse()
    } else {
        newest_or_largest_first
    }
}
