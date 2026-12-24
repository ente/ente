import "dart:math" as math;
import "dart:ui" show lerpDouble;

import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/services.dart" show HapticFeedback;
import "package:flutter_map/flutter_map.dart";
import "package:latlong2/latlong.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/ui/map/map_button.dart";

class MapTopControls extends StatelessWidget {
  const MapTopControls({this.onOpenExternal, super.key});

  final VoidCallback? onOpenExternal;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 4, 10, 0),
        child: Row(
          children: [
            MapButton(
              heroTag: "back",
              outlined: true,
              tooltip: MaterialLocalizations.of(context).backButtonTooltip,
              onPressed: () => Navigator.pop(context),
              icon: Icons.arrow_back,
            ),
            const Spacer(),
            if (onOpenExternal != null)
              MapButton(
                heroTag: "open-map",
                outlined: true,
                tooltip: context.strings.openInAnotherApp,
                onPressed: onOpenExternal!,
                icon: Icons.navigation_outlined,
              ),
          ],
        ),
      ),
    );
  }
}

double exploreMapMinZoom(MapCamera camera, double minimum) =>
    math.max(minimum, camera.crs.zoom(camera.size.longestSide + 1));

class MapExploreZoom extends StatefulWidget {
  const MapExploreZoom({
    required this.controller,
    required this.minZoom,
    required this.maxZoom,
    this.focus,
    this.onMapGesture,
    super.key,
  });

  final MapController controller;
  final double minZoom;
  final double maxZoom;
  final LatLng? Function()? focus;
  final VoidCallback? onMapGesture;

  @override
  State<MapExploreZoom> createState() => _MapExploreZoomState();
}

class _MapExploreZoomState extends State<MapExploreZoom> {
  static const _restWidth = 24.0;
  static const _openWidth = 32.0;

  double get _minZoom =>
      exploreMapMinZoom(widget.controller.camera, widget.minZoom);

  late final _levels = widget.controller.mapEventStream
      .map((event) => (event.camera.zoom, _minZoom))
      .distinct();
  bool _open = false;
  double _track = 0;
  double _dragLevel = 0;

  void _setOpen(bool open) {
    if (open != _open) setState(() => _open = open);
  }

  void _moveTo(double level) {
    final camera = widget.controller.camera;
    final zoom = level.clamp(_minZoom, widget.maxZoom);
    final focus = widget.focus?.call();
    widget.controller.move(
      focus == null
          ? camera.center
          : camera.focusedZoomCenter(camera.latLngToScreenOffset(focus), zoom),
      zoom,
    );
  }

  void _step(int levels) {
    HapticFeedback.selectionClick();
    widget.onMapGesture?.call();
    _moveTo(widget.controller.camera.zoom + levels);
  }

  void _drag(DragUpdateDetails details) {
    final minZoom = _minZoom;
    final range = widget.maxZoom - minZoom;
    final level = (_dragLevel - details.primaryDelta! / _track * range).clamp(
      minZoom,
      widget.maxZoom,
    );
    if (level.floor() != _dragLevel.floor()) HapticFeedback.selectionClick();
    _dragLevel = level;
    _moveTo(level);
  }

