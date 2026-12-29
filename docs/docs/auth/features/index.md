---
title: Features - Auth
description: Features available in Ente Auth
---

# Features

This page outlines the key features available in Ente Auth.

### Icons

![Choose icon picker with 1password tile highlighted on Ente Auth mobile](https://docs-assets.ente.com/screenshots/auth-icons-picker-callout.png){width=320px}

Ente Auth supports the icon pack provided by [simple-icons](https://github.com/simple-icons/simple-icons). If an icon you need is missing, please refer to the [docs/adding-icons](https://github.com/ente/ente/blob/main/mobile/apps/auth/docs/adding-icons.md) guide for instructions on how to contribute.

### Search

![Typed GitHub search with filtered result on Ente Auth mobile](https://docs-assets.ente.com/screenshots/auth-search-typed.png){width=320px}

Quickly find your codes by searching based on issuer or account name. You can also configure the app to focus the search bar automatically on app start by going to **Settings → General → Focus search on app start**.

To find a setting, open **Settings** and tap the search icon at the top, then type what you're looking for, such as "export" or "app lock".

On desktop, you can search without clicking the search icon. With your code list open, start typing and Ente Auth opens search with what you typed. You can also press `/`, or `Cmd + F` on macOS (`Ctrl + F` on Windows and Linux), to open search. Press `Esc` to clear the search and close it.

If you've moved focus to a code with your keyboard, `C` and `N` copy the current and next code instead of starting a search. See [How do I copy the current or next code?](/auth/faq/#copy-current-next-code)

### Tags

![Work tag chip selected with filtered codes on Ente Auth mobile](https://docs-assets.ente.com/screenshots/auth-tags.png){width=320px}

Organize and filter your codes with ease using tags.

- **Creating a Tag:** When adding or editing a code, tap the orange (+) icon to create a new tag.
- **Adding an existing Tag:** When adding or editing a code, select the desired tag from the list.

### Pinning

![Pin action beside pinned codes list on Ente Auth mobile](https://docs-assets.ente.com/screenshots/auth-pinning-duo.png){width=680px}

Highlight your frequently used services by pinning them to the top of your code list. To pin a code, long-press (mobile) or right-click (desktop) the code and select "Pin". Pinned entries show a pin indicator in the list so you can quickly spot them.

### Multi-select

![Multi-select toolbar with two codes selected on Ente Auth mobile](https://docs-assets.ente.com/screenshots/auth-multiselect.png){width=320px}

Select multiple codes to perform bulk operations and access additional options.

**On mobile:**

- Tap and hold on a code to enter multi-select mode
- Tap additional codes to add them to your selection
- Use the toolbar that appears at the bottom to perform actions on all selected codes

**On desktop:**

- Long-press on a code to enter multi-select mode
- Click additional codes to add them to your selection
- Use the toolbar that appears at the bottom to perform actions on all selected codes

Available actions in multi-select mode include sharing, tagging, pinning, copying, and trashing multiple codes at once.

### Notes

![Notes field with Primary photos account on Ente Auth mobile edit form](https://docs-assets.ente.com/screenshots/auth-notes-callout.png){width=320px}

Add additional information to your codes using notes. Notes can be added during the process of creating or modifying a code.

### Sharing

![Share codes duration sheet with Share button on Ente Auth mobile](https://docs-assets.ente.com/screenshots/auth-share.png){width=320px}

Securely share codes temporarily with others.

- Long-press (mobile) or right-click (desktop) on a code and choose "Share".
- Select a duration for the shared link: 2 minutes, 5 minutes, or 10 minutes.
- This generates a unique, time-limited link. Recipients can view the codes for the specified duration without gaining access to the underlying secret key. After the link expires, the recipients will no longer be able to view new codes.

### Custom sorting

Customize the order in which your codes are displayed. Ente Auth provides several sorting options:

- Issuer name
- Account name
- Frequently used
- Recently used
- Newest first (codes you added most recently appear at the top)
- Manual (custom drag-and-drop order)

Access the sort menu in the top-right corner (next to the search icon) to change your sorting preference.

![Newest first highlighted on the Edit order sheet on Ente Auth mobile](https://docs-assets.ente.com/screenshots/auth-sort-callout-v4427.png){width=560px}

### Use without an account

![Use without backups entry on Ente Auth mobile login](https://docs-assets.ente.com/screenshots/auth-offline-entry-callout.png){width=320px}

You don't need an account to use Ente Auth. Tap **Continue without an account** on the first screen (**Use without backups** in older versions), and your codes are stored only on your device.

Unlike when using an account, data is not synced or backed up to the cloud. You are responsible for manually backing up your codes.

The local vault is encrypted using a key protected by your device's secure storage. Device transfers and OS backups are not supported recovery methods for codes stored without an account. Create an encrypted export or local backup and keep the backup password safe.

Learn more about [using Ente Auth without an account](offline-mode).

### Display options

![General display toggles on Ente Auth mobile](https://docs-assets.ente.com/screenshots/auth-display.png){width=320px}

Customize how your codes are displayed for optimal usability.

- **Show large icons:** Display codes with larger icons for enhanced visibility.
- **Compact mode:** Switch to a more compact layout to view more codes on the screen simultaneously.
- **Hide codes:** Hide the actual code values for extra privacy. Double-tap a code to reveal it when needed.

### Menu bar mode (macOS) {#menu-bar-mode}

On a Mac, you can run Ente Auth from the menu bar instead of as a regular app window.

1. Open **Settings → General** and turn on **Menubar mode**.
2. Quit and reopen Ente Auth to apply the change.

In menu bar mode:

- Click the Ente Auth icon in the menu bar to show or hide your codes in a small window below the icon. The window hides when you switch to another app.
- Ente Auth doesn't show a Dock icon.
- Right-click the menu bar icon for **Show Window** (opens Ente Auth as a regular, resizable window), **Hide Window**, and **Exit App**.
- Closing the window hides it. Use **Exit App** from the menu bar icon to quit Ente Auth.

To go back to the regular window, turn off **Settings → General → Menubar mode** and restart the app.

### App lock

![App lock settings with toggles on Ente Auth mobile](https://docs-assets.ente.com/screenshots/auth-applock-callout.png){width=320px}

Add an additional layer of protection using the app lock. Choose from the following lock methods:

- **Device lock:** Use the existing lock configured on your device (e.g., Face ID, Touch ID, system password).
- **PIN lock:** Set up a 4-digit PIN code to unlock the app.
- **Password lock:** Set up a password to unlock the app.

Additionally, configure **Auto lock** to automatically lock the app after a specified period of time (options: Immediately, 5s, 15s, 1m, 5m, 30m).

![Auto lock timing sheet with 15s selected on Ente Auth mobile](https://docs-assets.ente.com/screenshots/auth-auto-lock-callout.png){width=320px}

App lock protects access to the app UI. It is not a recovery password for your codes and does not re-encrypt the stored Auth data.

On Android, **Hide content** under `Settings > Security > App lock` blocks screen capture and hides app previews. This can make screenshots, recordings, or screen mirroring appear blank. Turning it off allows capture and can expose your codes, so only do so knowingly and turn it back on when finished. This is separate from **Hide codes**, which hides individual code values in the app.

### Import / Export

Ente Auth offers various import and export options for your codes.

- **Export:** Export your codes in plain text, as an encrypted file, or automatically via the CLI.
- **Import:** Import codes from various other authentication apps.

![Import codes provider list including Open Authenticator on Ente Auth mobile](https://docs-assets.ente.com/screenshots/auth-import-hub-v4427.png){width=560px}

For detailed instructions, refer to the [migration guides](../migration/).

### Deduplicate codes

![Deduplicate codes list with Ente (2) duplicates on Ente Auth mobile](https://docs-assets.ente.com/screenshots/auth-deduplicate-callout.png){width=320px}

If you import codes and end up with duplicates, you can easily remove them. Go to **Settings → Data → Duplicate codes** to find and remove duplicate codes.

### Trash

![Trash view with Restore action on Ente Auth mobile](https://docs-assets.ente.com/screenshots/auth-trash-restore-callout.png){width=320px}

Manage unwanted codes by moving them to the Trash. The Trash is not cleared automatically, giving you the flexibility to restore or permanently delete codes at any time.

- **Trashing a code:** Long-press (mobile) or right-click (desktop) on a code and select "Trash" to move it to the Trash.
- **Viewing trashed codes:** If you have trashed codes, you can view them by selecting the Trash tag.
- **Managing trashed codes:** In the Trash view, you can either permanently delete codes or restore them back to your main list.

### Scan QR

![Scan QR camera with Import from Gallery on Ente Auth mobile](https://docs-assets.ente.com/screenshots/auth-scan-qr-callout.png){width=320px}

Easily add or share entries using QR codes:

- **Add by scanning (mobile):** On mobile (Android and iOS), you can add a new entry by scanning the QR code provided by the service. Access the QR scanner from the SpeedDial button (FAB) in the bottom-right corner.

    This quickly adds the entry to Ente Auth. You can also import QR codes from images saved on your device by using the "Import from Gallery" button available in the QR scanner page itself.

    > [!NOTE]
    >
    > The "Import from Gallery" feature is particularly useful when you have a screenshot or photo of a QR code. Simply save the QR code image to your device and use this feature to import it without needing to display it on another screen.

![Show entry as QR for Stripe auth@ente.com on Ente Auth mobile](https://docs-assets.ente.com/screenshots/auth-show-qr-callout.png){width=320px}

- **Show entry as QR code:** On all apps, you can long-press (mobile) or right-click (desktop) a code and select "QR". This allows you to easily share the complete entry (including the secret) with others by letting them scan the displayed QR code. This can also be used to easily add the same entry to another authenticator app or service.
