import "package:ente_components/ente_components.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/foundation.dart" show ValueListenable;
import "package:material_ui/material_ui.dart";

enum SharePreparePhase {
  preparing,
  downloading,
  downloadingFromICloud,
  removingMetadata,
}

final class SharePrepareProgress {
  const SharePrepareProgress({
    required this.phase,
    required this.done,
    required this.total,
    this.progress,
    this.itemPercent,
  });

  final SharePreparePhase phase;
  final int done;
  final int total;

  /// Determinate 0.0..1.0 bar value, or null to hide the bar.
  final double? progress;

  /// Determinate 0..100 percentage for the active item's current phase.
  final int? itemPercent;
}

class SharePrepareDialog extends StatelessWidget {
  const SharePrepareDialog({
    required this.progressListenable,
    required this.onCancel,
    super.key,
  });

  final ValueListenable<SharePrepareProgress> progressListenable;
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
              ValueListenableBuilder<SharePrepareProgress>(
                valueListenable: progressListenable,
                builder: (context, state, _) {
                  final title = switch (state.phase) {
                    SharePreparePhase.preparing => pendingTranslation(
                      "Preparing...",
                    ),
                    SharePreparePhase.downloading => pendingTranslation(
                      "Downloading original",
                    ),
                    SharePreparePhase.downloadingFromICloud =>
                      pendingTranslation("Downloading from iCloud"),
                    SharePreparePhase.removingMetadata => pendingTranslation(
                      "Removing metadata",
                    ),
                  };
                  final String? subtitle;
                  if (state.total <= 1) {
                    subtitle = state.itemPercent != null
                        ? "${state.itemPercent}%"
                        : null;
                  } else {
                    final countText = pendingTranslation("{done} of {total}")
                        .replaceAll("{done}", "${state.done}")
                        .replaceAll("{total}", "${state.total}");
                    subtitle = state.itemPercent != null
                        ? "$countText · ${state.itemPercent}%"
                        : countText;
                  }
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        textAlign: TextAlign.center,
                        style: TextStyles.body.copyWith(color: colors.textBase),
                      ),
                      if (subtitle != null) ...[
                        const SizedBox(height: Spacing.xs),
                        Text(
                          subtitle,
                          textAlign: TextAlign.center,
                          style: TextStyles.mini.copyWith(
                            color: colors.textLight,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                      if (state.progress != null) ...[
                        const SizedBox(height: Spacing.md),
                        LinearProgressIndicator(
                          value: state.progress!.clamp(0.0, 1.0),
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
