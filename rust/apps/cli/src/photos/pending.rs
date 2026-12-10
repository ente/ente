use std::collections::HashSet;

use anyhow::{Context, Result, ensure};
use dialoguer::{Confirm, MultiSelect, console::Term};
use ente_collections::client::{Review, review_pending_files};
use ente_core::Session;
use ente_photos::{
    collections::{self, Collection},
    files,
};
use serde_json::json;

use crate::{
    args::{Options, PendingCommand, PendingReviewArgs},
    core_db::SqliteResult,
    output::{self, FileView, MAX_CANDIDATES, PendingView, escape_controls, select},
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
            let album = find_album(replica, &album, session.user_id)?;
            let (uploads, unreadable) = load(session, &album).await?;
            let views = uploads.into_iter().map(|upload| Ok(upload.view));
            output::pending(views, &album.name, &list, options.json)?;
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
    let album = find_album(replica, &album, session.user_id)?;
    let (uploads, unreadable) = load(session, &album).await?;

    let mut selected = Vec::new();
    let mut seen = HashSet::new();
    for id in files {
        ensure!(
            uploads.iter().any(|upload| upload.id == id) || unreadable.contains(&id),
            "no pending upload matches {id}; run photos album pending list again"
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
    let noun = if selected.len() == 1 {
        "upload"
    } else {
        "uploads"
    };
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
                        "{verb} {} {noun} in {:?}?",
                        selected.len(),
                        album.name
                    ))
                    .default(false)
                    .interact_on(&Term::stderr())?,
                "cancelled"
            );
        }
        review_pending_files(session, album.id, review, &selected)
            .await
            .context("review did not finish; some uploads may have changed; list pending uploads again before retrying")?;
    }
    output::action(
        options.json,
        &json!({
            "dryRun": dry_run,
            "action": verb.to_lowercase(),
            "albumId": album.id.to_string(),
            "fileIds": selected.iter().map(i64::to_string).collect::<Vec<_>>(),
        }),
        &format!(
            "{} {} {noun} in {:?}.",
            if dry_run { planned } else { done },
            selected.len(),
            album.name,
        ),
    )
}

struct Upload {
    id: i64,
    label: String,
    view: PendingView,
}

fn find_album(replica: &Replica<'_>, selector: &str, user_id: i64) -> Result<Collection> {
    let entry = replica.collections(Some(selector), Some((MAX_CANDIDATES + 1) as i64), |rows| {
        select(
            rows.collect::<SqliteResult<Vec<_>>>()?,
            selector,
            "album",
            "Use an ID.",
            |a| (a.id, a.name.as_deref().unwrap_or("unavailable").to_owned()),
        )
    })?;
    let album = entry.value.with_context(|| format!("album {}", entry.id))?;
    ensure!(
        replica
            .album_record(album.id)?
            .is_some_and(|record| collections::can_moderate(&record.remote, user_id)),
        "only the owner and admins of {:?} can review its uploads",
        album.name
    );
    Ok(album)
}

async fn load(session: &Session, album: &Collection) -> Result<(Vec<Upload>, Vec<i64>)> {
    let pending = files::pending(session, album.id, &album.key).await?;
    let mut unreadable = pending.unreadable;
    let mut uploads = Vec::with_capacity(pending.files.len());
    for upload in pending.files {
        let id = upload.remote.id;
        let uploaded_at = upload.remote.collection_added_at();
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
            let view = FileView::new(file, &[album.id], photo_time)?;
            Ok((label, PendingView::new(view, uploaded_at)?))
        });
        match view {
            Ok((label, view)) => uploads.push(Upload { id, label, view }),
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
            unreadable
                .iter()
                .map(i64::to_string)
                .collect::<Vec<_>>()
                .join(" ")
        );
    }
    Ok((uploads, unreadable))
}
