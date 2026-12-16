import 'package:collection/collection.dart';
import 'package:ente_components/hugeicons.dart';
import 'package:ente_qr_ui/ente_qr_ui.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:photos/models/collection/collection.dart';
import 'package:photos/services/collections_service.dart';
import 'package:photos/ui/notification/toast.dart';
import 'package:photos/ui/sharing/share_components.dart';
import 'package:photos/utils/share_util.dart';

class PublicLinkEnabledActionsWidget extends StatelessWidget {
  final Collection collection;
  final GlobalKey? sendLinkButtonKey;
  final List<Widget> additionalItems;
  final bool showEmbedHtml;
  final bool showShareActions;

  const PublicLinkEnabledActionsWidget({
    super.key,
    required this.collection,
    this.sendLinkButtonKey,
    this.additionalItems = const [],
    this.showEmbedHtml = false,
    this.showShareActions = true,
  });

  @override
  Widget build(BuildContext context) {
    if (!collection.hasLink) {
      return const SizedBox.shrink();
    }

    final bool hasExpired =
        collection.publicURLs.firstOrNull?.isExpired ?? false;
    final items = <Widget>[];

    if (hasExpired) {
      items.add(
        ShareMenuItem(
          title: context.strings.linkHasExpired,
          leading: const Icon(Icons.error_outline_rounded),
          isDestructive: true,
          isDisabled: true,
        ),
      );
    } else {
      String url() => CollectionsService.instance.getPublicUrl(collection);
      final GlobalKey effectiveKey = sendLinkButtonKey ?? GlobalKey();
      items.addAll([
        ShareMenuItem(
          title: context.strings.copyLink,
          icon: HugeIcons.strokeRoundedCopy01,
          showOnlyLoadingState: true,
          onTap: () async {
            await Clipboard.setData(ClipboardData(text: url()));
            if (!context.mounted) return;
            showShortToast(context, context.strings.linkCopiedToClipboard);
          },
        ),
        if (showEmbedHtml)
          ShareMenuItem(
            title: context.strings.copyEmbedHtml,
            leading: const Icon(Icons.code_rounded),
            onTap: () async {
              final embedHtml = CollectionsService.instance.getEmbedHtml(
                collection,
              );
              await Clipboard.setData(ClipboardData(text: embedHtml));
              if (!context.mounted) return;
              showShortToast(context, context.strings.linkCopiedToClipboard);
            },
          ),
        if (showShareActions) ...[
          ShareMenuItem(
            key: effectiveKey,
            title: context.strings.sendLink,
            icon: HugeIcons.strokeRoundedSent,
            onTap: () async {
              await shareAlbumLink(
                context,
                url(),
                effectiveKey,
                albumName: collection.displayName,
                albumDescription: collection.displayDescription,
              );
            },
          ),
          ShareMenuItem(
            title: context.strings.sendQrCode,
            icon: HugeIcons.strokeRoundedQrCode,
            onTap: () async {
              final data = url();
              await showDialog<void>(
                context: context,
                builder: (BuildContext dialogContext) {
                  return QrCodeDialog(
                    data: data,
                    title: collection.displayName,
                    accentColor: const Color(0xFF08C225),
                    shareFileName: 'ente_qr_${collection.displayName}.png',
                    shareText:
                        'Scan this QR code to view my ${collection.displayName} album on ente',
                    dialogTitle: context.strings.qrCode,
                    shareButtonText: context.strings.share,
                    logoAssetPath: 'assets/qr_logo.png',
                    branding: const QrSvgBranding(
                      assetPath: 'assets/ente-branding.svg',
                    ),
                  );
                },
              );
            },
          ),
        ],
      ]);
    }

    items.addAll(additionalItems);
    return ShareMenuGroup(items: items);
  }
}
