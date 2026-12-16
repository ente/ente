import "package:ente_components/ente_components.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/foundation.dart" show ValueListenable;
import "package:material_ui/material_ui.dart";

class SharePrepareDialog extends StatelessWidget {
  const SharePrepareDialog({
    required this.title,
    required this.doneListenable,
    required this.statusListenable,
    required this.total,
    required this.onCancel,
    super.key,
  });

  final String title;
  final ValueListenable<int> doneListenable;
  final ValueListenable<String?> statusListenable;
  final int total;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) onCancel();
      },
      child: Dialog(
        backgroundColor: Colors.transparent,
        elevation: 0,
        insetPadding: const EdgeInsets.symmetric(horizontal: Spacing.xl),
        child: Container(
          width: 288,
          padding: const EdgeInsets.symmetric(
            horizontal: Spacing.xxl,
            vertical: Spacing.xl,
          ),
          decoration: BoxDecoration(
            color: colors.backgroundBase,
            border: Border.all(color: colors.strokeFaint),
            borderRadius: Radii.buttonBorder,
            boxShadow: Shadows.floating,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const LoadingComponent(),
              const SizedBox(height: Spacing.lg),
              Text(
                title,
                textAlign: TextAlign.center,
                style: TextStyles.body.copyWith(color: colors.textBase),
              ),
              ListenableBuilder(
                listenable: Listenable.merge([
                  doneListenable,
                  statusListenable,
                ]),
                builder: (context, _) {
                  final done = doneListenable.value;
                  final subtitle =
                      statusListenable.value ??
                      (total > 1
                          ? pendingTranslation("{done} of {total}")
                                .replaceAll("{done}", "$done")
                                .replaceAll("{total}", "$total")
                          : null);
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (subtitle != null) ...[
                        const SizedBox(height: Spacing.xs),
                        Text(
                          subtitle,
                          textAlign: TextAlign.center,
                          style: TextStyles.mini.copyWith(
                            color: colors.textLight,
                          ),
                        ),
                      ],
                      if (total > 1) ...[
                        const SizedBox(height: Spacing.md),
                        LinearProgressIndicator(
                          value: done / total,
                          color: colors.primary,
                          backgroundColor: colors.fillDark,
                          minHeight: 4,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ],
                    ],
                  );
                },
              ),
              const SizedBox(height: Spacing.lg),
              ButtonComponent(
                label: context.strings.cancel,
                variant: ButtonComponentVariant.secondary,
                shouldSurfaceExecutionStates: false,
                onTap: onCancel,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
