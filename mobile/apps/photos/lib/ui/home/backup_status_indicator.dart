import "dart:typed_data";

import "package:ente_components/ente_components.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/material.dart";
import "package:intl/intl.dart" show Intl, NumberFormat;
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
    final compact =
        (progress == null && !done) ||
        (paused && progress == 0 && thumbnail == null) ||
        event.wasStopped;
    final indeterminate =
        !reducedMotion &&
        progress == 0 &&
        (event.status == SyncStatus.preparingForUpload ||
            event.status == SyncStatus.inProgress);
    final barProgress = done ? 1.0 : progress ?? 0.0;
    final captionText = Text(
      caption,
      key: ValueKey(caption),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      textAlign: compact ? null : TextAlign.center,
      style: compact
          ? null
          : TextStyles.mini.copyWith(
              color: colors.textLight,
              fontWeight: FontWeight.w400,
            ),
    );
    final statusIcon = paused || event.wasStopped
        ? Icons.pause_rounded
        : reducedMotion
        ? Icons.sync_rounded
        : null;

    return Semantics(
      button: true,
      excludeSemantics: true,
      label: caption,
      value: compact || indeterminate || done ? null : _progressLabel(context),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!compact)
              _thumbnail(
                context,
                paused: paused,
                done: done,
                shimmer: indeterminate,
              )
            else if (statusIcon != null)
              Icon(statusIcon, size: 18, color: colors.textLight)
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
              child: compact
                  ? captionText
                  : SizedBox(
                      width:
                          MediaQuery.textScalerOf(context).scale(12) *
                          (152 / 12),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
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
                              child: captionText,
                            ),
                          ),
                          const SizedBox(height: Spacing.xs),
                          _progressBar(
                            context,
                            value: indeterminate ? null : barProgress,
                            paused: paused,
                            reducedMotion: reducedMotion,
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

  String? _progressLabel(BuildContext context) {
    final fraction = progress;
    if (fraction == null) return null;
    final locale = Intl.verifiedLocale(
      Localizations.localeOf(context).toString(),
      NumberFormat.localeExists,
      onFailure: (_) => "en",
    );
    return NumberFormat.percentPattern(locale).format(fraction);
  }

  Widget _progressBar(
    BuildContext context, {
    required double? value,
    required bool paused,
    required bool reducedMotion,
  }) {
    final colors = context.componentColors;
    final radius = BorderRadius.circular(Radii.xs);
    final fill = paused ? colors.textLighter : colors.green;
    return Container(
      height: 3,
      width: double.infinity,
      clipBehavior: value == null ? Clip.antiAlias : Clip.none,
      decoration: BoxDecoration(color: colors.strokeDark, borderRadius: radius),
      child: value == null
          ? _barShimmer(context, colors.green.withValues(alpha: 0.52))
          : TweenAnimationBuilder<double>(
              tween: Tween(end: value),
              duration: reducedMotion ? Duration.zero : Motion.slow,
              builder: (_, fraction, child) => FractionallySizedBox(
                alignment: AlignmentDirectional.centerStart,
                widthFactor: fraction,
                child: child,
              ),
              child: AnimatedContainer(
                duration: _pauseDuration(reducedMotion, paused),
                decoration: BoxDecoration(
                  borderRadius: radius,
                  gradient: LinearGradient(
                    begin: AlignmentDirectional.centerStart,
                    end: AlignmentDirectional.centerEnd,
                    colors: [
                      paused
                          ? fill
                          : Color.lerp(fill, colors.specialWhite, 0.32)!,
                      fill,
                    ],
                  ),
                ),
              ),
            ),
    );
  }

  static Duration _pauseDuration(bool reducedMotion, bool paused) =>
      reducedMotion
      ? Duration.zero
      : Duration(milliseconds: paused ? 600 : 400);

  Widget _barShimmer(BuildContext context, Color color) {
    final direction = Directionality.of(context) == TextDirection.ltr ? 1 : -1;
    final clear = color.withValues(alpha: 0);
    final faint = color.withValues(alpha: color.a * 0.22);
    return RepeatingAnimationBuilder<double>(
      duration: const Duration(milliseconds: 2200),
      animatable: Tween(begin: -1, end: 1),
      builder: (_, offset, band) => FractionalTranslation(
        translation: Offset(offset * direction, 0),
        child: band!,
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
  }

  Widget _thumbnail(
    BuildContext context, {
    required bool paused,
    required bool done,
    required bool shimmer,
  }) {
    final colors = context.componentColors;
    final reducedMotion = MediaQuery.disableAnimationsOf(context);
    final bytes = thumbnail;
    final side = (36 * MediaQuery.devicePixelRatioOf(context)).ceil();
    final photo = bytes == null
        ? null
        : _BackupPhoto(
            ResizeImage(
              MemoryImage(bytes),
              width: side,
              height: side,
              policy: ResizeImagePolicy.fit,
            ),
            reducedMotion: reducedMotion,
          );
    return SizedBox.square(
      dimension: 36,
      child: Stack(
        clipBehavior: Clip.none,
        fit: StackFit.expand,
        children: [
          Container(
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              color: colors.strokeFaint,
              borderRadius: BorderRadius.circular(Radii.md),
            ),
            child: TickerMode.valuesOf(context).enabled
                ? AnimatedOpacity(
                    opacity: paused ? 0.5 : 1,
                    duration: _pauseDuration(reducedMotion, paused),
                    child:
                        photo ?? (shimmer ? _thumbnailShimmer(context) : null),
                  )
                : null,
          ),
          if (done)
            PositionedDirectional(
              top: -5,
              end: -5,
              child: _badge(context, reducedMotion),
            ),
        ],
      ),
    );
  }

  Widget _badge(BuildContext context, bool reducedMotion) {
    final colors = context.componentColors;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: Duration(milliseconds: reducedMotion ? 0 : 250),
      builder: (_, value, badge) => Opacity(opacity: value, child: badge),
      child: Container(
        width: 17,
        height: 17,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: colors.green,
          shape: BoxShape.circle,
          border: Border.all(color: colors.backgroundBase, width: 1.5),
        ),
        child: Icon(Icons.check_rounded, size: 12, color: colors.specialWhite),
      ),
    );
  }

  Widget _thumbnailShimmer(BuildContext context) {
    final white = context.componentColors.specialWhite;
    final alpha = Theme.of(context).brightness == Brightness.dark ? 0.09 : 0.55;
    final shades = [
      white.withValues(alpha: alpha),
      white.withValues(alpha: alpha / 2),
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
      ),
    );
  }
}

class _BackupPhoto extends StatefulWidget {
  _BackupPhoto(this.image, {required this.reducedMotion})
    : super(key: ValueKey(image));

  final ImageProvider image;
  final bool reducedMotion;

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
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(begin: 0, end: 1),
    duration: widget.reducedMotion
        ? Duration.zero
        : const Duration(milliseconds: 500),
    curve: Curves.easeInOutCubic,
    builder: (_, value, photo) => Opacity(
      opacity: value,
      child: Transform.scale(scale: 1.6 - 0.6 * value, child: photo),
    ),
    child: Image(
      image: widget.image,
      fit: BoxFit.cover,
      errorBuilder: (_, _, _) => const SizedBox.shrink(),
    ),
  );
}
