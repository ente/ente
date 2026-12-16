import "dart:async";
import "dart:math";

import "package:flutter/foundation.dart";
import "package:flutter/gestures.dart";
import "package:flutter/services.dart";
import "package:logging/logging.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/wake_lock_service.dart";
import "package:photos/ui/rewind/reel/rewind_video_export.dart";
import "package:photos/ui/rewind/reel/rewind_video_job.dart";
import "package:photos/ui/rewind/shell/rewind_chrome.dart";
import "package:photos/ui/rewind/shell/rewind_music.dart";
import "package:photos/ui/rewind/shell/rewind_page.dart";
import "package:photos/ui/rewind/shell/rewind_page_scope.dart";
import "package:photos/ui/rewind/shell/rewind_page_stack.dart";
import "package:photos/ui/rewind/shell/rewind_share.dart";
import "package:photos/ui/rewind/theme/rewind_colors.dart";
import "package:photos/ui/rewind/theme/rewind_motion.dart";
import "package:photos/utils/dialog_util.dart";
import "package:photos/utils/share_util.dart";

class RewindViewer extends StatefulWidget {
  const RewindViewer({
    required this.pages,
    this.initialPage,
    this.initialStop = 0,
    this.onSettled,
    this.loadVideoMedia,
    super.key,
  });

  final List<RewindPage> pages;
  final String? initialPage;
  final int initialStop;
  final void Function(RewindPage page, int stop)? onSettled;
  final Future<bool> Function(List<RewindPage> pages)? loadVideoMedia;

  Route<void> route() => PageRouteBuilder<void>(
    transitionDuration: const Duration(milliseconds: 260),
    reverseTransitionDuration: const Duration(milliseconds: 220),
    pageBuilder: (_, _, _) => this,
    transitionsBuilder: (_, animation, _, child) => FadeTransition(
      opacity: CurvedAnimation(
        parent: animation,
        curve: Curves.easeOut,
        reverseCurve: Curves.easeIn,
      ),
      child: child,
    ),
  );

  @override
  State<RewindViewer> createState() => _RewindViewerState();
}

