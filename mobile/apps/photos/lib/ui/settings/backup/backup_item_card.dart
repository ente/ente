import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:ente_strings/ente_strings.dart";
import "package:logging/logging.dart";
import 'package:material_ui/material_ui.dart';
import "package:photos/core/constants.dart";
import "package:photos/core/errors.dart";
import "package:photos/models/backup/backup_item.dart";
import "package:photos/models/backup/backup_item_status.dart";
import "package:photos/module/upload/service/file_uploader.dart";
import 'package:photos/theme/ente_theme.dart';
import "package:photos/ui/components/thumbnail_list_item.dart";
import "package:photos/ui/viewer/file/detail_page.dart";
import "package:photos/ui/viewer/file/thumbnail_widget.dart";
import "package:photos/utils/email_util.dart";

class BackupItemCard extends StatelessWidget {
  const BackupItemCard({super.key, required this.item});

  final BackupItem item;

  static final _logger = Logger("BackupItemCard");

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    final file = item.file;
    final folderName = file.deviceFolder ?? "";

    return Padding(
      padding: const EdgeInsets.symmetric(
        vertical: ThumbnailListItem.defaultItemSpacing / 2,
      ),
      child: ThumbnailListItem(
        backgroundColor: thumbnailListItemBackgroundColor(context),
        onTap: () {
          routeToPage(
            context,
            DetailPage(
              DetailPageConfiguration(
                List.unmodifiable([file]),
                0,
                "collection",
              ),
            ),
            forceCustomPageRoute: true,
          );
        },
        leading: ClipRRect(
          borderRadius: BorderRadius.circular(
            ThumbnailListItem.defaultLeadingRadius,
          ),
          child: ThumbnailWidget(
            file,
            key: ValueKey((file.tag, file.updationTime)),
            shouldShowSyncStatus: false,
            placeholderColor: getEnteColorScheme(context).fillFaint,
            diskLoadDeferDuration: galleryThumbnailDiskLoadDeferDuration,
            serverLoadDeferDuration: galleryThumbnailServerLoadDeferDuration,
          ),
        ),
        title: Text.rich(
          TextSpan(
            text: file.displayName,
            style: TextStyles.body.copyWith(color: colors.textBase),
            children: [
              if (folderName.isNotEmpty)
                TextSpan(
                  text: " ($folderName)",
                  style: TextStyles.mini.copyWith(color: colors.textLight),
                ),
            ],
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: SizedBox(
          height:
              MediaQuery.textScalerOf(
                context,
              ).scale(TextStyles.mini.fontSize!) *
              TextStyles.mini.height!,
          child: Align(
            alignment: Alignment.centerLeft,
            child: _statusLine(context),
          ),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (item.status == BackupItemStatus.retry)
              IconButtonComponent(
                icon: const HugeIcon(
                  icon: HugeIcons.strokeRoundedAlertCircle,
                  size: IconSizes.small,
                ),
                size: 48,
                shouldSurfaceExecutionStates: false,
                tooltip: context.strings.backupFailed,
                onTap: () => _showFailureDetails(context),
              ),
            SizedBox.square(
              dimension: IconSizes.large,
              child: item.status == BackupItemStatus.retry
                  ? IconButtonComponent(
                      icon: const HugeIcon(
                        icon: HugeIcons.strokeRoundedRefresh,
                        size: IconSizes.small,
                      ),
                      shouldSurfaceExecutionStates: false,
                      tooltip: context.strings.retry,
                      onTap: _retryUpload,
                    )
                  : null,
            ),
          ],
        ),
      ),
    );
  }

  Widget _statusLine(BuildContext context) {
    final colors = context.componentColors;

    switch (item.status) {
      case BackupItemStatus.uploaded:
        return _StatusLabel(
          label: context.strings.backedUp,
          icon: HugeIcons.strokeRoundedCheckmarkCircle02,
          iconColor: colors.primary,
        );
      case BackupItemStatus.retry:
        return _StatusLabel(
          label: context.strings.failed,
          icon: HugeIcons.strokeRoundedAlert02,
          iconColor: colors.caution,
        );
      case BackupItemStatus.uploading:
        return _UploadProgressBar(progressPercent: item.progressPercent);
      case BackupItemStatus.inQueue:
        return const _UploadProgressBar(progressPercent: 0);
      case BackupItemStatus.inBackground:
        return const _UploadProgressBar(progressPercent: null);
    }
  }

  Future<void> _retryUpload() async {
    try {
      await FileUploader.instance.upload(item.file, item.collectionID);
    } catch (e, s) {
      if (e is SyncStopRequestedError ||
          e is UserCancelledUploadError ||
          e is SilentlyCancelUploadsError) {
        return;
      }
      _logger.warning("Failed to retry upload", e, s);
    }
  }

  void _showFailureDetails(BuildContext context) {
    showBottomSheetComponent<void>(
      context: context,
      isDismissible: true,
      builder: (_) => BottomSheetComponent(
        title: context.strings.backupFailed,
        message: context.strings.sorryBackupFailedDesc,
        illustration: Image.asset("assets/warning-grey.png"),
        actions: [
          ButtonComponent(
            label: context.strings.contactSupport,
            onTap: () async {
              _logger.warning(
                "Backup failed for ${item.file.displayName}",
                item.error,
              );
              await sendLogs(
                context,
                context.strings.contactSupport,
                "support@ente.com",
                postShare: () {},
              );
              if (context.mounted) {
                Navigator.of(context).pop();
              }
            },
          ),
        ],
      ),
    );
  }
}

class _StatusLabel extends StatelessWidget {
  const _StatusLabel({
    required this.label,
    required this.icon,
    required this.iconColor,
  });

  final String label;
  final List<List<dynamic>> icon;
  final Color iconColor;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyles.mini.copyWith(
              color: context.componentColors.textLight,
            ),
          ),
        ),
        const SizedBox(width: Spacing.xs),
        HugeIcon(icon: icon, color: iconColor, size: IconSizes.tiny),
      ],
    );
  }
}

class _UploadProgressBar extends StatelessWidget {
  const _UploadProgressBar({required this.progressPercent});

  static const _finalizingIndicatorValue = 0.995;

  final int? progressPercent;

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    final percent = progressPercent;
    final bar = LinearProgressIndicator(
      value: percent == null
          ? null
          : percent == 99
          ? _finalizingIndicatorValue
          : percent / 100,
      minHeight: 4,
      borderRadius: BorderRadius.circular(2),
      backgroundColor: colors.primaryLight,
      color: colors.primary,
    );
    if (percent == null) {
      return bar;
    }
    return Semantics(value: "$percent%", excludeSemantics: true, child: bar);
  }
}
