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
  late final List<CastSession> sessions;
  try {
    sessions = await gateway.getAllCastSessions();
  } catch (e, s) {
    Logger("showCastSheet").severe("Failed to fetch Cast sessions", e, s);
    if (!context.mounted) return;
    await showGenericErrorDialog(context: context, error: e);
    return;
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
        if ((transport ?? castService).isSupported) ...[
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
