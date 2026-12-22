import "dart:async";
import "dart:convert";
import "dart:io";
import "dart:math" as math;

import "package:flutter/widgets.dart";
import "package:logging/logging.dart";
import "package:path_provider/path_provider.dart";
import "package:photo_manager/photo_manager.dart";
import "package:photo_manager_image_provider/photo_manager_image_provider.dart";
import "package:photos/app_mode.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/db/files_db.dart";
import "package:photos/db/ml/db.dart";
import "package:photos/db/offline_files_db.dart";
import "package:photos/events/app_mode_changed_event.dart";
import "package:photos/events/people_changed_event.dart";
import "package:photos/events/permission_granted_event.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/file/file_type.dart";
import "package:photos/models/location/location.dart";
import "package:photos/module/download/file.dart";
import "package:photos/module/metadata/exif.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/machine_learning/face_ml/face_clustering/store_face_clustering.dart";
import "package:photos/services/machine_learning/ml_model_download_service.dart";
import "package:photos/services/machine_learning/ml_process_lock.dart";
import "package:photos/services/machine_learning/ml_result.dart";
import "package:photos/services/machine_learning/ml_run_control.dart";
import "package:photos/services/machine_learning/ml_service.dart";
import "package:photos/services/machine_learning/semantic_search/semantic_search_service.dart";
import "package:photos/services/sync/local_sync_service.dart";
import "package:photos/services/sync/sync_service.dart";
import "package:photos/src/rust/api/ml_db_api.dart" as rust;
import "package:photos/ui/explore/explore_common.dart";
import "package:photos/utils/ml_util.dart" as ml_util;

/// Looks through the person's own library for the Explore flow, using what
/// the app already does without an account: it reads the photos on the
/// device, finds the faces in the newest ones on the device itself, and groups
/// them. From that it picks the photos taken around home and the one person
/// who is in the most photos.
class ExploreLibrary {
  ExploreLibrary();

  static final _logger = Logger("ExploreLibrary");

  /// How many photos are handed over for faces at a time. They are taken
  /// evenly from the whole library, oldest to newest, not only its newest
  /// corner; a phone gets through about this many in the wait.
  static const int _facesFrom = 40;

  /// The longest the flow waits for faces before it goes on with what it has.
  static const Duration _longestWait = Duration(minutes: 4);

  /// How long the newest photos are looked at before going on with the
  /// faces found so far. Photos straight from the camera are large and take
  /// about a second and a half each, so not all of them fit in the wait.
  static const Duration _lookFor = Duration(seconds: 85);
  bool _doneLooking = false;
  DateTime? _lookUntil;

  /// What each photo's own record says: where it was taken and with which
  /// of the phone's cameras. Read once and kept between launches.
  final Map<String, _Detail> _details = {};
  bool _detailsEnough = false;

  /// The photos found so far, for the analysing screen. It fills as the
  /// device's library is read.
  final List<ExplorePhoto> pool = [];

  /// What the memory is made of, once it has been chosen.
  ExploreData? data;

  /// True once the memory can be shown without a wait for its photos.
  bool ready = false;

  bool _stopped = false;
  bool _held = false;

  /// True when there are enough photos from the phone's own camera to make
  /// the whole flow from them, leaving out screenshots, downloads and
  /// pictures sent by other people.
  bool _cameraOnly = false;

  /// The photos that are looked at for faces: the newest ones.
  List<String> _wanted = const [];
  Future<void> _warming = Future<void>.value();
  StreamSubscription<LogRecord>? _logTap;

  /// Off unless the app is built with `--dart-define=EXPLORE_LOG=true`:
  /// writes what the flow is doing to the device's log, for checking a build
  /// on a phone.
  static const bool _logToDevice = bool.fromEnvironment("EXPLORE_LOG");

  void _say(String message) {
    if (!_logToDevice) return;
    // ignore: avoid_print
    print("EXPLORE: $message");
  }

  /// Copies what the app's own analysis reports into the phone's log.
  void _tap() {
    if (!_logToDevice) return;
    final wanted = RegExp(
      r"ML|Ml|ml_|Explore|Cluster|Face|Compute|Model|LocalSync|Index",
    );
    _logTap ??= Logger.root.onRecord.listen((r) {
      if (!wanted.hasMatch(r.loggerName)) return;
      final text = r.message.length > 260
          ? r.message.substring(0, 260)
          : r.message;
      // ignore: avoid_print
      print(
        "EXPLORE-LOG ${r.level.name} ${r.loggerName}: $text"
        "${r.error == null ? "" : " | ${r.error}"}",
      );
    });
  }

  /// While the memory plays nothing is analysed, so the phone is free for
  /// the animation.
  void hold(bool on) {
    _held = on;
    ml_util.exploreFlowHold = on;
    if (!on) return;
    try {
      computeController.forceOverrideML(turnOn: false);
      if (MLService.instance.isRunningML) {
        MLService.instance.stopActiveRun(MlStopReason.manual);
      }
    } catch (_) {}
  }

  void stop() {
    _stopped = true;
    ml_util.exploreFlowFacesOnly = false;
    ml_util.exploreFlowOnlyLocalIds = null;
    ml_util.exploreFlowHold = false;
    _logTap?.cancel();
    _logTap = null;
    try {
      computeController.forceOverrideML(turnOn: false);
    } catch (_) {}
  }

