---
title: Albums and Organization FAQ
description: Frequently asked questions about albums, slideshows, hiding, archiving, and deleting photos in Ente Photos
---

# Albums and Organization

## Albums {#albums-section}

### How do I change an album's cover or description? {#edit-album-details}

Open the album and select the three-dot menu, then **Edit details**. To change the cover, select the pencil icon on the current cover and choose a photo. You can also add or update the album description here. Save your changes when finished.

See the [Albums guide](/photos/features/albums-and-organization/albums) for steps on mobile, web, and desktop.

### Why does an album show a blank cover? {#album-cover-missing}

On mobile, an album in Ente shows its cover once at least one photo or video in it has been backed up. While its photos are still waiting to upload, the album can show a blank cover. The cover appears after the first item finishes uploading.

Albums under **On device** use the photos on your phone, so they show a cover without backup.

### How do I remove a photo from an album without deleting it? {#remove-from-album}

On mobile, open the album, long-press to select the photos and tap **Remove from album**. If you don't see it, swipe up on the action panel to show all actions. For a single photo, you can also open it, select **Info** from the three-dot menu and tap the remove button next to the album name under **Albums**.

Removing a photo from an album doesn't delete it from Ente. If you uploaded the photo and it was in no other album, it moves to your Uncategorized. A photo uploaded by another person won't appear in your Uncategorized. See [Remove a photo from an album on mobile](/photos/features/albums-and-organization/albums#remove-a-photo-from-an-album-on-mobile).

### Can I manually arrange photos and videos within an album? {#manual-album-order}

Ente does not currently support dragging photos and videos into a custom order within an album. To change the order using the options available in your app:

1. Open the album.
2. Open the three-dot menu.
3. Select **Sort** (**Sort by** on web and desktop) and choose an option.

### Can I sort my home timeline oldest first? {#timeline-sort}

No. The home timeline always shows your newest photos first, by the date each photo was taken. To see photos oldest first, open an album, open the three-dot menu, select **Sort** (**Sort by** on web and desktop) and choose **Oldest first**.

### Can I sort my albums by the date of the photos in them? {#sort-albums-list}

Not currently. You can change the order of the albums list, but not by the dates of the photos inside each album.

- **On mobile:** open the **Albums** tab, tap the menu button at the top and choose **Name** (A to Z or Z to A) or **Last updated**.
- **On web and desktop:** open the sort menu above your albums and choose **Name**, **Created** or **Updated**, then oldest or newest first.

Choose newest first under **Last updated** or **Updated** to put the albums you changed most recently at the top. To change the order of photos inside an album, see [Sort albums](/photos/features/albums-and-organization/albums#sort-albums).

### Can Ente albums be nested? {#nested-albums}

No, Ente albums cannot be nested currently. When you upload a nested folder structure using the "Separate albums" option, Ente will create a separate album for each nested folder, but these albums themselves will not be nested - they will all appear as top-level albums.

For example, if you have folders organized as `Photos/2024/Summer/Beach`, Ente will create separate albums but display them as a flat list rather than maintaining the hierarchical structure.

### What happens when I upload a nested folder structure? {#nested-folders}

When you upload a folder with nested subfolders using the desktop app, you'll see two options:

**Single album**: Creates one Ente album with the parent folder's name and syncs all files from all nested folders into this single album.

**Separate albums**: Creates separate albums for each nested folder. Only the leafmost folder name is used for the album name. For example, both `A/B/C/D/x.png` and `1/2/3/D/y.png` will be uploaded into the same Ente album named "D".

Note that in separate album mode:

- Only nested folders with at least one file will create an album
- Empty folders (or folders containing only other folders) will be ignored

### Can I sync a folder with multiple subfolders? {#sync-subfolders}

Yes! When you drag and drop a folder with multiple subfolders onto the desktop app, Ente will detect the structure and prompt you to choose between creating a single album or separate albums for each folder.

This works for:

- Drag and drop operations
- Upload selector
- [Watch folders](/photos/faq/backup-and-sync#watch-folders) setup

The app will intelligently handle the folder structure based on your preference.

### Why don't all photos from a new iOS album appear in the corresponding Ente album? {#ios-album-sync}

If you create a new album on your iOS device after the initial backup, the photos in that album may have already been uploaded to another album in Ente.

When you select multiple albums for backup, Ente prioritizes uploading each photo to the album with the fewest photos. This means a photo will only be uploaded once, even if it exists in multiple albums on your device.

**To fix this**: Open the "On Device" album in Ente, select all photos, and manually add them to the corresponding album in Ente.

### What happens if I reorganize my photos in the iOS Photos app after backing up? {#ios-reorganize}

Reorganizing photos in the iOS Photos app (e.g., moving photos to new albums) won't automatically reflect in Ente. You'll need to manually add those photos to the corresponding albums in Ente to maintain consistency.

This is because iOS doesn't notify apps when photos are moved between albums - apps only see when new photos are added to the device.

### How does Ente handle photos that are part of multiple iOS albums? {#multiple-ios-albums}

When you select multiple albums for backup, Ente prioritizes uploading each photo to the album with the fewest photos. This means a photo will only be uploaded once, even if it exists in multiple albums on your device. If you create new albums on your device after the initial backup, those photos may not appear in the corresponding Ente album if they were already uploaded to a different album.

### What is the best way to migrate Google Photos shared albums to Ente? {#google-photos-shared-albums}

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

## Gallery layout {#gallery-layout-section}

### How do I change the gallery layout? {#gallery-layout}

In the Ente Photos mobile app, you can show your photos as square tiles or in a mosaic layout that keeps each photo's original proportions.

1. Open `Settings > Appearance > Gallery`.
2. Under **Layout**, select **Square photos** or **Photos in original proportions**.

You can also pinch in or out on the gallery to switch layouts. Changing the layout only changes how photos are displayed. It does not crop or edit your photos.

### How do I change how many photos fit on my screen? {#gallery-photos-per-row}

In the Ente Photos mobile app, pinch in or out on the gallery. Pinch in to fit more, smaller photos on your screen, and pinch out to show fewer, larger photos. Pinching out past the largest square grid switches to the mosaic layout. Pinching also works while you are selecting photos.

To set this in Settings, open `Settings > Appearance > Gallery` and change **Photos per row**. This option appears only when **Square photos** is selected.

## Slideshows {#album-slideshows-section}

### What does Slideshow do? {#what-is-album-slideshow}

Slideshow plays the photos in an album one after another, full screen, on your device. It is especially useful on large screens such as tablets and computers, where you can leave an album playing like a photo frame.

### How do I start a slideshow from an album? {#start-album-slideshow}

Album slideshows are available in Ente Photos on iOS and Android for both Ente albums and **On device** albums. They are also available for Ente albums in the desktop app.

**On mobile:**

1. Open the **Albums** tab.
2. Open an Ente album.
3. Tap the play button on the album cover at the top of the album.

If you have scrolled down the album, you can instead tap the three dots in the top-right corner and select **Slideshow**.

**On desktop:**

1. Open an album.
2. Click the three dots in the top-right corner.
3. Click **Slideshow**.

### Can I create one slideshow from multiple albums? {#slideshow-multiple-albums}

On mobile, yes. Open the **Albums** tab. Press and hold an Ente album, then select the other albums. Tap **Slideshow** at the bottom of the screen.

You can select albums you own and albums shared with you.

On desktop, slideshows play photos from one open album; combining multiple albums is currently supported only on mobile.

### What can I change during a slideshow? {#album-slideshow-settings}

On mobile, tap the middle of the screen to show the controls. On desktop, move the pointer over the slideshow to show the controls. The controls also appear when you use the left or right arrow key to change photos or the Space bar to pause or resume. Then tap or click the settings button in the top-right corner. You can choose:

- **Time per photo:** 5, 10, 15, or 30 seconds; or 1, 5, or 10 minutes
- **Photo order:** In order or Shuffle
- **Background:** Blurred or Black

### How do I control a slideshow? {#control-album-slideshow}

Tap the left side of the screen to see the previous photo. Tap the right side to see the next photo. Tap the middle to show or hide the controls.

Tap pause to stop the slideshow or play to continue.

On desktop, you can also use the left and right arrow keys to move between photos, and the space bar to pause or resume.

### Which items appear in an album slideshow? {#album-slideshow-supported-items}

Slideshows show photos and Live Photos. Videos are not included.

### Can I use an album slideshow without an internet connection? {#album-slideshow-offline}

Yes, for photos that are already on your device. Ente needs an internet connection to download any photos stored only in Ente.

### Can I start a slideshow from On device albums or Gallery mode? {#album-slideshow-gallery-mode}

Yes. Open an **On device** album and tap the play button on the album cover. If you have scrolled down, tap the three dots in the top-right corner and select **Slideshow** instead. Because this works with device albums, you can also use it while browsing without an account in [Gallery mode](/photos/faq/gallery-mode).

### How do I view only my starred or Favorite photos? {#view-favorites}

Use the **Favorites** album. On mobile or desktop, open a photo and tap or click the **star** to add it to Favorites. Open **Albums** and open **Favorites** to see only those photos.

**Likes** (the heart on photos in shared albums and public links) are collaboration reactions. They are not a library filter. There is no way to filter your library to only photos you liked with the heart. See [Comments and Likes](/photos/features/sharing-and-collaboration/comments-and-likes).

### Do favorites from my phone's gallery app carry over to Ente? {#device-favorites}

No. Favorites you set in your phone's own gallery app, such as Samsung Gallery or Apple Photos, are not added to Ente's **Favorites** album when your photos back up. To favorite a photo in Ente, open it and tap the **star**.

If you're moving from Google Photos, Google Takeout can carry your Google Photos favorites over. See [Migrating from Google Photos](/photos/migration/from-google-photos/).

## Uncategorized

### What is the Uncategorized album? {#what-is-uncategorized}

Uncategorized is a special system album in Ente where photos are automatically placed when they don't belong to any other album. It acts as a catch-all location to prevent photos from being lost when they're removed from all regular albums.

Photos appear in Uncategorized when:

- You remove a photo from its last remaining album
- You delete an album but choose to keep the photos
- You delete a file from a [watched folder](/photos/faq/backup-and-sync#watch-folders) on desktop

You cannot choose Uncategorized as the destination for mobile automatic backup. Selected device folders back up to corresponding Ente albums. See [how mobile backup maps to albums](/photos/faq/backup-and-sync#automatic-backup).

Learn more in the [Uncategorized feature guide](/photos/features/albums-and-organization/uncategorized).

### Why can't I share the Uncategorized album? {#share-uncategorized-album}

Uncategorized is a special system album. You cannot share it using the regular album **Share** controls or create a public link for it.

If the recipient is on your family plan, you can share Uncategorized on mobile: open `Settings > Family`, select the family member, tap **Share albums**, select Uncategorized, and tap **Share**. It is always shared as Viewer. See [library sharing](/photos/features/sharing-and-collaboration/library-sharing#share-albums).

To share photos with someone outside your family plan or by public link on mobile:

1. If you need a new album, open **Albums > Ente** and tap **Create album**.
2. Open Uncategorized, select the photos, tap **Add to album**, and choose the album.
3. Open that album and tap **Share**. Enter the email address of someone with an Ente account, or create a public link for someone without one.

On web or desktop, select photos in Uncategorized and choose **Move** to put them in a regular album. Then open that album and use **Share**.

The photos may still appear in Uncategorized. [Clean Uncategorized](#clean-uncategorized) removes them from that section once they are also in an album you own.

### Why are photos appearing in Uncategorized? {#why-uncategorized}

Photos automatically move to Uncategorized in these situations:

**When you remove from last album**: If you remove a photo from the only album it belongs to, it goes to Uncategorized instead of being deleted.

**When deleting albums**: If you delete an album and choose "Keep photos", any photos that were exclusively in that album move to Uncategorized.

**When deleting from watched folders**: On desktop, if you delete a file from a folder being watched by Ente, the corresponding photo in Ente moves to Uncategorized (it's not permanently deleted).

> [!NOTE]
>
> Photos uploaded by others (from shared albums) do not go to Uncategorized when removed.

### If all my photos are in Uncategorized, how do I move them to resemble the local album structure I have on my device? {#move-uncategorized-to-albums}

If your photos are in Uncategorized instead of their original albums, you can reorganize them manually:

1. Open **On device**, go to an album, select all photos, and add them to the corresponding album in Ente.
2. Repeat for each album.
3. Open Uncategorized, tap the three dots menu, and select **Clean up Uncategorized**. This removes any photos from Uncategorized that now exist in another album.

Alternatively, if you have the original photos on your device, you can delete them from Uncategorized and re-upload them via **Backup folders** on mobile.

### How do I clean up Uncategorized items? {#clean-uncategorized}

To remove entries that are also in another album you own:

- **On mobile:** Open Uncategorized, tap the three-dot menu, and select **Clean Uncategorized**
- **On desktop:** Open Uncategorized and select the clean icon (broom)

Items that exist only in Uncategorized remain there.

To organize those remaining items on desktop:

1. Select the photos in Uncategorized and choose **Move** in the action bar
2. Choose the first destination album
3. Open that album and select the photos again
4. Choose **Add to album** for each additional destination, one at a time

On mobile, **Add to album** lets you select multiple destination albums. Adding a photo to another album does not require uploading the original again and does not use extra photo storage.

See [organizing Uncategorized photos](/photos/features/albums-and-organization/uncategorized#organize-uncategorized-photos) for details.

### Can I delete the Uncategorized album? {#delete-uncategorized}

No, you cannot delete the Uncategorized album itself because it's a system album. However, you can:

- Delete individual photos from Uncategorized
- Use "Clean Uncategorized" to remove photos that exist in other albums
- Empty it completely by deleting all photos within it

The Uncategorized album will always exist as a container for photos without other albums.

### Do photos in Uncategorized count against my storage? {#uncategorized-storage}

Yes, photos in Uncategorized count towards your storage quota just like photos in any other album. If you want to free up storage, you'll need to delete photos from Uncategorized (they'll move to Trash for 30 days before permanent deletion).

### Can I organize photos in Uncategorized? {#organize-uncategorized}

Yes! Photos in Uncategorized work just like photos in regular albums. You can:

- View them by date
- Search for them
- Add them to other albums (recommended to keep them organized)
- Delete them if you don't need them
- Share individual photos

The best practice is to periodically review Uncategorized and add photos to appropriate albums or delete ones you don't need.

### What happens if I add an Uncategorized photo to an album? {#add-from-uncategorized}

When you add a photo from Uncategorized to another album:

- The photo will appear in both the new album AND Uncategorized
- It will remain in Uncategorized unless you use "Clean Uncategorized"
- Running "Clean Uncategorized" will remove it from Uncategorized since it now exists in another album

This behavior ensures photos aren't accidentally lost.

### Why do some photos stay in Uncategorized after cleaning? {#photos-stay-uncategorized}

The "Clean Uncategorized" function only removes photos that exist in at least one other album that you own. Photos remain in Uncategorized if:

- They don't exist in any other album yet
- They only exist in albums shared by others (not albums you own)
- They were uploaded by others in collaborative albums

If you want these photos organized, manually add them to appropriate albums.

### Can I prevent photos from going to Uncategorized? {#prevent-uncategorized}

Not directly, but you can minimize it:

1. **Be careful when removing from albums**: Before removing a photo from an album, check if it exists in other albums
2. **Use "Delete album and photos" option**: When deleting albums, choose to delete photos too if you don't need them
3. **Organize regularly**: Ensure photos belong to at least one album before removing them from others
4. **For watched folders**: Keep files in watched folders or move them to another watched folder instead of deleting them

### How do I view Uncategorized photos? {#view-uncategorized}

**On mobile:**

- Open the Albums tab
- Tap on 'v' icon at the right.
- Tap on "Uncategorized"

**On web/desktop:**

- Click the hamburger menu (three lines) in the top left
- Select "Uncategorized"

The Uncategorized section shows all photos that aren't in any other album you own.

## Hide vs Archive {#hide-vs-archive}

### What's the difference between hiding and archiving? {#difference}

**Hiding** provides maximum privacy - hidden photos are completely removed from everywhere in the app (timeline, albums, search results) except the special "Hidden" section, which requires biometric authentication (FaceID/TouchID) or your device passcode to access.

**Archiving** is for decluttering - archived photos are only removed from your home timeline and memories, but still appear in albums and search results. No authentication is required to view archived items. Use archiving when you want to clean up your timeline (e.g., old screenshots) without completely hiding the content.

For detailed guides, see [Hide](/photos/features/albums-and-organization/hide) and [Archive](/photos/features/albums-and-organization/archive).

### Can I hide albums or photos that are shared with me? {#hide-shared}

You can hide an album shared with you, but you can't hide an individual photo shared with you since hiding of individual files only works for files you own.

If you just want photos shared by others, such as a partner or family member, out of your home gallery, turn on **Hide shared items from home gallery**. They stay in the shared albums. See [Why do photos shared by others appear in my main gallery?](/photos/faq/sharing-and-collaboration#shared-photos-in-gallery).

### Do archived photos appear in search results? {#archive-search}

Yes, archived photos still appear in search results and in their respective albums. Archiving only removes photos from your home timeline and memories section. If you want photos completely hidden from search results too, use the "Hide" feature instead of archiving.

### How do I hide photos in Ente? {#how-to-hide}

Open the photo, tap the three dots menu (overflow menu), and select "Hide" (the action with the eye icon). Hidden items will only be accessible from the special "Hidden" category at the bottom of the Albums screen, which requires biometric authentication to view.

> [!NOTE]
>
> Hidden items may still appear in "On device" albums within Ente as long as they're present in your native device gallery. Once you remove them from your device, they'll stop showing up there.

### Why does a photo appear in both Hidden and a hidden album? {#hidden-photo-in-album}

A photo may appear in both Hidden and a hidden album if you first add it to Hidden, then choose **Add to album**. It is the same photo in both views, not a duplicate. Deleting it from either view deletes it everywhere.

### How do I archive photos in Ente? {#how-to-archive}

Long press to select the photo(s) you want to archive, pull up the selection menu, then tap "Archive". To archive an entire album, open the album, tap the three dots menu, and select "Archive album". You can view archived content anytime by going to the "Archive" section (no authentication required).

### How do I unarchive photos or albums? {#how-to-unarchive}

Open the **Archive** section, select the photos and choose **Unarchive**. They return to your home timeline.

On mobile, **Unarchive** appears only when you select photos from the Archive section. If you select archived photos while viewing an album, the menu shows **Archive** instead.

To unarchive a whole album, open the album, tap the three dots menu and select **Unarchive** (**Unarchive album** on web).

### Can I hide an album's photos from my timeline? {#album-off-timeline}

Yes. Use **Archive album**, not Hide. Open the album, tap the three dots and select **Archive album**. The photos stay in the album and leave your home timeline. You can view them later in the **Archive** section. See [How do I archive photos in Ente?](#how-to-archive).

## Storage Management

### How can I free up space on my device? {#free-up-device-space}

Once your photos are backed up to Ente, you can safely delete them from your device to reclaim storage space:

**On mobile:**

Open `Settings > Backup > Free up space`, review the amount of space that will be freed, and confirm to delete backed-up photos from your device.

Your photos remain in Ente and will be automatically downloaded when you view them in the app.

Learn more in the [Storage optimization guide](/photos/features/albums-and-organization/storage-optimization).

### How can I remove duplicate photos from my library? {#remove-duplicates}

If you have exact duplicate files across different albums, you can use the manual deduplication tool:

**On mobile:**

Open `Settings > Backup > Free up space > Remove duplicates`, review the duplicates found, and confirm to remove them.

**On desktop:**

Open `Settings > Free up space > Duplicates`, review the duplicates found, and confirm to remove them.

This keeps one copy of each unique file and creates symlinks in all albums, freeing up storage while maintaining your album structure.

Learn more in the [Storage optimization guide](/photos/features/albums-and-organization/storage-optimization).

### How can I find and remove similar photos? {#remove-similar}

Ente's ML-powered similar images feature helps you find visually similar (but not identical) photos:

**On mobile:**

Open `Settings > Backup > Free up space > Similar images`, review each group of similar photos, choose which to keep and which to delete, and confirm your selections.

**On desktop:**

Desktop doesn't have a "Similar images" feature. Use the mobile app for AI-powered similar image detection.

Ente intelligently manages symlinks to ensure no album loses all photos from a scene.

Learn more in the [Storage optimization guide](/photos/features/albums-and-organization/storage-optimization).

### How does Ente decide which photo to keep in a similar photos group? {#similar-photos-selection-criteria}

When you review a similar photos group, Ente auto-selects every file except one for deletion, in this order:

1. **Favorited status**: A photo you've marked Favorite is always kept and never auto-selected for deletion, regardless of size.
2. **File size**: Among the rest, the largest file is kept. Smaller ones are auto-selected for deletion.
3. **Filename**: Used only as a tiebreaker when two files are the exact same size.

> [!NOTE]
>
> This compares file size only, not resolution or EXIF completeness. These usually line up with size, but not always - a heavily-compressed high-resolution photo can be smaller than a lightly-compressed low-resolution one.

### Will I lose my photos when freeing up device space? {#free-up-space-safe}

No! Freeing up device space only removes local copies from your device. All photos remain safely stored in Ente's encrypted cloud and can be viewed or re-downloaded anytime.

### Can I choose which photos to delete from my device? {#selective-device-deletion}

Currently, the "Free up space" feature removes all backed-up photos at once. To delete only some photos from your device, first [check that each one is backed up](/photos/faq/backup-and-sync#check-backup-status). Then select them in Ente, tap the trash icon and choose **Delete from device**. They stay in Ente. If a photo has not backed up yet, deleting it from the device removes its only copy. If you use iCloud Photos, deleting from the device also removes the photo from your synced Apple library and other devices. See [How do I delete a photo from Ente but keep it on my phone?](#delete-from-ente-only).

### How much space will I free up? {#how-much-space-freed}

The app will show you the exact amount before you confirm. This is typically the total size of all backed-up photos and videos on your device.

### Will new photos still backup automatically after freeing up space? {#backup-after-free-space}

Yes! After freeing up space, new photos you take will continue to backup automatically to Ente.

### What's the difference between duplicates and similar images? {#duplicates-vs-similar}

- **Duplicates**: Exact same file (identical hash) - automatically detected during upload
- **Exact duplicates tool**: Finds and removes exact duplicates across your entire library
- **Similar images**: Visually similar but not identical photos - uses ML to detect

Learn more in [Storage optimization](/photos/features/albums-and-organization/storage-optimization).

### Does removing duplicates affect automatic duplicate detection? {#manual-vs-auto-dedup}

No. Automatic duplicate detection during upload continues to work regardless of whether you use the manual deduplication tool.

Learn more about [Duplicate detection during backup](/photos/features/backup-and-sync/duplicate-detection).

## Trash and Deletion {#trash}

### How do I delete photos in Ente? {#delete-photos}

When you delete a photo or video from your Ente account, it's moved to Trash rather than being permanently deleted immediately.

**On mobile:**

- Long press to select the photo(s) you want to delete
- Tap the trash icon in the action bar
- Choose where to delete it from (see [below](#delete-from-ente-only))

On Android 11 and newer, photos deleted from your device's gallery through Ente move to Android's system trash. You can restore them from the **Device** tab in Trash, even if they were never backed up.

**On web/desktop:**

- Select the photo(s) you want to delete
- Click the trash icon or press the Delete key
- Confirm the deletion

Photos deleted from your Ente account remain in Trash for 30 days before being permanently deleted automatically.

Learn more in the [deletion feature guide](/photos/features/albums-and-organization/deleting).

### How do I delete a photo from Ente but keep it on my phone? {#delete-from-ente-only}

On mobile, select the photo and tap the trash icon. For a photo that is on your phone and backed up, Ente asks where to delete it from:

- **Delete from Ente**: moves it to Ente's Trash and keeps the copy on your phone (and in iCloud Photos or Google Photos, if you use them)
- **Delete from device**: removes the copy on your phone and keeps it in Ente
- **Delete from both**: removes it from your phone and moves it to Ente's Trash

On iPhone with iCloud Photos, both choices that delete from the device also remove the photo from your synced Apple library and other devices.

If you ticked **Set as my default choice**, Ente shows only that option next time. Tap **More options** to pick a different one.

If the photo is only in Ente and is no longer on your phone, **Delete from Ente** is the only option.

If Ente only offers **Delete from device** and warns that the item isn't backed up, the photo hasn't uploaded to Ente yet, so it exists only on your phone. On iPhone, your phone may then warn that it will be deleted from iCloud and all your devices. Cancel if you want to keep it, and let the photo back up first.

### How do I restore deleted photos? {#restore-photos}

If you accidentally deleted photos from your Ente account, you can restore them from Trash within 30 days:

**On mobile:**

- Open the Albums tab
- Tap on 'v' icon at the right.
- Tap **Trash**, then select **Ente** if both tabs are shown
- Select the photos you want to restore
- Tap the "Restore" button

To restore photos deleted from your device on Android 11 and newer, select **Device** in Trash instead. Learn more about [Android Device Trash](/photos/features/albums-and-organization/deleting#android-device-trash).

**On web/desktop:**

- Click **Albums** in the navigation rail and select **Trash**
- Select the items to restore
- Click the **Restore** button (clock icon) in the selection bar

Restored photos will be moved to an album of choice.

### How do I select all items in Ente Trash on mobile? {#select-all-ente-trash}

The **All** option appears after you select one item.

1. Open **Albums**, then open **Trash**. Choose **Ente** if you see both Ente and Device tabs.
2. Select one item in Trash.
3. Tap **All**.

### If I restore several photos from Trash, will they return to their original albums? {#bulk-restore-original-albums}

No. You can restore several photos together, but Ente moves the selection to an album you choose. It does not automatically return each photo to its previous album.

If the photos came from different albums, restore them in separate groups and choose the right album for each group. If a photo was in more than one album, add it back to the other albums after restoring it. Photos in Ente Trash can be restored within 30 days.

### How do I permanently delete photos or empty trash? {#empty-trash}

To free up storage space immediately, you can permanently delete items from trash. If the **Ente** and **Device** tabs are shown, select the trash you want to empty first:

**To empty all trash:**

- Open Trash
- Click/tap "Empty trash" or the trash icon
- Confirm that you want to permanently delete all items

**To delete specific items:**

- Open Trash
- Select the items you want to permanently delete
- Choose "Delete permanently" from the menu
- Confirm the action

> [!WARNING]
>
> Permanently deleted items cannot be recovered.

### Can I recover files after 30 days in trash? {#recover-after-30-days}

Files in Ente Trash are permanently deleted after 30 days and cannot be recovered. For Android's system trash, check the recovery time shown on each photo.

Restore any photos you want to keep before their recovery period ends.

### Does trash count against my storage? {#trash-storage}

Items in Ente Trash count toward your Ente storage quota. Photos in Android's system trash use storage on your device. To free up Ente storage, you can:

- Manually empty your trash
- Permanently delete specific items
- Wait for automatic deletion after 30 days

Once files are permanently deleted (either manually or after 30 days), the storage space will be freed up and reflected in your account.

### What happens when I delete an album? {#delete-album}

When you delete an album in Ente, you'll be given two options:

1. **Delete album and keep photos**: The album is removed, but photos that were exclusively in that album are moved to the [Uncategorized](#uncategorized) section. Photos that exist in other albums remain there.

2. **Delete album and photos**: Both the album and all photos in it are moved to Trash. Photos will be permanently deleted after 30 days unless restored.

### Can I delete photos that are shared with me? {#delete-shared-photos}

You can remove shared photos from your view, but you cannot permanently delete photos that someone else owns. Only the owner of the photo can permanently delete it from Ente.

If someone has shared an album with you and you want to stop seeing it, you can leave the shared album or archive it instead.

### Do deleted photos on my device also delete from Ente? {#device-deletion-sync}

No. If you delete a photo from your device's native photos app, it will **not** be automatically deleted from Ente. This is by design for two reasons:

1. **Safety**: Prevents accidental loss of your backed-up photos
2. **Platform restrictions**: iOS and Android don't allow apps to automatically delete users' photos without manual confirmation

If you want to delete a photo from Ente, you must do it manually within the Ente app.

### What happens to deleted photos in collaborative albums? {#collaborative-deletion}

In collaborative albums, deletion permissions depend on your role:

- **If you're a viewer**: You cannot delete any photos from the album.
- **If you're a collaborator**: You can only delete photos that you uploaded. When you delete a photo you uploaded, it goes to your trash.
- **If you're an admin**: You can remove any photo from the album (including photos uploaded by others), but you can only permanently delete photos you own. Other participants' photos will be removed from the album but remain in their accounts. You can also [suggest deletion](/photos/faq/sharing-and-collaboration#suggest-deletion) for photos owned by others.
- **If you're the album owner**: You have all admin permissions, plus you can manage link settings and delete the album.

When a participant leaves or is removed from a shared album, any photos they uploaded are also removed from that album.

### Can I recover photos after deleting my account? {#recover-after-account-deletion}

If you deleted your Ente account by mistake, you can recover it within 7 days using the link in the confirmation email. After 7 days, your data (including photos in trash) is permanently deleted and cannot be recovered. See [I deleted my account by mistake. Can I get it back?](/photos/faq/security-and-privacy#recover-deleted-account).

Before deleting your account, make sure to:

1. [Export your photos](/photos/faq/advanced-features#export) if you want to keep them
2. Restore any photos from trash that you want to keep
3. Save any important albums or shared content

### How do I delete multiple photos at once? {#bulk-delete}

**On mobile:**

- Long press on the first photo to enter selection mode
- Tap additional photos to select them (or tap "Select all")
- Tap the trash icon in the action bar
- Confirm deletion

**On web/desktop:**

- Click the first photo
- Hold Shift and click the last photo to select a range (or Ctrl/Cmd+A for all)
- Press Delete key or click the trash icon
- Confirm deletion

Photos deleted from your Ente account will be moved to Trash together.

### Why can't I delete some photos? {#cannot-delete}

You may not be able to delete photos if:

- They are owned by someone else who shared them with you
- You don't have permission (you're a viewer or collaborator trying to delete others' photos)
- There's a sync issue - try refreshing or restarting the app

If you're an admin or owner and want to remove photos that others uploaded, you can remove them from the album or use [suggest deletion](/photos/faq/sharing-and-collaboration#suggest-deletion).

If you still can't delete photos you own, contact [support@ente.com](mailto:support@ente.com).

### How is Uncategorized different from Trash? {#uncategorized-vs-trash}

**Uncategorized** is for photos that aren't in any regular album but are still active in your library:

- Photos are fully accessible and searchable
- They count towards storage
- They won't be automatically deleted
- You can add them to albums anytime

**Trash** is for photos you've intentionally deleted:

- Photos are scheduled for permanent deletion after 30 days
- They're hidden from normal views (except Trash folder)
- They count towards storage until permanently deleted
- You can restore them within 30 days

## iOS Album Backup and Organization {#ios-album-backup}

### Why don't all photos from a new iOS album appear in the corresponding Ente album? {#ios-new-album}

If you create a new album on your device after the initial backup, the photos in that album may have already been uploaded to another album in Ente. To fix this, go to the "On Device" album in Ente, select all photos, and manually add them to the corresponding album in Ente.
