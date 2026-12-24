use ente_core::{
    b64,
    crypto::{Key, Nonce, SecretKey, SecretVec, secretbox},
    pq,
};

use crate::{
    AccountSecrets, AccountsClient, AuthenticatedAccount, Error, Result,
    auth::{self, KeyAttributes, SrpAttributes, derive_kek, get_recovery_key, payload},
    lifecycle,
    models::{AuthResponse, TwoFactorRecoveryResponse, TwoFactorType},
    security,
    signup::Signup,
};

pub enum LoginStep {
    EmailCode,
    Password,
    SecondFactor { totp: bool, passkey: bool },
    Complete(Box<AuthenticatedAccount>),
}

pub enum LoginMethod {
    EmailCode { has_srp: bool },
    Password(SrpAttributes),
}

pub async fn login_method(client: &AccountsClient, email: &str) -> Result<LoginMethod> {
    match client.get_srp_attributes(email).await {
        Ok(attributes) if !attributes.is_email_mfa_enabled => Ok(LoginMethod::Password(attributes)),
        Ok(_) => Ok(LoginMethod::EmailCode { has_srp: true }),
        Err(Error::SrpNotConfigured) => Ok(LoginMethod::EmailCode { has_srp: false }),
        Err(error) => Err(error),
    }
}

pub enum LoginResult {
    Signup(Box<Signup>),
    SecondFactor(Box<LoginChallenge>),
    PasswordRequired(Box<AuthResponse>),
    Unlocked {
        response: Box<AuthResponse>,
        account: Box<AuthenticatedAccount>,
    },
}

pub struct LoginChallenge {
    response: AuthResponse,
    kek: Option<SecretVec>,
}

pub async fn verify_email(
    client: &AccountsClient,
    email: &str,
    code: &str,
    source: Option<&str>,
) -> Result<LoginResult> {
    let response = client.verify_email(email, code, source).await?;
    if response.key_attributes.is_none()
        && !response.is_mfa_required()
        && !response.is_passkey_required()
    {
        return Ok(LoginResult::Signup(Box::new(Signup::verified(
            email.to_owned(),
            response,
        )?)));
    }
    classify(response, None)
}

pub async fn login_with_password(
    client: &AccountsClient,
    attributes: &SrpAttributes,
    password: &str,
) -> Result<LoginResult> {
    let (response, kek) = client.login_with_srp(password, attributes).await?;
    classify(response, Some(kek))
}

fn classify(response: AuthResponse, kek: Option<SecretVec>) -> Result<LoginResult> {
    if response.is_mfa_required() || response.is_passkey_required() {
        return Ok(LoginResult::SecondFactor(Box::new(LoginChallenge {
            response,
            kek,
        })));
    }
    complete(response, kek.as_deref())
}

fn complete(response: AuthResponse, kek: Option<&[u8]>) -> Result<LoginResult> {
    if response.is_mfa_required() || response.is_passkey_required() {
        return Err(Error::InvalidInput(
            "Second factor verification is required".into(),
        ));
    }
    if response.key_attributes.is_none() {
        return Err(Error::MissingKeyAttributes);
    }
    if response
        .encrypted_token
        .as_deref()
        .is_none_or(str::is_empty)
        && response
            .pq_encrypted_token
            .as_deref()
            .is_none_or(str::is_empty)
    {
        return Err(Error::Protocol("Missing encrypted login token".into()));
    }
    match kek {
        Some(kek) => {
            let account = unlock(&response, kek)?;
            Ok(LoginResult::Unlocked {
                response: Box::new(response),
                account: Box::new(account),
            })
        }
        None => Ok(LoginResult::PasswordRequired(Box::new(response))),
    }
}

impl LoginChallenge {
    pub fn totp_available(&self) -> bool {
        self.response.is_mfa_required()
    }

    pub fn passkey_session_id(&self) -> Option<&str> {
        self.response
            .passkey_session_id
            .as_deref()
            .filter(|id| !id.is_empty())
    }

