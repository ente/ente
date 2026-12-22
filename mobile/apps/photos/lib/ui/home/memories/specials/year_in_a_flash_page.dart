import "dart:async";
import "dart:math";
import "dart:ui" as ui;

import "package:collection/collection.dart";
import "package:ente_components/theme/radii.dart";
import "package:ente_components/theme/spacing.dart";
import "package:ente_components/theme/text_styles.dart" as component;
import "package:flutter/foundation.dart";
import "package:flutter/scheduler.dart";
import "package:flutter/semantics.dart";
import "package:intl/intl.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/events/memories_changed_event.dart";
import "package:photos/models/memories/memory.dart";
import "package:photos/models/memories/special_memory.dart";
import "package:photos/module/download/thumbnail.dart";
import "package:photos/service_locator.dart";
import "package:photos/ui/home/memories/memory_music_session.dart";
import "package:photos/ui/home/memories/memory_progress_indicator.dart";
import "package:photos/ui/home/memories/specials/special_memory_chrome.dart";

class YearInAFlashPage extends StatefulWidget {
  final YearInAFlashMemory memory;
  final bool isActive;
  final VoidCallback? onNextMemory;
  final VoidCallback? onPreviousMemory;

  const YearInAFlashPage({
    required this.memory,
    required this.isActive,
    this.onNextMemory,
    this.onPreviousMemory,
    super.key,
  });

  @override
  State<YearInAFlashPage> createState() => _YearInAFlashPageState();
}

