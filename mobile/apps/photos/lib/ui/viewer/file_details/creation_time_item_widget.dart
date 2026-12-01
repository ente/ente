import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:flutter/material.dart";
import "package:intl/intl.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/events/pause_video_event.dart";
import "package:photos/models/file/extensions/file_props.dart";
import 'package:photos/models/file/file.dart';
import "package:photos/ui/components/info_item_widget.dart";
import "package:photos/ui/viewer/date/edit_date_sheet.dart";
import "package:photos/ui/viewer/gallery/jump_to_date_gallery.dart";

class CreationTimeItem extends StatefulWidget {
  final EnteFile file;
  final int currentUserID;
  const CreationTimeItem(this.file, this.currentUserID, {super.key});

  @override
  State<CreationTimeItem> createState() => _CreationTimeItemState();
}

class _CreationTimeItemState extends State<CreationTimeItem> {
  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    final dateTime = widget.file.localCaptureDateTime;
    final canEdit =
        (widget.file.ownerID == null ||
            widget.file.ownerID == widget.currentUserID) &&
        widget.file.uploadedFileID != null &&
        !widget.file.isTrash;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: () {
        Bus.instance.fire(PauseVideoEvent());
        routeToPage(context, JumpToDateGallery(fileToJumpTo: widget.file));
      },
      child: InfoItemWidget(
        key: const ValueKey("Creation time"),
        leadingIconWidget: HugeIcon(
          icon: HugeIcons.strokeRoundedCalendar04,
          size: IconSizes.small,
          color: colors.textLight,
        ),
        title: DateFormat.yMMMEd(
          Localizations.localeOf(context).languageCode,
        ).format(dateTime),
        subtitleSection: Future.value([
          Text(
            getTimeIn12hrFormat(dateTime),
            style: TextStyles.mini.copyWith(color: colors.textLight),
          ),
        ]),
        editOnTap: canEdit ? () => _showDateTimePicker(widget.file) : null,
        useMenuStyle: true,
      ),
    );
  }

  void _showDateTimePicker(EnteFile file) async {
    final DateTime? newDate = await showEditDateSheet(context, [
      file,
    ], showHeader: false);
    if (newDate != null) {
      final editedTime = widget.file.pubMagicMetadata?.editedTime;
      if (editedTime != null) {
        widget.file.creationTime = editedTime;
      }
      setState(() {});
    }
  }
}
