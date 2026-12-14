import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_strings/ente_strings.dart";
import 'package:flutter/material.dart';
import "package:photos/core/event_bus.dart";
import "package:photos/events/file_caption_updated_event.dart";
import 'package:photos/models/file/file.dart';
import "package:photos/ui/notification/toast.dart";
import 'package:photos/utils/magic_util.dart';

class FileCaptionReadyOnly extends StatelessWidget {
  final String caption;

  const FileCaptionReadyOnly({super.key, required this.caption});

  @override
  Widget build(BuildContext context) {
    return Text(
      caption,
      style: TextStyles.body.copyWith(color: context.componentColors.textLight),
    );
  }
}

class FileCaptionWidget extends StatefulWidget {
  final EnteFile file;
  final ValueChanged<bool>? onPendingEditChanged;

  const FileCaptionWidget({
    required this.file,
    this.onPendingEditChanged,
    super.key,
  });

  @override
  State<FileCaptionWidget> createState() => _FileCaptionWidgetState();
}

class _FileCaptionWidgetState extends State<FileCaptionWidget>
    with AutomaticKeepAliveClientMixin<FileCaptionWidget> {
  static const int maxLength = 5000;

  final _textController = TextEditingController();
  final _focusNode = FocusNode();
  String? editedCaption;
  late String defaultHintText = context.strings.fileInfoAddDescHint;

  @override
  void initState() {
    super.initState();
    editedCaption = widget.file.caption;
    if (editedCaption != null && editedCaption!.isNotEmpty) {
      _textController.text = editedCaption!;
    }
  }

  @override
  void dispose() {
    _textController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: TextInputComponent(
            controller: _textController,
            focusNode: _focusNode,
            hintText: defaultHintText,
            maxLength: maxLength,
            minLines: 1,
            maxLines: 10,
            textCapitalization: TextCapitalization.sentences,
            keyboardType: TextInputType.multiline,
            onChanged: (value) {
              setState(() {
                editedCaption = value;
              });
              _notifyPendingEditChanged();
            },
          ),
        ),
        const SizedBox(width: Spacing.sm),
        IconButtonComponent(
          variant: IconButtonComponentVariant.green,
          tooltip: context.strings.done,
          icon: const HugeIcon(icon: HugeIcons.strokeRoundedTick02),
          onTap: _hasPendingCaptionEdit ? onDoneTap : null,
        ),
      ],
    );
  }

  Future<void> _onDoneClick(BuildContext context) async {
    if (_hasPendingCaptionEdit) {
      final isSuccessful = await editFileCaption(
        context,
        widget.file,
        editedCaption!,
      ).then((isSuccess) => _onEditFileFinish(isSuccess));
      if (isSuccessful && mounted) {
        setState(() {});
        _notifyPendingEditChanged();
      }
    }
  }

  void onDoneTap() {
    _focusNode.unfocus();
    _onDoneClick(context);
  }

  bool get _hasPendingCaptionEdit =>
      editedCaption != null && editedCaption != (widget.file.caption ?? '');

  @override
  bool get wantKeepAlive => _hasPendingCaptionEdit;

  void _notifyPendingEditChanged() {
    updateKeepAlive();
    widget.onPendingEditChanged?.call(_hasPendingCaptionEdit);
  }

  bool _onEditFileFinish(bool isSuccess) {
    if (!mounted) {
      return isSuccess;
    }
    if (isSuccess) {
      widget.file.pubMagicMetadata?.caption = editedCaption;
      final generatedID = widget.file.generatedID;
      if (generatedID != null) {
        Bus.instance.fire(FileCaptionUpdatedEvent(generatedID));
      }
      return true;
    } else {
      showShortToast(context, context.strings.somethingWentWrong);
      return false;
    }
  }
}
