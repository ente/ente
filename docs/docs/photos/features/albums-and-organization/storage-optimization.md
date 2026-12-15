---
title: Storage optimization
description: Tools to optimize your storage usage in Ente Photos
---

# Storage optimization

Ente provides several tools to help you optimize your storage usage - both on your devices and in your Ente cloud storage. These are manual tools you can use to clean up and manage your photo library after backup.

## Free up device space

Once your photos are safely backed up to Ente, you can free up storage space on your phone by removing local copies. Your photos remain accessible in Ente and can be downloaded anytime you need them.

### How to free up space

**On mobile (iOS and Android):**

Open `Settings > Free up space > Free up device space`, review how much space will be freed, and confirm to delete backed-up photos from your device.

![Free up space menu on Ente Photos mobile with Trash, Free up device space, Old photos and Review options](https://docs-assets.ente.com/screenshots/phone-free-up-space-v1371.png){width=320px}

The app will delete all photos and videos that have been successfully backed up to Ente, leaving only photos that haven't been backed up yet.

### Important notes

**After freeing up space:**

- Your photos remain in Ente and can be viewed anytime
- Photos are automatically cached when you view them in the app
- On Android, **Free up device space** removes backed-up photos permanently from your device without moving them to trash
- On iOS, empty Apple Photos' **Recently Deleted** album to fully reclaim the space

**What gets deleted:**

- Only photos that are successfully backed up to Ente
- Local copies on your device's internal storage
- Photos from your device's camera roll and other backed-up albums

**What stays:**

- Photos not yet backed up (they'll be protected from deletion)
- All photos remain in Ente's cloud
- Any photos in albums you haven't selected for backup

### Re-downloading photos

When you free up space, photos are removed from your device but stay in Ente. To view a photo:

- Simply open it in the Ente app
- It will be automatically cached when you view it
- To download and view the photo in any other gallery
    - Long press the thumbnail and choose download option
    - Open the photo, choose the three dots at top right and choose download option.

## Review old photos

Go through your library month by month and decide what to keep.

**On mobile (iOS and Android):**

Open `Settings > Free up space > Old photos`, or tap **Review old photos** in What's New, and pick a month.

![Mobile: home with Settings menu (three bars) highlighted, then Free up space, then Old photos, then the Review old photos screen](https://docs-assets.ente.com/screenshots/phone-settings-free-up-old-photos-path-nc.png){width=560px}

For each photo, swipe right or tap the tick to **Keep** it, or swipe left or tap the bin to mark it for deletion. Tap **Undo** to bring back the last photo.

![Old photos review on Ente Photos mobile with the Delete (bin) button highlighted](https://docs-assets.ente.com/screenshots/phone-old-photos-mark-delete-callout.png){width=320px}

When you finish a month, review the items queued for deletion and tap **Free up space** to delete them. Nothing is deleted until you confirm.

Photos you delete from Ente this way move to Ente Trash, where you can restore them within 30 days. See [How do I restore deleted photos?](/photos/faq/albums-and-organization#restore-photos).

Review old photos is available when you are signed in.

## Manage device cache

Ente saves thumbnails and previews on your device so photos and videos open faster. You can review this storage under `Settings > Free up space > Manage device cache`.

![Mobile: home with Settings menu (three bars) highlighted, then Free up space, then Manage device cache, then the Manage device cache page](https://docs-assets.ente.com/screenshots/phone-settings-free-up-manage-device-cache-path-nc.png){width=560px}

Tap **Clear caches** to remove files that Ente can recreate. This does not remove files shown under **Pending sync** because Ente still needs them to finish your backup.

![Manage device cache screen with Clear caches on Ente Photos mobile](https://docs-assets.ente.com/screenshots/phone-manage-device-cache.png){width=320px}

Storage may grow during a large or interrupted backup. Learn [why backups need temporary space and how to reduce it](/photos/faq/backup-and-sync#backup-device-storage).

## Remove exact duplicates

If you have an existing library with duplicate photos across different albums, you can use the manual deduplication tool to keep only one copy while maintaining your album structure.

### How it works

The deduplication tool:

1. Scans your entire Ente library for exact duplicate files (same hash)
2. Keeps one copy of each unique file
3. Replaces duplicates with symlinks in all albums
4. Your album structure remains unchanged
5. Storage space consumed by duplicates is freed up

### Using the deduplication tool

**On mobile:**

Open `Settings > Free up space > Remove duplicates`, review the duplicates found, and confirm to remove them.

![Mobile: home with Settings menu (three bars) highlighted, then Free up space, then Duplicates, then the Deduplicate files page](https://docs-assets.ente.com/screenshots/phone-settings-free-up-duplicates-path-nc.png){width=560px}

**On desktop:**

Open `Settings > Free up space > Duplicates`, review the duplicates found, and click **Delete** to remove them. Each group shows the albums the copies are in; deselect any group you want to keep.

<div align="center">

![Duplicates review on Ente Photos desktop with copies grouped by album and the Delete 2 items button](https://docs-assets.ente.com/screenshots/desktop-deduplicate-files.png){width=720px}

</div>

### What happens during deduplication

- Exact duplicate files across all albums are identified
- Only one physical copy of each file is retained
- Symlinks (references) are created in all albums that had the duplicate
- Your photos remain visible in all their original albums
- Storage quota is reduced by the space occupied by removed duplicates

> [!NOTE]
>
> This tool only removes exact duplicates (same file hash). For similar but not identical photos, use the "Similar images" feature below.

## Remove similar images

Ente provides an ML-powered tool to find and remove photos that are similar but not exactly the same. This is useful if you've taken multiple shots of the same scene and want to keep only the best ones.

### How it works

The similar images feature:

1. Uses on-device machine learning to find visually similar photos
2. Groups similar photos together for review
3. Lets you choose which photos to keep and which to delete
4. Automatically manages symlinks to maintain album integrity
5. Works across all albums in your library

### Using the similar images tool

**On mobile:**

Open `Settings > Free up space > Similar images`, review each group of similar photos, choose which to keep and which to delete, and confirm your selections.

![Similar images results with grouped near-duplicates ready to delete on Ente Photos mobile](https://docs-assets.ente.com/screenshots/phone-similar-images.png){width=320px}

**On desktop:**

The "Similar images" feature is currently only available on mobile. Desktop only supports exact duplicate detection via `Settings > Free up space > Duplicates`.

### Album-linked similarity management

When removing similar images, Ente intelligently handles your albums:

- If you delete a photo that exists in multiple albums, Ente keeps it in those albums
- If you delete the only copy of a photo from an album, Ente automatically adds a symlink to one of the kept similar photos
- This ensures no album loses all its photos from a scene
- You can safely prune similar images without worrying about album structure

### Prerequisites

The similar images feature requires:

- Machine learning to be enabled (for detecting similar images)
- Photos to be indexed (happens automatically after enabling ML)
- Available on mobile and desktop apps

Learn more about [Machine learning](/photos/features/search-and-discovery/machine-learning).

## View large files

If you want to identify which photos and videos are consuming the most storage in your Ente cloud, the large files tool helps you find and review them. This is useful for freeing up storage quota by deleting or managing files you may not need.

### How it works

The large files feature:

1. Scans your entire Ente library for files larger than 10 MB
2. Sorts files by size (largest first)
3. Lets you filter by type: All, Photos, or Videos
4. Allows you to select and delete files to free up cloud storage

### Using the large files tool

**On mobile:**

Open `Settings > Free up space > Large files` to see your largest files sorted by size.

![Mobile: home with Settings menu (three bars) highlighted, then Free up space, then Large files, then the Large files page](https://docs-assets.ente.com/screenshots/phone-settings-free-up-large-files-path-nc.png){width=560px}

**On desktop:**

Open `Settings > Free up space > Large files` to see your largest files sorted by size.

![Large files highlighted under Free up space in Settings on Ente Photos web](https://docs-assets.ente.com/screenshots/web-free-up-large-files-callout.png){width=720px}

![Large files view on Ente Photos web with file sizes, the All, Photos, and Videos filters, and the Select all and Delete buttons](https://docs-assets.ente.com/screenshots/web-large-files.png){width=720px}

From here you can:

- Review which files are taking up the most space
- Filter by photos or videos using the filter chips at the top
- Select individual files or multiple files
- Delete selected files to free up your Ente storage quota

Deleting files moves them to Trash (recoverable for 30 days) before permanent deletion

### What counts as a large file

Files are shown if they:

- Are larger than 10 MB in size
- Have been uploaded to Ente
- Are owned by you (not shared files from others)

## Delete suggestions

If you participate in shared albums, album owners or admins may suggest that certain photos be deleted. These suggestions appear in your Delete Suggestions queue for you to review.

### What are delete suggestions?

When an album owner or admin wants to help curate a shared album, they can suggest that participants delete specific photos. This is common after group trips or events when someone helps filter out blurry, duplicate, or unwanted shots.

When a suggestion is made:

- The photo is removed from the shared album
- You receive a delete suggestion to review
- You decide whether to delete or keep the photo

### Reviewing delete suggestions

![Delete suggestions with a selected photo and Delete and Reject suggestions actions on Ente Photos mobile](https://docs-assets.ente.com/screenshots/phone-delete-suggestions-populated.png){width=320px}

**On mobile:**

Open `Settings > Free up space > Delete suggestions` to see photos that have been suggested for deletion.

For each suggestion, you can:

- **Accept**: Move the photo to Trash (can be recovered within 30 days)
- **Reject**: Keep the photo and dismiss the suggestion

### Why review suggestions?

Accepting suggestions helps you:

- Free up storage space
- Remove photos you might have forgotten about
- Keep your library clean based on feedback from album curators

Rejecting suggestions keeps the photo in your account. The photo was already removed from the shared album when the suggestion was made.

> [!NOTE]
>
> Delete suggestions is currently available on mobile apps only.

Learn more about [suggest deletion](/photos/features/sharing-and-collaboration/collaboration#suggest-deletion) in the collaboration guide.

## Understanding storage in Ente

**Cloud storage (your Ente quota):**

- This is the storage space in your Ente account
- Counted against your plan's storage limit (e.g., 100 GB, 1 TB)
- Use deduplication and similar images tools to optimize

**Device storage (your phone/computer):**

- This is the physical storage on your device
- Use "Free up space" to reclaim device storage
- Photos remain in Ente and can be re-downloaded anytime

**Ente Trash:**

- Items in trash count against your cloud storage quota
- Permanently delete items or empty trash to free up space
- Items are automatically deleted after 30 days

On Android 11 and newer, photos deleted from your device's gallery through Ente remain in Android's system trash until permanently deleted. They still take up space on your device during this time. Learn how to restore them or empty trash in the [Android Device Trash Guide](/photos/features/albums-and-organization/deleting#android-device-trash).

## Related topics

- [Backup overview](/photos/features/backup-and-sync/)
- [Duplicate detection during backup](/photos/features/backup-and-sync/duplicate-detection)
- [Machine learning](/photos/features/search-and-discovery/machine-learning)
- [Deleting photos](/photos/features/albums-and-organization/deleting)
- [Storage and Plans FAQ](/photos/faq/storage-and-plans)

## Related FAQs

- [How can I free up space on my device?](/photos/faq/albums-and-organization#free-up-device-space)
- [Will I lose my photos when freeing up device space?](/photos/faq/albums-and-organization#free-up-space-safe)
- [Can I choose which photos to delete from my device?](/photos/faq/albums-and-organization#selective-device-deletion)
- [How much space will I free up?](/photos/faq/albums-and-organization#how-much-space-freed)
- [Will new photos still backup automatically?](/photos/faq/albums-and-organization#backup-after-free-space)
- [How can I remove duplicate photos?](/photos/faq/albums-and-organization#remove-duplicates)
- [What's the difference between duplicates and similar images?](/photos/faq/albums-and-organization#duplicates-vs-similar)
- [Does removing duplicates affect automatic duplicate detection?](/photos/faq/albums-and-organization#manual-vs-auto-dedup)
- [How do I review delete suggestions?](/photos/faq/sharing-and-collaboration#review-delete-suggestions)
