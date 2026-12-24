# Changelog

## v0.4.10 - Dec 2026

- Renamed the JSON fields for storage and file counts in `photos usage`, `account family view`, `account referral view` and `admin user view`.

## v0.4.9 - Dec 2026

- Filter `auth code list` by AutoFill website with `--website`. The JSON output of `auth code list` and `auth code view` now includes saved websites.
- See your Locker file and storage limits, personal usage and family totals with `locker usage`.
- Filter `photos file list` by date with `--year`, `--month` and `--day`.
- See a photo's resolution in megapixels with `photos file view`.
- See today's photos memories with `photos memories list`
- `photos person` is now `photos people`, and `photos duplicate` is now `photos duplicates`.
- `photos similar list --json` now includes each file's `dateTime`
- Check referral status, view bonus storage, and change or claim codes with `account referral`.

## v0.4.8 - Dec 2026

- `auth code` reads codes with an unknown algorithm, or a `digits` or `period` that is not a number, the way the Auth app does: SHA-1, 6 digits and 30 seconds.
- Fixed `auth code view` for saved TOTP accounts with a single-character Base32 secret.
- Fixed a crash when logging in on older x86-64 Linux machines, including some NAS devices.
- Export the faces, people and, optionally, embeddings the Ente apps found in your photos with `photos ml export`, as JSON Lines for you or your agents to work with.
- Review pending album uploads with `photos album pending list`, `approve` and `reject`.
- Summarize a year of your photos with `photos rewind`, which reports the statistics and photo picks behind Ente Rewind for you or your agents to build a recap from.
- Find groups of photos that look alike with `photos similar list`, as Similar images in the Ente Photos app does.
- Added `account verification-id` to print your account's verification words.

## v0.4.7 - Dec 2026

- Fixed `photos export --adopt` leaving some old `.meta` sidecars behind in large albums on network drives.
- `account email-mfa status` no longer returns `canDisableEmailMfa` in JSON, since `email-mfa disable` now works for every account.
- Fixed Photos exports rewriting unchanged metadata files when a network drive reports a different modification time.
- `account family member set-storage MEMBER SIZE` is now `account family member set-limit MEMBER --storage SIZE`.
- A family member's `status` in the JSON of `photos usage` and `account family view` is now `admin`, `member` or `invited`, as in the table, instead of `SELF`, `ACCEPTED` or `INVITED`.
- `admin user list --since` and `admin user update-subscription --expires` now read a date without a time zone in your computer's time zone, not UTC.
- Fixed `photos file list` treating photo dates as UTC: it now filters, sorts and shows photos by the date and time on their own clock, as the Ente apps do.
- Browse your files by Discover category, such as screenshots or receipts, with `photos discover list`, and filter `photos file list` by `--discover`.
- List the people in your photos with `photos person list`, and filter `photos file list` by `--person`.
- `account session list` now takes `--limit` and `--all`, like other lists, and shows the first 100 sessions by default.
- Every size option now accepts KB, MB, GB and TB: `--min-size` and `--max-size` gain TB, and storage limits gain KB.
- `photos file list --sort created` is now `--sort date`.
- `account login` and `account email-mfa disable` now set up password login (SRP) for older accounts that lack it, so email verification can be turned off from the CLI.
- `photos usage --json` now includes each family member's `id`, as `account family view` does.

## v0.4.6 - Nov 2026

- Added `account totp disable`, `account email-mfa` and `account change-email`, and `--purpose change` for `account request-otp`.
- Added `account session list` and `account session revoke` to review and log out an app's logins on other devices.
- Added `account family` to view, create and leave a family plan, and to invite, remove and limit its members.
- Fixed distance filtering with `photos file list --near` and `--radius` at high latitudes.

## v0.4.5 - Nov 2026

- Filter `photos file list` by distance from a point with `--near LAT,LON --radius KM`, using the location tag check shared with the Ente apps.

## v0.4.4 - Nov 2026

- Fixed Photos exports and adoption failing when macOS adds hidden metadata files to the destination (@Yovach).

## v0.4.3 - Nov 2026

- Photos export adoption now keeps its temporary database in the CLI home, respecting `ENTE_CLI_HOME`.
- List exact duplicate photos with `photos duplicate list`, preview cleanup, and select groups to move extra copies to trash with the same rules as the Ente Photos web app.
- Added `ente feedback` to send feedback from the CLI.
- Filter `photos file list` by type, creation date, name or caption words, size, and missing location, and sort it by creation time or size. Files now show their size.
- Show Photos storage usage, plan status and file count with `photos usage`.
- List the cities and countries where your photos were taken with `photos place list`, and filter `photos file list` by `--place` and `--country`.

## v0.4.2 - Oct 2026

- The macOS and Windows downloads are now signed, and macOS downloads are notarized.
- macOS archive names now use `macos` instead of `darwin`.
- Fixed CLI authenticator (TOTP) setup to support recovery in web and mobile apps.

## v0.4.1 - Oct 2026

- Fixed saved logins becoming unreadable when using KeePassXC for system secret storage on Linux.

## v0.4.0 - Oct 2026

- Export your Photos library to a folder and keep it up to date. Take over an export made by the previous CLI or the desktop app with `--adopt`.
- Back up your Auth codes to an encrypted file, decrypt a backup, and show a current code.
- Share text through one-time encrypted Paste links.
- Manage users on a self-hosted server: list, change free subscriptions, reset login factors, test email.
- Use it from scripts and agents: `--json`, `--no-input`, shell completions, and a vault key for headless machines.
