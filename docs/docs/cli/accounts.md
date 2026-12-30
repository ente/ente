# Accounts

Log in to Photos:

```sh
ente account login --app photos
```

The CLI asks for your email and password, then for an email verification code or an authenticator code when your account requires one. When it works, it prints the saved account:

::: code-group

```text [Output]
Name       alice@example.com
Email      alice@example.com
Host       https://api.ente.com
Logged in  photos
Selected   yes
ID         1580559962386438
```

```json [--json]
{
    "account": {
        "id": "1580559962386438",
        "name": "alice@example.com",
        "email": "alice@example.com",
        "host": "https://api.ente.com",
        "apps": ["photos"],
        "selected": true
    },
    "app": "photos"
}
```

:::

`--account NAME` is the local name for this account on this computer. Without it, the login goes to the selected account, or, when there is none yet, to a new account named after its email. `--app` is `photos`, `auth` or `locker`.

If your account uses a passkey, the CLI opens your browser, or prints the link if it cannot. Approve the login there, return to the terminal, and press Enter. When both a passkey and an authenticator are set up, the CLI asks which to use. Passkey login needs a terminal; it does not work with `--input` or `--no-input`.

## Add a second app

Each app has its own login. Log the same account into Auth:

```sh
ente account login --app auth
```

`Logged in` now shows `photos,auth`.

## Use a self-hosted server

```sh
ente account login --account home-server --app photos --host https://api.example.org
```

The server is saved with the account, and every later command uses it. A saved name keeps its server; to log in to another server, use a new name.

## Pick and rename accounts

```sh
ente account list
```

::: code-group

```text [Output]
SELECTED  NAME               EMAIL              HOST                     LOGGED IN    ID
          alice@example.com  alice@example.com  https://api.ente.com     photos,auth  1580559962386438
*         home-server        alice@example.com  https://api.example.org  photos       3
```

```json [--json]
[
    {
        "id": "1580559962386438",
        "name": "alice@example.com",
        "email": "alice@example.com",
        "host": "https://api.ente.com",
        "apps": ["photos", "auth"],
        "selected": false
    },
    {
        "id": "3",
        "name": "home-server",
        "email": "alice@example.com",
        "host": "https://api.example.org",
        "apps": ["photos"],
        "selected": true
    }
]
```

:::

Commands use the selected account. Adding an account selects it; logging in to an existing one keeps the selection. Change the selection with `ente account switch home-server`, or pick an account for one command with `--account NAME` after the subcommand. `ente account rename alice@example.com personal` changes a local name.

`ente account view` shows the selected account. With `--json`, `view`, `switch` and `rename` each return one account from the list.

## Create an account

```sh
ente account create --app photos
```

The CLI asks for your email, consent to the terms, the verification code it emails you, and a password. It prints `Created alice@example.com and signed into Ente Photos.` With `--json`, `create` returns the same result as `login`.

Print and store your recovery key.

```sh
ente account recovery-key
```

With `--json`, the result is `{"recoveryKey": "..."}`.

If creation is interrupted, run the same `account create` command again with the same CLI home and password; it resumes with its saved keys. If the server already has the account, run `ente account login` instead; it completes the login and clears the unfinished creation.

## Log in without prompts

Write the credentials as JSON. All fields are strings:

```json
{
    "email": "alice@example.com",
    "password": "correct horse battery staple",
    "otp": "123456",
    "totp": "654321"
}
```

If the server asks for an email code, request it first.

```sh
ente account request-otp --email alice@example.com --app photos --purpose login
```

::: code-group

```text [Output]
Verification code sent to alice@example.com.
```

```json [--json]
{
    "email": "alice@example.com",
    "host": "https://api.ente.com",
    "app": "photos",
    "purpose": "login"
}
```

:::

Put the code from the email in `otp`. Omit `otp` if you didn't need an email code and `totp` if you don't use an authenticator. Then log in.

```sh
ente account login --account personal --app photos --input credentials.json --no-input
```

`--input -` reads the JSON from stdin. Creation works the same way with `--accept-terms`, an `otp` from `ente account request-otp --email alice@example.com`, and no `totp`.

## Protect login with an authenticator

```sh
ente account totp enable
```

The CLI prints a secret to add to your authenticator app, asks for a code from it, and prints `Authenticator protection is enabled.` Without prompts, run `ente account totp setup` to get the secret, then `ente account totp enable --input -` with `{"secret": "...", "totp": "..."}`. `ente account totp status` shows the current setting. This protects your account login and is separate from the codes stored in Auth.

`ente account totp disable` turns it off after confirmation (`--yes` skips the prompt).

With `--json`, `setup` returns `{"secret": "..."}`. `enable` returns `{"totpEnabled": true}`, `disable` returns `{"totpEnabled": false}` and `status` returns the current setting.

## Require an email code at login

```sh
ente account email-mfa enable
```

