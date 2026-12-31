---
title: Advanced Features FAQ
description: Frequently asked questions about CLI, exports, and advanced features in Ente Photos
---

# Advanced Features

## Command Line Interface (CLI)

### What is the Ente CLI? {#what-is-cli}

Ente CLI is Ente's client for terminals and agents. Use it to export your Photos library, select albums, download individual files, and schedule backups to a local disk or NAS. Learn more in [Ente CLI](/cli/).

### How do I install the CLI? {#install-cli-advanced}

Follow [Install Ente CLI](/cli/install) for downloads and setup on Linux, macOS and Windows. If you already use the previous CLI, follow [Migration](/cli/migration).

### How do I use the CLI to export my photos? {#cli-export-photos}

Log in, then choose a destination:

```sh
ente account login --app photos
ente photos export "$HOME/Pictures/Ente"
```

Run the export command again to pick up changes. Add `--album "Family" --album "Holidays"` to select albums. To continue an export made by the previous CLI, follow [Migration](/cli/migration#take-over-a-photos-export) before running the new command against it.

Learn more in [Photos](/cli/photos).

### How do I keep NAS and Ente photos synced? {#nas-sync}

Run `ente photos export /nas/ente-backup` on a machine with the NAS mounted. [Automation](/cli/automation) shows cron and Task Scheduler setups, including credentials for unattended runs.

Exports pull changes from Ente to your disk. Local edits are not uploaded to Ente.

### CLI not found after installation {#cli-not-found}

Make sure the CLI binary is in your PATH or use the full path to execute it.

### CLI authentication issues {#cli-auth-issues}

If login fails, try:

- Verify your email and password are correct
- Check your internet connection
- Ensure you're using the latest CLI version

### CLI export interruptions {#cli-export-interruptions}

The CLI handles interruptions gracefully. Simply run the export command again - it will resume from where it stopped.

### NAS export issues with CLI {#cli-nas-export}

If exporting to NAS using CLI:

- Ensure the NAS mount is accessible
- Check write permissions on the destination folder
- Use a local path if the NAS is mounted on your system

## Exporting from Desktop

### How can I backup my data locally outside Ente? {#local-backup}

You can use our CLI tool or our desktop app to set up exports of your data to your local drive. This way, you can use Ente in your day to day use, with an additional guarantee that a copy of your original photos and videos are always available on your machine.

**Desktop app**:

Open `Settings > Export data`, choose a destination folder, and enable "Continuous export" to automatically export new items.

**CLI**: Use [Ente CLI](/cli/automation) to export your data in a cron job to a location of your choice. The exports are incremental, and will also gracefully handle interruptions.

For complete details, see the [Export feature guide](/photos/features/backup-and-sync/export).

### Does the exported data preserve album structure? {#export-album-structure}

Yes. When you export your data for local backup, it will maintain the exact album structure how you have set up within Ente.

Each album becomes a separate folder, and photos are organized accordingly.

Learn more about [Export album structure](/photos/features/backup-and-sync/export#album-structure).

### Does the exported data preserve metadata? {#export-preserves-metadata}

Yes, the metadata is written out to a separate JSON file during export. Note that the original is not modified.

When you export, suppose you have `flower.png`. You will end up with:

```
flower.png
metadata/flower.png.json
```

Ente writes this JSON in the same format as Google Takeout so that if a tool supports Google Takeout import, it should be able to read the JSON written by Ente too.

Learn more about the metadata format in the [Metadata and Editing FAQ](/photos/faq/metadata-and-editing#export-data-preserve-metadata).

### Can I do a 2-way sync with exports? {#export-two-way-sync}

No, two-way sync is not currently supported. Exports create a one-way sync from Ente to your local storage.

Attempting to export data to the same folder that is also being watched by the Ente app (for uploads) will result in undefined behavior (e.g. duplicate files, export stalling etc).

**Use separate folders for:**

- **Upload source** (watch folders)
- **Export destination** (local backups)

Learn more about [Export limitations](/photos/features/backup-and-sync/export#export-limitations).

### Why is my export size larger than my backed-up size in Ente? {#export-size-larger}

One possible reason could be that you have files that are in multiple different albums. Whenever a file is backed-up to Ente in multiple albums it will still count only once towards the total storage in Ente. However, during export that file will be downloaded multiple times to the different folders corresponding to said albums, causing the total export size to be larger.

**Example:**

- Photo `sunset.jpg` is in albums "Vacation" and "Best Photos"
- In Ente: Counts as 1 file (storage counted once)
- On export: Appears in both `Vacation/` and `Best Photos/` folders (downloaded twice)

Learn more about [Files in multiple albums](/photos/features/backup-and-sync/export#files-in-multiple-albums).

### Can I export to a network drive (NAS)? {#export-to-nas}

Generally, exports are likely to work better than imports when using network drives, since the interaction with the file system is relatively simpler.

**Important note**: If you're exporting to a UNC path (Windows network path like `\\server\share`), the file separators will not work as expected and the export will not start. As a workaround, map your UNC path to a network drive letter and use that instead.

Learn more about [Export to NAS](/photos/features/backup-and-sync/export#network-drives-nas).

### How do I set up continuous exports? {#continuous-export}

**On desktop:**

Open `Settings > Export data`, choose your export folder, and enable "Continuous export".

With continuous export enabled, the app will automatically export new items in the background without you needing to run any manual exports or cron jobs.

The desktop app needs to be running for continuous export to work.

Learn more about [Desktop continuous export](/photos/features/backup-and-sync/export#desktop-continuous-export).

## Utilities

### What is video streaming in Ente? {#video-streaming}

Video streaming is a beta feature that lets you watch videos without downloading the entire file first. Ente generates streamable versions (HLS format) that support instant playback and seeking.

For complete details, see the [Video Streaming feature guide](/photos/features/utilities/video-streaming).

### What is a stream technically? {#what-is-a-stream}

A stream is an encrypted HLS file with a `.m3u8` playlist. Ente converts videos to 720p at 2mbps in H.264 format. The stream is encrypted with AES and the playlist with XChaCha20.

Due to encryption, Ente cannot read the contents, duration, or number of chunks within the generated stream.

### Will streams consume space in my storage? {#stream-storage}

While video streaming is in beta, streams do not count against your storage quota. This may change in the future, with options to keep originals only, streams only, or both.

### Video streaming isn't working correctly, what should I do? {#stream-issues}

Video streaming is still in beta. If something isn't working:

- Create a thread in `#feedback` on [Discord](https://discord.com/channels/948937918347608085/1121126215995113552)
- Contact [support@ente.com](mailto:support@ente.com)

For crashes or upload failures with streaming enabled, see [Troubleshooting](/photos/faq/troubleshooting#app-crashes-ml-video).

### Why is Streamable videos stuck just below 100%? {#stream-progress-stuck}

If a stream can't be created for a video after a few attempts, Ente stops retrying it automatically. That video still counts as not processed, so the percentage stays just below 100%. The video is still backed up and plays from the original file.

To try again on mobile, first make sure video streaming is enabled. Open the video, tap the overflow menu (⋮) in the top-right corner and select **Create stream**. Keep the app open until it finishes. This option is not available in the desktop viewer.

If you cannot use the mobile app or the same video keeps failing, [send logs](/photos/faq/troubleshooting#sharing-logs) to support and identify an affected video.

### How can I check if a video is being streamed? {#check-streaming-detection}

**On mobile:**

If you see a green "Play Original" button, the streamed version is being used.

**On desktop/web:**

Open the video and click the gear icon in the player. If it shows **Auto**, the video is being streamed.

### Can I list or filter videos that don't have a stream yet? {#filter-unstreamed-videos}

No. There is currently no list or filter in Ente Photos that shows which videos do not have a streamable version. To check whether a specific video has a stream, open it and check using the steps in [How can I check if a video is being streamed?](#check-streaming-detection).

### Why does a video look lower quality than the original? {#video-lower-quality}

Ente may be playing the streamable version of the video, which is 720p, instead of your original file. Your original is still stored at full quality.

To watch the original:

- **On desktop and web:** click the gear icon in the video player, choose **Quality**, then **Original**
- **On mobile:** tap **Play original**

The original may take longer to start, because the whole file has to download first.

### Why does my shared video start downloading instead of playing immediately? {#shared-video-downloads-instead-of-playing}

If a video hasn't had a stream generated yet, the browser may start downloading the entire file (or a large portion of it) before playback begins. This can happen with large files like 1–2 GB videos.

To avoid this, ensure video streaming is enabled so that streamable versions are generated for your videos. Learn more in the [Video Streaming feature guide](/photos/features/utilities/video-streaming).

### Can I watch a video in picture in picture? {#video-picture-in-picture}

Yes, in the mobile apps. Open the video, tap the three dots in the top right corner and select **Picture in picture**. The video keeps playing in a small window from the same position, even after you close the viewer or switch to another app. Pinch the picture in picture window to resize it. The option appears only on devices that support picture in picture.

### How does Cast work? {#how-does-cast-work}

Ente Cast lets you play slideshow albums on Chromecast TVs or any internet-connected large screen. You can pair using auto-pair (Chromium browsers with Chromecast) or PIN pairing (works with any device). You can also manage multiple active cast sessions and disconnect screens you are no longer using.

Your photos stay end-to-end encrypted while casting, and the pairing uses [post-quantum encryption](/photos/faq/security-and-privacy#post-quantum).

For setup instructions, see the [Cast feature guide](/photos/features/utilities/cast/).

### Can I use Ente as a photo frame on a tablet or TV? {#photo-frame}

Yes, in two common ways:

- **Cast to a TV or large screen.** Use [Cast](/photos/features/utilities/cast/) to play an album slideshow on a Chromecast TV or any screen that can open [cast.ente.com](https://cast.ente.com). Pair from the album menu (**Play album on TV** / **Cast album**), then manage or disconnect sessions from the cast controls.
- **Slideshow on a tablet or computer.** Open an album and start [Slideshow](/photos/faq/albums-and-organization#start-album-slideshow). On a large tablet or desktop this works well as a simple photo frame. You can also start a slideshow from an **On device** album; see [Can I start a slideshow from On device albums?](/photos/faq/albums-and-organization#album-slideshow-gallery-mode).

### When I scroll through photos on my phone, does Cast show the same photo on the TV? {#cast-phone-scrolling}

No. Cast plays the album you selected as a slideshow on the TV. Scrolling through photos on your phone does not change the photo shown on the TV.

To show photos from another album, start Cast from that album.

### Can I change how long each photo stays on the TV when casting? {#cast-slide-timing}

No. Cast shows each photo for about 12 seconds, in a random order, and you can't change the timing or skip photos from your phone.

If you want to choose the time per photo or move through photos yourself, play an [album slideshow](/photos/faq/albums-and-organization#album-slideshow-settings) on a tablet or computer instead.

### Can I use Cast without Chromecast? {#cast-without-chromecast}

Yes! Use the "Pair with PIN" option which works with any device. Load [cast.ente.com](https://cast.ente.com) on your large screen device and enter the displayed PIN on your mobile or web device.

### App crashes with video streaming enabled {#app-crashes-video-streaming}

If the app crashes when watching videos or using machine learning, especially on iOS or older devices:

1. Open `Settings`
2. Disable "Video streaming" or "Enable video playback"
3. Disable "Machine learning" if crashes continue
4. Restart the app

The combination of ML processing and video streaming can exceed available memory on older devices.

### Video upload failures with streaming enabled {#video-upload-failures-streaming}

Large video uploads may fail when streaming is enabled, especially on mobile:

1. Temporarily disable video streaming
2. Upload the videos
3. Re-enable video streaming after upload completes

### My device isn't showing up in Auto Pair for Cast {#cast-auto-pair-not-working}

- Ensure your device and Chromecast are on the same WiFi network
- Check that your Chromecast is properly set up and visible on your network
- Try the "Pair with PIN" option as an alternative

### PIN pairing isn't working for Cast {#cast-pin-not-working}

- Verify that [cast.ente.com](https://cast.ente.com) is loaded on your large screen device
- Check that both devices have internet connectivity
- Make sure you're entering the PIN exactly as displayed (case-sensitive)
- The PIN expires after a short time - refresh for a new PIN if needed

### Photos aren't appearing on the TV {#cast-photos-not-appearing}

- Allow a few moments for the initial connection and loading
- Check that the album you selected has photos in it
- Verify your internet connection on both devices
- Try disconnecting and reconnecting

### What types of notifications does Ente send? {#notification-types}

Ente can send notifications for:

- New photos added to shared albums
- "On this day" memories from previous years
- Birthday reminders for tagged people

Notifications are currently only available on mobile apps. See the [Notifications feature guide](/photos/features/utilities/notifications) for details.

### How do I manage notification settings? {#manage-notifications}

Open `Settings > Notifications` to enable or disable specific notification categories. All categories are enabled by default when you grant notification permission.

### How do I stop birthday reminders or Memories for one person? {#birthday-reminders-one-person}

Birthday reminders use the birthday saved for a person in **People**.

1. Open **People** and select the person.
2. Open the overflow menu, tap **Edit**, clear **Birthday**, and save. This stops their birthday reminders.
3. To keep the person out of Memories too, open the same menu and tap **Hide from memories**.

### Can Ente remind me before someone's birthday? {#birthday-reminders-early}

No. Birthday reminders are sent on the birthday. Ente does not currently offer a setting for an earlier reminder.

## Home Widgets

### How do I add a home widget? {#add-home-widget}

**On iOS:**

1. Long press on your home screen until apps start jiggling
2. Tap the **+** button in the top left corner
3. Search for "Ente" or scroll to find Ente Photos
4. Choose the widget type (Memories, Albums, or People)
5. Select your preferred widget size
6. Tap **Add Widget**

**On Android:**

1. Long press on an empty area of your home screen
2. Tap **Widgets**
3. Find and expand **Ente Photos**
4. Long press your desired widget and drag it to your home screen

Learn more in the [Home Widgets guide](/photos/features/utilities/home-widgets).

### How do I configure which albums appear on my widget? {#configure-widget-albums}

Open `Settings > Widgets > Albums widget` in the Ente app.

From here, you can select which albums to display. By default, the **Favorites** album is selected. You can select multiple albums to show more variety on your home screen.

Learn more in the [Home Widgets guide](/photos/features/utilities/home-widgets#configuring-the-albums-widget).

### Why does the People widget require face recognition? {#people-widget-face-recognition}

The People widget displays photos of specific people from your library. To identify people in your photos, Ente needs to use face recognition, which is part of the machine learning features.

To use the People widget:

1. Enable face recognition in `Settings > Machine learning`
2. Wait for face indexing to complete
3. Open `Settings > Widgets > People widget` to select people

Learn more about [Face recognition](/photos/features/search-and-discovery/face-recognition).

### How often do widgets refresh? {#widget-refresh-rate}

Widgets automatically refresh approximately every **15 minutes**. This refresh happens in the background by the operating system, so you'll see different photos throughout the day without manual intervention.

Opening the Ente app also triggers a widget sync, which can update your widgets sooner.

### Widget not showing photos {#widget-not-showing-photos}

If your widget appears blank or isn't showing photos:

1. **Open the Ente app** and wait for it to sync completely
2. **Check your configuration** - ensure you have photos in the configured albums or people
3. **Verify storage** - make sure your device has enough storage for widget cache
4. **Remove and re-add the widget** to force a refresh
5. **Check background app refresh** - ensure Ente is allowed to refresh in the background in your device settings

If the People widget shows no options, make sure face recognition is enabled and has finished indexing your photos.

### What types of memories appear in the Memories widget? {#memories-widget-types}

The Memories widget can display three types of memories:

- **On This Day**: Photos from the same date in previous years
- **Past Years**: Memories from past years
- **Smart Memories**: AI-curated memorable moments

You can toggle which memory types appear by opening `Settings > Widgets > Memories widget`.

### Are widgets available on desktop or web? {#widgets-platform-availability}

No, home widgets are only available on mobile apps (iOS and Android). Desktop apps and web browsers do not support home screen widgets.

## Other Advanced Features

### Which keyboard shortcuts can I use in Ente Photos on web and desktop? {#keyboard-shortcuts}

| Shortcut           | Action                                                                |
| ------------------ | --------------------------------------------------------------------- |
| `Ctrl/Cmd + K`     | Focus search                                                          |
| `Ctrl/Cmd + click` | Add photos to a selection                                             |
| `Shift + click`    | Select a range of photos                                              |
| `Ctrl/Cmd + A`     | Select all photos in the current view                                 |
| `Delete`           | Move selected photos to Trash                                         |
| `L`                | Add the open photo or video to Favorites, or remove it from Favorites |
| `Up / Down arrow`  | Raise or lower the volume of the open video by 5%                     |

On Mac, use `Cmd`. On Windows and Linux, use `Ctrl`. Review your selection before pressing `Delete`.

### Can I access Ente from multiple browsers? {#multiple-browsers}

Yes! You can access Ente from any browser by going to [photos.ente.com](https://photos.ente.com) and logging in with your credentials.

Your data syncs across all browsers and devices where you're logged in.

### Does Ente have an API? {#api}

Ente does not currently have a public API for third-party integrations.

However, the CLI provides programmatic access to many features for advanced users. The CLI is open source, so you can also review or extend it for your specific needs.

### Can I self-host Ente? {#self-hosting}

Yes! Ente is open source and can be self-hosted. See our [self-hosting documentation](/self-hosting/) for complete setup instructions.

Note that these FAQs are primarily for Ente's cloud service. Self-hosting has additional considerations documented separately.

### How do I report bugs or request features? {#report-bugs}

You can:

1. **GitHub Issues**: Report bugs or request features on [GitHub](https://github.com/ente/ente/issues)
2. **Discord**: Join our [Discord community](https://ente.com/discord) for discussions
3. **Email**: Contact [support@ente.com](mailto:support@ente.com)

For security vulnerabilities, please email [security@ente.com](mailto:security@ente.com) directly.
