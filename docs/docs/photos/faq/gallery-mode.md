---
title: Gallery Mode FAQ
description: Frequently asked questions about using Ente Photos in gallery mode without an account
---

# Gallery Mode

## Getting Started {#getting-started}

### How do I use Ente without creating an account? {#use-without-account}

On the welcome screen, tap **Continue without account**. Grant photo library access when prompted. You can now browse your device photos, use face recognition, magic search, and other on-device features without signing up.

### Why don't I see the "Continue without account" button? {#no-offline-button}

The gallery mode option is controlled by a feature flag. If you don't see the button, make sure you're running the latest version of Ente Photos. If it still doesn't appear, the feature may not be available in your region yet.

### What permissions does Ente need in gallery mode? {#offline-permissions}

Ente needs access to your photo library to display your photos. On iOS, grant "Allow access to all photos" for the best experience. On Android, grant media/photo access. No network permissions are needed since gallery mode doesn't upload anything.

## Features {#features}

### Can I restore photos I deleted on Android? {#gallery-mode-android-recovery}

On Android 11 and newer, photos and videos deleted from the gallery move to Android's system trash. Open **Albums**, tap the trash icon, select the photos, and tap **Restore**. Each photo shows how many days remain before permanent deletion.

On Android 10 and older, deleting photos from your device is permanent. Learn more about [Android Device Trash](/photos/features/albums-and-organization/deleting#android-device-trash).

### Does face recognition work without an account? {#offline-face-recognition}

Yes. Face recognition runs entirely on your device in gallery mode. Enable it from the banner on the Search tab or from `Settings > Machine learning`. All processing happens locally -- no data leaves your phone.

### Can I name people in gallery mode? {#offline-name-people}

No. In gallery mode, Ente groups similar faces on your device, but you can't give a group a name. When you open a face group, Ente asks you to sign up to tag them. Naming people needs an Ente account.

Face groups made in gallery mode are not kept after you sign up. See [Will I lose my photos or ML data when I sign up?](#data-preserved-on-signup)

### Does magic search work without an account? {#offline-magic-search}

Yes. Natural language search (magic search) also runs on-device. After enabling ML, Ente indexes your photos locally so you can search using descriptions like "beach sunset" or "birthday cake".

### Can I use the map view in gallery mode? {#offline-map}

Yes. If your photos contain location metadata, enable map view from `Settings > Map`. The map displays photo locations using the GPS data embedded in your photos.

### Do memories work in gallery mode? {#offline-memories}

Yes. Memories appear at the top of the home gallery based on photos from past years on your device.

### Can I favorite photos in gallery mode? {#offline-favorites}

No. Favorites is an Ente cloud album and requires an account. In gallery mode, you can browse and view all your device photos but cannot organize them into Ente albums.

### Can I share photos from gallery mode? {#offline-sharing}

You can share individual photos to other apps using the standard share sheet (share button in the viewer). However, Ente's album sharing, collaborative albums, and public links require an account.

### Can I archive or hide photos in gallery mode? {#offline-archive-hide}

No. Archive and Hide are part of your Ente library, so they need an account. In gallery mode you can browse and view the photos on your device, but you cannot archive or hide them. Learn more about [what works in gallery mode](/photos/getting-started/gallery-mode).

### Why are my home widgets empty in gallery mode? {#offline-widgets}

The Albums and People home widgets need an account. In gallery mode there are no Ente albums or synced people to choose from, so the album picker stays empty. Sign up to use them. Your device photos stay on your device; see [Will I lose my photos or ML data when I sign up?](#data-preserved-on-signup).

## Signing Up {#signing-up}

### How do I create an account from gallery mode? {#create-account-from-offline}

There are three places to sign up:

1. Tap the **Get started** banner at the top of the home gallery
2. Tap the **Enable backup** prompt in the Albums tab
3. Open **Settings** and tap the sign-in card at the top

### Will I lose my photos or ML data when I sign up? {#data-preserved-on-signup}

Your photos stay on your device. Signing up doesn't delete or upload anything until you choose folders to back up.

Face recognition and magic search results from gallery mode are not carried over. Once you're signed in, machine learning runs only on photos backed up to Ente, so People and magic search can look empty until your photos upload and are indexed.

To get them back, choose your folders in `Settings > Backup > Backed up folders` and keep machine learning turned on. See [Will signed-in machine learning include photos I have not backed up?](#signed-in-indexing-scope)

### Why did People disappear after I signed up? {#people-gone-after-signup}

People (face groups) built in gallery mode are not kept after you sign up. See [Will I lose my photos or ML data when I sign up?](#data-preserved-on-signup).

### Will signed-in machine learning include photos I have not backed up? {#signed-in-indexing-scope}

While signed in, face recognition and Magic search index photos backed up to Ente. Local photos that have not been backed up are not automatically included, even if you can see them in the device gallery.

Gallery Mode provides local-photo indexing in the mobile app while signed out. There is currently no combined mode that indexes both an Ente library and unbacked local photos while signed in. See [which photos are indexed](/photos/features/search-and-discovery/machine-learning#which-photos-are-indexed).

### Can I go back to gallery mode after signing up? {#return-to-offline}

Once you sign in to an Ente account, the app operates in signed-in mode. To return to gallery mode, you would need to sign out.

## Troubleshooting {#troubleshooting}

### My photos aren't showing up in gallery mode {#photos-not-showing-offline}

1. Check that Ente has photo library access in your device's system settings
2. On iOS, confirm you granted **Allow access to all photos** (not "Selected photos")
3. Wait for the initial scan to complete -- check the status bar at the top of the gallery
4. Close and reopen Ente to trigger a fresh scan

### ML indexing seems slow {#slow-ml-indexing}

On-device ML processing can take time, especially for large libraries. Keep the app open and charging for faster processing. The ML progress banner on the Search tab shows current progress.

### The app uses a lot of battery {#battery-usage-offline}

ML indexing is processor-intensive. Once initial indexing completes, battery usage returns to normal. To pause indexing, disable ML from `Settings > Machine learning`.
