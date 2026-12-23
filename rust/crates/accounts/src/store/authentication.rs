use super::{Credentials, Error, Item, LoginStore, PendingSignup, Registry, Result, endpoint};
use crate::{
    AccountsClient,
    login::{LoginFlow, LoginStep},
    signup::Signup,
};
use ente_core::b64;
use serde::{Deserialize, Serialize};
use std::sync::{Arc, Mutex, MutexGuard};
use tokio::{runtime::Handle, sync::oneshot};
use uuid::Uuid;
use zeroize::Zeroizing;

pub enum Request {
    Login {
        email: String,
        server: Option<String>,
    },
    Reauthenticate(Uuid),
    Signup {
        email: String,
        server: Option<String>,
    },
    Password(String),
    Code(String),
    Passkey,
    Resend,
    ResumeSignup(Uuid),
    RetrySave,
}

pub enum AuthenticationStep {
    EmailCode,
    Password,
    SecondFactor {
        totp: bool,
        passkey_url: Option<String>,
    },
    Waiting,
    RetrySave,
    Complete,
}

#[derive(Clone, Serialize, Deserialize)]
pub(super) struct Checkpoint {
    pub id: Uuid,
    pub server: String,
    pub signup: Signup,
}

impl Checkpoint {
    pub fn matches(&self, c: &Credentials) -> bool {
        self.server == c.server
            && self.signup.user_id == c.user_id
            && self
                .signup
                .public_key()
                .is_none_or(|key| key == b64::encode(&c.public_key))
    }
}

struct Attempt {
    store: Arc<LoginStore>,
    api: AccountsClient,
    server: String,
    email: String,
    target: Target,
    flow: Flow,
}

enum Flow {
    Start,
    Published,
    Login(Box<LoginFlow>),
    Signup,
    Verified(Arc<Checkpoint>, Handle),
    Checkpoint(Arc<Checkpoint>),
    Prepared(Arc<Checkpoint>),
    Save {
        credentials: Box<Credentials>,
        runtime: Handle,
    },
}

#[derive(Clone, Copy)]
pub(super) enum Target {
    Add,
    Login { id: Uuid, credential_id: Uuid },
    Signup(Option<Uuid>),
}

impl Target {
    pub(super) fn is_signup(self) -> bool {
        matches!(self, Self::Signup(_))
    }

    fn check(self, index: &Registry) -> Result<()> {
        match self {
            Self::Add => Ok(()),
            Self::Login { id, credential_id } => index.current(id, credential_id).map(|_| ()),
            Self::Signup(id) if index.signup.as_ref().map(|s| s.id) != id => Err(Error::Cancelled),
            Self::Signup(_) => Ok(()),
        }
    }
}

pub struct Authentication {
    id: Uuid,
    store: Arc<LoginStore>,
    state: Mutex<State>,
}

enum State {
    Ready,
    Active(Box<Attempt>),
    Busy,
    Closed,
}

impl LoginStore {
    pub fn auth_flow(self: &Arc<Self>) -> Arc<Authentication> {
        Arc::new(Authentication {
            id: Uuid::new_v4(),
            store: self.clone(),
            state: Mutex::new(State::Ready),
        })
    }
}

