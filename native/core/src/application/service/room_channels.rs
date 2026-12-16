//! Opt-in private channel enrollment and account-scoped temporary membership cleanup.
use super::{Error, Result, repository::Repository};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

#[derive(Clone, Serialize, Deserialize)]
struct Membership {
    room: String,
    chat: i64,
    user: i64,
    joined_at: i64,
    started_at: i64,
}

enum Phase {
    Invite {
        link: String,
    },
    Channel {
        link: String,
    },
    SelfUser {
        link: String,
        check_membership: bool,
    },
    BeforeJoin {
        link: String,
    },
    Join,
    AfterJoin,
    CheckLeave,
    Leave,
}

pub(super) struct Enrollment {
    pub lease: u64,
    scope: String,
    membership: Membership,
    phase: Phase,
    unexpected: bool,
}

impl Enrollment {
    const KEY: &str = "native_room_channel_memberships";

    pub fn join(lease: u64, scope: String, room: String, chat: i64, link: String) -> (Self, Value) {
        let request = json!({"@type":"checkChatInviteLink","invite_link":link});
        (
            Self {
                lease,
                scope,
                membership: Membership {
                    room,
                    chat,
                    user: 0,
                    joined_at: 0,
                    started_at: 0,
                },
                phase: Phase::Invite { link },
                unexpected: false,
            },
            json!({"lease":lease,"request":request}),
        )
    }

    pub fn cleanup(
        lease: u64,
        db: &Repository,
        scope: String,
        keep: Option<&str>,
    ) -> Result<Option<(Self, Value)>> {
        let entries = db.load_document::<Vec<Membership>>(&scope, Self::KEY)?;
        let Some(membership) = entries
            .into_iter()
            .find(|entry| entry.started_at > 0 && Some(entry.room.as_str()) != keep)
        else {
            return Ok(None);
        };
        let request = Self::member_request(&membership);
        Ok(Some((
            Self {
                lease,
                scope,
                membership,
                phase: Phase::CheckLeave,
                unexpected: false,
            },
            json!({"lease":lease,"request":request}),
        )))
    }

    fn member_request(member: &Membership) -> Value {
        json!({"@type":"getChatMember","chat_id":member.chat,
            "member_id":{"@type":"messageSenderUser","user_id":member.user}})
    }

    fn set_receipt(&self, repository: &Repository, save: bool) -> Result<()> {
        let mut entries = repository.load_document::<Vec<Membership>>(&self.scope, Self::KEY)?;
        entries.retain(|entry| entry.chat != self.membership.chat);
        if save {
            if entries.len() >= 48 {
                return Err(Error::Limit);
            }
            entries.push(self.membership.clone());
        }
        repository.save_document(&self.scope, Self::KEY, &entries)
    }

    fn begin_join(&mut self, repository: &Repository, link: &str) -> Result<(Phase, Value)> {
        self.membership.started_at = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .ok()
            .and_then(|stamp| i64::try_from(stamp.as_secs()).ok())
            .filter(|stamp| *stamp > 0)
            .ok_or(Error::InvalidTransition)?;
        self.set_receipt(repository, true)?;
        Ok((
            Phase::Join,
            json!({"@type":"joinChatByInviteLink","invite_link":link}),
        ))
    }

    pub fn still_authorized(&self, marker: Option<&str>) -> bool {
        !matches!(
            self.phase,
            Phase::Invite { .. }
                | Phase::Channel { .. }
                | Phase::SelfUser { .. }
                | Phase::BeforeJoin { .. }
        ) || marker == Some(self.membership.room.as_str())
    }

