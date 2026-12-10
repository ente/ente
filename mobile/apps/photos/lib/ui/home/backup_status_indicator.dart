import "dart:typed_data";

import "package:ente_components/ente_components.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/material.dart";
import "package:intl/intl.dart";
import "package:photos/events/sync_status_update_event.dart";

class BackupStatusIndicator extends StatelessWidget {
  const BackupStatusIndicator({
    required this.event,
    required this.progress,
    required this.waitingForUpload,
    required this.thumbnail,
    super.key,
  });

  final SyncStatusUpdate event;
  final double? progress;
  final bool waitingForUpload;
  final Uint8List? thumbnail;

  @override
  Widget build(BuildContext context) {
    final strings = context.strings;
    final colors = context.componentColors;
    final done =
        event.status == SyncStatus.completedBackup && !event.wasStopped;
    final paused = event.status == SyncStatus.paused;
    final caption = switch (event.status) {
      SyncStatus.startedFirstGalleryImport ||
      SyncStatus.completedFirstGalleryImport => strings.loadingGallery,
      SyncStatus.applyingRemoteDiff when progress == null => strings.syncing,
      SyncStatus.preparingForUpload when waitingForUpload =>
        strings.encryptingBackup,
      SyncStatus.paused => event.reason,
      SyncStatus.completedBackup =>
        done ? strings.allMemoriesPreserved : strings.syncStopped,
      _ => strings.backupModePreservingYourMemories,
    };
    final reducedMotion = MediaQuery.disableAnimationsOf(context);
    final duration = reducedMotion ? Duration.zero : Motion.slow;
    final style = TextStyles.mini.copyWith(
      color: colors.textLight,
      fontWeight: FontWeight.w400,
    );
    if ((progress == null && !done) || event.wasStopped) {
      return Semantics(
        button: true,
        excludeSemantics: true,
        label: caption,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (event.wasStopped || paused || reducedMotion)
                Icon(
                  event.wasStopped || paused
                      ? Icons.pause_rounded
                      : Icons.sync_rounded,
                  size: 18,
                  color: colors.textLight,
                )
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
                child: Text(
                  caption,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
      );
    }
    final locale = Intl.verifiedLocale(
      Localizations.localeOf(context).toString(),
      NumberFormat.localeExists,
      onFailure: (_) => "en",
    );
    final indeterminate =
        !reducedMotion &&
        (progress ?? 0) == 0 &&
        (event.status == SyncStatus.preparingForUpload ||
            event.status == SyncStatus.inProgress);
    return Semantics(
      button: true,
      excludeSemantics: true,
      label: caption,
      value: !indeterminate && progress != null && !done
          ? NumberFormat.percentPattern(locale).format(progress)
          : null,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _BackupThumbnail(
              thumbnail: thumbnail,
              paused: paused,
              done: done,
              shimmer: indeterminate,
            ),
            const SizedBox(width: Spacing.md),
            Flexible(
              child: SizedBox(
                width: MediaQuery.textScalerOf(context).scale(12) * (152 / 12),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: ClipRect(
                        child: AnimatedSwitcher(
                          duration: reducedMotion
                              ? Duration.zero
                              : Duration(milliseconds: done ? 650 : 220),
                          switchInCurve: done
                              ? const Interval(
                                  300 / 650,
                                  1,
                                  curve: Curves.easeInOutCubic,
                                )
                              : Curves.easeInOut,
                          switchOutCurve: Curves.easeInOut,
                          transitionBuilder: _slideCaption,
                          child: Text(
                            caption,
                            key: ValueKey(caption),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: style,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: Spacing.xs),
                    _BackupProgressBar(
                      value: indeterminate ? null : (done ? 1 : progress ?? 0),
                      paused: paused,
                      duration: duration,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  static Widget _slideCaption(Widget child, Animation<double> animation) =>
      DualTransitionBuilder(
        animation: animation,
        forwardBuilder: (_, enter, child) => SlideTransition(
          position: enter.drive(
            Tween(begin: const Offset(0, 0.5), end: Offset.zero),
          ),
          child: child,
        ),
        reverseBuilder: (_, exit, child) => SlideTransition(
          position: exit.drive(
            Tween(begin: Offset.zero, end: const Offset(0, -0.5)),
          ),
          child: child,
        ),
        child: FadeTransition(opacity: animation, child: child),
      );
}

class _BackupProgressBar extends StatelessWidget {
  const _BackupProgressBar({
    required this.value,
    required this.paused,
    required this.duration,
  });

  final double? value;
  final bool paused;
  final Duration duration;

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    final radius = BorderRadius.circular(Radii.xs);
    if (value == null) {
      return Container(
        height: 3,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: colors.strokeDark,
          borderRadius: radius,
        ),
        child: _BackupShimmer(color: colors.green.withValues(alpha: 0.52)),
      );
    }
    return Container(
      height: 3,
      width: double.infinity,
      decoration: BoxDecoration(color: colors.strokeDark, borderRadius: radius),
      child: TweenAnimationBuilder<double>(
        tween: Tween(end: value),
        duration: duration,
        builder: (_, fraction, fill) => FractionallySizedBox(
          alignment: AlignmentDirectional.centerStart,
          widthFactor: fraction,
          child: fill,
        ),
        child: AnimatedContainer(
          duration: duration == Duration.zero
              ? Duration.zero
              : Duration(milliseconds: paused ? 600 : 400),
          decoration: BoxDecoration(
            borderRadius: radius,
            gradient: LinearGradient(
              begin: AlignmentDirectional.centerStart,
              end: AlignmentDirectional.centerEnd,
              colors: [
                paused
                    ? colors.textLighter
                    : Color.lerp(colors.green, colors.specialWhite, 0.32)!,
                paused ? colors.textLighter : colors.green,
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _BackupShimmer extends StatelessWidget {
  const _BackupShimmer({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (_, constraints) {
      final width = constraints.maxWidth;
      final faint = color.withValues(alpha: color.a * 0.22);
      final clear = color.withValues(alpha: 0);
      return RepeatingAnimationBuilder<double>(
        duration: const Duration(milliseconds: 2200),
        animatable: Tween(begin: -width, end: width),
        builder: (_, offset, band) => Stack(
          children: [
            PositionedDirectional(
              start: offset,
              width: width,
              top: 0,
              bottom: 0,
              child: band!,
            ),
          ],
        ),
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: const AlignmentDirectional(-0.78, -0.2),
              end: const AlignmentDirectional(0.78, 0.2),
              colors: [clear, faint, color, color, faint, clear],
              stops: const [0, 0.24, 0.46, 0.54, 0.76, 1],
            ),
          ),
        ),
      );
    },
  );
}

class _BackupThumbnail extends StatelessWidget {
  const _BackupThumbnail({
    required this.thumbnail,
    required this.shimmer,
    required this.paused,
    required this.done,
  });

  final Uint8List? thumbnail;
  final bool paused;
  final bool done;
  final bool shimmer;

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    final reducedMotion = MediaQuery.disableAnimationsOf(context);
    final bytes = thumbnail;
    final side = (36 * MediaQuery.devicePixelRatioOf(context)).ceil();
    final photo = bytes == null
        ? null
        : ResizeImage(
            MemoryImage(bytes),
            width: side,
            height: side,
            policy: ResizeImagePolicy.fit,
          );
    return SizedBox.square(
      dimension: 36,
      child: Stack(
        clipBehavior: Clip.none,
        fit: StackFit.expand,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(Radii.md),
            child: DecoratedBox(
              decoration: BoxDecoration(color: colors.strokeFaint),
              child: !TickerMode.valuesOf(context).enabled
                  ? null
                  : AnimatedOpacity(
                      opacity: paused ? 0.5 : 1,
                      duration: reducedMotion
                          ? Duration.zero
                          : Duration(milliseconds: paused ? 600 : 400),
                      child: AnimatedSwitcher(
                        duration: reducedMotion
                            ? Duration.zero
                            : const Duration(milliseconds: 500),
                        switchInCurve: Curves.easeInOutCubic,
                        switchOutCurve: Curves.easeInOutCubic,
                        transitionBuilder: _zoomPhoto,
                        child: photo != null
                            ? _BackupPhoto(photo)
                            : shimmer
                            ? const _ThumbnailShimmer()
                            : null,
                      ),
                    ),
            ),
          ),
          if (done)
            PositionedDirectional(
              top: -5,
              end: -5,
              child: TweenAnimationBuilder<double>(
                tween: Tween(begin: 0, end: 1),
                duration: reducedMotion
                    ? Duration.zero
                    : const Duration(milliseconds: 470),
                builder: (context, value, child) => Opacity(
                  opacity: const Interval(0, 0.53).transform(value),
                  child: Container(
                    width: 17,
                    height: 17,
                    padding: const EdgeInsets.all(1),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: colors.green,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: colors.backgroundBase,
                        width: 1.5,
                      ),
                    ),
                    child: CustomPaint(
                      size: const Size.square(12),
                      painter: _BackupCheck(
                        const Interval(
                          120 / 470,
                          1,
                          curve: Curves.easeOutCubic,
                        ).transform(value),
                        colors.specialWhite,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  static Widget _zoomPhoto(Widget child, Animation<double> animation) {
    if (child is _ThumbnailShimmer) {
      return FadeTransition(opacity: animation, child: child);
    }
    return DualTransitionBuilder(
      animation: animation,
      forwardBuilder: (_, enter, child) => ScaleTransition(
        scale: enter.drive(Tween(begin: 1.6, end: 1)),
        child: child,
      ),
      reverseBuilder: (_, exit, child) => ScaleTransition(
        scale: exit.drive(Tween(begin: 1, end: 0.55)),
        child: child,
      ),
      child: FadeTransition(opacity: animation, child: child),
    );
  }
}

class _ThumbnailShimmer extends StatelessWidget {
  const _ThumbnailShimmer();

  @override
  Widget build(BuildContext context) {
    final white = context.componentColors.specialWhite;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final shades = [
      white.withValues(alpha: dark ? 0.09 : 0.55),
      white.withValues(alpha: dark ? 0.045 : 0.275),
      white.withValues(alpha: 0),
    ];
    return RepeatingAnimationBuilder<double>(
      duration: const Duration(milliseconds: 1800),
      repeatMode: RepeatMode.reverse,
      curve: Curves.easeInOutSine,
      animatable: Tween(begin: -0.85, end: 0.85),
      builder: (_, position, _) => DecoratedBox(
        decoration: BoxDecoration(
          gradient: RadialGradient(
            center: AlignmentDirectional(position, position * 0.45),
            radius: 1.12,
            colors: shades,
          ),
        ),
        child: const SizedBox.expand(),
      ),
    );
  }
}

class _BackupPhoto extends StatefulWidget {
  _BackupPhoto(this.image) : super(key: ValueKey(image));

  final ImageProvider image;

  @override
  State<_BackupPhoto> createState() => _BackupPhotoState();
}

class _BackupPhotoState extends State<_BackupPhoto> {
  @override
  void dispose() {
    widget.image.evict().ignore();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Image(
    image: widget.image,
    width: 36,
    height: 36,
    fit: BoxFit.cover,
    errorBuilder: (_, _, _) => const SizedBox.shrink(),
  );
}

class _BackupCheck extends CustomPainter {
  const _BackupCheck(this.progress, this.color);

  final double progress;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final path = Path()
      ..moveTo(center.dx - 3, center.dy + 0.3)
      ..lineTo(center.dx - 0.9, center.dy + 2.4)
      ..lineTo(center.dx + 3, center.dy - 2.1);
    final stroke = path.computeMetrics().first;
    canvas.drawPath(
      stroke.extractPath(0, stroke.length * progress),
      Paint()
        ..color = color
        ..strokeWidth = 1.6
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(_BackupCheck oldDelegate) =>
      progress != oldDelegate.progress || color != oldDelegate.color;
}
