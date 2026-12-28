import "dart:async";
import "dart:ui" as ui;

import "package:flutter/scheduler.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/ui/notification/update/kit/change_log_photos.dart";

class ChangeLogArt extends ChangeNotifier {
  ChangeLogArt() {
    _lifecycle = AppLifecycleListener(onResume: _schedule);
    unawaited(_bakeGrain());
  }

  @visibleForTesting
  static double debugScale = 1;

  final _images = <ChangeLogPhoto, ui.Image>{};
  final _queue = <ChangeLogPhoto>[];
  late final AppLifecycleListener _lifecycle;
  ui.Image? _grain;
  ChangeLogPainting? _painting;
  bool _isScheduled = false;
  bool _isDisposed = false;

  Future<void> _bakeGrain() async {
    final grain = await bakeChangeLogTexture();
    if (_isDisposed) {
      grain.dispose();
      return;
    }
    _grain = grain;
    _schedule();
  }

  ui.Image? image(ChangeLogPhoto photo) {
    final image = _images[photo];
    if (image == null) prepare([photo]);
    return image;
  }

  void prepare(Iterable<ChangeLogPhoto> photos) {
    for (final photo in photos) {
      if (!_images.containsKey(photo) && !_queue.contains(photo)) {
        _queue.add(photo);
      }
    }
    _schedule();
  }

  bool get _isVisible {
    final state = SchedulerBinding.instance.lifecycleState;
    return state == null || state == AppLifecycleState.resumed;
  }

  void _schedule() {
    if (_isScheduled || _isDisposed || !_isVisible) return;
    if (_grain == null || _queue.isEmpty) return;
    _isScheduled = true;
    SchedulerBinding.instance
      ..addPostFrameCallback((_) {
        _isScheduled = false;
        if (_isDisposed) return;
        if (_isVisible) _paintNext();
        _schedule();
      })
      ..scheduleFrame();
  }

  void _paintNext() {
    final photo = _queue.first;
    final image = (_painting ??= _start(photo)).advance();
    if (image == null) return;
    _painting = null;
    _queue.removeAt(0);
    _images[photo] = image;
    notifyListeners();
  }

  ChangeLogPainting _start(ChangeLogPhoto photo) {
    final view = ui.PlatformDispatcher.instance.views.firstOrNull;
    final detail = ((view?.devicePixelRatio ?? 3) / 3).clamp(0.5, 1.0);
    final Size(:width, :height) = photo.size * (detail * debugScale);
    return ChangeLogPainting(
      photo,
      Size(width.roundToDouble(), height.roundToDouble()),
      _grain!,
    );
  }

  @override
  void dispose() {
    _isDisposed = true;
    _lifecycle.dispose();
    _painting?.dispose();
    _grain?.dispose();
    for (final image in _images.values) {
      image.dispose();
    }
    super.dispose();
  }
}
