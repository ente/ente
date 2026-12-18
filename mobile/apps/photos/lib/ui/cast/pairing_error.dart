import "package:ente_strings/ente_strings.dart";
import "package:flutter/widgets.dart";
import "package:photos/src/rust/api/cast_api.dart";
import "package:photos/ui/notification/toast.dart";
import "package:photos/utils/dialog_util.dart";

Future<void> showCastPairingError(BuildContext context, Object error) async {
  final l10n = context.strings;
  final pairingError = error is CastPairError ? error : null;
  switch (pairingError) {
    case CastPairError_DeviceNotFound():
      showToast(context, l10n.deviceNotFound);
    case CastPairError_IpMismatch():
      await showErrorDialog(
        context,
        l10n.castIPMismatchTitle,
        l10n.castIPMismatchBody,
      );
    case CastPairError_Other() || null:
      await showGenericErrorDialog(context: context, error: error);
  }
}
