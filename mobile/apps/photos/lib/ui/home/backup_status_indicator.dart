import "dart:math";
import "dart:typed_data";

import "package:ente_components/ente_components.dart";
import "package:intl/intl.dart";
import "package:material_ui/material_ui.dart";

class BackupStatusIndicator extends StatelessWidget {
  const BackupStatusIndicator({
    required this.caption,
    this.progress,
    this.thumbnail,
    this.isPaused = false,
    this.isDone = false,
    super.key,
  });

  final String caption;
  final double? progress;
  final Uint8List? thumbnail;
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
          children: progress == null
              ? [
                  if (thumbnail != null)
                    _thumbnail(context)
                  else if (isPaused)
                    Icon(Icons.pause_rounded, size: 18, color: colors.textLight)
                  else
                    _spinner(context),
                  const SizedBox(width: Spacing.md),
                  Flexible(
                    child: Text(
                      caption,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ]
              : [
                  _thumbnail(context),
                  const SizedBox(width: Spacing.md),
                  Flexible(
                    child: Column(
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

  Widget _spinner(BuildContext context) {
    final colors = context.componentColors;
    return MediaQuery.disableAnimationsOf(context)
        ? Icon(Icons.sync_rounded, size: 18, color: colors.textLight)
        : SizedBox.square(
            dimension: 18,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: colors.green,
            ),
          );
  }

  Widget _thumbnail(BuildContext context) {
    final colors = context.componentColors;
    final bytes = thumbnail;
    final side = (36 * MediaQuery.devicePixelRatioOf(context)).ceil();
    final doneBadge = Container(
      width: 17,
      height: 17,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: colors.green,
        shape: BoxShape.circle,
        border: Border.all(color: colors.backgroundBase, width: 1.5),
      ),
      child: Icon(Icons.check_rounded, size: 12, color: colors.specialWhite),
    );
    return SizedBox.square(
      dimension: 36,
      child: bytes == null
          ? Center(child: isDone ? doneBadge : _spinner(context))
          : Stack(
              clipBehavior: Clip.none,
              fit: StackFit.expand,
              children: [
                Container(
                  clipBehavior: Clip.antiAlias,
                  decoration: BoxDecoration(
                    color: colors.strokeFaint,
                    borderRadius: BorderRadius.circular(Radii.md),
                  ),
                  child: _BackupPhoto(
                    ResizeImage(
                      MemoryImage(bytes),
                      width: side,
                      height: side,
                      policy: ResizeImagePolicy.fit,
                    ),
                    isGreyedOut: isPaused,
                  ),
                ),
                if (isDone)
                  PositionedDirectional(top: -5, end: -5, child: doneBadge),
              ],
            ),
    );
  }
}

class _BackupPhoto extends StatefulWidget {
  const _BackupPhoto(this.image, {required this.isGreyedOut});

  final ImageProvider image;
  final bool isGreyedOut;

  @override
  State<_BackupPhoto> createState() => _BackupPhotoState();
}

class _BackupPhotoState extends State<_BackupPhoto> {
  @override
  void didUpdateWidget(_BackupPhoto oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.image != widget.image) {
      oldWidget.image.evict().ignore();
    }
  }

  @override
  void dispose() {
    widget.image.evict().ignore();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Opacity(
    opacity: widget.isGreyedOut ? 0.5 : 1,
    child: ColorFiltered(
      colorFilter: ColorFilter.mode(
        Colors.grey,
        widget.isGreyedOut ? BlendMode.saturation : BlendMode.dst,
      ),
      child: Image(
        image: widget.image,
        fit: BoxFit.cover,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => const SizedBox.shrink(),
      ),
    ),
  );
}