  /// Run once photo access has been given.
  Future<void> start(PermissionState state) async {
    final began = DateTime.now();
    _tap();
    try {
      await _enterWithoutAccount(state);
      await _fillPool();
      _say("library read in ${DateTime.now().difference(began).inSeconds}s");
      final images = await _images();
      await _loadDetails();
      final details = _readDetails(images);
      // Faces: a spread of photos from the whole library, a handful at a
      // time, until the wait is up.
      String? last;
      for (var round = 0; round < 16 && !_stopped; round++) {
        // The first handful is small: while the app fetches what it needs
        // to find faces, the photos' own records (which camera took each)
        // are still being read, and the later handfuls depend on those.
        _wanted = await _spread(images, round == 0 ? 8 : _facesFrom);
        if (_wanted.isEmpty || _wanted.first == last) break;
        last = _wanted.first;
        ml_util.exploreFlowOnlyLocalIds = _wanted.toSet();
        await _findFaces();
        final until = _lookUntil;
        if (until != null &&
            DateTime.now().isAfter(
              until.subtract(const Duration(seconds: 10)),
            )) {
          break;
        }
      }
      _say("faces done at ${DateTime.now().difference(began).inSeconds}s");
      // The photos' own records: let the reading finish if it nearly has.
      await details.timeout(
        const Duration(seconds: 15),
        onTimeout: () => _detailsEnough = true,
      );
      await details;
      data = await _choose();
      _say("chosen at ${DateTime.now().difference(began).inSeconds}s");
    } catch (e, s) {
      _say("could not look through the library: $e\n$s");
      _logger.severe("Explore flow could not look through the library", e, s);
      data ??= ExploreData(
        pool: List.of(pool),
        place: pool.take(9).toList(),
        person: const [],
      );
    } finally {
      ml_util.exploreFlowFacesOnly = false;
    }
    if (_stopped) return;
    await _warm([...data!.place, ...data!.person]);
    ready = true;
  }

  /// The same steps the app takes when someone chooses to carry on without
  /// an account and gives photo access.
  Future<void> _enterWithoutAccount(PermissionState state) async {
    await localSettings.setAppMode(AppMode.localGallery);
    localSettings.localGalleryModeEnabledThisSession = true;
    try {
      await setMLConsent(true);
    } catch (e) {
      _logger.warning("Could not record consent for on-device analysis", e);
    }
    Bus.instance.fire(AppModeChangedEvent());
    await permissionService.onUpdatePermission(state);
    SyncService.instance.onPermissionGranted().ignore();
    Bus.instance.fire(PermissionGrantedEvent());
  }

  bool _usable(EnteFile f) {
    if (f.fileType != FileType.image) return false;
    if ((f.localID ?? "").isEmpty) return false;
    final folder = (f.deviceFolder ?? "").toLowerCase();
    final name = (f.title ?? "").toLowerCase();
    if (folder.contains("screenshot") || name.contains("screenshot")) {
      return false;
    }
    if (folder.contains("whatsapp") && folder.contains("sticker")) return false;
    return true;
  }

  /// Every usable picture on the phone, from any folder.
  Future<List<EnteFile>> _everyImage() async {
    final all = await FilesDB.instance.getAllFilesFromDB(
      <int>{},
      dedupeByUploadId: false,
    );
    return all.where(_usable).toList();
  }

  Future<List<EnteFile>> _images() async {
    var images = await _everyImage();
    final camera = images.where(_fromCamera).toList();
    if (camera.length >= 30) {
      if (!_cameraOnly) {
        final folders = <String, int>{};
        for (final f in images) {
          folders.update(
            f.deviceFolder ?? "?",
            (n) => n + 1,
            ifAbsent: () => 1,
          );
        }
        final top = folders.entries.toList()
          ..sort((a, b) => b.value.compareTo(a.value));
        _say(
          "${images.length} photos, ${camera.length} from the camera; "
          "folders: ${top.take(8).map((e) => "${e.key}=${e.value}").join(", ")}",
        );
      }
      _cameraOnly = true;
      images = camera;
    }
    images.sort((a, b) => (b.creationTime ?? 0).compareTo(a.creationTime ?? 0));
    return images;
  }

  bool _fromCamera(EnteFile f) {
    final folder = (f.deviceFolder ?? "").toLowerCase();
    return folder == "camera" || folder == "100andro" || folder == "dcim";
  }

  Future<ExplorePhoto?> _photo(
    EnteFile file, {
    Alignment? focus,
    rust.ImageFaceBoxes? faces,
  }) async {
    try {
      final asset = await file.getAsset;
      if (asset == null) return null;
      final w = asset.orientatedWidth;
      final h = asset.orientatedHeight;
      return ExplorePhoto(
        small: AssetEntityImageProvider(
          asset,
          isOriginal: false,
          thumbnailSize: const ThumbnailSize.square(420),
        ),
        large: AssetEntityImageProvider(
          asset,
          isOriginal: false,
          thumbnailSize: const ThumbnailSize.square(1280),
        ),
        aspect: (w > 0 && h > 0) ? w / h : 0.75,
        focus: focus ?? const Alignment(0, -0.2),
        faces: [
          if (faces != null)
            for (final b in faces.boxes)
              Rect.fromLTWH(b.x, b.y, b.width, b.height),
        ],
      );
    } catch (e) {
      _logger.warning("Could not open a photo for the Explore flow", e);
      return null;
    }
  }