class _RewindViewerState extends State<RewindViewer>
    with WidgetsBindingObserver
    implements RewindNavigator {
  static final _logger = Logger("RewindViewer");
  static const _tapZoneTop = 70 / 844;
  static const _tapZoneBottom = 770 / 844;
  static const _turnPause = Duration(milliseconds: 400);
  static var _openViewers = 0;

  late final _starts = RewindPageStack.startsOf(widget.pages);
  late final _steps = _starts.last + widget.pages.last.stops;
  late final int _initialStep;
  final _music = RewindMusic();
  final _shareCards = <String, RewindShareCard>{};
  final _shareButton = GlobalKey();
  final _videoButton = GlobalKey();
  ScrollController? _controller;
  double? _height;
  var _settledStep = -1;
  int? _resizeStep;
  int? _targetStep;
  final _sinceTurn = Stopwatch();
  var _lastTurn = 0;
  final _videoSaved = ValueNotifier(false);
  final _savedVideoAudio = <RewindVideoAudio>{};
  var _busy = false;
  var _inFront = true;
  RewindVideoJob? _videoJob;

  @override
  void initState() {
    super.initState();
    final index = widget.pages.indexWhere(
      (page) => page.key == widget.initialPage,
    );
    _initialStep = index < 0
        ? 0
        : _starts[index] +
              widget.initialStop.clamp(0, widget.pages[index].stops - 1);
    _settle(_initialStep);
    WidgetsBinding.instance.addObserver(this);
    _music.addListener(_updateVideoSaved);
    unawaited(_music.start());
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => unawaited(_pregenerateVideo()),
    );
    if (_openViewers++ == 0) {
      wakeLockService.updateWakeLock(
        enable: true,
        wakeLockFor: WakeLockFor.rewindViewer,
      );
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _inFront =
        TickerMode.valuesOf(context).enabled &&
        ModalRoute.of(context)?.isCurrent != false;
    _videoJob?.inFront = _inFront;
  }

  @override
  void dispose() {
    final ended = _videoJob?.abort();
    if (--_openViewers == 0) {
      wakeLockService.updateWakeLock(
        enable: false,
        wakeLockFor: WakeLockFor.rewindViewer,
      );
    }
    WidgetsBinding.instance.removeObserver(this);
    _music.dispose();
    _videoSaved.dispose();
    _controller?.dispose();
    final pages = widget.pages;
    if (ended == null) {
      _release(pages);
    } else {
      unawaited(ended.whenComplete(() => _release(pages)));
    }
    super.dispose();
  }

  static void _release(List<RewindPage> pages) {
    for (final page in pages) {
      page.release();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _music.appActive = state == AppLifecycleState.resumed;
  }

  Future<void> _pregenerateVideo() async {
    final audio = _exportAudio;
    _videoJob = await pregenerateRewindVideo(
      context,
      pages: widget.pages,
      audio: audio,
      loadMedia: widget.loadVideoMedia,
      track: _music.track,
      wanted: () => mounted && _inFront && !_busy && _exportAudio == audio,
    );
  }

  RewindVideoAudio get _exportAudio =>
      _music.muted ? RewindVideoAudio.silent : RewindVideoAudio.music;

  void _updateVideoSaved() {
    _videoSaved.value = _savedVideoAudio.contains(_exportAudio);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: _MinimumTouchSlop(child: LayoutBuilder(builder: _buildPager)),
    );
  }

  Widget _buildPager(BuildContext context, BoxConstraints constraints) {
    final height = constraints.maxHeight;
    if (height == 0) return const SizedBox.shrink();
    final controller = _controllerFor(height);
    return Stack(
      children: [
        GestureDetector(
          onTapUp: (details) => _onTapUp(details, constraints.biggest),
          child: NotificationListener<ScrollEndNotification>(
            onNotification: (_) {
              if (_resizeStep == null) {
                _settle((controller.offset / height).round());
              }
              return false;
            },
            child: SingleChildScrollView(
              controller: controller,
              physics: const PageScrollPhysics(parent: ClampingScrollPhysics()),
              child: SizedBox(
                height: height * _steps,
                child: AnimatedBuilder(
                  animation: controller,
                  builder: (context, _) {
                    final offset = _offset(controller, height);
                    return Stack(
                      children: [
                        Positioned(
                          top: offset,
                          left: 0,
                          right: 0,
                          height: height,
                          child: RewindPageStack(
                            pages: widget.pages,
                            starts: _starts,
                            scroll: _resizeStep?.toDouble() ?? offset / height,
                            navigator: this,
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        ),
        AnimatedBuilder(
          animation: controller,
          builder: (context, _) => _buildChrome(
            context,
            _pageIndexAt((_offset(controller, height) / height).round()),
            constraints.biggest,
          ),
        ),
      ],
    );
  }

  double _offset(ScrollController controller, double height) =>
      (controller.hasClients ? controller.offset : _settledStep * height).clamp(
        0.0,
        (_steps - 1) * height,
      );

  int _pageIndexAt(int step) =>
      _starts.lastIndexWhere((start) => start <= step);

  Widget _buildChrome(BuildContext context, int index, Size size) {
    final page = widget.pages[index];
    final card = _shareCards[page.key];
    final layout = RewindChromeLayout(size, MediaQuery.paddingOf(context));
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: page.chrome.onLightPage
          ? SystemUiOverlayStyle.dark
          : SystemUiOverlayStyle.light,
      child: RewindChromeOverlay(
        layout: layout,
        chrome: page.chrome,
        page: index,
        pageCount: widget.pages.length,
        music: _music,
        shareKey: _shareButton,
        videoKey: _videoButton,
        onClose: () => Navigator.of(context).maybePop(),
        onNext: next,
        onShare: _shareAction(context, page, card, layout),
        onShareVideo: index < widget.pages.length - 1 || page.hasOwnVideoButton
            ? null
            : () => shareVideo(shareButtonRect(context, _videoButton)),
      ),
    );
  }

  VoidCallback? _shareAction(
    BuildContext context,
    RewindPage page,
    RewindShareCard? card,
    RewindChromeLayout layout,
  ) {
    if (card == null) return null;
    if (page.clipHold == null || MediaQuery.disableAnimationsOf(context)) {
      return () => _share(page, card, layout);
    }
    return () =>
        unawaited(_shareClip(page, shareButtonRect(context, _shareButton)));
  }

  ScrollController _controllerFor(double height) {
    final controller = _controller;
    final previousHeight = _height;
    _height = height;
    if (controller == null ||
        previousHeight == null ||
        !controller.hasClients) {
      controller?.dispose();
      return _controller = _PagerController(
        initialScrollOffset: _settledStep * height,
      );
    }
    if (height != previousHeight && controller.hasClients) {
      final step = (controller.offset / previousHeight).round();
      _resizeStep = step;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (controller.hasClients) controller.jumpTo(step * height);
        _resizeStep = null;
        _settle(step);
      });
    }
    return controller;
  }

  void _settle(int step) {
    if (step == _settledStep) return;
    _settledStep = step;
    final index = _pageIndexAt(step);
    for (final (ahead, page) in widget.pages.skip(index).indexed) {
      if (ahead <= page.warmAhead) page.warmUp();
    }
    widget.onSettled?.call(widget.pages[index], step - _starts[index]);
  }

  void _onTapUp(TapUpDetails details, Size size) {
    final y = details.localPosition.dy / size.height;
    if (y < _tapZoneTop || y > _tapZoneBottom) return;
    details.localPosition.dx < size.width / 3 ? previous() : next();
  }

  int get _currentStep {
    final controller = _controller;
    final height = _height;
    if (controller == null || height == null || !controller.hasClients) {
      return _initialStep;
    }
    return _targetStep ?? (controller.offset / height).round();
  }

  @override
  void next() {
    final step = _currentStep;
    if (step < _steps - 1) _animateTo(step + 1);
  }

  @override
  void previous() {
    final step = _currentStep;
    if (step > 0) _animateTo(step - 1);
  }

  void _animateTo(int step) {
    final controller = _controller;
    final height = _height;
    if (controller == null || height == null || !controller.hasClients) return;
    final turn = (step - _currentStep).sign;
    if (turn == _lastTurn &&
        _sinceTurn.isRunning &&
        _sinceTurn.elapsed < _turnPause) {
      return;
    }
    _lastTurn = turn;
    _sinceTurn
      ..reset()
      ..start();
    if (MediaQuery.disableAnimationsOf(context)) {
      controller.jumpTo(step * height);
      return;
    }
    final passing = _targetStep;
    if (passing != null && step > passing) _settle(passing);
    _targetStep = step;
    unawaited(
      controller
          .animateTo(
            step * height,
            duration: RewindMotion.waveDuration,
            curve: RewindMotion.wave,
          )
          .whenComplete(() {
            if (_targetStep == step) _targetStep = null;
          }),
    );
  }

  @override
  void attachShareCard(RewindPage page, RewindShareCard card) {
    _shareCards[page.key] = card;
    _refreshChrome();
  }

  @override
  void detachShareCard(RewindPage page, RewindShareCard card) {
    if (_shareCards[page.key] != card) return;
    _shareCards.remove(page.key);
    _refreshChrome();
  }

  @override
  void shareVideo(Rect? origin) => unawaited(_shareVideo(origin));

  Future<void> _shareVideo(Rect? origin) async {
    if (_busy) return;
    _busy = true;
    try {
      await shareRewindVideo(
        context,
        pages: widget.pages,
        audio: _exportAudio,
        loadMedia: widget.loadVideoMedia,
        track: _music.track,
        job: _videoJob,
        origin: origin,
      );
    } catch (error, stackTrace) {
      _logger.warning("Failed to share the Rewind video", error, stackTrace);
    } finally {
      _busy = false;
    }
  }

  @override
  ValueListenable<bool> get videoSaved => _videoSaved;

  @override
  void saveVideo() => unawaited(_saveVideo());

  Future<void> _saveVideo() async {
    if (_busy || _videoSaved.value) return;
    _busy = true;
    try {
      final saved = await saveRewindVideo(
        context,
        pages: widget.pages,
        audio: _exportAudio,
        loadMedia: widget.loadVideoMedia,
        track: _music.track,
        job: _videoJob,
      );
      if (saved != null && mounted) {
        _savedVideoAudio.add(saved);
        _updateVideoSaved();
      }
    } catch (error, stackTrace) {
      _logger.warning("Failed to save the Rewind video", error, stackTrace);
      if (mounted) {
        await showGenericErrorBottomSheet(context: context, error: error);
      }
    } finally {
      _busy = false;
    }
  }

  Future<void> _shareClip(RewindPage page, Rect? origin) async {
    if (_busy) return;
    _busy = true;
    try {
      await shareRewindClip(
        context,
        page: page,
        audio: _exportAudio,
        loadMedia: widget.loadVideoMedia,
        track: _music.track,
        origin: origin,
      );
    } catch (error, stackTrace) {
      _logger.warning(
        "Failed to share the ${page.key} clip",
        error,
        stackTrace,
      );
    } finally {
      _busy = false;
    }
  }

  void _refreshChrome() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() {});
    });
  }

  Future<void> _share(
    RewindPage page,
    RewindShareCard card,
    RewindChromeLayout layout,
  ) async {
    if (_busy) return;
    _busy = true;
    try {
      await shareRewindCard(
        card,
        pixelRatio: MediaQuery.devicePixelRatioOf(context),
        wordmark: layout.wordmark,
        wordmarkColor: page.chrome.wordmark ?? RewindColors.white,
        origin: shareButtonRect(context, _shareButton),
      );
    } catch (error, stackTrace) {
      _logger.warning("Failed to share ${page.key}", error, stackTrace);
    } finally {
      _busy = false;
    }
  }
}

class _MinimumTouchSlop extends StatelessWidget {
  const _MinimumTouchSlop({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    return MediaQuery(
      data: media.copyWith(
        gestureSettings: DeviceGestureSettings(
          touchSlop: max(kTouchSlop, media.gestureSettings.touchSlop ?? 0),
        ),
      ),
      child: child,
    );
  }
}

class _PagerController extends ScrollController {
  _PagerController({super.initialScrollOffset});

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _PagerPosition(
    physics: physics,
    context: context,
    initialPixels: initialScrollOffset,
    keepScrollOffset: keepScrollOffset,
    oldPosition: oldPosition,
    debugLabel: debugLabel,
  );
}

class _PagerPosition extends ScrollPositionWithSingleContext {
  _PagerPosition({
    required super.physics,
    required super.context,
    super.initialPixels,
    super.keepScrollOffset,
    super.oldPosition,
    super.debugLabel,
  });

  @override
  bool get shouldIgnorePointer => false;

  @override
  ScrollHoldController hold(VoidCallback holdCancelCallback) {
    if (activity?.isScrolling ?? false) return _KeepTurning(holdCancelCallback);
    return super.hold(holdCancelCallback);
  }
}

class _KeepTurning implements ScrollHoldController {
  const _KeepTurning(this.onCancel);

  final VoidCallback onCancel;

  @override
  void cancel() => onCancel();
}