The CLI prints `Email verification is enabled.` Every later login asks for a code sent to your email. `ente account email-mfa status` shows the setting, and `ente account email-mfa disable` turns it off after confirmation (`--yes` skips the prompt). Disabling needs password login (SRP). For older accounts that lack it, logging in with your password sets it up, and `disable` asks for your password to set it up first (`ENTE_CLI_PASSWORD` supplies it and is required with `--no-input`).

With `--json`, `enable` returns `{"emailMfaEnabled": true}`, `disable` returns `{"emailMfaEnabled": false}` and `status` returns the current setting.

## Change your email

```sh
ente account change-email --email new@example.com
```

::: code-group

```text [Output]
Email changed to new@example.com.
```

```json [--json]
{
    "account": {
        "id": "1580559962386438",
        "name": "alice@example.com",
        "email": "new@example.com",
        "host": "https://api.ente.com",
        "apps": ["photos"],
        "selected": true
    }
}
```

:::

The CLI emails a code to the new address, asks for it, and updates the email saved on this computer; the local account name stays the same. Without prompts, run `ente account request-otp --email new@example.com --app photos --purpose change` first, then `ente account change-email --email new@example.com --input -` with `{"otp": "123456"}`.

## Share your plan with a family

```sh
ente account family create
ente account family member add bob@example.com
```

On a paid plan, this starts a family and emails Bob an invite. Up to five other accounts can join and share the storage. Once Bob joins, you can set his storage limit.

```sh
ente account family member set-limit bob@example.com --storage 100GB
```

::: code-group

```text [Output]
Storage  200 GB
Used     53 GB
Expires  2027-08-10T07:35:44.746699Z

EMAIL              STATUS  USED   LIMIT   ID
alice@example.com  admin   50 GB  none    00000000-0000-4000-8000-00000000000a
bob@example.com    member  3 GB   100 GB  00000000-0000-4000-8000-00000000000b
```

```json [--json]
{
    "storageLimit": 214748364800,
    "usedStorage": 56908316672,
    "remainingStorage": 157840048128,
    "expiresAt": "2027-08-10T07:35:44.746699Z",
    "members": [
        {
            "id": "00000000-0000-4000-8000-00000000000a",
            "email": "alice@example.com",
            "status": "admin",
            "admin": true,
            "usedStorage": 53687091200,
            "storageLimit": null
        },
        {
            "id": "00000000-0000-4000-8000-00000000000b",
            "email": "bob@example.com",
            "status": "member",
            "admin": false,
            "usedStorage": 3221225472,
            "storageLimit": 107374182400
        }
    ]
}
```

:::

Run `ente account family view` at any time to check how much storage each of you uses, including Locker.

To remove the cap, replace `--storage 100GB` with `--no-limit`. `ente account family member remove bob@example.com` removes Bob or cancels his invite. A member can leave with `ente account family leave`. Both removal and leaving ask for confirmation unless given `--yes`.

With `--json`, `family view` returns `null` outside a family. `family create` and the `family member` commands return the updated family. A member's `status` is `admin`, `member` or `invited`, and their `storageLimit` is `null` without a cap. `family leave` returns `{"left": true}`.

## Check Locker usage

```sh
ente account login --app locker
ente locker usage
```

On a family plan, Locker shows your own usage followed by the shared totals and limits.

::: code-group

```text [Output]
Your files      25
Your storage    1 GB
Family files    120 / 1000
Family storage  2.5 GB / 10 GB
```

```json [--json]
{
    "isPaid": true,
    "isFamily": true,
    "userFileCount": 25,
    "userStorage": 1073741824,
    "usedFileCount": 120,
    "fileLimit": 1000,
    "remainingFileCount": 880,
    "usedStorage": 2684354560,
    "storageLimit": 10737418240,
    "remainingStorage": 8053063680
}
```

:::

`userFileCount` and `userStorage` are yours. `usedFileCount` and `usedStorage` cover everyone on the plan. Storage values in JSON are in bytes.

## Manage referrals

```sh
ente account referral view
```

::: code-group

```text [Output]
Code            EXAMPLE
Referrals       enabled
Can claim code  no
Used your code  4
Eligible        2
Changes left    1
Claimed by you  1
Earned          15 GB (16106127360 bytes)
Usable          5 GB (5368709120 bytes)
```

```json [--json]
{
    "code": "EXAMPLE",
    "isEnabled": true,
    "enableApplyCode": false,
    "refCount": 4,
    "refUpgradeCount": 2,
    "hasAppliedCode": true,
    "remainingCodeChangeAttempts": 1,
    "earnedStorage": 16106127360,
    "usableStorage": 5368709120
}
```

:::

`earnedStorage` is your total referral bonus in bytes. When the server reports a cap, `usableStorage` is how much counts toward your plan. Only the code owner sees `remainingCodeChangeAttempts`, and only when the server reports a count, including zero.

Use `ente account referral change CODE` to set your code or `ente account referral claim CODE` to apply someone else’s. Code changes are limited and a claim cannot be undone, so both ask for confirmation unless given `--yes`. Only the family admin can change a shared code. With `--json`, `change` returns `{"code": "EXAMPLE"}` and `claim` returns `{"claimed": true}`.

