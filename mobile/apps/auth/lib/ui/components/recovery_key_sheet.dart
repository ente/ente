import 'dart:io' as io;

import 'package:ente_auth/core/configuration.dart';
import 'package:ente_auth/utils/toast_util.dart';
import 'package:ente_components/ente_components.dart';
import 'package:ente_components/hugeicons.dart';
import 'package:ente_configuration/base_configuration.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:ente_utils/share_utils.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

class RecoveryKeySheet extends StatefulWidget {
  final String recoveryKey;

  const RecoveryKeySheet({super.key, required this.recoveryKey});

  @override
  State<RecoveryKeySheet> createState() => _RecoveryKeySheetState();
}

class _RecoveryKeySheetState extends State<RecoveryKeySheet> {
  late final io.File _recoveryKeyFile;
  late final BaseConfiguration _config;

  @override
  void initState() {
    super.initState();
    _config = Configuration.instance;
    _recoveryKeyFile = io.File(
      "${_config.getTempDirectory()}ente-recovery-key.txt",
    );
  }

  @override
  void dispose() {
    if (_recoveryKeyFile.existsSync()) {
      _recoveryKeyFile.deleteSync();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;

    final String recoveryKeyMnemonic = _config.recoveryKeyToMnemonic(
      widget.recoveryKey,
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          context.strings.recoveryKeyOnForgotPassword,
          style: TextStyles.body.copyWith(color: colors.textLight),
        ),
        const SizedBox(height: Spacing.xxl),
        Container(
          decoration: BoxDecoration(
            color: colors.primary,
            borderRadius: BorderRadius.circular(Radii.lg),
          ),
          child: Stack(
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 22,
                  vertical: 24,
                ),
                child: SelectableText(
                  recoveryKeyMnemonic,
                  style: TextStyles.body.copyWith(
                    color: colors.specialWhite,
                    fontFamily: 'monospace',
                    letterSpacing: 0.5,
                    height: 1.5,
                  ),
                  textAlign: TextAlign.justify,
                ),
              ),
              Positioned(
                right: 0,
                top: 0,
                child: IconButtonComponent(
                  variant: IconButtonComponentVariant.secondary,
                  tooltip: 'Copy to clipboard',
                  shouldSurfaceExecutionStates: false,
                  icon: HugeIcon(
                    icon: HugeIcons.strokeRoundedCopy01,
                    size: IconSizes.small,
                    color: colors.specialWhite,
                  ),
                  onTap: () => _copyToClipboard(recoveryKeyMnemonic),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: Spacing.lg),
        Text(
          context.strings.recoveryKeySaveDescription,
          style: TextStyles.body.copyWith(color: colors.textLight),
        ),
        const SizedBox(height: Spacing.xxl),
        ButtonComponent(
          label: 'Share recovery key',
          onTap: () => _shareRecoveryKey(recoveryKeyMnemonic),
        ),
      ],
    );
  }

  Future<void> _copyToClipboard(String recoveryKey) async {
    await Clipboard.setData(ClipboardData(text: recoveryKey));
    if (mounted) {
      showShortToast(context, context.strings.recoveryKeyCopiedToClipboard);
    }
  }

  Future<void> _shareRecoveryKey(String recoveryKey) async {
    try {
      if (!mounted) return;
      if (_recoveryKeyFile.existsSync()) {
        await _recoveryKeyFile.delete();
      }
      _recoveryKeyFile.writeAsStringSync(recoveryKey);

      if (!mounted) return;
      await shareFiles([
        XFile(_recoveryKeyFile.path, mimeType: 'text/plain'),
      ], context: context);
    } catch (e) {
      if (mounted) {
        showShortToast(context, 'Failed to share recovery key');
      }
    }
  }
}

Future<void> showRecoveryKeySheet(
  BuildContext context, {
  required String recoveryKey,
}) {
  return showBottomSheetComponent<void>(
    context: context,
    isDismissible: false,
    enableDrag: false,
    builder: (sheetContext) => BottomSheetComponent(
      title: sheetContext.strings.recoveryKey,
      closeTooltip: sheetContext.strings.close,
      content: RecoveryKeySheet(recoveryKey: recoveryKey),
    ),
  );
}
