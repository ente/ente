import "dart:async";

import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/semantics.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/settings/local_settings.dart";
import "package:photos/ui/sharing/share_components.dart";
import "package:photos/ui/sharing/share_options_sheet.dart";

enum _FileShareAction { file, link }

class FileShareButton extends StatefulWidget {
  const FileShareButton({
    required this.canSendLink,
    required this.onSendFile,
    required this.onSendLink,
    this.shareOptionsEnabled = false,
    this.getDefaultShareMode,
    this.onSaveDefaultShareMode,
    super.key,
  });

  final bool canSendLink;
  final FutureOr<void> Function(ShareMode mode) onSendFile;
  final FutureOr<void> Function() onSendLink;
  final bool shareOptionsEnabled;
  final ShareMode? Function()? getDefaultShareMode;
  final Future<void> Function(ShareMode? mode)? onSaveDefaultShareMode;

  @override
  State<FileShareButton> createState() => _FileShareButtonState();
}

class _FileShareButtonState extends State<FileShareButton> {
  ModalRoute<dynamic>? _route;
  bool _sharing = false;

  @override
  void dispose() {
    final route = _route;
    if (route != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (route.isActive) route.navigator?.removeRoute(route);
      });
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final icon = sharePlatformGlyph(context, color: Colors.white);

    if (!widget.shareOptionsEnabled) {
      return IconButton(
        tooltip: context.strings.share,
        icon: icon,
        onPressed: _share,
      );
    }

    return MergeSemantics(
      child: Semantics(
        label: context.strings.share,
        customSemanticsActions: {
          CustomSemanticsAction(
            label: pendingTranslation("Share options"),
          ): () =>
              unawaited(_openShareOptions()),
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onLongPress: _openShareOptions,
          child: IconButton(icon: icon, onPressed: _share),
        ),
      ),
    );
  }

  Future<void> _share() async {
    if (_sharing) return;
    _sharing = true;
    final sendFile = widget.onSendFile;
    final sendLink = widget.onSendLink;
    try {
      final ShareMode mode;
      if (widget.shareOptionsEnabled) {
        final defaultMode = widget.getDefaultShareMode?.call();
        if (defaultMode == null) {
          await _runShareOptionsSheet(currentDefault: null);
          return;
        }
        mode = defaultMode;
      } else {
        mode = ShareMode.original;
      }

      if (!widget.canSendLink) {
        await sendFile(mode);
        return;
      }

      final action = await _showLegacyFileShareSheet(
        defaultMode: widget.shareOptionsEnabled ? mode : null,
      );
      if (!mounted) return;
      switch (action) {
        case _FileShareAction.file:
          await sendFile(mode);
        case _FileShareAction.link:
          await sendLink();
        case null:
          break;
      }
    } finally {
      _sharing = false;
    }
  }

  Future<void> _openShareOptions() async {
    if (_sharing || !widget.shareOptionsEnabled) return;
    _sharing = true;
    try {
      await _runShareOptionsSheet(
        currentDefault: widget.getDefaultShareMode?.call(),
      );
    } finally {
      _sharing = false;
    }
  }

  Future<void> _runShareOptionsSheet({
    required ShareMode? currentDefault,
  }) async {
    final sendFile = widget.onSendFile;
    final sendLink = widget.onSendLink;
    final choice = await showShareOptionsSheet(
      context,
      currentDefault: currentDefault,
      onSaveDefault: widget.onSaveDefaultShareMode,
      canSendLink: widget.canSendLink,
      onRoute: (route) => _route = route,
    );
    if (!mounted) return;
    switch (choice) {
      case ShareFileChoice(:final mode):
        await sendFile(mode);
      case ShareLinkChoice():
        await sendLink();
      case null:
        break;
    }
  }

  Future<_FileShareAction?> _showLegacyFileShareSheet({
    ShareMode? defaultMode,
  }) async {
    final action = await showBottomSheetComponent<_FileShareAction>(
      context: context,
      builder: (sheetContext) {
        _route = ModalRoute.of<_FileShareAction>(sheetContext);
        return _FileShareSheet(defaultMode: defaultMode);
      },
    );
    // UIKit sharing must wait until the sheet's overlay has been removed.
    await _route?.completed;
    _route = null;
    return action;
  }
}

class _FileShareSheet extends StatelessWidget {
  const _FileShareSheet({this.defaultMode});

  final ShareMode? defaultMode;

  @override
  Widget build(BuildContext context) {
    void select(_FileShareAction action) {
      if (ModalRoute.of(context)?.isCurrent ?? false) {
        Navigator.of(context).pop(action);
      }
    }

    final copySubtitle = switch (defaultMode) {
      ShareMode.withoutMetadata => pendingTranslation("Without metadata"),
      ShareMode.original => pendingTranslation("Original"),
      null => context.strings.sendFileToAnotherApp,
    };

    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.95,
      ),
      child: BottomSheetComponent(
        key: const ValueKey("file-share-sheet"),
        title: context.strings.share,
        closeTooltip: context.strings.close,
        content: Flexible(
          child: SingleChildScrollView(
            child: ShareMenuGroup(
              items: [
                ShareMenuItem(
                  key: const ValueKey("file-share-file"),
                  title: context.strings.sendACopy,
                  subtitle: copySubtitle,
                  leading: sharePlatformGlyph(context, size: IconSizes.small),
                  onTap: () => select(_FileShareAction.file),
                ),
                ShareMenuItem(
                  key: const ValueKey("file-share-link"),
                  title: context.strings.sendLink,
                  subtitle: context.strings.shareLinkToThisItem,
                  icon: HugeIcons.strokeRoundedLink02,
                  onTap: () => select(_FileShareAction.link),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