## Show your verification ID

```sh
ente account verification-id
```

Prints your 24-word verification ID. These are the same words an up-to-date Photos or Locker app shows in its **Verify** sheet. Compare them with the words the other person sees for your account. If the IDs differ, update Ente on both devices and compare again. With `--json`, the result is `{"verificationId": "..."}`.

## Get a token

```sh
ente account token --app photos
```

Prints the saved API token for that app login. It is a secret. With `--json` the result is `{"token": "..."}`.

## Review logins

```sh
ente account session list --app photos
```

::: code-group

```text [Output]
CURRENT  DEVICE          IP           LAST USED                    CREATED                      ID
*        Other, Other    203.0.113.7  2026-10-22T09:30:00.000000Z  2026-10-20T09:00:00.000000Z  th:newer
         Firefox, Linux  203.0.113.8  2026-10-21T18:00:00.000000Z  2026-10-18T09:00:00.000000Z  th:older
```

```json [--json]
[
    {
        "id": "th:newer",
        "current": true,
        "device": "Other, Other",
        "userAgent": "ente-cli",
        "ip": "203.0.113.7",
        "createdAt": "2026-10-20T09:00:00.000000Z",
        "lastUsedAt": "2026-10-22T09:30:00.000000Z"
    },
    {
        "id": "th:older",
        "current": false,
        "device": "Firefox, Linux",
        "userAgent": "Mozilla/5.0 (X11; Linux x86_64) Firefox/131.0",
        "ip": "203.0.113.8",
        "createdAt": "2026-10-18T09:00:00.000000Z",
        "lastUsedAt": "2026-10-21T18:00:00.000000Z"
    }
]
```

:::

`*` marks the CLI's own session. Lists show 100 sessions. Use `--all` or `--limit N` to see more.

To log out another device, use its session ID and confirm when prompted. `--yes` skips the prompt. To end the CLI's own session, use `ente account logout`.

```sh
ente account session revoke th:older --app photos
```

::: code-group

```text [Output]
Logged out Firefox, Linux (203.0.113.8), last used 2026-10-21T18:00:00.000000Z.
```

```json [--json]
{
    "app": "photos",
    "session": {
        "id": "th:older",
        "current": false,
        "device": "Firefox, Linux",
        "userAgent": "Mozilla/5.0 (X11; Linux x86_64) Firefox/131.0",
        "ip": "203.0.113.8",
        "createdAt": "2026-10-18T09:00:00.000000Z",
        "lastUsedAt": "2026-10-21T18:00:00.000000Z"
    }
}
```

:::

## Log out

```sh
ente account logout --app auth
```

::: code-group

```text [Output]
Logged out of Ente Auth for "alice@example.com".
```

```json [--json]
{
    "account": {
        "id": "1580559962386438",
        "name": "alice@example.com",
        "email": "alice@example.com",
        "host": "https://api.ente.com",
        "apps": ["photos"],
        "selected": true
    },
    "app": "auth",
    "remoteLogout": true
}
```

:::

Without `--app`, the CLI logs out of every app and removes the account and its local data. For example, it prints `Logged out of Ente Photos and Ente Auth. Removed account "alice@example.com" from this device.`

In that case, the JSON result has `"apps": ["photos", "auth"]` in place of `"app": "auth"`. The removed account has `"apps": []` and `"selected": false`.

`ente account logout --local` forgets the account on this computer without contacting the server and sets `remoteLogout` to `false`. It cannot be combined with `--app`.

## CLI home

The CLI home is the directory where the CLI keeps its data: an encrypted vault with your accounts and keys, a database per account with synced metadata, and assets (like location datasets or ML models).

| System  | CLI home                                                               |
| ------- | ---------------------------------------------------------------------- |
| macOS   | `~/Library/Application Support/ente-cli`                               |
| Linux   | `$XDG_DATA_HOME/ente-cli`, which defaults to `~/.local/share/ente-cli` |
| Windows | `%LOCALAPPDATA%\ente-cli`                                              |

Set `ENTE_CLI_HOME` to use another directory. The key that unlocks the vault is stored in your operating system's credential store under the service name `io.ente.cli`, keyed by the path of the CLI home. A CLI home that has been moved cannot find its key; move it back, or supply the original key through `ENTE_CLI_VAULT_KEY`.

## Set up a headless machine

A server or container has no credential store. Generate a key once, keep it in a file outside the CLI home that only the job can read, and supply it on every run:

```sh
umask 077
mkdir -p "$HOME/.config/ente-cli"
(set -C; ente vault key generate > "$HOME/.config/ente-cli/vault-key")
export ENTE_CLI_HOME="$HOME/.local/share/ente-cli-jobs"
export ENTE_CLI_VAULT_KEY="$(cat "$HOME/.config/ente-cli/vault-key")"
ente account login --account personal --app photos --input credentials.json --no-input
```

`set -C` makes the shell refuse to overwrite an existing key file; a replaced key cannot open the vault it was not used to create. Use the same CLI home and key for every later run. Learn more in [Automation](./automation.md).