  Widget _stepButton({
    required bool zoomIn,
    required bool enabled,
    required double openness,
  }) {
    final strings = context.strings;
    final colors = context.componentColors;
    final size = lerpDouble(IconSizes.tiny, 16, openness)!;
    return Align(
      alignment: zoomIn ? Alignment.topCenter : Alignment.bottomCenter,
      child: SizedBox(
        width: kMinInteractiveDimension,
        height: 44,
        child: IconButton(
          tooltip: zoomIn ? strings.zoomIn : strings.zoomOut,
          onPressed: enabled ? () => _step(zoomIn ? 1 : -1) : null,
          alignment: zoomIn ? Alignment.topCenter : Alignment.bottomCenter,
          padding: EdgeInsets.only(
            top: zoomIn ? Spacing.sm : 0,
            bottom: zoomIn ? 0 : Spacing.sm,
          ),
          style: IconButton.styleFrom(overlayColor: Colors.transparent),
          icon: HugeIcon(
            icon: zoomIn
                ? HugeIcons.strokeRoundedPlusSign
                : HugeIcons.strokeRoundedMinusSign,
            size: size,
            strokeWidth: 2,
            color: enabled ? colors.textBase : colors.textLighter,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    return LayoutBuilder(
      builder: (context, bounds) {
        final short = bounds.maxHeight < 184;
        final rest = short ? 88.0 : 136.0;
        if (bounds.maxHeight < rest) return const SizedBox.shrink();
        final open = math.min(short ? 128.0 : 184.0, bounds.maxHeight);
        _track = open - 2 * _openWidth;
        return StreamBuilder<(double, double)>(
          stream: _levels,
          initialData: (widget.controller.camera.zoom, _minZoom),
          builder: (context, snapshot) {
            final (zoom, minZoom) = snapshot.requireData;
            final level = zoom.clamp(minZoom, widget.maxZoom);
            return TweenAnimationBuilder<Size?>(
              duration: MediaQuery.disableAnimationsOf(context)
                  ? Duration.zero
                  : Motion.standard,
              curve: Curves.easeOutCubic,
              tween: SizeTween(
                end: Size(_open ? _openWidth : _restWidth, _open ? open : rest),
              ),
              builder: (context, size, _) {
                final openness =
                    (size!.width - _restWidth) / (_openWidth - _restWidth);
                return Listener(
                  onPointerDown: (_) => _setOpen(true),
                  onPointerUp: (_) => _setOpen(false),
                  onPointerCancel: (_) => _setOpen(false),
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onVerticalDragStart: (_) {
                      widget.onMapGesture?.call();
                      _dragLevel = widget.controller.camera.zoom;
                    },
                    onVerticalDragUpdate: _drag,
                    child: SizedBox(
                      width: kMinInteractiveDimension,
                      height: size.height,
                      child: Stack(
                        alignment: Alignment.center,
                        children: [
                          Container(
                            width: size.width,
                            decoration: BoxDecoration(
                              color: colors.fillLight,
                              border: Border.all(color: colors.strokeFaint),
                              borderRadius: BorderRadius.circular(Radii.md),
                              boxShadow: Shadows.soft,
                            ),
                            child: CustomPaint(
                              size: Size.infinite,
                              painter: _ZoomRuler(
                                level:
                                    (level - minZoom) /
                                    (widget.maxZoom - minZoom),
                                openness: openness,
                                intervals: (_track / Spacing.sm).round(),
                                tick: colors.textLight,
                                thumb: colors.textBase,
                              ),
                            ),
                          ),
                          _stepButton(
                            zoomIn: true,
                            enabled: level < widget.maxZoom,
                            openness: openness,
                          ),
                          _stepButton(
                            zoomIn: false,
                            enabled: level > minZoom,
                            openness: openness,
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            );
          },
        );
      },
    );
  }
}

class _ZoomRuler extends CustomPainter {
  const _ZoomRuler({
    required this.level,
    required this.openness,
    required this.intervals,
    required this.tick,
    required this.thumb,
  });

  final double level;
  final double openness;
  final int intervals;
  final Color tick;
  final Color thumb;

  @override
  void paint(Canvas canvas, Size size) {
    final inset = lerpDouble(28, 32, openness)!;
    final track = size.height - 2 * inset;
    if (track <= 0 || intervals <= 0 || level.isNaN) return;
    final pitch = track / intervals;
    final center = size.width / 2;
    final thumbY = inset + (1 - level) * track;
    final halfWidth = lerpDouble(3.5, 5, openness)!;
    final crowded = ((pitch - 3) / 2).clamp(0.0, 1.0);
    final pen = Paint()..strokeCap = StrokeCap.round;
    for (var i = 0; i <= intervals; i++) {
      final y = inset + i * pitch;
      final separation = ((y - thumbY).abs() / Spacing.sm).clamp(0.0, 1.0);
      final scale = separation * separation * (3 - 2 * separation);
      if (scale == 0) continue;
      pen
        ..strokeWidth = 1.75 * scale
        ..color = tick.withValues(alpha: i.isOdd ? crowded : 1);
      canvas.drawLine(
        Offset(center - halfWidth * scale, y),
        Offset(center + halfWidth * scale, y),
        pen,
      );
    }
    pen
      ..strokeWidth = 3
      ..color = thumb;
    canvas.drawLine(
      Offset(center - halfWidth - 2, thumbY),
      Offset(center + halfWidth + 2, thumbY),
      pen,
    );
  }

  @override
  bool shouldRepaint(_ZoomRuler old) =>
      old.level != level ||
      old.openness != openness ||
      old.intervals != intervals ||
      old.tick != tick ||
      old.thumb != thumb;
}
