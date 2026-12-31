---
title: Backup and Sync FAQ
description: Frequently asked questions about backing up and syncing photos in Ente Photos
---

# Backup and Sync

## Mobile Backup

### How does automatic backup work in Ente? {#automatic-backup}

Once you select which albums to backup in your mobile app settings, Ente automatically syncs new photos and videos from those albums to the cloud. Backup happens in the background without needing to open the app.

Each selected device folder or album backs up to a corresponding Ente album. Mobile automatic backup does not offer **Uncategorized** as a destination. You can browse local folders under **Albums > Device** and backed-up Ente albums under **Albums > Ente**.

Mobile backup uploads photos stored on your phone. On Android, Ente backs up directly from folders you select, such as **Camera**, so Google Photos is not required. On iPhone, Ente backs up from the Apple Photos albums you select. Once you confirm Ente is backing up the folders or albums you want, you can turn off backup in Google Photos if you only want to use Ente. Mobile backup doesn't import your Google Photos library. If only some of your photos appeared, see [Why didn't Ente bring over all my Google Photos on my phone?](/photos/faq/migration#google-photos-not-imported).

**Key features:**

- Background sync runs automatically
- Original quality with no compression
- Smart resumption if interrupted
- WiFi-only by default (configurable)

Learn more in the [Backup feature guide](/photos/features/backup-and-sync/).

### Will Ente recognize my existing backup if I switch phones? {#switch-phone-recognizes-backup}

Yes. Your photos live in your Ente account, not on any single device. Install Ente on your new phone and sign in with the same account - your library downloads and syncs normally. New photos on your new phone are compared by content hash against what's already in your account, so anything already backed up won't be re-uploaded.

Your Ente account is separate from your Apple ID or Google account. Switching to a new Apple ID or Google account doesn't affect your Ente library: install Ente on the new phone and sign in with your Ente email.

### How do I select which albums to back up? {#select-albums}

**On mobile:**

Open `Settings > Backup > Backed up folders` and select the albums you want to automatically backup.

Once configured, new photos added to these albums will automatically sync in the background.

The chooser lists device folders and albums; it is separate from your Ente album list. The count on a folder tile is the total reported for that device folder, not the number waiting to upload. If **Backup only new photos** is enabled, its cutoff still applies even when the tile shows older photos in its total.

### Why does my Android gallery show more photos than Ente? {#android-gallery-missing-photos}

Your gallery may include photos stored only in Google Photos, or photos in folders you haven't selected for backup. Ente also needs permission to access the photos on your phone.

To check a missing photo:

1. Check whether it is stored on your phone. If it is only in Google Photos, download it or [import your library using Google Takeout](/photos/migration/from-google-photos/).
2. Open your phone's settings and check Ente's photo and video permissions. Allow access to the photos you want to back up.
3. Open `Settings > Backup > Backed up folders` in Ente and select the folder containing the photo.
4. Turn off **Backup only new photos** under `Settings > Backup > Backup settings` if you want to include older photos.
5. Open `Settings > Backup > Backup status` to check for pending uploads or errors.

If a photo stored on your phone still doesn't appear, [contact support](/photos/faq/troubleshooting#sharing-logs) with your app version and the folder it is stored in.

### Can I back up only some photos from a folder, not the whole folder? {#backup-selected-photos}

Automatic backup is per device folder (or album), not per individual photo inside that folder.

1. Open `Settings > Backup > Backed up folders`.
2. Turn backup on only for the folders you want.
3. Turn backup off for folders you do not want uploaded.

There is no setting to leave a folder selected for backup while excluding specific files inside it from automatic backup.

Options that still help:

- Use **Backup only new photos** under `Settings > Backup > Backup settings` if you want automatic backup to skip older items in selected folders. See [Can I backup only new photos without uploading my existing library?](#backup-only-new-photos).
- Upload specific photos manually when you need a one-off selection. See [How do I upload only a few photos without turning on folder backup?](#upload-selected-photos).

### How do I upload only a few photos without turning on folder backup? {#upload-selected-photos}

You can add chosen photos and videos to Ente without backing up any folder.

**On mobile:**

1. Open the **Albums** tab and go to **On device**.
2. Open the album that has the photos, then long-press to select them.
3. Tap **Add to Ente** (or **Add to album** if some of them are already in Ente).
4. Choose an Ente album or create a new one.

Ente uploads only the photos you selected. Nothing else on your phone is backed up unless you turn on backup for a folder in `Settings > Backup > Backed up folders`.

**On web and desktop:**

Click **Upload** and choose the files or folders you want to add.

### Can I let Ente see only some photos on my iPhone? {#ios-limited-access-backup}

Yes. When iPhone asks for photo access, choose **Limit Access** (or **Selected Photos**) and pick the photos you want. Ente can only see and back up the photos you've allowed.

To add more photos later, tap the backup button at the top of the home screen, then tap **Select more photos**. To let Ente back up your whole library, choose **Open settings** and allow access to all photos.

On Android, allow access to all photos and choose which folders to back up instead. See [Why can't Ente access my photos?](/photos/faq/troubleshooting#photo-access-permissions).

### Does hiding a folder stop Ente Photos from backing it up? {#hidden-folder-backup}

No. Hiding a folder does not change its backup setting. To stop new photos in that folder from backing up:

1. Open **Settings > Backup > Backed up folders** in the mobile app.
2. Turn off backup for that folder.

Photos already backed up remain in Ente.

### What does the slashed cloud icon mean, and how do I back that photo up? {#slashed-cloud-icon}

A slashed cloud icon on a photo means it isn't backed up to Ente - usually because it's in a folder you haven't selected for backup, or because you deleted it from Ente while keeping it on your device.

To back it up:

- Long-press the photo and choose **Add to album**, or
- Open the photo and tap the upward-facing arrow in the top-right corner (**Upload to Ente**)

You can also open `Settings > Backup > Backup status` to check whether any photos in folders chosen for backup haven't uploaded yet.

### Can I backup only new photos without uploading my existing library? {#backup-only-new-photos}

Yes. You can enable this during signup/login on the permissions screen, or later via `Settings > Backup > Backup settings` by toggling on **Backup only new photos**.

- **During onboarding**: Ente backs up from the **last 7 days** onward, so you have some recent photos available right away.
- **Via the settings toggle**: Ente uses the current moment as the cutoff - only photos taken from that point forward are backed up.

The cutoff applies when Ente selects photos for automatic backup. Turning it on does not cancel uploads already queued, and manually selected older photos can still be uploaded.

The totals shown in **Backed up folders** still include older items in each device folder. Those totals do not mean older items are eligible for automatic upload. Use [Backup status](#check-backup-status) to check pending uploads.

To resume backing up your full library, toggle the setting off.

Learn more in the [Backup only new photos](/photos/features/backup-and-sync/#backup-only-new-photos) guide.

### Does a restarting Backup mode counter mean my library is uploading again? {#backup-mode-counter-restarts}

No. Backup mode progress relates to the current upload session. The counter can restart when a new session begins. A reset alone does not mean your entire library is uploading again. Check [Backup status](#check-backup-status) for pending items.

### Why does Backup mode say "No backup in progress"? {#backup-mode-no-backup}

Backup mode keeps an upload that is already running going. It doesn't start one by itself. "No backup in progress" means Ente isn't uploading right now, even if photos are still waiting.

1. Check `Settings > Backup > Backed up folders` and make sure the folders you want are turned on.
2. Return to the home screen and wait until the top of the screen shows that photos are uploading. If it says it's waiting for Wi-Fi or for the network, connect to Wi-Fi first.
3. Then open Backup mode and tap **Start backup mode**. Keep Ente open on screen, with your iPhone plugged in.

If uploads still don't start, email [support@ente.com](mailto:support@ente.com).

### Can I backup over mobile data or only WiFi? {#mobile-data}

By default, Ente only backs up photos over WiFi to save mobile data and battery. However, you can change this setting:

**On mobile:**

Open `Settings > Backup` and toggle "Backup over mobile data".

Note that backing up over mobile data can consume significant data if you have many photos to upload.

### Why is my initial backup taking so long? {#initial-backup-slow}

The initial backup can take time depending on:

- The size of your photo library
- Your internet connection speed
- Whether you're using WiFi or mobile data
- Device battery optimization settings

**Tips to speed up initial backup:**

If the app is slow or crashes while backing up a large library, temporarily turn off **Machine learning** and **Video streaming** in Settings. This leaves more of your device's resources available for backup. Turn them back on after the backup finishes.

**On iOS:**

- Open [Backup mode](/photos/features/backup-and-sync/#backup-mode-ios) under `Settings > Backup > Backup settings` and tap **Start backup mode**
- Backup mode keeps an upload that is already running going. If you see **No backup in progress**, see [Why does Backup mode say "No backup in progress"?](#backup-mode-no-backup)
- Keep Ente open on screen. Switching apps pauses Backup mode
- Keep your phone connected to power and stable WiFi until the backup finishes

**On Android:**

- Disable battery optimization for Ente in system settings
- Keep your device connected to power
- Ensure you haven't force-closed the app from recents

**On desktop:**

- Desktop uploads are generally faster than mobile
- Consider doing initial upload from desktop if you have a large library

### Can I back up photos first and videos later? {#backup-photos-before-videos}

Yes. You can temporarily turn off automatic video backup while your photos upload.

**On mobile:**

1. Open `Settings > Backup > Backup settings` and turn off **Backup videos**.
2. Close Ente completely, then open it again.
3. Keep Ente open and check `Settings > Backup > Backup status` for pending photos or errors.
4. Once your photos have finished uploading, turn **Backup videos** back on and let the remaining videos upload.

If a video has already started uploading, it finishes uploading even after you turn off **Backup videos**. Turning off the setting skips videos that have not started uploading. If videos keep starting while the setting is off, email [support@ente.com](mailto:support@ente.com).

You can also upload a video manually while automatic video backup is off. Open the video, check its size in the info panel, then tap the upward-facing arrow in the top-right corner (**Upload to Ente**).

Make sure your Ente account has enough space for the remaining uploads. Your phone also needs [temporary space to prepare them](#backup-device-storage).

### What happens if my backup is interrupted? {#backup-interrupted}

If your backup is interrupted (due to network issues, closing the app, or other reasons), Ente will automatically resume from where it left off the next time you have connectivity. You don't need to restart the entire backup process.

### Why is Ente using more device storage during backup? {#backup-device-storage}

Ente needs temporary space while preparing and uploading your photos and videos. On iPhone, Ente may first download the full-resolution original from iCloud. Ente also creates an encrypted copy for upload. Encryption protects the file before it leaves your phone.

This uses storage on your device, separate from your Ente storage allowance. Your phone can run out of space during backup even when your Ente account has space available.

Large videos and interrupted uploads can increase this storage. Ente removes the temporary data after an upload finishes. If an upload is interrupted, Ente keeps the data so it can continue instead of starting over.

Try these steps:

1. If your phone has enough space, let the backup finish. For large uploads on iPhone, open [Backup mode](/photos/features/backup-and-sync/#backup-mode-ios) under `Settings > Backup > Backup settings` and tap **Start backup mode**. Connect your phone to power and stable WiFi. Keep Ente open on screen until the backup finishes.
2. If your phone does not have enough space, turn off **Backup videos** under `Settings > Backup > Backup settings` for two days. You can continue using Ente during this time. After two days, close and reopen Ente once. Ente will remove old upload data when it starts. Then turn **Backup videos** back on and use Backup mode to finish the backup.
3. If **Pending sync** is still large, [share your logs with support](/photos/faq/troubleshooting#sharing-logs). Include a screenshot of the **Manage device cache** screen.

If you want to upload your photos before your videos, see [Can I back up photos first and videos later?](#backup-photos-before-videos). If the app is slow or crashes during a large backup, see the [initial backup tips](#initial-backup-slow).

### Do deleted photos on my device also delete from Ente? {#deletion-sync}

No. If you delete a photo from your device's native photos app, it will **not** be automatically deleted from Ente. This is by design for two reasons:

1. **Safety**: Prevents accidental loss of photos
2. **Platform restrictions**: iOS and Android don't allow apps to automatically delete photos without manual confirmation

If you want to delete a photo from Ente, you must do it manually within the Ente app.

The same applies to Google Photos or any other gallery or cloud app: deleting there doesn't delete the copy in Ente. Photos with a [slashed cloud icon](#slashed-cloud-icon) aren't backed up yet.

### Understanding Ente's backup vs. sync paradigm {#backup-vs-sync}

**Ente is a backup service, not a two-way sync service like Google Photos.**

**What this means:**

**Changes in Ente → Your device:**

- ❌ Deleting a photo with **Delete from Ente** does NOT delete it from your device (choose **Delete from both** if you want that)
- ❌ Moving photos between albums in Ente does NOT affect your device albums
- ❌ Renaming albums in Ente does NOT rename device albums

**Changes on your device → Ente:**

- ✅ New photos on your device → automatically backed up to Ente
- ❌ Deleting photos from your device → does NOT delete from Ente
- ❌ Moving photos between device albums → may not update Ente albums
- ❌ Renaming device albums → does NOT rename Ente albums

**Why this design?**

1. **Safety**: Prevents accidental data loss
2. **Platform limitations**: OS restrictions prevent true two-way sync
3. **Backup-first philosophy**: Ente preserves your photos even if you accidentally delete them locally

**What you need to know:**

✅ **Uploading**: Happens automatically for selected albums ✅ **Re-upload protection**: Ente won't re-upload photos you've already uploaded, even if you delete them from Ente and they're still on your device ❌ **Two-way sync**: Not supported - changes in Ente don't reflect on your device

**If you want to delete a photo everywhere:**

On mobile, select a backed-up photo that is still on your device, tap the trash icon and choose **Delete from both**. If you saved a different deletion choice as your default, tap **More options** first. If the photo is only in Ente, choose **Delete from Ente**. If you delete it from Ente on web or desktop, delete the device copy separately in your phone's gallery app. Check any other cloud backup service you use and delete its copy separately if it remains there.

### Can I delete photos from my device after backing up to Ente? {#free-up-space-after-backup}

Yes! Once photos are safely backed up to Ente, you can delete them from your device to free up space.

**On mobile:**

Use Ente's "Free up space" feature at `Settings > Free up space`. Ente will show photos that are backed up and can be safely deleted. Review and confirm deletion.

Ente doesn't delete anything from your phone on its own. Run **Free up space** whenever you want to clear photos that are already backed up.

This feature only deletes photos that have been successfully uploaded to Ente. Photos remain in Ente and can be re-downloaded anytime.

Learn more in the [Storage optimization guide](/photos/features/albums-and-organization/storage-optimization).

### If I delete a photo from Ente, will it be re-uploaded from my device? {#delete-reupload}

**No, it will not be re-uploaded automatically.**

Ente tracks which files have been uploaded and won't upload them again, even if you delete them from Ente while they're still on your device.

**To force a re-upload of previously uploaded files:**

You would need to use "Reset ignored files" option seen when opening an 'On Device' album that is backed up. However, this is rarely needed and should be done carefully as it will re-upload all previously uploaded files.

### How does Ente handle duplicate files during backup? {#duplicate-handling}

Ente automatically detects and handles duplicate files during upload:

- If you try to upload the same photo multiple times to the same album, Ente will skip it
- If you upload the same photo to different albums, Ente creates a symlink (reference) instead of uploading it again
- This saves storage space while maintaining your album structure

This happens automatically in the background without any action required from you.

Duplicate detection looks for the same file. An edited or compressed version has different contents, so Ente may back it up as a separate photo. On web and desktop, the filename must also match for automatic duplicate detection.

Learn more in the [Duplicate detection guide](/photos/features/backup-and-sync/duplicate-detection).

### What file formats can I backup? {#backup-file-formats}

Ente supports all files with mime types of `image/*` or `video/*`, regardless of their specific format. This includes:

- Common formats: JPG, PNG, GIF, MP4, MOV, etc.
- Live Photos (both photo and video components)
- RAW formats (limited support currently)

**Limitations:**

- Maximum file size: 10 GB
- Some video formats cannot be streamed on web browsers and must be downloaded

Backup support and preview support can differ. A JPEG XL original may upload while its thumbnail or in-app preview is unavailable, including on Linux desktop. A missing preview alone does not tell you whether the original uploaded. Check [Backup status](#check-backup-status), and download the original if you need to verify it.

### Does Ente compress my photos during backup? {#does-ente-compress}

No. Ente backs up your photos in **original quality with no compression**. The file size of your photos in Ente will be the same as the original file sizes.

Your photos are encrypted before upload, but encryption doesn't change the quality or apply any compression.

### How can I check my backup status? {#check-backup-status}

**On mobile:**

Open `Settings > Backup > Backup status` to see:

- Number of files backed up
- Files pending upload
- Any errors or issues

The list can include files that have finished uploading. Check their status to tell completed uploads from files still pending.

The bar at the top of the Ente Photos home screen on iPhone and Android also shows backup progress and the latest backed-up photo.

**On desktop:**

- Check the sync status indicator in the bottom right corner
- Click to expand and see detailed progress

### How do I check that my photos are backed up before deleting them from iCloud? {#verify-backup-before-icloud-deletion}

Ente's mobile app can show photos stored only on your device, so seeing a photo there doesn't mean it has been backed up.

Before deleting your iCloud copies:

1. Open `Settings > Backup > Backed up folders` and select the albums you want to back up.
2. To include older photos and videos, open `Settings > Backup > Backup settings`, turn off **Backup only new photos**, and turn on **Backup videos**.
3. Open `Settings > Backup > Backup status` and wait for pending uploads to finish. Check any errors before continuing.
4. Open Ente's web or desktop app and check the albums and date ranges you wanted to back up. Open or download important photos, and check that videos and Live Photos play.

Photos with a [slashed cloud icon](#slashed-cloud-icon) aren't backed up yet. Keep their originals until they have uploaded.

Deleting from Apple Photos or iCloud does not delete photos already backed up to Ente. It can remove the Apple copies from other devices using iCloud Photos.

### How does Ente handle media when Optimize iPhone Storage is enabled? {#optimize-iphone-storage}

When Optimize iPhone Storage is enabled, iOS keeps lower-resolution previews on your device. Ente displays those previews during on-device viewing.

However, for backup, Ente always retrieves the original, full-resolution photo or video directly from iCloud. The same full-resolution files will be available when you download them from Ente.

### Will turning Optimize iPhone Storage back on upload my photos again? {#optimize-storage-reupload}

No. Ente remembers which photos in your iPhone or iPad library have already been backed up. Turning on **Optimize iPhone Storage** or **Optimize iPad Storage** changes which copies iOS keeps on your device, but it does not make those photos new to Ente. They will not be backed up again.

For a new or edited photo, iOS may need to fetch the full-resolution original from iCloud before Ente can back it up. Keep the device connected to the internet while that backup finishes.

### Does Ente backup Live Photos from iPhone? {#live-photos-backup}

Yes! Ente fully supports Live Photos from iPhone.

**What gets backed up:**

- The still image (HEIC, JPEG, etc.)
- The video clip (MOV, MP4, etc.)
- Both components in their original quality with no compression

**How it works:**

When you back up a Live Photo, Ente automatically detects it by analyzing the file name, file path, and creation date (both components must be created within a day of each other). Once detected, Ente packages both the image and video components together into a single encrypted ZIP file. This keeps the two parts linked together.

Ente uses a special hash (unique identifier) that combines both components, ensuring they remain associated with each other. This means when you download or view your Live Photo later, both parts are always retrieved together.

Because they're stored as one file, you won't see them as separate items in your library - they appear as a single Live Photo, just like on your iPhone.

This is also why Ente can show fewer items than tools that copy files to a computer, such as Image Capture on a Mac. Those tools list a Live Photo's still image and video as two files, while Ente counts them as one.

**How to view:**

- **On mobile**: Long-press a Live Photo to play the video
- **On web/Desktop**: Open the photo and click on live photo icon (circle within circle) to pause or replay

**Sharing Live Photos:**

Live Photos behave differently depending on how you share them:

- **Using "Send link"**: The recipient gets the full Live Photo with both image and video components
- **Using the "Share" option**: Only the still image is shared
- **Using "Download"**: Downloads the complete Live Photo (image + video)
- **Using "Share" button to save/download**: Only saves the still image

To keep a Live Photo's motion when you save it to Apple Photos on your iPhone, use **Download** in Ente. Saving it from the share sheet saves only the still image.

### Why do my Live Photos show up as a separate photo and video? {#live-photo-not-paired}

When you upload from a computer, Ente uses the photo and video's file names and dates to pair them as one Live Photo. Both parts must be uploaded to the same Ente album. When folder paths are available, they must also match. Ente can recognise some filename suffixes and Google Takeout metadata. Downloads from other services, such as a Google Photos shared album, may rename one of the parts or leave out the video. If Ente cannot pair the files, they appear as a separate photo and video. To keep Live Photos intact, back them up from your iPhone with the Ente app.

### Can I save just the still image from a Live Photo or remove its motion clip? {#live-photo-still-only}

Ente's **Download** option saves both parts of a Live Photo. To save only the still image, open the photo in Ente and use **Share** instead.

Ente does not offer a way to remove only the motion clip from a Live Photo already backed up to Ente. If you want to keep only a still photo in your Ente library:

1. Use **Share** to save the still image as a separate photo.
2. Back up that still image to Ente and check that it appears in your library.
3. If you no longer want the original Live Photo in Ente, delete it there separately.

This replaces the Live Photo with a separate still copy. It does not change the original Live Photo in your device's photo library.

### How do I stop Live Photos from autoplaying as I scroll through an album? {#live-photo-autoplay-album}

On web and desktop, opening a Live Photo plays its motion once automatically. In an album full of iOS Live Photos, this means each one animates as you scroll to it. (The mobile app is different - there, Live Photos only play when you long-press them.)

There isn't a permanent "always off" setting yet, but you can stop the autoplay for the rest of a viewing session:

1. Open any Live Photo in the album.
2. As it plays its one-time motion, click the live icon (circle with dot) on the photo to pause it.

Pausing during that initial playback tells Ente you don't want autoplay, and every other Live Photo stays still for the rest of that session as you scroll through the album. If you fully close and reopen the viewer, repeat the step once to set it again.

### How do I restore Live Photos from Ente? {#restore-live-photos}

If you backed up your Live Photos to Ente and deleted them from your iPhone and iCloud, you can restore them as proper Live Photos (not as two separate files) using either of the methods below.

**Method 1: Save directly from the Ente iOS app**

This is the simplest path and works entirely on your iPhone.

1. Open the Ente app on your iPhone.
2. Navigate to the Live Photo you want to restore.
3. Tap the download icon.

Ente will save the photo and its paired video back to your Camera Roll as a proper Live Photo. You will see the Live Photo badge when you view it in the Photos app.

Repeat for each Live Photo, or select multiple photos and use the bulk save option.

**Method 2: Desktop export, then re-import into Mac Photos**

Use this method if you want to restore a large library, or if you prefer working from a Mac.

**Step 1 — Export from Ente**

1. Sign in to the Ente desktop app.
2. Open `Settings > Export data` and enter your password if asked.
3. Click **Change Folder** to pick a destination folder, then click **Start export**.

When the export finishes, each Live Photo appears as two files in the export folder — an image file (`.heic` or `.jpg`) and a paired video (`.mov`) — both sharing the same base filename (e.g. `IMG_1234.heic` and `IMG_1234.mov`).

**Step 2 — Import into Mac Photos**

1. Open the Photos app on your Mac.
2. Choose **File > Import**.
3. Select the folder you exported from Ente and click **Review for Import**.
4. Photos on Mac will automatically recognise the paired image and video files as Live Photos and import them as such.
5. Click **Import All New Items**.

If you have iCloud Photos enabled, the restored Live Photos will sync to your iPhone automatically. You can also connect your iPhone via USB and use Finder to transfer them directly.

### Does Ente backup Burst photos? {#burst-photos-backup}

Ente backs up a single primary full-resolution image from the Burst. Additional frames from the Burst sequence are not backed up unless each frame is selected and uploaded.

### Why do I see duplicate files in the iOS app when the same photo is in an iCloud Shared Album? {#icloud-shared-album-duplicates}

It depends on the version the album was shared from.

On iOS 26, iPadOS 26, and earlier, Shared Albums store a reduced copy, not the original. Photos are reduced to 2,048 pixels on the long edge, and videos are capped at 720p and 15 minutes. Ente sees that copy as a different file, so it is backed up separately and appears as a duplicate. An album created on those versions stays reduced until it is upgraded.

Starting in iOS 27, iPadOS 27, and macOS 27, a new Shared Album stores photos and videos in their original formats at full resolution, and guests can add photos on the web. After an album is upgraded, photos and videos added from then on are full resolution ([Apple Support: Shared Albums limits](https://support.apple.com/en-us/148868)).

Learn more in [Import from Apple Photos](/photos/migration/from-apple-photos/).

### Why is my Recents count lower in Ente than in the iOS Photos app? {#ios-recents-count-mismatch}

Ente reads photos through Apple's photo library APIs, which don't always return every item shown in the Photos app. In particular, some burst frames and certain shared or synced assets are excluded from third-party app queries by iOS itself. This can make Ente's Recents count in the on-device section slightly lower than iOS's.

### On iOS, which album should I back up to capture everything? {#ios-which-album-to-backup}

On iOS, the photo library is split into several system albums (Recents, Live Photos, Portraits, Screenshots, and so on) that you cannot reorganize. If you're coming from an Android camera roll and want everything in one place, back up **Recents**.

Recents is the smart album that shows every photo and video in your library, sorted by date added, regardless of where it came from (camera, screenshots, WhatsApp, AirDrop, browser downloads, etc.). It's the closest equivalent to the single Camera Roll in an Android gallery.

**On iOS:**

Open `Settings > Backup > Backed up folders`, enable backup for **Recents**, and disable the others (Live Photos, Portraits, and so on). Their photos are already included in Recents, so nothing is missed.

> [!NOTE]
>
> iOS does not let any third-party app replace the native Photos app, so Ente cannot back up to a single custom album the way a default gallery would. See [Can Ente replace my default Photos or Camera gallery?](#ente-as-default-gallery).

### Why aren't photos from my Samsung "Gallery" folder backing up? {#samsung-gallery-folder}

Ente backs up the folders you select under `Settings > Backup > Backed up folders`. On Samsung devices, photos restored by Samsung Cloud often land in a folder called **Gallery**, which is separate from the standard **Camera** folder.

If Ente isn't picking these up:

1. Open `Settings > Backup > Backed up folders` and check whether the Gallery folder is listed and selected.
2. If it isn't listed, move or copy the photos into the Camera folder, which Ente recognizes by default.
3. New photos taken with the camera will continue to back up normally.

### Why don't my WhatsApp photos and videos show up in Ente? {#whatsapp-media-backup}

Ente can only back up WhatsApp photos and videos after WhatsApp saves them to your phone's gallery. Media that stays inside WhatsApp isn't visible to Ente.

**On Android:** turn on **Media visibility** in WhatsApp's chat settings (and in the contact or group info of the chat, if it is turned off there). Then make sure the WhatsApp Images and WhatsApp Video folders are selected in `Settings > Backup > Backed up folders` in Ente.

**On iPhone:** turn on **Save to Photos** in WhatsApp's chat settings (and for the chat, if it has its own setting). In Ente, back up **Recents** under `Settings > Backup > Backed up folders` so saved media is included.

New media is backed up the next time Ente backs up, so it may not appear in Ente the moment it arrives in WhatsApp.

### Can I pick photos from Ente in other apps? {#pick-photos-in-other-apps}

In some Android apps, yes. If an app offers Ente Photos in its app chooser or under **Browse**, select it to open Ente's own picker and choose photos or videos from your Ente library.

A few details to keep in mind:

- The option depends on the third-party app's picker flow and may not appear in every app.
- Ente returns the files you select to that app for sending or attaching.
- A cloud-only item may need to download before Ente can return it. Ente can reuse a cached copy.
- On iPhone, iOS does not currently let Ente plug into other apps' photo pickers in the same way.

This opens Ente's picker. It does not add your Ente cloud library as a source inside Android's system Photo Picker. See the [cloud media provider answer](#android-cloud-media-provider).

### Can Ente be my Android cloud media provider (system gallery source for photo picker)? {#android-cloud-media-provider}

Not currently. Android's cloud media provider program, which lets an app supply photos into the system Photo Picker as a cloud source, is only open to apps nominated by device manufacturers (OEMs).

### Can Ente replace my default Photos or Camera gallery? {#ente-as-default-gallery}

Not as a full system gallery. On iPhone, tapping a photo from the camera or another app will still open Apple Photos because iOS does not allow third-party apps to replace that role.

On supported Android devices, some camera apps can hand off the last photo you tapped to Ente for preview. But Ente still does not become the phone's universal default gallery for every app and camera flow.

Ente runs alongside your native gallery and backs up new photos automatically in the background. See [How does background sync work?](#how-background-sync-works).

### Can I open photos from my camera app in Ente? {#open-camera-photos-in-ente}

On supported Android devices, yes. After taking a photo, tapping the preview thumbnail in the camera app can open that image directly in Ente Photos instead of the phone's default gallery.

A few details to keep in mind:

- This depends on your camera app and device supporting the Android handoff that Ente listens for.
- The default Pixel Camera and Samsung Camera apps don't hand off to other gallery apps, so their thumbnail opens the phone's default gallery instead of Ente.
- It is for previewing the image you just tapped from the camera app; it does not make Ente the default gallery everywhere else.
- On iPhone, the camera app still opens Apple Photos for this flow.

### On my iPhone, why are my photos not seen in the same albums as selected for backup? {#ios-album-assignment}

When a photo belongs to multiple default albums on iOS and those albums are selected for backup, Ente identifies which album has the fewest photos and uploads the photo into that corresponding album on Ente. For example, if both Recents and Live Photos are marked for backup, live photos are added to the Live Photos album on Ente.

### Why are 2 copies of the same photo seen, one synced and one unsynced (slashed cloud icon) during device migration? {#migration-duplicate-photos}

During migration, Ente rechecks all local photos against what is already uploaded. While this scan is in progress, the same photo can appear twice:

- One as synced (already uploaded)
- One as unsynced (slashed cloud), representing the local copy being verified

This is temporary. Once verification finishes, the duplicate view disappears and only the synced photo remains.

### When I choose "Delete Both" on a photo, why do I still see it in my device's native gallery? {#delete-both-photo-still-visible}

When you select "Delete Both", Ente deletes the copy stored in Ente as well as the copy stored on your device. However, if you have Google Photos backup or iCloud backup enabled, the cloud copy from those services will still be visible in your native gallery. That copy is managed by Google or Apple, not by Ente.

## Background Sync

### How does background sync work? {#how-background-sync-works}

Background sync allows Ente to automatically back up your photos without needing to keep the app open. Once you've selected which albums to back up, Ente will monitor those albums and upload new photos in the background.

**On mobile:**

- Works on both iOS and Android
- Backs up photos over WiFi by default (configurable in settings)
- Continues even when the app is closed

**On desktop:**

- Use [watch folders](/photos/faq/backup-and-sync#what-are-watch-folders) to automatically sync specific directories

> [!NOTE]
>
> Background sync isn't currently consistent on iOS and on certain Android devices. We're actively working on a fix.

Learn more in the [Background sync feature guide](/photos/features/backup-and-sync/#background-sync).

### Why isn't background sync working on my phone? {#background-sync-not-working}

If photos aren't automatically backing up in the background, try these solutions:

**On Android:**

1. Open device `Settings > Apps > Ente > Battery`
2. Choose "Unrestricted" or disable "Optimize battery usage"
3. Grant all required permissions (Photos, Storage)
4. Ensure you haven't force-closed the app from recents

**On iOS:**

1. Open device `Settings > Ente`
2. Enable "Background App Refresh"
3. Grant "Full Access" to Photos
4. Don't force-quit the Ente app from the app switcher
5. For initial large backups, keep the app open in foreground

> [!NOTE]
>
> Background sync isn't currently consistent on iOS and on certain Android devices. We're actively working on a fix.

Learn more in the [Background sync guide](/photos/features/backup-and-sync/#background-sync).

### Does background sync work on web? {#background-sync-web}

No, background sync is not available when using Ente Photos through a web browser. Web browsers don't allow background processes to run when the tab is closed or inactive.

Background sync is only available on:

- Mobile apps (iOS and Android)
- Desktop app (via watch folders)

If you're using the web version, you'll need to keep the browser tab open for uploads to complete.

### How does background sync work on iOS? {#ios-background-sync}

On iOS, background sync uses silent notifications:

- Ente asks iOS to start a short backup from time to time
- iOS briefly wakes Ente to upload new photos
- Videos may not upload in background due to size limitations

> [!IMPORTANT]
>
> Do not swipe Ente away from the app switcher. iOS cannot wake Ente for background backups after the app has been closed this way.

For large initial backups and videos, use [Backup mode](/photos/features/backup-and-sync/#backup-mode-ios) and keep Ente open on screen.

### How does background sync work on Android? {#android-background-sync}

On Android, the app can run background processes more freely than iOS. However, battery optimization settings can interfere.

**Make sure to**:

- Disable "Optimize battery usage" for Ente
- Grant all required permissions
- Don't force-close the app from recents

> [!NOTE]
>
> On Android 15+, if the app is in private space and private space is locked, background sync won't work.

## Desktop Backup (Watch Folders)

### How do watch folders work? {#how-watch-folders-work}

Watch folders allow the Ente desktop app to automatically monitor specific directories on your computer and sync new files and deletions to Ente. When you add new files in a watched folder, they're automatically uploaded. Watch folders sync only while the Ente desktop app is open (or running in the system tray). If you add or move files while the app is closed, it checks for those changes the next time you open the app.

**Key features:**

- One-way sync from your computer to Ente
- Monitors folders in real-time
- Automatically uploads new files
- Moves files to uncategorized if deleted locally
- Preserves folder structure as albums

Learn more in the [Watch folders feature guide](/photos/features/backup-and-sync/watch-folders).

### Why does Ente upload photos again after I download or export them on desktop? {#download-into-watched-folder}

Watch folders upload every new file that appears in a watched folder, including files you've just downloaded or exported from Ente. If you save photos from Ente into a folder that Ente is watching, they are uploaded again, which can create duplicates or keep the upload going.

To save your photos to your computer without this:

1. Open `Watch folders` in the desktop app to see which folders Ente is watching.
2. Use **Export data** and choose a destination outside every watched folder and its subfolders.

Keep the folders you watch for uploads and the folders you export or download into separate. See [Can I do a 2-way sync with exports?](/photos/faq/advanced-features#export-two-way-sync) and [Export your data](/photos/migration/export/).

### Does Ente keep my phone and PC folders in sync with each other? {#folder-sync-phone-pc}

Ente backs up photos from your phone and computer to Ente's servers, making them available across all your Ente apps. However, Ente is not a two-way folder sync service - it won't automatically mirror a folder on your PC and your phone's local storage with each other.

- **On mobile**: Your photos remain in your device photo library. Ente backs up the albums you select.
- **On desktop**: Your photos remain in the folder you chose to watch. The desktop app uploads them to Ente using Watch folders.

Once uploaded, your library is accessible across all your devices through Ente.

### Can Ente create albums automatically from my watch folder structure? {#albums-from-watch-folder-structure}

Yes. When you add a parent folder in Watch folders and choose **Separate albums**, each subfolder is created as its own Ente album.

For example, if you have a `Photos` folder containing `Trip A` and `Trip B` subfolders, watching `Photos` in Separate albums mode creates two albums called "Trip A" and "Trip B".

> [!NOTE]
>
> Ente albums are flat, not nested. All albums appear as top-level albums regardless of how your folders are structured on disk.

Learn more in the [Watch folders guide](/photos/features/backup-and-sync/watch-folders).

### What are watch folders? {#what-are-watch-folders}

Watch folders is a desktop app feature that automatically syncs specific folders on your computer to Ente. Once you add a folder to watch, the app will:

- Immediately upload all existing files in that folder
- Continuously monitor the folder for new files and deletions
- Automatically upload any new files added to the folder
- Move files to Uncategorized if you delete them locally

This creates a one-way background sync from your computer to Ente, automating your photo backup workflow.

### How do I set up watch folders? {#set-up-watch-folders}

1. Open the Ente desktop app
2. Open `Settings > Watch folders`
3. Click "Add folder" and select the folder you want to watch (or drag and drop it)
4. If the folder has nested subfolders, choose between:
    - **Single album**: All files go into one Ente album
    - **Separate albums**: Each subfolder becomes its own album
5. The folder will be initially synced and then monitored for new files and deletions

The sync happens in the background even when the app is minimized. You can see progress in the bottom right corner.

### Can I watch multiple folders at once? {#watch-multiple-folders}

Yes! You can add as many watch folders as you need. Each folder can be configured independently:

- Different folders can sync to different albums
- Each can have its own single/separate album setting
- All watched folders sync simultaneously in the background

To manage your watch folders, open `Settings > Watch folders` to see the list of all folders being watched.

### What happens if I delete a file from my watched folder? {#delete-from-watched-folder}

If you delete a file from a watched folder on your computer, the corresponding file in Ente will be automatically moved to the [Uncategorized](/photos/faq/albums-and-organization#uncategorized) album. It won't be permanently deleted - you can still access it from the Uncategorized section.

If you want to remove it completely from Ente, you'll need to manually delete it from the Uncategorized album.

### Why do photos appear in Uncategorized after I move them between watched folders? {#moved-watched-files-uncategorized}

Ente can treat a move as a file removed from one watched folder and added to another. The photo is removed from the original album and moved to **Uncategorized**, while the destination folder adds it to its album.

The same photo can appear in both albums without using extra storage. To remove the extra Uncategorized entry:

1. Wait for the folder sync to finish.
2. Check that the photo appears in the destination album you own.
3. Open **Uncategorized** and select **Clean Uncategorized**.

Use **Clean Uncategorized** instead of **Delete** to remove the extra album entry. If both albums refer to the same photo, deleting it removes it from both.

If the move created separate copies, use the [duplicate-removal tool](#deduplication-desktop).

### Can I delete photos from my computer after a watch folder uploads them? {#delete-after-watch-folder-upload}

Yes, but stop watching the folder first. Watch folders keep Ente in sync with your computer, so if you delete a file while its folder is being watched, Ente removes it from the album and moves it to [Uncategorized](/photos/faq/albums-and-organization#uncategorized).

1. Wait for all uploads to finish.
2. Open `Settings > Watch folders`, then click **Stop watching** next to the folder and confirm with **Yes, stop**. Your uploaded photos stay in Ente.
3. Delete or reorganise the files on your computer.
4. To keep syncing new photos, add an empty folder (or the same folder once it's cleared).

For a one-time upload, use **Upload** or drag and drop instead. Files uploaded that way aren't linked to a folder, so deleting them on your computer doesn't affect Ente.

### Why don't metadata changes to a file in my watched folder show up in Ente? {#watch-folder-edited-files}

Watch folders upload new files and react to deleted files, but they don't pick up changes to a file that has already been uploaded. So a new description or location saved to the file in another app won't reach Ente.

You can change the description and location in Ente directly, from the photo's info panel.

### What happens if I rename a file in my watched folder? {#rename-in-watched-folder}

Ente treats a renamed file as a deleted file plus a new one. The new file is uploaded, and the old copy is removed from the album and moved to [Uncategorized](/photos/faq/albums-and-organization#uncategorized), not deleted.

You can review and delete those copies in Uncategorized.

### Why are my albums empty after I renamed a folder inside a watched folder? {#rename-folder-in-watched-folder}

When you rename a folder inside a watched folder, the desktop app sees every file in it as deleted and added again. This can remove the photos from their albums and move them to [Uncategorized](/photos/faq/albums-and-organization#uncategorized). Your photos are not deleted.

Do not rename the folder back. That repeats the same process. You can keep the new name.

To restore the photos to albums:

1. Open the desktop app and open `Settings > Watch folders`.
2. Click the **Stop watching** button next to the main watched folder, then **Yes, stop**. This does not delete any photos from Ente.
3. Click **Add folder** and select the same main folder again.
4. Choose the same option you used before, for example **Separate albums**.
5. Wait for the sync to finish.

Ente checks for photos it has already uploaded. When it recognizes a match, it adds the photo to an album without uploading the file again. If you renamed a photo in Ente, it may upload again because its name no longer matches the file on your computer.

With **Separate albums**, each photo goes into an album named after its immediate parent folder. If the renamed folder directly contains photos, they appear in a new album with that folder's new name. The old album is not refilled by those photos. Photos in deeper subfolders can return to their existing albums. Check where the photos appear before deleting any empty album.

To remove leftover entries, open Uncategorized and select the clean icon (broom). This removes only items that are also in another album. Review anything left in Uncategorized before deleting it.

To avoid this next time, stop watching the main folder before you rename a folder inside it, then add the main folder again.

### Why are my watch folders not syncing? {#watch-folders-not-syncing}

Common issues and solutions:

1. **Desktop app is closed**: Watch folders only sync when the desktop app is running. Enable "Launch at startup" in preferences.

2. **Network issues**: Check your internet connection. The sync will automatically resume when connectivity is restored.

3. **Upload in progress**: If you're manually uploading files, watch folder syncing pauses and resumes when the upload completes.

4. **File format not supported**: Check if the files are valid image/video formats. The app may skip unsupported files.

5. **Storage quota exceeded**: Verify you haven't reached your storage limit in Settings.

Check the sync status indicator in the bottom right corner for error details.

### Can I watch folders on a network drive (NAS)? {#watch-nas}

**Not recommended**. The Ente desktop app currently does not officially support NAS (network drives).

While the app may work with network drives in some cases, we've found that network storage products often have:

- Flaky file system emulation
- Bad performance during uploads
- Unreliable file change event notifications (critical for watch folders)

**We strongly recommend** temporarily copying files to your local storage for uploads, rather than watching folders that live on a network drive.

**Exception**: Exports to network drives generally work better than imports. See [Advanced Features](/photos/faq/advanced-features) for export details.

### How do I stop watching a folder? {#stop-watching-folder}

1. Open `Settings > Watch folders`
2. Find the folder you want to stop watching
3. Click the **Stop watching** button next to that folder entry
4. Confirm with **Yes, stop**

The folder will no longer be monitored, but all files that were already uploaded to Ente will remain there. Stopping watch does not delete any photos from Ente.

### Can watch folders preserve my nested folder structure? {#watch-nested-structure}

Yes! When you add a folder with nested subfolders, you'll see two options:

**Separate albums mode**:

- Creates a separate Ente album for each nested folder
- Only the leaf folder name is used (e.g., both `Photos/2024/Summer` and `Backup/Summer` go to an album called "Summer")
- Empty folders or folders containing only other folders are ignored
- Albums cannot be nested in Ente (they'll all appear as top-level albums)

**Single album mode**:

- All files from all nested folders go into one Ente album
- The folder structure is flattened
- Good for when you don't need to preserve organization

Learn more about [Preserving folder structure](/photos/features/albums-and-organization/albums#preserving-folder-structure).

### Does watch folder syncing pause when I close the desktop app? {#watch-folder-requires-app}

Yes. Watch folders only sync when the Ente desktop app is running. To ensure continuous automatic backup:

1. Keep the desktop app running (it can be minimized)
2. Enable "Launch at startup" in Preferences so the app starts automatically when you boot your computer
3. The app will sync in the background without interrupting your work

### Can I change watch folder settings after setting it up? {#change-watch-settings}

Currently, you cannot directly change the album configuration (single vs separate) for an existing watch folder. However, you can:

1. Stop watching the folder
2. Remove the folder from the watch list
3. Re-add it with the desired settings

Ente will detect already-uploaded files and skip them, so you won't end up with duplicates.

### How does watch folders handle duplicates? {#watch-folder-dedup}

Watch folders use the same automatic duplicate detection as regular uploads:

- If a file already exists in the target album, it will be skipped
- If uploading to a different album, a symlink (reference) is created instead of re-uploading
- This saves storage space and upload time

You can safely add the same folder multiple times or re-add folders after stopping watch - duplicates will be automatically handled.

Learn more in the [Duplicate detection guide](/photos/features/backup-and-sync/duplicate-detection).

### Can I watch a folder and manually upload to it at the same time? {#watch-and-manual-upload}

If you start a manual upload while watch folder sync is in progress, the watch folder sync will pause and resume automatically when your manual upload completes.

This ensures smooth operation and prevents conflicts.

## General Backup Questions

### Can I backup photos from my computer? {#backup-from-computer}

Yes! On desktop, you have two options:

1. **Watch folders**: Automatically sync specific folders (recommended for ongoing backup)
    - Continuous monitoring and automatic uploads
    - See watch folders section above

2. **Manual upload**: Drag and drop files or folders into the Ente desktop app
    - Good for one-time uploads
    - Can upload ZIP files
    - Preserves folder structure

### Can I pause and resume backups? {#pause-resume-backup}

**On mobile:** You can effectively pause backups by:

- Turning off WiFi/mobile data
- Going to `Settings > Backup` and toggling off specific albums

To resume, simply turn connectivity back on or re-enable the albums.

To stop backing up more photos from a folder you selected by mistake, open `Settings > Backup > Backed up folders` and turn it off. An upload already in progress may still finish. Photos already uploaded stay in Ente.

**On desktop:**

- Watch folder syncing will pause if you close the app
- You can remove watch folders temporarily and re-add them later
- Uploads can be paused by closing the desktop app

### Why are some photos not uploading? {#photos-not-uploading}

Common reasons and solutions:

1. **Storage quota exceeded**: Check your storage in Settings and upgrade if needed
2. **Network issues**: Verify internet connectivity
3. **Battery optimization** (Android): Disable for Ente in system settings
4. **Background App Refresh** (iOS): Enable in device Settings > Ente
5. **File format not supported**: Check if the file meets Ente's requirements
6. **File too large**: Maximum file size is 10 GB

For detailed troubleshooting, see [Troubleshooting](/photos/faq/troubleshooting).

### Can I use the desktop app and mobile app at the same time? {#use-multiple-devices}

Yes! You can use Ente on as many devices as you want simultaneously. All your devices will stay in sync:

- Photos uploaded from any device appear on all devices
- Albums, edits, and organization sync across devices
- Each device can have its own backup/watch folder settings

The sync happens automatically in the background when devices are connected to the internet.

### What is "Smart routing"? {#what-is-faster-uploads}

**Smart routing** (called "Faster uploads" in older versions) routes your uploads through Cloudflare's network (`uploader.ente.com`) instead of sending them directly to Ente's storage backend.

Normally, your encrypted files are uploaded straight to the object storage server. With this option enabled, they go to the nearest Cloudflare edge node first, and Cloudflare's backbone network handles the final leg to storage. For most users - especially those geographically far from Ente's storage origin - this results in noticeably faster upload speeds, because the public internet leg of the journey is shorter.

A few things to note:

- It's available only on the production app, not on self-hosted instances.
- Your files stay end-to-end encrypted throughout - Cloudflare only relays the already-encrypted data.
- If you're having upload issues or slowness, turning it off is a useful troubleshooting step, since Cloudflare occasionally has routing issues that can slow things down for certain regions.

**On desktop/web:**

This setting is now called **Smart routing**. Toggle it under `Settings > Preferences > Advanced`.

**On mobile:**

Toggle it under `Settings > Backup > Backup settings`.

![Smart routing toggle highlighted in Backup settings on Ente Photos mobile](https://docs-assets.ente.com/screenshots/phone-backup-smart-routing-callout.png){width=320px}

Learn more about [why uploads might fail on desktop or web](/photos/faq/troubleshooting#faster-uploads).

### Why is my mobile app and desktop app not syncing? {#mobile-desktop-not-syncing}

This usually occurs due to a network connectivity issue:

- Check your internet connection is active
- Try switching networks (WiFi to mobile data or vice versa)
- If network connection is fine and sync is still not occurring, please send us your debug logs via **Settings > Help > View logs** so we can investigate further. You can reach us at [support@ente.com](mailto:support@ente.com).

### Is there a way to filter photos that are backed up to Ente but no longer on my device? {#filter-cloud-only-photos}

No. There is currently no way to filter cloud-only photos (photos that exist in Ente but are no longer on your device).

### Can I view my photos in Ente without internet? {#offline-viewing}

Yes, if the original photo is still available locally on your device or has already been cached by Ente.

Photos that exist only in the cloud need an internet connection to load in full quality.

### Can I make Ente the default photo app on iOS? {#ente-default-ios}

iOS doesn't let any third-party app replace Apple Photos as the system default. A few practical workarounds:

- Share directly from Ente by opening the app, selecting photos, and tapping **Share**.
- iOS learns from usage. The more you share via Ente, the higher it appears in the share sheet across other apps.
- The iOS camera always saves to the system camera roll first. Ente auto-backs up from there.

## Exporting Your Data

### Why does an export show more files than I have photos? {#export-more-files-than-photos}

If the same photo or video is in multiple albums, the export includes a copy under each album folder. This is by design so each album folder is a self-contained collection. The number of unique files in your library is smaller than the total exported count.

### How do I import an Ente export back into Ente? {#import-ente-export}

Open the desktop app and upload the exported folder. You can also set up a Watch Folder from `Settings > Watch folders` if you want Ente to automatically upload files from a specific folder.

There is no separate "Import from Ente" option.

Learn more in the [Watch folders guide](/photos/features/backup-and-sync/watch-folders).

### What happens to deleted photos in continuous export? {#continuous-export-deleted-photos}

If you delete a photo from Ente, it moves to Trash in Ente. In your continuous export folder, the exported copy is similarly moved into a local export Trash folder.

If you later permanently delete or empty Trash in Ente, Ente will not automatically delete the copy from your local export Trash folder. Manually delete those files from your device if you no longer need them.

### Why is the Trash folder in my local export larger than my Ente Trash? {#local-export-trash-larger}

Ente does not automatically remove files from your local filesystem export. This is intentional, so the export process does not unexpectedly delete local files from your device.

If you are sure you no longer need those files, manually delete them from the local exported Trash folder.

## File Support & Upload Limits

### What file formats does Ente support? {#file-formats}

Ente supports all files that have a mime type of `image/*` or `video/*` regardless of their specific format.

However, we only have limited support for RAW currently. We are working towards adding full support, and you can watch this [thread](https://github.com/ente/ente/discussions/625) for updates.

Backup support and viewing support can differ. For example, JPEG XL files may upload even when Ente cannot show a thumbnail or preview. Check [Backup status](#check-backup-status) rather than treating a missing preview as proof that the original failed to upload.

If you find an issue with ente's ability to parse a certain file type, please write to [support@ente.com](mailto:support@ente.com) with details of the unsupported file format and we will do our best to help you out.

### Is there a file size limit? {#file-size-limit}

Yes, we currently do not support files larger than 10 GB.

### Does Ente support videos? {#video-support}

Ente supports backing up and downloading of videos in their original format and quality.

But some of these formats cannot be streamed on the web browser and you will be prompted to download them.

### Does Ente apply compression to uploaded photos? {#compression}

Ente does not apply compression to uploaded photos. The file size of your photos in Ente will be similar to the original file sizes you have.

## Deduplication

### How does the deduplication feature work on the desktop app? {#deduplication-desktop}

If the app finds exact duplicates, it will show them in the manual deduplication tool. When you confirm removal, the app keeps one copy and creates symlinks for the duplicates in all albums. This helps save storage space while maintaining your album structure.

Learn more about [manually removing duplicates](/photos/features/albums-and-organization/storage-optimization) and [automatic duplicate detection during backup](/photos/features/backup-and-sync/duplicate-detection).

### Why do two exact duplicate files show different thumbnails? {#duplicate-thumbnails-differ}

Deduplication is based on the file's content hash, not on its thumbnail. Thumbnails are generated independently for each file, so two identical files can still show different previews. This can happen because:

- **Different upload clients**: If the same file was uploaded from the iOS app, Android app, and desktop, each client may have generated its thumbnail separately, using different methods, codecs, or frame-extraction logic - resulting in a different preview frame (common with videos and Live Photos).
- **Different upload times**: Older versions of Ente may have used different thumbnail generation code than newer versions.

The differing thumbnails don't affect deduplication. Ente still recognizes the files as exact duplicates and keeps a single underlying copy.

### Which copy does Ente keep during deduplication? {#dedup-which-copy-kept}

Ente keeps one stored copy and preserves its album entries. For example, a photo in both Family and Holiday will still appear in both albums after deduplication. Both entries point to the same stored photo, which saves storage space.

To show the photo in fewer albums, use **Remove from album** where available. Deduplication does not change which albums contain the photo.

If you export your library, Ente creates a copy in each album's folder so every exported album is complete. These exported copies do not mean deduplication failed. See [Why does an export show more files than I have photos?](#export-more-files-than-photos).
