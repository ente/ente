use std::{
    cmp::Reverse,
    collections::{HashMap, HashSet},
};

use anyhow::{Context, Result, ensure};
use ente_core::Session;
use ente_photos::{
    collections::{Collection, Kind as AlbumKind, Visibility},
    files::File,
    similar_images::{self, Candidate},
};

use crate::{
    args::{Options, SimilarListArgs, SimilarSort},
    core_db::SqliteResult,
    output::{self, SimilarFileView, SimilarGroupView},
};

use super::{
    ml, people, photo_time,
    replica::{Entry, Replica},
};

struct Albums {
    hidden: Vec<Collection>,
    favorites: Vec<Collection>,
}

struct Scope {
    files: HashMap<i64, File>,
    candidates: Vec<Candidate>,
    unreadable: HashMap<i64, anyhow::Error>,
    favorites: HashSet<i64>,
}

pub async fn list(
    args: &SimilarListArgs,
    album: Option<i64>,
    mut incomplete: bool,
    cache: &mut ml::Cache,
    session: &Session,
    replica: &mut Replica<'_>,
    options: &Options,
) -> Result<()> {
    let albums = albums(replica, session.user_id)?;
    if album.is_some() && !options.offline {
        replica.sync_files(session, &albums.favorites).await?;
        replica.sync_files(session, &albums.hidden).await?;
    }
    if album.is_some() && options.offline {
        for needed in albums.hidden.iter().chain(&albums.favorites) {
            ensure!(
                replica.files_synced_to(needed.id)?.is_some(),
                "files for album {:?} have not finished syncing; run the command online first",
                needed.name
            );
        }
    }
    let scope = scope(replica, album, &albums, session.user_id)?;
    let candidate_ids: HashSet<i64> = scope.files.keys().copied().collect();
    cache
        .download(replica, &candidate_ids, session, options)
        .await?;
    let pending = cache.pending()?;
    let missing = pending
        .iter()
        .filter(|id| candidate_ids.contains(id) || scope.unreadable.contains_key(id))
        .count();
    incomplete |= ml::report_missing(missing, options);
    let indexed = cache.indexed()?;
    for (id, error) in &scope.unreadable {
        if indexed.contains(id) || pending.contains(id) {
            eprintln!("file {id}: {error:#}");
            incomplete = true;
        }
    }
    let people = people::by_file(replica.db, &mut incomplete)?;
    let groups = cache.similar(&scope.candidates, &people, args.threshold, args.exact)?;
    let mut views = Vec::with_capacity(groups.len());
    for group in &groups {
        let mut files: Vec<&File> = group
            .file_ids
            .iter()
            .filter_map(|id| scope.files.get(id))
            .collect();
        files.sort_by(|a, b| {
            let favorite = |file: &File| scope.favorites.contains(&file.id);
            (Reverse(favorite(a)), Reverse(a.size), &a.name, a.id).cmp(&(
                Reverse(favorite(b)),
                Reverse(b.size),
                &b.name,
                b.id,
            ))
        });
        let newest = files
            .iter()
            .map(|file| file.created_at_micros)
            .filter(|&created| created > 0)
            .max();
        let files = files
            .into_iter()
            .map(|file| {
                SimilarFileView::new(file, photo_time(file), scope.favorites.contains(&file.id))
            })
            .collect::<Result<Vec<_>>>()?;
        let view = SimilarGroupView::new(group, files);
        views.push((newest, view));
    }
    match args.sort {
        SimilarSort::Size => views.sort_by_key(|(_, view)| Reverse(view.size_bytes)),
        SimilarSort::Recent => views.sort_by_key(|(newest, view)| {
            (newest.is_none(), Reverse(*newest), Reverse(view.size_bytes))
        }),
        SimilarSort::Count => views.sort_by_key(|(_, view)| Reverse(view.files.len())),
    }
    let views: Vec<_> = views.into_iter().map(|(_, view)| view).collect();
    output::similar(&views, &args.list, options.json)?;
    ensure!(!incomplete, "similar photos list is incomplete");
    Ok(())
}

fn albums(replica: &Replica<'_>, user_id: i64) -> Result<Albums> {
    replica.collections(None, None, |rows| {
        let mut albums = Albums {
            hidden: Vec::new(),
            favorites: Vec::new(),
        };
        for row in rows {
            let entry = row?;
            let album = entry.value.with_context(|| {
                format!(
                    "cannot list similar photos: album {} is unavailable, so its hidden photos cannot be left out",
                    entry.id
                )
            })?;
            if matches!(album.visibility, Visibility::Hidden) {
                albums.hidden.push(album);
            } else if album.kind == AlbumKind::Favorites && album.owner_id == user_id {
                albums.favorites.push(album);
            }
        }
        Ok(albums)
    })
}

fn scope(
    replica: &Replica<'_>,
    album: Option<i64>,
    albums: &Albums,
    user_id: i64,
) -> Result<Scope> {
    let mut favorites = HashSet::new();
    for favorite in &albums.favorites {
        favorites.extend(replica.file_ids(Some(favorite.id))?);
    }
    let hidden: HashSet<i64> = albums.hidden.iter().map(|album| album.id).collect();
    let mut files = HashMap::new();
    let mut candidates = Vec::new();
    let mut unreadable = HashMap::new();
    let read = |rows: &mut dyn Iterator<Item = SqliteResult<Entry>>| -> Result<()> {
        for row in rows {
            let entry = row?;
            if similar_images::in_hidden_album(&entry.album_ids, &hidden) {
                continue;
            }
            match entry.file {
                Ok(file) => {
                    if let Some(candidate) =
                        similar_images::candidate(&file, &entry.album_ids, &hidden, user_id)
                    {
                        candidates.push(candidate);
                        files.insert(file.id, file);
                    }
                }
                Err(error) => {
                    unreadable.insert(entry.id, error);
                }
            }
        }
        Ok(())
    };
    match album {
        Some(id) => replica.files_with_ids(None, &replica.file_ids(Some(id))?, read)?,
        None => replica.files(None, None, None, read)?,
    }
    Ok(Scope {
        files,
        candidates,
        unreadable,
        favorites,
    })
}
