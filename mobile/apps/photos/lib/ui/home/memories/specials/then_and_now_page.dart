import "dart:async";
import "dart:math";

import "package:ente_components/hugeicons.dart";
import "package:ente_components/theme/text_styles.dart" as component;
import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:intl/intl.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/events/memories_changed_event.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/memories/memory.dart";
import "package:photos/models/memories/special_memory.dart";
import "package:photos/service_locator.dart";
import "package:photos/ui/home/memories/memory_music_session.dart";
import "package:photos/ui/home/memories/memory_progress_indicator.dart";
import "package:photos/ui/home/memories/specials/special_memory_chrome.dart";
import "package:photos/ui/viewer/gallery/jump_to_date_gallery.dart";

class ThenAndNowPage extends StatefulWidget {
  final ThenAndNowMemory memory;
  final bool isActive;
  final VoidCallback? onNextMemory;
  final VoidCallback? onPreviousMemory;

  const ThenAndNowPage({
    required this.memory,
    required this.isActive,
    this.onNextMemory,
    this.onPreviousMemory,
    super.key,
  });

  @override
  State<ThenAndNowPage> createState() => _ThenAndNowPageState();
}

class _ThenAndNowPageState extends State<ThenAndNowPage>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  static const _showDuration = Duration(seconds: 11);
  static const _restingSplit = 0.5;

  late final _snap = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 360),
  );
  final _split = ValueNotifier<double>(_restingSplit);
  Animation<double>? _snappedSplit;
  AnimationController? _progress;
  bool _isNowReady = false;
  bool _isThenReady = false;
  bool _hasFailed = false;
  int _attempt = 0;
  bool _hasStarted = false;
  bool _isHeld = false;
  bool _isSharing = false;
  bool _isRouteCurrent = true;
  bool _isAppResumed = true;
  MemoryAudioScope? _memoryAudio;
  late final StreamSubscription<MemoriesChangedEvent> _memoriesChanged;

  late final Memory _then = widget.memory.then;
  late final Memory _now = widget.memory.now;

  bool get _isReady => _isNowReady && _isThenReady;

  bool get _isPlaying =>
      widget.isActive &&
      _isRouteCurrent &&
      _isAppResumed &&
      _isReady &&
      !_isHeld &&
      !_isSharing;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _isAppResumed = _isResumed(WidgetsBinding.instance.lifecycleState);
    _snap.addListener(() {
      final snappedSplit = _snappedSplit;
      if (snappedSplit != null) _split.value = snappedSplit.value;
    });
    _memoriesChanged = Bus.instance.on<MemoriesChangedEvent>().listen((_) {
      if (!widget.memory.isShowable) setState(() {});
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _memoryAudio = MemoryAudioScope.maybeOf(context);
    _isRouteCurrent = ModalRoute.isCurrentOf(context) ?? true;
    _sync();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _isAppResumed = _isResumed(state);
    _sync();
  }

  bool _isResumed(AppLifecycleState? state) {
    return state == null || state == AppLifecycleState.resumed;
  }

  @override
  void didUpdateWidget(covariant ThenAndNowPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isActive == widget.isActive) return;
    if (widget.isActive) {
      _hasStarted = false;
      _snap.stop();
      _split.value = _restingSplit;
      _progress?.reset();
    }
    _sync();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _memoriesChanged.cancel();
    _snap.dispose();
    _split.dispose();
    super.dispose();
  }

  void _sync() {
    if (widget.isActive) {
      _memoryAudio?.activateMusic(
        widget.memory.id,
        currentItemIsVideo: false,
        viewerActionPaused: !_isRouteCurrent || _isSharing,
      );
    }
    if (!_isPlaying) {
      _progress?.stop();
      return;
    }
    if (!_hasStarted) {
      _hasStarted = true;
      unawaited(memoriesCacheService.markMemoryAsSeen(_then, false));
      unawaited(memoriesCacheService.markMemoryAsSeen(_now, true));
    }
    _progress?.forward();
  }

  void _onNowReady(Size _) {
    setState(() => _isNowReady = true);
    _sync();
  }

  void _onThenReady(Size _) {
    setState(() => _isThenReady = true);
    _sync();
  }

  void _onFailed() {
    setState(() => _hasFailed = true);
  }

  void _retry() {
    setState(() {
      _hasFailed = false;
      _isNowReady = false;
      _isThenReady = false;
      _attempt++;
    });
  }

  void _hold(bool isHeld) {
    _isHeld = isHeld;
    _sync();
  }

  Future<void> _share() async {
    _isSharing = true;
    _sync();
    await shareSpecialMemoryLink(context, widget.memory);
    if (!mounted) return;
    _isSharing = false;
    _sync();
  }

  void _dragBy(double fraction) {
    _snap.stop();
    final split = (_split.value + fraction).clamp(0.0, 1.0);
    if ((split - 0.5) * (_split.value - 0.5) < 0) tickHaptic();
    _split.value = split;
  }

  void _snapTo(double split) {
    _snappedSplit = Tween<double>(
      begin: _split.value,
      end: split,
    ).chain(CurveTween(curve: Curves.easeOutCubic)).animate(_snap);
    _snap.forward(from: 0);
  }

  Future<void> _openDate(EnteFile file) async {
    _hold(true);
    await routeToPage(context, JumpToDateGallery(fileToJumpTo: file));
    if (!mounted) return;
    if (widget.memory.isShowable) {
      _hold(false);
      return;
    }
    final onOtherMemory = widget.onNextMemory ?? widget.onPreviousMemory;
    if (onOtherMemory != null) {
      onOtherMemory();
    } else {
      unawaited(Navigator.of(context).maybePop());
    }
  }

  @override
  Widget build(BuildContext context) {
    final memory = widget.memory;
    final safePadding = MediaQuery.paddingOf(context);
    final memoryAudio = MemoryAudioScope.maybeOf(context);
    final locale = Localizations.localeOf(context).toLanguageTag();
    String dateOf(EnteFile file) =>
        DateFormat.yMMMd(locale).format(file.captureDateTime);
    return SpecialMemoryGestures(
      onHold: _hold,
      onPreviousMemory: widget.onPreviousMemory,
      onNextMemory: widget.onNextMemory,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (memory.isShowable)
            Padding(
              padding: EdgeInsets.fromLTRB(
                safePadding.left,
                safePadding.top + kSpecialMemoryPhotoTop - 48,
                safePadding.right,
                safePadding.bottom + 24,
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: ValueListenableBuilder<double>(
                      valueListenable: _split,
                      builder: (context, split, _) {
                        final showsNow = split <= 0.5;
                        return Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            _DatePill(
                              dateOf(_then.file),
                              isActive: !showsNow,
                              onTap: () => _openDate(_then.file),
                            ),
                            _DatePill(
                              dateOf(_now.file),
                              isActive: showsNow,
                              onTap: () => _openDate(_now.file),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                  const SizedBox(height: 12),
                  Flexible(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          final width = min(
                            constraints.maxWidth,
                            (constraints.maxHeight -
                                    _CompareFrame.gripOverhang) *
                                kSpecialMemoryPhotoAspectRatio,
                          );
                          final photoSize = Size(
                            width,
                            width / kSpecialMemoryPhotoAspectRatio,
                          );
                          if (_hasFailed) {
                            return SizedBox(
                              width: photoSize.width,
                              height:
                                  photoSize.height + _CompareFrame.gripOverhang,
                              child: SpecialMemoryLoadFailure(onRetry: _retry),
                            );
                          }
                          return AnimatedOpacity(
                            opacity: _isReady ? 1 : 0,
                            duration: const Duration(milliseconds: 350),
                            child: _CompareFrame(
                              photoSize: photoSize,
                              split: _split,
                              then: MemoryPhoto(
                                _then.file,
                                key: ValueKey("then-$_attempt"),
                                loadsOriginal: true,
                                onReady: _onThenReady,
                                onFailed: _onFailed,
                              ),
                              now: MemoryPhoto(
                                _now.file,
                                key: ValueKey("now-$_attempt"),
                                loadsOriginal: true,
                                onReady: _onNowReady,
                                onFailed: _onFailed,
                              ),
                              onDrag: _dragBy,
                              onSnap: _snapTo,
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                  if (memoryAudio != null) ...[
                    const SizedBox(height: 12),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 5),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: MemoryAudioMuteButton(
                          memoryAudio,
                          backgroundColor: const Color(0x26FFFFFF),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            )
          else
            const SizedBox.shrink(),
          SpecialMemoryHeader(
            memoryID: memory.id,
            title: memory.title,
            onShare: isLocalGalleryMode ? null : _share,
            progress: MemoryProgressIndicator(
              totalSteps: 1,
              currentIndex: 0,
              duration: _showDuration,
              height: 3,
              unselectedColor: Colors.white.withValues(alpha: 0.35),
              animationController: (controller) {
                _progress = controller;
                if (_isPlaying) controller.forward();
              },
              onAnimationControllerDisposed: (controller) {
                if (_progress == controller) _progress = null;
              },
              onComplete: () => widget.onNextMemory?.call(),
            ),
          ),
        ],
      ),
    );
  }
}

class _CompareFrame extends StatelessWidget {
  static const gripOverhang = 13.0;
  static const _radius = 14.0;
  static const _seamWidth = 3.0;
  static const _gripWidth = 44.0;

  final Size photoSize;
  final ValueNotifier<double> split;
  final Widget then;
  final Widget now;
  final ValueChanged<double> onDrag;
  final ValueChanged<double> onSnap;

  const _CompareFrame({
    required this.photoSize,
    required this.split,
    required this.then,
    required this.now,
    required this.onDrag,
    required this.onSnap,
  });

  @override
  Widget build(BuildContext context) {
    final width = photoSize.width;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onHorizontalDragUpdate: (details) => onDrag(details.delta.dx / width),
      onTapUp: (details) =>
          onSnap(details.localPosition.dx < width / 2 ? 1 : 0),
      child: SizedBox(
        width: width,
        height: photoSize.height + gripOverhang,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned.fromRect(
              rect: Offset.zero & photoSize,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(_radius),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    const ColoredBox(color: Color(0xFF0B0C0C)),
                    now,
                    ValueListenableBuilder<double>(
                      valueListenable: split,
                      child: then,
                      builder: (context, value, child) => ClipRect(
                        clipper: LeftPartClipper(value),
                        child: child,
                      ),
                    ),
                    const Align(
                      alignment: Alignment.bottomCenter,
                      child: SizedBox(
                        height: 96,
                        width: double.infinity,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [Colors.transparent, Color(0x66000000)],
                            ),
                          ),
                        ),
                      ),
                    ),
                    ValueListenableBuilder<double>(
                      valueListenable: split,
                      builder: (context, value, _) => Positioned(
                        left: value * width - _seamWidth / 2,
                        top: 0,
                        bottom: 0,
                        width: _seamWidth,
                        child: const ColoredBox(color: Colors.black),
                      ),
                    ),
                    DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(_radius),
                        border: Border.all(color: const Color(0x14FFFFFF)),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            ValueListenableBuilder<double>(
              valueListenable: split,
              builder: (context, value, _) => Positioned(
                left: value * width - _gripWidth / 2,
                top: photoSize.height - gripOverhang,
                child: const _Grip(),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Grip extends StatelessWidget {
  const _Grip();

  @override
  Widget build(BuildContext context) {
    const ridge = SizedBox(
      width: 1.5,
      height: 10,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: Color(0x59000000),
          borderRadius: BorderRadius.all(Radius.circular(1)),
        ),
      ),
    );
    return Container(
      width: _CompareFrame._gripWidth,
      height: _CompareFrame.gripOverhang * 2,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(_CompareFrame.gripOverhang),
        boxShadow: const [
          BoxShadow(
            color: Color(0x99000000),
            blurRadius: 12,
            offset: Offset(0, 4),
          ),
          BoxShadow(
            color: Color(0x66000000),
            blurRadius: 2,
            offset: Offset(0, 1),
          ),
        ],
      ),
      child: const Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [ridge, SizedBox(width: 5), ridge, SizedBox(width: 5), ridge],
      ),
    );
  }
}

class _DatePill extends StatelessWidget {
  static const _style = TextStyle(
    fontFamily: component.TextStyles.outfitFontFamily,
    package: component.TextStyles.fontPackage,
    fontSize: 14,
    height: 1,
    fontWeight: FontWeight.w500,
    letterSpacing: 0,
  );

  final String date;
  final bool isActive;
  final VoidCallback onTap;

  const _DatePill(this.date, {required this.isActive, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: TweenAnimationBuilder<double>(
        tween: Tween(end: isActive ? 1 : 0),
        duration: const Duration(milliseconds: 200),
        builder: (context, active, _) {
          final foreground = Color.lerp(
            const Color(0xB8FFFFFF),
            Colors.white,
            active,
          )!;
          return Container(
            height: 36,
            padding: const EdgeInsets.only(left: 14, right: 12),
            decoration: ShapeDecoration(
              color: Color.lerp(
                const Color(0x12FFFFFF),
                const Color(0x22FFFFFF),
                active,
              ),
              shape: StadiumBorder(
                side: BorderSide(
                  color: Color.lerp(
                    const Color(0x1AFFFFFF),
                    const Color(0x33FFFFFF),
                    active,
                  )!,
                ),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(date, style: _style.copyWith(color: foreground)),
                const SizedBox(width: 4),
                HugeIcon(
                  icon: HugeIcons.strokeRoundedArrowRight01,
                  size: 14,
                  strokeWidth: 2,
                  color: foreground.withValues(alpha: foreground.a * 0.7),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}
