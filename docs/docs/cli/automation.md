# Automation

Schedule a nightly export. Set up the CLI home and vault key first, as described in [Set up a headless machine](./accounts.md#set-up-a-headless-machine), and log in once with `--input`.

**With cron:** save this as `$HOME/.config/ente-cli/export.sh` and make it executable.

```sh
#!/bin/sh
export ENTE_CLI_HOME="$HOME/.local/share/ente-cli-jobs"
export ENTE_CLI_VAULT_KEY="$(cat "$HOME/.config/ente-cli/vault-key")"
exec "$HOME/.local/opt/ente-cli/bin/ente" photos export "$HOME/Pictures/Ente" --account personal --no-input --json \
    > "$HOME/.config/ente-cli/last-export.json" 2>> "$HOME/.config/ente-cli/export.log"
```

Then add a line with `crontab -e`:

```
30 2 * * * "$HOME/.config/ente-cli/export.sh"
```

**With Windows Task Scheduler:** prepare the job's CLI home and key once, in PowerShell:

```powershell
New-Item -ItemType Directory -Force $env:LOCALAPPDATA\ente-cli | Out-Null
ente vault key generate | Out-File $env:LOCALAPPDATA\ente-cli\vault-key -Encoding ascii -NoClobber
$env:ENTE_CLI_HOME = "$env:LOCALAPPDATA\ente-cli\home"
$env:ENTE_CLI_VAULT_KEY = (Get-Content $env:LOCALAPPDATA\ente-cli\vault-key -Raw).Trim()
ente account login --account personal --app photos --input credentials.json --no-input
```

Then save this as `%LOCALAPPDATA%\ente-cli\export.ps1`:

```powershell
$env:ENTE_CLI_HOME = "$env:LOCALAPPDATA\ente-cli\home"
$env:ENTE_CLI_VAULT_KEY = (Get-Content $env:LOCALAPPDATA\ente-cli\vault-key -Raw).Trim()
& "$env:LOCALAPPDATA\Programs\EnteCLI\ente.exe" photos export D:\Pictures\Ente --account personal --no-input --json `
    2>> $env:LOCALAPPDATA\ente-cli\export.log | Out-File -Encoding utf8 $env:LOCALAPPDATA\ente-cli\last-export.json
exit $LASTEXITCODE
```

Register it to run daily at 02:30:

```powershell
$action = New-ScheduledTaskAction -Execute "powershell.exe" -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$env:LOCALAPPDATA\ente-cli\export.ps1`""
$trigger = New-ScheduledTaskTrigger -Daily -At 02:30
Register-ScheduledTask -TaskName "Ente export" -Action $action -Trigger $trigger
```

Each run exits with status 0 when the export is complete, writes the summary to `last-export.json`, and appends progress and errors to `export.log`.

## Read results safely

- Exit status 0 means success, 1 means failure or incomplete work, and 2 means the command line was wrong.
- stdout carries the result. stderr carries progress, prompts and errors.
- Plain output is for people to read and its tables can change between releases, so read `--json` in a script.
- `--json` formats results, not errors. An error is still a line on stderr starting with `Error:`.
- A failed command can have written part of its result to stdout. Check the exit status before parsing.
- List commands return an array, even for one result, and `[]` for none. Most lists stop at 100 results even with `--json`. Use `--all` to lift that limit.
- IDs are strings. Storage and file sizes are in bytes. Timestamps are RFC 3339 strings in UTC, except for a photo's [`dateTime`](./photos.md#filter-and-sort-files).

The CLI prints JSON on one line. The **--json** tabs in [Accounts and Locker](./accounts.md), [Photos](./photos.md), [Auth](./auth.md) and [Administration](./admin.md) show it indented for readability.

Capture the result first. In a shell, use `&&` to pass it to `jq` only if the command succeeded. For example, read the IDs of all the videos in an album.

```sh
files=$(ente photos file list --album Holidays --type video --all --json --no-input) &&
    printf '%s\n' "$files" | jq -r '.[].id'
```

## Export summary

To find out how many album copies this run exported, read `changes.exported` from the summary.

```sh
result=$(ente photos export "$HOME/Pictures/Ente" --account personal --no-input --json) &&
    printf '%s\n' "$result" | jq '.changes.exported'
```

In the [Photos export summary](./photos.md), `files` counts distinct photos and videos. `copies` counts album copies. Both are `null` when the full size of the export could not be determined.

`failures.conflicts` counts paths the CLI left alone because of local edits or files already in the way. If `copies.pending` or `failures.total` is above zero, `complete` is `false` and the exit status is 1.

## Commands that write raw bytes

These write their payload to stdout unchanged, even with `--json`:

- `ente auth export --output -`
- `ente auth decrypt FILE` without `--output` or with `--output -`
- `ente photos api`, `ente auth api`, `ente locker api`
- `ente completion SHELL`

[`ente photos ml export`](./photos.md#export-machine-learning-data) always writes JSON Lines, one object per file.

## Back up Auth codes

```sh
#!/bin/sh
export ENTE_CLI_HOME="$HOME/.local/share/ente-cli-jobs"
export ENTE_CLI_VAULT_KEY="$(cat "$HOME/.config/ente-cli/vault-key")"
export ENTE_CLI_PASSWORD="$(cat "$HOME/.config/ente-cli/auth-backup-password")"
exec "$HOME/.local/opt/ente-cli/bin/ente" auth export "$HOME/Backups/Auth" --account personal --no-input --json
```

`ENTE_CLI_PASSWORD` supplies the password for an encrypted backup and is required with `--no-input`; a `--plaintext` export needs none. The [Auth export summary](./auth.md) gives the path to the backup. To test it, run `ente auth decrypt FILE --output -` with the same variable set.

## Make an API request

```sh
ente photos api /collections/v2 --query sinceTime=0
ente auth api /authenticator/key
```

The CLI adds your token and sends the request to the account's server. The response body is written unchanged; a response status outside 2xx exits with status 1 after the body. `--body PATH` and `--headers PATH` read a request body or a JSON object of headers from a file, or from stdin with `-`.

## Handle a failed job

- Run the export again. It resumes and reuses what is already on disk.
- Read `export.log` for lines containing `conflict:` (a local edit or an occupied path, see [Photos](./photos.md#keep-an-export-updated)) and lines starting with `album:ID:` or `file:ALBUM:FILE:` (an item that could not be refreshed or downloaded).
- `HTTP 401` means the login is no longer valid. Log in again with `--input`.
- `cannot unlock CLI vault` or `no saved vault key` means the job runs with a different key or CLI home than the login did.

## For agents

Run `ente help --all` once to learn every command and flag, then call commands with `--json --no-input` and read stdout only after checking the exit status. Supply credentials through `--input PATH` rather than on the command line, and use `--offline` for repeated reads of data that was synced moments ago. The CLI never asks a question when `--no-input` is set; it fails with a message on stderr instead.

Use `ente feedback` to share bugs, friction and ideas for improving the CLI, including problems you worked around. Ask the user before sending. Describe what you tried and what would have helped. Leave out credentials and personal data.