class _YearInAFlashPageState extends State<YearInAFlashPage>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  static const _bufferedAhead = 10;
  static const _keptBehind = 7;
  static const _startBuffer = 6;
  static const _finaleDuration = Duration(milliseconds: 4200);
  static const _reelBottom = 28.0;
  static const _photoBottom = _reelBottom + 134;

  final Map<int, ui.Image> _prints = {};
  final Set<int> _unavailable = {};
  final Set<int> _loading = {};
  int _shown = -1;
  int? _photoFrame;
  int? _pendingStep;
  int _loadGeneration = 0;
  bool _isHeld = false;
  bool _isLeaving = false;
  bool _isSharing = false;
  bool _isFinished = false;
  bool _isRouteCurrent = true;
  bool _isAppResumed = true;
  MemoryAudioScope? _memoryAudio;
  Timer? _timer;
  final _finaleElapsed = Stopwatch();
  late final StreamSubscription<MemoriesChangedEvent> _memoriesChanged;

  late final _viewerPreview = flagService.specialMemoriesViewerPreview;
  late final AnimationController? _photoProgress = _viewerPreview
      ? AnimationController(
          vsync: this,
          animationBehavior: AnimationBehavior.preserve,
        )
      : null;
  late final List<Memory> _frames = List.of(widget.memory.memories);
  late final List<int> _months = [
    for (final frame in _frames) frame.file.captureDateTime.month,
  ];
  final Set<Memory> _preloaded = {};

  bool get _canInteract =>
      widget.isActive &&
      _isRouteCurrent &&
      _isAppResumed &&
      !_isLeaving &&
      !_isSharing;

  bool get _isRunning => _canInteract && !_isHeld;

  bool get _hasFailed => _unavailable.length == _frames.length;

  int get _anchor => max(_shown, 0);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _isAppResumed = _isResumed(WidgetsBinding.instance.lifecycleState);
    _memoriesChanged = Bus.instance.on<MemoriesChangedEvent>().listen((_) {
      if (!_dropRemovedFrames()) return;
      setState(() {});
      if (_isRunning) _schedule();
    });
    unawaited(_buffer());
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
  void didUpdateWidget(covariant YearInAFlashPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isActive == widget.isActive) return;
    if (!widget.isActive) _pendingStep = null;
    if (widget.isActive && _isFinished) _restart();
    _sync();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _memoriesChanged.cancel();
    _timer?.cancel();
    _photoProgress?.dispose();
    for (final print in _prints.values) {
      print.dispose();
    }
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
    if (!_isRunning) {
      _pauseAdvance();
    } else if (!(_timer?.isActive ?? false)) {
      _schedule();
    }
  }

  void _restart() {
    _timer?.cancel();
    _photoProgress?.reset();
    _loadGeneration++;
    _pendingStep = null;
    for (final print in _prints.values) {
      print.dispose();
    }
    setState(() {
      _shown = -1;
      _photoFrame = null;
      _isFinished = false;
      _prints.clear();
      _unavailable.clear();
    });
    unawaited(_buffer());
    _sync();
  }

  bool _isKnown(int frame) {
    return _prints.containsKey(frame) || _unavailable.contains(frame);
  }

  int? get _nextToLoad {
    final pendingStep = _pendingStep;
    if (pendingStep != null) {
      final target = _frameInMonthDirection(pendingStep);
      if (_isFrame(target) && !_isKnown(target)) return target;
    }
    final anchor = _anchor;
    if (anchor < _frames.length && !_isKnown(anchor)) return anchor;
    var printsAhead = 0;
    for (var frame = anchor + 1; frame < _frames.length; frame++) {
      if (_prints.containsKey(frame)) {
        if (++printsAhead == _bufferedAhead) break;
      } else if (!_unavailable.contains(frame)) {
        return frame;
      }
    }
    if (!_viewerPreview) {
      final reelStart = max(0, anchor - _Reel.reach);
      for (var frame = anchor - 1; frame >= reelStart; frame--) {
        if (!_isKnown(frame)) return frame;
      }
    }
    return null;
  }

  bool _isFrame(int frame) => frame >= 0 && frame < _frames.length;

  int _frameInDirection(int direction) {
    var frame = _shown + direction;
    while (_isFrame(frame) && _unavailable.contains(frame)) {
      frame += direction;
    }
    return frame;
  }

  int _frameInMonthDirection(int direction) {
    if (_shown < 0) return -1;
    for (
      var month = _months[_shown] + direction;
      month >= 1 && month <= DateTime.monthsPerYear;
      month += direction
    ) {
      final first = _months.indexed.firstWhereOrNull(
        (entry) => entry.$2 == month && !_unavailable.contains(entry.$1),
      );
      if (first != null) return first.$1;
    }
    return direction < 0 ? -1 : _frames.length;
  }

  bool get _canStart {
    final loadable = _frames.length - _unavailable.length;
    return _prints.length >= min(_startBuffer, loadable);
  }

  Future<void> _buffer() async {
    while (mounted) {
      _dropRemovedFrames();
      final frame = _nextToLoad;
      // A new month can load while a previous tap is still waiting.
      if (frame == null ||
          (!_viewerPreview && _loading.isNotEmpty) ||
          !_loading.add(frame)) {
        return;
      }
      try {
        final generation = _loadGeneration;
        _preloadFrom(frame);
        final print = await _decode(_frames[frame]);
        if (!mounted || generation != _loadGeneration) {
          print?.dispose();
          continue;
        }
        setState(() {
          _dropRemovedFrames();
          if (_unavailable.contains(frame)) {
            print?.dispose();
          } else if (print == null) {
            _unavailable.add(frame);
          } else {
            _prints[frame] = print;
          }
          _showLoadedPhoto();
        });
        _dropDistantPrints();
        if (_isRunning && !(_timer?.isActive ?? false)) _schedule();
      } finally {
        _loading.remove(frame);
      }
    }
  }

  void _preloadFrom(int frame) {
    final window = _frames.skip(frame).take(_bufferedAhead);
    for (final ahead in window) {
      if (ahead.file.isRemoteOnlyFile && _preloaded.add(ahead)) {
        preloadThumbnail(ahead.file);
      }
    }
  }

  Future<ui.Image?> _decode(Memory frame) async {
    try {
      final bytes = await getThumbnail(frame.file);
      if (bytes == null) return null;
      final codec = await ui.instantiateImageCodec(bytes);
      try {
        return (await codec.getNextFrame()).image;
      } finally {
        codec.dispose();
      }
    } catch (_) {
      return null;
    }
  }

  bool _dropRemovedFrames() {
    final remaining = widget.memory.memories;
    if (remaining.length == _frames.length) return false;
    var hasDropped = false;
    for (final (index, frame) in _frames.indexed) {
      if (remaining.contains(frame)) continue;
      _prints.remove(index)?.dispose();
      if (_photoFrame == index) _photoFrame = null;
      hasDropped = _unavailable.add(index) || hasDropped;
    }
    return hasDropped;
  }

  void _dropDistantPrints() {
    final anchor = _anchor;
    final pendingStep = _pendingStep;
    final pendingFrame = pendingStep == null
        ? null
        : _frameInMonthDirection(pendingStep);
    var printsAhead = 0;
    for (final frame in _prints.keys.toList()..sort()) {
      if (frame > anchor) printsAhead++;
      final isDistant =
          frame < anchor - _keptBehind || printsAhead > _bufferedAhead;
      if (isDistant && frame != _photoFrame && frame != pendingFrame) {
        _prints.remove(frame)!.dispose();
      }
    }
  }

  void _showLoadedPhoto() {
    if (_prints.containsKey(_shown)) _photoFrame = _shown;
  }

  Duration _paceOf(int frame) {
    final progress = _frames.length < 2 ? 0.0 : frame / (_frames.length - 1);
    final lingering = 1 - sin(pi * progress);
    return Duration(milliseconds: (380 + 520 * lingering * lingering).round());
  }

  void _pauseAdvance() {
    _timer?.cancel();
    _photoProgress?.stop();
    _finaleElapsed.stop();
  }

  void _schedule() {
    _timer?.cancel();
    _dropRemovedFrames();
    final pendingStep = _pendingStep;
    if (pendingStep != null) {
      final target = _frameInMonthDirection(pendingStep);
      if (!_isFrame(target) || _prints.containsKey(target)) {
        _timer = Timer(Duration.zero, () => _stepMonth(pendingStep));
      } else {
        unawaited(_buffer());
      }
      return;
    }
    final next = _frameInDirection(1);
    if (_viewerPreview && _unavailable.contains(_shown) && !_hasFailed) {
      final target = _isFrame(next) ? next : _frameInDirection(-1);
      _timer = Timer(Duration.zero, () => _show(target));
      return;
    }
    if (_isFinished) {
      final onNextMemory = widget.onNextMemory;
      if (onNextMemory != null) {
        if (_viewerPreview) _finaleElapsed.start();
        _timer = Timer(
          _finaleDuration - _finaleElapsed.elapsed,
          _viewerPreview ? () => unawaited(_leave(onNextMemory)) : onNextMemory,
        );
      }
      return;
    }
    final isShownLoading = _shown >= 0 && !_isKnown(_shown);
    if (_hasFailed || isShownLoading) return;
    if (_shown < 0) {
      if (_canStart && _prints.containsKey(next)) {
        _timer = Timer(Duration.zero, () => _show(next));
      }
      return;
    }
    final photoProgress = _photoProgress;
    final dwell =
        _paceOf(_shown) +
        (photoProgress == null
            ? Duration.zero
            : const Duration(milliseconds: 620));
    final remaining = dwell * (1 - (photoProgress?.value ?? 0));
    if (photoProgress != null &&
        !photoProgress.isAnimating &&
        photoProgress.value < 1) {
      photoProgress.duration = dwell;
      unawaited(photoProgress.forward());
    }
    if (_isFrame(next) && !_prints.containsKey(next)) {
      if (_viewerPreview) unawaited(_buffer());
      return;
    }
    _timer = Timer(
      remaining,
      next < _frames.length ? () => _show(next) : _startFinale,
    );
  }

  void _show(int frame) {
    if (_viewerPreview && _photoFrame != null && !_prints.containsKey(frame)) {
      _sync();
      return;
    }
    final turnsTheMonth = _shown < 0 || _months[_shown] != _months[frame];
    if (turnsTheMonth) tickHaptic();
    _photoProgress?.reset();
    setState(() {
      _shown = frame;
      _isFinished = false;
      _showLoadedPhoto();
    });
    _dropDistantPrints();
    unawaited(_buffer());
    if (_isRunning) _schedule();
  }

  void _scrubTo(int frame) {
    final target = frame.clamp(0, _frames.length - 1);
    if (target == _shown) return;
    _timer?.cancel();
    _show(target);
  }

  void _stepMonth(int direction) {
    if (!_canInteract) return;
    final target = _frameInMonthDirection(direction);
    _pendingStep = null;
    if (!_isFrame(target)) {
      final onAdjacent = direction < 0
          ? widget.onPreviousMemory
          : widget.onNextMemory;
      if (onAdjacent != null) {
        unawaited(_leave(onAdjacent));
      } else if (_isRunning) {
        _schedule();
      }
    } else if (_prints.containsKey(target)) {
      _show(target);
    } else {
      _pauseAdvance();
      _pendingStep = direction;
      unawaited(_buffer());
    }
  }

  Map<CustomSemanticsAction, VoidCallback> _monthActions(BuildContext context) {
    final labels = MaterialLocalizations.of(context);
    final previous = _isFrame(_frameInMonthDirection(-1));
    final next = _isFrame(_frameInMonthDirection(1));
    return {
      if (previous || widget.onPreviousMemory != null)
        CustomSemanticsAction(
          label: previous
              ? labels.previousMonthTooltip
              : labels.previousPageTooltip,
        ): () =>
            _stepMonth(-1),
      if (next || widget.onNextMemory != null)
        CustomSemanticsAction(
          label: next ? labels.nextMonthTooltip : labels.nextPageTooltip,
        ): () =>
            _stepMonth(1),
    };
  }

  Future<void> _leave(FutureOr<void> Function() onAdjacent) async {
    if (_isLeaving) return;
    _isLeaving = true;
    _finaleElapsed.reset();
    _pauseAdvance();
    try {
      await onAdjacent();
    } finally {
      if (mounted) {
        _isLeaving = false;
        _sync();
      }
    }
  }

  void _startFinale() {
    _markFinished();
    _schedule();
  }

  void _markFinished() {
    if (_isFinished) return;
    _finaleElapsed.reset();
    _photoProgress?.value = 1;
    setState(() => _isFinished = true);
    unawaited(_markSeen());
  }

  Future<void> _markSeen() async {
    final unseen = widget.memory.memories
        .where((frame) => !frame.isSeen())
        .toList();
    for (final frame in unseen) {
      await memoriesCacheService.markMemoryAsSeen(frame, frame == unseen.last);
    }
  }

  void _hold(bool isHeld) {
    _isHeld = isHeld;
    _sync();
  }

  Future<void> _share() async {
    if (_viewerPreview && !_canInteract) return;
    _pendingStep = null;
    _isSharing = true;
    _sync();
    try {
      await shareSpecialMemoryLink(context, widget.memory);
    } finally {
      if (mounted) {
        _isSharing = false;
        _sync();
      }
    }
  }

  Widget _buildMonthProgress() {
    final photoProgress = _photoProgress;
    final totals = List.filled(DateTime.monthsPerYear, 0);
    final shown = List.filled(DateTime.monthsPerYear, 0);
    for (final (frame, month) in _months.indexed) {
      if (photoProgress != null && _unavailable.contains(frame)) continue;
      totals[month - 1]++;
      if (frame < _shown || (photoProgress == null && frame == _shown)) {
        shown[month - 1]++;
      }
    }
    final currentMonth = _shown < 0 ? 0 : _months[_shown];
    final progress = <double>[
      for (var month = 1; month <= DateTime.monthsPerYear; month++)
        totals[month - 1] == 0
            ? (month < currentMonth ? 1 : 0)
            : shown[month - 1] / totals[month - 1],
    ];
    final activeIndex = currentMonth - 1;
    final activeProgress =
        photoProgress != null &&
            activeIndex >= 0 &&
            !_unavailable.contains(_shown)
        ? Tween<double>(
            begin: progress[activeIndex],
            end: (shown[activeIndex] + 1) / totals[activeIndex],
          ).animate(photoProgress)
        : null;
    return _MonthProgress(
      progress,
      isPreview: _viewerPreview,
      activeIndex: activeIndex,
      activeProgress: activeProgress,
    );
  }

  @override
  Widget build(BuildContext context) {
    final memory = widget.memory;
    final safePadding = MediaQuery.paddingOf(context);
    final memoryAudio = MemoryAudioScope.maybeOf(context);
    final locale = _viewerPreview
        ? specialMemoryDateLocale(context).toLanguageTag()
        : Localizations.localeOf(context).toLanguageTag();
    final isLandscape =
        MediaQuery.orientationOf(context) == Orientation.landscape;
    final frame = _viewerPreview ? _photoFrame : _shown;
    final taken = frame == null || frame < 0
        ? null
        : _frames[frame].file.captureDateTime;
    final onShare = isLocalGalleryMode ? null : _share;
    final header = SpecialMemoryHeader(
      memoryID: memory.id,
      title: memory.title,
      isPreview: _viewerPreview,
      subtitle: taken == null
          ? null
          : _viewerPreview
          ? DateFormat.yMMMd(locale).format(taken)
          : DateFormat.MMMMd(locale).format(taken),
      onShare: _viewerPreview ? null : onShare,
      progress: _buildMonthProgress(),
    );
    final photo = ClipRRect(
      borderRadius: BorderRadius.circular(_viewerPreview ? Radii.lg : 14),
      child: Stack(
        fit: StackFit.expand,
        children: [
          AnimatedSwitcher(
            duration: _fadeOf(_photoFrame),
            switchInCurve: Curves.easeInOut,
            switchOutCurve: Curves.easeInOut,
            transitionBuilder: _blurFadeTransition,
            layoutBuilder: _stackedLayout,
            child: _buildPhoto(),
          ),
          if (taken != null && !_isFinished && !_hasFailed)
            _MonthLabel(
              DateFormat.MMMM(locale).format(taken).toUpperCase(),
              isPreview: _viewerPreview,
            ),
          if (!_viewerPreview && memoryAudio != null)
            Positioned(
              left: 2,
              bottom: 2,
              child: MemoryAudioMuteButton(memoryAudio),
            ),
        ],
      ),
    );
    if (_viewerPreview) {
      final preview = Stack(
        fit: StackFit.expand,
        children: [
          Column(
            children: [
              header,
              Expanded(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  excludeFromSemantics: true,
                  onTapUp: _shown < 0 && !_hasFailed
                      ? null
                      : (details) => _stepMonth(
                          SpecialMemoryGestures.isPreviousTap(context, details)
                              ? -1
                              : 1,
                        ),
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      safePadding.left + Spacing.lg,
                      Spacing.lg,
                      safePadding.right + Spacing.lg,
                      0,
                    ),
                    child: Align(
                      alignment: Alignment.topCenter,
                      child: AspectRatio(
                        aspectRatio: isLandscape ? 16 / 9 : 5 / 8,
                        child: Semantics(
                          customSemanticsActions: _monthActions(context),
                          child: photo,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              SizedBox(
                height: safePadding.bottom + kSpecialMemoryActionsHeight,
              ),
            ],
          ),
          SpecialMemoryActions(audio: memoryAudio, onShare: onShare),
        ],
      );
      return SpecialMemoryGestures(
        onHold: _hold,
        onPreviousMemory: null,
        onNextMemory: null,
        child: preview,
      );
    }
    return SpecialMemoryGestures(
      onHold: _hold,
      onPreviousMemory: widget.onPreviousMemory,
      onNextMemory: widget.onNextMemory,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned(
            left: safePadding.left + 20,
            top: safePadding.top + kSpecialMemoryPhotoTop,
            right: safePadding.right + 20,
            bottom: safePadding.bottom + _photoBottom,
            child: Align(
              alignment: Alignment.topCenter,
              child: AspectRatio(
                aspectRatio: kSpecialMemoryPhotoAspectRatio,
                child: photo,
              ),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: safePadding.bottom + _reelBottom,
            height: _Reel.height,
            child: _Reel(
              prints: _prints,
              frameCount: _frames.length,
              shown: _anchor,
              onScrub: _scrubTo,
            ),
          ),
          header,
        ],
      ),
    );
  }

  Widget _buildPhoto() {
    if (_hasFailed) {
      return SpecialMemoryLoadFailure(
        onRetry: _restart,
        isPreview: _viewerPreview,
      );
    }
    final frame = _photoFrame;
    final image = _prints[frame];
    if (frame == null || image == null) {
      return const Center(
        child: SizedBox.square(
          dimension: 28,
          child: CircularProgressIndicator(
            color: Colors.white,
            strokeWidth: 2.5,
          ),
        ),
      );
    }
    return _FlashPhoto(
      key: ValueKey(frame),
      image: image,
      push: _pushOf(frame),
    );
  }

  Duration _fadeOf(int? frame) {
    if (frame == null) return const Duration(milliseconds: 220);
    return Duration(
      milliseconds: min(420, (_paceOf(frame).inMilliseconds * 0.75).round()),
    );
  }

  Duration _pushOf(int frame) {
    return Duration(
      milliseconds: (_paceOf(frame).inMilliseconds * 1.8).round().clamp(
        320,
        900,
      ),
    );
  }
}

Widget _stackedLayout(Widget? current, List<Widget> previous) {
  return Stack(fit: StackFit.expand, children: [...previous, ?current]);
}

Widget _blurFadeTransition(Widget child, Animation<double> animation) {
  return FadeTransition(
    opacity: animation,
    child: AnimatedBuilder(
      animation: animation,
      child: child,
      builder: (context, child) {
        final blur = animation.status == AnimationStatus.reverse
            ? 0.0
            : 3 * (1 - animation.value);
        return ImageFiltered(
          enabled: blur > 0,
          imageFilter: ui.ImageFilter.blur(sigmaX: blur, sigmaY: blur),
          child: child,
        );
      },
    ),
  );
}

class _FlashPhoto extends StatefulWidget {
  final ui.Image image;
  final Duration push;

  const _FlashPhoto({required this.image, required this.push, super.key});

  @override
  State<_FlashPhoto> createState() => _FlashPhotoState();
}

class _FlashPhotoState extends State<_FlashPhoto> {
  late final ui.Image _image;

  @override
  void initState() {
    super.initState();
    _image = widget.image.clone();
  }

  @override
  void dispose() {
    _image.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 1.035, end: 1),
      duration: widget.push,
      curve: const Cubic(0.22, 1, 0.36, 1),
      builder: (context, scale, child) =>
          Transform.scale(scale: scale, child: child),
      child: RawImage(
        image: _image,
        fit: BoxFit.cover,
        width: double.infinity,
        height: double.infinity,
      ),
    );
  }
}

