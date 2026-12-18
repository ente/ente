import "dart:async";
import "dart:math" as math;

import "package:ente_strings/ente_strings.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/ui/viewer/photobook/book_binding.dart";

class LayflatBook extends StatefulWidget {
  const LayflatBook({required this.pageSize, required this.pages, super.key});

  final double pageSize;
  final List<Widget?> pages;

  @override
  State<LayflatBook> createState() => _LayflatBookState();
}

class _LayflatBookState extends State<LayflatBook>
    with TickerProviderStateMixin {
  late final _position = AnimationController.unbounded(vsync: this);
  late final _twinkle = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 6),
  );
  int get _last => widget.pages.length ~/ 2;
  Timer? _intro;
  Animation<double>? _sheetAnimation;
  bool _manual = false;
  double _dragStart = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final animation = ModalRoute.of(context)?.animation;
    if (animation != _sheetAnimation) {
      _sheetAnimation?.removeStatusListener(_onSheetStatus);
      _sheetAnimation = animation;
      animation?.addStatusListener(_onSheetStatus);
    }
    if (MediaQuery.disableAnimationsOf(context)) {
      _twinkle.stop();
    } else if (!_twinkle.isAnimating) {
      _twinkle.repeat();
    }
    _scheduleIntro();
  }

  void _onSheetStatus(AnimationStatus _) => _scheduleIntro();

  void _scheduleIntro() {
    _intro?.cancel();
    final next = _position.value.round() + 1;
    if (_manual ||
        _sheetAnimation?.isForwardOrCompleted == false ||
        _position.isAnimating ||
        MediaQuery.disableAnimationsOf(context) ||
        next > 4 ||
        next >= _last ||
        (next > 1 &&
            widget.pages[next * 2 - 1] == null &&
            widget.pages[next * 2] == null)) {
      return;
    }
    Future<void> turn() async {
      await _turnTo(
        next,
        duration: Duration(milliseconds: next == 1 ? 980 : 840),
      );
      if (mounted) _scheduleIntro();
    }

    if (next == 1) {
      unawaited(turn());
    } else {
      _intro = Timer(const Duration(seconds: 1), turn);
    }
  }

  void _takeControl() {
    _intro?.cancel();
    _manual = true;
    _position.stop();
  }

  Future<void> _turnTo(
    int target, {
    Duration duration = const Duration(milliseconds: 700),
  }) => _position.animateTo(
    target.clamp(0, _last).toDouble(),
    duration: MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : duration,
    curve: Curves.easeInOutCubic,
  );

  void _step(int delta) {
    _takeControl();
    unawaited(_turnTo(_position.value.round() + delta));
  }

  @override
  void dispose() {
    _sheetAnimation?.removeStatusListener(_onSheetStatus);
    _intro?.cancel();
    _twinkle.dispose();
    _position.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = widget.pageSize;
    final overhang = size / 60;
    final width = size + overhang;
    final height = size + overhang * 2;
    return AnimatedBuilder(
      animation: _position,
      builder: (context, _) {
        final pos = _position.value;
        final spread = pos.floor();
        final t = pos - spread;
        final front = 2 * spread;
        final centerShift =
            width / 2 * ((pos - _last + 1).clamp(0, 1) - (1 - pos).clamp(0, 1));
        String spreadLabel(int index) => "${index + 1} / ${_last + 1}";
        final current = pos.round();
        return Semantics(
          label: context.strings.makeAPhotobook,
          value: spreadLabel(current),
          increasedValue: current < _last ? spreadLabel(current + 1) : null,
          decreasedValue: current > 0 ? spreadLabel(current - 1) : null,
          onIncrease: current < _last ? () => _step(1) : null,
          onDecrease: current > 0 ? () => _step(-1) : null,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            excludeFromSemantics: true,
            onTapUp: (d) => _step(
              pos == 0 ||
                      (pos < _last &&
                          d.localPosition.dx >= context.size!.width / 2)
                  ? 1
                  : -1,
            ),
            onHorizontalDragStart: (_) {
              _takeControl();
              _dragStart = pos;
            },
            onHorizontalDragUpdate: (d) {
              _position.value = (_position.value - d.delta.dx / size).clamp(
                math.max(0.0, _dragStart.ceilToDouble() - 1),
                math.min(_last.toDouble(), _dragStart.floorToDouble() + 1),
              );
            },
            onHorizontalDragEnd: (d) {
              final velocity = d.primaryVelocity ?? 0;
              final target = velocity.abs() < 200
                  ? _position.value.round()
                  : velocity < 0
                  ? _position.value.ceil()
                  : _position.value.floor();
              unawaited(_turnTo(target));
            },
            onHorizontalDragCancel: () =>
                unawaited(_turnTo(_position.value.round())),
            child: CustomPaint(
              painter: BookStars(
                scale: size / (321 * .971),
                open: 1 - 2 * centerShift.abs() / width,
                clock: _twinkle,
                light: Theme.of(context).brightness == Brightness.light,
              ),
              child: RepaintBoundary(
                child: Center(
                  child: Transform.rotate(
                    angle: -math.pi / 36,
                    child: Transform.translate(
                      offset: Offset(centerShift, 0),
                      child: SizedBox(
                        width: width * 2,
                        height: height,
                        child: Stack(
                          clipBehavior: Clip.none,
                          children: [
                            for (final hinge in [_last - 1, 0])
                              _board(hinge, pos, width),
                            for (final index in [
                              front - 2,
                              front + 3,
                              front - 1,
                              front + 2,
                              front,
                              front + 1,
                            ])
                              if (index >= 0 && index < widget.pages.length)
                                _face(index, front, t, width, overhang),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _board(int hinge, double position, double width) {
    final t = (position - hinge).clamp(0.0, 1.0);
    final left = t >= .5;
    return _leaf(
      left: left,
      width: width,
      turn: t,
      child: CustomPaint(
        painter: BookBoard(left: left, cover: hinge == 0 ? !left : left),
      ),
    );
  }

  Widget _face(int index, int front, double t, double width, double overhang) {
    final left = index.isOdd;
    final turning = index == front || index == front + 1;
    final visible =
        index == front - 1 ||
        (index == front + 2 && t > 0) ||
        (index == front && t < .5) ||
        (index == front + 1 && t >= .5);
    final cover = index == 0 || index == widget.pages.length - 1;
    return _leaf(
      key: ValueKey(index),
      left: left,
      width: width,
      turn: turning ? t : (left ? 1 : 0),
      child: Offstage(
        offstage: !visible,
        child: ClipRect(
          child: Padding(
            padding: cover
                ? EdgeInsets.zero
                : EdgeInsets.fromLTRB(
                    left ? overhang : 0,
                    overhang,
                    left ? 0 : overhang,
                    overhang,
                  ),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: cover && left ? const Color(0xfff5f5f5) : Colors.white,
                borderRadius: cover
                    ? BorderRadius.circular(width * .0046)
                    : null,
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x38000000),
                    blurRadius: 2,
                    offset: Offset(0, 1),
                  ),
                ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(cover ? width * .0046 : 0),
                child: CustomPaint(
                  foregroundPainter: BookSurface(
                    left: left,
                    cover: cover,
                    shade: turning ? math.sin(t * math.pi) * .22 : 0,
                  ),
                  child: widget.pages[index],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _leaf({
    Key? key,
    required bool left,
    required double width,
    required double turn,
    required Widget child,
  }) => Positioned.fill(
    key: key,
    left: left ? 0 : width,
    right: left ? width : 0,
    child: Transform(
      alignment: left ? Alignment.centerRight : Alignment.centerLeft,
      transform: Matrix4.identity()
        ..setEntry(3, 2, -1 / (width * 6))
        ..rotateY((left ? 1 - turn : -turn) * math.pi),
      child: child,
    ),
  );
}
