import "dart:async";

import "package:ente_lock_screen/ui/app_lock.dart";
import "package:ente_pip/ente_pip.dart";
import "package:flutter/widgets.dart";
import "package:logging/logging.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/db/files_db.dart";
import "package:photos/events/guest_view_event.dart";
import "package:photos/events/pause_video_event.dart";
import "package:photos/events/user_logged_out_event.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/gallery_type.dart";
import "package:photos/services/app_navigation_service.dart";
import "package:photos/services/collections_service.dart";
import "package:photos/ui/viewer/file/detail_page.dart";

typedef PipResume = ({
  String tag,
  PipRestore restore,
  bool isPreview,
  double speed,
});

class PipSession {
  PipSession._();

  static final _logger = Logger("PipSession");

  static EnteFile? _file;
  static String? _path;
  static bool _isPreview = false;
  static double _speed = 1;
  static PipResume? _resume;
  static bool _isListening = false;
  static int _generation = 0;

  // Register before starting so logout can cancel an in-flight start.
  static int willStart() {
    if (!_isListening) {
      _isListening = true;
      EntePip.fallbackRestoreHandler = _openViewer;
      Bus.instance.on<UserLoggedOutEvent>().listen((_) => _stop());
      Bus.instance
          .on<GuestViewEvent>()
          .map((event) => event.isGuestView)
          .distinct()
          .where((isGuestView) => isGuestView)
          .listen((_) => _stop());
    }
    return ++_generation;
  }

  static bool isCancelled(int start) => start != _generation;

  static void _stop() {
    _generation++;
    _file = null;
    _path = null;
    _resume = null;
    EntePip.stop().ignore();
  }

  static void started(
    EnteFile file,
    String path, {
    required bool isPreview,
    required double speed,
  }) {
    _file = file;
    _path = path;
    _isPreview = isPreview;
    _speed = speed;
  }

  static bool _isLocked(BuildContext context) =>
      AppLock.of(context)?.isHidingContent ?? false;

  static PipResume? resumeFor(EnteFile file) {
    final resume = _resume;
    return resume?.tag == file.tag ? resume : null;
  }

  static void resumed(PipRestore restore) {
    if (identical(_resume?.restore, restore)) _resume = null;
  }

  static bool handOver(
    BuildContext context,
    PipRestore restore, {
    required bool isShowingVideo,
    required Future<void> Function(Duration position) seek,
    required Future<void> Function() play,
    required Future<void> Function() pause,
  }) {
    if (!isShowingVideo || !(ModalRoute.of(context)?.isCurrent ?? false)) {
      return false;
    }
    if (_isLocked(context)) {
      _logger.info(
        "Back to video while locked, staying behind the lock screen",
      );
      unawaited(seek(restore.position).catchError(_logContinueError));
      return false;
    }
    unawaited(() async {
      try {
        await seek(restore.position);
        await (restore.isPlaying ? play() : pause());
      } catch (e, s) {
        _logContinueError(e, s);
      }
      await EntePip.finishRestore();
    }());
    return true;
  }

  static void _logContinueError(Object e, StackTrace s) {
    _logger.warning(
      "Could not continue the video from picture in picture",
      e,
      s,
    );
  }

  static Future<bool> _openViewer(PipRestore restore) async {
    final file = _file;
    if (file == null || restore.path != _path || !await _canReopen(file)) {
      _logger.info("Back to video without opening a viewer");
      return false;
    }
    final navigation = AppNavigationService.instance;
    final context = navigation.navigator?.context;
    if (!identical(file, _file) ||
        context == null ||
        !context.mounted ||
        navigation.isGuestViewActive ||
        _isLocked(context)) {
      _logger.info("Back to video without opening a viewer");
      return false;
    }
    final resume = (
      tag: file.tag,
      restore: restore,
      isPreview: _isPreview,
      speed: _speed,
    );
    _resume = resume;
    Bus.instance.fire(PauseVideoEvent());
    unawaited(
      navigation
          .pushPage(
            DetailPage(
              DetailPageConfiguration(
                [file],
                0,
                "pip_restore",
                galleryType: _isPublicLink(file.collectionID)
                    ? GalleryType.sharedPublicCollection
                    : null,
              ),
            ),
          )
          .whenComplete(() {
            if (_resume == resume) _resume = null;
          }),
    );
    return true;
  }

  static Future<bool> _canReopen(EnteFile file) async {
    final collectionID = file.collectionID;
    if (collectionID == null) return true;
    final hiddenCollectionIDs = CollectionsService.instance
        .getHiddenCollectionIds();
    if (hiddenCollectionIDs.contains(collectionID)) return false;
    final uploadedFileID = file.uploadedFileID;
    if (uploadedFileID == null || _isPublicLink(collectionID)) return true;
    final collectionIDs = await FilesDB.instance.getAllCollectionIDsOfFile(
      uploadedFileID,
    );
    return collectionIDs.contains(collectionID);
  }

  static bool _isPublicLink(int? collectionID) {
    if (collectionID == null) return false;
    final collections = CollectionsService.instance;
    final joined = collections.getCollectionByID(collectionID);
    return (joined == null || joined.isDeleted) &&
        collections.isSharedPublicLink(collectionID);
  }
}
