import "package:ente_components/ente_components.dart";
import "package:ente_strings/ente_strings.dart";
import "package:logging/logging.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/services/collections_service.dart";
import "package:photos/utils/dialog_util.dart";

Future<void> showShareRequestSheet(
  BuildContext context, {
  required PendingShareRequest request,
  required Future<void> Function(bool accept, bool autoAcceptFuture) onRespond,
}) async {
  final strings = context.strings;
  final decision = await showBottomSheetComponent<(bool, bool)>(
    context: context,
    builder: (_) => _ShareRequestSheet(request),
  );
  if (decision == null) return;
  final (accept, autoAcceptFuture) = decision;

  while (true) {
    if (!context.mounted) return;
    final dialog = createProgressDialog(context, strings.pleaseWait);
    await dialog.show();
    try {
      await onRespond(accept, autoAcceptFuture);
      return;
    } catch (error, stack) {
      Logger("ShareRequestSheet").warning("Response failed", error, stack);
    } finally {
      await dialog.hide();
    }
    if (!context.mounted) return;
    final retry = await showErrorBottomSheetComponent<bool>(
      context: context,
      title: strings.error,
      message: strings.somethingWentWrongMessage,
      actionLabel: strings.retry,
      onActionTap: () => Navigator.of(context).pop(true),
    );
    if (retry != true) return;
  }
}

class _ShareRequestSheet extends StatefulWidget {
  const _ShareRequestSheet(this.request);

  final PendingShareRequest request;

  @override
  State<_ShareRequestSheet> createState() => _ShareRequestSheetState();
}

class _ShareRequestSheetState extends State<_ShareRequestSheet> {
  bool _autoAcceptFuture = false;

  @override
  Widget build(BuildContext context) {
    final strings = context.strings;
    final email = widget.request.inviter.email;
    return BottomSheetComponent(
      title: strings.approveRequestQuestion,
      closeTooltip: strings.close,
      message: strings.shareRequestMessage(
        email: email,
        albumName: widget.request.albumName.trim().isEmpty
            ? strings.untitled
            : widget.request.albumName,
      ),
      isScrollable: true,
      shrinkWrap: true,
      actions: [
        LabeledControlComponent(
          control: CheckboxComponent(
            selected: _autoAcceptFuture,
            onChanged: (value) => setState(() => _autoAcceptFuture = value),
          ),
          label: strings.acceptFutureAlbumsFrom(email: email),
          onTap: () => setState(() => _autoAcceptFuture = !_autoAcceptFuture),
        ),
        ButtonComponent(
          label: strings.approve,
          density: .compact,
          shouldSurfaceExecutionStates: false,
          onTap: () => Navigator.of(context).pop((true, _autoAcceptFuture)),
        ),
        ButtonComponent(
          label: strings.reject,
          density: .compact,
          shouldSurfaceExecutionStates: false,
          variant: .secondary,
          onTap: () => Navigator.of(context).pop((false, false)),
        ),
      ],
    );
  }
}
