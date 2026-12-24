---
title: Storage and Plans FAQ
description: Frequently asked questions about storage, subscription plans, and pricing in Ente Photos
---

# Storage and Plans

## Understanding Storage

### Why does Ente consume less storage than other providers? {#less-storage-usage}

Most storage providers compute your storage quota in GigaBytes (GBs) by dividing your total bytes uploaded by `1000 x 1000 x 1000`.

Ente on the other hand, computes your storage quota in GibiBytes (GiBs) by dividing your total bytes uploaded by `1024 x 1024 x 1024`.

We decided to leave out the **i** from **GiBs** to reduce noise on our interfaces.

This means that the same file appears to take up less "storage" on Ente compared to providers using GB (base-1000) calculation.

Storage usage in the mobile app is rounded for display, so a small upload may not visibly change the total. To check pending uploads, see [Backup status](/photos/faq/backup-and-sync#check-backup-status).

### Why does Ente show more storage used than my original files? {#storage-includes-thumbnails}

Along with each original, Ente stores a small encrypted thumbnail so your library loads quickly. Each photo thumbnail is typically about 100 KB. A detailed photo or a video thumbnail can be a little larger, and thumbnails count toward your storage. With thousands of photos, this can add a few hundred MB to your usage. Your originals are stored as they are, without compression.

### How does Ente deduplicate photos? {#deduplication}

Ente automatically detects and handles duplicate files during backup to save storage space:

**During uploads:**

- If you try to upload the same file to the same album, Ente will skip it entirely
- If you upload the same file to different albums, Ente creates a symlink (reference) instead of storing it again
- This means storage is only counted once, even if the photo appears in multiple albums

This happens automatically in the background without any action required from you.

Learn more in the [Duplicate detection guide](/photos/features/backup-and-sync/duplicate-detection).

### Does Ente deduplicate across different albums? {#dedup-albums}

Yes! During the initial upload, if the same file is being uploaded to multiple albums, Ente creates symlinks (references) instead of uploading duplicates. This means the storage is only counted once, even if the photo appears in multiple albums.

Learn more in the [Duplicate detection guide](/photos/features/backup-and-sync/duplicate-detection).

### How can I optimize my storage usage? {#optimize-storage}

Ente provides several tools to help you optimize both your device storage and cloud storage:

**Free up device space:**

- Remove backed-up photos from your phone to reclaim device storage
- Photos remain in Ente and can be re-downloaded anytime

**Remove exact duplicates:**

- Find and remove duplicate files across your entire library
- Maintains your album structure while freeing up storage

**Remove similar images:**

- Use ML to find visually similar (but not identical) photos
- Keep only the best shots and delete the rest

**View and delete large files:**

- Identify and delete the largest files taking up storage space

Learn more in the [Storage optimization guide](/photos/features/albums-and-organization/storage-optimization).

### Why is "Free up device space" taking so long? {#free-up-space-slow}

Freeing up a very large number of files at once can take longer than expected.

When you have a large library, free up space album by album instead. Open **On device**, open an album, tap the three-dot menu, and select **Free up device space**.

Smaller batches usually work more reliably.

### Can I free up space for one device folder only? {#free-up-one-folder}

Yes. Free up space album by album instead of clearing everything at once.

1. Open **On device** (device albums).
2. Open the folder or album you want to clear from the device.
3. Tap the three-dot menu and select **Free up device space**.

That removes local copies for photos already backed up in that device album, without requiring a separate multi-folder picker. See also [Why is "Free up device space" taking so long?](#free-up-space-slow).

### Do items in trash count against my storage? {#trash-storage-count}

Items in Ente Trash count toward your Ente storage quota. Photos in Android's system trash use storage on your device. To free up Ente storage, you can:

- Manually empty your trash
- Permanently delete specific items
- Wait for automatic deletion after 30 days

Once files are permanently deleted (either manually or after 30 days), the storage space will be freed up and reflected in your account.

Learn more in [Albums and Organization FAQ](/photos/faq/albums-and-organization#trash).

### I deleted photos from Ente, but my storage didn’t decrease. Why?

Photos deleted from your Ente account move to Trash first, where they still count toward your storage quota.

To free up space immediately, empty Trash from the app. If both trash tabs are shown, select **Ente**. Emptying **Device** only frees storage on your device. Photos in Ente Trash are permanently deleted after 30 days.

### What happens if I exceed my storage limit? {#exceed-storage}

Ente will stop backing up your files and you will receive an email alerting you of the same.

Your backed up files will remain accessible for as long as you have an active subscription.

To continue backing up:

- Upgrade to a higher storage plan, OR
- Delete files you no longer need and empty trash to free up space

## Subscription Plans

### What plans does Ente offer? {#available-plans}

See our [website](https://ente.com#pricing) for the complete list of supported plans and pricing.

We offer:

- **Free plan**: 10 GB storage
- **Paid plans**: Multiple tiers ranging from 50 GB to multiple TBs
- **Monthly and annual billing**: Annual plans offer better value
- **Family plans**: Share your storage with up to 5 family members

### Does Ente offer regional pricing? {#regional-pricing}

No. We keep a single price globally because our infrastructure and payment costs are billed to us in USD/EUR and remain constant across regions. This helps us maintain predictable, sustainable pricing for everyone. If our cost structure changes in the future, we will reassess and update our pricing fairly.

### Is there a forever-free plan? {#free-plan}

Yes, we offer 10 GB of storage for free, forever. The 10 GB is your total storage, not a monthly allowance, so it doesn't reset each month. Everything you back up counts toward it, including items in Trash.

### Does Ente offer a lifetime plan? {#lifetime-plan}

We don't offer lifetime plans. Storage, bandwidth and infrastructure all have recurring costs, so a one-time payment model isn't currently sustainable.

Ente offers monthly and annual plans, and annual plans cost less than paying monthly. You also get 10 GB of storage for free, forever.

See our [website](https://ente.com#pricing) for current plans and prices.

### What happens if my free account becomes inactive? {#inactive-free-account}

If a free account has no active paid subscription and remains inactive for 12 consecutive months, we will notify you at your registered email address multiple times before deleting the account.

If you have configured Legacy with trusted contacts, we will notify those trusted contacts as well, so they have a chance to recover the account if needed.

Visitors opening or viewing your public albums do not count as you using your account. Do not rely on public-link views to keep a free account active.

To keep the account and its data, simply sign in before the date mentioned in the emails.

### What are the limitations of the free plan? {#free-plan-limits}

On the free plan, you cannot:

- Set up family plans

All other features work on the free plan, including:

- Unlimited devices
- End-to-end encryption
- Map view
- Machine learning (face recognition, magic search)
- Creating /receiving shared albums
- Public links (device limit of 10)
- Background sync

### Is there an x GB plan? {#specific-plan-size}

We have experimented quite a bit and have found it hard to design a single structure that fits all needs. Some customers wish for many options, some even wish to go to an extreme of dynamic per GB pricing. Other customers wish to keep everything simple, some even wish for a single unlimited plan.

To keep things fair, our plans don't increase linearly, and the tiers are such that they cover the most requested patterns.

In addition, we also offer [family plans](/photos/features/account/family-plans) so that you can gain more value out of a single subscription.

If you have any queries regarding pricing or require a plan above 2TB, please contact [support@ente.com](mailto:support@ente.com).

### Does my free plan storage stack on top of a paid plan? {#free-storage-stacking}

No. The free plan's 10 GB is replaced, not added to, when you upgrade. Your paid plan's allowance, plus any bonuses included with that plan, becomes your total.

For example, the Starter plan is 50 GB plus a 10 GB bonus (referral code from a friend), which gives 60 GB total. The free plan's 10 GB does not stack on top.

Referral storage is separate and adds on top of your plan, up to the [referral cap](#referral-storage-limit).

## Family Plans

### Does Ente have Family Plans? {#family-plans-faq}

Yes we do! Please check out our announcement post [here](https://ente.com/blog/family-plans).

In brief:

- Your family members can use storage space from your plan without paying extra.
- Ask them to sign up for Ente, and then just add them to your existing plan using the "Manage family" option within your Subscription settings.
- Each member gets their own private space, and cannot see each other's files unless they're shared.
- You can invite 5 family members. So including yourself, it will be 6 people who can share a single subscription, paying only once.

Note that family plans are meant as a way to share storage. For sharing photos, you can create [shared albums and links](/photos/features/sharing-and-collaboration/share).

Learn more in the [Family plans guide](/photos/features/account/family-plans).

### Where do I manage my family plan? {#manage-family-plan}

The path depends on the app:

- **Mobile (Android and iOS):** Open `Settings > Family`.
- **Web and desktop:** Open `Settings > Account > Manage subscription`, then select **Manage family**. You can also open your subscription from the storage card at the top of Settings. There is no separate **Family** item in web or desktop Settings.

On mobile, **Family** appears only when you are signed in to an Ente account. It is not shown in gallery mode. If you use the free plan and are not in a family, this page shows an overview with **View plans**. On web and desktop, **Manage family** appears after you subscribe to a paid plan.

If you manage the family plan, you can see shared storage and members. From there, you can invite people, resend or revoke pending invitations, set storage limits, and remove members.

If you are a member, you cannot manage invitations, members, or storage limits. On mobile, `Settings > Family` shows family storage and active members. Use the top-right menu there to **Leave family plan**. On web and desktop, open **Manage subscription** or the storage card to see the managing account and **Leave family plan**.

Each member's photos stay private unless they choose to share them.

### Where do I manage Family in the apps? {#where-is-family}

The Family entry is not in the same place on every platform.

- **Mobile (Android and iOS):** Open `Settings > Family`. This item appears when you are signed in. It is not shown in gallery mode.
- **Web and desktop:** There is no separate **Family** row in Settings. Open `Settings > Account > Manage subscription`, then **Manage family**. You can also open your subscription from the storage card at the top of Settings.

For invites, limits, and leaving a family, see [Where do I manage my family plan?](#manage-family-plan).

### How many family members can I add to my plan? {#family-members-limit}

You can invite up to 5 family members to your plan. Including yourself, a total of 6 people can share a single subscription while paying only once.

### Do family plan storage amounts stack across members? {#family-storage-stacking}

No. Storage from different accounts does not stack.

When you create a family and add members, everyone in the family shares the storage of the admin's subscription.

(Example: If you have a 1 TB plan and add someone with a 200 GB plan, your family will still have 1 TB total shared storage. Their 200 GB does not combine with yours. Once they join your family, their own individual subscription becomes redundant - they will use the shared family storage instead.)

Family plans are designed to allow multiple people to use a single subscription, not to combine multiple plans into a larger pool.

### Can family members see each other's photos? {#family-privacy}

No. Each family member gets their own private space, and members cannot see each other's files unless they are explicitly shared using Ente's sharing features. Family plans are only for sharing storage space, not for sharing photos automatically.

### Can I set storage limits for family members? {#family-storage-limits}

Yes! As the family plan admin, you can set storage limits for each member:

1. Open [family settings](#manage-family-plan)
2. Find the member you want to limit
3. Click the edit icon
4. Set the storage limit (e.g., 10 GB)
5. Save

If you want to remove any storage limit from a member's account, you can click "Remove Limit" and they can upload photos without any limit (up to the total family plan storage).

### Why does my family member show 0 GB storage after accepting the invite? {#family-member-zero-storage}

If a family member accepted your invitation but their account shows 0 GB of available storage, try these solutions:

**Solution 1: Check if they actually accepted the invite**

Open [family settings](#manage-family-plan), check the "Members" list, and confirm their status shows "Active" (not "Invited" or "Pending"). If still showing as "Invited", ask them to check their email and accept the invitation.

**Solution 2: Check if you've set a storage limit**

Open [family settings](#manage-family-plan), find the member in the list, select the edit option, and check if a storage limit is set to 0 GB or a very low amount. Either increase the limit or click "Remove Limit" to give them unlimited access to the family plan storage.

**Solution 3: Have the member log out and log back in**

1. Ask the family member to log out of their Ente account
2. Have them log back in
3. The storage quota should refresh and show correctly

**Solution 4: Check your total family plan storage**

1. Verify your family plan has available storage
2. If you've exceeded your total plan storage, family members may not be able to upload
3. Consider upgrading your plan or deleting unwanted files

**If the issue persists:**

Contact [support@ente.com](mailto:support@ente.com) with:

- Your email address (family plan admin)
- The family member's email address
- Screenshot of the "Manage family" screen showing the member's status

### Why can't I add a family member? {#cannot-add-family-member}

Common reasons and solutions:

**Problem 1: "You've reached the maximum number of family members"**

- Family plans allow up to 5 additional members (6 total including you)
- Remove an existing member before adding a new one

**Problem 2: "This user is already part of another family plan"**

- Each Ente account can only be part of one family plan at a time
- The person needs to leave their current family plan first
- Or create a new Ente account with a different email

**Problem 3: "Invalid email address" or invitation fails**

- Make sure the email address is correct
- The person must have an Ente account already (ask them to sign up first at [ente.com](https://ente.com))
- If they say they have already signed up, ask them to open Ente Photos and check the email address shown at the top of Settings. Invite them using exactly that address
- If they did not finish signing up, including entering the verification code sent to their email, they need to complete sign-up first
- Free accounts can be invited to family plans

**Problem 4: Family plan not available**

- Family plans are only available for paid subscriptions
- Free plan users cannot create family plans
- Upgrade to any paid plan to access family sharing

**Problem 5: Purchased through App Store**

- Family plans may have limited functionality for App Store purchases
- Consider managing your subscription through [photos.ente.com](https://photos.ente.com) instead

### How do I add a family member who already has a paid subscription? {#add-family-member-existing-subscriber}

1. Subscribe to a paid plan on your account if you have not already.
2. Ask your family member to cancel their existing subscription, then contact [support@ente.com](mailto:support@ente.com) so we can switch their account to the free plan.
3. Once their account is on the free plan, add them via `Settings > Storage/Subscription > Manage subscription > Manage family`, or via `Settings > Account > Manage subscription`.

> [!NOTE]
>
> Each family member gets their own private space. Members cannot see each other's files unless explicitly shared. Family plans are for sharing storage, not for sharing photos automatically.
>
> If an account is ever left on the free plan with no active paid subscription and becomes inactive, the [inactive free-account policy](#inactive-free-account) applies. We will notify the account owner, any family plan members, and any Legacy trusted contacts multiple times before any account deletion.

### How do I remove someone from my family plan? {#remove-family-member}

Open [family settings](#manage-family-plan), find the member you want to remove, select the remove option, and confirm the removal.

**What happens when you remove someone:**

- They lose access to the shared family storage
- Their photos remain in their account but they'll need their own subscription to continue uploading
- They'll revert to the free 10 GB plan unless they purchase their own subscription
- Photos they've already uploaded remain accessible to them

### What happens to referral bonus storage if I join someone's family plan? {#referral-bonus-family-plan}

Referral bonus storage is not included when you join a family plan. You will only have access to the shared family storage.

When you join a family plan, your individual plan (including any referral bonuses) is replaced by the shared family storage. Referral bonus storage does not carry over or get added on top of the family plan.

(Example: If you were on the free 10 GB plan with an additional 10 GB from referrals - 20 GB total - and you join a family plan with 200 GB of storage, you will have access to 200 GB of shared family storage, not 220 GB.)

### Can a family admin reset another family member's account? {#family-admin-reset-account}

Ente accounts are end-to-end encrypted, so another family member or admin cannot reset an account or recover its contents directly.

However, users can set up a trusted Legacy contact for emergency access.

**On mobile:**

Open `Settings > Legacy > Add trusted contact`.

Learn more in the [Legacy contact guide](https://ente.com/help/photos/features/account/legacy/#legacy).

### Can a family admin delete photos from a family member's account? {#family-admin-delete-photos}

No. A family plan only shares storage. Each member's photos stay in their own account, and only the person who uploaded a photo can delete it.

If you share an album with family members and make yourself an admin, you can:

- Remove photos from that album. This doesn't delete them from the owner's account.
- Use [Suggest deletion](/photos/faq/sharing-and-collaboration#suggest-deletion) on mobile to ask the owner to delete them.

To free up family storage, ask each member to delete the photos they no longer need from their own account.

### Are duplicate photos deduplicated across family members? {#family-plan-deduplication}

No. Family plans are a way to share storage, but each family member has their own separate account. Ente cannot deduplicate files across different accounts.

If you and a family member both upload the same photo (for example, from Google Takeout), it will be counted separately in each account's storage usage. Unlike [deduplication within a single account](#deduplication), which avoids counting the same file twice, deduplication does not apply across different accounts in a family plan.

## Student Discounts

### Does Ente offer discounts to students? {#student-discount}

Yes we do!

We believe that privacy should be made accessible to everyone. In this spirit, we offer **30% off** our subscription plans to students.

To apply for this discount, please verify your enrollment status in a school / college / university by writing to [students@ente.com](mailto:students@ente.com) from the email address assigned to you by your institute.

In case you do not have access to such an email address, please send us proof (such as your institute's identity card) that verifies your identity as a student.

Once we've verified your enrollment, we'll reply with a personal coupon code for 30% off. The code can be used by one person only, so please keep it to yourself. Enter it in the **Apply discount code** field before you complete your purchase. See [how to apply a discount code](#apply-discount-code) for the steps.

Please note that these discounts are valid for a year, after which you may reapply to reclaim the discount.

The discount works on monthly and yearly plans. On a monthly plan, enter the code once at checkout and it applies to each monthly payment for 12 months.

**Already subscribed?**

Contact [students@ente.com](mailto:students@ente.com) before your next renewal invoice is generated so we can review your eligibility and help renew the discount on your existing subscription. Include the email address registered with Ente if it differs from your institute email.

You do not need to cancel, resubscribe, or change your billing interval just to look for a coupon field. If an invoice has already been issued, contact us about the options for your account. An adjustment or refund is not automatic.

### Do existing subscribers get a renewal discount? {#renewal-discount}

No. We don't offer a separate renewal or loyalty discount, so your plan renews at the regular price.

Ways to pay less:

- **Switch to a yearly plan.** A year on a yearly plan costs about two months less than paying monthly. See [Can I switch between monthly and yearly plans?](#switch-billing-cycle)
- **Students** can get 30% off, including on an existing subscription. See [Does Ente offer discounts to students?](#student-discount)

You can also [refer friends](#earn-storage-referrals) to earn extra storage at the same subscription price.

## Discount Codes and Referrals

### How do I apply a discount code to my subscription? {#apply-discount-code}

For renewal of an existing student discount, follow the [student discount instructions](#student-discount) instead of changing your plan to enter a promotional code.

If you have a discount code (e.g., from partnerships like Kagi Friends 25% off), follow these steps carefully:

⚠️ **CRITICAL: You MUST apply the discount code BEFORE purchasing your subscription.** Discount codes cannot be applied retroactively to existing purchases.

**Step-by-step process:**

1. Do not purchase through a mobile app store. Discount codes are only available when you buy on [photos.ente.com](https://photos.ente.com) or the desktop app
2. Go to [photos.ente.com](https://photos.ente.com) on a desktop or laptop computer
3. Log in to your Ente account
4. Open `Settings > Account > Manage subscription`
5. Click "Buy subscription" or "Change plan"
6. **BEFORE clicking "Purchase"**, look for the "Apply discount code" field
7. Enter your discount code in the field
8. Click "Apply" to verify the code works
9. Verify the discounted price is shown
10. Complete your purchase

**Important notes:**

- Discount codes only work for **NEW paying customers** (first-time purchases)
- Cannot be applied to existing paid subscriptions
- Must purchase from photos.ente.com or desktop app, NOT mobile app stores

**If you already purchased without applying a code:**

Unfortunately, we cannot apply discount codes retroactively. However, you can:

1. Cancel your current subscription
2. Wait for the subscription period to end
3. Resubscribe using the discount code

Contact [support@ente.com](mailto:support@ente.com) if you have questions about your specific situation.

### Do Ente subscribers get discounts on other privacy apps? {#friends-perks}

Yes. Through [Ente Friends](https://ente.com/friends), paid Ente subscribers can get discounts or free trials from partner services, such as a three-month trial of Kagi's Professional plan or a discount on Tuta. The page lists the current partners and offers.

To claim an offer:

1. Open [ente.com/friends](https://ente.com/friends)
2. Under the offer you want, enter the email address of your Ente account
3. Click **Get coupon**

The code is sent to that email address if the account is on an active paid plan. If you're part of a family plan, the plan admin can claim offers. If you don't receive an email, check your spam folder and make sure you used the email address of your Ente account. Requesting the same offer again resends the same code.

Redeem the code on the partner's website. For help with a partner's service, contact that partner.

## Referral Program

### How can I earn free storage? {#earn-storage-referrals}

Use our [referral program](/photos/features/account/referral-program/):

Open `Settings > Referrals` and share your referral code with friends. New users get an extra 10 GB immediately after applying your code. You get an extra 10 GB when they upgrade to a paid plan.

### How much storage can I earn through referrals? {#referral-storage-limit}

For each friend you refer who upgrades to a paid plan, you receive 10 GB of free storage.

The amount of free storage you can earn is capped to your current plan. This means you can at most **double your storage**. For example, if you're on a 100 GB plan, you can earn another 100 GB (by referring 10 friends), taking your total available storage to 200 GB.

You can keep track of your earned storage and referral details on the _Claim free storage_ screen.

If you refer more paid customers than is allowed by your current plan, the extra storage earned will be reserved and will become usable once you upgrade your plan.

Learn more in the [Referral program](/photos/features/account/referral-program/) guide.

### For how long do I have access to referred storage? {#referral-duration}

Referral bonus storage has no set expiry date, provided there has been no abuse. If you apply a referral code on the free plan, you keep the full 20 GB (10 GB free plus 10 GB referral bonus) without needing a paid subscription, as long as your account stays active. Additional storage earned by referring paid customers remains accessible as long as your plan is active.

### What happens if I refer more people than my plan allows? {#referral-overflow}

If you refer more paid customers than your current plan allows, the extra storage earned will be reserved. This reserved storage will become usable once you upgrade to a higher storage plan.

For example, if you're on a 100 GB plan (max 100 GB earned storage) but refer 15 friends (150 GB worth), the extra 50 GB will be held in reserve until you upgrade to a plan that allows more referral storage.

### What counts as abuse of the referral program? {#referral-abuse}

In case our systems detect abuse, we may notify you and take back credited storage. Examples of abuse include:

- Low quality referrals (users who don't renew their plans)
- Creation of fake accounts
- Coordinated schemes to game the referral system

Legitimate referrals of real users who maintain active subscriptions are never affected by abuse detection.

## Payment Methods

### What payment methods does Ente support? {#supported-payment-methods}

On Web, Desktop and Android, Stripe helps us process payments from all major prepaid and credit card providers.

On iOS, we (have to) use the billing platforms provided by the app store.

Apart from these, we also support PayPal (more details below).

### Can I pay with PayPal? {#paypal-payment}

We support **annual** subscriptions over PayPal.

**How to purchase with PayPal:**

1. Email **paypal@ente.com** from your registered Ente email address
2. In your email, mention the [storage plan](https://ente.com#pricing) of your choice (for example, "200 GB annual plan")
3. We will send you an invoice with a PayPal payment link
4. Complete the payment through PayPal
5. Your account will be upgraded once payment is confirmed

**Important notes:**

- Only annual plans are available via PayPal (monthly plans not supported)
- You must email from the same email address registered with your Ente account
- Invoice generation is manual, so expect a response within 1-2 business days

**Renewing a PayPal plan**

PayPal plans are renewed manually. Before your paid period ends, email [paypal@ente.com](mailto:paypal@ente.com) from your registered Ente email address and mention the annual plan you want to renew. We will send the payment instructions for your renewal.

### Why is my card payment being declined? {#card-declined}

Card payments on web, desktop and Android are processed by Stripe. Most declines come from your bank, not from Ente.

1. Check your bank's app or website for a blocked or pending payment. Approve it, or allow online and international card payments if your bank blocks them.
2. Wait a little before trying again. Several failed attempts in a row can cause further attempts to be blocked for a while.
3. Try again from [photos.ente.com](https://photos.ente.com) in a desktop browser.
4. Try a different card.

If it still fails, you can [pay with PayPal](#paypal-payment) for annual plans, or contact [support@ente.com](mailto:support@ente.com) from your registered email address. Never send your full card number.

### Does Ente store my card details? {#card-security}

Ente does not store any of your sensitive payment related information.

We use [Stripe](https://stripe.com) to handle our card payments, and all of your payment information is sent directly to Stripe's PCI DSS validated servers.

Stripe has been audited by a PCI-certified auditor and is certified to [PCI Service Provider Level 1](https://www.visa.com/splisting/searchGrsp.do?companyNameCriteria=stripe). This is the most stringent level of certification available in the payments industry.

All of this said, if you would still like to pay without sharing your card details, you can pay using PayPal.

### Why does checkout ask for my phone number (Link)? {#stripe-link-phone}

On web, desktop and Android, card payments are processed by Stripe. Stripe may offer **Link**, Stripe's own autofill service for saved payment details, which asks for a phone number to save or verify your Link profile.

Ente does not require your phone number to subscribe. You can skip Link and enter your card details directly on the checkout form.

## Managing Your Subscription

### What happens when my subscription expires? {#subscription-expires}

When your paid plan expires, your photos and files are not deleted straight away. You have time to renew or export them.

**After your plan expires:**

- ✅ Your existing photos and files stay in your account
- ✅ You can still view and download them
- ❌ New backups to Ente Photos and Ente Locker are blocked
- 📧 If your data is scheduled for deletion, we send warning emails with the deletion date

Not every expired account receives a deletion-date email. If you have not received one, contact [support@ente.com](mailto:support@ente.com) to check your account's status. Do not wait for an email to renew or export your data.

**If you receive a deletion-date email:**

- 📧 You receive reminder emails, including one the day before the deletion date
- ✅ You can renew at any time to restore full access
- ✅ You can export your data using the desktop app or CLI

The date in the email is several months after your plan expires.

**After the deletion date:**

- ❌ Your Ente Photos and Ente Locker data is scheduled for deletion
- ❌ Signing in to Ente Photos and Ente Locker is restricted
- ❌ Recovery is not possible once the data is deleted

This applies to Ente Photos and Ente Locker data. Ente Auth codes stored in the same account are not deleted when a Photos subscription expires.

If you can't sign in to renew after your plan expired, email support@ente.com from your account's email address. Support can check your account and help you renew or export your data if it is still available.

If you need more time or are having trouble paying, reply to a warning email if you received one, or contact [support@ente.com](mailto:support@ente.com) as soon as possible.

If you are on a family plan, the family members' data and access are affected too.

**To avoid losing your data:**

1. **Renew your subscription** as soon as possible, and before any deletion date you were given:
    - All your data will be immediately accessible again
    - Uploads will resume automatically
    - No data loss

2. **Export your data** as soon as possible, and before any deletion date you were given:
    - Use the desktop app's export feature
    - Or use the [CLI tool](/cli/photos) for automated export
    - Download all photos to your computer or NAS
    - Learn more in the [Export guide](/photos/migration/export/)

**Can I get my free plan back after my subscription expires?**

Contact [support@ente.com](mailto:support@ente.com) if you want to return to the free plan after a paid subscription expires. Your account may need to be switched back by support even if your usage is already within the free 10 GB allowance. You do not need to delete photos just to meet that allowance if you are already below it.

If your usage is above the free allowance, contact support about your options. Keep a verified export of anything you want to retain before removing files.

**What about subscriptions purchased through app stores?**

If you have a subscription billed through an app store:

- Manage your subscription through the respective app store
- Cancellation policies follow the app store's terms
- The same timeline applies after expiration

### What happens when I upgrade my plan? {#upgrade-plan}

Your new plan will go into effect immediately, and you only have to pay the difference. We will adjust your remaining pro-rated balance on the old plan when invoicing you for the new plan.

**How prorating works for upgrades:**

Prices may change. See our [website](https://ente.com#pricing) for current plans and prices.

When you upgrade, you receive credit for the unused portion of your current plan, which is applied toward the cost of your new plan.

**Example 1: Mid-year upgrade (yearly plans)**

You're 6 months into a 50 GB yearly plan ($29.88/year) and upgrade to 200 GB yearly ($59.88/year):

1. **Unused balance from old plan**: $29.88 ÷ 2 = $14.94 (6 months remaining)
2. **New plan cost**: $59.88/year
3. **Amount you pay now**: $59.88 - $14.94 = **$44.94**
4. **New plan duration**: 1 full year from today

**Example 2: Mid-month upgrade (monthly plans)**

You're 15 days into a 50 GB monthly plan ($2.99/month) and upgrade to 200 GB monthly ($5.99/month):

1. **Unused balance from old plan**: $2.99 × (15/30) = $1.50 (15 days remaining)
2. **New plan cost**: $5.99/month
3. **Amount you pay now**: $5.99 - $1.50 = **$4.49**
4. **New plan duration**: 1 full month from today

**Key points:**

- ✅ Upgrades take effect immediately
- ✅ You get credit for unused time on your old plan
- ✅ Your new renewal date starts from the upgrade date
- ✅ You pay the difference between plans (minus your credit)

**Subscribed through the Apple App Store?**

Plan changes made through the App Store follow Apple's rules. Some changes, such as switching to a plan with a different billing period, start on your next renewal date instead of immediately. The app shows the new plan with the date it starts. You can check the pending change in your Apple subscription settings.

If you'd rather start the new plan now, see [Switching from Apple to direct billing](#apple-direct-billing).

### What happens when I downgrade my plan? {#downgrade-plan}

Your new plan will go into effect immediately. Any extra amount you have paid will be credited to your account. This credit will be discounted from your future invoices.

**How prorating works for downgrades:**

Prices may change. See our [website](https://ente.com#pricing) for current plans and prices.

When you downgrade, you receive credit for the price difference between what you paid and what you would have paid on the lower plan.

**Example 1: Mid-year downgrade (yearly plans)**

You're 6 months into a 200 GB yearly plan ($59.88/year) and downgrade to 50 GB yearly ($29.88/year):

1. **What you paid for old plan**: $59.88
2. **What you would have paid for 6 months of new plan**: $29.88 ÷ 2 = $14.94
3. **What you paid for 6 months of old plan**: $59.88 ÷ 2 = $29.94
4. **Credit to your account**: $29.94 - $14.94 = **$15.00**
5. **When credit is used**: Applied to your next renewal in 6 months
6. **Next invoice (in 6 months)**: $29.88 - $15.00 = **$14.88**

**Example 2: Mid-month downgrade (monthly plans)**

You're 10 days into a 200 GB monthly plan ($5.99/month) and downgrade to 50 GB monthly ($2.99/month):

1. **What you paid for old plan**: $5.99
2. **What you would have paid for 10 days of new plan**: $2.99 × (10/30) = $1.00
3. **What you paid for 10 days of old plan**: $5.99 × (10/30) = $2.00
4. **Credit to your account**: $2.00 - $1.00 = **$1.00**
5. **When credit is used**: Applied to your next renewal in 20 days
6. **Next invoice (in 20 days)**: $2.99 - $1.00 = **$1.99**

**Key points:**

- ✅ Downgrades take effect immediately
- ✅ You get credit for overpayment
- ✅ Credit is automatically applied to future renewals
- ✅ Your renewal date remains the same
- ⚠️ Make sure you don't exceed your new storage limit

If you downgrade all the way back to the free plan, please also see [what happens when a free account becomes inactive](#inactive-free-account). We will notify you, any family plan members, and any Legacy trusted contacts multiple times before deleting an inactive free account.

**Want a refund instead of credit?**

If you prefer to have your credit refunded to your original payment method instead of storing it for future invoices, contact [support@ente.com](mailto:support@ente.com) and we'll assist you.

### Can I switch between monthly and yearly plans? {#switch-billing-cycle}

Yes! Switching between monthly and yearly billing works the same as upgrading or downgrading:

**Monthly to yearly:**

- Treated as an upgrade (yearly plans are better value)
- You get credit for unused days on your monthly plan
- Pay the yearly price minus your credit
- New yearly renewal date starts immediately

**Yearly to monthly:**

- Treated as a downgrade
- You get credit for the price difference
- Credit applied to future monthly renewals
- Renewal date remains the same

The same prorating calculation applies as described above.

### Can I choose the day my subscription renews? {#choose-renewal-date}

Your subscription renews on its current billing date, each month for a monthly plan or each year for a yearly plan. That date starts when you subscribe and can change after a plan change. You can't set a different renewal day for an active subscription.

If you want to subscribe on a particular day, cancel your current subscription and contact [support@ente.com](mailto:support@ente.com). For plans billed directly by Ente, we can help you move to the free plan so you can subscribe again on the day you choose. If you are subscribing for the first time, subscribe on that day.

For plans billed directly by Ente, upgrading or switching from monthly to yearly starts a new renewal date when the change takes effect. Changes to a subscription billed through the Apple App Store follow Apple's rules and may start at the next renewal instead. See [What happens when I upgrade my plan?](#upgrade-plan).

### If I subscribed to a plan with a reference code and a discount, and then need to upgrade/downgrade, what happens to my discount and bonus? {#upgrade-discount-referral}

The referral bonus remains, and the discount stays valid for 12 months even on an upgraded/downgraded plan. The amount is prorated.

### How can I update my payment method? {#update-payment}

You can view and manage your payment method via Settings > click on the Storage (subscription) card at the top > Manage payment method.

You can also access this via Settings > Account > Manage subscription > Manage payment method.

> [!NOTE]
>
> On iOS, the "Manage payment method" option is not available. iOS users must manage their subscriptions and payment methods through the Apple App Store.

You will be able to see all of your previous invoices, with details regarding their payment status. In case of failed payments, you will also have an option to retry those charges.

If you would like to change your payment method entirely (for example, switch between an app store, card, PayPal, or crypto), please contact [support@ente.com](mailto:support@ente.com).

### Switching from Apple to direct billing {#apple-direct-billing}

1. Cancel renewal in your Apple subscription settings. Cancelling renewal can leave your current paid period active until the end date shown by Apple.
2. Contact [support@ente.com](mailto:support@ente.com) about switching the same Ente account to direct billing. Support can check when your account can be moved to the free plan so you can purchase directly.
3. Once the account is ready, sign in to [photos.ente.com](https://photos.ente.com) with the same Ente email address and buy your plan there. Purchasing again inside the iOS app uses Apple billing and may reactivate that subscription.

Apple decides requests for refunds of App Store purchases. Contacting Ente or cancelling renewal does not guarantee a refund.

### Why did I get an "Ente account on hold" email? {#account-on-hold}

We send this email when we try to renew your subscription but the payment doesn't go through. This usually happens when a card has expired, has insufficient funds, or your bank has flagged the payment.

Your photos and files are safe, but new uploads stop until the renewal is paid.

If your subscription is billed through an app store, update your payment details in that store's subscription settings. Store payments cannot be retried from an Ente invoice.

If you pay Ente directly:

We retry a failed renewal automatically over the next few days. If the problem was temporary, for example your bank blocked the payment and has now unblocked it, you don't need to do anything. You'll see the renewal under `Settings > Account > Manage subscription` once it goes through.

If your card has expired or been replaced:

1. Open `Settings > Account > Manage subscription > Manage payment method` in the app, or on [photos.ente.com](https://photos.ente.com).
2. Add your new card or update the expired one.
3. To pay straight away instead of waiting for the next retry, open the unpaid invoice in the invoices list on the same page and retry the payment.

Want to switch to a smaller plan? Pay the current renewal first, then change plans. Any difference is credited to your account. See [What happens when I downgrade my plan?](#downgrade-plan)

If you don't see an unpaid invoice, or want to change your plan at the same time, reply to the email or contact [support@ente.com](mailto:support@ente.com) and we'll help you renew.

If the renewal isn't paid, your plan expires. See [What happens when my subscription expires?](#subscription-expires).

### How can I cancel my subscription? {#cancel-subscription}

For a subscription purchased directly from Ente, open `Settings > Storage/Subscription > Cancel subscription`, or `Settings > Account > Manage subscription > Cancel subscription`.

For a subscription billed through an app store, cancel renewal in that store's subscription settings. Check the end date shown by the store; cancelling renewal does not necessarily end the current paid period immediately.

If you want to switch from Apple to direct billing, follow the [payment-provider transition steps](#apple-direct-billing).

Cancelling renewal does not delete your Ente account. Your paid plan continues until its expiry date. See [What happens when my subscription expires?](#subscription-expires) for what happens next. If you want to keep your photos, export them promptly and before any deletion date in a warning email.

If support helps move your account back to the free plan, the [inactive free-account policy](#inactive-free-account) applies if the account is not used for 12 consecutive months. We will notify you, any family plan members, and any Legacy trusted contacts multiple times before any account deletion.

### I cancelled my plan or it expired. How do I go back to the free plan? {#return-to-free-plan}

When a paid plan is cancelled and runs out, or expires, your account doesn't move to the free plan by itself. Until it does, new backups stay blocked, even if you use less than 10 GB.

To go back to the free plan, email support@ente.com from your account's email address and ask to be moved to the free plan. Support will switch your account. You can then back up again within the free 10 GB, or subscribe again at any time.

If you use more than 10 GB, delete files you no longer need and empty Trash, or ask support about your options. Before removing anything, keep a verified export of the files you want to keep.

## Storage

### How can I earn free storage? {#earn-free-storage}

Use our [referral program](/photos/features/account/referral-program/). New users get an extra 10 GB immediately after applying a referral code. The referrer gets an extra 10 GB when the new user upgrades to a paid plan.

## Inactive Account Email

### Why did I receive this email? {#inactive-account-email-received}

We recently sent an email to accounts that have not shown activity for 12 months as part of our inactive-account policy. Free accounts with no active paid subscription are deleted after 12 consecutive months of inactivity.

We send multiple notices to the registered email address so you have time to sign in and keep the account if you still need it. If the account is part of a family plan, we will also reach out to the family plan members multiple times. If you have configured Legacy with trusted contacts, we will notify those trusted contacts multiple times as well. For more details, see [what happens if a free account becomes inactive](#inactive-free-account).

### I use Ente regularly. Why did I receive this email? {#inactive-but-active}

The email includes the email address associated with the inactive account.

If you are using Ente regularly, check the registered email address shown inside the app to confirm which account you are currently using.

Open Settings in the Ente app. The registered email address will appear at the very top.

### What should I do if I received this email? {#inactive-account-action}

Sign in to the account named in the email before the date specified. Check the registered email address in the app to make sure you are using the correct account. Signing in marks that account as active.

Visitors viewing your public albums do not replace signing in yourself. For details, see the [inactive free-account policy](#inactive-free-account).

### I think this email was sent by mistake {#inactive-account-mistake}

Contact support at [support@ente.com](mailto:support@ente.com) and share a screenshot of the Settings showing the registered email address at the top so we can verify the account.
