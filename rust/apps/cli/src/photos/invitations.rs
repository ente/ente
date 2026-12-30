use anyhow::{Context, Result, ensure};
use ente_collections::client::{ShareDecision, respond_to_collection_share_request};
use ente_core::Session;
use serde_json::json;

use crate::{
    args::{InvitationsCommand, Options},
    family::confirm,
    output::{self, escape_controls},
};

use super::replica::Replica;

pub fn validate(command: &InvitationsCommand, options: &Options) -> Result<()> {
    ensure!(!options.offline, "album invitations require network access");
    if let InvitationsCommand::Approve { invitation, .. } | InvitationsCommand::Reject(invitation) =
        command
    {
        ensure!(
            invitation.dry_run || invitation.yes || options.can_prompt(),
            "reviewing invitations requires confirmation. Supply --yes when running without interactive prompts"
        );
    }
    Ok(())
}

pub async fn run(
    command: InvitationsCommand,
    session: &Session,
    replica: &mut Replica<'_>,
    options: &Options,
) -> Result<()> {
    let pending = replica.sync_invitations(session).await?;
    match pending.unreadable {
        0 => {}
        1 => eprintln!("One album invitation could not be read and remains pending."),
        count => eprintln!("{count} album invitations could not be read and remain pending."),
    }
    let (args, decision) = match command {
        InvitationsCommand::List(list) => {
            output::invitations(pending.invitations, &list, options.json)?;
            ensure!(
                pending.unreadable == 0,
                "album invitation list is incomplete"
            );
            return Ok(());
        }
        InvitationsCommand::Approve {
            invitation,
            auto_accept_future,
        } => (invitation, ShareDecision::Accept { auto_accept_future }),
        InvitationsCommand::Reject(invitation) => (invitation, ShareDecision::Decline),
    };
    let id = args.album_id;
    let invitation = pending
        .invitations
        .into_iter()
        .find(|share| share.collection_id == id)
        .with_context(|| {
            format!("no pending invitation matches {id}. Run photos album invitations list again")
        })?;
    let mut target = format!(
        "the invitation to {:?} from {}",
        invitation.album_name,
        escape_controls(&invitation.inviter_email)
    );
    let (verb, done, auto_accept_future) = match decision {
        ShareDecision::Accept {
            auto_accept_future: true,
        } => {
            target.push_str(" and automatically accept future albums from this inviter");
            ("Approve", "Sent a request to approve", true)
        }
        ShareDecision::Accept { .. } => ("Approve", "Approved", false),
        ShareDecision::Decline => ("Reject", "Sent a rejection for", false),
    };
    let action = verb.to_lowercase();
    let message = if args.dry_run {
        format!("Would {action} {target}.")
    } else {
        confirm(&format!("{verb} {target}?"), args.yes)?;
        respond_to_collection_share_request(session, invitation.inviter_id, id, decision)
            .await
            .context(
                "could not confirm the decision. List album invitations again before retrying",
            )?;
        if matches!(decision, ShareDecision::Accept { .. }) {
            replica.sync_collections(session).await.context(
                "approval sent, but refreshing albums failed. Run photos album list online",
            )?;
            ensure!(
                replica.album_record(id)?.is_some(),
                "album {id} is unavailable after approval. Run photos album invitations list again"
            );
        }
        format!("{done} {target}.")
    };
    output::action(
        options.json,
        &json!({
            "dryRun": args.dry_run,
            "action": action,
            "albumId": id.to_string(),
            "inviterId": invitation.inviter_id.to_string(),
            "autoAcceptFuture": auto_accept_future,
        }),
        &message,
    )
}
