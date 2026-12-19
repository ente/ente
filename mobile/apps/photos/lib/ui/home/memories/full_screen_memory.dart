import "dart:async";
import "dart:io";
import "dart:math";
import "dart:ui";

import "package:connectivity_plus/connectivity_plus.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_components/theme/icon_sizes.dart";
import "package:ente_components/theme/spacing.dart";
import "package:ente_components/theme/text_styles.dart" as component;
import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/foundation.dart" show ValueListenable;
import "package:flutter/services.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/core/cache/thumbnail_in_memory_cache.dart";
import "package:photos/core/configuration.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/events/details_sheet_event.dart";
import "package:photos/events/file_caption_updated_event.dart";
import "package:photos/events/pause_video_event.dart";
import "package:photos/events/reset_zoom_of_photo_view_event.dart";
import "package:photos/events/resume_video_event.dart";
import "package:photos/events/retry_failed_image_load_event.dart";
import "package:photos/models/file/extensions/file_props.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/file/file_type.dart";
import "package:photos/models/memories/memory.dart";
import "package:photos/models/selected_files.dart";
import "package:photos/module/download/file.dart";
import "package:photos/module/download/thumbnail.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/memories/memory_faces.dart";
import "package:photos/services/memories/memory_video_opening.dart";
import "package:photos/services/memories/smart_memories_service.dart";
import "package:photos/services/memory_share_service.dart";
import "package:photos/src/rust/api/memories_api.dart"
    show MemoryPhotoFraming, planMemoryPhotoFraming;
import "package:photos/src/rust/api/ml_db_api.dart" show ImageFaceBoxes;
import "package:photos/ui/actions/file/file_actions.dart";
import "package:photos/ui/collections/collection_action_sheet.dart";
import "package:photos/ui/home/memories/custom_listener.dart";
import "package:photos/ui/home/memories/memory_music_session.dart";
import "package:photos/ui/home/memories/memory_progress_indicator.dart";
import "package:photos/ui/home/memories/memory_share_sheet.dart";
import "package:photos/ui/home/memories/memory_video_export_sheet.dart";
import "package:photos/ui/home/memories/memory_video_prefetcher.dart";
import "package:photos/ui/home/memories/memory_viewer_cards.dart";
import "package:photos/ui/home/memories/memory_viewer_constants.dart";
import "package:photos/ui/home/memories/specials/special_memory_chrome.dart";
import "package:photos/ui/social/widgets/file_social_overlay.dart";
import "package:photos/ui/viewer/file/file_viewer_image_page_readiness.dart";
import "package:photos/ui/viewer/file/file_widget.dart";
import "package:photos/ui/viewer/file/thumbnail_widget.dart";
import "package:photos/ui/viewer/file_details/favorite_widget.dart";
import "package:photos/ui/viewer/gallery/jump_to_date_gallery.dart";
import "package:photos/utils/dialog_util.dart";
import "package:photos/utils/share_util.dart";
import "package:share_plus/share_plus.dart";

const _memoryCaptionHorizontalInset = 16.0;
const _memoryCaptionActionBarGap = 4.0;
const _memoryCaptionLineHeight = 16.0;
const _memoryCaptionScrimTopPadding = 12.0;
const _memoryMinTopInset = 40.0;
const _memoryTitleGap = 12.0;
const _memoryTitleHeight = 52.0;

//TODO: Use better naming convention. "Memory" should be a whole memory and
//parts of the memory should be called "items".
int? _clampedMemoryIndex(int index, int length) {
  if (length == 0) return null;
  return min(max(index, 0), length - 1);
}

bool _isValidMemoryIndex(int index, int length) {
  return index >= 0 && index < length;
}

// Deleting a memory changes the shared list and rebuilds the screen. Page
// changes use a ValueNotifier so widgets outside the PageView also rebuild.
class FullScreenMemoryDataUpdater extends StatefulWidget {
  final List<Memory> memories;
  final int initialIndex;
  final Widget child;
  const FullScreenMemoryDataUpdater({
    required this.memories,
    required this.initialIndex,
    required this.child,
    super.key,
  });

  @override
  State<FullScreenMemoryDataUpdater> createState() =>
      _FullScreenMemoryDataUpdaterState();
}