  /// Fills [pool] as soon as there is anything to show, and returns once the
  /// device's library has been read through.
  Future<void> _fillPool() async {
    final seen = <String>{};
    final started = DateTime.now();
    while (!_stopped) {
      final done = LocalSyncService.instance.hasCompletedFirstImport();
      final mixed = !_cameraOnly;
      final images = await _images();
      if (mixed && _cameraOnly) {
        // Enough camera photos have turned up: start over with only those.
        pool.clear();
        seen.clear();
      }
      // A spread of the library, not only its newest corner.
      final wanted = <EnteFile>[];
      if (images.length <= 72) {
        wanted.addAll(images);
      } else {
        final stride = images.length / 72;
        for (var i = 0; i < 72; i++) {
          wanted.add(images[(i * stride).floor()]);
        }
      }
      for (final f in wanted) {
        if (pool.length >= 72 && !done) break;
        if (!seen.add(f.localID!)) continue;
        final p = await _photo(f);
        if (p != null) {
          pool.add(p);
          // Have it ready to draw before the collage asks for it.
          _warming = _warming.then(
            (_) => _load(
              p.small,
            ).timeout(const Duration(seconds: 3), onTimeout: () {}),
          );
        }
        if (_stopped) return;
      }
      if (done) break;
      if (DateTime.now().difference(started) > const Duration(minutes: 3)) {
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 1500));
    }
    pool.shuffle(math.Random(7));
  }

  /// Finds and groups the faces in the newest photos, on the device.
  Future<void> _findFaces() async {
    if (_stopped) return;
    final db = MLDataDB.localGalleryInstance;
    final target = math.max(0, _wanted.length - 4);
    // How many of the wanted photos have been looked at so far.
    Future<int> lookedAt() async {
      final ids = await OfflineFilesDB.instance.getLocalIntIdsForLocalIds(
        _wanted,
      );
      final indexed = await db.faceIndexedFileIds();
      return ids.values.where(indexed.containsKey).length;
    }

    var grouped = false;
    final sub = Bus.instance.on<PeopleChangedEvent>().listen((_) {
      grouped = true;
    });
    try {
      _doneLooking = false;
      // Touching the screen must not pause the analysis during the flow.
      computeController.forceOverrideML(turnOn: true);
      ml_util.exploreFlowFacesOnly = true;
      await MLService.instance.init();
      await SemanticSearchService.instance.init();

      // Seen before (the flow is being watched again): nothing to wait for.
      final before = await lookedAt();
      final groupsBefore = (await db.clusterIdToFaceCount()).length;
      _say(
        "to look at: ${_wanted.length}, already looked at: $before, "
        "groups of faces: $groupsBefore, "
        "consent: $hasGrantedMLConsent",
      );
      if (before >= target && groupsBefore > 0) {
        return;
      }

      var finished = false;
      unawaited(
        _lookAtNewest().then<void>(
          (_) => finished = true,
          onError: (Object e) {
            finished = true;
            _logger.warning("On-device analysis stopped early", e);
          },
        ),
      );

      final started = DateTime.now();
      var seen = before;
      var lastProgress = DateTime.now();
      DateTime? lookedAtAll;
      while (!_stopped && !finished) {
        await Future<void>.delayed(const Duration(milliseconds: 1500));
        final now = DateTime.now();
        final n = await lookedAt();
        _say(
          "looked at $n of ${_wanted.length}, "
          "groups ${(await db.clusterIdToFaceCount()).length}, "
          "running ${MLService.instance.isRunningML}, "
          "files ready ${MLModelDownloadService.instance.areModelsDownloaded(onlyIndexingModels: true)}, "
          "${now.difference(started).inSeconds}s",
        );
        if (n != seen) {
          seen = n;
          lastProgress = now;
        }
        if (n >= target) lookedAtAll ??= now;
        // Every photo has been looked at: the faces are grouped straight
        // after, so a short wait for that is enough.
        if (lookedAtAll != null) {
          if (grouped) {
            await Future<void>.delayed(const Duration(milliseconds: 600));
            break;
          }
          if (now.difference(lookedAtAll) > const Duration(seconds: 12)) break;
        }
        // Nothing has moved for a long while once the app has what it needs
        // (a hot phone or a low battery pauses the analysis): go on with
        // what there is.
        final ready = MLModelDownloadService.instance.areModelsDownloaded(
          onlyIndexingModels: true,
        );
        if (ready &&
            now.difference(lastProgress) > const Duration(seconds: 75)) {
          break;
        }
        if (now.difference(started) > _longestWait) break;
        if (ready) _lookUntil ??= now.add(_lookFor);
        if (_lookUntil != null && now.isAfter(_lookUntil!)) break;
      }
      _doneLooking = true;
      // The app only groups faces into people by itself once it has been
      // through the whole library. Here it has looked at the newest photos
      // only, so it is asked to group what it has found.
      if (!_stopped &&
          ((await db.clusterIdToFaceCount()).isEmpty ||
              await db.getUnclusteredFaceCount() > 0)) {
        final ml = MLService.instance;
        if (ml.isRunningML) {
          ml.stopActiveRun(MlStopReason.manual);
          for (var i = 0; i < 40 && ml.isRunningML && !_stopped; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 250));
          }
        }
        final done = await ml.regroupFacesNow();
        _say(
          "asked for the faces to be grouped: $done, "
          "groups ${(await db.clusterIdToFaceCount()).length}",
        );
      }
    } finally {
      await sub.cancel();
    }
  }

  /// Has the app look at the newest photos, and returns once it has. The app
  /// may already be part-way through a look at the whole library, which
  /// would turn this one away; that one is stopped first, and this is asked
  /// again until it has run.
  Future<void> _lookAtNewest() async {
    final started = DateTime.now();
    while (!_stopped &&
        !_held &&
        !_doneLooking &&
        DateTime.now().difference(started) < _longestWait) {
      final ml = MLService.instance;
      if (ml.isRunningML) {
        ml.stopActiveRun(MlStopReason.manual);
        for (var i = 0; i < 40 && ml.isRunningML && !_stopped; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 250));
        }
      }
      if (_stopped) return;
      if (!hasGrantedMLConsent) {
        // Seen on a clean install: the go-ahead for looking at photos on the
        // phone was no longer set by the time it was needed. Set it again.
        _say(
          "the go-ahead to look at photos was off "
          "(mode ${localSettings.appMode.name}, "
          "its own switch ${localSettings.localGalleryMLConsent}); "
          "setting it again",
        );
        try {
          await localSettings.setAppMode(AppMode.localGallery);
          localSettings.localGalleryModeEnabledThisSession = true;
          await setMLConsent(true);
        } catch (e) {
          _say("could not set it: $e");
        }
      }
      final result = await ml.runAllML(
        force: true,
        maxFilesToIndex: _facesFrom + 4,
      );
      _say("asked the app to look at the newest photos: ${result.name}");
      if (result == MlRunDisposition.completed) return;
      await Future<void>.delayed(const Duration(seconds: 2));
    }
  }

  Future<ExploreData> _choose() async {
    final images = await _images();
    // The person may come from any picture that has been looked at, so
    // photos sent by family count as well as the phone's own.
    final every = await _everyImage();
    final byLocalId = {for (final f in every) f.localID!: f};
    final db = MLDataDB.localGalleryInstance;

    // What is known about each photo's faces.
    final intIds = await OfflineFilesDB.instance.getLocalIntIdsForLocalIds(
      byLocalId.keys,
    );
    final localOf = {for (final e in intIds.entries) e.value: e.key};
    final indexed = await db.faceIndexedFileIds();
    _say(
      "choosing from ${images.length} photos (${every.length} pictures in "
      "all), ${indexed.length} looked at",
    );
    try {
      final ml = MLService.instance;
      if (ml.isRunningML) {
        ml.stopActiveRun(MlStopReason.manual);
        for (var i = 0; i < 60 && ml.isRunningML && !_stopped; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 250));
        }
      }
      // Faces found since the last sorting have no group yet.
      if (await db.getUnclusteredFaceCount() > 0 && !ml.isRunningML) {
        await ml.regroupFacesNow();
      }
      await _sameFacesTogether(db, {
        for (final e in intIds.entries)
          e.value: byLocalId[e.key]?.creationTime ?? 0,
      });
    } catch (e, s) {
      _say("could not sort the faces again: $e\n$s");
    }
    final boxes = indexed.isEmpty
        ? const <int, rust.ImageFaceBoxes>{}
        : await db.getFaceBoxesForFileIDs(indexed.keys);
    int facesIn(EnteFile f) {
      final id = intIds[f.localID];
      if (id == null || !indexed.containsKey(id)) return -1;
      return boxes[id]?.boxes.length ?? 0;
    }

    // The person: the group of faces that is in the most photos.
    final person = <ExplorePhoto>[];
    final personIds = <String>{};
    try {
      final counts = await db.clusterIdToFaceCount();
      final ranked = counts.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      final groups = <String, List<EnteFile>>{};
      final sorted = _sorted;
      if (sorted != null && sorted.isNotEmpty) {
        // The sorting done a moment ago, used as it came back: it does not
        // depend on anything having been saved in between.
        final byGroup = <String, Set<int>>{};
        sorted.forEach((face, group) {
          byGroup
              .putIfAbsent(group, () => <int>{})
              .add(getFileIdFromFaceId<int>(face));
        });
        final bySize = byGroup.entries.toList()
          ..sort((a, b) => b.value.length.compareTo(a.value.length));
        for (final g in bySize.take(24)) {
          if (g.value.length < 3) break;
          groups[g.key] = <EnteFile>[
            for (final id in g.value)
              if (localOf[id] != null && byLocalId[localOf[id]] != null)
                byLocalId[localOf[id]]!,
          ];
        }
      } else {
        for (final cluster in ranked.take(24)) {
          if (cluster.value < 3) break;
          final ids = await db.getFileIDsOfClusterID(cluster.key);
          groups[cluster.key] = <EnteFile>[
            for (final id in ids.toSet())
              if (localOf[id] != null && byLocalId[localOf[id]] != null)
                byLocalId[localOf[id]]!,
          ];
        }
      }
      _say(
        "groups to choose from: "
        "${groups.values.map((g) => g.length).toList()}",
      );
      // The phone's owner is the face in the selfies, and is left out.
      final front = _frontCameras(every, intIds, boxes);
      String? owner;
      if (front.isNotEmpty) {
        int selfies(List<EnteFile> files) => files
            .where((f) => front.contains(_details[f.localID]?.camera))
            .length;
        final allSelfies = every.where((f) {
          if (!front.contains(_details[f.localID]?.camera)) return false;
          return facesIn(f) > 0;
        }).length;
        var most = 0;
        groups.forEach((id, files) {
          final n = selfies(files);
          if (n > most) {
            most = n;
            owner = id;
          }
        });
        if (most < 3 || most * 2 < allSelfies) owner = null;
        _say(
          "front camera: $front; selfies with faces: $allSelfies; the "
          "owner's group is in $most of them "
          "(${owner == null ? "not sure, nobody left out" : "left out"})",
        );
      } else {
        _say("could not tell which camera is the front one");
      }
      // A favourite person turns up again and again over time. A face seen
      // many times in one go (a statue at a festival, a stranger at one
      // event) does not count: the group has to span at least two weeks,
      // and the one spanning the most weeks comes first.
      int weeks(List<EnteFile> files) => files
          .map(
            (f) => (f.creationTime ?? 0) ~/ (7 * Duration.microsecondsPerDay),
          )
          .toSet()
          .length;
      final lasting =
          groups.entries
              .where((g) => g.key != owner && weeks(g.value) >= 2)
              .toList()
            ..sort((a, b) {
              final w = weeks(b.value).compareTo(weeks(a.value));
              if (w != 0) return w;
              return b.value.length.compareTo(a.value.length);
            });
      _say(
        "groups (photos, weeks): "
        "${groups.entries.map((g) => "${g.value.length}, ${weeks(g.value)}${g.key == owner ? " owner" : ""}").join("; ")}",
      );
      // After those: anyone seen on two different days, most days first;
      // then anyone at all, most photos first. A first look at a library is
      // a small sample, and a person found in three photos is shown even if
      // the three are from one day.
      int days(List<EnteFile> files) => files
          .map((f) => (f.creationTime ?? 0) ~/ Duration.microsecondsPerDay)
          .toSet()
          .length;
      final others =
          groups.entries
              .where((g) => g.key != owner && !lasting.contains(g))
              .toList()
            ..sort((a, b) {
              final d = days(b.value).compareTo(days(a.value));
              if (d != 0) return d;
              return b.value.length.compareTo(a.value.length);
            });
      lasting.addAll(others);
      // If nobody else is found properly, show the owner's own photos. So
      // the owner comes last, never first.
      if (owner != null) {
        lasting.addAll(groups.entries.where((g) => g.key == owner));
      }
      for (final cluster in lasting) {
        final files = List.of(cluster.value);
        if (files.length < 3) continue;
        // Photos where they are alone, or nearly, come first; then the
        // phone's own photos before ones that were sent; then older photos
        // before newer ones. Photos taken seconds apart count once.
        files.sort((a, b) {
          final fa = facesIn(a).clamp(1, 9);
          final fb = facesIn(b).clamp(1, 9);
          if (fa != fb) return fa.compareTo(fb);
          final ca = _fromCamera(a) ? 0 : 1;
          final cb = _fromCamera(b) ? 0 : 1;
          if (ca != cb) return ca.compareTo(cb);
          return (a.creationTime ?? 0).compareTo(b.creationTime ?? 0);
        });
        var picked = _spaced(files, 7);
        if (picked.length < 4) picked = files.take(7).toList();
        for (final f in picked) {
          final id = intIds[f.localID];
          final b = id == null ? null : boxes[id];
          final p = await _photo(f, focus: _faceFocus(b), faces: b);
          if (p != null) {
            person.add(p);
            personIds.add(f.localID!);
          }
        }
        if (person.length >= 3) break;
        person.clear();
        personIds.clear();
      }
    } catch (e, s) {
      _logger.warning("Could not read the groups of faces", e, s);
    }

    // The place: the spot where photos were taken on the most different
    // days, and only the photos within fifty metres of it.
    final placeFiles = <EnteFile>[];
    final located = <EnteFile, _Spot>{};
    for (final f in images) {
      final at = _where(f);
      if (at != null) located[f] = at;
    }
    var homeWithin = 0;
    if (located.length >= 3) {
      // Squares of about a hundred metres, to find the spot.
      String cell(_Spot at) =>
          "${(at.lat * 1000).round()}:${(at.lon * 1000).round()}";
      final days = <String, Set<int>>{};
      located.forEach((f, at) {
        days
            .putIfAbsent(cell(at), () => <int>{})
            .add((f.creationTime ?? 0) ~/ Duration.microsecondsPerDay);
      });
      final home = days.entries.reduce(
        (a, b) => b.value.length > a.value.length ? b : a,
      );
      final seed = [
        for (final e in located.entries)
          if (cell(e.value) == home.key) e.value,
      ];
      // Fifty metres; a hundred only when that leaves next to nothing
      // (indoors a phone is often out by more than fifty).
      for (final metres in const [50, 100]) {
        var centre = _middle(seed);
        List<EnteFile> within() => [
          for (final e in located.entries)
            if (_metres(e.value, centre) <= metres) e.key,
        ];
        var near = within();
        if (near.isNotEmpty) {
          centre = _middle([for (final f in near) located[f]!]);
          near = within();
        }
        placeFiles
          ..clear()
          ..addAll(near);
        homeWithin = metres;
        if (near.length >= 4) break;
      }
    }
    // Mostly the place itself, and a person or two now and then.
    List<EnteFile> order(List<EnteFile> from) {
      final list = from.where((f) => !personIds.contains(f.localID)).toList();
      int rank(EnteFile f) {
        final n = facesIn(f);
        if (n == 0) return 0;
        if (n < 0) return 1;
        if (n <= 2) return 2;
        return 3;
      }

      // Older photos before newer ones.
      list.sort((a, b) {
        final r = rank(a).compareTo(rank(b));
        if (r != 0) return r;
        return (a.creationTime ?? 0).compareTo(b.creationTime ?? 0);
      });
      return list;
    }

    var chosen = _spaced(order(placeFiles), 9);
    final homeOnly = chosen.length >= 3;
    // Unrelated photos never stand in for home. When home cannot be
    // found and there is a person to show, the memory is the person alone;
    // other photos stand in for home only when there is nothing else.
    if (!homeOnly && person.length >= 3) {
      chosen = const [];
    } else if (!homeOnly) {
      // Too little is known about where photos were taken to find home:
      // fall back to photos with nobody in them.
      final rest = order(images.where((f) => !chosen.contains(f)).toList());
      chosen = [...chosen, ..._spaced(rest, 9 - chosen.length)];
    }
    final place = <ExplorePhoto>[];
    for (final f in chosen) {
      final id = intIds[f.localID];
      final b = id == null ? null : boxes[id];
      final p = await _photo(f, focus: _faceFocus(b), faces: b);
      if (p != null) place.add(p);
    }
    if (place.isEmpty && person.isEmpty) place.addAll(pool.take(9));

    final sizes = (await db.clusterIdToFaceCount()).values.toList()
      ..sort((a, b) => b.compareTo(a));
    _say(
      "chose ${place.length} place photos (${placeFiles.length} within "
      "$homeWithin m of the most-visited spot, ${located.length} of "
      "${images.length} with a location, home only: $homeOnly) and "
      "${person.length} photos of one person, from ${images.length} photos; "
      "${indexed.length} looked at, "
      "${boxes.values.where((b) => b.boxes.isNotEmpty).length} with faces, "
      "biggest groups ${sizes.take(6).toList()}",
    );
    return ExploreData(pool: List.of(pool), place: place, person: person);
  }

  /// Where a photo was taken, from the app's own record or the photo's.
  _Spot? _where(EnteFile f) {
    if (f.hasLocation) {
      return (lat: f.location!.latitude!, lon: f.location!.longitude!);
    }
    final d = _details[f.localID];
    final lat = d?.lat;
    final lon = d?.lon;
    if (lat == null || lon == null || (lat == 0 && lon == 0)) return null;
    return (lat: lat, lon: lon);
  }

  /// The middle of some spots: half of them are to each side of it.
  _Spot _middle(List<_Spot> spots) {
    final lats = [for (final s in spots) s.lat]..sort();
    final lons = [for (final s in spots) s.lon]..sort();
    return (lat: lats[lats.length ~/ 2], lon: lons[lons.length ~/ 2]);
  }

  double _metres(_Spot a, _Spot b) {
    final north = (a.lat - b.lat) * 111320;
    final east = (a.lon - b.lon) * 111320 * math.cos(a.lat * math.pi / 180);
    return math.sqrt(north * north + east * east);
  }

  /// Which of the phone's cameras is the one that faces its owner. Some
  /// phones write "front" on the photo. Where they do not, it is the
  /// camera whose photos mostly have a face filling much of the picture,
  /// when the other cameras' photos mostly do not.
  Set<String> _frontCameras(
    List<EnteFile> files,
    Map<String, int> intIds,
    Map<int, rust.ImageFaceBoxes> boxes,
  ) {
    final seen = <String, int>{};
    final close = <String, int>{};
    for (final f in files) {
      final camera = _details[f.localID]?.camera ?? "";
      if (camera.replaceAll("|", "").isEmpty) continue;
      final b = boxes[intIds[f.localID]];
      if (b == null || b.boxes.isEmpty) continue;
      seen.update(camera, (n) => n + 1, ifAbsent: () => 1);
      if (b.boxes.any((x) => x.height >= 0.22)) {
        close.update(camera, (n) => n + 1, ifAbsent: () => 1);
      }
    }
    _say(
      "cameras (photos with faces, with a face close up): "
      "${seen.entries.map((e) => "${e.key}: ${e.value}, ${close[e.key] ?? 0}").join("; ")}",
    );
    final named = seen.keys
        .where((c) => c.toLowerCase().contains("front"))
        .toSet();
    if (named.isNotEmpty) return named;
    if (seen.length < 2) return const {};
    double share(String c) => (close[c] ?? 0) / seen[c]!;
    final candidates = seen.keys.where((c) => seen[c]! >= 5).toList()
      ..sort((a, b) => share(b).compareTo(share(a)));
    if (candidates.isEmpty) return const {};
    final best = candidates.first;
    var restSeen = 0;
    var restClose = 0;
    for (final c in seen.keys) {
      if (c == best) continue;
      restSeen += seen[c]!;
      restClose += close[c] ?? 0;
    }
    if (restSeen == 0) return const {};
    if (share(best) >= 0.5 && share(best) - restClose / restSeen >= 0.2) {
      return {best};
    }
    return const {};
  }

  /// A spread of the photos that have not been looked at for faces yet,
  /// taken evenly from the oldest to the newest.
  Future<List<String>> _spread(List<EnteFile> images, int size) async {
    final ids = await OfflineFilesDB.instance.getLocalIntIdsForLocalIds([
      for (final f in images) f.localID!,
    ]);
    final indexed = await MLDataDB.localGalleryInstance.faceIndexedFileIds();
    final left = images.where((f) {
      final id = ids[f.localID];
      return id == null || !indexed.containsKey(id);
    }).toList();
    _say("${left.length} of ${images.length} photos not looked at yet");
    if (left.isEmpty) return const [];
    // Front-camera photos are nearly all faces: the owner, and whoever the
    // owner takes photos with. Half of each handful comes from those, half
    // from the rest; both as one photo from each of many different days,
    // with more of the days from the older end.
    bool selfie(EnteFile f) =>
        (_details[f.localID]?.camera ?? "").toLowerCase().contains("front");
    final front = left.where(selfie).toList();
    final rest = left.where((f) => !selfie(f)).toList();
    final fromFront = _acrossDays(front, size);
    final fromRest = _acrossDays(rest, size - fromFront.length);
    final batch = [...fromFront, ...fromRest];
    if (batch.length < size) {
      batch.addAll(
        _acrossDays(
          front.where((f) => !batch.contains(f)).toList(),
          size - batch.length,
        ),
      );
    }
    _say(
      "next handful: ${fromFront.length} front camera "
      "(of ${front.length} left), ${fromRest.length} others",
    );
    return [for (final f in batch) f.localID!];
  }

  /// [want] photos from [files] (newest first), one from each of many
  /// different days before a second from any day, with more of the days from
  /// the older end.
  List<EnteFile> _acrossDays(List<EnteFile> files, int want) {
    if (want <= 0 || files.isEmpty) return const [];
    if (files.length <= want) return List.of(files);
    final byDay = <int, List<EnteFile>>{};
    for (final f in files) {
      byDay
          .putIfAbsent(
            (f.creationTime ?? 0) ~/ Duration.microsecondsPerDay,
            () => [],
          )
          .add(f);
    }
    final days = byDay.keys.toList()..sort((a, b) => b.compareTo(a));
    final picked = <int>{};
    if (days.length <= want) {
      picked.addAll(List.generate(days.length, (i) => i));
    } else {
      for (var i = 0; i < want; i++) {
        final along = math.pow((i + 0.5) / want, 0.6).toDouble();
        picked.add((along * days.length).floor().clamp(0, days.length - 1));
      }
    }
    final out = <EnteFile>[];
    for (var turn = 0; out.length < want; turn++) {
      var any = false;
      for (final d in picked) {
        final day = byDay[days[d]]!;
        if (turn >= day.length) continue;
        out.add(day[turn]);
        any = true;
        if (out.length >= want) break;
      }
      if (!any) break;
    }
    return out;
  }

  Future<File> _detailsFile() async {
    final dir = await getApplicationSupportDirectory();
    return File("${dir.path}/explore-photo-details.json");
  }

  /// What was read from the photos on an earlier launch.
  Future<void> _loadDetails() async {
    try {
      final file = await _detailsFile();
      if (!file.existsSync()) return;
      final saved = jsonDecode(await file.readAsString());
      if (saved is! Map) return;
      for (final e in saved.entries) {
        final v = e.value;
        if (v is! Map) continue;
        _details[e.key as String] = _Detail(
          (v["a"] as num?)?.toDouble(),
          (v["o"] as num?)?.toDouble(),
          (v["c"] as String?) ?? "",
        );
      }
    } catch (e) {
      _say("could not read the saved photo details: $e");
    }
  }

  Future<void> _readOne(EnteFile f) async {
    if (_details.containsKey(f.localID)) return;
    try {
      final origin = await getFile(f, isOrigin: true);
      if (origin == null || !origin.existsSync()) return;
      final exif = await readExifAsync(origin);
      String tag(String key) =>
          (extractPrintableExifValue(exif[key]) ?? "").trim();
      Location? at;
      if (exif.containsKey("GPS GPSLatitude")) at = locationFromExif(exif);
      final valid = Location.isValidLocation(at);
      _details[f.localID!] = _Detail(
        valid ? at!.latitude : null,
        valid ? at!.longitude : null,
        [
          tag("EXIF LensModel"),
          tag("EXIF FocalLength"),
          tag("EXIF FNumber"),
        ].join("|"),
      );
    } catch (_) {
      // Left for the next launch.
    }
  }

  /// Reads where each photo was taken and which camera took it, from the
  /// photo's own record. Quick: a few hundredths of a second a photo.
  Future<void> _readDetails(List<EnteFile> files) async {
    final began = DateTime.now();
    final todo = files.where((f) => !_details.containsKey(f.localID)).toList();
    var next = 0;
    Future<void> worker() async {
      while (!_stopped && !_detailsEnough && next < todo.length) {
        await _readOne(todo[next++]);
      }
    }

    await Future.wait([for (var i = 0; i < 6; i++) worker()]);
    try {
      final file = await _detailsFile();
      await file.writeAsString(
        jsonEncode({
          for (final e in _details.entries)
            e.key: {"a": e.value.lat, "o": e.value.lon, "c": e.value.camera},
        }),
      );
    } catch (e) {
      _say("could not save the photo details: $e");
    }
    final cameras = <String, int>{};
    for (final d in _details.values) {
      cameras.update(d.camera, (n) => n + 1, ifAbsent: () => 1);
    }
    final top = cameras.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    _say(
      "photo details: ${_details.length} of ${files.length} read "
      "(${todo.length} were new, ${DateTime.now().difference(began).inSeconds}s), "
      "${_details.values.where((d) => d.lat != null).length} say where they "
      "were taken; cameras: "
      "${top.take(8).map((e) => "${e.key}=${e.value}").join("; ")}",
    );
  }

  /// The app sorts faces with a library of thousands in mind and keeps
  /// them apart unless they are nearly identical, which leaves a few dozen
  /// faces as a few dozen "people". Here they are sorted again, a little
  /// less strictly each time, until one person is in at least four photos.
  Future<void> _sameFacesTogether(MLDataDB db, Map<int, int> times) async {
    final counts = await db.clusterIdToFaceCount();
    // Every clear face that was found, whether or not the app has put it in
    // a group yet: its own grouping does not always get to run in the wait.
    final faceIds = <String>[];
    for (final fileId in (await db.faceIndexedFileIds()).keys) {
      for (final face in await db.getFacesForGivenFileID(fileId) ?? const []) {
        if (face.score >= 0.75) faceIds.add(face.faceID);
      }
    }
    _say("faces: ${faceIds.length}; the app had made ${counts.length} groups");
    if (faceIds.length < 2 || faceIds.length >= 480) return;
    for (final strictness in const [0.30, 0.36, 0.42, 0.48]) {
      final sorted = await StoreFaceClustering.localGalleryInstance
          .reclusterFaces(
            faceIds,
            fileIDToCreationTime: times,
            distanceThreshold: strictness,
          );
      final photos = <String, Set<int>>{};
      sorted.forEach((face, group) {
        photos
            .putIfAbsent(group, () => <int>{})
            .add(getFileIdFromFaceId<int>(face));
      });
      final sizes = photos.values.map((p) => p.length).toList()
        ..sort((a, b) => b.compareTo(a));
      _say(
        "sorted again at $strictness: ${photos.length} groups, "
        "biggest ${sizes.take(6).toList()}",
      );
      _sorted = sorted;
      if (sizes.isNotEmpty && sizes.first >= 4) return;
    }
  }

  /// Which group each face was put in by the last sorting.
  Map<String, String>? _sorted;

  /// Up to [count] of [files], in order, leaving out any taken within two
  /// minutes of one already picked.
  List<EnteFile> _spaced(List<EnteFile> files, int count) {
    const gap = 2 * Duration.microsecondsPerMinute;
    final out = <EnteFile>[];
    for (final f in files) {
      if (out.length >= count) break;
      final t = f.creationTime ?? 0;
      if (out.any((o) => ((o.creationTime ?? 0) - t).abs() < gap)) continue;
      out.add(f);
    }
    if (out.length < count) {
      for (final f in files) {
        if (out.length >= count) break;
        if (!out.contains(f)) out.add(f);
      }
    }
    return out;
  }

  /// Crops towards the faces in a photo, so that nobody's face is cut off.
  Alignment? _faceFocus(rust.ImageFaceBoxes? faces) {
    if (faces == null || faces.boxes.isEmpty) return null;
    var x = 0.0;
    var y = 0.0;
    for (final b in faces.boxes) {
      x += b.x + b.width / 2;
      y += b.y + b.height / 2;
    }
    x /= faces.boxes.length;
    y /= faces.boxes.length;
    return Alignment(
      (x * 2 - 1).clamp(-1.0, 1.0),
      (y * 2 - 1).clamp(-1.0, 1.0),
    );
  }

  /// Has the full-screen photos ready before the memory starts.
  Future<void> _warm(List<ExplorePhoto> photos) async {
    await Future.wait([
      for (final p in photos)
        _load(p.large).timeout(const Duration(seconds: 5), onTimeout: () {}),
    ]);
  }

  Future<void> _load(ImageProvider provider) {
    final done = Completer<void>();
    final stream = provider.resolve(ImageConfiguration.empty);
    late final ImageStreamListener listener;
    listener = ImageStreamListener(
      (_, _) {
        if (!done.isCompleted) done.complete();
        stream.removeListener(listener);
      },
      onError: (_, _) {
        if (!done.isCompleted) done.complete();
        stream.removeListener(listener);
      },
    );
    stream.addListener(listener);
    return done.future;
  }
}

typedef _Spot = ({double lat, double lon});

/// What a photo's own record says about it.
class _Detail {
  const _Detail(this.lat, this.lon, this.camera);

  final double? lat;
  final double? lon;

  /// The lens name, focal length and aperture the photo was taken with.
  final String camera;
}