    pub fn reply(
        mut self,
        repository: &Repository,
        answer: Value,
    ) -> Result<(Option<Self>, Value)> {
        if matches!(
            answer["@type"].as_str(),
            Some("error" | "auralisRequestTimeout")
        ) {
            return Err(Error::InvalidTransition);
        }
        let chat = self.membership.chat;
        let status = answer["status"]["@type"].as_str();
        let (phase, request) = match self.phase {
            Phase::Invite { link } => {
                if answer["@type"] != "chatInviteLinkInfo"
                    || answer["creates_join_request"] != false
                    || !answer["subscription_info"].is_null()
                {
                    return Err(Error::InvalidInput);
                }
                match answer["chat_id"].as_i64() {
                    Some(id) if id == chat => (
                        Phase::Channel { link },
                        json!({"@type":"getChat","chat_id":chat}),
                    ),
                    // A first-time private invite may hide the ID. Explicit consent
                    // covers this free channel invite. Verify the result before playback.
                    Some(0)
                        if answer["type"]["@type"] == "inviteLinkChatTypeChannel"
                            || answer["is_channel"] == true =>
                    {
                        (
                            Phase::SelfUser {
                                link,
                                check_membership: false,
                            },
                            json!({"@type":"getMe"}),
                        )
                    }
                    _ => return Err(Error::InvalidInput),
                }
            }
            Phase::Channel { link } => {
                if answer["id"].as_i64() != Some(chat)
                    || answer["type"]["@type"] != "chatTypeSupergroup"
                    || answer["type"]["is_channel"] != true
                {
                    return Err(Error::InvalidInput);
                }
                (
                    Phase::SelfUser {
                        link,
                        check_membership: true,
                    },
                    json!({"@type":"getMe"}),
                )
            }
            Phase::SelfUser {
                ref link,
                check_membership,
            } => {
                self.membership.user = answer["id"]
                    .as_i64()
                    .filter(|user| *user > 0)
                    .ok_or(Error::InvalidInput)?;
                let link = link.clone();
                if check_membership {
                    (
                        Phase::BeforeJoin { link },
                        Self::member_request(&self.membership),
                    )
                } else {
                    self.begin_join(repository, &link)?
                }
            }
            Phase::BeforeJoin { ref link } => {
                if status != Some("chatMemberStatusLeft") {
                    if status == Some("chatMemberStatusMember")
                        && let Some(joined_at) = answer["joined_chat_date"]
                            .as_i64()
                            .filter(|stamp| *stamp > 0)
                        && let Some(receipt) = repository
                            .load_document::<Vec<Membership>>(&self.scope, Self::KEY)?
                            .into_iter()
                            .find(|entry| {
                                entry.chat == chat
                                    && entry.user == self.membership.user
                                    && entry.joined_at == joined_at
                            })
                    {
                        self.membership.started_at = receipt.started_at;
                        self.membership.joined_at = joined_at;
                        self.set_receipt(repository, true)?;
                    }
                    return if matches!(
                        status,
                        Some(
                            "chatMemberStatusMember"
                                | "chatMemberStatusAdministrator"
                                | "chatMemberStatusCreator"
                        )
                    ) {
                        Ok((None, json!({"done":true})))
                    } else {
                        Err(Error::InvalidTransition)
                    };
                }
                let link = link.clone();
                self.begin_join(repository, &link)?
            }
            Phase::Join => {
                let joined = answer["id"]
                    .as_i64()
                    .filter(|id| *id < 0)
                    .ok_or(Error::InvalidInput)?;
                if joined != chat {
                    self.set_receipt(repository, false)?;
                    self.membership.chat = joined;
                    self.unexpected = true;
                    self.set_receipt(repository, true)?;
                }
                (Phase::AfterJoin, Self::member_request(&self.membership))
            }
            Phase::AfterJoin => {
                if status != Some("chatMemberStatusMember") {
                    return Err(Error::InvalidTransition);
                }
                self.membership.joined_at = answer["joined_chat_date"]
                    .as_i64()
                    .filter(|stamp| *stamp > 0)
                    .ok_or(Error::InvalidInput)?;
                if self.membership.joined_at < self.membership.started_at {
                    self.set_receipt(repository, false)?;
                    return if self.unexpected {
                        Err(Error::InvalidInput)
                    } else {
                        Ok((None, json!({"done":true})))
                    };
                }
                self.set_receipt(repository, true)?;
                if self.unexpected {
                    (Phase::Leave, json!({"@type":"leaveChat","chat_id":chat}))
                } else {
                    return Ok((None, json!({"done":true})));
                }
            }
            Phase::CheckLeave => {
                // After interruption, only accept a join in the bounded interval
                // immediately following the verified pre-join check.
                let since = answer["joined_chat_date"].as_i64().unwrap_or_default();
                let now_matches = if self.membership.joined_at > 0 {
                    since == self.membership.joined_at
                } else {
                    (self.membership.started_at..=self.membership.started_at.saturating_add(10))
                        .contains(&since)
                };
                if status != Some("chatMemberStatusMember") || !now_matches {
                    self.set_receipt(repository, false)?;
                    return Ok((None, json!({"done":true})));
                }
                (Phase::Leave, json!({"@type":"leaveChat","chat_id":chat}))
            }
            Phase::Leave => {
                if answer["@type"] != "ok" {
                    return Err(Error::InvalidTransition);
                }
                self.set_receipt(repository, false)?;
                if self.unexpected {
                    return Err(Error::InvalidInput);
                }
                return Ok((None, json!({"done":true})));
            }
        };
        self.phase = phase;
        let lease = self.lease;
        Ok((Some(self), json!({"lease":lease,"request":request})))
    }
}
