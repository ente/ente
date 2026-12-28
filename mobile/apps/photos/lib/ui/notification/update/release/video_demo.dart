import "dart:math" as math;

import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_icons/ente_icons.dart";
import "package:ente_strings/ente_strings.dart";
import "package:intl/intl.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/ui/notification/update/kit/change_log_kit.dart";

class ChangeLogVideoDemo extends StatelessWidget {
  const ChangeLogVideoDemo({super.key});

  static const photos = [ChangeLogPhoto.goldenSea, ChangeLogPhoto.lakeDusk];
  static const _shareAt = 1.2;
  static const _exportFrom = 1.8;
  static const _exportTo = 4.8;
  static const _closeAt = 5.5;

  @override
  Widget build(BuildContext context) => const ChangeLogDeviceFrame(
    child: ChangeLogTimeline(
      seconds: 6.4,
      restAt: 3.6,
      child: ChangeLogSheetScene(
        openAt: _shareAt + 0.1,
        closeAt: _closeAt,
        sheet: _ExportSheet(),
        child: _MemoryViewer(),
      ),
    ),
  );
}

class _MemoryViewer extends StatelessWidget {
  const _MemoryViewer();

  static const _slide = 1.9;
  static const _zoom = 2.7;
  static const _count = 4;

  @override
  Widget build(BuildContext context) {
    final padding = MediaQuery.paddingOf(context);
    return Stack(
      fit: StackFit.expand,
      children: [
        RepaintBoundary(
          child: ChangeLogTimed(
            value: (t) => math.min(t, ChangeLogVideoDemo._shareAt),
            child: ChangeLogSample(ChangeLogVideoDemo.photos.first),
            builder: (context, t, child) => ClipRect(
              child: Transform.scale(
                scale: 1 + 0.1 * changeLogSpan(t, 0, _zoom, Curves.easeInOut),
                alignment: const Alignment(0, 0.2),
                child: child,
              ),
            ),
          ),
        ),
        Align(
          alignment: Alignment.topCenter,
          child: SizedBox(
            width: double.infinity,
            height: padding.top + 104,
            child: const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Color(0xB8000000),
                    Color(0x70000000),
                    Colors.transparent,
                  ],
                  stops: [0, 0.6, 1],
                ),
              ),
            ),
          ),
        ),
        RepaintBoundary(child: _header(context)),
        Align(
          alignment: Alignment.bottomCenter,
          child: RepaintBoundary(child: _actions(context)),
        ),
      ],
    );
  }

  Widget _header(BuildContext context) {
    final locale = Localizations.localeOf(context).languageCode;
    final date = DateFormat.yMMMd(
      locale,
    ).format(DateTime(DateTime.now().year - 1, 8, 14));
    return Padding(
      padding: EdgeInsets.fromLTRB(
        Spacing.lg,
        MediaQuery.paddingOf(context).top + Spacing.md,
        Spacing.lg,
        0,
      ),
      child: Column(
        children: [
          Row(
            spacing: 10,
            children: [
              for (var index = 0; index < _count; index++)
                Expanded(
                  child: RepaintBoundary(
                    child: ChangeLogTimed(
                      value: (t) => index > 0
                          ? 0.0
                          : math.min(t, ChangeLogVideoDemo._shareAt) / _slide,
                      builder: (context, value, _) => LinearProgressIndicator(
                        value: value,
                        backgroundColor: Colors.white.withValues(alpha: 0.4),
                        color: Colors.white,
                        minHeight: 4,
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),
          SizedBox(
            height: 52,
            child: Row(
              children: [
                const SizedBox.square(
                  dimension: 48,
                  child: Center(
                    child: HugeIcon(
                      icon: HugeIcons.strokeRoundedCancel01,
                      color: Colors.white,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        context.strings.lastYearsTrip,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyles.display3.copyWith(
                          color: Colors.white,
                        ),
                      ),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text(
                              date,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyles.mini.copyWith(
                                color: Colors.white,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          const CustomPaint(
                            size: Size(4, 8),
                            painter: _ChevronPainter(),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox.square(
                  dimension: 48,
                  child: Icon(EnteIcons.favoriteStroke, color: Colors.white),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _actions(BuildContext context) => DecoratedBox(
    decoration: const BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Colors.transparent, Color(0x6B000000)],
      ),
    ),
    child: Padding(
      padding: EdgeInsets.fromLTRB(
        Spacing.lg,
        180,
        Spacing.lg,
        MediaQuery.paddingOf(context).bottom +
            Spacing.lg +
            ChangeLogDeviceFrame.overflow,
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          const SizedBox.square(
            dimension: 48,
            child: Center(
              child: HugeIcon(
                icon: HugeIcons.strokeRoundedVolumeHigh,
                color: Colors.white,
                size: IconSizes.medium,
              ),
            ),
          ),
          SizedBox.square(
            dimension: 48,
            child: Stack(
              alignment: Alignment.center,
              children: [
                const HugeIcon(
                  icon: HugeIcons.strokeRoundedShare08,
                  color: Colors.white,
                ),
                RepaintBoundary(
                  child: ChangeLogTimed(
                    value: (t) =>
                        ChangeLogTouchDot.tap(t, ChangeLogVideoDemo._shareAt),
                    builder: (context, touch, _) => ChangeLogTouchDot(
                      opacity: touch.opacity,
                      scale: touch.scale,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

class _ChevronPainter extends CustomPainter {
  const _ChevronPainter();

  @override
  void paint(Canvas canvas, Size size) => canvas.drawPath(
    Path()
      ..moveTo(0.5, 0.5)
      ..lineTo(size.width - 0.5, size.height / 2)
      ..lineTo(0.5, size.height - 0.5),
    Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.25
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round,
  );

  @override
  bool shouldRepaint(_ChevronPainter oldDelegate) => false;
}

class _ExportSheet extends StatelessWidget {
  const _ExportSheet();

  static const _slide = 2.2;
  static const _crossfade = 0.6;
  static const _aspect = 375 / 812;
  static const _seconds =
      ChangeLogVideoDemo._exportTo - ChangeLogVideoDemo._exportFrom;

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    final strings = context.strings;
    final height = math.min(236.0, MediaQuery.sizeOf(context).height * 0.28);
    double progress(double t) => changeLogSpan(
      t - ChangeLogVideoDemo._exportFrom,
      0,
      _seconds,
      Curves.easeInOut,
    );
    return BottomSheetComponent(
      title: strings.creatingVideo,
      padding: const EdgeInsets.fromLTRB(
        Spacing.xl,
        Spacing.xl,
        Spacing.xl,
        Spacing.xl + ChangeLogDeviceFrame.overflow,
      ),
      showCloseButton: false,
      illustration: Container(
        width: height * _aspect,
        height: height,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: colors.fillLight,
          borderRadius: BorderRadius.circular(Radii.lg),
          border: Border.all(color: colors.strokeFaint),
        ),
        child: RepaintBoundary(
          child: Stack(
            fit: StackFit.expand,
            children: [
              for (final (index, photo) in ChangeLogVideoDemo.photos.indexed)
                _preview(index, photo),
            ],
          ),
        ),
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            strings.keepTheAppOpenUntilVideoIsReady,
            textAlign: TextAlign.center,
            style: TextStyles.body.copyWith(color: colors.textLight),
          ),
          const SizedBox(height: Spacing.xl),
          Row(
            children: [
              Expanded(
                child: RepaintBoundary(
                  child: ChangeLogTimed(
                    value: progress,
                    builder: (context, progress, _) => LinearProgressIndicator(
                      value: progress,
                      minHeight: 6,
                      color: colors.primary,
                      backgroundColor: colors.fillLight,
                      borderRadius: BorderRadius.circular(Radii.xs),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: Spacing.md),
              SizedBox(
                width: 40,
                child: RepaintBoundary(
                  child: ChangeLogTimed(
                    value: (t) => (progress(t) * 100).floor(),
                    builder: (context, percent, _) => Text(
                      "$percent%",
                      textAlign: TextAlign.end,
                      maxLines: 1,
                      softWrap: false,
                      style: TextStyles.mini.copyWith(
                        color: colors.textBase,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
      actions: [
        ButtonComponent(
          label: strings.cancel,
          variant: ButtonComponentVariant.secondary,
          onTap: () {},
        ),
      ],
    );
  }

  Widget _preview(int index, ChangeLogPhoto photo) => ChangeLogTimed(
    value: (t) =>
        math.max(0.0, t - ChangeLogVideoDemo._exportFrom) - index * _slide,
    child: ChangeLogSample(photo),
    builder: (context, since, child) {
      final t = changeLogSpan(since, 0, _slide + _crossfade, Curves.easeInOut);
      return Opacity(
        opacity: index == 0 ? 1 : changeLogSpan(since, 0, _crossfade),
        child: Transform.scale(
          scale: 1 + 0.12 * (index.isEven ? t : 1 - t),
          child: child,
        ),
      );
    },
  );
}
