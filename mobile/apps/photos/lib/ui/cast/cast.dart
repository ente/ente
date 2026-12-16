import "package:ente_cast/ente_cast.dart";
import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/widgets.dart";
import "package:logging/logging.dart";
import "package:photos/gateways/cast/cast_gateway.dart";
import "package:photos/models/collection/collection.dart";
import "package:photos/service_locator.dart";
import "package:photos/src/rust/api/cast_api.dart";
import "package:photos/theme/ente_theme.dart";
import "package:photos/ui/cast/pair_with_auto.dart";
import "package:photos/ui/cast/pair_with_code.dart";
import "package:photos/ui/components/buttons/button_widget.dart";
import "package:photos/ui/settings/cast/cast_settings_page.dart";
import "package:photos/utils/dialog_util.dart";

Future<void> showCastSheet(
  BuildContext context,
  Collection collection, {
  CastGateway gateway = const CastGateway(),
  CastService? transport,
}) async {
  final l10n = context.strings;
  final textStyle = getEnteTextTheme(context);
  final service = transport ?? castService;
  final showAutoPair = service.isSupported;
  final logger = Logger("showCastSheet");
  if (!flagService.enableMultiCast) {
    final shouldStop = service.getActiveSessions().isNotEmpty;
    if (shouldStop) {
      final result = await showChoiceDialog(
        context,
        title: l10n.stopCastingTitle,
        body: l10n.stopCastingBody,
        firstButtonLabel: l10n.yes,
        secondButtonLabel: l10n.no,
      );
      if (result?.action != ButtonAction.first || !context.mounted) {
        return;
      }
    }
    final dialog = createProgressDialog(context, l10n.pleaseWait);
    await dialog.show();
    try {
      await gateway.revokeAllTokens();
      if (shouldStop) {
        await service.closeActiveCasts();
      }
      await dialog.hide();
    } catch (e, s) {
      await dialog.hide();
      logger.warning("Failed to revoke or stop cast sessions", e, s);
      if (!context.mounted) return;
      await showGenericErrorDialog(context: context, error: e);
      return;
    }
    if (shouldStop) return;
  }
  List<CastSession> sessions = [];
  if (flagService.enableMultiCast) {
    try {
      sessions = await gateway.getAllCastSessions();
    } catch (e, s) {
      logger.severe('Failed to fetch active sessions in cast sheet: ', e, s);
      if (!context.mounted) return;
      await showGenericErrorDialog(context: context, error: e);
      return;
    }
  }
  if (!context.mounted) return;
  return showBottomSheetComponent(
    context: context,
    builder: (sheetContext) => BottomSheetComponent(
      isScrollable: sessions.isNotEmpty,
      initialChildSize: 0.6,
      snapSizes: const [0.6, 1.0],
      snap: true,
      title: l10n.castAlbum,
      actions: [
        if (showAutoPair) ...[
          Text(l10n.pairWithAutoDesc, style: textStyle.smallMuted),
          ButtonComponent(
            label: l10n.autoPair,
            variant: .secondary,
            leading: const HugeIcon(icon: HugeIcons.strokeRoundedTvSmart),
            shouldSurfaceExecutionStates: false,
            onTap: () async {
              Navigator.of(sheetContext).pop();
              if (!context.mounted) return;
              await showPairWithAutoSheet(context, collection);
            },
          ),
        ],
        Text(l10n.pairWithCodeDesc, style: textStyle.smallMuted),
        ButtonComponent(
          label: l10n.pairUsingCode,
          variant: .secondary,
          leading: const HugeIcon(icon: HugeIcons.strokeRoundedTv02),
          shouldSurfaceExecutionStates: false,
          onTap: () async {
            Navigator.of(sheetContext).pop();
            if (!context.mounted) return;
            await showPairWithCodeSheet(context, collection, gateway);
          },
        ),
        if (flagService.enableMultiCast)
          CastSessionsList(
            gateway: gateway,
            showTitle: true,
            fallback: const SizedBox.shrink(),
            initialSessions: sessions,
          ),
      ],
    ),
  );
}
