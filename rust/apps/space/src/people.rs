use ente_space::{MessageActivity, SpaceActor, SpaceProfile};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::{SessionResult, SpaceSession, pictures::avatar_id, session::millis};

const PEOPLE: &str = "people/3";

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
    // Emoji reacted by `mine` to the message with `text`, when this activity is a reaction.
    pub reaction: Option<String>,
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
    let reaction = match activity.activity_type.as_str() {
        "message" | "post_reply" => None,
        "message_like" => match activity.reaction {
            Ok(Some(emoji)) => Some(emoji),
            _ => return Ok(None),
        },
        _ => return Ok(None),
    };
    Ok(Some(LastMessage {
        text: activity.content.ok().flatten().map(|content| content.text),
        mine: activity.outgoing,
        reaction,
        created_at_ms: millis(&activity.created_at)?,
    }))
}

impl SpaceSession {
    pub fn cached_people(&self) -> Option<People> {
        self.store().get(PEOPLE)
    }

    pub(crate) fn cached_people_knows(&self, space: &str) -> bool {
        let Some(people) = self.store().get::<People>(PEOPLE) else {
            return true;
        };
        people.friends.iter().any(|entry| entry.person.id == space)
            || people.requests.iter().any(|entry| entry.person.id == space)
            || people.sent.iter().any(|entry| entry.person.id == space)
    }

    pub async fn people(&self) -> SessionResult<People> {
        let own = self.own_id().await?;
        let edits = self.cache_edits().people;
        let fetched = self.call(self.ctx().list_people(&own)).await?;
        let mut friends = Vec::with_capacity(fetched.friends.len());
        for entry in fetched.friends {
            let (unread, last) = match entry.chat {
                Some(chat) => (
                    !chat.unread_activities.is_empty(),
                    last_message(chat.latest_activity)?,
                ),
                None => (false, None),
            };
            friends.push(Friend {
                person: entry.friend.friend.into(),
                unread,
                last,
            });
        }
        let requests = fetched
            .requests
            .into_iter()
            .map(|request| FriendRequest {
                id: request.request_id,
                person: request.requester.into(),
            })
            .collect();
        let sent = fetched
            .sent
            .into_iter()
            .map(|request| FriendRequest {
                id: request.request_id,
                person: request.target.into(),
            })
            .collect();
        let people = People {
            friends,
            requests,
            sent,
        };
        let mut revs = self.cache_edits();
        if revs.people == edits {
            let removed_friends: Vec<String> = self
                .store()
                .get::<People>(PEOPLE)
                .into_iter()
                .flat_map(|previous| previous.friends)
                .filter(|old| {
                    !people
                        .friends
                        .iter()
                        .any(|cur| cur.person.id == old.person.id)
                })
                .map(|old| old.person.id)
                .collect();
            self.store().put(PEOPLE, &people);
            if !removed_friends.is_empty() {
                revs.people += 1;
                for friend in removed_friends {
                    self.remove_author_from_feed(&mut revs, &friend);
                }
            }
        }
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

    pub async fn remove_request(&self, request: i64) -> SessionResult<()> {
        let own = self.own_id().await?;
        self.call(self.ctx().delete_friend_request(&own, request))
            .await
    }

    pub async fn unfriend(&self, friend: &str) -> SessionResult<()> {
        let own = self.own_id().await?;
        self.call(self.ctx().unfriend_by_space(&own, friend))
            .await?;
        let mut revs = self.cache_edits();
        revs.people += 1;
        if let Some(mut people) = self.store().get::<People>(PEOPLE) {
            people.friends.retain(|entry| entry.person.id != friend);
            self.store().put(PEOPLE, &people);
        }
        self.remove_author_from_feed(&mut revs, friend);
        Ok(())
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
