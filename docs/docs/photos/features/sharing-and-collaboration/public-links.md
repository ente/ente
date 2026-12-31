---
title: Public links
description: Share photos via links without requiring Ente accounts
---

# Public links

Ente lets you share your photos via links that anyone can access without an app or account. The contents remain end-to-end encrypted, with decryption keys embedded in the link.

## Creating public links

You can create public links in two ways: from an existing album, or by selecting specific photos.

### From an album

Share an entire album via a public link:

**On mobile:**

1. Open the album you want to share
2. Tap the Share icon
3. Tap "Create public link"
4. On the "Link settings" screen, configure optional [link features](#link-features) like album layout, password protection, link expiry, allow adding photos, etc
5. Tap "Copy link" and share it

![From an album > On mobile, steps 2-4 screen on Ente Photos mobile](https://docs-assets.ente.com/screenshots/phone-public-link-steps-2-4-nc.png){width=560px}

**On web/desktop:**

1. Open the album
2. Click the share icon
3. Click **Create public link**
4. Click **Manage link** to configure optional [link features](#link-features) like album layout, password protection, link expiry, allow adding photos, etc
5. Click the copy button next to the link, or **Copy link** in **Manage link**, and share it

![Create public link highlighted in the Share album panel on Ente Photos web](https://docs-assets.ente.com/screenshots/web-album-share-create-link-callout.png){width=720px}

### Quick link (from selected photos)

Create a shareable link without creating an album first:

**On mobile:**

1. Long press to select one or more photos
2. Tap "Send link"
3. The quick link is created
4. Copy and share the link

**On web/desktop:**

You can create a quick link in any of these ways:

1. Right-click a file and select "Send link" from the context menu
2. Select multiple files and use the "Send link" action in the top navbar
3. Open a file in the viewer and use "Send link" from the viewer menu

A **Link created** notice appears with a button to copy the link.

![Link created notice with a copy button after Send link on Ente Photos web](https://docs-assets.ente.com/screenshots/web-quick-link-created.png){width=720px}

**How it works:** Ente creates a special album behind the scenes and adds your selected photos to it. The link works exactly like a regular public link - recipients see an album with the photos you selected.

**Managing quick links:**

- On mobile, open **Albums**, tap the down-arrow at the right, and choose **Links**
- On web and desktop, click **Links** in the navigation rail
- Open a link album and tap the **link icon** to open **Link settings**, including the **Download photos** control
- Quick links can be converted to regular albums if needed
- Removing a link doesn't delete the photos

See [Edit link settings](#edit-link-settings) for the full steps and [download-control limitations](#prevent-downloads) before sharing.

## Link features

Public links support powerful customization, security, and control features:

![Allow downloads highlighted in Link settings on Ente Photos mobile and in Manage link on web](https://docs-assets.ente.com/screenshots/duo-album-manage-link-callout.png){width=900px}

### Album layout

Choose how recipients view your public links with these layout options:

**Masonry** (default): A dynamic grid that adapts to each photo’s size for a seamless layout.

**Trip**: Explore photos on an interactive map and timeline, perfect for travel and location-based albums.

**Grouped**: Photos are organized by date, making it easy to browse memories chronologically.

> [!NOTE]
>
> Trip layout public links are not supported on custom domains yet. When someone tries to access such a link, they will be redirected to the Trip layout public link on the default `albums.ente.com` domain. Other layouts will work perfectly on your custom domain.

![Album layout row highlighted on Ente Photos mobile](https://docs-assets.ente.com/screenshots/phone-link-settings-album-layout-callout.png){width=320px}

### Password protection

Add a password to your link for an extra layer of security. Recipients must enter the correct password to view photos.

> [!NOTE]
>
> Password protection is extra access control, not extra encryption.
>
> Password protection adds server-side access control but does not re-encrypt the files. The files remain encrypted with the same key used for the public link. Password protection prevents unauthorized access by requiring authentication before the server grants access to the encrypted content.

**When to use:**

- Sharing sensitive content
- Limiting access to a specific group
- Adding security beyond link secrecy

![Password lock toggle highlighted in Manage link on Ente Photos web](https://docs-assets.ente.com/screenshots/web-album-manage-link-password-callout.png){width=720px}

![Password toggle row highlighted on Ente Photos mobile](https://docs-assets.ente.com/screenshots/phone-link-settings-password-callout.png){width=320px}

### Link expiry

Set an expiration date for your link. After this time, the link automatically stops working.

**When to use:**

- Temporary event photo sharing
- Time-limited access
- Automatic cleanup of old shares

**Options:**

- Custom date/time
- Common presets (7 days, 30 days, etc.)
- Can be extended or changed later

![Link expiry row highlighted in Manage link on Ente Photos web](https://docs-assets.ente.com/screenshots/web-album-manage-link-expiry-callout.png){width=720px}

![Link expiry row highlighted on Ente Photos mobile](https://docs-assets.ente.com/screenshots/phone-link-settings-expiry-callout.png){width=320px}

### Device limits

Limit how many devices can access the link. This prevents the link from being widely forwarded.

**How devices are identified:**

A "device" is determined by the combination of IP address and browser/app (User-Agent). This means:

- Same browser on the same network = 1 device
- Different browsers on the same device = separate devices
- Same browser from different networks (e.g., home vs mobile data) = separate devices
- Once a device has accessed the link, it can continue accessing it even if the limit is later reached
- The limit counts every device that has opened the link, not just the devices viewing it right now. Once it's reached, new devices can't open the link

**When to use:**

- Sharing with a known small group
- Preventing viral spread of the link
- Adding accountability to sharing

![Device limit row highlighted in Manage link on Ente Photos web](https://docs-assets.ente.com/screenshots/web-album-manage-link-device-limit-callout.png){width=720px}

![Device limit row highlighted on Ente Photos mobile](https://docs-assets.ente.com/screenshots/phone-link-settings-device-limit-callout.png){width=320px}

### Download control {#prevent-downloads}

Turn off **Download photos** on mobile or **Allow downloads** on web/desktop to hide Ente's download option for a public link.

Viewers can still see the photos and videos. They may also save copies using browser features or external tools, take screenshots, or record their screen. This setting does not guarantee that original files cannot be copied, and it does not remove their metadata.

Use it when you want to hide the download button, but share only content you are comfortable allowing recipients to view and potentially copy.

![Allow downloads toggle highlighted in Manage link on Ente Photos web](https://docs-assets.ente.com/screenshots/web-album-manage-link-callout.png){width=720px}

### Allow joining album

Let people who open the link in their Ente app add the shared album to their account. This is handy when you want other Ente users to keep the album in their Shared tab without sending them individual invites.

#### How joining works

On mobile, **Allow joining album** is turned on by default for new links. On web and desktop, new links start with it turned off; turn it on in **Manage link**.

**On desktop:**

To join a public album, click the "Join album" button, sign in or sign up, and you'll be added to the album.

**On mobile:**

When you open the link on a mobile which also has the Ente Photos mobile app installed:

- Ideally, you'll be automatically redirected to the app, where you'll see a banner to join the album
- If not automatically redirected, the OS will show an option to reopen the link in the mobile app
- If neither happened, tap the "Join album" button on the page to open the app and join the album

If the Ente Photos mobile app is not installed, click the "Join album" button, sign in or sign up, and you'll be added to the album.

> [!NOTE]
>
> When someone joins an album, their email address becomes visible to the album owner and other participants. Disable this option if you need to keep participant identities private while still sharing via a public link.

When disabled, anyone with the link can still view the album in a browser, but they cannot join it from the Ente app.

#### Tips for recipients

- On iOS, Firefox does not show the option to reopen the link in the mobile app - Safari does.

<div align="center">

![Safari showing the Open in Ente banner](/join-ios-safari.jpg){width=320px}

</div>

- The prompt to reopen the link in the app does not work with custom domains; use the default `https://albums.ente.com` link instead.

### Allow adding photos (Collect mode)

Enable photo uploads through the link. Anyone with the link can add photos to the album via web browser - no Ente account needed.

![Allow adding photos toggle highlighted in Manage link on Ente Photos web](https://docs-assets.ente.com/screenshots/web-album-manage-link-allow-adding-callout.png){width=720px}

**When to use:**

- Collecting event photos from guests
- Group trip photo gathering
- Wedding or party photo collection

When this option is enabled, the link becomes a "collect link". All photos added through the link count towards your storage quota.

Learn more in the [Collaboration guide](/photos/features/sharing-and-collaboration/collaboration).

**Require approval:** On mobile, turn on **Require approval** in `Link settings` to review photos added through the link before they appear in the album. The album owner and admins review these uploads. Learn how in [Reviewing guest uploads](/photos/features/sharing-and-collaboration/collaboration#reviewing-guest-uploads).

On web and desktop, open the album, click **Share**, then **Manage link**. Enable **Allow adding photos**, then **Require approval**.

![Allow adding photos and Require approval toggle rows each highlighted separately in Link settings on Ente Photos mobile](https://docs-assets.ente.com/screenshots/phone-link-settings-collect-approval-v1372-callout.png){width=320px}

### Custom domains

Use your own domain instead of `albums.ente.com` for your public links.

For example: `https://pics.example.org/?t=...#...` instead of `https://albums.ente.com/?t=...#...`

Learn more in the [Custom domains guide](/photos/features/sharing-and-collaboration/custom-domains/).

## Managing links

### View all your links

![Links list with public albums on Ente Photos mobile](https://docs-assets.ente.com/screenshots/phone-links-list.png){width=320px}

**On mobile:**

- To see shared albums, open the Albums tab and use the "Shared" tab (albums you've shared) or the "Received" tab (albums shared with you)
- To see quick links, open the Albums tab, tap on 'v' icon at the right, then tap "Links"

**On web/desktop:**

- To see shared albums, click **Albums** in the navigation rail and select the **Shared** group (albums you've shared) or the **Received** group (albums shared with you)
- To see quick links, click **Links** in the navigation rail

### Edit link settings {#edit-link-settings}

![Manage link panel on Ente Photos web with Allow downloads highlighted](https://docs-assets.ente.com/screenshots/web-album-manage-link-callout.png){width=720px}

**For a quick link on mobile:**

1. Open **Albums**
2. Tap the down-arrow at the right and choose **Links**
3. Open the link album you want to change
4. Tap the **link icon** to open **Link settings**
5. Change the settings you need, such as **Download photos**, password, expiry, or device limit

![Link icon in the quick-link album header highlighted on Ente Photos mobile](https://docs-assets.ente.com/screenshots/phone-quick-link-settings-entry-callout.png){width=320px}

**For a regular album link on mobile:**

Open the album, tap the **Share icon**, then tap **Link settings**.

![Link settings row highlighted in the album share panel, then the Link settings screen on Ente Photos mobile](https://docs-assets.ente.com/screenshots/public-link-settings-v2.png){width=560px}

**On web/desktop:**

Open the album, click the **share icon**, and choose **Manage link**. Change the existing link's settings, including **Allow downloads**, password, expiry, or device limit.

Turning off **Download photos** or **Allow downloads** hides Ente's download control. It does not prevent copying through browser features, external tools, screenshots, or screen recording. See [download-control limitations](#prevent-downloads).

### Delete a link

**On mobile:**

1. Find the link in your sharing list
2. Tap the three dots menu
3. Select "Remove link"
4. Confirm deletion

**On web/desktop:**

1. Open the album, click the share icon, and choose **Manage link**
2. Click **Remove link**
3. Confirm deletion

Deleting a link makes it immediately inaccessible. The photos in the album remain in your account.

![Remove link highlighted in Manage link on Ente Photos web](https://docs-assets.ente.com/screenshots/web-album-manage-link-remove-callout.png){width=720px}

![Remove link row highlighted on Ente Photos mobile](https://docs-assets.ente.com/screenshots/phone-link-settings-remove-link-callout.png){width=320px}

### Convert quick link to regular album

Quick links create special albums. You can convert them to regular albums:

1. Open the Albums tab
2. Tap on 'v' icon at the right.
3. Tap "Links"
4. Find the quick link and tap the three dots menu
5. Select "Convert to album"

![Convert to album highlighted in the link album More menu on Ente Photos mobile](https://docs-assets.ente.com/screenshots/phone-convert-to-album-callout.png){width=320px}

The album becomes a regular album in your Albums tab, and the link continues to work.

## How encryption works

Public links are end-to-end encrypted, but with an important caveat:

**What's encrypted:**

- All photo and video files
- Photo metadata and album information
- Everything is encrypted before leaving your device

**The security trade-off:**

- Decryption keys are embedded in the link (in the URL fragment after #)
- Anyone with the link can decrypt and view the content
- The keys never reach Ente's servers (URL fragments aren't sent to servers)

Metadata decrypts along with the photos, so public-link viewers can see details such as locations. There is no hide-location switch for a public link, and changing a location in Ente does not remove GPS embedded in the original file. For location-free sharing, use [separate copies with location metadata removed](/photos/faq/metadata-and-editing#shared-metadata-visibility).

**For sensitive content:**

- Use password protection for an additional security layer
- Set link expiration to limit exposure
- Use device limits to prevent wide sharing
- Consider sharing albums directly with Ente users instead

> Implementation details have been documented in our blog post: [Building shareable links](https://ente.com/blog/building-shareable-links/).

## Availability

Public links (including collect links and quick links) are available on all plans, including the free tier. Free plan users can create public links with a [device limit](https://ente.com/help/photos/features/sharing-and-collaboration/public-links#device-limits) of 10.

**Free users can:**

- Create public links ([device limit](https://ente.com/help/photos/features/sharing-and-collaboration/public-links#device-limits) of 10)
- View public links shared with them
- Add photos to collect links shared with them
- Create and receive shared albums

**Paid users can:**

- Create public links with no device limit
- Access all other premium features

If you use a free account, visitors viewing your public albums do not keep your account active. Sign in to your own account and follow any inactivity notices you receive. See the [inactive free-account policy](/photos/faq/storage-and-plans#inactive-free-account).

## Related topics

- [Ente Photobook](/photobook/) - Make a printed photo book from an Ente album
- [Collaboration](/photos/features/sharing-and-collaboration/collaboration) - Collaborate with Ente users or collect photos from anyone
- [Custom domains](/photos/features/sharing-and-collaboration/custom-domains/) - Use your own domain for public links
- [Sharing overview](/photos/features/sharing-and-collaboration/share) - All sharing methods explained

## Related FAQs

- [What's the difference between public links and quick links?](/photos/faq/sharing-and-collaboration#link-types)
- [Can I use my own domain for public links?](/photos/faq/sharing-and-collaboration#custom-domains)
- [Can I set limits on public links?](/photos/faq/sharing-and-collaboration#link-limits)
- [Are public links end-to-end encrypted?](/photos/faq/sharing-and-collaboration#public-link-encryption)
- [Can I convert a quick link to a regular album?](/photos/faq/sharing-and-collaboration#quick-link-convert)
- [Who can create public links?](/photos/faq/sharing-and-collaboration#who-can-share)