    fn session_id(&self, kind: TwoFactorType) -> Result<&str> {
        match kind {
            TwoFactorType::Totp => self
                .response
                .get_two_factor_session_id()
                .map(String::as_str),
            TwoFactorType::Passkey => self.passkey_session_id(),
        }
        .ok_or_else(|| Error::InvalidInput("Second factor is not available".into()))
    }

    pub fn passkey_url(&self, client_package: &str, redirect: &str) -> Result<String> {
        Ok(build_passkey_verification_url(
            self.response
                .accounts_url
                .as_deref()
                .ok_or(Error::MissingField("accountsUrl"))?,
            self.session_id(TwoFactorType::Passkey)?,
            client_package,
            redirect,
            None,
        ))
    }

    pub async fn verify_totp(&self, client: &AccountsClient, code: &str) -> Result<LoginResult> {
        let verified = client
            .verify_totp(self.session_id(TwoFactorType::Totp)?, code)
            .await?;
        complete(verified, self.kek.as_deref())
    }

    pub async fn poll_passkey(&self, client: &AccountsClient) -> Result<Option<LoginResult>> {
        client
            .check_passkey_status(self.session_id(TwoFactorType::Passkey)?)
            .await?
            .map(|response| complete(response, self.kek.as_deref()))
            .transpose()
    }

    pub async fn recovery(
        &self,
        client: &AccountsClient,
        kind: TwoFactorType,
    ) -> Result<TwoFactorRecoveryResponse> {
        client
            .get_two_factor_recovery(self.session_id(kind)?, kind)
            .await
    }

    pub async fn recover(
        &self,
        client: &AccountsClient,
        kind: TwoFactorType,
        recovery: &TwoFactorRecoveryResponse,
        key: &str,
    ) -> Result<LoginResult> {
        let response =
            lifecycle::recover_two_factor(client, kind, self.session_id(kind)?, recovery, key)
                .await?;
        complete(response.into(), self.kek.as_deref())
    }
}

enum State {
    EmailCode,
    Password(SrpAttributes),
    Unlock(Box<AuthResponse>),
    SecondFactor(Box<LoginChallenge>),
    Complete,
}

pub struct LoginFlow {
    email: String,
    has_srp: bool,
    state: State,
}

impl LoginFlow {
    pub async fn start(client: &AccountsClient, email: String) -> Result<(Self, LoginStep)> {
        let (flow, step) = Self::prepare(client, email).await?;
        if matches!(step, LoginStep::EmailCode) {
            flow.resend_code(client).await?;
        }
        Ok((flow, step))
    }

    pub async fn prepare(client: &AccountsClient, email: String) -> Result<(Self, LoginStep)> {
        let (state, step, has_srp) = match login_method(client, &email).await? {
            LoginMethod::EmailCode { has_srp } => (State::EmailCode, LoginStep::EmailCode, has_srp),
            LoginMethod::Password(attributes) => {
                (State::Password(attributes), LoginStep::Password, true)
            }
        };
        Ok((
            Self {
                email,
                has_srp,
                state,
            },
            step,
        ))
    }

    pub async fn submit_password(
        &mut self,
        client: &AccountsClient,
        password: &str,
    ) -> Result<LoginStep> {
        match &self.state {
            State::Unlock(response) => {
                let kek = password_kek(response, password)?;
                let account = unlock(response, &kek)?;
                if !self.has_srp {
                    setup_srp(client, &account, &kek).await;
                }
                self.state = State::Complete;
                Ok(LoginStep::Complete(Box::new(account)))
            }
            State::Password(attributes) => {
                let result = login_with_password(client, attributes, password).await?;
                self.advance(result)
            }
            _ => Err(Error::InvalidInput("Password is not expected".into())),
        }
    }

    pub async fn submit_code(&mut self, client: &AccountsClient, code: &str) -> Result<LoginStep> {
        let result = match &self.state {
            State::EmailCode => verify_email(client, &self.email, code, None).await?,
            State::SecondFactor(challenge) => challenge.verify_totp(client, code).await?,
            _ => {
                return Err(Error::InvalidInput(
                    "Verification code is not expected".into(),
                ));
            }
        };
        self.advance(result)
    }