class _FullScreenMemoryDataUpdaterState
    extends State<FullScreenMemoryDataUpdater> {
  late ValueNotifier<int> indexNotifier;
  StreamSubscription<List<ConnectivityResult>>? _connectivitySubscription;
  final _ownedThumbnailRefs = <int, ({EnteFile file, Object token})>{};
  final _pendingThumbnailRefIDs = <int>{};
  final _videoPrefetcher = MemoryVideoPrefetcher();
  // Seeded from checkConnectivity() before the listener attaches, so a real
  // offline→online recovery (fire retry) is distinguishable from a WiFi↔
  // cellular handoff where the old requests are still healthy.
  bool _wasConnected = false;

  @override
  void initState() {
    super.initState();
    final initialIndex = _clampedMemoryIndex(
      widget.initialIndex,
      widget.memories.length,
    );
    indexNotifier = ValueNotifier(initialIndex ?? 0);
    if (initialIndex == null) return;
    memoriesCacheService.markMemoryAsSeen(
      widget.memories[initialIndex],
      widget.memories.length == initialIndex + 1,
    );
    _warmThumbnailWindow(initialIndex);
    _warmVideoWindow(initialIndex + 1);
    unawaited(_setupConnectivityListener());
  }

  @override
  void didUpdateWidget(covariant FullScreenMemoryDataUpdater oldWidget) {
    super.didUpdateWidget(oldWidget);
    final index = _clampedMemoryIndex(
      indexNotifier.value,
      widget.memories.length,
    );
    final safeIndex = index ?? 0;
    if (indexNotifier.value != safeIndex) {
      indexNotifier.value = safeIndex;
    }
  }

  Future<void> _setupConnectivityListener() async {
    try {
      final initialResults = await Connectivity().checkConnectivity();
      _wasConnected = initialResults.any(
        (result) => result != ConnectivityResult.none,
      );
    } catch (_) {
      // Prefer a spurious retry over a missed one if the check fails.
      _wasConnected = false;
    }
    if (!mounted) return;
    _connectivitySubscription = Connectivity().onConnectivityChanged.listen((
      results,
    ) {
      final hasConnection = results.any(
        (result) => result != ConnectivityResult.none,
      );
      if (!hasConnection) {
        _wasConnected = false;
        return;
      }
      if (!_wasConnected) {
        _wasConnected = true;
        final currentIndex = indexNotifier.value;
        _releaseOwnedThumbnailRefs();
        Bus.instance.fire(RetryFailedImageLoadEvent());
        // Re-kick on a microtask so the event handler runs first and clears
        // the stale map entries; a synchronous call would re-bump the
        // refcounts before the cancellation.
        scheduleMicrotask(() {
          if (!mounted) return;
          _warmThumbnailWindow(currentIndex);
          _warmVideoWindow(currentIndex + 1);
        });
      }
    });
  }

  // Wide rolling window; thumbnails are tiny and gate the auto-advance timer.
  static const _thumbnailLookaheadCap = 20;

  // Narrow; originals are MBs each, this bounds concurrent bandwidth.
  static const _fileLookaheadCap = 3;

  void _warmThumbnailWindow(int fromIndex) {
    final start = fromIndex.clamp(0, widget.memories.length).toInt();
    final end = (start + _thumbnailLookaheadCap).clamp(
      0,
      widget.memories.length,
    );
    for (var i = start; i < end; i++) {
      _preloadThumbnailOwned(widget.memories[i].file);
    }
  }

  void _warmVideoWindow(int fromIndex) {
    final start = fromIndex.clamp(0, widget.memories.length).toInt();
    final end = (start + kMemoryVideoLookaheadCap)
        .clamp(0, widget.memories.length)
        .toInt();
    _videoPrefetcher.prefetchFiles(
      widget.memories.sublist(start, end).map((memory) => memory.file),
      replacePending: true,
    );
  }

  void _preloadThumbnailOwned(EnteFile file) {
    if (!file.isRemoteOnlyFile) {
      preloadThumbnail(file);
      return;
    }
    final uploadedFileID = file.uploadedFileID;
    if (uploadedFileID == null) {
      preloadThumbnail(file);
      return;
    }
    if (_ownedThumbnailRefs.containsKey(uploadedFileID) ||
        _pendingThumbnailRefIDs.contains(uploadedFileID) ||
        ThumbnailInMemoryLruCache.get(file) != null) {
      return;
    }
    _pendingThumbnailRefIDs.add(uploadedFileID);
    unawaited(_preloadRemoteThumbnailOwned(file, uploadedFileID));
  }

  Future<void> _preloadRemoteThumbnailOwned(
    EnteFile file,
    int uploadedFileID,
  ) async {
    try {
      final request = await preloadThumbnailWithPendingRequestRef(file);
      if (!request.acquiredPendingRequestRef) {
        return;
      }
      if (!mounted) {
        removePendingGetThumbnailRequestIfAny(file);
        return;
      }
      final token = Object();
      _ownedThumbnailRefs[uploadedFileID] = (file: file, token: token);
      unawaited(
        request.pendingRequest.whenComplete(() {
          final ref = _ownedThumbnailRefs[uploadedFileID];
          if (ref?.token == token) {
            _ownedThumbnailRefs.remove(uploadedFileID);
          }
        }),
      );
    } catch (_) {
      // Best-effort warmup; visible widgets perform their own load/error path.
    } finally {
      _pendingThumbnailRefIDs.remove(uploadedFileID);
    }
  }

  void _releaseOwnedThumbnailRefs() {
    for (final ref in _ownedThumbnailRefs.values) {
      removePendingGetThumbnailRequestIfAny(ref.file);
    }
    _ownedThumbnailRefs.clear();
  }

  @override
  void dispose() {
    _connectivitySubscription?.cancel();
    _releaseOwnedThumbnailRefs();
    _videoPrefetcher.dispose();
    indexNotifier.dispose();
    super.dispose();
  }

  void removeCurrentMemory() {
    final removeIndex = _clampedMemoryIndex(
      indexNotifier.value,
      widget.memories.length,
    );
    if (removeIndex == null) return;
    widget.memories.removeAt(removeIndex);
    if (!mounted) return;
    setState(() {
      indexNotifier.value =
          _clampedMemoryIndex(removeIndex, widget.memories.length) ?? 0;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (widget.memories.isEmpty) {
      return const SizedBox.shrink();
    }
    return FullScreenMemoryData(
      memories: widget.memories,
      indexNotifier: indexNotifier,
      removeCurrentMemory: removeCurrentMemory,
      preloadThumbnail: _preloadThumbnailOwned,
      preloadVideos: _warmVideoWindow,
      child: widget.child,
    );
  }
}

class FullScreenMemoryData extends InheritedWidget {
  final List<Memory> memories;
  final ValueNotifier<int> indexNotifier;
  final VoidCallback removeCurrentMemory;
  final void Function(EnteFile file) preloadThumbnail;
  final void Function(int fromIndex) preloadVideos;

  const FullScreenMemoryData({
    required this.memories,
    required this.indexNotifier,
    required this.removeCurrentMemory,
    required this.preloadThumbnail,
    required this.preloadVideos,
    required super.child,
    super.key,
  });

  static FullScreenMemoryData? of(BuildContext context) {
    return context.dependOnInheritedWidgetOfExactType<FullScreenMemoryData>();
  }

  @override
  bool updateShouldNotify(FullScreenMemoryData oldWidget) {
    // Lengths cannot detect changes because both widgets share the memory list.
    return true;
  }
}

class FullScreenMemory extends StatefulWidget {
  final String title;
  final int initialIndex;
  final String memoryID;
  final String? personID;
  final bool isActive;
  final VoidCallback? onNextMemory;
  final VoidCallback? onPreviousMemory;
  final ValueChanged<bool>? onMediaInteractionLockChanged;

  const FullScreenMemory(
    this.title,
    this.initialIndex, {
    required this.memoryID,
    this.personID,
    required this.isActive,
    this.onNextMemory,
    this.onPreviousMemory,
    this.onMediaInteractionLockChanged,
    super.key,
  });

  @override
  State<FullScreenMemory> createState() => _FullScreenMemoryState();
}

enum _Intro { waiting, visible, hidden }

class _FullScreenMemoryState extends State<FullScreenMemory> {
  AnimationController? _progressAnimationController;
  AnimationController? _zoomAnimationController;
  // Differentiates the photo crossfade tempo: snappy for manual taps,
  // slower/cinematic for auto-advance. Set at the call site before the
  // index bump so AnimatedSwitcher reads the right duration on rebuild.
  bool _autoAdvanceTransition = false;
  // One-shot "curtain rises" fade on the first photo of a memory.
  // AnimatedSwitcher doesn't animate its initial child, so we wrap it
  // in an AnimatedOpacity that ramps 0→1 after the first frame.
  double _firstPhotoOpacity = 0;
  bool _firstPhotoShown = false;
  static const _manualCrossfadeDuration = Duration(milliseconds: 200);
  // Tokenises a pending zoom-start so a newer onFinalFileLoad cleanly
  // invalidates the prior delayed forward.
  Object? _kenBurnsStartToken;
  final _visitKeys = Map<EnteFile, Key>.identity();
  EnteFile? _framedFile;
  ImageFaceBoxes? _framedFaces;
  bool _framedInReverse = false;
  bool _isRouteCurrent = true;
  bool _isViewerPaused = false;
  bool _isViewerActionPaused = false;
  bool _isPlaybackPaused = false;
  final _viewerPreview = flagService.internalUser;
  final _intro = ValueNotifier(_Intro.hidden);
  Timer? _introTimer;
  bool _tapDismissedIntro = false;
  double? _endPhotoProgress;
  int _endCardPointers = 0;
  bool _endCardMultitouch = false;
  bool get _showEndCard => _endPhotoProgress != null;
  bool get _isAnimationPaused =>
      !widget.isActive ||
      !_isRouteCurrent ||
      _isViewerPaused ||
      _isViewerActionPaused ||
      _isPlaybackPaused;
  bool get _isMediaPlaybackActive =>
      widget.isActive &&
      _isRouteCurrent &&
      !_isViewerActionPaused &&
      !_showEndCard;
  bool _isMediaInteractionLocked = false;
  final _socialControlsVisible = ValueNotifier<bool>(false);
  FullScreenMemoryData? _memoryData;
  ValueNotifier<int>? _itemIndexNotifier;

  final hasPointerOnScreenNotifier = ValueNotifier<bool>(false);
  bool hasFinalFileLoaded = false;
  bool isAtFirstOrLastFile = false;

  late final StreamSubscription<DetailsSheetEvent>
  _detailSheetEventSubscription;
  late final StreamSubscription<FileCaptionUpdatedEvent>
  _captionUpdatedSubscription;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _firstPhotoOpacity = 1);
    });
    hasPointerOnScreenNotifier.addListener(_hasPointerListener);

    _detailSheetEventSubscription = Bus.instance.on<DetailsSheetEvent>().listen(
      (event) {
        if (!mounted || !widget.isActive || _showEndCard) return;
        final inheritedData = FullScreenMemoryData.of(context);
        if (inheritedData == null) return;
        final index = inheritedData.indexNotifier.value;
        if (!_isValidMemoryIndex(index, inheritedData.memories.length)) {
          return;
        }
        final currentFile = inheritedData.memories[index].file;

        if (event.isSameFile(
          uploadedFileID: currentFile.uploadedFileID,
          localID: currentFile.localID,
        )) {
          event.opened ? _pauseViewer() : _resumeViewer();
        }
      },
    );
    _captionUpdatedSubscription = Bus.instance
        .on<FileCaptionUpdatedEvent>()
        .listen((event) {
          if (!mounted) return;
          final inheritedData = FullScreenMemoryData.of(context);
          if (inheritedData == null) return;
          final index = inheritedData.indexNotifier.value;
          if (!_isValidMemoryIndex(index, inheritedData.memories.length)) {
            return;
          }
          if (inheritedData.memories[index].file.generatedID ==
              event.fileGeneratedID) {
            setState(() {});
          }
        });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final isRouteCurrent = ModalRoute.isCurrentOf(context) ?? true;
    if (_isRouteCurrent != isRouteCurrent) {
      _isRouteCurrent = isRouteCurrent;
      _syncAnimationState();
    }
    final memoryData = FullScreenMemoryData.of(context);
    _memoryData = memoryData;
    final nextNotifier = memoryData?.indexNotifier;
    if (identical(nextNotifier, _itemIndexNotifier)) {
      _activateCurrentItemMusic();
      return;
    }
    _itemIndexNotifier?.removeListener(_activateCurrentItemMusic);
    _itemIndexNotifier = nextNotifier;
    if (nextNotifier?.value == 0) _startIntro();
    _itemIndexNotifier?.addListener(_activateCurrentItemMusic);
    _activateCurrentItemMusic();
  }

  @override
  void didUpdateWidget(covariant FullScreenMemory oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isActive == widget.isActive) return;
    if (!widget.isActive) {
      _introTimer?.cancel();
    } else if (!_showEndCard &&
        _itemIndexNotifier?.value == 0 &&
        !hasPointerOnScreenNotifier.value) {
      _startIntro();
    }
    _syncAnimationState();
    if (widget.isActive) _activateCurrentItemMusic();
  }

  @override
  void dispose() {
    _itemIndexNotifier?.removeListener(_activateCurrentItemMusic);
    hasPointerOnScreenNotifier.removeListener(_hasPointerListener);
    _detailSheetEventSubscription.cancel();
    _captionUpdatedSubscription.cancel();
    _socialControlsVisible.dispose();
    _introTimer?.cancel();
    _intro.dispose();
    super.dispose();
  }

  void _activateCurrentItemMusic() {
    if (!mounted || !widget.isActive) return;
    final inheritedData = _memoryData;
    if (inheritedData == null) return;
    final index = _clampedMemoryIndex(
      inheritedData.indexNotifier.value,
      inheritedData.memories.length,
    );
    if (index == null) return;
    final file = inheritedData.memories[index].file;
    MemoryAudioScope.maybeOf(context, listen: false)?.activateMusic(
      widget.memoryID,
      currentItemIsVideo: !_showEndCard && file.fileType == FileType.video,
      viewerActionPaused: _isViewerActionPaused || !_isRouteCurrent,
    );
  }

  bool get _hasPhotoIntro =>
      _viewerPreview &&
      _memoryData?.memories.firstOrNull?.file.fileType != FileType.video;

  void _startIntro() {
    if (!_viewerPreview) return;
    _introTimer?.cancel();
    if (_hasPhotoIntro && !hasFinalFileLoaded) {
      _intro.value = _Intro.waiting;
      return;
    }
    _intro.value = _Intro.visible;
    if (widget.isActive) {
      _introTimer = Timer(memoryOpeningHold, _dismissIntro);
    }
  }

  void _dismissIntro() {
    _introTimer?.cancel();
    _intro.value = _Intro.hidden;
  }

  void _hasPointerListener() {
    if (hasPointerOnScreenNotifier.value) {
      _tapDismissedIntro = _intro.value == _Intro.visible;
      if (_intro.value != _Intro.hidden) _dismissIntro();
      _toggleAnimation(pause: true);
    } else {
      _toggleAnimation(pause: false);
      final inheritedData = FullScreenMemoryData.of(context);
      if (inheritedData == null) return;
      final index = inheritedData.indexNotifier.value;
      if (!_isValidMemoryIndex(index, inheritedData.memories.length)) return;
      final currentFile = inheritedData.memories[index].file;
      Bus.instance.fire(
        ResetZoomOfPhotoView(
          localID: currentFile.localID,
          uploadedFileID: currentFile.uploadedFileID,
        ),
      );
    }
  }

  void _toggleAnimation({required bool pause}) {
    if (!mounted) return;
    _isViewerPaused = pause;
    _syncAnimationState();
  }

  void _togglePlaybackAnimation({required bool pause}) {
    if (!mounted) return;
    _isPlaybackPaused = pause;
    _syncAnimationState();
  }

  void _syncAnimationState() {
    if (_isAnimationPaused) {
      _progressAnimationController?.stop();
      _zoomAnimationController?.stop();
    } else if (_showEndCard || hasFinalFileLoaded || isAtFirstOrLastFile) {
      _progressAnimationController?.forward();
      if (!_showEndCard && _kenBurnsStartToken == null) {
        _zoomAnimationController?.forward();
      }
    }
  }

  void _resetAnimation({bool keepPhotoPose = false}) {
    if (!mounted) return;
    _progressAnimationController
      ?..stop()
      ..reset();
    _zoomAnimationController?.stop();
    if (!keepPhotoPose) _zoomAnimationController?.reset();
  }

  void _setProgressAnimationController(AnimationController controller) {
    _progressAnimationController = controller;
  }

  void _clearProgressAnimationController(AnimationController controller) {
    if (_progressAnimationController == controller) {
      _progressAnimationController = null;
    }
  }

  void _setZoomAnimationController(AnimationController controller) {
    // Freeze the outgoing photo's Ken Burns during auto-advance crossfades.
    if (_autoAdvanceTransition) {
      _zoomAnimationController?.stop();
    }
    _zoomAnimationController = controller;
  }

  void _clearZoomAnimationController(AnimationController controller) {
    if (_zoomAnimationController == controller) {
      _zoomAnimationController = null;
      _kenBurnsStartToken = null;
    }
  }

  void onFinalFileLoad(int duration) {
    if (!mounted) return;
    _isPlaybackPaused = false;
    hasFinalFileLoaded = true;
    isAtFirstOrLastFile = false;
    if (_intro.value == _Intro.waiting) _startIntro();
    final memoryDuration = Duration(seconds: duration);
    _progressAnimationController
      ?..stop()
      ..reset()
      ..duration = memoryDuration;
    if (!_isAnimationPaused) {
      _progressAnimationController?.forward();
    }
    _zoomAnimationController
      ?..stop()
      ..reset();
    if (_autoAdvanceTransition) {
      // Hold Ken Burns still during the incoming fade so its motion
      // doesn't compete with the outgoing photo's motion mid-overlap.
      final token = Object();
      _kenBurnsStartToken = token;
      final controller = _zoomAnimationController;
      Future.delayed(kMemoryPhotoMotionDelay, () {
        if (!mounted) return;
        if (_kenBurnsStartToken != token) return;
        if (_zoomAnimationController != controller) return;
        _kenBurnsStartToken = null;
        if (_isAnimationPaused) return;
        controller?.forward();
      });
    } else {
      _kenBurnsStartToken = null;
      if (!_isAnimationPaused) {
        _zoomAnimationController?.forward();
      }
    }
  }

  void _goToNext(FullScreenMemoryData inheritedData) {
    if (!widget.isActive) return;
    if (inheritedData.memories.isEmpty) return;
    if (_showEndCard) {
      if (widget.onNextMemory != null) {
        _progressAnimationController?.stop();
        widget.onNextMemory!();
      }
      return;
    }
    if (_intro.value != _Intro.hidden) _dismissIntro();
    _isMediaInteractionLocked = false;
    hasFinalFileLoaded = false;
    final currentIndex = _clampedMemoryIndex(
      inheritedData.indexNotifier.value,
      inheritedData.memories.length,
    )!;
    inheritedData.indexNotifier.value = currentIndex;
    if (currentIndex < inheritedData.memories.length - 1) {
      _onPageChange(inheritedData, currentIndex + 1);
    } else if (_viewerPreview) {
      _resetAnimation(keepPhotoPose: true);
      widget.onMediaInteractionLockChanged?.call(false);
      setState(() => _endPhotoProgress = _zoomAnimationController?.value ?? 0);
      _isPlaybackPaused = false;
      _progressAnimationController?.duration = const Duration(seconds: 5);
      _activateCurrentItemMusic();
      _syncAnimationState();
    } else if (widget.onNextMemory != null) {
      _resetAnimation(keepPhotoPose: true);
      _setSocialControlsVisible(false);
      widget.onNextMemory!();
    } else {
      isAtFirstOrLastFile = true;
      _toggleAnimation(pause: false);
    }
  }

  void _goToPrevious(FullScreenMemoryData inheritedData) {
    if (!widget.isActive) return;
    if (inheritedData.memories.isEmpty) return;
    _isMediaInteractionLocked = false;
    final currentIndex = _clampedMemoryIndex(
      inheritedData.indexNotifier.value,
      inheritedData.memories.length,
    )!;
    if (currentIndex > 0 || !_hasPhotoIntro) hasFinalFileLoaded = false;
    inheritedData.indexNotifier.value = currentIndex;
    if (_showEndCard) {
      _autoAdvanceTransition = false;
      _framedFile = null;
      setState(() => _endPhotoProgress = null);
      _resetAnimation();
      if (currentIndex == 0) _startIntro();
      _activateCurrentItemMusic();
    } else if (currentIndex > 0) {
      _onPageChange(inheritedData, currentIndex - 1);
    } else if (widget.onPreviousMemory != null) {
      _resetAnimation(keepPhotoPose: true);
      _setSocialControlsVisible(false);
      widget.onPreviousMemory!();
    } else {
      isAtFirstOrLastFile = !_hasPhotoIntro;
      _resetAnimation();
      _startIntro();
      _toggleAnimation(pause: false);
    }
  }

  void _onPageChange(FullScreenMemoryData inheritedData, int index) {
    if (!_isValidMemoryIndex(index, inheritedData.memories.length)) return;
    final currentIndex = _clampedMemoryIndex(
      inheritedData.indexNotifier.value,
      inheritedData.memories.length,
    );
    if (currentIndex != null &&
        inheritedData.memories[currentIndex].file.fileType == FileType.video) {
      Bus.instance.fire(PauseVideoEvent());
    }
    _isMediaInteractionLocked = false;
    isAtFirstOrLastFile = false;
    unawaited(
      memoriesCacheService.markMemoryAsSeen(
        inheritedData.memories[index],
        false,
      ),
    );
    inheritedData.indexNotifier.value = index;
    if (index == 0) _startIntro();
    _resetAnimation(keepPhotoPose: true);
  }

  void _setSocialControlsVisible(bool visible) {
    if (_socialControlsVisible.value != visible) {
      _socialControlsVisible.value = visible;
    }
  }

  Future<T?> _runWithViewerPaused<T>(Future<T> Function() action) async {
    if (!mounted) return null;
    _pauseViewer();
    try {
      return await action();
    } finally {
      _resumeViewer();
    }
  }

  void _pauseViewer() {
    if (!mounted) return;
    if (_intro.value == _Intro.waiting) _dismissIntro();
    setState(() => _isViewerActionPaused = true);
    MemoryAudioScope.maybeOf(
      context,
      listen: false,
    )?.setMusicViewerActionPaused(true);
    _toggleAnimation(pause: true);
    Bus.instance.fire(PauseVideoEvent());
  }

  void _resumeViewer() {
    if (!mounted) return;
    setState(() => _isViewerActionPaused = false);
    if (_isMediaPlaybackActive) {
      Bus.instance.fire(ResumeVideoEvent());
    }
    _toggleAnimation(pause: false);
    MemoryAudioScope.maybeOf(
      context,
      listen: false,
    )?.setMusicViewerActionPaused(!_isRouteCurrent);
  }

  MemoryPhotoFraming _framing(EnteFile file, int index) {
    if (!identical(file, _framedFile)) {
      final faces = memoryFaces;
      _visitKeys[file] = UniqueKey();
      _framedFile = file;
      _framedFaces = faces[file.uploadedFileID] ?? faces[file.localID];
      _framedInReverse = index.isOdd;
    }
    return _planPhotoFraming(
      context,
      file,
      faces: _framedFaces,
      personID: widget.personID,
      reverse: _framedInReverse,
    );
  }

  @override
  Widget build(BuildContext context) {
    final inheritedData = FullScreenMemoryData.of(context);
    final memoryAudio = MemoryAudioScope.maybeOf(context);
    if (inheritedData == null || inheritedData.memories.isEmpty) {
      return const SizedBox.shrink();
    }
    final safePadding = MediaQuery.paddingOf(context);
    final headerTop = max(safePadding.top, _memoryMinTopInset);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Stack(
          fit: StackFit.expand,
          children: [
            ValueListenableBuilder<int>(
              valueListenable: inheritedData.indexNotifier,
              builder: (context, index, _) {
                final safeIndex = _clampedMemoryIndex(
                  index,
                  inheritedData.memories.length,
                );
                if (safeIndex == null) return const SizedBox.shrink();
                if (_showEndCard) {
                  final last = inheritedData.memories[safeIndex].file;
                  return SpecialMemoryGestures(
                    onHold: (held) {
                      if (held) _endCardMultitouch = _endCardPointers > 0;
                      _endCardPointers += held ? 1 : -1;
                      _toggleAnimation(pause: _endCardPointers > 0);
                    },
                    onPreviousMemory: () {
                      if (!_endCardMultitouch) _goToPrevious(inheritedData);
                    },
                    onNextMemory: () {
                      if (!_endCardMultitouch) _goToNext(inheritedData);
                    },
                    child: MemoryEndCard(
                      memories: inheritedData.memories,
                      headerBottom:
                          headerTop +
                          kMemoryProgressHeight +
                          _memoryTitleGap +
                          _memoryTitleHeight,
                      lastPhoto: last.fileType == FileType.video
                          ? null
                          : _framedPhoto(
                              _framing(last, safeIndex),
                              _endPhotoProgress!,
                              ThumbnailWidget(
                                last,
                                rawThumbnail: true,
                                fit: BoxFit.contain,
                              ),
                            ),
                    ),
                  );
                }
                for (
                  var i = 1;
                  i <= _FullScreenMemoryDataUpdaterState._thumbnailLookaheadCap;
                  i++
                ) {
                  final j = safeIndex + i;
                  if (j >= inheritedData.memories.length) break;
                  inheritedData.preloadThumbnail(
                    inheritedData.memories[j].file,
                  );
                }
                for (
                  var i = 1;
                  i <= _FullScreenMemoryDataUpdaterState._fileLookaheadCap;
                  i++
                ) {
                  final j = safeIndex + i;
                  if (j >= inheritedData.memories.length) break;
                  preloadFile(inheritedData.memories[j].file);
                }
                inheritedData.preloadVideos(safeIndex + 1);
                final currentFile = inheritedData.memories[safeIndex].file;
                final framing = _framing(currentFile, safeIndex);
                final visit = _visitKeys[currentFile];

                bool isCurrent() {
                  final active = _clampedMemoryIndex(
                    inheritedData.indexNotifier.value,
                    inheritedData.memories.length,
                  );
                  return mounted &&
                      !_showEndCard &&
                      visit == _visitKeys[currentFile] &&
                      active != null &&
                      identical(
                        inheritedData.memories[active].file,
                        currentFile,
                      );
                }

                return MemoriesPointerGestureListener(
                  onTap: (PointerEvent event) {
                    if (_tapDismissedIntro) return;
                    _autoAdvanceTransition = false;
                    HapticFeedback.selectionClick();
                    final screenWidth = MediaQuery.sizeOf(context).width;
                    final goToPreviousTapAreaWidth = screenWidth * 0.20;
                    if (event.localPosition.dx < goToPreviousTapAreaWidth) {
                      _goToPrevious(inheritedData);
                    } else {
                      _goToNext(inheritedData);
                    }
                  },
                  onSwipeUp: () {
                    if (!(ModalRoute.of(context)?.isCurrent ?? false)) return;
                    unawaited(showDetailsSheet(context, currentFile));
                  },
                  canSwipeUp: () => !_isMediaInteractionLocked,
                  hasPointerNotifier: hasPointerOnScreenNotifier,
                  child: AnimatedOpacity(
                    opacity: _firstPhotoOpacity,
                    duration: _manualCrossfadeDuration,
                    curve: Curves.easeOut,
                    onEnd: () => setState(() => _firstPhotoShown = true),
                    child: AnimatedSwitcher(
                      duration: _autoAdvanceTransition
                          ? kMemorySlideCrossfade
                          : _manualCrossfadeDuration,
                      reverseDuration: kMemorySlideCrossfade,
                      switchInCurve: Curves.easeOut,
                      switchOutCurve: const Interval(0, 0.5),
                      transitionBuilder: (child, animation) {
                        final slide = child as MemoriesZoomWidget;
                        if (slide.key != _visitKeys[slide.file]) {
                          return const SizedBox.shrink();
                        }
                        return FadeTransition(opacity: animation, child: slide);
                      },
                      layoutBuilder: (currentChild, previousChildren) {
                        return Stack(
                          fit: StackFit.expand,
                          children: [...previousChildren, ?currentChild],
                        );
                      },
                      child: MemoriesZoomWidget(
                        key: visit,
                        scaleController: _setZoomAnimationController,
                        onScaleControllerDisposed:
                            _clearZoomAnimationController,
                        showBlur: !_firstPhotoShown || !framing.fills,
                        framing: framing,
                        file: currentFile,
                        builder: (register) => FileWidget(
                          currentFile,
                          onImagePageReadinessRegistration: register,
                          isActive: _isMediaPlaybackActive,
                          isSelectedViewerPage: widget.isActive,
                          jpegPreviewScale: framing.decodeScale,
                          itemIndex: safeIndex,
                          activeItemIndexListenable:
                              inheritedData.indexNotifier,
                          autoPlay: false,
                          tagPrefix: "memories",
                          backgroundDecoration: const BoxDecoration(
                            color: Colors.transparent,
                          ),
                          isFromMemories: true,
                          isAudioMutedOverride: memoryAudio?.isVideoMuted,
                          shouldDisableScroll: (isLocked) {
                            if (_showEndCard) return;
                            _isMediaInteractionLocked = isLocked;
                            widget.onMediaInteractionLockChanged?.call(
                              isLocked,
                            );
                          },
                          playbackCallback: (shouldEnable, _) {
                            if (isCurrent()) {
                              _togglePlaybackAnimation(pause: !shouldEnable);
                            }
                          },
                          onFinalFileLoad: ({required int memoryDuration}) {
                            if (isCurrent()) onFinalFileLoad(memoryDuration);
                          },
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
            IgnorePointer(
              child: Align(
                alignment: Alignment.topCenter,
                child: SizedBox(
                  width: double.infinity,
                  height: safePadding.top + 104,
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
            ),
            if (_viewerPreview)
              _viewerOverlays(inheritedData, memoryAudio)
            else ...[
              _MemoryViewerScrimsAndCaption(
                socialControlsVisible: _socialControlsVisible,
              ),
              if (memoryAudio != null)
                Positioned(
                  left:
                      MediaQuery.paddingOf(context).left +
                      kMemoryOverlayHorizontalInset,
                  bottom:
                      MediaQuery.paddingOf(context).bottom +
                      kMemoryOverlayBottomInset,
                  child: ValueListenableBuilder<int>(
                    valueListenable: inheritedData.indexNotifier,
                    builder: (context, index, _) {
                      final safeIndex = _clampedMemoryIndex(
                        index,
                        inheritedData.memories.length,
                      );
                      if (safeIndex == null) return const SizedBox.shrink();
                      return MemoryAudioMuteButton(
                        memoryAudio,
                        mutesVideoAudio:
                            inheritedData.memories[safeIndex].file.fileType ==
                            FileType.video,
                      );
                    },
                  ),
                ),
              ValueListenableBuilder<int>(
                valueListenable: inheritedData.indexNotifier,
                builder: (context, index, _) {
                  final safeIndex = _clampedMemoryIndex(
                    index,
                    inheritedData.memories.length,
                  );
                  if (safeIndex == null) return const SizedBox.shrink();
                  final padding = MediaQuery.paddingOf(context);
                  return Positioned(
                    right: padding.right + kMemoryOverlayHorizontalInset,
                    bottom: padding.bottom + kMemoryOverlayBottomInset,
                    child: FileSocialOverlay(
                      file: inheritedData.memories[safeIndex].file,
                      currentUserID: Configuration.instance.getUserID(),
                      openingCollectionID: null,
                      onInteractionStart: _pauseViewer,
                      onInteractionEnd: _resumeViewer,
                      onVisibilityChanged: _setSocialControlsVisible,
                    ),
                  );
                },
              ),
              const BottomIcons(),
              _memoryTitle(),
            ],
            Positioned(
              top: headerTop,
              left: safePadding.left + 16,
              right: safePadding.right + 16,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  IgnorePointer(
                    ignoring: _viewerPreview,
                    child: ValueListenableBuilder<int>(
                      valueListenable: inheritedData.indexNotifier,
                      builder: (context, index, _) => MemoryProgressIndicator(
                        totalSteps:
                            inheritedData.memories.length +
                            (_viewerPreview ? 1 : 0),
                        currentIndex: _showEndCard
                            ? inheritedData.memories.length
                            : _clampedMemoryIndex(
                                    index,
                                    inheritedData.memories.length,
                                  ) ??
                                  0,
                        unselectedColor: Colors.white.withValues(alpha: 0.4),
                        animationController: _setProgressAnimationController,
                        onAnimationControllerDisposed:
                            _clearProgressAnimationController,
                        onComplete: () {
                          _autoAdvanceTransition = true;
                          _goToNext(inheritedData);
                        },
                      ),
                    ),
                  ),
                  const SizedBox(height: _memoryTitleGap),
                  SizedBox(
                    height: _memoryTitleHeight,
                    child: Center(
                      widthFactor: 1,
                      child: _MemoryActionButton(
                        tooltip: context.strings.close,
                        padding: const EdgeInsets.all(8),
                        onPressed: () => Navigator.pop(context),
                        icon: const HugeIcon(
                          icon: HugeIcons.strokeRoundedCancel01,
                          color: Colors.white,
                          size: 24,
                        ),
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

  Widget _memoryTitle() => _MemoryTopOverlay(
    title: widget.title,
    isCollage: _showEndCard,
    onDateTap: (file) {
      _runWithViewerPaused(
        () => routeToPage(context, JumpToDateGallery(fileToJumpTo: file)),
      );
    },
  );

  Widget _viewerOverlays(
    FullScreenMemoryData inheritedData,
    MemoryAudioScope? memoryAudio,
  ) {
    final bottom = _bottomControls(inheritedData, memoryAudio);
    final controls = Stack(
      fit: StackFit.expand,
      children: [
        bottom,
        if (_showEndCard)
          IgnorePointer(
            child: MediaQuery.withClampedTextScaling(
              maxScaleFactor: 1.15,
              child: _memoryTitle(),
            ),
          )
        else
          _memoryTitle(),
      ],
    );
    if (_showEndCard) return controls;
    return Stack(
      fit: StackFit.expand,
      children: [
        Positioned(
          bottom: 0,
          left: 0,
          right: 0,
          height: max(
            kMemorySocialScrimHeight,
            MediaQuery.sizeOf(context).height * 0.46,
          ),
          child: const IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Colors.transparent, Color(0x6B000000)],
                ),
              ),
            ),
          ),
        ),
        ValueListenableBuilder<_Intro>(
          valueListenable: _intro,
          builder: (context, state, _) {
            final waiting = state == _Intro.waiting;
            final showIntro = state == _Intro.visible;
            final intro = IgnorePointer(
              child: TickerMode(
                enabled: showIntro,
                child: inheritedData.memories.isEmpty
                    ? const SizedBox.shrink()
                    : Builder(
                        builder: (context) => MemoryOpeningTitle(
                          title: widget.title,
                          dateCaption: memoryDateRange(
                            context,
                            inheritedData.memories,
                          ),
                        ),
                      ),
              ),
            );
            return TweenAnimationBuilder<double>(
              tween: Tween(
                begin: waiting ? 1.0 : null,
                end: showIntro ? 1.0 : 0.0,
              ),
              duration: showIntro || MediaQuery.disableAnimationsOf(context)
                  ? Duration.zero
                  : memoryOpeningFade,
              builder: (_, t, _) {
                final titleOpacity = memoryOpeningDissolve.transform(t);
                final controlsOpacity = memoryOpeningDissolve.transform(1 - t);
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    if (!showIntro && (!waiting || controlsOpacity > 0))
                      IgnorePointer(
                        ignoring: controlsOpacity < 0.5,
                        child: Opacity(
                          opacity: controlsOpacity,
                          child: waiting ? Stack(children: [bottom]) : controls,
                        ),
                      ),
                    if (!waiting && (showIntro || titleOpacity > 0))
                      Opacity(opacity: titleOpacity, child: intro),
                  ],
                );
              },
            );
          },
        ),
      ],
    );
  }

  Widget _bottomControls(FullScreenMemoryData data, MemoryAudioScope? audio) {
    final padding = MediaQuery.paddingOf(context);
    final actionSpacing =
        MediaQuery.sizeOf(context).height - padding.vertical < 320
        ? Spacing.md
        : Spacing.xxl;
    return Positioned(
      left: padding.left + Spacing.lg,
      right: padding.right + Spacing.lg,
      bottom: padding.bottom + Spacing.lg,
      child: ValueListenableBuilder<int>(
        valueListenable: data.indexNotifier,
        builder: (context, index, _) {
          final safeIndex = _clampedMemoryIndex(index, data.memories.length);
          if (safeIndex == null) return const SizedBox.shrink();
          final file = data.memories[safeIndex].file;
          final caption = _showEndCard ? null : file.caption;
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              if (!_showEndCard)
                FileSocialOverlay(
                  file: file,
                  currentUserID: Configuration.instance.getUserID(),
                  openingCollectionID: null,
                  actionSpacing: actionSpacing,
                  onInteractionStart: _pauseViewer,
                  onInteractionEnd: _resumeViewer,
                ),
              SizedBox(height: actionSpacing),
              Row(
                children: [
                  if (audio != null)
                    MemoryAudioMuteButton(
                      audio,
                      backgroundColor: Colors.transparent,
                      iconSize: IconSizes.medium,
                      mutesVideoAudio:
                          !_showEndCard && file.fileType == FileType.video,
                    ),
                  Expanded(
                    child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: caption == null || caption.isEmpty
                          ? null
                          : GestureDetector(
                              onTap: () =>
                                  unawaited(showDetailsSheet(context, file)),
                              child: Text(
                                caption,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: component.TextStyles.mini.copyWith(
                                  color: Colors.white.withValues(alpha: 0.8),
                                ),
                              ),
                            ),
                    ),
                  ),
                  _MemoryActionButton(
                    tooltip: context.strings.share,
                    icon: const HugeIcon(
                      icon: HugeIcons.strokeRoundedShare08,
                      color: Colors.white,
                    ),
                    padding: const EdgeInsets.fromLTRB(9, 12, 15, 12),
                    onPressed: () => _runWithViewerPaused(
                      () => _shareMemory(
                        context,
                        data,
                        widget.title,
                        personID: widget.personID,
                        showCollage: true,
                        onCollage: _showEndCard,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }
}

class BottomIcons extends StatelessWidget {
  const BottomIcons({super.key});

  @override
  Widget build(BuildContext context) {
    final inheritedData = FullScreenMemoryData.of(context);
    if (inheritedData == null || inheritedData.memories.isEmpty) {
      return const SizedBox.shrink();
    }
    final fullScreenState = context
        .findAncestorStateOfType<_FullScreenMemoryState>();
    final memoryTitle =
        context.findAncestorWidgetOfExactType<FullScreenMemory>()?.title ??
        context.strings.memories;

    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: ValueListenableBuilder(
        valueListenable: inheritedData.indexNotifier,
        builder: (context, value, _) {
          final safeIndex = _clampedMemoryIndex(
            value,
            inheritedData.memories.length,
          );
          if (safeIndex == null) return const SizedBox.shrink();
          final currentFile = inheritedData.memories[safeIndex].file;
          if (fullScreenState == null) return const SizedBox.shrink();

          final l10n = context.strings;
          final isOwner = currentFile.isOwner;
          final collection = currentFile.collectionID == null
              ? null
              : collectionsService.getCollectionByID(currentFile.collectionID!);
          final isHidden =
              currentFile.isUploaded && (collection?.isHidden() ?? false);
          final rowChildren = <Widget>[
            _MemoryActionButton(
              tooltip: l10n.info,
              icon: const HugeIcon(
                icon: HugeIcons.strokeRoundedInformationCircle,
                color: Colors.white,
                size: 24,
              ),
              onPressed: () => showDetailsSheet(context, currentFile),
            ),
            _MemoryActionButton(
              tooltip: l10n.share,
              icon: const HugeIcon(
                icon: HugeIcons.strokeRoundedShare08,
                color: Colors.white,
                size: 24,
              ),
              onPressed: () async {
                await fullScreenState._runWithViewerPaused(
                  () => _shareMemory(
                    context,
                    inheritedData,
                    memoryTitle,
                    personID: fullScreenState.widget.personID,
                  ),
                );
              },
            ),
            if (currentFile.isUploaded && !isHidden)
              _MemoryActionButton(
                tooltip: l10n.addToAlbum,
                icon: const HugeIcon(
                  icon: HugeIcons.strokeRoundedAddSquare,
                  color: Colors.white,
                  size: 24,
                ),
                onPressed: () async {
                  await fullScreenState._runWithViewerPaused(() async {
                    final selectedFiles = SelectedFiles();
                    selectedFiles.files.add(currentFile);
                    await showCollectionActionSheet(
                      context,
                      selectedFiles: selectedFiles,
                      actionType: CollectionActionType.addFiles,
                    );
                  });
                },
              ),
            if (isOwner)
              _MemoryActionButton(
                tooltip: l10n.delete,
                icon: const HugeIcon(
                  icon: HugeIcons.strokeRoundedDelete02,
                  color: Colors.white,
                  size: 24,
                ),
                onPressed: () async {
                  await fullScreenState._runWithViewerPaused(() async {
                    final actionIndex = _clampedMemoryIndex(
                      inheritedData.indexNotifier.value,
                      inheritedData.memories.length,
                    );
                    if (actionIndex == null) return;
                    final actionFile = inheritedData.memories[actionIndex].file;
                    if (!actionFile.isOwner) return;
                    var shouldCloseViewer = false;
                    await showSingleFileDeleteSheet(
                      context,
                      actionFile,
                      onFileRemoved: (file) {
                        fullScreenState._setSocialControlsVisible(false);
                        fullScreenState.hasFinalFileLoaded = false;
                        fullScreenState._resetAnimation();
                        inheritedData.removeCurrentMemory();
                        shouldCloseViewer = inheritedData.memories.isEmpty;
                      },
                    );
                    if (shouldCloseViewer && context.mounted) {
                      Navigator.of(context).pop();
                    }
                  });
                },
              ),
          ];
          final safePadding = MediaQuery.paddingOf(context);
          return Padding(
            padding: EdgeInsets.fromLTRB(
              safePadding.left + 24,
              20,
              safePadding.right + 24,
              safePadding.bottom + 12,
            ),
            child: Row(
              children: rowChildren
                  .map((child) => Expanded(child: Center(child: child)))
                  .toList(growable: false),
            ),
          );
        },
      ),
    );
  }
}

class _MemoryActionButton extends StatelessWidget {
  final String tooltip;
  final Widget icon;
  final EdgeInsets padding;
  final VoidCallback onPressed;

  const _MemoryActionButton({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.padding = const EdgeInsets.all(12),
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: 48,
      child: IconButton(
        tooltip: tooltip,
        padding: padding,
        style: IconButton.styleFrom(
          minimumSize: const Size.square(48),
          maximumSize: const Size.square(48),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          overlayColor: Colors.white.withValues(alpha: 0.08),
        ),
        onPressed: onPressed,
        icon: icon,
      ),
    );
  }
}

class _MemoryTopOverlay extends StatelessWidget {
  final String title;
  final bool isCollage;
  final ValueChanged<EnteFile> onDateTap;

  const _MemoryTopOverlay({
    required this.title,
    required this.isCollage,
    required this.onDateTap,
  });

  @override
  Widget build(BuildContext context) {
    final inheritedData = FullScreenMemoryData.of(context);
    if (inheritedData == null || inheritedData.memories.isEmpty) {
      return const SizedBox.shrink();
    }
    final safePadding = MediaQuery.paddingOf(context);
    return Align(
      alignment: Alignment.topCenter,
      child: ValueListenableBuilder<int>(
        valueListenable: inheritedData.indexNotifier,
        builder: (context, index, _) {
          final safeIndex = _clampedMemoryIndex(
            index,
            inheritedData.memories.length,
          );
          if (safeIndex == null) return const SizedBox.shrink();
          final currentFile = inheritedData.memories[safeIndex].file;
          final showFavorite =
              !isCollage && currentFile.isUploaded && !isLocalGalleryMode;
          final date = isCollage
              ? memoryDateRange(context, inheritedData.memories)
              : SmartMemoriesService.getDateFormatted(
                  localDateTime: currentFile.captureWallClock,
                  context: context,
                );
          return Padding(
            padding: EdgeInsets.only(
              top: max(safePadding.top, _memoryMinTopInset),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(height: kMemoryProgressHeight + _memoryTitleGap),
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    safePadding.left + 16,
                    0,
                    safePadding.right + 16,
                    0,
                  ),
                  child: SizedBox(
                    height: _memoryTitleHeight,
                    child: Row(
                      children: [
                        const SizedBox(width: kMinInteractiveDimension + 8),
                        Expanded(
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () => onDateTap(currentFile),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Hero(
                                  tag: title,
                                  child: Text(
                                    title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: component.TextStyles.display3
                                        .copyWith(color: Colors.white),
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
                                        style: component.TextStyles.mini
                                            .copyWith(color: Colors.white),
                                      ),
                                    ),
                                    if (!isCollage) ...[
                                      const SizedBox(width: 8),
                                      const SizedBox(
                                        width: 4,
                                        height: 8,
                                        child: CustomPaint(
                                          painter: _MemoryDateChevronPainter(),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                        if (showFavorite) ...[
                          const SizedBox(width: 8),
                          FavoriteWidget(
                            currentFile,
                            iconSize: 24,
                            tapTargetSize: 48,
                            key: ValueKey(
                              currentFile.uploadedFileID ?? currentFile.localID,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _MemoryDateChevronPainter extends CustomPainter {
  const _MemoryDateChevronPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.25
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final path = Path()
      ..moveTo(0.5, 0.5)
      ..lineTo(size.width - 0.5, size.height / 2)
      ..lineTo(0.5, size.height - 0.5);
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _MemoryViewerScrimsAndCaption extends StatelessWidget {
  final ValueListenable<bool> socialControlsVisible;

  const _MemoryViewerScrimsAndCaption({required this.socialControlsVisible});

  @override
  Widget build(BuildContext context) {
    final inheritedData = FullScreenMemoryData.of(context);
    if (inheritedData == null || inheritedData.memories.isEmpty) {
      return const SizedBox.shrink();
    }
    final safePadding = MediaQuery.paddingOf(context);
    return ValueListenableBuilder<int>(
      valueListenable: inheritedData.indexNotifier,
      builder: (context, index, _) {
        final safeIndex = _clampedMemoryIndex(
          index,
          inheritedData.memories.length,
        );
        if (safeIndex == null) return const SizedBox.shrink();
        final file = inheritedData.memories[safeIndex].file;
        final caption = file.caption;
        final captionText = caption == null || caption.isEmpty ? null : caption;
        return Stack(
          fit: StackFit.expand,
          children: [
            IgnorePointer(
              child: Align(
                alignment: Alignment.bottomCenter,
                child: ValueListenableBuilder<bool>(
                  valueListenable: socialControlsVisible,
                  builder: (context, socialControlsVisible, _) {
                    return AnimatedContainer(
                      duration: const Duration(milliseconds: 200),
                      curve: Curves.easeOut,
                      width: double.infinity,
                      height: socialControlsVisible
                          ? kMemorySocialScrimHeight
                          : safePadding.bottom +
                                kMemoryBottomActionBarHeight +
                                (captionText == null
                                    ? 0
                                    : _memoryCaptionActionBarGap +
                                          _memoryCaptionLineHeight +
                                          _memoryCaptionScrimTopPadding),
                      decoration: const BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.bottomCenter,
                          end: Alignment.topCenter,
                          colors: [
                            Color.fromARGB(97, 0, 0, 0),
                            Color.fromARGB(42, 0, 0, 0),
                            Colors.transparent,
                          ],
                          stops: [0, 0.5, 1],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
            if (captionText != null)
              Positioned(
                left: safePadding.left + _memoryCaptionHorizontalInset,
                right: safePadding.right + _memoryCaptionHorizontalInset,
                bottom:
                    safePadding.bottom +
                    kMemoryBottomActionBarHeight +
                    _memoryCaptionActionBarGap,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: GestureDetector(
                    onTap: () => unawaited(showDetailsSheet(context, file)),
                    child: Text(
                      captionText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: component.TextStyles.mini.copyWith(
                        color: Colors.white.withValues(alpha: 0.8),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class MemoriesZoomWidget extends StatefulWidget {
  final EnteFile file;
  final Widget Function(FileViewerImagePageReadinessRegistration) builder;
  final bool showBlur;
  final MemoryPhotoFraming framing;
  final void Function(AnimationController)? scaleController;
  final void Function(AnimationController)? onScaleControllerDisposed;

  const MemoriesZoomWidget({
    super.key,
    required this.file,
    required this.builder,
    required this.showBlur,
    required this.framing,
    this.scaleController,
    this.onScaleControllerDisposed,
  });

  @override
  State<MemoriesZoomWidget> createState() => _MemoriesZoomWidgetState();
}

class _MemoriesZoomWidgetState extends State<MemoriesZoomWidget>
    with TickerProviderStateMixin {
  late AnimationController _controller;
  bool _frameReady = false;

  void _registerFrame(
    Object _,
    ValueListenable<bool> ready, {
    required bool isAttached,
  }) {
    if (isAttached) {
      ready.addListener(_onFrameReady);
    } else {
      ready.removeListener(_onFrameReady);
    }
  }

  void _onFrameReady() {
    scheduleMicrotask(() {
      if (mounted) setState(() => _frameReady = true);
    });
  }

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 5),
      animationBehavior: AnimationBehavior.preserve,
    );

    widget.scaleController?.call(_controller);
  }

  @override
  void dispose() {
    widget.onScaleControllerDisposed?.call(_controller);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final file = widget.file;
    final child = widget.builder(_registerFrame);
    if (file.fileType == FileType.video) {
      return ColoredBox(color: Colors.black, child: child);
    }
    return ClipRect(
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (widget.showBlur || !_frameReady)
            ImageFiltered(
              imageFilter: ImageFilter.blur(
                sigmaX: kMemoryPhotoBackgroundBlur,
                sigmaY: kMemoryPhotoBackgroundBlur,
                tileMode: TileMode.clamp,
              ),
              child: ThumbnailWidget(
                file,
                rawThumbnail: true,
                placeholderColor: Colors.transparent,
              ),
            ),
          AnimatedBuilder(
            animation: _controller,
            child: child,
            builder: (context, child) =>
                _framedPhoto(widget.framing, _controller.value, child!),
          ),
        ],
      ),
    );
  }
}

Widget _framedPhoto(MemoryPhotoFraming framing, double progress, Widget child) {
  final MemoryPhotoFraming(:start, :end) = framing;
  final t = Curves.easeInOut.transform(progress);
  final scale = lerpDouble(start.scale, end.scale, t)!;
  return Transform.scale(
    scale: scale,
    child: FractionalTranslation(
      translation: Offset(
        lerpDouble(start.dx, end.dx, t)! / scale,
        lerpDouble(start.dy, end.dy, t)! / scale,
      ),
      child: child,
    ),
  );
}

MemoryPhotoFraming _planPhotoFraming(
  BuildContext context,
  EnteFile file, {
  required ImageFaceBoxes? faces,
  required String? personID,
  required bool reverse,
}) {
  final size = MediaQuery.sizeOf(context);
  final padding = MediaQuery.viewPaddingOf(context);
  return planMemoryPhotoFraming(
    metadataAspect: file.hasDims ? file.width / file.height : 0,
    viewportAspect: size.aspectRatio,
    faces: faces,
    person: personID,
    safeTop:
        (max(padding.top, _memoryMinTopInset) +
            kMemoryProgressHeight +
            _memoryTitleGap +
            _memoryTitleHeight) /
        size.height,
    safeBottom: (padding.bottom + kMemoryBottomActionBarHeight) / size.height,
    reverse: reverse,
  );
}

Future<void> _shareMemory(
  BuildContext context,
  FullScreenMemoryData inheritedData,
  String memoryTitle, {
  required String? personID,
  bool showCollage = false,
  bool onCollage = false,
}) async {
  if (inheritedData.memories.isEmpty) return;
  final currentIndex = _clampedMemoryIndex(
    inheritedData.indexNotifier.value,
    inheritedData.memories.length,
  );
  if (currentIndex == null) return;
  final canShowMemoryShareLinkOption =
      !(isLocalGalleryMode && !Configuration.instance.hasConfiguredAccount());
  final memories = List<Memory>.of(inheritedData.memories);
  final result = await showMemoryShareSelectionSheet(
    context,
    memories: memories,
    initialIndex: onCollage ? memories.length : currentIndex,
    canShareMemoryLink: canShowMemoryShareLinkOption,
    collage: showCollage
        ? MemoryCollage(
            memories,
            landscape:
                MediaQuery.orientationOf(context) == Orientation.landscape,
          )
        : null,
  );
  if (!context.mounted || result == null) {
    return;
  }

  switch (result.action) {
    case MemoryShareSheetAction.shareMemory:
      final shareLinkData = await _getOrCreateMemoryLink(
        context,
        result.selectedMemories,
        memoryTitle,
      );
      if (!context.mounted || shareLinkData == null) {
        return;
      }
      final title = memoryTitle.trim();
      await shareText(
        formatMemoryShareText(
          title.isNotEmpty ? title : context.strings.memories,
          shareLinkData.$1,
        ),
        context: context,
      );
      return;
    case MemoryShareSheetAction.shareVideo:
      await _shareMemoryVideo(
        context,
        result.selectedMemories,
        originalMemories: memories,
        memoryTitle: memoryTitle,
        personID: personID,
      );
    case MemoryShareSheetAction.shareItems:
      await share(
        context,
        Memory.filesFromMemories(result.selectedMemories),
        preparePng: result.collage?.prepare,
      );
  }
}

Future<void> _shareMemoryVideo(
  BuildContext context,
  List<Memory> memories, {
  required List<Memory> originalMemories,
  required String memoryTitle,
  required String? personID,
}) async {
  final memoryAudio = MemoryAudioScope.maybeOf(context, listen: false);
  final musicTrack = memoryAudio == null || memoryAudio.isMusicMuted
      ? null
      : memoryAudio.controller?.activeTrack;
  final File? video;
  try {
    final faces = memoryFaces;
    final selected = memories.toSet();
    final files = <EnteFile>[];
    final framing = <MemoryPhotoFraming?>[];
    for (final (index, memory) in originalMemories.indexed) {
      if (!selected.contains(memory)) continue;
      final file = memory.file;
      files.add(file);
      framing.add(
        file.fileType == FileType.video
            ? null
            : _planPhotoFraming(
                context,
                file,
                faces: faces[file.uploadedFileID] ?? faces[file.localID],
                personID: personID,
                reverse: index.isOdd,
              ),
      );
    }
    video = await showMemoryVideoExportSheet(
      context,
      files: files,
      layout: (viewport: MediaQuery.sizeOf(context), framing: framing),
      opening: MemoryVideoOpening.fromViewer(
        context,
        title: memoryTitle,
        memories: originalMemories,
      ),
      musicTrack: musicTrack,
      muteVideos: memoryAudio?.isVideoMuted ?? false,
    );
  } catch (e) {
    if (context.mounted) {
      await showGenericErrorBottomSheet(context: context, error: e);
    }
    return;
  }
  if (video == null || !context.mounted) return;
  try {
    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(video.path, mimeType: "video/mp4")],
        sharePositionOrigin: shareButtonRect(context, null),
      ),
    );
  } catch (e) {
    if (context.mounted) {
      await showGenericErrorBottomSheet(context: context, error: e);
    }
  }
}

Future<(String, int)?> _getOrCreateMemoryLink(
  BuildContext context,
  List<Memory> memories,
  String memoryTitle,
) async {
  if (memories.isEmpty) return null;
  final l10n = context.strings;
  final dialog = createProgressDialog(context, l10n.creatingLink);
  await dialog.show();
  try {
    final normalizedTitle = memoryTitle.trim();
    final shareLinkData = await MemoryShareService.instance
        .getOrCreateMemoryLink(
          memories: memories,
          title: normalizedTitle.isNotEmpty ? normalizedTitle : l10n.memories,
        );
    await dialog.hide();
    return shareLinkData;
  } catch (e) {
    await dialog.hide();
    if (context.mounted) {
      await showGenericErrorBottomSheet(context: context, error: e);
    }
    return null;
  }
}
