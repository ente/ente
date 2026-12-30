---
title: Using Ente Auth without an account - Auth
description: Guidelines for backing up and recovering Ente Auth codes when you use the app without an account
---

# Using Ente Auth without an account

Ente Auth does not need an account. Tap **Continue without an account** on the first screen (**Use without backups** in older versions). Your codes are then stored only on that device. They are not synced to Ente and cannot be restored from Ente's servers.

You can [create an account later](/auth/faq/#enable-backup-later) and keep your codes.

Desktop and direct-download Android builds may still contact Ente to check for app updates when launched, even when you use the app without an account.

## How your codes are stored

The local vault is encrypted using a key protected by the device's secure storage, such as the OS keychain, keyring, credential store, or secure storage service. If that secure-storage key becomes unavailable, Ente cannot recover the vault from the local database alone.

Device transfers and OS backups are not supported recovery methods for these codes. They may not include the secure-storage key, or the restored key may not be usable on the new system.

## Before device or OS changes

If you use Ente Auth without an account, create an encrypted export or local backup before resetting credentials, reinstalling your OS, transferring devices, restoring a device backup, or making major system changes. Verify that you know the backup password, and store the backup or export file in a separate location you can access after the change.

## App lock is not a recovery password

App lock protects access to the app UI. It is not a recovery password for your codes and does not re-encrypt the stored Auth data.

## Back up your codes

Open `Settings > Data > Local backup` to enable automatic local backups, or create an encrypted export from the Data settings. Keep your backup or export files and password somewhere safe.

![Menu button, Data, then Local backup highlighted, then the Local backup screen on Ente Auth mobile](https://docs-assets.ente.com/screenshots/auth-settings-local-backup-path-v4427.png){width=560px}

If Ente Auth cannot access your codes, follow the [recovery steps](/auth/troubleshooting/offline-codes-unavailable) before resetting the app.
