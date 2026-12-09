import "dart:async";

import "package:ente_components/hugeicons.dart";
import "package:flutter/material.dart";
import "package:photos/service_locator.dart";
import "package:photos/ui/account/email_entry_page.dart";
import "package:photos/ui/growth/referral_screen.dart";
import "package:photos/ui/notification/update/change_log_strings.dart";
import "package:photos/ui/notification/update/kit/change_log_kit.dart";
import "package:photos/ui/notification/update/release/approval_demo.dart";
import "package:photos/ui/notification/update/release/map_demo.dart";
import "package:photos/ui/notification/update/release/picture_in_picture_demo.dart";
import "package:photos/ui/viewer/search/search_map_navigation.dart";

ChangeLogRelease changeLogReleaseFor(Locale locale) {
  final text = ChangeLogStrings.of(locale);
  return ChangeLogRelease(
    summary: text.summary,
    stories: [
      ChangeLogStory(
        title: text.map.$1,
        description: text.map.$2,
        tone: ChangeLogTone.blue,
        visual: const ChangeLogMapDemo(),
        onTakeALook: (context) => unawaited(openSearchMap(context)),
      ),
      ChangeLogStory(
        title: text.pictureInPicture.$1,
        description: text.pictureInPicture.$2,
        tone: ChangeLogTone.purple,
        visual: const ChangeLogPictureInPictureDemo(),
      ),
      ChangeLogStory(
        title: text.approval.$1,
        description: text.approval.$2,
        tone: ChangeLogTone.pink,
        visual: const ChangeLogApprovalDemo(),
      ),
    ],
    notes: [
      ChangeLogNote(
        title: text.sharedUploads.$1,
        description: text.sharedUploads.$2,
        icon: HugeIcons.strokeRoundedCloudUpload,
      ),
      ChangeLogNote(
        title: text.backupStatus.$1,
        description: text.backupStatus.$2,
        icon: HugeIcons.strokeRoundedCloudSavingDone01,
      ),
      ChangeLogNote(
        title: text.subscriptionHelp.$1,
        description: text.subscriptionHelp.$2,
        icon: HugeIcons.strokeRoundedHelpCircle,
      ),
      ChangeLogNote(
        title: text.freeUpSpace.$1,
        description: text.freeUpSpace.$2,
        icon: HugeIcons.strokeRoundedRocket01,
        audience: const ChangeLogAudience(isAndroidOnly: true),
      ),
    ],
    offer: isLocalGalleryMode
        ? ChangeLogOffer(
            label: text.signUp,
            icon: HugeIcons.strokeRoundedUserAdd01,
            onTap: (context) => unawaited(
              Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) =>
                      const EmailEntryPage(referralSource: "Offline"),
                ),
              ),
            ),
          )
        : ChangeLogOffer(
            label: text.giftStorage,
            badge: "10 GB",
            icon: HugeIcons.strokeRoundedGift,
            onTap: (context) =>
                unawaited(openReferralScreen(context, showLoadingDialog: true)),
          ),
  );
}
