import "dart:math" as math;

import "package:ente_components/ente_components.dart";
import "package:material_ui/material_ui.dart";

class ProgressButton extends StatelessWidget {
  const ProgressButton({
    required this.label,
    required this.onTap,
    this.variant = ButtonComponentVariant.primary,
    this.isDisabled = false,
    this.shouldShowSuccessState = true,
    this.progressLabel,
    this.progress,
    super.key,
  });

  final String label;
  final Future<void> Function() onTap;
  final ButtonComponentVariant variant;
  final bool isDisabled;
  final bool shouldShowSuccessState;
  final String? progressLabel;
  final double? progress;

  static final _progressInset =
      Radii.button - math.sqrt(Spacing.xs * (2 * Radii.button - Spacing.xs));

  @override
  Widget build(BuildContext context) {
    final isBusy = progressLabel != null;
    return ClipRRect(
      borderRadius: Radii.buttonBorder,
      clipBehavior: isBusy ? Clip.antiAlias : Clip.none,
      child: Stack(
        children: [
          ButtonComponent(
            label: progressLabel ?? label,
            variant: isBusy ? ButtonComponentVariant.neutral : variant,
            isDisabled: isDisabled && !isBusy,
            isBusy: isBusy,
            onTap: onTap,
            shouldSurfaceExecutionStates: !isBusy,
            shouldShowSuccessState: shouldShowSuccessState,
          ),
          if (isBusy)
            Positioned(
              left: _progressInset,
              right: _progressInset,
              bottom: 0,
              height: Spacing.xs,
              child: LinearProgressIndicator(
                value: progress,
                color: context.componentColors.primaryDark,
                backgroundColor: Colors.transparent,
                borderRadius: BorderRadius.zero,
                trackGap: 0,
                stopIndicatorRadius: 0,
              ),
            ),
        ],
      ),
    );
  }
}
