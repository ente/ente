use std::collections::HashSet;

use ente_space::{MessageActivity, SpaceActor, SpaceProfile};
use futures_util::try_join;
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::{SessionResult, SpaceSession, pictures::avatar_id, session::millis};

const PEOPLE: &str = "people/2";

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Person {
    pub id: String,
    pub username: String,
    pub name: Option<String>,
    pub picture: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Friend {
    pub person: Person,
    pub unread: bool,
    pub last: Option<LastMessage>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct LastMessage {
    pub text: Option<String>,
    pub mine: bool,
    // The latest thing was a heart that `mine` left on the message with this text.
    pub heart: bool,
    pub created_at_ms: i64,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct FriendRequest {
    pub id: i64,
    pub person: Person,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct People {
    pub friends: Vec<Friend>,
    pub requests: Vec<FriendRequest>,
    pub sent: Vec<FriendRequest>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum FriendState {
    Friends,
    Requested,
}

impl From<SpaceActor> for Person {
    fn from(actor: SpaceActor) -> Self {
        let profile = actor.profile.ok().flatten();
        Self {
            picture: actor
                .avatar
                .filter(|_| profile.is_some())
                .map(|avatar| avatar_id(&actor.space_id, &avatar)),
            id: actor.space_id,
            username: actor.space_slug,
            name: profile
                .as_ref()
                .and_then(SpaceProfile::preferred_name)
                .map(str::to_owned),
        }
    }
}

fn last_message(activity: MessageActivity) -> SessionResult<Option<LastMessage>> {
    let heart = match activity.activity_type.as_str() {
        "message" | "post_reply" => false,
        "message_like" => true,
        _ => return Ok(None),
    };
    Ok(Some(LastMessage {
        text: activity.content.ok().flatten().map(|content| content.text),
        mine: activity.outgoing,
        heart,
        created_at_ms: millis(&activity.created_at)?,
    }))
}

impl SpaceSession {
    pub fn cached_people(&self) -> Option<People> {
        self.store().get(PEOPLE)
    }

    pub async fn people(&self) -> SessionResult<People> {
        let own = self.own_id().await?;
        let lists = async {
            try_join!(
                self.ctx().list_conversations(&own),
                self.ctx().list_friend_requests(&own),
                self.ctx().list_sent_friend_requests(&own),
            )
        };
        let (mut conversations, requests, sent) = self.call(lists).await?;
        let mut friends = Vec::with_capacity(conversations.friends.len());
        for friend in conversations.friends {
            let person = Person::from(friend.friend);
            let (unread, last) = match conversations.chat_summaries.remove(&person.id) {
                Some(chat) => (
                    !chat.unread_activities.is_empty(),
                    last_message(chat.latest_activity)?,
                ),
                None => (false, None),
            };
            friends.push(Friend {
                person,
                unread,
                last,
            });
        }
        let mut requests: Vec<_> = requests
            .into_iter()
            .map(|request| FriendRequest {
                id: request.request_id,
                person: request.requester.into(),
            })
            .collect();
        let mut sent: Vec<_> = sent
            .into_iter()
            .map(|request| FriendRequest {
                id: request.request_id,
                person: request.target.into(),
            })
            .collect();
        let mut seen = HashSet::new();
        friends.retain(|friend| seen.insert(friend.person.id.clone()));
        requests.retain(|request| seen.insert(request.person.id.clone()));
        sent.retain(|request| seen.insert(request.person.id.clone()));
        let people = People {
            friends,
            requests,
            sent,
        };
        self.store().put(PEOPLE, &people);
        Ok(people)
    }

    pub async fn add_friend(&self, username: &str) -> SessionResult<FriendState> {
        let own = self.own_id().await?;
        let relationship = self
            .call(self.ctx().request_friend_by_username(&own, username))
            .await?;
        Ok(if relationship.status == "friend" {
            FriendState::Friends
        } else {
            FriendState::Requested
        })
    }

    pub async fn accept_request(&self, request: i64) -> SessionResult<()> {
        let own = self.own_id().await?;
        self.call(self.ctx().confirm_friend_request(&own, request))
            .await?;
        Ok(())
    }

    // Declines a request someone sent, or takes back one's own.
    pub async fn remove_request(&self, request: i64) -> SessionResult<()> {
        let own = self.own_id().await?;
        self.call(self.ctx().delete_friend_request(&own, request))
            .await
    }

    pub async fn unfriend(&self, friend: &str) -> SessionResult<()> {
        let own = self.own_id().await?;
        self.call(self.ctx().unfriend_by_space(&own, friend)).await
    }

    pub async fn mark_read(&self, friend: &str) -> SessionResult<()> {
        let own = self.own_id().await?;
        self.call(self.ctx().mark_notifications_read(own, friend))
            .await?;
        Ok(())
    }

    pub async fn poke(&self, friend: &str) -> SessionResult<()> {
        let own = self.own_id().await?;
        let request = Uuid::new_v4().to_string();
        self.call(self.ctx().send_poke(&own, friend, &request))
            .await
    }
}
