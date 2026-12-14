import "dart:math";

import "package:ente_components/ente_components.dart";
import "package:flutter/material.dart";
import "package:intl/intl.dart";

class BackupStatusIndicator extends StatelessWidget {
  const BackupStatusIndicator({
    required this.caption,
    this.progress,
    this.isPaused = false,
    this.isDone = false,
    super.key,
  });

  final String caption;
  final double? progress;
  final bool isPaused;
  final bool isDone;

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    final reducedMotion = MediaQuery.disableAnimationsOf(context);
    final progress = this.progress;

    return Semantics(
      button: true,
      excludeSemantics: true,
      label: caption,
      value: progress == null
          ? null
          : NumberFormat.percentPattern().format(
              progress < 1 ? min(progress, 0.99) : 1,
            ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (isDone)
              Container(
                width: 18,
                height: 18,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: colors.green,
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  Icons.check_rounded,
                  size: 12,
                  color: colors.specialWhite,
                ),
              )
            else if (isPaused)
              Icon(Icons.pause_rounded, size: 18, color: colors.textLight)
            else if (reducedMotion)
              Icon(Icons.sync_rounded, size: 18, color: colors.textLight)
            else
              SizedBox.square(
                dimension: 18,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: colors.green,
                ),
              ),
            const SizedBox(width: Spacing.md),
            Flexible(
              child: progress == null
                  ? Text(caption, maxLines: 1, overflow: TextOverflow.ellipsis)
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: Text(
                            caption,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: TextStyles.mini.copyWith(
                              color: colors.textLight,
                              fontWeight: FontWeight.w400,
                            ),
                          ),
                        ),
                        const SizedBox(height: Spacing.xs),
                        SizedBox(
                          width: 152,
                          child: _progressBar(context, progress, reducedMotion),
                        ),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _progressBar(BuildContext context, double value, bool reducedMotion) {
    final colors = context.componentColors;
    final radius = BorderRadius.circular(Radii.xs);
    return Container(
      height: 3,
      width: double.infinity,
      decoration: BoxDecoration(color: colors.strokeDark, borderRadius: radius),
      child: TweenAnimationBuilder<double>(
        tween: Tween(end: value.clamp(0.0, 1.0)),
        duration: reducedMotion ? Duration.zero : Motion.slow,
        builder: (_, fraction, child) => FractionallySizedBox(
          alignment: AlignmentDirectional.centerStart,
          widthFactor: fraction,
          child: child,
        ),
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: radius,
            gradient: LinearGradient(
              begin: AlignmentDirectional.centerStart,
              end: AlignmentDirectional.centerEnd,
              colors: [
                Color.lerp(colors.green, colors.specialWhite, 0.32)!,
                colors.green,
              ],
            ),
          ),
        ),
      ),
    );
  }
}