impl Authentication {
    fn lock(&self) -> Result<MutexGuard<'_, State>> {
        self.state.lock().map_err(|_| Error::Invalid)
    }

    pub fn cancel(&self) {
        if let Ok(mut state) = self.lock() {
            *state = State::Closed;
        }
    }

    fn begin(&self, request: &Request) -> Result<Box<Attempt>> {
        let mut state = self.lock()?;
        match &*state {
            State::Ready => {
                let attempt = self.start(request)?;
                *state = State::Busy;
                Ok(attempt)
            }
            State::Active(attempt) => {
                let checked = self
                    .store
                    .access(|index, writer| self.check(attempt, index, writer));
                if matches!(checked, Err(Error::Cancelled)) {
                    *state = State::Closed;
                }
                checked?;
                let State::Active(attempt) = std::mem::replace(&mut *state, State::Busy) else {
                    return Err(Error::Invalid);
                };
                Ok(attempt)
            }
            State::Closed => Err(Error::Cancelled),
            State::Busy => Err(Error::Invalid),
        }
    }

    fn check(&self, attempt: &Attempt, index: &Registry, writer: &super::Writer) -> Result<()> {
        if writer.attempt != Some(self.id) {
            return Err(Error::Cancelled);
        }
        attempt.target.check(index)
    }

    fn start(&self, request: &Request) -> Result<Box<Attempt>> {
        let (email, server, target, flow) = self.store.access(|index, writer| {
            let start = match request {
                Request::Login { email, server } => (
                    email.clone(),
                    endpoint(server.as_deref())?,
                    Target::Add,
                    Flow::Start,
                ),
                Request::Signup { .. } if index.signup.is_some() => {
                    return Err(Error::Cancelled);
                }
                Request::Signup { email, server } => (
                    email.clone(),
                    endpoint(server.as_deref())?,
                    Target::Signup(None),
                    Flow::Start,
                ),
                Request::ResumeSignup(id) => {
                    let saved = index
                        .pending(*id)?
                        .checkpoint(self.store.storage.as_ref())?;
                    if let Some(login) = index.account(&saved.server, saved.signup.user_id)
                        && saved
                            .signup
                            .public_key()
                            .is_some_and(|key| key != b64::encode(&login.public_key))
                    {
                        return Err(Error::IdentityMismatch);
                    }
                    (
                        saved.signup.email.clone(),
                        saved.server.clone(),
                        Target::Signup(Some(*id)),
                        Flow::Checkpoint(Arc::new(saved)),
                    )
                }
                Request::Reauthenticate(id) => {
                    let login = index.login(*id)?;
                    (
                        login.email.clone(),
                        login.server.clone(),
                        Target::Login {
                            id: *id,
                            credential_id: login.credential_id,
                        },
                        Flow::Start,
                    )
                }
                _ => return Err(Error::Invalid),
            };
            writer.attempt = Some(self.id);
            Ok(start)
        })?;
        Ok(Box::new(Attempt {
            store: self.store.clone(),
            api: self.store.client.api(&server)?,
            server,
            email,
            target,
            flow,
        }))
    }

    pub async fn submit(self: &Arc<Self>, request: Request) -> Result<AuthenticationStep> {
        let mut attempt = self.begin(&request)?;
        let flow = Arc::clone(self);
        let (reply, waiter) = oneshot::channel();
        let retrying = matches!(request, Request::RetrySave);
        tokio::spawn(async move {
            let mut result = attempt.advance(request).await;
            if matches!(attempt.flow, Flow::Prepared(_)) {
                result = flow
                    .lock()
                    .and_then(|state| flow.save(&state, &mut attempt, result, &reply));
                if result.is_ok() {
                    result = attempt.upload_keys().await;
                }
            }
            let result = flow.finish(attempt, result, retrying, &reply);
            let _ = reply.send(result);
        });
        waiter.await.map_err(|_| Error::Cancelled)?
    }

    fn save(
        &self,
        state: &State,
        attempt: &mut Attempt,
        result: Result<AuthenticationStep>,
        reply: &oneshot::Sender<Result<AuthenticationStep>>,
    ) -> Result<AuthenticationStep> {
        if matches!(state, State::Closed) || reply.is_closed() {
            return Err(Error::Cancelled);
        }
        self.store.access(|index, writer| {
            if reply.is_closed() {
                return Err(Error::Cancelled);
            }
            self.check(attempt, index, writer)?;
            let step = result?;
            attempt.persist(index)?;
            Ok(step)
        })
    }

    fn finish(
        &self,
        mut attempt: Box<Attempt>,
        result: Result<AuthenticationStep>,
        retrying: bool,
        reply: &oneshot::Sender<Result<AuthenticationStep>>,
    ) -> Result<AuthenticationStep> {
        let mut state = self.lock()?;
        let result = match self.save(&state, &mut attempt, result, reply) {
            result if retrying => result,
            Err(Error::Locked | Error::Storage)
                if matches!(
                    attempt.flow,
                    Flow::Save { .. } | Flow::Verified(..) | Flow::Prepared(_)
                ) =>
            {
                Ok(AuthenticationStep::RetrySave)
            }
            Err(Error::Auth(crate::Error::Http(_))) if attempt.has_saved_keys() => {
                Ok(AuthenticationStep::RetrySave)
            }
            other => other,
        };
        *state = match result {
            Ok(AuthenticationStep::Complete)
            | Err(
                Error::Cancelled
                | Error::IdentityMismatch
                | Error::Auth(crate::Error::SessionInvalid),
            ) => State::Closed,
            _ if matches!(attempt.flow, Flow::Start) => State::Ready,
            _ => State::Active(attempt),
        };
        result
    }
}

impl Attempt {
    fn persist(&mut self, index: &mut Registry) -> Result<()> {
        let store = &self.store;
        match &self.flow {
            Flow::Save { credentials, .. } => {
                for old in store.publish(index, credentials, self.target)? {
                    tokio::spawn(async move {
                        let _ = old.revoke().await;
                    });
                }
                self.flow = Flow::Published;
            }
            Flow::Verified(value, _) | Flow::Prepared(value) => {
                if matches!(self.flow, Flow::Verified(..))
                    && index.account(&value.server, value.signup.user_id).is_some()
                {
                    return Err(Error::IdentityMismatch);
                }
                let mut next = index.clone();
                if let Some(old) = next.signup.replace(PendingSignup {
                    id: value.id,
                    email: value.signup.email.clone(),
                    server: value.server.clone(),
                    user_id: value.signup.user_id,
                }) {
                    next.cleanup.push(Item::Signup(old.id));
                }
                index.publish(
                    store.storage.as_ref(),
                    Item::Signup(value.id),
                    value.as_ref(),
                    next,
                )?;
                self.target = Target::Signup(Some(value.id));
                self.flow = Flow::Checkpoint(value.clone());
            }
            _ => {}
        }
        Ok(())
    }