class _MonthLabel extends StatelessWidget {
  static const _fontSize = 13.0;
  static const _lineHeight = 20.0;
  static const _style = TextStyle(
    fontFamily: component.TextStyles.outfitFontFamily,
    package: component.TextStyles.fontPackage,
    fontSize: _fontSize,
    height: _lineHeight / _fontSize,
    fontWeight: FontWeight.w600,
    letterSpacing: 2,
    color: Colors.white,
  );

  final String month;
  final bool isPreview;

  const _MonthLabel(this.month, {required this.isPreview});

  @override
  Widget build(BuildContext context) {
    if (!isPreview) {
      return _label(_lineHeight, const EdgeInsets.only(top: 56, bottom: 16));
    }
    final height =
        MediaQuery.textScalerOf(context).scale(_fontSize) *
        _lineHeight /
        _fontSize;
    const padding = EdgeInsets.fromLTRB(Spacing.sm, 56, Spacing.sm, 16);
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact =
            MediaQuery.sizeOf(context).height <= 360 ||
            constraints.maxHeight < height + padding.vertical;
        return _label(
          height,
          compact ? const EdgeInsets.all(Spacing.sm) : padding,
        );
      },
    );
  }

  Widget _label(double height, EdgeInsets padding) {
    return Align(
      alignment: Alignment.bottomCenter,
      child: DecoratedBox(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Colors.transparent, Color(0x80000000)],
          ),
        ),
        child: Padding(
          padding: padding,
          child: SizedBox(
            width: double.infinity,
            height: height,
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 340),
              switchInCurve: const Cubic(0.22, 1, 0.36, 1),
              switchOutCurve: const Cubic(0.22, 1, 0.36, 1).flipped,
              transitionBuilder: _rollTransition,
              child: isPreview
                  ? FittedBox(
                      key: ValueKey(month),
                      fit: BoxFit.scaleDown,
                      child: Text(month, maxLines: 1, style: _style),
                    )
                  : Text(
                      month,
                      key: ValueKey(month),
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      style: _style,
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

Widget _rollTransition(Widget child, Animation<double> animation) {
  return AnimatedBuilder(
    animation: animation,
    child: child,
    builder: (context, child) {
      final distance = 1 - animation.value;
      final isLeaving = animation.status == AnimationStatus.reverse;
      return FractionalTranslation(
        translation: Offset(0, isLeaving ? -distance : distance),
        child: Opacity(opacity: animation.value.clamp(0.0, 1.0), child: child),
      );
    },
  );
}

class _MonthProgress extends StatelessWidget {
  final List<double> months;
  final bool isPreview;
  final int activeIndex;
  final Animation<double>? activeProgress;

  const _MonthProgress(
    this.months, {
    required this.isPreview,
    required this.activeIndex,
    this.activeProgress,
  });

  Widget _fill(double progress) {
    return FractionallySizedBox(
      alignment: Alignment.centerLeft,
      widthFactor: progress,
      child: const ColoredBox(color: Colors.white),
    );
  }

  @override
  Widget build(BuildContext context) {
    final activeProgress = this.activeProgress;
    return Row(
      children: [
        for (final (index, shown) in months.indexed) ...[
          if (index > 0) const SizedBox(width: kMemoryProgressGap),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: SizedBox(
                height: kMemoryProgressHeight,
                child: ColoredBox(
                  color: Colors.white54,
                  child: isPreview
                      ? index == activeIndex && activeProgress != null
                            ? AnimatedBuilder(
                                animation: activeProgress,
                                builder: (_, _) => _fill(activeProgress.value),
                              )
                            : _fill(shown)
                      : TweenAnimationBuilder<double>(
                          tween: Tween(end: shown),
                          duration: const Duration(milliseconds: 220),
                          builder: (_, shown, _) => _fill(shown),
                        ),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _Reel extends StatefulWidget {
  static const height = 128.0;
  static const reach = 4;

  final Map<int, ui.Image> prints;
  final int frameCount;
  final int shown;
  final ValueChanged<int> onScrub;

  const _Reel({
    required this.prints,
    required this.frameCount,
    required this.shown,
    required this.onScrub,
  });

  @override
  State<_Reel> createState() => _ReelState();
}

class _ReelState extends State<_Reel> with SingleTickerProviderStateMixin {
  static const _dragPerFrame = 84.0;
  static const _settleMilliseconds = 110.0;

  late final _position = ValueNotifier<double>(widget.shown.toDouble());
  late final Ticker _ticker = createTicker(_settle);
  Duration? _lastTick;
  double? _dragStart;
  double _dragDistance = 0;
  double? _dragPosition;

  double get _target => _dragPosition ?? widget.shown.toDouble();

  @override
  void didUpdateWidget(covariant _Reel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.shown != widget.shown) _startSettling();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _position.dispose();
    super.dispose();
  }

  void _startSettling() {
    if (_ticker.isActive) return;
    _lastTick = null;
    unawaited(_ticker.start());
  }

  void _settle(Duration elapsed) {
    final step = elapsed - (_lastTick ?? elapsed);
    _lastTick = elapsed;
    final milliseconds = min(step.inMicroseconds / 1000, 250.0);
    final target = _target;
    final position =
        _position.value +
        (target - _position.value) *
            (1 - exp(-milliseconds / _settleMilliseconds));
    if ((target - position).abs() < 0.001) {
      _position.value = target;
      _ticker.stop();
    } else {
      _position.value = position;
    }
  }

  void _onDragStart(DragStartDetails _) {
    _dragStart = _position.value;
    _dragDistance = 0;
    _dragPosition = _position.value;
    _startSettling();
  }

  void _onDragUpdate(DragUpdateDetails details) {
    final start = _dragStart;
    if (start == null) return;
    _dragDistance += details.delta.dx;
    final position = (start - _dragDistance / _dragPerFrame).clamp(
      0.0,
      max(0, widget.frameCount - 1).toDouble(),
    );
    _dragPosition = position;
    widget.onScrub(position.round());
    _startSettling();
  }

  void _onDragEnd() {
    _dragStart = null;
    _dragPosition = null;
    _startSettling();
  }

  void _onTapUp(TapUpDetails details, double width) {
    final frame = _ReelPainter.frameAt(
      details.localPosition.dx - width / 2,
      width: width,
      focus: _position.value,
      frameCount: widget.frameCount,
    );
    if (frame != null) widget.onScrub(frame);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onHorizontalDragStart: _onDragStart,
        onHorizontalDragUpdate: _onDragUpdate,
        onHorizontalDragEnd: (_) => _onDragEnd(),
        onHorizontalDragCancel: _onDragEnd,
        onTapUp: (details) => _onTapUp(details, constraints.maxWidth),
        child: CustomPaint(
          size: Size.infinite,
          painter: _ReelPainter(
            position: _position,
            prints: widget.prints,
            frameCount: widget.frameCount,
            current: widget.shown,
          ),
        ),
      ),
    );
  }
}

class _ReelPainter extends CustomPainter {
  static const _angleStep = 0.36;
  static const _maxAngle = 1.5;
  static const _perspective = 460.0;
  static const _thumbSize = Size(60, 75);
  static const _thumbRadius = Radius.circular(9);
  static const _thumbLift = 8.5;
  static const _reflectionGap = 6.0;

  final ValueListenable<double> position;
  final Map<int, ui.Image> prints;
  final int frameCount;
  final int current;

  _ReelPainter({
    required this.position,
    required this.prints,
    required this.frameCount,
    required this.current,
  }) : super(repaint: position);

  static double _radiusFor(double width) => min(190.0, width / 2);

  static List<int> _visibleFrames(double focus, int frameCount) => [
    for (var frame = 0; frame < frameCount; frame++)
      if (((frame - focus) * _angleStep).abs() <= _maxAngle) frame,
  ];

  static double _projectedOffset(double angle, double radius) {
    final depth = (1 - cos(angle)) * radius;
    return sin(angle) * radius * _perspective / (_perspective + depth);
  }

  static int? frameAt(
    double offset, {
    required double width,
    required double focus,
    required int frameCount,
  }) {
    final radius = _radiusFor(width);
    return minBy(
      _visibleFrames(focus, frameCount),
      (frame) =>
          (_projectedOffset((frame - focus) * _angleStep, radius) - offset)
              .abs(),
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = Offset.zero & size;
    final focus = position.value;
    final visible = _visibleFrames(focus, frameCount)
      ..sort((a, b) => (b - focus).abs().compareTo((a - focus).abs()));
    canvas.clipRect(bounds);
    canvas.saveLayer(bounds, Paint());
    for (final frame in visible) {
      _paintThumb(canvas, size, frame, frame - focus);
    }
    canvas.drawRect(
      bounds,
      Paint()
        ..blendMode = BlendMode.dstIn
        ..shader = const LinearGradient(
          colors: [
            Colors.transparent,
            Colors.black,
            Colors.black,
            Colors.transparent,
          ],
          stops: [0, 0.14, 0.86, 1],
        ).createShader(bounds),
    );
    canvas.restore();
  }

  void _paintThumb(Canvas canvas, Size size, int frame, double offset) {
    final radius = _radiusFor(size.width);
    final angle = offset * _angleStep;
    final facing = max(0.0, cos(angle));
    final nearness = max(0.0, 1 - offset.abs());
    final scale = 1 + 0.16 * nearness * nearness * (3 - 2 * nearness);
    final opacity = 0.15 + 0.85 * pow(facing, 1.6);
    final brightness = 0.45 + 0.55 * facing * facing;
    final eye = Offset(size.width / 2, size.height * 0.4);
    final center = Offset(size.width / 2, size.height / 2 - _thumbLift);
    final transform = Matrix4.translationValues(eye.dx, eye.dy, 0)
      ..multiply(Matrix4.identity()..setEntry(3, 2, -1 / _perspective))
      ..multiply(
        Matrix4.translationValues(
          center.dx - eye.dx + sin(angle) * radius,
          center.dy - eye.dy,
          (cos(angle) - 1) * radius,
        ),
      )
      ..multiply(Matrix4.rotationY(angle))
      ..multiply(Matrix4.diagonal3Values(scale, scale, 1));
    final rect = Rect.fromCenter(
      center: Offset.zero,
      width: _thumbSize.width,
      height: _thumbSize.height,
    );
    final thumb = RRect.fromRectAndRadius(rect, _thumbRadius);
    final image = prints[frame];
    canvas.save();
    canvas.transform(transform.storage);

    canvas.save();
    canvas.translate(0, rect.bottom * 2 + _reflectionGap);
    canvas.scale(1, -1);
    canvas.saveLayer(rect, Paint()..color = Color.fromRGBO(0, 0, 0, opacity));
    _paintPicture(canvas, thumb, image, brightness);
    canvas.drawRect(
      rect,
      Paint()
        ..blendMode = BlendMode.dstIn
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Colors.transparent, Color(0x2EFFFFFF)],
          stops: [0.55, 1],
        ).createShader(rect),
    );
    canvas.restore();
    canvas.restore();

    canvas.saveLayer(
      rect.inflate(2),
      Paint()..color = Color.fromRGBO(0, 0, 0, opacity),
    );
    _paintPicture(canvas, thumb, image, brightness);
    if (frame == current) {
      canvas.drawRRect(
        thumb.inflate(1),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = Colors.white,
      );
    } else {
      canvas.drawRRect(
        thumb.deflate(0.25),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.5
          ..color = const Color(0x26FFFFFF),
      );
    }
    canvas.restore();
    canvas.restore();
  }

  void _paintPicture(
    Canvas canvas,
    RRect thumb,
    ui.Image? image,
    double brightness,
  ) {
    if (image == null) {
      canvas.drawRRect(thumb, Paint()..color = const Color(0xFF1A1A1A));
      return;
    }
    final rect = thumb.outerRect;
    final imageSize = Size(image.width.toDouble(), image.height.toDouble());
    final fitted = applyBoxFit(BoxFit.cover, imageSize, rect.size);
    final source = Alignment.center.inscribe(
      fitted.source,
      Offset.zero & imageSize,
    );
    canvas.save();
    canvas.clipRRect(thumb);
    canvas.drawImageRect(
      image,
      source,
      rect,
      Paint()
        ..filterQuality = FilterQuality.medium
        ..colorFilter = ColorFilter.matrix([
          brightness,
          0,
          0,
          0,
          0,
          0,
          brightness,
          0,
          0,
          0,
          0,
          0,
          brightness,
          0,
          0,
          0,
          0,
          0,
          1,
          0,
        ]),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_ReelPainter oldDelegate) => true;
}
