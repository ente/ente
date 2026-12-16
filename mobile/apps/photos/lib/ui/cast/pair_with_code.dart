import "package:ente_components/ente_components.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/widgets.dart";
import "package:logging/logging.dart";
import "package:photos/gateways/cast/cast_gateway.dart";
import "package:photos/models/collection/collection.dart";
import "package:photos/service_locator.dart";
import "package:photos/theme/ente_theme.dart";
import "package:photos/ui/cast/pairing_error.dart";

// The parent cast sheet revokes old single-cast sessions before offering pairing.
Future<bool?> showPairWithCodeSheet(
  BuildContext context,
  Collection collection,
  CastGateway gateway,
) async {
  return await showBottomSheetComponent<bool>(
    context: context,
    builder: (_) =>
        _PairWithCodeSheet(collection: collection, gateway: gateway),
  );
}

class _PairWithCodeSheet extends StatefulWidget {
  final Collection collection;
  final CastGateway gateway;

  const _PairWithCodeSheet({required this.collection, required this.gateway});

  @override
  State<_PairWithCodeSheet> createState() => _PairWithCodeSheetState();
}

class _PairWithCodeSheetState extends State<_PairWithCodeSheet> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.strings;
    final logger = Logger("PairWithCodeSheet");
    final textStyles = getEnteTextTheme(context);
    return BottomSheetComponent(
      title: l10n.castAlbum,
      content: Text(
        l10n.castInstruction(castUrl: flagService.castUrl),
        style: textStyles.smallMuted,
      ),
      isKeyboardAware: true,
      actions: [
        TextInputComponent(
          controller: _controller,
          maxLength: 6,
          autocorrect: false,
          autofocus: true,
          hintText: l10n.pairUsingCode,
          keyboardType: .streetAddress,
          textCapitalization: .characters,
        ),
        ButtonComponent(
          label: l10n.pair,
          variant: .primary,
          onTap: () async {
            try {
              await widget.gateway.pair(_controller.text, widget.collection.id);
              if (context.mounted) await Navigator.of(context).maybePop(true);
            } catch (e, s) {
              logger.severe("Failed to pair with code", e, s);
              if (context.mounted) await showCastPairingError(context, e);
              rethrow;
            }
          },
        ),
      ],
    );
  }
}
