use std::collections::BTreeSet;

use ente_space::{MessageActivity, SpaceActor, SpaceProfile, models::ChatSummary};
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
    #[serde(skip)]
    pub chat: Option<ChatSummary>,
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
        let edits = self.cache_revisions().people;
        let fetched = self.call(self.ctx().list_people(&own)).await?;
        let mut friends = Vec::with_capacity(fetched.friends.len());
        for entry in fetched.friends {
            let (unread, last, chat) = match entry.chat {
                Some(mut chat) => {
                    let unread = chat.has_unread();
                    let id = chat.latest_activity.message_id.take();
                    let last = last_message(chat.latest_activity)?;
                    let visible = last
                        .as_ref()
                        .filter(|m| m.text.is_some() || m.reaction.is_some());
                    let summary = ChatSummary {
                        message_id: visible.and(id),
                        reaction: visible.and_then(|m| m.reaction.clone()),
                        has_unread_activity: !chat.unread_activities.is_empty(),
                    };
                    (unread, last, Some(summary))
                }
                None => (false, None, None),
            };
            friends.push(Friend {
                person: entry.friend.friend.into(),
                unread,
                last,
                chat,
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
            let friend_ids: BTreeSet<String> = people
                .friends
                .iter()
                .map(|entry| entry.person.id.clone())
                .collect();
            let known_avatar_ids: BTreeSet<String> = friend_ids
                .iter()
                .chain(people.requests.iter().map(|request| &request.person.id))
                .chain(people.sent.iter().map(|request| &request.person.id))
                .cloned()
                .collect();
            self.store().put(PEOPLE, &people);
            let mut cached_authors = self.indexed_authors_locked(&revs);
            cached_authors.extend(self.cached_feed_authors_locked(&revs));
            let mut evicted = false;
            for author in cached_authors {
                if author == own || friend_ids.contains(&author) {
                    continue;
                }
                self.remove_author_posts_from_feed(&mut revs, &author);
                if !known_avatar_ids.contains(&author) {
                    self.evict_author_avatars_locked(&mut revs, &author);
                }
                evicted = true;
            }
            if evicted {
                revs.people += 1;
            }
        }
        Ok(people)
    }

    fn promote_request_locked(
        &self,
        _revs: &mut crate::session::CacheRevisions,
        matches: impl Fn(&FriendRequest) -> bool,
    ) {
        if let Some(mut people) = self.store().get::<People>(PEOPLE)
            && let Some(pos) = people.requests.iter().position(matches)
        {
            let accepted = people.requests.remove(pos);
            if !people
                .friends
                .iter()
                .any(|entry| entry.person.id == accepted.person.id)
            {
                people.friends.push(Friend {
                    person: accepted.person,
                    unread: false,
                    last: None,
                    chat: None,
                });
            }
            self.store().put(PEOPLE, &people);
        }
    }

    pub async fn add_friend(&self, username: &str) -> SessionResult<FriendState> {
        let own = self.own_id().await?;
        let target = self.call(self.ctx().lookup_space_by_slug(username)).await?;
        let relationship = self
            .call(self.ctx().request_friend_with_target(&own, &target))
            .await?;
        let is_friend = relationship.is_friend();
        let mut revs = self.cache_edits();
        revs.people += 1;
        if is_friend {
            self.promote_request_locked(&mut revs, |entry| entry.person.id == target.space_id);
        }
        Ok(if is_friend {
            FriendState::Friends
        } else {
            FriendState::Requested
        })
    }

    pub async fn accept_request(&self, request: i64) -> SessionResult<()> {
        let own = self.own_id().await?;
        self.call(self.ctx().confirm_friend_request(&own, request))
            .await?;
        let mut revs = self.cache_edits();
        revs.people += 1;
        self.promote_request_locked(&mut revs, |entry| entry.id == request);
        Ok(())
    }

    pub async fn remove_request(&self, request: i64) -> SessionResult<()> {
        let own = self.own_id().await?;
        self.call(self.ctx().delete_friend_request(&own, request))
            .await?;
        let mut revs = self.cache_edits();
        revs.people += 1;
        if let Some(mut people) = self.store().get::<People>(PEOPLE) {
            people.requests.retain(|entry| entry.id != request);
            people.sent.retain(|entry| entry.id != request);
            self.store().put(PEOPLE, &people);
        }
        Ok(())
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
        self.remove_author_posts_from_feed(&mut revs, friend);
        self.evict_author_avatars_locked(&mut revs, friend);
        Ok(())
    }

    pub async fn mark_read(&self, friend: &str) -> SessionResult<()> {
        let own = self.own_id().await?;
        self.call(self.ctx().mark_notifications_read(own, friend))
            .await?;
        let mut revs = self.cache_edits();
        revs.people += 1;
        if let Some(mut people) = self.store().get::<People>(PEOPLE)
            && let Some(entry) = people
                .friends
                .iter_mut()
                .find(|entry| entry.person.id == friend)
        {
            entry.unread = false;
            self.store().put(PEOPLE, &people);
        }
        Ok(())
    }

    pub async fn poke(&self, friend: &str) -> SessionResult<()> {
        let own = self.own_id().await?;
        let request = Uuid::new_v4().to_string();
        self.call(self.ctx().send_poke(&own, friend, &request))
            .await
    }
}
