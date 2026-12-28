---
title: Security FAQ
description: How Ente Locker protects your data with end-to-end encryption and zero-knowledge architecture
---

# Security FAQ

Answers to common questions about security, encryption, and privacy in Ente Locker.

## Encryption

### How is my data encrypted? {#locker-encryption-method}

Ente Locker uses industry-standard encryption:

- **Encryption**: XChaCha20 and XSalsa20
- **Authentication**: Poly1305 MAC
- **Key derivation**: Argon2id

Your data is encrypted on your device before upload. Only you can decrypt it.

Learn more about [Encryption](/locker/features/security/encryption).

### Can Ente see my data? {#locker-zero-knowledge}

No. Ente operates on a zero-knowledge model:

- Your encryption keys never leave your devices
- Data is encrypted before upload
- Ente's servers only store encrypted data
- We cannot decrypt your data even if required to

### Is my data safe if Ente is breached? {#locker-breach-safety}

Yes. In the event of a server breach:

- Attackers would only get encrypted data
- Without your password, the data cannot be decrypted
- End-to-end encryption protects your content

Your data is as safe as your password is strong.

### Where is my data stored? {#locker-data-location}

Your data is stored in data centers in different countries in the EU. Your
encrypted files are replicated to 2 providers, and our servers and database run
with a third:

- Amsterdam, Netherlands (object storage)
- Frankfurt, Germany (object storage)
- Paris, France (servers and database)

We store 2 copies across 2 providers in 2 countries for reliability.

## Account Security

### What is the recovery key? {#locker-recovery-key}

Your recovery key is a 24-word phrase that can recover your account if you forget your password. It's generated when you create your account.

**Critical**: Store your recovery key securely. Without it, you cannot recover your account if you forget your password and are logged out of all devices, unless you previously set up [Legacy recovery](/locker/features/legacy/).

### I forgot my password. How do I recover my account? {#locker-forgot-password}

**If you're logged in on any device:**

1. Open `Settings > Account > Change password`
2. Follow the prompts to set a new password

**If you're logged out of all devices:**

1. Open the login screen
2. Tap **Forgot Password**
3. Enter your recovery key (24 words)
4. Create a new password

**If you've lost both your password and recovery key:**

Your account cannot be recovered unless you previously set up [Legacy recovery](/locker/features/legacy/). This is by design - it ensures no one else can access your data either.

### Does Locker support two-factor authentication? {#locker-2fa-support}

Yes. Ente Locker supports two types of second factors:

- **Authenticator app (TOTP)**: In Locker, TOTP two-factor authentication can be set up only on the web. Open [locker.ente.com](https://locker.ente.com), open the menu, then open `Security > Two-factor` to scan the QR code or enter the setup key in an authenticator app such as Ente Auth. The Locker mobile apps do not have a TOTP setup option.
- **Passkeys and hardware security keys (WebAuthn/FIDO2, such as YubiKey)**: On mobile, open `Settings > Security > Passkey`. On Locker web, open the menu, then open `Security > Passkeys`.

### Can I change my password? {#locker-change-password}

Yes. Open `Settings > Account > Change password`, enter your current password, then set a new one.

Your data does not need to be re-encrypted when you change your password.

### Is my account shared with Ente Photos? {#locker-shared-account}

Yes. Ente Locker, Ente Photos, and Ente Auth use the same account. Your password, recovery key, and 2FA settings apply to all Ente products.

Your data in each product remains separate.

### How can I delete my account? {#locker-delete-account}

You can delete your account at any time by using the "Delete account" option in the settings. For security reasons, we request you to delete your account on your own instead of contacting support to ask them to delete your account.

Note that Ente Photos, Ente Auth, and Ente Locker data will be deleted when you delete your account (irrespective of which app you delete it from) since Photos, Auth, and Locker use the same underlying account.

If you want to stop using only one app, see [Will deleting my Ente Auth or Locker account also delete my Photos account?](/photos/faq/security-and-privacy#shared-account-deletion).

To know details of how your data is deleted, including when you delete your account, please see https://ente.com/blog/how-ente-deletes-data/.

## Lock Screen

### What happens if biometric authentication fails? {#locker-biometric-fail}

If you use **Device lock**, your device may offer its passcode when biometric authentication fails. Follow the authentication options shown by your device.

A custom Locker PIN or password is a separate app-lock method. It is not a fallback that remains enabled alongside Device lock. Locker stays locked until you authenticate successfully.

### Can I change my PIN? {#locker-change-pin}

Yes. Open `Settings > Security > App lock`, authenticate when prompted, and select **Pin lock** to set and confirm a new PIN.

Your device must have a passcode or screen lock configured before you can open the App lock settings.

### Is lock screen available on all devices? {#locker-lock-screen-availability}

App lock is available in Locker's iOS and Android apps. First configure a passcode or screen lock in your device's system settings, then open `Settings > Security > App lock` in Locker.

You can choose **Device lock**, **Pin lock**, or **Password**. Device lock uses the authentication methods supported by your device, such as Face ID, Touch ID, fingerprint, or its passcode.

See the [Lock screen guide](/locker/features/security/lock-screen) for setup and auto-lock options.

## Related Features

- [Encryption](/locker/features/security/encryption)
- [Lock screen](/locker/features/security/lock-screen)
