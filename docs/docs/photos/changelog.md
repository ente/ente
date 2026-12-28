---
title: Ente Photos - Changelog
description: Release notes of recent updates to Ente Photos mobile and desktop apps
---

# Changelog - Ente Photos

A short summary list of changes to the Ente Photos mobile and desktop apps. For a more descriptive list with screenshots and blog post links, see the [news](https://ente.com/news).

## v1.3.73 (mobile) - Dec 2026

- Added Then & now, Year in a flash and One day to Memories.
- Share memory now leads with a private link, with Originals and Video side by side below it.
- Sharing a memory starts with all items selected.
- Photos and portrait videos in Memories now fill the screen where they can, and photos move gently towards the people in them.
- Memories have handwritten opening titles, and exported videos show the title and the selected dates from the first frame.
- Memory Lane now matches the rest of Memories.
- See backup progress and the latest backed-up photo in the home screen’s app bar.
- Fixed Android backups getting stuck on some photos when direct file access is denied, by falling back to Android’s MediaStore reader.
- Fixed an issue on Android where backup could look stuck instead of showing the “Allow full photo access” banner with steps to resume.
- Fixed a case where backup could get stuck if a photo was removed from the device during upload.
- Fixed uploads starting when a member has space left but the family plan has too little space for the file.
- Added a map button to locations, next to the slideshow button.
- Updated the app icons to the new e design.
- Archived albums are now treated like hidden albums for notifications about likes, comments, replies and new photos.
- Fixed crop and rotate in the photo editor taking several seconds to open on some phones.
- Fixed the order of photos in Guest view when dragging backwards across rows.
- Made signup more reliable on unstable connections.
- Fixed an issue opening the Change password screen after signing in.
- Fixed an issue where Photos tried to show notifications after you turned them off.
- Fixed an issue where Photos tried to schedule memory reminders when notifications were turned off.
- Fixed an issue where Photos tried to schedule ritual reminders when notifications were turned off.
- Removed "Continue without an account" from the welcome screen. Gallery mode keeps working if you already use it.

## v2.0.1 (desktop) - Dec 2026

- Added support for importing Apple Photos folders with XMP sidecars, preserving dates, locations, and captions.
- Added the option to select and ignore multiple people at once in the People tab.
- Added Back buttons to the Duplicates and Large files screens.
- Fixed excessive CPU usage and log growth. - @VanshajPoonia
- Reduced memory use when uploading large files.
- Fixed notifications covering buttons in dialogs.
- Disabled the built-in update check in Flatpak builds. - @RajatX24
- Updated download notifications to close automatically after successful downloads.
- Added the option to resend an email code after 30 seconds.
- Reduced memory use when grouping faces in large libraries. - @Sabari-Vasan-SM
- Fixed available storage in Settings for family plan members.
- Added a right-click menu for people with quick actions such as Ignore.
- Added post-quantum encryption to sharing and other flows.
- Updated referral details to show usable storage only when a cap applies.
- Fixed an issue where previously rejected faces remained hidden even after accepting a person suggestion.
- Added "Require approval" for guest uploads via public album links.
- Fixed participant details staying stale when reopening the sharing drawer. - @y9ndra
- Added Up and Down arrow key shortcuts to adjust video volume in 5% steps. - @y9ndra

## v1.3.72 (mobile) - Dec 2026

- Redesigned the map: jump to a country or city, pull up the photos in view, and go to the nearest photos when there are none.
- Added picture in picture for videos on Android.
- Added picture in picture for videos on iOS.
- Added post-quantum encryption to sharing and other flows.
- Added "Require approval" for public album links, so the album owner and admins can review guest uploads before they appear in the album.
- Improved upload review with automatic batch approval and a separate review of photos queued for rejection.
- Redesigned the rows in Backup status to show each file's progress, failure or completion more clearly.
- Redesigned What's new as a full-screen story with short demos of the main changes.
- Simplified sign-up. Enter your email first, then set your password after you verify it.
- Added a screen that shows your own photos while Ente gets them ready for the first time. The optional "How did you hear about Ente?" question moved here from sign-up.
- See upload progress when contributing photos and videos to a shared album.
- See download progress when attaching cloud videos from Ente’s Android photo picker.
- Added help for subscription plans, billing, and discounts.
- Redesigned the photo access screen shown when you continue without an account.
- Made "Free up device space" much faster on Android 11+ and fixed it getting stuck on "Loading..." when deleting large batches.
- Improved HEIC viewing for Android devices.
- Large JPEG photos now open faster in the viewer.
- Faster first import of large photo libraries, and faster handling of big changes to device albums. (@Wraient)
- Speed up syncing changes to existing photos in large albums. (@Wraient)
- Backing up large videos now uses much less memory, and running out of storage stops the upload with an error instead of leaving it stuck. (@Wraient)
- Reduced local database lock stalls during sync for large photo libraries.
- Photo selection actions now swipe a set at a time, and their sheet moves faster.
- Selecting text in a photo now hides the viewer controls, so text near the edges is easy to select.
- Ignore swipes that start in the system gesture zones, so the back and home gestures do not also change the photo, open the details sheet, or switch tabs.
- Fixed large uploads encrypting the file again, and filling up device storage, when the storage provider discards a partially uploaded file.
- Fixed backup uploads getting stuck after a preparation or cleanup failure.
- Backup now pauses and shows the low device storage prompt when local database writes run out of space.
- Downloads now report low device storage properly if decryption runs out of space.
- Stopped retrying photos moved to Android's system trash during backup.
- Fixed a flash that turned thumbnails gray as uploads finished in Backup status.
- Fixed local photo thumbnails and face crops occasionally staying blank when requested simultaneously.
- Counted wrong app-lock PIN and password tries inside the app towards the lock-out.
- Fixed the app-lock countdown after returning from the background.
- Fixed App Lock forgetting its PIN or password after restarting Photos in Local Gallery.
- Fixed the review shield staying out of date after turning album approval on or off.
- Kept the review screen visible while guest uploads loaded and added a retry when loading failed.
- Fixed a cut-off message when adding photos to a public album.
- Fixed Share missing for album admins when selecting albums in the Albums tab.
- Fixed the settings menu opening on its own after you log out and sign in again.
- Fixed a blank screen when swiping down on a trackpad to close a photo on iPad.

## v2.0.0 (desktop) - Nov 2026

- Added a Feed for shared photos, likes, and comments.
- Refreshed the album cover picker and added covers to album and person headers.
- Create albums directly from the sidebar. 
- Added filename sorting within albums.
- Open maps from albums and click a place to see its photos.
- Added searchable album overviews with filters, shortcuts, and back navigation.
- Refreshed the album-sharing dialogs and panels.
- Updated the password authentication dialog to match the new album dialog.
- Fixed caption compatibility when importing and exporting photos.
- Added a date scrubber to jump through the All view.
- Fixed dates and times not following the selected app language. - @y9ndra
- Clarified download errors and fixed incomplete streamed downloads being reported as finished.
- File downloads, ZIP downloads, and desktop saves now show progress based on bytes transferred.
- Protected photos in hidden albums during duplicate cleanup.
- Switched the desktop app to Electron’s built-in protocol handler.
- Upload directly into empty albums and delete empty albums in bulk from their overview.
- Clarified the message for expired sign-in attempts.
- Fixed export folder names for albums with special characters. - @Sriram-PR
- Refreshed family invitations, member actions, and storage-limit controls.
- Updated video processing to FFmpeg 9.0.2, with native Windows ARM64 support.
- Fixed video preview generation when temporary folder paths contain spaces.
- Added "(Ignored)" labels for ignored people in File Info.
- Refreshed the file info and EXIF panes with island styling and clearer controls.
- Updated person ordering in File Info to match the mobile app.
- Improved date detection in filenames with sequence numbers. (@laurenspriem)
- Use earlier file creation dates as a fallback for desktop imports.
- Improved gallery loading placeholders and refreshed the welcome screen.
- Redesigned photo search with a keyboard shortcut and suggestions and results grouped by category.
- Simplified the Hidden and Archive overviews.
- Fixed issues with edited photo locations.
- Filter photos by multiple people.
- Added a collapsible navigation rail.
- Stacked notifications to prevent overlap.
- Fixed the window opening off-screen when the display it was last on is no longer connected. - @y9ndra
- Added a prompt to enable machine learning when opening People.
- Added a searchable People overview with more detected faces and refreshed face-naming and suggestion dialogs.
- Redesigned the photo editor with a larger preview and updated controls.
- Added photo editor filter presets with thumbnail previews and full-resolution exports.
- Added a searchable Places view with photo covers for locations and refreshed the map tools.
- Redesigned the plan picker in sign-up and Settings, with clearer monthly and yearly pricing.
- Fixed prefix searches matching inside words.
- Manage public links in the new Links view, including passwords, sharing settings, and covers.
- Prevented saving recovery keys before they finish loading.
- Made album and photo selection controls fit narrow windows.
- Fixed searches for Sunday or midnight not showing a date suggestion. - @y9ndra
- Redesigned Settings with a two-panel layout.
- Added search to Settings.
- Clarified the storage-limit error when favoriting a shared photo.
- Fixed Shift selection getting stuck after switching windows. - @adnanadil377
- Renamed “Faster uploads” to “Smart routing.”
- Refreshed the Large Files and Duplicates review screens.
- Added support for Tatar translations.
- Restricted access to temporary media files.
- Added a transparency grid background for photos in viewer (@mohdsultan18).
- Fixed failed uploads being shown as skipped and highlighted failures in red.
- Upload progress reaches 100% when the upload finishes.
- Disabled viewer shortcuts while the album picker is open.
- Redesigned the photo viewer and refreshed its dialogs.
- Fixed the wrong photo appearing after moving an item to Trash.
- Fixed viewer crashes when uploads change the gallery.
- Fixed manual uploads being cancelled when a new file appeared in a watched folder.
- Add volume slider to web video player controls (@mohdsultan18)

## v1.3.71 (mobile) - Nov 2026

- **Review old photos, reclaim space.** Signed-in users can swipe through their gallery month by month and mark photos for deletion. Open **Old photos** from **Settings → Free up space** or jump straight in from What’s New.
- **Revamped the Android photo picker.** Browse your gallery, search, and open albums when attaching photos or videos in another app. This works in Local Gallery too. Signed-in users can select Ente and device media together when the other app allows multiple attachments.
- Added filename sorting for photos and videos in albums.
- Added Indonesian and Swedish language support.
- Improved trip memories with better trip names, fewer repeats, and day trips shown around their anniversaries.
- Reduced loading when opening the photo editor and fixed Original cropping to preserve the photo’s proportions.
- Fixed editing backed-up photos and videos when the original is no longer on the device.
- Improved upload retries on unreliable connections and fixed backups pausing when the phone reports Wi-Fi and mobile data together.
- Fixed manually added videos failing to upload when automatic video backup is off.
- Fixed the upload button staying hidden after sync and the viewer toolbar failing to refresh after an upload.
- Clarified the Backup mode prompt and renamed Faster uploads to Smart routing.
- Made more photo actions available in the scrolling selection row and smoothed the transition to the expanded menu.
- Made the swipe to open Settings smoother.
- Improved Similar Images matching between new and older photos and kept near-identical shots together.
- Fixed blank People covers after sign-in, face suggestions that failed to refresh after sync, and rejected faces reappearing in groups.
- Fixed missing face thumbnails for some very high-resolution photos.
- Fixed photos disappearing from the location view after narrowing and then widening its radius.
- Fixed deleted device items holding up Local Gallery indexing on Android 12 and newer when Ente has full media access.
- Added a swipe-down gesture to close Memory Lane when opened from the home screen.
- Improved alphabetical sorting for accented names and capture-date detection in filenames with a sequence number before the date.
- Improved screen reader labels and announcements in search, photo menus, and other controls.
- Corrected translations for account recovery, sharing, backup status, and deletion warnings.
- Extended the location-data reminder to videos shared into Ente from other apps.
- On iOS, downloaded videos keep the capture date shown in Ente, and repeat download taps during a save avoid duplicate copies.
- On iOS, photos and videos shared into Ente stay available for retry after storage or plan limits interrupt backup.
- Fixed iOS sign-in to self-hosted servers that use a private certificate authority trusted by the device.
- The Security screen now confirms your two-factor status before allowing changes. Self-hosted servers that omit this status show Retry.
- Passkey recovery now directs you to support when recovery is unavailable. Legacy contact setup uses the same contact identity shown during verification.

## v1.3.70 (mobile) - Nov 2026

- Made backup checks faster for libraries with many folders and reduced repeated album refreshes during backup.
- Added a shortcut to the gallery’s Layout menu to show or hide photos shared with you.
- Photo selection shortcuts now scroll in one row. Pull up to see the full menu.
- Fixed cases where removing photos from the wrong person failed or an earlier correction was lost.
- Fixed deleted people lingering in the People list until the app restarted.
- Improved date matching in memories and fixed photos appearing out of order in shorter memories.
- Fixed an issue on iOS where opening Ente after a background launch could skip the PIN or password lock.
- Added a clearer message when a password sign-in attempt expires.
- Improved on-device indexing for large JPEG XL photos and limited memory use when opening malformed Live Photos.
- Made plan selection consistent between onboarding and subscription settings, and clarified what paid plans include in Ente Locker.
- Animated the illustrations for empty album searches, Trash, Archive, and Links.
- Fixed ML-related crashes on Mali GPUs

## v1.3.69 (mobile) - Nov 2026

- Fixed photo viewer and text recognition reliability on Android.

## v1.3.68 (mobile) - Nov 2026

- Fixed crashes during on-device photo processing.

## v1.3.67 (mobile) - Oct 2026

- Upgraded Flutter to 3.47.8
- Refreshed onboarding, account recovery, and subscription screens.
- Updated gallery headers for device albums, locations, people, and Discover collections, with smoother album-opening transitions.
- Added a new photo picker with date-based selection and previews of selected photos and videos.
- Improved the Add more sheet with a selected-photo count and scrolling while selecting.
- Unified album and person selection sheets.
- Added link sharing for Memory Lanes opened from the home screen.
- Made the Memory Lane slider easier to use.
- Made the gallery scrollbar easier to grab and kept it visible longer.
- The gallery now returns to the last viewed photo when closing the viewer.
- Reduced unnecessary thumbnail downloads when changing gallery layouts.
- Pinned albums now appear first in Archive and Shared.
- Backup mode is now offered on iOS with 50 or more pending files.
- Improved recovery when photo access is denied during Local Gallery setup.
- Added a reminder that photos shared from other apps may not include location information.
- Strengthened Guest view by preventing captions and external navigation from opening other screens.
- Improved privacy by redacting sensitive callback data from logs and keeping account credentials out of video-preview storage uploads.
- Fixed a startup crash on affected older iOS versions.
- Improved push notification registration on iOS.
- Fixed the photo editor getting stuck when opening crop and rotate before a photo finishes loading.
- Fixed incorrect aspect ratios for newly uploaded videos on Android.
- Fixed missing gallery date labels after returning from the background.
- Fixed face suggestions remaining stale after deleting or hiding photos.
- Fixed the Save Changes button becoming inaccessible when editing album details with the keyboard open.
- Fixed removed public links remaining visible in the links list.
- Fixed Similar Images failing when a photo’s file size is unavailable.
- Restored missing translations and improved interface copy.

## v1.7.31 (desktop) - Oct 2026

- Updated TLS certificate verification to reject compromised eMudhra certificates.

## v1.3.66 (mobile) - Oct 2026

- Added a mosaic gallery layout that shows photos in their original proportions.
- Pinch in or out to switch gallery layouts and choose how many photos fit on your screen, including when selecting photos.
- Add text to photos with a choice of fonts, colors, backgrounds, and alignment.
- You can now straighten tilted photos.
- Select text, stickers, and drawings to duplicate or delete them.
- Updated photo adjustments with Tint and corrected Fade. Removed Sharpness and Luminance.
- Redesigned albums with larger covers and quick slideshow and map buttons.
- Refreshed album options and photo-selection menus.
- Added Memory Lane to the home screen.
- Made preparing photos and videos for upload faster.
- Added Korean language support.
- Updated maps with rounded photo markers and clearer photo counts.
- Videos opened from other apps now support double-tap seeking and press-and-hold 2× playback.
- Replaced Chewie with the Native/MediaKit player for videos opened from other apps.
- Choose between sharing a copy and sharing a link from the photo viewer.
- Made album participants’ roles clearer and their sharing options easier to access.
- Added notifications when your first curated memories are ready.
- Improved screen reader support for checkboxes.
- Refreshed setup screens, empty Feed and Albums screens, and the logout confirmation.
- Smoothed transitions between the gallery and photo viewer.
- Fixed missing editor tools after cancelling an edit and improved the visibility of status and navigation icons in light and dark themes.
- Fixed Photos, Videos, and Live Photos filters showing empty results in hidden albums.
- Fixed overflowing album names in photo details, flickering people filters, and missing sharing recipients.
- Fixed errors when viewing photo details with invalid exposure times.
- Fixed the missing map back button when no photos have location information.
- Fixed memories continuing to play behind the What’s New sheet.
- Removed the Feed tab from Local Gallery.
- Migrated machine-learning model downloads to the Rust assets crate.
- Improved translations for sharing, account recovery, storage cleanup, and onboarding.

## v1.7.30 (desktop) - Oct 2026

- Added slideshows for albums.
- Updated All People to match the All Albums design - @vijayadithyanpj
- Added a confirmation before closing file info with an unsaved description.
- Fixed the photo viewer showing the wrong image after changing a photo's date.
- Removed the redundant three-dot menu from Hidden items and moved the download button to the right - @vijayadithyanpj
- Updated image processing on Windows and Linux with security and reliability fixes.
- Fixed OpenStreetMap tiles not loading for some self-hosted users - @Himanshucodess
- Improved desktop previews for RAF, ORF, PEF, NRW, and SRW camera RAW photos in Linux and Windows
- Fixed TB storage usage rounding.
- Preserve HDR gain maps in Ultra HDR JPEG thumbnails generated on Windows and Linux.
- Fixed the "View logs" button hanging on Linux instead of dismissing once the file manager opened - @aswinpradeepc
- Added download progress and a retry option when loading photos and videos in the viewer.
- Fixed low-resolution videos appearing too small in the viewer.

## v1.3.65 (mobile) - Oct 2026

- Redesigned album sharing and made sharing with multiple people faster.
- Improved sharing suggestions, contact scrolling, and empty states. Fixed recipient removal during animations and prevented searches with no matches from collapsing the sharing sheet.
- Improved album link settings with clearer labels and grouped options.
- Refreshed the Add person picker and fixed overflowing name labels.
- Added the option to remove photos from albums, quick links, and Favorites directly from the file info sheet.
- Updated the keyboard to use sentence capitalization when naming a new album.
- Improved the album picker layout while searching with the keyboard open.
- Fixed album auto-add missing photos after first setup or when person matches become available during sync, including background sync with local indexing disabled.
- Kept the loading dialog visible until album auto-add finishes updating.
- Fixed date handling in On This Day and birthday Memories around year changes and daylight saving transitions.
- Fixed face previews failing to load when local photo files become unavailable.
- Fixed search getting stuck after a failed search.
- Fixed menu colors not updating when switching between light and dark themes.
- Removed the favorite action when viewing photos through public links.
- Fixed family setup for self-hosted accounts.
- Fixed duplicate shared photos appearing on the map after being favorited.
- Improved app responsiveness while backing up videos.
- Improved Uncategorized cleanup feedback and loading.

## v1.3.64 (mobile) - Sep 2026

- Added a thumbnail filmstrip for quickly previewing and navigating nearby photos and videos in the gallery viewer.
- Added support for sharing photos from person pages.
- Set photos as your home screen, lock screen, or both wallpapers on Android, with a preview to adjust the crop.
- Added press and hold 2x playback for videos (@fosszil)
- Gallery scrolling performance improvements.
- Made back buttons easier to tap without changing their appearance or spacing.
- Fixed device storage buildup caused by temporary Live Photo videos left behind during backup on iOS.
- Create albums from unmatched album searches.
- Added Slideshow to on-device albums.
- Added longer slideshow duration options.
- Show archived albums in Albums search results.
- Show person-aware avatars in the file details "Added by" row when the uploader resolves to a person.
- Updated the People menu to match the current Photos interface.
- Updated the person cover photo picker to match the current Photos interface.
- Updated the person picker app bar and sort menu, and fixed overflowing person names.
- Fixed uploaded photos appearing as not uploaded after signing back in on iOS.
- Fixed panoramas appearing upside down on some Android devices.
- Fixed image and video viewer status bar styles. (@r4khul)
- Show load errors for Referrals and Cast sessions.

## v1.7.29 (desktop) - Sep 2026

- New accounts now select storage plan before entering their gallery.
- Fixed invalid aperture values appearing as NaN in file info.
- Added support for moving photos between hidden albums.
- Fix hidden album quick link visibility.
- Improved desktop title bars to follow the selected theme on Windows and Linux.
- Fixed Home and End key navigation in the search bar.
- Improved video streaming security by keeping auth tokens out of stream URLs.
- Added a processed percentage under Streamable videos in Preferences.
- Fixed the duplicate Empty Trash action and disabled it while photos are selected.

## v1.3.63 (mobile) - Sep 2026

- Added Library Sharing for automatically sharing current and future albums with family members.
- Added album descriptions, including on shared links. The “Ente” album filter now includes albums shared with you, and shared and received albums can be archived and restored.
- Added album slideshows, with controls for slide duration, photo order, and background style.
- On Android 11 and newer, device photos deleted through Ente now move to the system trash and can be recovered from the app.
- Edited photos now retain key camera, date, and location details. JPEGs also retain their original quality when only rotated or flipped.
- Added music and audio controls to memories.
- Improved Search with country names in the app language and each country’s native languages, more accurate city matching, better result ordering, and faster performance on large libraries.
- Added a “You” uploader filter and fixed duplicate “Someone” entries in the Uploaded by filter.
- Backup Status now shows per-file progress, large multipart uploads are more reliable, and large uploads use less memory.
- Added Backup mode on iOS to keep Ente awake and dim the display during large backups.
- Made Free Up Space more reliable on Android.
- Improved performance across Map, timeline loading, and Smart Memories for large libraries. Also fixed week grouping and reduced memory spikes when Search and Gallery load very large libraries.
- Improved timeline scrolling performance for large galleries. (@r4khul)
- Improved processing of large on-device photo libraries on Android and reduced unnecessary home-gallery reloads.
- Fixed smart albums not automatically adding newly recognized people and improved the reliability of People changes after startup.
- Fixed downloading images without file extensions, newly captured photos failing to open on Android, and incorrectly rotated photos in Android home screen widgets.
- Fixed edited photos sometimes not syncing after their originals were fetched.
- Added five-second double-tap seeking for videos. (@r4khul)
- Added a menu option to control video playback speed. (@r4khul)
- Improved video-editing reliability, including exports with mismatched audio and video durations.
- Double tapping to zoom will zoom into the tapped area now rather than towards the center of the photo.
- Fixed multiple photos animating when closing the full-screen viewer. (@r4khul)
- Reordered the selection menu and updated the share icon. (@r4khul)
- Prevented page swiping while albums are selected. (@r4khul)
- Fixed the image-editor tune slider showing an active track at the neutral position. (@r4khul)
- Made the support email easier to find and copy when reporting an issue.
- Redesigned the referral screen.
- Improved handling of network disconnections in the payment screen. (@r4khul)
- Fixed clipping and error handling in the billing questions widget. (@r4khul)
- Improved coordination between foreground and background machine-learning processing and fixed cleanup of downloaded machine-learning models.

## v1.7.28 (desktop) - Sep 2026

- Improved the account deletion flow with clearer steps and a summary of the data that will be deleted.
- Added search when assigning names to people.
- Added support for adding photos to hidden albums.
- Add album description to gallery.
- Added a unified album details dialog for editing album names, descriptions, and cover photos.
- Improved the authentication UI for Ente Photos.
- Fixed CollectionMapDialog resetting after returning to the desktop app.
- Added search for photos without location information.
- Added functionality for sharing and applying referral codes.
- Revamped the All Albums UI with filters for quick links, received albums, and shared albums, also added an option to delete all empty albums.
- Use the shared rust ML code for indexing
- Enable CoreML on MacOS and WebGPU on Linux and Windows
- Fixed incorrect capture times for videos whose metadata stores creation time in UTC.

## v1.3.61 (mobile) - Aug 2026

- Fixed remote photos not loading on older self-hosted Ente servers.

## v1.3.60 (mobile) - Aug 2026

- Improved Cast device discovery on Android and added automatic Cast pairing on iOS.
- Improved handling of device out-of-storage errors.
- Made the favorite icon's stroke width consistent with the rest of the icon set.
- Fixed cropped panoramas sometimes opening blank (@agarwalrahul2702).
- Tapping an unconfigured home screen widget now opens its customization screen (@r4khul).
- Improved app lock screens and fixed password setup edge cases.
- Made panoramic photos open faster and improved panning, zooming, and motion controls.
- Fixed uploading photos to multiple albums at once (@nuit-dhiver).
- Fixed the no-op when a user tries to enable notifications from Settings → Notifications after denying permission.
- Improved photo viewer responsiveness while swiping through photos.
- Fixed picking SD card media from Ente in other Android apps (@wangwillian0).
- Added Traditional Chinese as a selectable language.
- Adjusted SVG icon sizing in the video editor bottom bar for better visibility (@r4khul).
- Added a mute button to the video player that remembers your preference. (@r4khul).
- Fix a black screen flash while loading videos on Android. This issue only affected video stream playback.

## v1.7.27 (desktop) - Jul 2026

- Added Close button to the download notification toast.
- Fix ML indexing and search getting stuck when the library contains very large images.
- Harden IPC boundary between the renderer and main process.
- Hide archived albums from the main Gallery album bar.
- Choose whether to import Google Photos favourites into Ente's favourite album.
- Fix the File Info panel closing after saving caption edits.
- Manage your family plan directly within the app.
- Upgrade to MUI v9.
- Redesigned stop-upload confirmation dialog.
- Redesigned upload completion dialog.
- Redesigned upload progress with completed, skipped, and failed file tracking.
- Review photo, video, and album counts before uploading.
- Search for people by name in the Add a person dialog.
- Fix shared file action menus to show only available actions.
- Show hidden album presence in the File Info panel.
- Import or skip partner-shared photos during Google Photos Takeout.

## v1.3.59 (mobile) - Jul 2026

- Comment and react to shared memories.
- Choose which photos and videos are included before creating a shared memory link.
- Redesigned the photo viewer and info sheet for a cleaner, more readable experience.
- Added support for saving contact names and profile photos.
- Removed indirect connections from Contacts.
- Redesigned the Family plan dashboard.
- Improved backup reliability and progress updates.
- Improved thumbnail and file download reliability.
- Reduced background processing while browsing photos for smoother swiping.
- Improved handling of photos and videos with incomplete metadata.
- Reduced cache buildup by clearing caches more effectively during ML indexing.
- Improved text detection and text selection reliability and performance.
- Fixed app bar titles being truncated when **Bold Text** is enabled.
- Fixed syncing edited iOS photos after local gallery changes.
- Fixed the **"No text detected"** message appearing unexpectedly when opening some photos.
- Fixed crashes when leaving screens, closing dialogs, or switching app state during background work.

## v1.3.58 (mobile) - Jul 2026

* Added support for casting albums to multiple screens and managing active cast sessions.
* Improved the account deletion flow with clearer impact details and confirmation.
* Simplified delete confirmations into a single prompt that remembers the last selected option.
* Clear cached images and videos from device storage during logout and automatic cache cleanup.
* Fixed backup folder selection when switching from the local gallery to an account.
* Reduced storage growth on iOS by deleting temporary photo copies after machine-learning processing.
* Show smaller detected people groups in Search when larger groups are unavailable.

## v1.7.26 (desktop) - Jul 2026

- Fix machine learning features failing to load.

## v1.7.25 (desktop) - Jun 2026

- Reduce desktop app package size by excluding unused ONNX Runtime native binaries.
- Sign shipped Windows native modules and DLLs.
- Make the upload dialog draggable.
- Import Google Takeout favourites into Favourite Album.
- Navigate files keeping the File Info opened using Alt/Option + Arrow Keys
- Use Google Takeout metadata titles when naming imported folders.
- Update the Archive section to show only archived albums on the top bar.
- Fix link icon visibility for albums shared with people and a public link. By @yashs33244.
- Show files skipped during upload (hidden files and unreadable zips) in the upload progress.
- Support Traditional Chinese and Urdu translations.
- Update to Electron 42.

## v1.3.57 (mobile) - Jun 2026

- Redesigned the Search tab with improved spacing, previews, empty states, and keyboard handling.
- Improved Albums with Shared/Received filters, refreshed empty states, and better add-to-album flows.
- Fixed a bug in bulk file downloads and improved backup album selection.
- Added skipped backup file reasons, such as “Deleted from Ente”.
- Preserved draft comments when closing and reopening the photo comment panel.
- Polished app lock, login/signup, gallery, trash, and warning screens.

## v1.3.56 (mobile) - Jun 2026

- Update to media_kit v1.2.2 to fix app crashing on using media_kit video player.
- Add album title tooltips, fix album sorting labels, and consistent typography.
- Fixed album widgets repeatedly showing the same cached photos from selected albums.
- Fixed JPEG export artifacts in the image editor.
- Use app bar from new design on galleries.
- Stopped repeatedly retrying Apple Photos items that cannot be downloaded from iCloud during backup.
- Migrated remaining sharing calls from `Share` to `SharePlus`.

## v1.7.24 (desktop) - May 2026

- Upload files to shared albums
- Add shared files to your albums
- Add shared files to shared albums
- Favorite files in shared albums
- Indicator for shared files in map view

## v1.3.54 (mobile) - Jun 2026

- New design system
- Improved albums navigation
- Feed gets its own tab
- Bulk ignore faces from photo info
- Better OCR animations
- Faster file downloads
- Faster face thumbnail generation
- Fixed ML lookup failures for large offline galleries
- Fixed video edit delete navigation
- Fixed upload dates for files with ISO-like metadata timestamps
- Fixed grey screen after single-memory delete or favorite actions
- Better file-picker support for selecting photos in other Android apps

## v1.3.44 (mobile) - May 2026

- Added support for selecting photos in 3rd party apps
- Added support to review photos directly from camera apps
- Fixed issue with HEIC photos rendering
- Improvements in gallery scrolling performance

## v1.3.40 (mobile) - May 2026

- Faster Memories loading
- Memory lane improvements
- New QR Codes section in Discovery
- Photos loading improvements
- Better handling of high resolution images
- Fixed widget showing hidden photos

## v1.7.23 (desktop) - May 2026

- All People dialogs shows entire face clusters
- Public Albums app separated from Photos app
- Faster and Light-weight public albums
- Memory and Memory Lane links
- Improvements (Public albums, file viewer, metadata preservation on editing, and more)

## v1.3.36 (mobile) - Apr 2026

- Memories improvements
- View other family members
- Better OCR selection
- Fix dedupe cleanup progress percentage display
- Fix app going blank on iOS after deleting all empty albums
- Home gallery bug fixes

## v1.3.32 (mobile) - Apr 2026

- Memory Lane
- Share any memory or Memory Lane as a link
- Long press to detect QR codes in photos
- Long press to select text in photos
- Bug fixes and performance improvements

## v1.7.22 (desktop) - Mar 2026

- App lock
- Better people list experience (bigger view with search)
- Various bug fixes (map view tiles, etc)

## v1.3.28 (mobile) - Mar 2026

- Fix app getting stuck on splash screen
- Bug fixes and performance improvements

## v1.3.24 (mobile) - Mar 2026

- Fix app getting stuck on splash screen

## v1.3.22 (mobile) - Mar 2026

- Gallery mode to use Ente Photos without an account
- New shared albums card in feed
- Shared albums and shared photos notifications redirect to feed
- Friendlier help & support page
- Better people suggestions in person overview
- Bug fixes and performance improvements

## v1.7.21 (desktop) - Feb 2026

- Masonry layout for public albums
- Quick links
- Full viewer experience for single-photo/video links
- Update album cover
- Public album improvements
- Catalan language support

## v1.3.16 (mobile) - Feb 2026

- Fix broken map view

## v1.3.15 (mobile) - Feb 2026

- Faster search and discovery
- See shared photos in feed
- Fix window controls hiding app UI on iPadOS
- Ignore already named persons
- Fix iOS video player crash
- Fix pinch to zoom opening info sheet on video
- Refresh security toggles with latest account state (2FA + email verification)
- Fix file picker galleries getting clipped on wider screens
- More collage layouts

## v1.3.13 (mobile) - Feb 2026

- Cleanup hidden files in non-hidden albums
- Delete hidden files from device
- Hide shared albums
- Search in device albums

## v1.3.10 (mobile) - Feb 2026

- Notifications for likes and comments
- Support for hidden rituals
- Better upload reliability

## v1.7.18 (desktop) - Jan 2026

- Hide shared albums
- Right click context menu for photos
- Cleanup large files
- Fix search bar losing focus on last backspace
- Hide empty favorites album from albums bar
- Cleanup uncategorized photos
- Hide favorites from album selector dialogs
- Show current album in album selector for upload flow
- Sort albums when uploading, adding, moving photos
- Select all memories in gallery and albums view
- Edit location of photos and videos
- More sorting options of albums lists
- Improved UI for login and sign-up pages
- Improved map view rendering logic
- Upload directly to hidden albums

## v1.3.7 (mobile) - Jan 2026

- Settings screen redesign
- Search within settings
- Faster search tab loading
- Search bar moved to top
- Results screen redesign
- Search within discovery, location, file type sections
- Allow admin and album owner to delete comments
- Pinch to zoom on video
- View all ignored persons
- Better merge flow
- Search and custom sort on people page
- Consistent sorting of contacts
- Preview images for unsupported image formats
- Swap photos and tap to replace in collage creator
- Performance improvement on file info sheet
- Fix for music pausing when opening the app
- Fix for swipe to select issue on Samsung S devices
- Fix for splash screen issue after backup restore
- Fix for gallery issues on tablets and landscape mode
- Fix for uncategorised page not updating after move

## v1.3.0 (mobile) - Jan 2026

- Likes and comments
- Admin role for albums
- Video streaming improvements

## v1.7.17 (desktop) - Dec 2025

- Map view.
- Manually tag people in photos.
- Album admins can now remove photos added by collaborators.
- Viewers and collaborators can see and copy public links.
- Free users can now create public links (device limit of 5).

## v1.2.31 (mobile) - Dec 2025

- Rituals
- Manually tag people
- Public links for everyone
- Shared albums pinning
- New favorite icon

## v1.2.28 (mobile) - Dec 2025

- Ability to pin people
- Hide people from memories
- Fresh QR code designs for links
- Performance improvements on Rewind
- Setting to disable Swipe to Select

## v1.7.16 (desktop) - Nov 2025

- Support Greek translations.
- Ability to terminate sessions on other devices.
- Quick access for search: Ctrl/Cmd + K.
- Search now shows settings.
- Ability to pin people.
- Ability to add a photo to an album from the photo viewer menu.

## v1.2.20 (mobile) - Nov 2025

- Move Add button to top in Albums, Contacts, and Location Tags screens for easier access
- Add full scrollable overview of people in the person edit page for easier merging of people
- Enable select all functionality in shared album date headers
- Update "Send Link" feature to share only link text instead of image
- Improve the scroll position behavior in the similar images page
- Fix OCR for HEIC files on Android
- Fix continuous loading in map view when no images have location data

## v1.2.18 (mobile) - Nov 2025

- **Jump to date** - See surrounding photos for any photo by selecting the jump to date option in the file's info pane.

- **Faster video editor** - Video editor was revamped to both drastically improve its speed when editing larger videos, and also improve the UX.

## v1.2.15 (mobile) - Oct 2025

- **OCR! Select text in photos** - Ente will detect if a photo or screenshot has an text and show you a button to enter text selection mode. Each line of text can be individually selected.
- **Swipe to select** - Use the swipe gesture to quickly select photos in your gallery. Works great with one handed use, without needing to lift up your finger!
- **New memories** - "Playful kids", "Winter adventures", "Neon nights", and more.
- Support for landscape layout in the app's main gallery.
- Show persons without any associated photos instead of filtering them out.
- Improve video aspect detection when shared from external apps.

## v1.7.15 (desktop) - Oct 2025

- Search functionality for album selection dialogs.
- Quicker way to create new albums.
- New layouts for public albums - grouped, continuous and trip.
- Custom domain support for public album sharing.
- Support Czech translations.

## v1.2.11 (mobile) - Oct 2025

- **Map view for your trips** - Choose between grouped, continuous, or trip (map-based) layouts when sharing albums.
- **Embed albums** - Embed your albums in your own website, blog, photography portfolio. Ente takes care of hosting!
- **Shared albums in widgets** - Home screen widgets now supports albums that have been shared with you.
- Quality of life wins - Add photos to albums from file viewer. Album level guest view option.
- Sharing improvements - Share public links using a QR code. Customize the ability to join albums from links you share.