    pub async fn resend_code(&self, client: &AccountsClient) -> Result<()> {
        if !matches!(self.state, State::EmailCode) {
            return Err(Error::InvalidInput("Email code is not expected".into()));
        }
        client.send_otp(&self.email, "login", false).await
    }

    fn challenge(&self) -> Result<&LoginChallenge> {
        match &self.state {
            State::SecondFactor(challenge) => Ok(challenge),
            _ => Err(Error::InvalidInput("Second factor is not expected".into())),
        }
    }

    pub fn passkey_url(&self, client: &AccountsClient, redirect: &str) -> Result<String> {
        self.challenge()?
            .passkey_url(client.client_package(), redirect)
    }

    pub async fn poll_passkey(&mut self, client: &AccountsClient) -> Result<Option<LoginStep>> {
        self.challenge()?
            .poll_passkey(client)
            .await?
            .map(|result| self.advance(result))
            .transpose()
    }

    fn advance(&mut self, result: LoginResult) -> Result<LoginStep> {
        let (state, step) = match result {
            LoginResult::Signup(_) => return Err(Error::MissingKeyAttributes),
            LoginResult::SecondFactor(challenge) => {
                let step = LoginStep::SecondFactor {
                    totp: challenge.totp_available(),
                    passkey: challenge.passkey_session_id().is_some(),
                };
                (State::SecondFactor(challenge), step)
            }
            LoginResult::PasswordRequired(response) => {
                (State::Unlock(response), LoginStep::Password)
            }
            LoginResult::Unlocked { account, .. } => {
                (State::Complete, LoginStep::Complete(account))
            }
        };
        self.state = state;
        Ok(step)
    }
}

pub fn build_passkey_verification_url(
    accounts_url: &str,
    passkey_session_id: &str,
    client_package: &str,
    redirect: &str,
    recover: Option<&str>,
) -> String {
    let mut params = vec![
        ("clientPackage", client_package),
        ("passkeySessionID", passkey_session_id),
        ("redirect", redirect),
    ];
    if let Some(recover) = recover {
        params.push(("recover", recover));
    }

    let query = params
        .into_iter()
        .map(|(key, value)| format!("{key}={}", urlencoding::encode(value)))
        .collect::<Vec<_>>()
        .join("&");

    format!("{accounts_url}/passkeys/verify?{query}")
}

pub async fn unlock_password_for_login(
    client: &AccountsClient,
    response: &AuthResponse,
    password: &str,
    srp_email: Option<&str>,
) -> Result<AuthenticatedAccount> {
    let kek = password_kek(response, password)?;
    let account = unlock(response, &kek)?;
    if let Some(email) = srp_email {
        match client.get_srp_attributes(email).await {
            Ok(_) => {}
            Err(Error::SrpNotConfigured) => setup_srp(client, &account, &kek).await,
            Err(error) => log::warn!("Could not fetch SRP attributes: {error}"),
        }
    }
    Ok(account)
}

async fn setup_srp(client: &AccountsClient, account: &AuthenticatedAccount, kek: &[u8]) {
    let client = client.with_auth_token(b64::encode_url_safe(&account.secrets.token));
    if let Err(error) = security::setup_srp_with_kek(&client.api, kek).await {
        log::warn!("Could not set up SRP: {error}");
    }
}

pub fn unlock_with_password(
    auth_response: &AuthResponse,
    password: &str,
) -> Result<AuthenticatedAccount> {
    unlock(auth_response, &password_kek(auth_response, password)?)
}

pub fn unlock(auth_response: &AuthResponse, kek: &[u8]) -> Result<AuthenticatedAccount> {
    let key_attributes = auth_response
        .key_attributes
        .as_ref()
        .ok_or(Error::MissingKeyAttributes)?;
    let (master_key, secret_key) = auth::decrypt_keys_only(kek, key_attributes)?;
    finish_unlock(auth_response, key_attributes, master_key, secret_key)
}

