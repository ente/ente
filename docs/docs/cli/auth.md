# Auth

Make an encrypted backup of your codes:

```sh
ente account login --app auth
ente auth export "$HOME/Backups/Auth"
```

> Login uses the selected account. Add `--account NAME` to choose another saved account or add one under a new name.

The CLI asks for an export password and its confirmation, refreshes your codes from the server, and prints:

::: code-group

```text [Output]
Exported 12 codes to /home/alice/Backups/Auth/ente-auth-2026-10-22.json.
```

```json [--json]
{
    "output": "/home/alice/Backups/Auth/ente-auth-2026-10-22.json",
    "codes": 12,
    "failures": { "total": 0 }
}
```

:::

The file name carries the date. A second backup on the same day becomes `ente-auth-2026-10-22-2.json`, then `-3`; the CLI never overwrites a backup. The export password is separate from your account password, and nobody can recover it for you.

## Verify the backup

Import it into the Ente Auth app on another device: open `Settings > Data > Import codes`, choose **Ente encrypted export**, select the file, and enter the export password. Check that the number of codes matches.

## Decrypt a backup

```sh
ente auth decrypt "$HOME/Backups/Auth/ente-auth-2026-10-22.json" --output codes.txt
```

The CLI writes one `otpauth://` link per line to the file and prints `Decrypted to codes.txt.` With `--json`, the result is `{"output": "codes.txt"}`.

Omit `--output` or use `--output -` to write the links directly to stdout, even with `--json`. No account or network is needed.

## Show a current code

```sh
ente auth code view github
```

::: code-group

```text [Output]
GitHub (alice@example.com)
012345
Valid until 2026-10-22T10:30:30Z
```

```json [--json]
{
    "id": "6f1c2a9e-0b7d-4a55-9c3e-2d8f4b6a1c70",
    "name": "GitHub (alice@example.com)",
    "issuer": "GitHub",
    "accountName": "alice@example.com",
    "type": "totp",
    "websites": ["github.com"],
    "otp": "012345",
    "validUntil": "2026-10-22T10:30:30Z"
}
```

:::

The selector is a code ID, the displayed name, or words matched against the issuer and account name, ignoring case. When several codes match, the CLI lists them and you pick an ID. `ente auth code list --search github` finds codes without showing their values. Codes depend on your computer's clock, so keep its date and time correct.

In JSON, `otp` is a string so it keeps leading zeroes. `validUntil` is in UTC.

## Find codes for a website

```sh
ente auth code list --website login.example.com
```

::: code-group

```text [Output]
ID                                    NAME                      TYPE
ce475c68-8189-45ac-9f38-df9829cfddca  Work (alice@example.com)  totp
```

```json [--json]
[
    {
        "id": "ce475c68-8189-45ac-9f38-df9829cfddca",
        "name": "Work (alice@example.com)",
        "issuer": "Work",
        "accountName": "alice@example.com",
        "type": "totp",
        "websites": ["example.com"]
    }
]
```

:::

This lists codes with `login.example.com` or `example.com` saved under **Edit → AutoFill suggestions** in Ente Auth. On shared domains, use the full site, such as `alice.github.io`. You can also pass a URL or combine `--website` with `--search`.

In JSON, `type` is `totp`, `hotp` or `steam`. Both `list` and `view` omit `websites` when none are saved.

## Work offline

Add `--offline` to `code list`, `code view` or `export` to use the codes synced by the last online run.

## Export plaintext or stream to stdout

```sh
ente auth export "$HOME/Backups/Auth" --plaintext
ente auth export --output - > backup.json
```

`--plaintext` writes unencrypted `otpauth://` links to a dated `.txt` file. `--output PATH` writes to that exact file and refuses to overwrite it; `--output -` writes the backup to stdout with no summary, even with `--json`.

## Use from a script

Set `ENTE_CLI_PASSWORD` to the export password for encrypted backups with `--no-input`. A `--plaintext` export needs no password. If a code cannot be read, the CLI writes no backup and exits with status 1. In the JSON summary, `output` is `null` and `failures.total` counts the unreadable codes. Learn more in [Automation](./automation.md#back-up-auth-codes).

## Limits

- TOTP and Steam codes are shown. HOTP codes are listed and backed up but not shown.
- Codes in Trash are not listed or shown, but backups include them. Restore them in the Ente Auth app to use them.
- The CLI does not add, edit or import codes; use the Ente Auth app.
