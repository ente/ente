---
title: Video Streaming
description: Stream your videos without downloading them first
---

# Video Streaming

Video streaming is a beta feature that lets you watch videos without downloading the entire file first. Instead of downloading the full video, Ente generates a streamable version that supports instant playback and seeking.

> [!NOTE]
>
> Video streaming is available in beta on mobile apps starting v0.9.98 and on desktop starting v1.7.13.

## How it works

When you enable video streaming, Ente generates streamable versions (HLS format) of your videos that support:

- **Instant playback** - Start watching immediately without waiting for downloads
- **Seeking/scrubbing** - Jump to any point in the video without downloading the whole file
- **Automatic quality selection** - Optimized playback based on your connection

### Technical details

Streams are encrypted HLS files with a `.m3u8` playlist. Currently, Ente converts videos to:

- Resolution: 720p
- Bitrate: 2mbps
- Format: H.264

The generated stream is a single encrypted blob (AES encryption) while the playlist file (`.m3u8`) is separately encrypted using XChaCha20. Ente cannot read the contents, duration, or number of chunks within the generated stream due to encryption.

## Enabling video streaming

### On mobile

1. Open `Settings > Streamable videos`

    ![Mobile: home with Settings menu (three bars) highlighted, then Streamable videos, then the Streamable videos page](https://docs-assets.ente.com/screenshots/phone-settings-streamable-path-nc.png){width=560px}

2. Enable the toggle

**What happens next:**

- Videos captured in the last 60 days and under 1 minute will start processing automatically
- Local videos will be processed

**For older or longer videos:**

Open the specific video, tap the overflow menu (⋮) in the top-right corner, and select **Create stream**

### Mobile playback controls

While viewing a video on mobile:

- Double-tap the left or right half of the video to seek backward or forward by five seconds. Repeated double-taps continue seeking in the same direction.
- Press and hold the video to play it at `2x` speed, then release to return to the previous speed.
- Open the overflow menu (three dots), select **Playback speed**, then choose `0.25x`, `0.5x`, `1x`, `1.5x`, or `2x`.

These controls are available whether Ente plays the original video or a streamable version.

![Mobile: overflow menu (three dots) and Playback speed highlighted, then the Playback speed options on Ente Photos mobile](https://docs-assets.ente.com/screenshots/phone-video-playback-speed-steps-nc.png){width=560px}

### On desktop

![Streamable videos toggle highlighted in Settings > Preferences on Ente Photos desktop](https://docs-assets.ente.com/screenshots/desktop-streamable-videos-callout.png){width=560px}

1. Open `Settings > Preferences > Streamable videos`
2. Enable the toggle

**What happens next:**

- New uploads will automatically generate streams
- All existing previously uploaded videos will be processed
- Stream generation is CPU intensive and happens in the background
- The **Streamable videos** section shows the percentage of existing videos processed
- Click the search bar to see "Processing videos..." status
- Processed videos sync to mobile automatically

## Viewing video streams

### On mobile

- Open `Settings > Backup > Backup status` to see processing status

    ![Mobile: home with Settings menu (three bars) highlighted, then Backup, then Backup status, then the Backup status page](https://docs-assets.ente.com/screenshots/phone-settings-backup-status-path-v1372.png){width=560px}

- Processed videos show a green play button
- Tap processed videos to see a `Play stream` button
- Click the `Info` icon within a video to see stream details

### On desktop and web

- Desktop and web automatically play streaming versions if available
- The quality selector shows "Auto" when playing a stream
- To play the original file, click the gear icon, choose **Quality**, then **Original**

## Picture in picture on mobile

Open a video, tap the three dots in the top right corner and select **Picture in picture**. The video keeps playing in a small window when you close the viewer or switch to another app. Pinch the window to resize it. The option appears only on devices that support picture in picture. This works with original videos and streamable versions.

## Storage implications

**While this feature is in beta**, streams do not count against your storage quota.

This may change in the future. If it does, we will provide an option to choose:

1. Original videos only
2. Compressed streams only
3. Both (original + streams)

## Related FAQs

- [Can I watch a video in picture in picture?](/photos/faq/advanced-features#video-picture-in-picture)
- [What is video streaming technically?](/photos/faq/advanced-features#what-is-a-stream)
- [Will streams consume my storage?](/photos/faq/advanced-features#stream-storage)
- [How do I report issues?](/photos/faq/advanced-features#stream-issues)
- [App crashes with video streaming enabled](/photos/faq/advanced-features#app-crashes-video-streaming)
- [Video upload failures with streaming enabled](/photos/faq/advanced-features#video-upload-failures-streaming)