    async fn advance(&mut self, request: Request) -> Result<AuthenticationStep> {
        let api = &self.api;
        let step = match (&mut self.flow, request) {
            (Flow::Start, Request::Login { .. } | Request::Reauthenticate(_)) => {
                let (flow, step) = LoginFlow::start(api, self.email.clone()).await?;
                self.flow = Flow::Login(Box::new(flow));
                step
            }
            (Flow::Start, Request::Signup { .. }) | (Flow::Signup, Request::Resend) => {
                api.send_otp(&self.email, "signup", true).await?;
                self.flow = Flow::Signup;
                return Ok(AuthenticationStep::EmailCode);
            }
            (Flow::Login(flow), Request::Resend) => {
                flow.resend_code(api).await?;
                return Ok(AuthenticationStep::EmailCode);
            }
            (Flow::Login(flow), Request::Password(password)) => {
                flow.submit_password(api, &Zeroizing::new(password)).await?
            }
            (Flow::Login(flow), Request::Code(code)) => flow.submit_code(api, &code).await?,
            (Flow::Login(flow), Request::Passkey) => match flow.poll_passkey(api).await? {
                Some(step) => step,
                None => return Ok(AuthenticationStep::Waiting),
            },
            (Flow::Signup, Request::Code(code)) => {
                let response = api.verify_email(&self.email, &code, None).await?;
                let signup = Signup::verified(self.email.clone(), response)?;
                self.flow = Flow::Verified(
                    Arc::new(Checkpoint {
                        id: Uuid::new_v4(),
                        server: self.server.clone(),
                        signup,
                    }),
                    Handle::current(),
                );
                return Ok(AuthenticationStep::Password);
            }
            (Flow::Verified(..), Request::RetrySave) => return Ok(AuthenticationStep::Password),
            (Flow::Checkpoint(value), Request::Password(password)) => {
                let signup = value.signup.prepare(api, &Zeroizing::new(password)).await?;
                self.flow = Flow::Prepared(Arc::new(Checkpoint {
                    id: Uuid::new_v4(),
                    server: self.server.clone(),
                    signup,
                }));
                return Ok(AuthenticationStep::RetrySave);
            }
            (Flow::Prepared(_), Request::RetrySave) => return Ok(AuthenticationStep::RetrySave),
            (Flow::Checkpoint(_), Request::ResumeSignup(_) | Request::RetrySave) => {
                return self.upload_keys().await;
            }
            (Flow::Save { .. }, Request::RetrySave) => return Ok(AuthenticationStep::Complete),
            _ => return Err(Error::Invalid),
        };
        Ok(match step {
            LoginStep::EmailCode => AuthenticationStep::EmailCode,
            LoginStep::Password => AuthenticationStep::Password,
            LoginStep::SecondFactor { totp, passkey } => {
                let Flow::Login(flow) = &self.flow else {
                    return Err(Error::Invalid);
                };
                AuthenticationStep::SecondFactor {
                    totp,
                    passkey_url: if passkey {
                        Some(flow.passkey_url(api, &self.store.passkey_redirect)?)
                    } else {
                        None
                    },
                }
            }
            LoginStep::Complete(account) => return self.complete(*account),
        })
    }

    fn has_saved_keys(&self) -> bool {
        matches!(&self.flow, Flow::Checkpoint(value) if value.signup.public_key().is_some())
    }

    async fn upload_keys(&mut self) -> Result<AuthenticationStep> {
        let Flow::Checkpoint(value) = &self.flow else {
            return Err(Error::Invalid);
        };
        if value.signup.public_key().is_none() {
            return Ok(AuthenticationStep::Password);
        }
        let account = value.signup.finish(&self.api).await?;
        self.complete(account)
    }

    fn complete(&mut self, account: crate::AuthenticatedAccount) -> Result<AuthenticationStep> {
        let credentials = Credentials::new(self.server.clone(), self.email.clone(), account)?;
        self.flow = Flow::Save {
            credentials: Box::new(credentials),
            runtime: Handle::current(),
        };
        Ok(AuthenticationStep::Complete)
    }
}

impl Drop for Attempt {
    fn drop(&mut self) {
        let (runtime, user_id, token) = match &self.flow {
            Flow::Save {
                credentials,
                runtime,
            } if !self.target.is_signup() => {
                (runtime, credentials.user_id, credentials.token.as_slice())
            }
            Flow::Verified(value, runtime) => (runtime, value.signup.user_id, value.signup.token()),
            _ => return,
        };
        let store = self.store.clone();
        let server = self.server.clone();
        let token = Zeroizing::new(token.to_vec());
        runtime.spawn(async move {
            if let Ok(Some(revocation)) =
                store.access(|index, _| Ok(store.revocation(index, &server, user_id, &token)))
            {
                let _ = revocation.revoke().await;
            }
        });
    }
}
