import "dart:io";

import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/cupertino.dart";
import "package:flutter/material.dart";
import "package:photos/settings/local_settings.dart";
import "package:photos/ui/sharing/share_components.dart";

sealed class ShareSheetChoice {
  const ShareSheetChoice();
}

final class ShareFileChoice extends ShareSheetChoice {
  const ShareFileChoice({required this.mode, required this.saveAsDefault});

  final ShareMode mode;
  final bool saveAsDefault;
}

final class ShareLinkChoice extends ShareSheetChoice {
  const ShareLinkChoice();
}

Future<ShareSheetChoice?> showShareOptionsSheet(
  BuildContext context, {
  required ShareMode? currentDefault,
  bool canSendLink = false,
  int? itemCount,
  void Function(ModalRoute<ShareSheetChoice>?)? onRoute,
}) async {
  ModalRoute<ShareSheetChoice>? route;
  final choice = await showBottomSheetComponent<ShareSheetChoice>(
    context: context,
    builder: (sheetContext) {
      route = ModalRoute.of<ShareSheetChoice>(sheetContext);
      onRoute?.call(route);
      return ShareOptionsSheet(
        currentDefault: currentDefault,
        canSendLink: canSendLink,
        itemCount: itemCount,
      );
    },
  );
  // UIKit sharing must wait until the sheet's overlay has been removed.
  await route?.completed;
  onRoute?.call(null);
  return choice;
}

class ShareOptionsSheet extends StatefulWidget {
  const ShareOptionsSheet({
    required this.currentDefault,
    this.canSendLink = false,
    this.itemCount,
    super.key,
  });

  final ShareMode? currentDefault;
  final bool canSendLink;
  final int? itemCount;

  @override
  State<ShareOptionsSheet> createState() => _ShareOptionsSheetState();
}

class _ShareOptionsSheetState extends State<ShareOptionsSheet> {
  bool _saveAsDefault = true;

  void _select(ShareSheetChoice choice) {
    if (ModalRoute.of(context)?.isCurrent ?? false) {
      Navigator.of(context).pop(choice);
    }
  }

  void _toggleSaveAsDefault() {
    setState(() => _saveAsDefault = !_saveAsDefault);
  }

  String get _title {
    final count = widget.itemCount;
    final label = switch (count) {
      null => pendingTranslation("Share as"),
      1 => pendingTranslation("Share 1 item as"),
      _ => pendingTranslation(
        "Share {count} items as",
      ).replaceAll("{count}", "$count"),
    };
    return "$label (i)";
  }