pub fn recover_account(
    auth_response: &AuthResponse,
    recovery_key: &str,
) -> Result<AuthenticatedAccount> {
    let attributes = auth_response
        .key_attributes
        .as_ref()
        .ok_or(Error::MissingKeyAttributes)?;
    let recovery_key = auth::recovery_key_from_mnemonic_or_hex(recovery_key)?;
    let encrypted = attributes
        .master_key_encrypted_with_recovery_key
        .as_ref()
        .ok_or(Error::MissingField(
            "master_key_encrypted_with_recovery_key",
        ))?;
    let nonce = attributes
        .master_key_decryption_nonce
        .as_ref()
        .ok_or(Error::MissingField("master_key_decryption_nonce"))?;
    let master_key = SecretVec::new(
        secretbox::decrypt(
            &b64::decode(encrypted)?,
            &Nonce::try_from_slice(&b64::decode(nonce)?)?,
            &Key::try_from_slice(&recovery_key)?,
        )
        .map_err(|_| Error::IncorrectRecoveryKey)?,
    );
    unlock_with_master_key(auth_response, &master_key)
}

pub fn unlock_with_master_key(
    auth_response: &AuthResponse,
    master_key: &[u8],
) -> Result<AuthenticatedAccount> {
    let key_attributes = auth_response
        .key_attributes
        .as_ref()
        .ok_or(Error::MissingKeyAttributes)?;
    let master_key = Key::try_from_slice(master_key)?;
    let secret_key = auth::decrypt_secret_key(&master_key, key_attributes)?;
    finish_unlock(auth_response, key_attributes, master_key, secret_key)
}

fn finish_unlock(
    auth_response: &AuthResponse,
    key_attributes: &KeyAttributes,
    master_key: Key,
    secret_key: SecretKey,
) -> Result<AuthenticatedAccount> {
    if auth_response.is_mfa_required() || auth_response.is_passkey_required() {
        return Err(Error::InvalidInput(
            "Second factor verification is required".into(),
        ));
    }
    let pq_secret_key = key_attributes
        .pq_key_attributes
        .as_ref()
        .map(|attributes| attributes.unlock(&master_key))
        .transpose()
        .map_err(|_| Error::InvalidKeyAttributes)?;
    let sealed_token = pq::SealedCopy {
        classical: auth_response.encrypted_token.as_deref(),
        pq: auth_response.pq_encrypted_token.as_deref(),
        pq_wrapped: None,
    };
    let token = if sealed_token.classical.is_some() || sealed_token.pq.is_some() {
        let token = SecretVec::new(
            pq::open(
                sealed_token,
                &secret_key,
                pq_secret_key.as_ref(),
                pq::SESSION_TOKEN,
                &pq::aad(auth_response.id),
            )
            .map_err(|_| Error::InvalidKeyAttributes)?,
        );
        payload::validate_auth_token(&token)?;
        token
    } else if let Some(token) = &auth_response.token {
        decode_plain_token(token)?
    } else {
        return Err(Error::Protocol("No token in response".into()));
    };
    let public_key = b64::decode(&key_attributes.public_key)?;
    let recovery_key = get_recovery_key(&master_key, key_attributes)?;
    Ok(AuthenticatedAccount {
        user_id: auth_response.id,
        key_attributes: key_attributes.clone(),
        secrets: AccountSecrets {
            token: token.into_vec(),
            master_key: master_key.as_bytes().to_vec(),
            secret_key: secret_key.as_bytes().to_vec(),
            public_key,
        },
        recovery_key,
    })
}

fn password_kek(auth_response: &AuthResponse, password: &str) -> Result<SecretVec> {
    let attributes = auth_response
        .key_attributes
        .as_ref()
        .ok_or(Error::MissingKeyAttributes)?;
    derive_kek(
        password,
        &attributes.kek_salt,
        attributes.mem_limit,
        attributes.ops_limit,
    )
}

fn decode_plain_token(token: &str) -> Result<SecretVec> {
    let bytes = b64::decode_url_safe(token)
        .or_else(|_| b64::decode(token))
        .map_err(|e| Error::Decode(format!("token: {e}")))?;
    Ok(SecretVec::new(bytes))
}

#[cfg(test)]
mod tests;
