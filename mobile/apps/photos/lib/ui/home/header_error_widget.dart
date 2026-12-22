import "dart:async";

import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:ente_strings/ente_strings.dart";
import "package:logging/logging.dart";
import 'package:material_ui/material_ui.dart';
import "package:permission_handler/permission_handler.dart";
import "package:photo_manager/photo_manager.dart";
import 'package:photos/core/errors.dart';
import "package:photos/service_locator.dart";
import "package:photos/services/sync/sync_service.dart";
import 'package:photos/ui/payment/subscription.dart';
import "package:photos/ui/settings/backup/free_space_options.dart";
import 'package:photos/utils/email_util.dart';

class HeaderErrorWidget extends StatelessWidget {
  final Error? _error;

  const HeaderErrorWidget({super.key, required Error? error}) : _error = error;

  static final _logger = Logger("HeaderErrorWidget");
  static bool _isRequestingMediaLocation = false;

  Future<void> _requestMediaLocationAccess() async {
    if (_isRequestingMediaLocation) {
      return;
    }
    _isRequestingMediaLocation = true;
    try {
      PermissionState? state;
      var hasMediaLocation = false;
      try {
        state = await permissionService.requestPhotoManagerPermissions();
        hasMediaLocation = await Permission.accessMediaLocation.isGranted;
      } catch (e, s) {
        _logger.warning("Failed to request media location access", e, s);
      }
      if (state == PermissionState.authorized && hasMediaLocation) {
        await permissionService.onUpdatePermission(state!);
        unawaited(SyncService.instance.sync());
      } else {
        await openAppSettings();
      }
    } catch (e, s) {
      _logger.warning("Failed to open app settings", e, s);
    } finally {
      _isRequestingMediaLocation = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_error is NoActiveSubscriptionError) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 6),
        child: BannerComponent(
          leadingIcon: HugeIcons.strokeRoundedInformationCircle,
          title: context.strings.subscribe,
          subtitle: context.strings.yourSubscriptionHasExpired,
          state: BannerComponentState.failure,
          trailingWidget: const Icon(Icons.arrow_forward),
          onTap: () async {
            await routeToPage(
              context,
              getSubscriptionPage(),
              forceCustomPageRoute: true,
            );
          },
        ),
      );
    } else if (_error is StorageLimitExceededError) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 6),
        child: BannerComponent(
          leadingIcon: HugeIcons.strokeRoundedDatabase,
          title: context.strings.upgrade,
          subtitle: context.strings.storageLimitExceeded,
          state: BannerComponentState.failure,
          trailingWidget: const Icon(Icons.arrow_forward),
          onTap: () async {
            await routeToPage(
              context,
              getSubscriptionPage(),
              forceCustomPageRoute: true,
            );
          },
        ),
      );
    } else if (_error is DeviceStorageFullError) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 6),
        child: BannerComponent(
          leadingIcon: HugeIcons.strokeRoundedAlertCircle,
          title: context.strings.freeUpDeviceSpace,
          subtitle: context.strings.backupPausedFreeUpDeviceStorage,
          state: BannerComponentState.failure,
          trailingWidget: const Icon(Icons.arrow_forward),
          onTap: () async {
            await routeToPage(
              context,
              const FreeUpSpaceOptionsScreen(),
              forceCustomPageRoute: true,
            );
          },
        ),
      );
    } else if (_error is NoMediaLocationAccessError) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 6),
        child: BannerComponent(
          leadingIcon: HugeIcons.strokeRoundedAlertCircle,
          title: context.strings.allowFullPhotoAccess,
          subtitle: context.strings.backupPausedAllowFullPhotoAccess,
          state: BannerComponentState.failure,
          trailingWidget: const Icon(Icons.arrow_forward),
          onTap: () => unawaited(_requestMediaLocationAccess()),
        ),
      );
    } else {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 6),
        child: BannerComponent(
          leadingIcon: HugeIcons.strokeRoundedAlertCircle,
          title: context.strings.backupFailed,
          subtitle: context.strings.couldNotBackUpTryLater,
          state: BannerComponentState.failure,
          trailingWidget: const Icon(Icons.arrow_forward),
          onTap: () {
            sendLogs(
              context,
              context.strings.raiseTicket,
              "support@ente.com",
              subject: context.strings.backupFailed,
            );
          },
        ),
      );
    }
  }
}