  String? _tagFor(ShareMode mode) {
    if (widget.currentDefault == null) {
      return mode == ShareMode.withoutMetadata
          ? pendingTranslation("Recommended")
          : null;
    }
    return widget.currentDefault == mode ? pendingTranslation("Default") : null;
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.95,
      ),
      child: BottomSheetComponent(
        key: const ValueKey("share-options-sheet"),
        title: _title,
        closeTooltip: context.strings.close,
        content: Flexible(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                MenuGroupComponent(
                  showDividers: true,
                  backgroundColor: colors.fillLight,
                  borderRadius: Radii.buttonBorder,
                  dividerPadding: const EdgeInsetsDirectional.only(
                    start: Spacing.md + 36 + Spacing.md,
                    end: Spacing.md,
                  ),
                  items: [
                    _ShareModeRow(
                      key: const ValueKey("share-mode-without-metadata"),
                      title: pendingTranslation("Without metadata"),
                      subtitle: pendingTranslation(
                        "Full resolution. Removes location, dates and camera details.",
                      ),
                      badge: _tagFor(ShareMode.withoutMetadata),
                      leading: HugeIcon(
                        icon: HugeIcons.strokeRoundedLocationOffline01,
                        color: colors.textLight,
                        size: IconSizes.small,
                        strokeWidth: 1.6,
                      ),
                      onTap: () => _select(
                        ShareFileChoice(
                          mode: ShareMode.withoutMetadata,
                          saveAsDefault: _saveAsDefault,
                        ),
                      ),
                    ),
                    _ShareModeRow(
                      key: const ValueKey("share-mode-smaller"),
                      title: pendingTranslation("Smaller"),
                      subtitle: pendingTranslation(
                        "2048 px JPEG photos and 720p videos. Metadata removed.",
                      ),
                      badge: _tagFor(ShareMode.smaller),
                      leading: HugeIcon(
                        icon: HugeIcons.strokeRoundedSquareArrowShrink01,
                        color: colors.textLight,
                        size: IconSizes.small,
                        strokeWidth: 1.6,
                      ),
                      onTap: () => _select(
                        ShareFileChoice(
                          mode: ShareMode.smaller,
                          saveAsDefault: _saveAsDefault,
                        ),
                      ),
                    ),
                    _ShareModeRow(
                      key: const ValueKey("share-mode-original"),
                      title: pendingTranslation("Original"),
                      subtitle: pendingTranslation(
                        "Exactly as saved, including all metadata.",
                      ),
                      badge: _tagFor(ShareMode.original),
                      leading: HugeIcon(
                        icon: HugeIcons.strokeRoundedImage01,
                        color: colors.textLight,
                        size: IconSizes.small,
                        strokeWidth: 1.6,
                      ),
                      onTap: () => _select(
                        ShareFileChoice(
                          mode: ShareMode.original,
                          saveAsDefault: _saveAsDefault,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: Spacing.md),
                Material(
                  key: const ValueKey("share-mode-save-default-row"),
                  color: Colors.transparent,
                  child: InkWell(
                    onTap: _toggleSaveAsDefault,
                    borderRadius: Radii.buttonBorder,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 48),
                      child: Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: Spacing.xs,
                            vertical: Spacing.xs,
                          ),
                          child: LabeledControlComponent(
                            control: CheckboxComponent(
                              key: const ValueKey("share-mode-save-default"),
                              selected: _saveAsDefault,
                              onChanged: (value) =>
                                  setState(() => _saveAsDefault = value),
                            ),
                            label: pendingTranslation("Use this every time"),
                            subtitle: pendingTranslation(
                              "Long-press Share to change this later.",
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                if (widget.canSendLink) ...[
                  const SizedBox(height: Spacing.lg),
                  ShareMenuGroup(
                    items: [
                      ShareMenuItem(
                        key: const ValueKey("file-share-link"),
                        title: context.strings.sendLink,
                        subtitle: context.strings.shareLinkToThisItem,
                        icon: HugeIcons.strokeRoundedLink02,
                        trailing: _shareGlyph(context),
                        onTap: () => _select(const ShareLinkChoice()),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

Widget _shareGlyph(BuildContext context) {
  final color = context.componentColors.textLight;
  return ExcludeSemantics(
    child: Platform.isAndroid
        ? HugeIcon(
            icon: HugeIcons.strokeRoundedShare08,
            color: color,
            size: IconSizes.small,
            strokeWidth: 1.6,
          )
        : Icon(CupertinoIcons.share, size: IconSizes.small, color: color),
  );
}

class _ShareModeRow extends StatelessWidget {
  const _ShareModeRow({
    required this.title,
    required this.subtitle,
    required this.leading,
    required this.onTap,
    this.badge,
    super.key,
  });

  final String title;
  final String subtitle;
  final String? badge;
  final Widget leading;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final badgeFill = isDark ? colors.greenStroke : colors.greenLight;
    final badgeText = isDark ? colors.primary : colors.greenDarker;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: Spacing.md,
            vertical: 9,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              SizedBox.square(dimension: 36, child: Center(child: leading)),
              const SizedBox(width: Spacing.md),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: Spacing.sm,
                      runSpacing: Spacing.xs,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          title,
                          style: TextStyles.body.copyWith(
                            color: colors.textBase,
                          ),
                        ),
                        if (badge != null)
                          DecoratedBox(
                            decoration: BoxDecoration(
                              color: badgeFill,
                              borderRadius: BorderRadius.circular(Radii.sm),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: Spacing.sm,
                                vertical: 2,
                              ),
                              child: Text(
                                badge!,
                                style: TextStyles.mini.copyWith(
                                  color: badgeText,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: Spacing.xs),
                    Text(
                      subtitle,
                      style: TextStyles.mini.copyWith(color: colors.textLight),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: Spacing.md),
              _shareGlyph(context),
            ],
          ),
        ),
      ),
    );
  }
}
