# Photos

Export your library to a directory:

```sh
ente photos export "$HOME/Pictures/Ente"
```

Progress goes to stderr while originals download. The last line is the summary on stdout. Add `--json` to get the summary as JSON.

::: code-group

```text [Output]
Refreshing album metadata.
Refreshing selected albums and Favorites.
Maintaining 1200 selected copies.
Completed 480/1200 selected copies.
/home/alice/Pictures/Ente: 1200/1200 album copies complete, 1200 exported, 0 moved to Trash, 0 failures (0 conflicts).
```

```json [--json]
{
    "output": "/home/alice/Pictures/Ente",
    "complete": true,
    "files": 1180,
    "copies": { "expected": 1200, "completed": 1200, "pending": 0 },
    "changes": {
        "exported": 1200,
        "metadataUpdated": 0,
        "renamed": 0,
        "movedToTrash": 0
    },
    "failures": { "total": 0, "conflicts": 0 }
}
```

:::

An album copy is a photo placed in an album; a photo in two albums is two copies, and the summary counts copies. The command exits with status 0 when every copy is complete and 1 otherwise. Press Ctrl-C to stop; the next run continues where it left off. Learn more about the [export summary](./automation.md#export-summary).

## Choose albums

```sh
ente photos export "$HOME/Pictures/Ente" --album Holidays --album Family
ente photos export "$HOME/Pictures/Ente" --exclude-album Screenshots --exclude-shared --exclude-hidden
```

An album selector is an album ID or its exact, case-sensitive name; find both with `ente photos album list`. `--exclude-shared` leaves out albums owned by other accounts, and `--exclude-hidden` leaves out hidden albums; files hidden individually inside an exported album are still exported. Filters apply to the run you pass them to; files already exported from an album you now exclude stay where they are.

## Export layout

```
Ente/
├── export.json
├── Holidays/
│   ├── metadata.json
│   ├── IMG_0001.jpg
│   ├── IMG_0002.heic
│   ├── IMG_0002.mov
│   └── metadata/
│       ├── IMG_0001.jpg.json
│       ├── IMG_0002.heic.json
│       └── IMG_0002.mov.json
└── Trash/
    └── 2019 trip/
```

- `export.json` records which account the export belongs to in `userID`.
- `<Album>/metadata.json` is the album record: `title` and an `ente` object with `albumID`, `ownerID` and `type`. When `ownerID` equals the `userID` in `export.json`, you own the album.
- `<Album>/<file>` is the original. A Live Photo is exported as separate image and video files with the same name and different extensions.
- `<Album>/metadata/<file>.json` holds the metadata for one file: `title`, `photoTakenTime`, `geoData`, `description`, `favorited`, and an `ente` object with `fileID` and `type`.
- `Trash/` holds albums and files that were removed from your library or from an album since the last run.

Characters that are not portable across filesystems are replaced with `_` in names; a name that is already taken gets a numeric suffix such as `-1`.

## Keep an export updated

Run the same command again. Unchanged files are reused, new files are exported, renamed albums are renamed on disk, and removed items move to `Trash/`. The CLI leaves matching album and photo metadata files in place. When the CLI detects edits to a generated metadata file, it restores the library version.

Edits you make to an exported original are protected: the CLI leaves the file alone, reports `conflict: at /home/alice/Pictures/Ente/Holidays/IMG_0001.jpg: locally changed media`, and counts it under `failures (conflicts)`. A file of your own that occupies a path the export needs is reported the same way and left alone. To take the library version again, move the edited file elsewhere and rerun; a missing original is downloaded again.

## Save space with hard links

```sh
ente photos export "$HOME/Pictures/Ente" --hardlinks
```

A photo that is in several albums is stored once and linked from each exported album folder; the copy it links to can also be in `Trash/` or in an album you no longer export. Linked files share contents, timestamps and permissions: editing one changes every copy. Later runs without the flag keep the links. The destination filesystem must support hard links.

## Reconnect or adopt an export

To adopt (`--adopt`) an export means to take over one made by the previous CLI or the Ente Photos desktop app, or to reconnect an export this CLI made after you moved it or lost the CLI home. Without the flag, the CLI refuses:

```
Error: cannot open Photos export /home/alice/Pictures/Ente: This folder contains an export from the old CLI or Ente Desktop. Use --adopt if you want to take it over.
```

1. Stop the previous CLI job or the desktop app's export.
2. Log in with the account that made the export.
3. Run `ente photos export "$HOME/Pictures/Ente" --adopt`, with the same album filters as before or none. The CLI checks the existing files before taking over.

The flag cannot adopt an arbitrary folder of photos; the folder must contain an export it recognises. Learn more in [Migration](./migration.md#take-over-a-photos-export).

## Find and download a file

```sh
ente photos album list
```

::: code-group

```text [Output]
ID   NAME      TYPE   VISIBILITY  OWNER             UPDATED
501  Holidays  album  visible     1580559962386438  2025-06-18T08:15:00.000000Z
```

```json [--json]
[
    {
        "id": "501",
        "name": "Holidays",
        "type": "album",
        "visibility": "visible",
        "ownerId": "1580559962386438",
        "updatedAt": "2025-06-18T08:15:00.000000Z"
    }
]
```

:::

Use an album's ID or exact name to list its files. `ente photos album view Holidays` shows just that album. In JSON, `type` is `album`, `folder`, `favorites`, `uncategorized`, `defaultHidden` or `quicklink`. Visibility can be `visible`, `archived` or `hidden`.

```sh
ente photos file list --album Holidays
```

::: code-group

```text [Output]
ID    NAME          TYPE   DATE                 SIZE     ALBUMS
1042  IMG_0001.jpg  image  2025-06-14T10:30:00  3145796  501
```

```json [--json]
[
    {
        "id": "1042",
        "name": "IMG_0001.jpg",
        "type": "image",
        "ownerId": "1580559962386438",
        "albumIds": ["501"],
        "createdAt": "2025-06-14T09:30:00.000000Z",
        "modifiedAt": "2025-06-14T09:30:00.000000Z",
        "updatedAt": "2025-06-18T08:15:00.000000Z",
        "location": { "latitude": 38.71, "longitude": -9.14 },
        "caption": "Lisbon",
        "hash": null,
        "dateTime": "2025-06-14T10:30:00",
        "offsetTime": "+01:00",
        "durationSeconds": null,
        "width": 4032,
        "height": 3024,
        "sizeBytes": 3145796,
        "visibility": "visible"
    }
]
```

:::

Lists show 100 results and then print `Showing first 100 results; use --limit N or --all to see more.` on the terminal. With `--json`, `album view` and `file view` each return one object from the corresponding list.

Use `ente photos file view IMG_0001.jpg` to check the photo's date, location, file size and resolution in megapixels without downloading the original. In JSON, `width` and `height` are in pixels. `modifiedAt` and the metadata from `location` through `visibility` in the example can be `null`.

To download the original, pass its ID or exact name. When several files share a name, the CLI lists the candidates so you can pick an ID.

```sh
ente photos file download 1042 --output ./IMG_0001.jpg
```

::: code-group

```text [Output]
Downloaded "IMG_0001.jpg" to ./IMG_0001.jpg.
```

```json [--json]
{ "id": "1042", "output": "./IMG_0001.jpg", "bytes": 3145779 }
```

:::

A Live Photo original downloads as a ZIP archive. To save only the thumbnail, add `--thumbnail`.

```sh
ente photos file download 1042 --thumbnail --output ./IMG_0001.thumb.jpg
```

Download requires network access and refuses to overwrite an existing file.

## Filter and sort files

A photo's `dateTime` is the local date and time where it was taken, without a time zone. When available, `offsetTime` gives the UTC offset separately.

For example, a photo taken in Tokyo at 05:30 on June 1 has a `dateTime` of `2024-06-01T05:30:00`. Its `createdAt` is `2024-05-31T20:30:00.000000Z`. Even on a computer set to UTC, `--since 2024-06-01` includes this photo.

The `DATE` column, date filters and `--sort date` use `dateTime` when available. Otherwise they use `createdAt` in your computer's time zone.

```sh
ente photos file list --type video --since 2024-01-01 --before 2025-01-01
ente photos file list --year 2024 --month 3 --search beach
ente photos file list --month 2 --day 29
ente photos file list --search "beach sunset" --no-location
ente photos file list --sort size --limit 20
ente photos file list --type video --min-size 500MB
```

- `--type` takes `image`, `video` or `livephoto`; repeat it to include several types.
- `--since` and `--before` take a date such as `2024-06-01`, a date and time such as `2024-06-01T10:00`, or an RFC 3339 timestamp with a timezone, which is read in your computer's time zone. `--since` includes the given day or time and `--before` excludes it.
- Use any combination of `--year`, `--month` (1 to 12) and `--day` (1 to 31) to filter by the file's date. For example, `--day 15` matches the 15th of every month.
- `--search` finds files where every word occurs in either the name or the caption, ignoring case.
- `--no-location` keeps files without a location.
- `--min-size` and `--max-size` keep files whose `sizeBytes` is at least or at most the given size. Both accept KB, MB, GB or TB in powers of 1024, such as `500KB`, `100MB` or `1.5GB`. `sizeBytes` is the size of the stored encrypted file, slightly larger than the original. Files with an unknown size are left out.

A file must match every filter you pass. `--sort date` lists the newest files first and `--sort size` the largest first; add `--reverse` for the opposite order. Files with an unknown size sort as the smallest, and ties keep ID order. Without `--sort`, files are listed by ID.

## Find and remove duplicates

```sh
ente photos duplicates list
```

::: code-group

```text [Output]
Group 1051: 2 copies, 3145796 bytes reclaimable
ACTION  ID    NAME          ALBUMS
keep    1051  IMG_0003.jpg  Holidays (501)
trash   1052  copy.jpg      Travel (502)
```

```json [--json]
[
    {
        "id": "1051",
        "sizeBytes": 3145796,
        "reclaimableBytes": 3145796,
        "retainedId": "1051",
        "files": [
            {
                "id": "1051",
                "name": "IMG_0003.jpg",
                "albums": [{ "id": "501", "name": "Holidays" }]
            },
            {
                "id": "1052",
                "name": "copy.jpg",
                "albums": [{ "id": "502", "name": "Travel" }]
            }
        ]
    }
]
```

:::

`list` shows the groups that would free the most space first. `sizeBytes` is the stored size of one copy. `reclaimableBytes` is the space the extra copies take up. Lists show 100 groups. Use `--all` or `--limit N` to see more.

Run `ente photos duplicates remove` to select groups with space and continue with enter. The CLI shows the plan and asks for confirmation. To preview several groups, pass their IDs and `--dry-run`.

```sh
ente photos duplicates remove 1051 1055 --dry-run
```

::: code-group

```text [Output]
Would move 2 extra copies from 2 duplicate groups to trash.
```

```json [--json]
{
    "dryRun": true,
    "groupIds": ["1051", "1055"],
    "retainedIds": ["1051", "1056"],
    "trashIds": ["1052", "1055"],
    "reclaimableBytes": 5242948
}
```

:::

`trashIds` lists planned removals in a dry run and completed removals otherwise. `reclaimableBytes` covers all selected groups. Previews and progress go to stderr.

```sh
ente photos duplicates remove 1051 --yes --no-input
ente photos duplicates remove --all --dry-run --json
```

Group IDs are the smallest file ID in each group. Removal refreshes metadata first; a group ID that no longer exists stops the command. `--all` selects every current group, including those beyond the 100 that `list` shows by default. `--dry-run` previews without changes. `--yes` approves removal; `--no-input` disables prompts and requires IDs or `--all`, plus `--yes` unless previewing.

Duplicates are matched by stored hashes among files you own in non-hidden albums you own. Files with any hidden album membership are excluded, even if they also belong to a visible album. The CLI keeps a copy with a caption first, then one with an edited name or date. It preserves album memberships before moving extra copies to Ente's trash. Files are not permanently deleted. If interrupted, list duplicates again before retrying.

## Review album invitations

```sh
ente photos album invitation list --all
```

::: code-group

```text [Output]
ALBUM ID  ALBUM    INVITED BY
42        Trip     admin@example.org
43        Weekend  admin@example.org
```

```json [--json]
[
    {
        "albumId": "42",
        "albumName": "Trip",
        "inviterId": "3",
        "inviterEmail": "admin@example.org"
    },
    {
        "albumId": "43",
        "albumName": "Weekend",
        "inviterId": "3",
        "inviterEmail": "admin@example.org"
    }
]
```

:::

During the Photos trial, only internal users receive album invitations. `list` shows up to 100 pending invitations by default. Use `--all` to see every invitation or `--limit N` to set a limit. The person who invited you can be the album owner or an admin.

Pending albums stay out of your library and exports. If the CLI can't read an invitation, `list` shows the others, reports the incomplete list on stderr and exits with an error. The unreadable invitation stays pending.

Use an album ID from the list to approve or reject one invitation. Add `--dry-run` to preview the decision.

```sh
ente photos album invitation approve 42 --dry-run
```

::: code-group

```text [Output]
Would approve the invitation to "Trip" from admin@example.org.
```

```json [--json]
{
    "action": "approve",
    "albumId": "42",
    "autoAcceptFuture": false,
    "dryRun": true,
    "inviterId": "3"
}
```

:::

Approval refreshes your album list. To automatically accept future albums from the same person, add `--auto-accept-future` when approving. Other invitations from that person stay pending.

```sh
ente photos album invitation approve 42 --auto-accept-future
```

To reject an invitation without a confirmation prompt, pass `--yes`. The same person can invite you again.

```sh
ente photos album invitation reject 43 --yes
```

::: code-group

```text [Output]
Sent a rejection for the invitation to "Weekend" from admin@example.org.
```

```json [--json]
{
    "action": "reject",
    "albumId": "43",
    "autoAcceptFuture": false,
    "dryRun": false,
    "inviterId": "3"
}
```

:::

In JSON output, `autoAcceptFuture` shows whether you passed `--auto-accept-future` on this command. Omitting the flag leaves your preference for that person unchanged.

Each command checks the current invitations on the server. If the invitation is no longer pending, the command stops. Both `approve` and `reject` ask for confirmation unless you pass `--yes` or `--dry-run`. With `--no-input`, include one of these flags.

## Review uploads waiting for approval

```sh
ente photos album pending list Holidays
```

::: code-group

```text [Output]
ID    NAME       TYPE   UPLOADED                     SIZE     ALBUMS
1060  guest.jpg  image  2025-06-18T15:00:00.000000Z  3145796  501
```

```json [--json]
[
    {
        "id": "1060",
        "name": "guest.jpg",
        "type": "image",
        "ownerId": "1580559962386438",
        "albumIds": ["501"],
        "createdAt": "2025-06-14T09:30:00.000000Z",
        "modifiedAt": null,
        "updatedAt": "2025-06-18T15:00:00.000000Z",
        "location": null,
        "caption": null,
        "hash": null,
        "dateTime": null,
        "offsetTime": null,
        "durationSeconds": null,
        "width": 4032,
        "height": 3024,
        "sizeBytes": 3145796,
        "visibility": "visible",
        "uploadedAt": "2025-06-18T15:00:00.000000Z"
    }
]
```

:::

When a public link has Require approval on, files that guests add stay out of the album until the owner or an admin reviews them. `list` shows the uploads waiting in an album, newest first. Lists show 100 files; use `--all` or `--limit N` to see more. `uploadedAt` is `null` if the upload time is unknown. `albumIds` contains just the album under review.

Run `ente photos album pending approve Holidays` or `ente photos album pending reject Holidays` to select uploads with space, continue with enter and confirm. To preview a change, pass a file ID and `--dry-run`.

```sh
ente photos album pending approve Holidays 1060 --dry-run
```

::: code-group

```text [Output]
Would approve 1 upload in "Holidays".
```

```json [--json]
{ "dryRun": true, "action": "approve", "albumId": "501", "fileIds": ["1060"] }
```

:::

`action` is `approve` or `reject`. `fileIds` lists the selected uploads.

```sh
ente photos album pending approve Holidays 1060 --yes --no-input
ente photos album pending reject Holidays --all --yes --json
```

The album is an ID or exact name. Each command reads the current uploads from the server first; a file ID that is no longer waiting stops the command. `--all` selects every waiting upload, including those beyond the 100 that `list` shows by default. `--dry-run` previews without changes. `--yes` approves the change; `--no-input` disables prompts and requires IDs or `--all`, plus `--yes` unless previewing.

Approved files join the album for everyone who can see it. Rejected files stay out of the album and move to the album owner's trash. An upload that cannot be decrypted is reported on stderr with its ID and makes `list` exit with an error after printing the rest; approve or reject it by ID. In an album you cannot review, the list is empty. See [Troubleshooting](./troubleshooting.md#pending-uploads-cannot-be-reviewed).

## Find files by place

```sh
ente photos place list
```

::: code-group

```text [Output]
CITY    COUNTRY   FILES
Lisbon  Portugal  2
```

```json [--json]
[
    {
        "name": "Lisbon",
        "country": "Portugal",
        "countryCode": "PT",
        "latitude": 38.72509,
        "longitude": -9.1498,
        "fileCount": 2
    }
]
```

:::

The coordinates in JSON locate the city. Use `--countries` to group by country instead.

```sh
ente photos place list --countries --album Holidays
```

::: code-group

```text [Output]
COUNTRY   CODE  FILES
Portugal  PT    2
```

```json [--json]
[{ "name": "Portugal", "code": "PT", "fileCount": 2 }]
```

:::

```sh
ente photos file list --place lisbon
ente photos file list --country JP --type video
ente photos file list --near 48.8566,2.3522 --radius 10
```

`place list` shows the cities where your files were taken, with the number of files in each, most first. Places come from each file's location; files without one are not counted. Locations that match no city or country in the dataset are omitted from that list, so city and country totals can differ. Country filters use the groups shown by `place list --countries`, which can differ from a city's country. For example, photos in French Guiana count under France.

`--place` keeps files taken in a city whose name contains the given text. When one of the cities `place list` shows for the same `--album` has exactly that name, only cities with that name match, so `--place nice` leaves out Venice. `--country` takes a two-letter code such as `PT`, or a full English country name, which matches only that country, so `--country niger` leaves out Nigeria; other text matches every country whose name contains it. `UK` also works for the United Kingdom, whose code is `GB`, and an unknown two-letter code is an error. Both ignore case and accent marks, and combine with the other filters. Type letters such as ł or ø as `place list` shows them: `--place wrocław` finds Wrocław, but `--place wroclaw` does not.

`--near LAT,LON` with `--radius KM` keeps files taken within that distance of a point, given in decimal degrees. It uses the same check as location tags in the Ente apps, needs no location data, and leaves out files without a location. Both flags are required together.

The first time you use places, the CLI downloads about 7 MB of location data from Ente (`assets.ente.com`) and keeps it in the CLI home, where all your accounts share it. After that, places work with `--offline`. The location data is adapted from [GeoNames](https://www.geonames.org/) and the European Commission Joint Research Centre's [GHS-UCDB R2024A](https://doi.org/10.2905/1a338be6-7eaf-480c-9664-3a8ade88cbcd), both under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/), and from [Natural Earth](https://www.naturalearthdata.com/), which is in the public domain.

## Find files by person

```sh
ente photos people list
```

::: code-group

```text [Output]
ID        NAME          FILES  HIDDEN
cgroup_1  Ada Lovelace  42     no
```

```json [--json]
[{ "id": "cgroup_1", "name": "Ada Lovelace", "hidden": false, "fileCount": 42 }]
```

:::

```sh
ente photos people list --album Holidays
ente photos file list --person "Ada Lovelace"
```

`people list` shows the people saved in Ente Photos with the number of files each one is in, most first. A person's files are the photos and videos assigned to them in the Ente apps, including files in hidden albums. People with none of their files in the selected albums are left out. Hidden and ignored people are listed too, with `HIDDEN` set to `yes`.

`--person` keeps the files of the person with that ID or exact, case-sensitive name; when several people share a name, the CLI lists the candidates and you pick an ID. It combines with the other filters.

People need machine learning to be on for your account; turn it on in the Ente Photos app under `Settings > Machine learning`. The CLI reads the people the Ente apps created and does not recognize faces itself. It checks the setting whenever it refreshes people, and if machine learning is off, it removes the people and machine learning data it synced and stops with an error.

## Find files with Discover

```sh
ente photos discover list
```

::: code-group

```text [Output]
CATEGORY     FILES
Screenshots  28
Receipts     4
```

```json [--json]
[
    { "name": "Screenshots", "fileCount": 28 },
    { "name": "Receipts", "fileCount": 4 }
]
```

:::

```sh
ente photos discover list --album Holidays
ente photos file list --discover screenshots
ente photos file list --discover "qr codes" --since 2025-01-01
```

`discover list` shows the categories from the Discover section of the Ente Photos app that have files, with the number of files in each, most first. The categories are Identity, Screenshots, QR Codes, Receipts, Notes, Memes, Visiting Cards, Babies, Pets, Selfies, Wallpapers, Food, Celebrations, Sunset, Hills and Greenery. As in the app, Identity, Screenshots, QR Codes, Visiting Cards and Wallpapers leave out videos.

`--discover` keeps the files in a category, given by name and ignoring case. It combines with the other filters and keeps the usual order and `--sort`.

Discover uses the machine learning results the Ente apps saved for your files, so a file appears once an Ente app on one of your devices has indexed it. The CLI does not analyze files itself. It covers files you own, including files in hidden albums; files others share with you are not included. Like people, Discover needs machine learning to be on for your account, and if it is off, the CLI removes the people and machine learning data it synced and stops with an error.

Each online run downloads the results for the files the CLI has synced. Without `--album`, the first run covers your whole library and can take a while; with `--album`, results for other albums follow once their files are synced, by the CLI or by a later `file list`. After that, runs download only what changed and what is still missing. If a download fails or a file's results cannot be read, the command still lists what it has and tries that file again next time; when the file is among the selected ones, it also reports that the results are incomplete. Files that no Ente app has indexed yet appear in a later run, once their results exist. The CLI keeps the results encrypted in your account's folder in the CLI home. If they cannot be opened or turn out to be damaged, the next online run deletes them and downloads them again. If the CLI cannot build its search index from them, for example because the disk is full, Discover warns and searches the downloaded results directly.

## Find similar photos

```sh
ente photos similar list
```

::: code-group

```text [Output]
Group 1: 2 photos, similar (distance 0.0125), 6245796 bytes
ID    NAME          DATE                 SIZE     FAVORITE
1042  IMG_0001.jpg  2025-06-14T10:30:00  3145796  yes
1043  IMG_0002.jpg  2025-06-14T10:30:02  3100000  no
```

```json [--json]
[
    {
        "tier": "similar",
        "distance": 0.0125,
        "sizeBytes": 6245796,
        "files": [
            {
                "id": "1042",
                "name": "IMG_0001.jpg",
                "createdAt": "2025-06-14T09:30:00.000000Z",
                "dateTime": "2025-06-14T10:30:00",
                "sizeBytes": 3145796,
                "favorite": true
            },
            {
                "id": "1043",
                "name": "IMG_0002.jpg",
                "createdAt": "2025-06-14T09:30:02.000000Z",
                "dateTime": "2025-06-14T10:30:02",
                "sizeBytes": 3100000,
                "favorite": false
            }
        ]
    }
]
```

:::

The group's `sizeBytes` totals the known file sizes. Each photo's `sizeBytes` and `dateTime` can be `null`.

```sh
ente photos similar list --album Holidays
ente photos similar list --threshold 0.02 --sort date
```

`similar list` groups photos that look alike, as Similar images in the Ente Photos app does. Near-identical copies are grouped first, whoever is in them. Then each remaining photo, newest first, is grouped with the photos within `--threshold` of it that show the same people. The threshold runs from 0.01 to 0.15 and defaults to 0.04; lower values mean a closer match. Each photo is compared with its 100 closest matches among the photos covered. A group's distance is the largest distance from the photo it was formed around, and its tier comes from that distance: `close` up to 0.001, `similar` up to 0.02 and `related` above that.

Groups are sorted by total size; use `--sort date` to put the group with the newest photo first or `--sort count` for the groups with the most photos. Within a group, favorites come first, then the largest files, and the `DATE` column shows each photo's date as `file list` does. With `--album`, the CLI also refreshes your Favorites and hidden albums; with `--offline`, it uses what the last online run synced. `--exact` compares every pair of photos instead of using the faster approximate search, like the exact search option in the app. Lists show 100 groups; use `--all` or `--limit N` to see more. The CLI only lists the groups and does not move anything to trash.

Similar photos cover photos you own, not videos. As in the app, a photo in any hidden album is left out, even if it is also in a visible album, so `--album` with a hidden album lists nothing. If the details of one of your albums cannot be read, `similar list` stops, because it cannot tell whether that album is hidden. With `--offline` and `--album`, an earlier online run must have synced your hidden albums. Like Discover, the CLI uses the machine learning results the Ente apps saved and downloads them the same way, reads the people saved in Ente Photos, and needs machine learning to be on for your account.

## Summarize a year with Rewind

Get the statistics and photo picks behind Ente Rewind, the yearly recap in Ente Photos. Without `--year`, the CLI covers the current year, or the previous year until January 17. The JSON example shortens the lists of picks, places and people.

```sh
ente photos rewind --year 2025
```

::: code-group

```text [Output]
Year          2025
Files         5210 (top 10% of Ente users)
Color         berryBlue (31% of classified photos)
Places        Lisbon, Porto, Amsterdam (2140 km)
Spots         3 spots, 45 files
Busiest day   2025-06-14 (182 files)
Favorites     96 files
Weekly habit  Saturday (24% of photos and videos), mostly at 11:00
Badge         sunChaser (64)
Scrapbook     12 picks
Finale        12 picks
Tour          3 stops in 3 cities and 2 countries
People race   Ada (412), Grace (380), Alan (122)
New faces     2 (Grace, Alan)
ML coverage   98%
```

```json [--json]
{
    "year": 2025,
    "mlCoveragePercent": 98,
    "chapters": {
        "totals": {
            "files": 5210,
            "topPercent": 10,
            "fileIds": ["1042", "1043"]
        },
        "color": { "color": "berryBlue", "percent": 31, "fileIds": ["1043"] },
        "places": {
            "distanceKm": 2140,
            "cities": [
                {
                    "name": "Lisbon",
                    "country": "Portugal",
                    "fileCount": 380,
                    "fileIds": ["1042"]
                }
            ]
        },
        "spots": {
            "spotCount": 3,
            "fileCount": 45,
            "fileIds": ["1112", "1199"]
        },
        "busiestDay": {
            "date": "2025-06-14",
            "fileCount": 182,
            "fileIds": ["1042"]
        },
        "favorites": { "fileCount": 96, "fileIds": ["1042"] },
        "weeklyHabit": {
            "weekday": "saturday",
            "hour": 11,
            "percent": 24,
            "hourFileIds": ["1045"],
            "fileIds": ["1042"]
        },
        "badge": { "id": "sunChaser", "value": 64 },
        "scrapbook": { "fileIds": ["1042", "1054"] },
        "finale": { "fileIds": ["1042", "1076"] },
        "tour": {
            "cityCount": 3,
            "countryCount": 2,
            "stops": [
                {
                    "city": "Lisbon",
                    "countryCode": "PT",
                    "date": "2025-06-14",
                    "fileCount": 380
                }
            ]
        },
        "peopleRace": {
            "people": [
                {
                    "personId": "cgroup_1",
                    "name": "Ada",
                    "fileCount": 412,
                    "monthlyCounts": [
                        31, 56, 80, 112, 148, 213, 250, 279, 301, 350, 373, 412
                    ],
                    "faceIds": ["1042_41000_22000_53000_38000"],
                    "fileIds": ["1042"]
                }
            ]
        },
        "newFaces": {
            "count": 2,
            "faces": [
                {
                    "personId": "cgroup_2",
                    "name": "Grace",
                    "faceIds": ["1076_41000_22000_53000_38000"],
                    "fileIds": ["1076"]
                }
            ]
        }
    }
}
```

:::

`rewind` prints one line per chapter. With `--json`, the picks are file IDs, best first. Missing chapters are `null`. To build your own recap, use `file download` to fetch the picks. The CLI does not write the story or render images.

A chapter appears only when the year has enough photos for it, as in the app:

- `totals`: how many files you took that year and, for large libraries, how that compares with other Ente users.
- `color`: the color that stands out most in your photos.
- `places` and `tour`: the cities you took photos in, the distance between them and the stops along the way. Like `place list`, these need the location data the CLI downloads on first use; if it cannot be loaded, Rewind leaves them out and reports the result as incomplete.
- `spots`: places you kept returning to.
- `busiestDay`, `favorites` and `weeklyHabit`: the day with the most photos, your favorites, and the weekday you take the most photos on with its busiest hour. `percent` is that weekday's share of the photos and videos you took that year, leaving out hidden files and files in junk albums such as screenshots or WhatsApp. `hourFileIds` holds up to three picks from that hour and `fileIds` the further picks from that weekday, which can include the same hour.
- `badge`: one badge, such as `earlyBird`, with a number when the badge has one.
- `scrapbook` and `finale`: the best photos across the year and the best of your favorites.
- `peopleRace` and `newFaces`: the three people in the most photos, with running totals by month, and the people you first photographed that year.

Rewind covers files you own, using the same [file date](#filter-and-sort-files) as `file list`. `totals` counts every file, but picks come only from photos and videos that are neither hidden nor archived. Once Rewind has synced your people, picks also leave out photos of people you hide from memories in Ente Photos.

`color`, the people chapters and some badges use the machine learning results the Ente apps saved, downloaded as for Discover. `mlCoveragePercent` is the percentage of the year's photos and videos that have both face and CLIP results; `color`, `peopleRace` and the badges use whatever results exist, so they can change as the Ente apps index more files; `newFaces` also needs results for 90% of your photos and videos from earlier years. `mlCoveragePercent` is `null` when machine learning is off for your account or, offline, when this device has no machine learning data. If an earlier online run stopped during its first machine learning sync, an offline run stops too; run it online again. If machine learning is off, Rewind leaves those chapters out, removes the people and machine learning data the CLI synced, and reports the rest. If the people cannot be refreshed, Rewind uses the people synced earlier and reports the result as incomplete. If the details of an album cannot be read, Rewind stops, as `similar list` does, because the album could be hidden. People chapters cover the people you named in Ente Photos; you, the person linked to your account email, are left out of them. Groups of faces you have not named, and likes on shared photos, are not included.

Dates are `YYYY-MM-DD`. A `personId` is an `id` from `people list`, and a face ID starts with the ID of the file the face is in. `totals.topPercent` and `badge.value` can be `null`. `color.percent` is the share of classified photos whose main color is `color`. It excludes videos, hidden files and junk albums.

## See today's memories

```sh
ente photos memories list
```

::: code-group

```text [Output]
On this day (5 files)
ID        NAME          DATE
10234571  IMG_2041.jpg  2023-12-09T18:20:31
10234570  IMG_2040.jpg  2023-12-09T18:19:02
8812345   IMG_0912.jpg  2019-12-09T10:12:44
8812344   IMG_0911.jpg  2019-12-09T10:11:58
8812301   IMG_0890.jpg  2019-12-09T09:40:13
```

```json [--json]
[
    {
        "title": "On this day",
        "type": "onThisDay",
        "files": [
            {
                "id": "10234571",
                "name": "IMG_2041.jpg",
                "createdAt": "2023-12-09T18:20:31.000000Z",
                "dateTime": "2023-12-09T18:20:31"
            },
            {
                "id": "10234570",
                "name": "IMG_2040.jpg",
                "createdAt": "2023-12-09T18:19:02.000000Z",
                "dateTime": "2023-12-09T18:19:02"
            },
            {
                "id": "8812345",
                "name": "IMG_0912.jpg",
                "createdAt": "2019-12-09T10:12:44.000000Z",
                "dateTime": "2019-12-09T10:12:44"
            },
            {
                "id": "8812344",
                "name": "IMG_0911.jpg",
                "createdAt": "2019-12-09T10:11:58.000000Z",
                "dateTime": "2019-12-09T10:11:58"
            },
            {
                "id": "8812301",
                "name": "IMG_0890.jpg",
                "createdAt": "2019-12-09T09:40:13.000000Z",
                "dateTime": "2019-12-09T09:40:13"
            }
        ]
    }
]
```

:::

`memories list` shows the memories the Ente Photos app would pick for the top of its home screen today, including On this day, people, trips, themes such as beaches or sunsets, and earlier weeks, months and years. Each memory lists up to 20 files. Use `file download` to fetch them. Titles are in English, worded as in the app, such as `Ada is 30!` or `Trip to Lisbon`. The list shows up to 100 memories by default. Use `--all` or `--limit N` to change how many memories are listed.

The app remembers which memories it has shown you and moves on to others; the CLI keeps no such history, so its picks change once a day instead. It picks the memories the app would show at noon on the current day, so runs on the same day pick the same memories unless your library changes.

Memories cover your files and the files others share with you, using the same [file date](#filter-and-sort-files) as `file list`. As in the app, hidden and archived files, files in hidden or archived albums, and screenshots are left out. On this day also leaves out any file in one of your other junk albums, such as WhatsApp or Downloads, even when the file is also in another album. If the details of an album cannot be read, `memories list` stops, as `similar list` does, because the album could be hidden.

People and theme memories use the machine learning results the Ente apps saved for your own files, downloaded as for Discover, and the people saved in Ente Photos; people you hide from memories are left out. If machine learning is off for your account, `memories list` leaves them out and removes the people and machine learning data the CLI synced. If an earlier online run stopped during its first machine learning sync, an offline run stops too; run it online again. An offline run also stops when this device has machine learning data but has not synced people yet, for example after only `discover list`. Once both are synced, results that have not finished downloading do not stop it; if any are for files that memories can include, the list is reported as incomplete. If the people cannot be refreshed, it uses the people synced earlier and reports the list as incomplete. Trips use the location data the CLI downloads on first use, as for `place list`, to tell homes, countries and cities apart; if it cannot be loaded, trips are approximate and named by year, and the list is reported as incomplete. Memories of faces you have not named and the app's newer memory formats, such as Then & now, are not included.

In JSON, a memory's `type` is `onThisDay`, `people`, `trip`, `theme`, `time` or `yearsAgo`. A file's `dateTime` can be `null`.

## Export machine learning data

```sh
ente photos ml export > ml.jsonl
ente photos ml export --album Holidays --embeddings > holidays.jsonl
ente photos ml export --embeddings --embedding-format float32 > ml.jsonl
```

`ml export` writes the faces and people the Ente apps found in your photos and videos, and on request their embeddings, to stdout as JSON Lines: one JSON object per file, ordered by file ID. A file has a line when it has face or CLIP results or people assigned to it. Messages go to stderr, including how many files and faces were exported. A line looks like this, spread over several lines here for reading:

```json
{
    "fileId": "1042",
    "people": [{ "id": "cgroup_1", "name": "Ada", "hidden": false }],
    "faces": [
        {
            "faceId": "1042_41000_22000_53000_38000",
            "person": { "id": "cgroup_1", "name": "Ada", "hidden": false },
            "box": { "x": 0.41, "y": 0.22, "width": 0.12, "height": 0.16 },
            "landmarks": [
                { "x": 0.44, "y": 0.26 },
                { "x": 0.49, "y": 0.26 },
                { "x": 0.47, "y": 0.3 },
                { "x": 0.45, "y": 0.33 },
                { "x": 0.49, "y": 0.33 }
            ],
            "score": 0.92,
            "blur": 143.2
        }
    ]
}
```

- `fileId` is the file's ID, as `file list` shows it and as `ente.fileID` in the metadata files of `photos export`.
- `people` lists the named people assigned to the file in Ente Photos, through one of its faces or by hand, with `id`, `name` and `hidden` as in `people list`. People you hid or ignored in the app keep their name and have `hidden` set to `true`.
- `faces` lists the faces the Ente apps detected: `faceId`, `person` (`null` when the face is not assigned to a named person), `box` (`x`, `y`, `width`, `height`), `landmarks` (`x`, `y` of the eyes, the nose and the corners of the mouth), the detection `score` and `blur`, where lower values mean a blurrier face. Coordinates are fractions of the image's width and height, measured from the top left. `faces` is `[]` when no face was found and `null` when the file has no usable face results.

`--embeddings` adds an `embedding` to each face and a `clip` object with an `embedding` to each line, or `"clip":null` without CLIP results. Face embeddings are what the Ente apps compare to recognize people, and CLIP embeddings what magic search compares with your search text. By default each embedding is int8: an object with `scale` and `values`, integers from -127 to 127 that approximate the original when multiplied by `scale`. `--embedding-format float32` writes each embedding as an array of numbers instead, the values the Ente apps stored, about three times larger.

Like Discover, `ml export` uses the machine learning results the Ente apps saved and downloads them the same way, reads the people saved in Ente Photos, and needs machine learning to be on for your account. It covers files you own, including files in hidden albums; files others share with you are not included. Faces are linked only to people with a name; groups of faces you have not named are not included. If a file cannot be read, the server could not return its results, or they cannot be converted to the export format, the CLI reports that file; it also reports person records it cannot read. If selected files are still missing after a failed download request, it reports how many. In each case it still writes the other files and exits with an error; later runs try failed downloads again. If people cannot be refreshed, the command stops before writing anything.

## Check storage and file count

```sh
ente photos usage
```

::: code-group

```text [Output]
Email   alice@example.com
Total   20 GB
Used    3 GB
Free    17 GB
Plan    10 GB
Status  active
Bonus   10 GB
Files   339
Family  none
```

```json [--json]
{
    "email": "alice@example.com",
    "storageLimit": 21474836480,
    "userStorage": 3221225472,
    "userAvailableStorage": 18253611008,
    "planStorage": 10737418240,
    "planActive": true,
    "planExpiresAt": "2027-08-10T07:35:44.746699Z",
    "bonusStorage": 10737418240,
    "userFileCount": 339,
    "family": null,
    "usedStorage": 3221225472,
    "remainingStorage": 18253611008,
    "userStorageLimit": null
}
```

:::

`Total` is the plan plus bonuses such as referrals, `Used` and `Files` are what Photos holds, and `Status` says whether the plan is active or expired. In a family the plan and total are the family admin's, and `Family` lists its members, followed by the shared totals and your own limit when the admin has set one.

With `--json`, storage values are in bytes. `usedStorage`, `storageLimit` and `remainingStorage` cover the whole plan. `storageLimit` is `planStorage` plus `bonusStorage`.

`userStorage` and `userFileCount` correspond to `Used` and `Files` in Photos. On a family plan, `usedStorage` corresponds to `Family used`. The family total and each member's `usedStorage` include Locker storage.

`userAvailableStorage` is how much you can still use. For example, if the family has 40 GB left and you've used 3 GB of your 5 GB limit, `remainingStorage` is 40 GB and `userAvailableStorage` is 2 GB.

`userStorageLimit` is null without a cap, `userFileCount` is null when unknown and `family` is null outside a family. `family.members` has the same fields as `members` in [`account family view`](./accounts.md#share-your-plan-with-a-family).

## Read offline

`album list`, `album view`, `file list`, `file view`, `duplicates list`, `place list`, `people list`, `discover list`, `similar list`, `ml export`, `rewind` and `memories list` work with `--offline` using the metadata an earlier online run synced. An online `album list` syncs albums only; run `file list` online for each album whose files you want to read offline, or `duplicates list` to sync albums needed for duplicate detection, including hidden memberships. Places also need the location data that an earlier online `place list`, `--place` or `--country` downloaded. People need an earlier online `people list` or `--person`, Discover an earlier online `discover list` or `--discover`, and similar photos the people and machine learning data that an online `similar list` syncs, or that `people list` and `discover list` sync together. `ml export` needs the people and machine learning data that an earlier online `ml export` synced, or that `people list` and `discover list` sync together. Rewind needs the location data and the people and machine learning data that an earlier online `rewind` synced; if that run had machine learning off, Rewind leaves out the chapters that need it. `memories list` needs the same data, synced by an earlier online `memories list` or `rewind`; without machine learning data, it leaves out memories of people and themes. Export, download, duplicate removal, album invitations, pending uploads and usage need the network.

## Limits

- The CLI does not import or upload photos.
- The CLI reviews pending uploads but cannot turn Require approval on or off for a link; use the Ente Photos app.
- Up to 16 files are processed at once; change that with `--jobs N`.
- A non-empty destination must already be an export.
