import "dart:async";
import "dart:io";

import "package:cupertino_ui/cupertino_ui.dart";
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
    this.onSendFileWithMode,
    super.key,
  });

  final bool canSendLink;
  final FutureOr<void> Function() onSendFile;
  final FutureOr<void> Function() onSendLink;
  final bool shareOptionsEnabled;
  final ShareMode? Function()? getDefaultShareMode;
  final Future<void> Function(ShareMode mode)? onSaveDefaultShareMode;
  final FutureOr<void> Function(ShareMode mode)? onSendFileWithMode;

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
    final icon = Platform.isAndroid
        ? const HugeIcon(
            icon: HugeIcons.strokeRoundedShare08,
            color: Colors.white,
          )
        : const Icon(CupertinoIcons.share, color: Colors.white);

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

  Future<void> _sendFileWithMode(ShareMode mode) async {
    final sendWithMode = widget.onSendFileWithMode;
    if (sendWithMode != null) {
      await sendWithMode(mode);
    } else {
      await widget.onSendFile();
    }
  }

  Future<void> _share() async {
    if (_sharing) return;
    _sharing = true;
    final sendFile = widget.onSendFile;
    final sendLink = widget.onSendLink;
    try {
      if (!widget.shareOptionsEnabled) {
        if (!widget.canSendLink) {
          await sendFile();
          return;
        }
        final action = await _showLegacyFileShareSheet();
        if (!mounted) return;
        switch (action) {
          case _FileShareAction.file:
            await sendFile();
          case _FileShareAction.link:
            await sendLink();
          case null:
            break;
        }
        return;
      }

      final defaultMode = widget.getDefaultShareMode?.call();
      if (defaultMode == null) {
        await _runShareOptionsSheet(currentDefault: null);
        return;
      }

      if (!widget.canSendLink) {
        await _sendFileWithMode(defaultMode);
        return;
      }

      final action = await _showLegacyFileShareSheet();
      if (!mounted) return;
      switch (action) {
        case _FileShareAction.file:
          await _sendFileWithMode(defaultMode);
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
    final sendLink = widget.onSendLink;
    final saveDefault = widget.onSaveDefaultShareMode;
    final choice = await showShareOptionsSheet(
      context,
      currentDefault: currentDefault,
      canSendLink: widget.canSendLink,
      onRoute: (route) => _route = route,
    );
    if (!mounted) return;
    switch (choice) {
      case ShareFileChoice(:final mode, :final saveAsDefault):
        if (saveAsDefault && saveDefault != null) {
          await saveDefault(mode);
        }
        if (!mounted) return;
        await _sendFileWithMode(mode);
      case ShareLinkChoice():
        await sendLink();
      case null:
        break;
    }
  }

  Future<_FileShareAction?> _showLegacyFileShareSheet() async {
    final action = await showBottomSheetComponent<_FileShareAction>(
      context: context,
      builder: (sheetContext) {
        _route = ModalRoute.of<_FileShareAction>(sheetContext);
        return const _FileShareSheet();
      },
    );
    // UIKit sharing must wait until the sheet's overlay has been removed.
    await _route?.completed;
    _route = null;
    return action;
  }
}

class _FileShareSheet extends StatelessWidget {
  const _FileShareSheet();

  @override
  Widget build(BuildContext context) {
    void select(_FileShareAction action) {
      if (ModalRoute.of(context)?.isCurrent ?? false) {
        Navigator.of(context).pop(action);
      }
    }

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
                  subtitle: context.strings.sendFileToAnotherApp,
                  icon: Platform.isAndroid
                      ? HugeIcons.strokeRoundedShare08
                      : null,
                  leading: Platform.isAndroid
                      ? null
                      : Icon(
                          CupertinoIcons.share,
                          size: IconSizes.small,
                          color: context.componentColors.textLight,
                        ),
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
