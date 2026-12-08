use std::collections::HashSet;

use anyhow::{Context, Result, ensure};
use dialoguer::{Confirm, MultiSelect, console::Term};
use ente_collections::client::{Review, file_pages, review_pending_files};
use ente_core::Session;
use ente_photos::{collections::Collection, files};
use serde_json::json;

use crate::{
    args::{Options, PendingCommand, PendingReviewArgs},
    core_db::SqliteResult,
    output::{self, FileView, MAX_CANDIDATES, escape_controls, select},
};

use super::{photo_time, replica::Replica};

pub fn validate(command: &PendingCommand, options: &Options) -> Result<()> {
    ensure!(
        !options.offline,
        "pending uploads are not stored locally; reviewing them requires network access"
    );
    if let PendingCommand::Approve(args) | PendingCommand::Reject(args) = command {
        ensure!(
            args.all || !args.files.is_empty() || options.can_prompt(),
            "supply file IDs or --all when running without interactive prompts"
        );
        ensure!(
            args.dry_run || args.yes || options.can_prompt(),
            "reviewing uploads requires confirmation; supply --yes when running without interactive prompts"
        );
    }
    Ok(())
}

pub async fn run(
    command: PendingCommand,
    session: &Session,
    replica: &Replica<'_>,
    options: &Options,
) -> Result<()> {
    let (review, args) = match command {
        PendingCommand::List { album, list } => {
            let album = find_album(replica, &album)?;
            let (uploads, unreadable) = load(session, &album).await?;
            let views = uploads.into_iter().map(|upload| Ok(upload.view));
            output::files(views, &list, options.json)?;
            ensure!(unreadable.is_empty(), "pending uploads are incomplete");
            return Ok(());
        }
        PendingCommand::Approve(args) => (Review::Approve, args),
        PendingCommand::Reject(args) => (Review::Reject, args),
    };
    let PendingReviewArgs {
        album,
        files,
        all,
        dry_run,
        yes,
    } = args;
    let album = find_album(replica, &album)?;
    let (uploads, unreadable) = load(session, &album).await?;

    let mut selected = Vec::new();
    let mut seen = HashSet::new();
    for id in files {
        ensure!(
            uploads.iter().any(|upload| upload.id == id) || unreadable.contains(&id),
            "no pending upload matches {id}; run photos pending list again"
        );
        if seen.insert(id) {
            selected.push(id);
        }
    }
    if all {
        selected.extend(uploads.iter().map(|upload| upload.id));
        selected.extend(&unreadable);
    } else if selected.is_empty() && !uploads.is_empty() {
        let labels: Vec<_> = uploads.iter().map(|upload| upload.label.as_str()).collect();
        let picked = MultiSelect::new()
            .with_prompt("Select uploads (space to toggle, enter to continue)")
            .items(&labels)
            .interact_on(&Term::stderr())?;
        selected.extend(picked.into_iter().map(|index| uploads[index].id));
    }

    let (verb, done, planned) = match review {
        Review::Approve => ("Approve", "Approved", "Would approve"),
        Review::Reject => ("Reject", "Rejected", "Would reject"),
    };
    let mut skipped = Vec::new();
    for upload in uploads
        .iter()
        .filter(|upload| selected.contains(&upload.id))
    {
        eprintln!("{}", upload.label);
    }
    if !dry_run && !selected.is_empty() {
        if !yes {
            ensure!(
                Confirm::new()
                    .with_prompt(format!(
                        "{verb} {} in {:?}?",
                        count(selected.len()),
                        album.name
                    ))
                    .default(false)
                    .interact_on(&Term::stderr())?,
                "cancelled"
            );
        }
        let since = selected
            .iter()
            .map(|id| {
                uploads
                    .iter()
                    .find(|upload| upload.id == *id)
                    .map_or(0, |upload| upload.updated_at)
            })
            .min()
            .unwrap_or(0);
        let approving = matches!(review, Review::Approve);
        review_pending_files(session, album.id, review, &selected)
            .await
            .context("review did not finish; some uploads may have changed; list pending uploads again before retrying")?;
        let live = live(session, album.id, since, &selected).await.context(
            "review was sent but its result could not be confirmed; list pending uploads again",
        )?;
        (selected, skipped) = selected
            .into_iter()
            .partition(|id| live.contains(id) == approving);
        if !skipped.is_empty() {
            eprintln!(
                "{} no longer pending and left unchanged: {}",
                count(skipped.len()),
                ids(&skipped).join(" ")
            );
        }
    }
    output::action(
        options.json,
        &json!({
            "dryRun": dry_run,
            "action": verb.to_lowercase(),
            "albumId": album.id.to_string(),
            "fileIds": ids(&selected),
            "skippedFileIds": ids(&skipped),
        }),
        &format!(
            "{} {} in {:?}.",
            if dry_run { planned } else { done },
            count(selected.len()),
            album.name,
        ),
    )
}

fn count(uploads: usize) -> String {
    format!("{uploads} upload{}", if uploads == 1 { "" } else { "s" })
}

fn ids(ids: &[i64]) -> Vec<String> {
    ids.iter().map(i64::to_string).collect()
}

async fn live(session: &Session, album_id: i64, since: i64, ids: &[i64]) -> Result<HashSet<i64>> {
    let mut live = HashSet::new();
    let mut pages = file_pages(session, album_id, since);
    while let Some(page) = pages.next().await? {
        for file in page.files.iter().filter(|file| ids.contains(&file.id)) {
            if file.is_deleted() {
                live.remove(&file.id);
            } else {
                live.insert(file.id);
            }
        }
    }
    Ok(live)
}

struct Upload {
    id: i64,
    updated_at: i64,
    label: String,
    view: FileView,
}

fn find_album(replica: &Replica<'_>, selector: &str) -> Result<Collection> {
    let entry = replica.collections(Some(selector), Some((MAX_CANDIDATES + 1) as i64), |rows| {
        select(
            rows.collect::<SqliteResult<Vec<_>>>()?,
            selector,
            "album",
            "Use an ID.",
            |a| (a.id, a.name.as_deref().unwrap_or("unavailable").to_owned()),
        )
    })?;
    entry.value.with_context(|| format!("album {}", entry.id))
}

async fn load(session: &Session, album: &Collection) -> Result<(Vec<Upload>, Vec<i64>)> {
    let pending = files::pending(session, album.id, &album.key).await?;
    let mut unreadable = pending.unreadable;
    let mut uploads = Vec::with_capacity(pending.files.len());
    for upload in pending.files {
        let id = upload.remote.id;
        let updated_at = upload.remote.updation_time;
        let view = files::interpret(
            &upload.remote,
            &upload.key,
            &upload.documents,
            session.user_id,
        )
        .map_err(anyhow::Error::from)
        .and_then(|file| {
            let photo_time = photo_time(&file);
            let label = format!("{id}  {}", escape_controls(&file.name));
            Ok((label, FileView::new(file, &[album.id], photo_time)?))
        });
        match view {
            Ok((label, view)) => uploads.push(Upload {
                id,
                updated_at,
                label,
                view,
            }),
            Err(error) => {
                eprintln!("file {id}: {error:#}");
                unreadable.push(id);
            }
        }
    }
    if !unreadable.is_empty() {
        eprintln!(
            "{} pending {} could not be read; review by ID: {}",
            unreadable.len(),
            if unreadable.len() == 1 {
                "upload"
            } else {
                "uploads"
            },
            ids(&unreadable).join(" ")
        );
    }
    Ok((uploads, unreadable))
}
