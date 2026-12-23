import "package:ente_components/hugeicons.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/service_locator.dart";
import "package:photos/ui/account/email_entry_page.dart";
import "package:photos/ui/growth/referral_screen.dart";
import "package:photos/ui/notification/update/change_log_strings.dart";
import "package:photos/ui/notification/update/kit/change_log_kit.dart";
import "package:photos/ui/notification/update/release/album_screen.dart";
import "package:photos/ui/notification/update/release/post_quantum_demo.dart";
import "package:photos/ui/notification/update/release/video_demo.dart";

ChangeLogRelease changeLogReleaseFor(Locale locale) {
  final text = ChangeLogStrings.of(locale);
  return ChangeLogRelease(
    summary: text.summary,
    stories: [
      ChangeLogStory(
        title: text.memoryVideos.$1,
        description: text.memoryVideos.$2,
        tone: ChangeLogTone.pink,
        visual: const ChangeLogVideoDemo(),
        photos: ChangeLogVideoDemo.photos,
      ),
      ChangeLogStory(
        title: text.postQuantum.$1,
        description: text.postQuantum.$2,
        tone: ChangeLogTone.indigo,
        visual: const ChangeLogPostQuantumDemo(),
        photos: ChangeLogAlbumScreen.photos,
      ),
    ],
    notes: [
      ChangeLogNote(
        title: text.details.$1,
        description: text.details.$2,
        icon: HugeIcons.strokeRoundedInformationCircle,
      ),
      ChangeLogNote(
        title: text.placeMap.$1,
        description: text.placeMap.$2,
        icon: HugeIcons.strokeRoundedMapsLocation02,
      ),
      ChangeLogNote(
        title: text.battery.$1,
        description: text.battery.$2,
        icon: HugeIcons.strokeRoundedBatteryFull,
      ),
    ],
    offer: isLocalGalleryMode
        ? ChangeLogOffer(
            label: text.signUp,
            icon: HugeIcons.strokeRoundedUserAdd01,
            onTap: (context) => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const EmailEntryPage(referralSource: "Offline"),
              ),
            ),
          )
        : ChangeLogOffer(
            label: text.giftStorage,
            badge: "10 GB",
            icon: HugeIcons.strokeRoundedGift,
            onTap: (context) =>
                openReferralScreen(context, showLoadingDialog: true),
          ),
  );
}
