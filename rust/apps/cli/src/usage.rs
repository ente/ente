use anyhow::{Result, ensure};
use ente_accounts::AccountsClient;
use ente_core::b64;

use crate::{
    api,
    args::{App, Options},
    output,
    vault::State,
};

pub async fn photos(selected: Option<&str>, options: &Options) -> Result<()> {
    let client = client(App::Photos, selected, options)?;
    output::usage(&client.account_details().await?, options.json)
}

pub async fn locker(selected: Option<&str>, options: &Options) -> Result<()> {
    let client = client(App::Locker, selected, options)?;
    output::locker_usage(&client.locker_usage().await?, options.json)
}

fn client(app: App, selected: Option<&str>, options: &Options) -> Result<AccountsClient> {
    ensure!(
        !options.offline,
        "usage is not stored locally; this command requires network access"
    );
    let state = State::load()?;
    let account = &state.accounts[state.resolve(selected)?];
    let client = api::accounts_client(&account.origin, app)?;
    client.set_auth_token(Some(b64::encode_url_safe(account.token(app)?)));
    Ok(client)
}
