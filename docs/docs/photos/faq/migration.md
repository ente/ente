---
title: Migration FAQ
description: Frequently asked questions about migrating to Ente Photos from other services
---

# Migration

## Importing from Google Photos

### Why didn't Ente bring over all my Google Photos on my phone? {#google-photos-not-imported}

Ente's mobile backup uploads the photos and videos stored on your phone, in the folders you choose. It doesn't connect to your Google Photos account, so photos that are only in Google Photos' cloud, such as photos from an old phone, aren't included.

To bring over your whole Google Photos library, export it with Google Takeout and import it from a computer. See [Can I import Google Takeout on my phone or on the web?](#takeout-desktop-only) and [Import from Google Photos](/photos/migration/from-google-photos/).

To upload individual files from a computer, open [photos.ente.com](https://photos.ente.com) or the desktop app and click **Upload**.

### Can I import Google Takeout on my phone or on the web? {#takeout-desktop-only}

Not on your phone. The mobile apps do not have a Google Takeout importer.

On the web, partly. [photos.ente.com](https://photos.ente.com) can import an **unzipped** Takeout folder. Selecting the Takeout **ZIP files** directly works only in the **Ente desktop app** (Windows, macOS or Linux).

For large libraries, the desktop app is the better choice. Download it from [ente.com/download](https://ente.com/download/), then follow [Import from Google Photos](/photos/migration/from-google-photos/).

### Can I test a Google Takeout import before moving my whole library? {#test-google-takeout-import}

Yes. The free plan includes 10 GB, so you can test a smaller selection that fits within your available storage.

1. In Google Takeout, select Google Photos and choose a few albums to export. Include photos whose dates, locations or Live Photos you want to check.
2. Download every ZIP part of that export.
3. Extract all parts into one parent folder. Merge matching album folders and keep the photos with their JSON files.
4. In the Ente desktop app, choose **Upload > Google takeout** and import the combined folder.
5. Check the imported dates, albums and media before starting your full migration.

Download all parts of the small export, rather than choosing a few ZIPs from a larger export. Google can place a photo and its JSON metadata in different parts.

Learn more in the [Google Photos migration guide](/photos/migration/from-google-photos/).

### How much Ente storage do I need when importing my Google Photos Takeout? {#google-takeout-storage}

When importing your Google Photos Takeout into Ente, your storage usage is based on your actual Google Photos library size - not the (much larger) Takeout ZIP size.

For example, if Google Photos reports 30 GB used, but your Takeout export is 100 GB, you will need around 30 GB of Ente storage.

Google includes duplicate copies of the same photos inside multiple album folders in the Takeout export. Ente detects these during import and only stores a single original.

If any duplicates slip through and you temporarily hit your storage limit, you can clean them up using the desktop app's built-in deduplication tool:

`Desktop app → Settings → Free up space → Duplicates`

This removes exact duplicates while keeping one original safely.

### How does Ente handle Google Takeout metadata? {#google-takeout-metadata}

When you export your data using Google Takeout, Google provides both your photos and their associated metadata JSON files. However, Google sometimes splits the JSON and photo across different zip files.

For example, `flower.jpeg` might be in one zip and `flower.json` in another. This prevents Ente from correctly mapping them.

**Best practice**: We [recommend](/photos/migration/from-google-photos/) unzipping all of your Google Takeout zips into a single parent folder, keeping subfolders as-is (do not flatten files), then importing that parent folder into Ente. This way, we can always correctly map photos and their metadata.

### What if my Takeout download is unfinished or too large for my computer? {#takeout-download-incomplete}

Download every ZIP part in the same Takeout export before importing. A `.crdownload` file is an unfinished Chrome download and may contain part of an archive with many photos. [Resume it or download that archive part again](https://support.google.com/chrome/answer/2898334/fix-file-download-errors?hl=en-GB). Renaming it to `.zip` does not complete the download.

An external drive can provide space for the ZIPs and extracted files. Keep it connected while importing. It does not reduce the data you need to download from Google and upload to Ente.

Once all parts are complete, follow the [Takeout import steps](/photos/migration/from-google-photos/) to combine their contents while keeping album subfolders. Keep the original export until you have checked the imported library and verified another backup.

For an interrupted upload after the source has downloaded, see [retrying failed uploads](#can-i-retry-failed-uploads).

### Why are my Google Photos dates wrong after import? {#google-photos-dates-wrong}

Ente may not have matched a photo with its Google Takeout JSON sidecar. Use the current stable desktop app and combine all parts of the Takeout while preserving album subfolders.

Repeating an import can skip files already uploaded, so it does not automatically repair their dates. Keep your original Takeout and verify a separate backup before removing or reimporting anything. Follow the [date-repair guidance](/photos/faq/metadata-and-editing#google-photos-dates-wrong) for checking samples, correcting dates, and getting help with an affected-only reimport.

### Can I retry failed uploads?

Yes. When an upload finishes, the completion screen shows the **Completed**, **Skipped**, and **Failed** totals. If any items need attention, select **Review items**, open **Failed**, and click **Retry failed uploads**.

Skipped items are listed separately with a reason and are not presented as retryable failures. For example, partner-shared photos excluded from a Google Takeout import appear under **Skipped** with the reason **Shared by partner**.

You can also select or drag and drop the same folder or files again. Ente skips items already uploaded to the target album and processes the rest. Learn more in [Import from Local Hard Disk](/photos/migration/from-local-hard-disk).

### Why does my google takeout upload fail?

This usually occurs due to a network connectivity issue:

- Check your internet connection is active
- Try switching networks (WiFi to mobile data or vice versa)
- If using VPN, try disabling it temporarily
- Check if your firewall is blocking Ente's servers
- On desktop/web, try turning off **Smart routing** in `Settings > Preferences > Advanced`

For more check: [Troubleshooting](https://ente.com/help/photos/faq/troubleshooting#desktop-app-issues)

### How do I prevent duplicates while migrating from Google Photos? {#prevent-duplicates-migration}

Ente detects duplicates by identical hash and file name.

Duplicates can occur:

1. **If editing is done in Google Photos.** The original photo as well as edited copies are saved and exported separately in Google Takeout. They have different hash values and are thus not detected as duplicates by Ente.

2. **If storage saver mode is enabled or compressed photos are stored in Google Photos.** If the same photos are present locally in phone in original quality and are also backed up to Ente along with Google Takeout, Ente does not recognize these as duplicates due to different hash values.

3. **If upload from Google Takeout on desktop and backup from mobile folders run simultaneously.** When the same photos come in from two different sources at the same time, Ente may not detect they are duplicates and both copies may be uploaded.

**Steps to prevent duplication due to the above reasons:**

1. All required photo folders from mobile are backed up to Google Photos.
2. Disable backup in Google Photos.
3. Request Google Takeout.
4. Empty any local photo folders which are part of Google Takeout and also need to be backed up post migration.
    - External tools can be used to deduplicate Google Takeout before importing into Ente.
5. Import Google Takeout using Ente desktop app.
6. After successful import, enable desired photo folder backup on Ente mobile app.

**If duplicates still arise after migration and upload:**

- Use the [Remove duplicates](/photos/features/albums-and-organization/storage-optimization#remove-exact-duplicates) option.
- Use the [Remove similar images](/photos/features/albums-and-organization/storage-optimization#remove-similar-images) option. (Ensure Machine Learning is enabled in Settings for similar-image detection)

> [!NOTE]
>
> Special mention to l1br3770 for his [detailed guide](https://www.reddit.com/r/enteio/comments/1jyxk4b/howto_migration_from_google_photos_pitfalls/).

### I imported Google Takeout, but the same photos are on my Android phone. How do I avoid uploading them again? {#takeout-android-existing-photos}

Ente skips files that match an existing backup. If Google Photos compressed or edited a photo, the copy on your phone may be different and could upload again.

To back up new phone photos without uploading your existing folders again:

1. When you sign in to Ente on Android, choose to set up backup later.
2. Let your Ente library sync to the app.
3. Open `Settings > Backup > Backup settings` and turn on **Backup only new photos**.
4. Open `Settings > Backup > Backed up folders` and select the folders where you save new photos, such as **Camera**.

The setting uses the time you turn it on as the cutoff. Older photos in those folders will not be uploaded. See [Backup only new photos](/photos/faq/backup-and-sync#backup-only-new-photos) for details.

### Will Ente automatically clean up a messy, duplicate-filled library when I import it? {#dedup-before-import-messy-library}

Not entirely. Ente's deduplication only catches exact duplicates - same file name and hash. If any service compressed some of your originals, for example using Storage saver, the compressed and original versions have different hashes and won't be detected as duplicates.

**Recommended approach:**

1. Use a third-party tool to find and remove exact and near-identical duplicates locally, before importing.
2. Import the cleaned-up collection into Ente.
3. If any duplicates slip through, use the [Remove duplicates](/photos/features/albums-and-organization/storage-optimization#remove-exact-duplicates) and [Remove similar images](/photos/features/albums-and-organization/storage-optimization#remove-similar-images) tools inside Ente afterwards.

### Why aren't my Google Takeout albums preserved after import? {#takeout-albums-not-preserved}

Usually because the album folders weren't placed directly inside one parent folder during extraction. Ente expects this structure:

```
Google Photos/
  Album 1/
  Album 2/
  Album 3/
```

Not this:

```
Google Photos/
  Takeout 1/
    Album 1/
    Album 2/
  Takeout 2/
    Album 3/
```

When you have multiple Takeout ZIPs, extract all of them into the same parent folder so the album folders end up at the same level — don't keep `Takeout 1/`, `Takeout 2/` as wrappers.

If photos already uploaded without the right album assignment, Ente can't reconstruct it after the fact. The cleanest fix:

1. Delete the existing upload and empty Trash.
2. Re-arrange the extracted Takeout contents into a single merged folder as shown above.
3. Re-upload through the desktop app.

### Why are "Photos from 20XX" yearly albums appearing on migration from Google photos? {#yearly-albums-recreated}

These albums come from Google Takeout, which sorts any photos that weren't in a specific album into "Photos from 2020", "Photos from 2021", and so on. When you imported, Ente created one album per Takeout folder.

New photos you back up afterwards (for example, from your phone's camera) go to their normal device-folder albums, not into yearly albums. Changing a photo's date also does not move it into a yearly album. These yearly albums are a one-time import artifact - they won't regenerate or grow on their own.

### Why is my storage usage in Ente higher than what Google Photos showed? {#ente-storage-higher-than-google}

Google Photos and Ente count storage differently:

- **Compression**: Google's "Storage saver" mode compresses photos. Ente always stores the original quality, so the same library can take noticeably more space.
- **Edited photos and motion photos**: Takeout exports the original and any edited copies as separate files. Live/motion photos export as separate image and video components.
- **Shared and partner-shared items**: These often appear as additional files in Takeout.
- **Older uploads**: Photos from before Google's storage policy change didn't count toward Google's quota but are stored fully in Ente.
- **Duplicates in Takeout**: Google repeats files across album folders. Ente tries to deduplicate, but some can slip through.

To clean up duplicates after import, use `Desktop app > Settings > Free up space > Duplicates`. See [How do I prevent duplicates while migrating from Google Photos?](#prevent-duplicates-migration).

### Does Google Photos show the full size of my library? {#google-photos-full-size}

Not always. The storage figure shown in Google Photos only counts items that use your Google quota. Older uploads, partner-shared photos, and other items can be present in Takeout without showing up in that number.

### What is the best way to migrate Google Photos shared albums to Ente? {#migrate-google-photos-shared-albums}

Google Takeout does not reliably export shared albums:

- Shared albums you own may appear in Takeout and may export as a folder, but not consistently. Some photos may be missing, folders may be split, or the album might not be recreated at all.
- Shared albums you joined (someone else owns) do not export unless you manually added each photo to your own library.
- Shared-album names or structure are not preserved in the metadata, hence the shared album cannot be automatically reconstructed.
- Metadata regarding who shared the photo with you will not be present.

The best way to export shared albums is to manually download each shared album:

1. Open the album in Google Photos
2. Menu (⁝) → Download all
3. Extract the ZIP → you get a clean folder
4. Import that folder into Ente → the album is preserved correctly

This will reliably preserve the shared album name and contents.

### How do I move from Google Photos Partner Sharing to Ente? {#migrate-google-photos-partner-sharing}

Google Photos Partner Sharing automatically shares one person's entire library (or photos of specific people) with a partner. Ente achieves a similar result through shared albums. However, saving any shared photos (vs viewing) counts against the user's storage.

#### 1. Both partners export and import their libraries

Each partner should export their own library via [Google Takeout](/photos/migration/from-google-photos/) and import it into their own Ente account.

> [!NOTE]
>
> Photos only visible to you through Partner Sharing (not saved to your library) are **not** included in your Takeout. Only the partner who originally took those photos will have them in their export. For partner-shared photos that are present in your Takeout, the desktop importer lets you choose whether to import or skip them. Skip them if the original owner is also importing their library and you want to avoid duplicate copies.

#### 2. Set up sharing on Ente

**Share your Camera folder (recommended):**

1. Open the **Camera** folder (Android) or **Recents** (iOS)
2. Tap the Share icon and add your partner as a [Viewer, Collaborator, or Admin](/photos/features/sharing-and-collaboration/collaboration#collaborating-with-ente-users)
3. Ask your partner to do the same for you

New photos backed up to these folders will automatically sync to your partner's device.

**Share all existing albums at once:**

1. Long-press any album to enter selection mode
2. Tap "All" at the bottom right to select every album
3. Tap Share and add your partner as a [Viewer, Collaborator, or Admin](/photos/features/sharing-and-collaboration/collaboration#collaborating-with-ente-users)

**Auto-add photos of specific people:**

Use [Smart albums](/photos/features/albums-and-organization/auto-add-people) to automatically add photos of selected people (e.g., your kids) to a shared album.

#### 3. Consider a Family plan

A [Family plan](/photos/features/account/family-plans) lets both partners share a single subscription's storage at no extra cost, while keeping libraries private.

> [!NOTE]
>
> Shared albums on Ente have the extra advantage of [Admin roles](/photos/features/sharing-and-collaboration/collaboration#permissions-explained), E2EE [comments and likes](/photos/features/sharing-and-collaboration/comments-and-likes), [collect links](/photos/features/sharing-and-collaboration/collaboration#collecting-photos-from-anyone), bulk ZIP download, [custom domains](/photos/features/sharing-and-collaboration/custom-domains/), trip layout, and download restrictions.

### Can I reupload the Google Takeout in case I did not upload it correctly the first time?

Yes, you can start fresh.

If you still have the Google Takeout files on your computer, follow the steps below.

- Open home gallery view and press Ctrl + A to select everything, then delete all items.
- After that, open Trash. It may take a little while for all deleted items to sync into Trash.
- Once synced, empty Trash to permanently remove all items from your account.

Once this is done, you can reupload your entire Google Takeout folder again using the desktop app.

### Is there a way to remove partner sharing photos when importing via Google Takeout?

Yes. When the desktop app detects a Google Takeout import, use the **Partner-shared photos** option in the import confirmation dialog to include or skip them.

This only applies to partner-shared photos that Google included in your Takeout. Photos that were only visible through Partner Sharing and were never saved to your library are not included in your Takeout.

## Importing from Apple Photos

### Why is it recommended to migrate Apple Photos from mobile? {#why-migrate-apple-photos-from-mobile}

It is highly recommended to import from Apple Photos via mobile rather than desktop, as desktop import requires a manual export with XMP sidecars and sequential naming for Live Photos.

### Can I import Apple Photos via desktop? {#can-i-import-apple-photos-via-desktop}

Importing via the mobile app remains the easiest option.

Some photos lack EXIF metadata embedded directly within the image file. Apple Photos can export this metadata, including corrections made in the app, into separate `.xmp` sidecar files instead of rewriting the original file.

The desktop and web apps read these sidecars during manual folder imports, and the desktop app also reads them during ZIP imports, preserving capture dates with timezone offsets, locations, and captions.

If you need to import manually, follow the steps below:

#### 1. Export your data from the Apple Photos app.

Select the files you want to export (`Command + A` to select them all), and click on `File` > `Export` > `Export Unmodified Originals`.

In the dialog that pops up, select File Name as `Sequential`, provide any prefix you'd like, and select **Export IPTC as XMP**. Sequential names ensure that we combine the photo and video portions of your Live Photos correctly. The XMP option writes one `.xmp` file next to each photo, which Ente uses for the date, location, and caption.

Finally, choose an export directory and confirm by clicking `Export Originals`. You will receive a notification from the app once your export is complete.

#### 2. Import into Ente

Alternatively, open the uploader, click **Apple Photos** under **Import from**, and select the exported folder; the screen repeats these export steps.

Now simply drag and drop the downloaded folders into [our desktop app](https://ente.com/download/desktop) and grab a cup of coffee (or a good night's sleep, depending on the size of your library) while we handle the rest.

Keep the `.xmp` files alongside the photos in the same folder when you drag it in; they are read and are not uploaded as separate files.

> Note: In case your uploads get interrupted, just drag and drop the folders into the same albums again, and we will ignore already backed up files and upload just the rest.

## Importing from other cloud services

### I have photos on my phone and also photos autosynced from my phone to a cloud storage. How do I upload all these photos to Ente without duplicates? {#prevent-duplicates-cloud-sync}

Ente detects duplicates by identical hash and file name. If your previous cloud service modified your photos in any way (re-compressed them, stripped or altered EXIF metadata, converted formats, etc.), the hashes won't match and duplicates may occur.

**Recommended workflow:**

1. Turn off auto-upload in your current cloud app.
2. Download all your photos and videos from your current cloud service to your computer.
3. Upload them to Ente via the desktop app or web. The desktop app handles large uploads more reliably.
4. Sign into Ente on your phone and let the app fully sync.
5. Enable [automatic backups](/photos/getting-started/daily-use#select-albums-folders-to-back-up). If duplicates are a concern, enable the "Back up only new photos" toggle (`Settings > Back up > Back up settings > Back up only new photos`), which skips existing photos on your phone and backs up only new ones.

**If duplicates still arise after migration and upload:**

- Use the [Remove duplicates](/photos/features/albums-and-organization/storage-optimization#remove-exact-duplicates) option.
- Use the [Remove similar images](/photos/features/albums-and-organization/storage-optimization#remove-similar-images) option. (Ensure Machine Learning is enabled in Settings for similar-image detection)
