---
title: Search and Discovery FAQ
description: Frequently asked questions about finding photos using map, face recognition, and search in Ente Photos
---

# Search and Discovery

## General Search

### How do I view only photos, videos or Live Photos? {#filter-by-file-type}

On mobile, open **Search** and scroll to **File types**. Select **Photos**, **Videos**, or **Live** to view that type. You can also select a file extension, such as **JPG** or **MP4**.

These shortcuts search your library. They do not change an album's contents.

On web and desktop, type the file extension without the dot, for example **dng** or **heic**, in search and choose the file name result.

## Map View

### Why doesn't the map show all my photos? {#missing-photos}

Photos appear on the map only if they have GPS location data embedded in their metadata. Photos may not appear on the map if:

- They were taken without location services enabled
- Location data was stripped during export/transfer
- They were screenshots or downloaded images (which typically don't have location data)
- They were taken on devices with GPS disabled

You can manually add location data to photos that don't have it. See [Metadata and Editing FAQ](/photos/faq/metadata-and-editing#add-location).

### Is my location data sent to Ente servers? {#privacy}

No. Your location data is end-to-end encrypted, just like your photos. When you view photos on the map, the map view uses the encrypted location coordinates stored with your photos.

Ente's servers cannot see:

- Where your photos were taken
- Your location tags
- Map view usage

All location-based searches happen locally on your device. Learn more in our [Security and Privacy FAQ](/photos/faq/security-and-privacy).

### Can I view all albums on the map at once? {#all-albums}

Yes! By default, the map view shows photos from all your albums. You can also:

- View a specific album on the map by opening that album and selecting "Map" from the menu
- Filter the map view by date range
- Zoom in to see photos from specific locations

### How do I access the map view? {#access-map}

**On mobile:**

1. Tap the search icon at the bottom right
2. Tap the globe icon (Your map) in the location section
3. Explore your photos on the map

**From an album:**

- Open an album with photos
- On mobile, tap the map button on the album cover, or, after scrolling down, tap the three dots menu and select **Map**
- On web and desktop, click the three dots menu on the right of the album header and select **Map**. For Favorites, click the globe button instead.
- View only that album's photos on the map

Learn more in the [Map and location guide](/photos/features/search-and-discovery/map-and-location).

### Why does the Map setting turn back on? {#map-turns-back-on}

Opening a map view turns Map back on so the view can load. On mobile, this happens when you open the map from Search or an album. On web and desktop, it happens when you open an album's map. If you want to keep Map off, avoid opening these map views. If you opened one, turn Map off again in Settings on mobile, or in **Preferences > Map** on web and desktop.

## Location Tags

### How are location tags different from map view? {#location-tags-vs-map}

**Map view** shows photos based on GPS coordinates embedded in the photo's metadata. It displays all photos that have location data.

**Location tags** are custom labels you create to organize photos by location. You can:

- Create tags like "Home", "Office", "Paris Trip"
- Define a center point and radius
- Search for photos within that area
- Tag photos that don't have GPS data

Location tags are useful for:

- Organizing photos from places you visit frequently
- Finding photos from a general area (not just exact GPS points)
- Tagging photos that don't have GPS coordinates

Learn more about [Map and location](/photos/features/search-and-discovery/map-and-location).

### How do I create location tags? {#create-location-tags}

**From a photo:**

1. Open a photo
2. Tap the overflow menu (⋮) and select **Info**
3. Select "Add Location"
4. Enter the location name and define a radius

**From the search tab:**

1. Open the search tab
2. Click "Add new" in the location tags section
3. Select a photo as the center point
4. Enter the location name and define a radius

The app will automatically cluster photos falling within that radius under your specified location tag.

### Are my location tags encrypted? {#location-tags-encryption}

Yes! Location tags are stored end-to-end encrypted, just like your photos. When you create a location tag, all the location data (coordinates, radius, and tag name) is encrypted on your device before being synced.

Ente's servers cannot see your location tags or where your photos were taken.

### Why does my photo show the wrong place name, and can I change it? {#change-place-name}

Ente Photos chooses the place name automatically from the photo's GPS coordinates, using the nearest place in its location data. You cannot change this automatic name.

To group photos under a name of your choice, [create a location tag](#create-location-tags). On mobile, open a photo taken there, tap the overflow menu (⋮), select **Info**, then **Add Location**. Enter a name and set a radius. Photos within that radius, including new ones, are grouped under that location tag.

## Machine Learning and Face Recognition

### What happens if I enable Machine Learning but turn off local processing? {#ml-local-processing-off}

Machine Learning enables features like face recognition and magic search.

Local processing controls whether the current device performs the indexing work itself. When local processing is on, the device downloads photos, runs the ML models, and builds indexes locally.

Local processing describes where the indexing work happens. While signed in, face recognition and Magic search index photos backed up to Ente. A photo being visible in the device gallery does not make it eligible for signed-in indexing if it has not been backed up.

If local processing is turned off, that device skips the heavy work and can instead use indexes created by another device, such as your desktop.

This can be useful on phones with low memory or limited performance.

Learn more in the [Machine learning guide](/photos/features/search-and-discovery/machine-learning#the-indexing-process).

### Why doesn't search work for me? {#search-not-working}

If you're searching for objects (like "food", "car", "dog") or trying to find faces but nothing appears, you likely need to enable **Machine Learning (ML)**.

⚠️ **Machine Learning is OFF by default** and must be manually enabled.

**What ML enables:**

- Face recognition and grouping
- Magic search (search by objects, scenes, colors)
- Advanced photo indexing

**Where to enable ML:**

**On mobile:**

Open `Settings > Machine learning` and toggle ON face recognition and magic search.

**On desktop:**

Open `Settings > Preferences > Machine learning` and toggle ON face recognition and magic search.

**Important limitations:**

- ❌ ML does NOT work on photos.ente.com (web browser)
- ✅ ML only works on desktop and mobile apps
- Initial indexing can take time depending on library size

### Why aren't faces appearing on mobile even though ML is fully indexed on desktop? {#faces-not-syncing-to-mobile}

If ML indexing shows 100% on desktop but faces aren't showing up on your mobile app, try clearing the app's cache and storage, then log back in and allow a few minutes for the face data to sync.

**On Android:**

Open device `Settings > Apps > Ente Photos > Storage`, then tap **Clear cache** and **Clear storage**. Log back in and wait a few minutes.

**On iOS:**

Delete and reinstall the app, then log back in and wait a few minutes.

Faces should start appearing shortly after logging back in.

### Why is the People section empty even though Machine Learning shows 100%? {#people-section-empty}

If Machine Learning shows 100% on both Android and Desktop, the People section should normally populate shortly after.

Try these steps first:

1. Refresh the desktop app using `Ctrl + F`
2. Log out and log back in
3. Check if People start showing up

If the People section is still empty, please [send logs](/photos/faq/troubleshooting#sharing-logs) from your desktop app so we can investigate further.

### Why do some people in my People section show letters instead of face thumbnails? {#face-thumbnails-show-letters}

The letter placeholders are a fallback the app shows when it can't load the face thumbnail for someone yet. This often happens after adding new photos, when the app still needs to generate the thumbnails and download the original photos it needs.

Try the following:

1. Force-quit and reopen the Ente app.
2. Open the People section and leave it on screen for a few minutes, with the app in the foreground and your device on WiFi. This gives the app a chance to generate the thumbnails and download the originals.
3. If the thumbnails are still letters after 10-15 minutes, force-quit and reopen once more.

The faces should gradually reappear as the app catches up.

### How do I enable face recognition? {#enable-face-recognition}

Face recognition requires enabling **Machine Learning** first:

**On mobile:**

Open `Settings > Machine learning`, enable "Face recognition", and wait for indexing to complete.

**On desktop:**

Open `Settings > Preferences > Machine learning`, enable "Face recognition", and monitor indexing progress in the app.

**After enabling:**

- The app downloads and indexes your photos locally
- Progress is shown as a percentage (e.g., "Indexing... 45%")
- Faster on WiFi and desktop computers
- Once complete, faces are grouped automatically

**Troubleshooting:**

- If stuck at 100% but faces don't appear, try disabling and re-enabling ML
- Make sure you're using the desktop or mobile app, NOT photos.ente.com
- Check that indexing has actually completed (not just showing 100%)

Learn more in the [Machine learning guide](/photos/features/search-and-discovery/machine-learning).

### Does face recognition or Magic search include photos from albums shared with me? {#ml-shared-albums}

Yes. When Machine learning is on, face recognition and Magic search index photos in albums shared with you and in collaborative albums, as well as photos you uploaded. You do not need to copy those photos into an album you own first.

Indexing runs on your devices. If local indexing is off on a phone, that phone uses indexes built on another of your devices (for example desktop). A device with local indexing on still needs to process newly shared photos before they show up in People or Magic search there.

Names you give people and face labels stay on your account only. They are not shared with other members of the album. See [Are people names and face labels shared with other members?](/photos/faq/sharing-and-collaboration#shared-face-labels).

### Can I search my library by text that appears inside images? {#search-text-in-images}

Only partially (this includes what people often call OCR). Ente does not maintain a full OCR index of your photos, so search cannot guarantee matches for arbitrary words. Text-related hits today come from metadata or from magic search (CLIP embeddings); magic search can surface photos with very apparent text, but doesn't offer a dedicated OCR search.

### Can I merge or de-merge persons recognized by the app? {#merge-persons}

Yes! The general mechanism for doing this is to assign the same name to both persons.

**On mobile:**

First, make sure one of the two person groupings is assigned a name through the `Add a name` banner. Then for the second grouping, use the same banner but now instead of typing the name again, tap on the already given name that should now be listed.

De-merging a certain grouping can be done by going to the person, pressing `Review suggestions` and then the top right `History icon`. Now press on the `minus icon` beside the group you want to de-merge.

**On desktop:**

Similarly, on desktop you can use the "Add a name" button to merge people by selecting an existing person, and use the "Review suggestions" sheet to de-merge previously merged persons (click the top right history icon on the suggestion sheet to see the previous merges, and if necessary, undo them).

### How do I merge two face groups that already have names? {#merge-named-people}

Choose the name you want to keep. Resetting the other person removes its face groupings, manual assignments and suggestion history, but does not delete any photos. If that person has several groups, you will need to add each one to the person you are keeping. You may need to assign manually added photos again.

1. Open the duplicate person. On mobile, open the three-dot menu and tap **Remove** (or **Remove label** if shown). On desktop, open the three-dot menu and select **Reset**. Confirm the reset.
2. Open an unnamed group from that person. If you can't find it in People, select **Show more faces**. Tap **Save person** on mobile, or select **Add a name** from the three-dot menu on desktop.
3. On mobile, tap **Select person** under **Merge with existing**. Choose the name you want to keep from the list. On desktop, choose that existing person from the **Add a name** list. Repeat for every group that belonged to the duplicate person.
4. Open the merged person. On mobile, tap **Review** in the menu to open **Review suggestions**. On desktop, open **Review suggestions**. Check for any other matching groups.

See [Can I merge or de-merge persons recognized by the app?](#merge-persons) for the usual steps when one group has no name yet.

### Why is the same person split into several groups? {#same-person-several-groups}

Ente groups faces cautiously so that different people aren't mixed together. Because of this, the same person can start out in several groups, for example across different ages, angles or lighting.

To bring them together, name the people who appear most often in your library first. On mobile, naming a person can automatically merge the closest matching groups. On desktop, open the person and use **Review suggestions**, or give matching groups the same name. You can also review suggestions on mobile and accept or reject the matches. Accepted merges sync across your devices. Rejected suggestions are remembered on the device where you rejected them. See [Can I merge or de-merge persons?](#merge-persons).

### How can I remove an incorrectly grouped face from a person? {#remove-incorrect-face}

You can fix this in bulk on the mobile app:

1. Open the person in People, then tap **More** and **Edit**.
2. Under **Merged photos**, find the group with the wrong face and tap the minus to remove it from this person.
3. Open that group from People, tap **Add a name**, and pick the correct person from the list.

If only a few photos are wrong, open the group under **Merged photos**, long press to select them, and tap **Not this person?**.

If the same person is tagged on two different faces in one photo, one of those faces may be in the wrong group.

1. Open the photo and tap the incorrectly named person.
2. Scroll to the face clusters.
3. Remove the cluster containing the wrong face.

Ente uses that correction to avoid suggesting the same cluster for that person again. If you need to undo a previous merge, open the person, select **Review suggestions**, then open **History** and undo that merge.

### How do I change the cover for a recognized person? {#change-person-cover}

**On mobile:**

Inside the person group, long-press the image you want to use as cover. Then press `Use as cover`.

**On desktop:**

Desktop currently does not support picking a cover. It will default to the most recent image.

### Can I tell the app to ignore certain recognized person? {#ignore-person}

Yes! You can tell the app not to show certain persons.

**On mobile:**

First, make sure the person is not named. If you already gave a name, then first press `Remove person label` in the top right menu. Now inside the unnamed grouping, press `Ignore person` from the top right menu. Long press on the unnamed grouping will also show the option to ignore person.

To undo this action, go to a **photo containing the person**. Open the **file info** section of the photo and press on the **face thumbnail of the ignored person**. This will take you to the grouping of this person. Here you can press `Show person` to undo ignoring the person.

**On desktop:**

Similarly, on desktop, you use the "Ignore" option from the top right menu to ignore a particular face group (If you already give them a name, "Reset person" first). And to undo this action, open that person (via the file info of a photo containing that person), and select "Show person".

In **People** on desktop, you can also right-click a person and select **Ignore**. To ignore several people at once, see [Ignoring certain persons](/photos/features/search-and-discovery/face-recognition#ignoring-certain-persons).

### How well does the app handle photos of babies? {#baby-photos}

The face recognition model we use (or any face recognition model for that matter) is known to struggle with pictures of babies and toddlers. While we can't prevent all cases where this goes wrong, we've added a option to help you correct the model in such cases.

If you find a mixed grouping of several different babies, you can use the `mixed grouping` option in the top right menu of said grouping. Activating this option will make the model re-evaluate the grouping with stricter settings, hopefully separating the different babies in different new groupings.

Please note this functionality is currently only available on mobile.

### Does face recognition work offline? {#ml-offline}

Yes! Once your photos have been indexed, face recognition and magic search work completely offline. The initial indexing requires downloading your photos (which happens faster over WiFi), but after that all searches happen locally on your device. The indexes are synced across your devices using end-to-end encryption.

### Does ML indexing require internet? {#ml-indexing-internet}

ML indexing requires internet initially to download the ML models and to download any photos not already present locally on your device. Once your photos have been indexed completely, face recognition and magic search work completely offline.

Internet is also required to sync the encrypted indexes across your devices.

### How much data do Ente Photos' machine-learning models download? {#ml-model-download-size}

The machine-learning models can take around 300 MB to download. The amount depends on which features you enable and may change with app updates.

Ente may also download photos that are not already on your device to index them locally. Those photo downloads are separate from the model download, so total data use can be higher.

### Is my face data used to train AI models? {#face-data-training}

No. All machine learning (face recognition and magic search) happens entirely on your device. Your photos are downloaded to your device, indexed locally, and the indexes are encrypted before being synced across your devices.

Ente's servers never receive:

- Your unencrypted photos
- Face recognition data
- Search indexes
- Any information about what's in your photos

Your photos and ML data are never used to train any AI models, neither by Ente nor by any third parties.

Learn more in our [Security and Privacy FAQ](/photos/faq/security-and-privacy#ml-privacy).

### Why is face recognition faster on desktop? {#face-recognition-speed}

Desktop computers typically have:

- More powerful processors
- More RAM
- Faster network connections over Ethernet/WiFi

This makes the initial indexing process significantly faster. We recommend enabling machine learning on desktop first if you have a large library. Once indexed, the data syncs to your mobile devices, and they can then quickly index new photos.

### Can I name the recognized persons? {#name-persons}

Yes! Once the app has grouped faces:

1. Open the People section
2. Tap on a person cluster
3. Tap "Add name" or the edit icon
4. Enter the person's name

You can then search for photos by person name.

### How can I help improve face recognition? {#improve-face-recognition}

You can help improve face grouping by reviewing and confirming suggestions:

1. Open the People section
2. Tap on a person grouping (make sure it's assigned a name)
3. Tap "Review suggestions" from the top right menu
4. Confirm or reject the suggested faces

This helps the app learn and improve grouping accuracy for the specific person over time.

### Will indexing on desktop download a fresh copy of my library even if I'm using watched folders? {#indexing-watched-folders}

The desktop app may still download or cache items from your Ente account during ML indexing, depending on what's available locally. Expect some temporary local storage and network use during the initial indexing run.

### Once indexing is done, will my phone storage be affected? {#indexing-phone-storage}

No. ML results sync to your account and are available on your phone without re-running the work. Your phone may still cache thumbnails and any files you open, but it does not duplicate the full desktop processing cache.

### Can I reset the machine learning database and re-run face detection from scratch? {#reset-ml-database}

Not currently. There is no built-in option to reset the ML database and detected faces.

### Will I lose my faces and search results if I turn machine learning off? {#ml-turn-back-on}

No. Turning machine learning off pauses indexing, but it doesn't delete what Ente has already learned. When you turn it back on, your existing face groups, the names you've given people, your corrections and search results come back, and Ente continues indexing from where it left off.

This makes it safe to turn machine learning off for a while, for example during a large upload.

### How do I remove the machine learning banner, or turn off AI features? {#ml-banner-dismiss}

The **Machine learning** banner appears at the top of your gallery until you decide about machine learning. To remove it without turning machine learning on, tap the banner, then tap **Cancel**. Ente keeps machine learning off and the banner doesn't come back.

Machine learning is what powers face recognition and Magic search. To turn it on later, or to turn it off again, go to **Settings > Machine learning**.

### Does Ente adapt as I name people and clean up duplicate face clusters? {#ml-adapts-to-corrections}

Yes. Naming a person triggers automatic merging of the closest matching clusters. Beyond that, Ente surfaces less-confident matches as suggestions for you to accept or reject, and rejected clusters won't be suggested again. All corrections sync across devices.

The fastest way through a large cluster list is to name the people who appear most often in your library first, then accept or reject the follow-up suggestions.

### What happens if I enable Machine Learning but turn off local indexing? {#ml-without-local-indexing}

Local indexing lets your device do the ML work itself — downloading photos, running the models, and building the indexes locally. If you turn it off, the device skips that work and pulls in indexes already built by another of your devices (such as desktop). This is useful for phones with limited RAM.

### Why do mobile and desktop show different Machine Learning percentages even though both are in sync? {#ml-percentage-mismatch-across-platforms}

This can happen for a couple of reasons:

- **Unstable network connection**: Switch between WiFi and mobile data, then force-quit and reopen the app. This resolves most mismatches.
- **Files desktop can't process**: RAW images and a few other formats return an empty state on desktop, so it skips them and still shows 100%. If local indexing is off on mobile, your phone keeps counting those files and doesn't reach 100%.

**Solution:**

Open `Settings > Machine learning` on mobile and enable local indexing. This lets your phone index the files itself instead of relying on indexes from a device that skipped them.

### Why does Machine Learning stay just below 100%? {#ml-stuck-below-100}

A percentage such as 99.9% means a small number of files are still in the pending count. If local indexing is off on mobile, some files may be waiting for another device to process them. See [why mobile and desktop can show different percentages](#ml-percentage-mismatch-across-platforms) for what to check.

Some files may also be too large, damaged, or in a format the app cannot process yet. Those files can stay in the pending count, so the total does not reach 100%.

Everything else is still indexed. Face search and magic search keep working for the files that succeeded.

You do not need to do anything if search works for you. If you want help identifying the files still pending, please contact [support@ente.com](mailto:support@ente.com) and [share your logs](/photos/faq/troubleshooting#sharing-logs).

### Why does Machine Learning say processing is paused? {#ml-indexing-paused}

On mobile, Ente pauses face recognition and magic search indexing when your phone isn't in an optimum state for heavy work. This happens when the battery is below 20%, when the battery is too hot or reports a health problem, when the phone itself is running hot, or when Ente can't read your battery or temperature status. `Settings > Machine learning` then shows that processing is paused.

Indexing resumes on its own once the phone is ready again. To help it along, charge your phone, let it cool down, and keep Ente open. Files that are already indexed stay searchable while indexing is paused.

### Why does my desktop app show different unnamed people than my phone? {#unnamed-people-differ}

People you name and people you ignore sync across all your devices. Unnamed groupings don't sync. Each device works them out on its own, so the list of unnamed people can look different on desktop and on your phone, even when both show 100% indexed.

To keep the people you have named or ignored consistent across devices, make those changes on one device and let the others sync. Unnamed groupings may still differ because each device creates them locally.

## Magic Search

### What is magic search? {#what-is-magic-search}

Magic search lets you find photos using natural language descriptions. You can search for things like:

- "night"
- "by the seaside"
- "the red motorcycle next to a fountain"
- "sunset"
- "birthday cake"

The app uses on-device AI to understand the content of your photos and match your search queries.

### How do I enable magic search? {#enable-magic-search}

Magic search is enabled when you enable machine learning:

**On mobile:**

- `Settings > Machine learning`

**On desktop:**

- `Settings > Preferences > Machine learning`

After enabling, the app will index your photos locally. Once indexing is complete, you can use magic search.

### Does magic search require internet? {#magic-search-offline}

No! Magic search works completely offline after the initial indexing. All processing happens on your device.

However, the initial indexing requires downloading your photos, which is faster over WiFi.

### Can I search for photos using the descriptions I've added? {#search-descriptions}

Yes! Descriptions (captions) you add to photos are searchable, making it easier to find specific photos later.

**To add a description:**

1. Open the photo
2. Tap the overflow menu (⋮) and select **Info**
3. Enter your description
4. Save

You can then search for words in those descriptions to find the photos.

Learn more in [Metadata and Editing FAQ](/photos/faq/metadata-and-editing#descriptions).

### Can I search for keywords or tags I added in Lightroom or Apple Photos? {#search-keyword-tags}

Not currently. Ente doesn't import keyword or tag fields from your photos, so you can't search for them.

Ente does read the description (caption) saved in a photo, and you can search for words in descriptions. If your photo editor can copy keywords into the description or caption field before you export, those words become searchable in Ente.

## Memories

### How do I mute the music in Memories? {#mute-memories-music}

To watch a memory without music in the mobile app:

1. Open the memory.
2. Tap the speaker icon to mute the music.

Tap the speaker icon again to turn the music back on.

Ente remembers this choice the next time you open a memory on the same device.

### How do I keep screenshots or chat images out of Memories? {#exclude-from-memories}

Memories skip most screenshots automatically, including photos with "screenshot" in the file name and photos in an album or device folder named Screenshots.

Memories also skip anything you've archived or hidden. You can't choose which albums Memories use, so to keep other photos out, such as chat images:

- To keep a whole album out, such as WhatsApp Images, archive the album.
- To keep individual photos out, select them and archive them.

Archived photos are also removed from your home timeline, but they still appear in their albums and in search. See [Archive](/photos/features/albums-and-organization/archive) and [Hide vs Archive](/photos/faq/albums-and-organization#hide-vs-archive).

### How do I hide the row of Memories at the top of the Ente Photos home screen? {#hide-memories-home}

In Ente Photos on iPhone or Android, open `Settings > Memories` and turn off **Show memories**. This hides the row of Memories and Rewind cards at the top of the home screen.

## General Search

### How do I search my photos? {#how-to-search}

Ente supports multiple search types:

**Date search**: Search by date, month, or year **Location search**: Find photos taken in specific locations (if they have GPS data) **Magic search**: Natural language descriptions of photo content **Face search**: Find photos of specific people **Description search**: Search descriptions/captions you've added **File name search**: Search by original file name

Simply type in the search bar and Ente will show matching results across all these categories.

### Why does searching for a month show photos from other years? {#month-search-other-years}

Ente shows different types of search results. A **Magic search** result looks for visual content, so it may show photos from other dates. Choose the date result to filter by when a photo was taken.

1. Type a month and year, such as `July 2019`.
2. Select the matching result under **Moments**, rather than **Magic**.

For place searches, select the matching result under **Locations**.

### Can I save my searches? {#save-searches}

Currently, you cannot save searches. However, you can:

- Create albums for specific types of photos
- Use location tags to organize by place
- Name persons in face recognition for quick access

### Does search include archived or hidden photos? {#search-archived-hidden}

**Archived photos**: Yes, archived photos appear in search results. Archiving only removes photos from your timeline.

**Hidden photos**: No, hidden photos do not appear in search results. They're completely removed from all views except the special "Hidden" section.

Learn more in [Albums and Organization FAQ](/photos/faq/albums-and-organization#hide-vs-archive).

### Indexing stuck at 100% but faces don't appear {#indexing-stuck-no-faces}

If indexing shows 100% but you don't see faces:

1. Make sure you're using the mobile or desktop app (not photos.ente.com)
2. Try disabling and re-enabling machine learning
3. Check that indexing has truly completed (not just displaying 100%)
4. Restart the app

### Faces not being grouped correctly {#faces-not-grouped-correctly}

If face grouping quality is poor:

- For baby photos, use the **mixed grouping** feature (mobile only)
- Manually merge persons that should be together
- Remove incorrect faces from groupings
- Face recognition works better with clear, front-facing photos

Learn more about [handling baby photos](/photos/faq/search-and-discovery#babies).

### Can't modify face groupings on desktop {#cant-modify-faces-desktop}

This is a current limitation. To edit face groupings (remove incorrect faces, change covers), use the mobile app. Desktop can view and name persons but cannot modify the groupings.

### Performance issues during indexing {#ml-performance-issues}

If indexing is slow or affecting performance:

- **Mobile**: Consider disabling local indexing and using desktop instead
- **Desktop**: Indexing is CPU intensive but temporary
- Enable on desktop first for large libraries

Learn more in [Machine learning configuration](/photos/features/search-and-discovery/machine-learning#local-indexing-configuration).

### Magic search not finding relevant photos {#magic-search-not-finding}

If search results aren't what you expect:

- Try different phrasing or synonyms
- Be more specific with your query
- Check that indexing has completed
- Try combining multiple descriptive terms

### Machine learning features not working {#ml-features-not-working}

If face recognition or magic search isn't available:

- Ensure you're using mobile or desktop app (not photos.ente.com)
- Check that machine learning is enabled in ML settings
- Verify indexing has completed
- Restart the app

Note: Machine learning features only work on mobile and desktop apps, not on photos.ente.com.
