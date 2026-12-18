import "dart:async";
import "dart:io";

import "package:flutter_test/flutter_test.dart";
import "package:photos/models/file/file.dart";
import "package:photos/ui/sharing/share_prepare_dialog.dart";
import "package:photos/utils/share_prepare.dart";

class _FakeIosAssetHandle implements ShareIosAssetHandle {
  _FakeIosAssetHandle({
    required this.locallyAvailable,
    this.localOriginPath,
    this.iCloudResultPath,
    this.iCloudProgressSteps = const [],
    this.throwOnAvailability = false,
    this.throwOnLocalOrigin = false,
    this.throwOnICloud = false,
    this.onGetLocalOrigin,
  });

  final bool locallyAvailable;
  final String? localOriginPath;
  final String? iCloudResultPath;
  final List<double> iCloudProgressSteps;
  final bool throwOnAvailability;
  final bool throwOnLocalOrigin;
  final bool throwOnICloud;
  final Future<String?> Function()? onGetLocalOrigin;

  var getLocalOriginCalls = 0;
  var loadFromICloudCalls = 0;

  @override
  Future<bool> isLocallyAvailable() async {
    if (throwOnAvailability) throw StateError("availability failed");
    return locallyAvailable;
  }

  @override
  Future<String?> getLocalOriginPath() async {
    getLocalOriginCalls++;
    if (throwOnLocalOrigin) throw StateError("origin read failed");
    if (onGetLocalOrigin != null) return onGetLocalOrigin!();
    return localOriginPath;
  }

  @override
  Future<String?> loadFromICloud({
    required void Function(double progress) onProgress,
    required bool Function() isCancelled,
  }) async {
    loadFromICloudCalls++;
    if (throwOnICloud) throw StateError("iCloud download failed");
    for (final step in iCloudProgressSteps) {
      if (isCancelled()) return null;
      onProgress(step);
    }
    return isCancelled() ? null : iCloudResultPath;
  }
}

Future<(ResolvedOriginalFile?, List<(ShareDownloadSource, double?)>)> _resolve(
  EnteFile file, {
  ShareIosAssetHandle? asset,
  Future<ShareIosAssetHandle?> Function(EnteFile)? getIosAsset,
  bool? cached,
  Future<File?> Function(
    EnteFile, {
    void Function(int received, int total)? onDownloadProgress,
  })?
  getFileFromServer,
  bool Function()? isCancelled,
}) async {
  final events = <(ShareDownloadSource, double?)>[];
  final resolved = await resolveOriginalFile(
    file,
    onDownloadProgress: (source, progress) => events.add((source, progress)),
    isCancelled: isCancelled,
    deps: ShareOriginalFileDeps(
      isIOS: true,
      getIosAsset: getIosAsset ?? (asset != null ? (_) async => asset : null),
      isFileCached: cached != null ? (_) async => cached : null,
      getFileFromServer: getFileFromServer,
    ),
  );
  return (resolved, events);
}

void main() {
  group("ShareProgressTracker", () {
    test("tracks single-item download and metadata removal phases", () {
      final tracker = ShareProgressTracker(total: 1, hasMetadataStep: true);

      var state = tracker.startItem(0);
      expect(state.phase, SharePreparePhase.preparing);
      expect(state.progress, isNull);

      state = tracker.downloading(ShareDownloadSource.iCloud, null);
      expect(state.phase, SharePreparePhase.downloadingFromICloud);
      expect(state.progress, isNull);

      state = tracker.downloading(ShareDownloadSource.iCloud, 0.42);
      expect(state.phase, SharePreparePhase.downloadingFromICloud);
      expect(state.progress, closeTo(0.42, 0.001));

      state = tracker.removingMetadata();
      expect(state.phase, SharePreparePhase.removingMetadata);
      expect(state.progress, isNull);

      state = tracker.removingMetadata(fraction: 0.75);
      expect(state.phase, SharePreparePhase.removingMetadata);
      expect(state.progress, closeTo(0.75, 0.001));

      state = tracker.finishItem(1);
      expect(state.done, 1);
      expect(state.progress, isNull);
    });

    test("keeps multi-item batch progress monotonic across phases", () {
      final tracker = ShareProgressTracker(total: 2, hasMetadataStep: true);

      expect(tracker.startItem(0).progress, 0.0);
      expect(
        tracker.downloading(ShareDownloadSource.ente, 0.5).progress,
        closeTo(0.2, 0.001),
      );
      expect(
        tracker.downloading(ShareDownloadSource.ente, 1.0).progress,
        closeTo(0.4, 0.001),
      );
      final stripStart = tracker.removingMetadata();
      expect(stripStart.phase, SharePreparePhase.removingMetadata);
      expect(stripStart.progress, closeTo(0.4, 0.001));

      expect(
        tracker.removingMetadata(fraction: 0.5).progress,
        closeTo(0.45, 0.001),
      );
      expect(tracker.finishItem(1).progress, closeTo(0.5, 0.001));

      expect(tracker.startItem(1).progress, closeTo(0.5, 0.001));
      expect(
        tracker.removingMetadata(fraction: 0.5).progress,
        closeTo(0.75, 0.001),
      );
      expect(tracker.finishItem(2).progress, closeTo(1.0, 0.001));
    });

    test("tracks multi-item progress without metadata step", () {
      final tracker = ShareProgressTracker(total: 2, hasMetadataStep: false);

      expect(tracker.startItem(0).progress, 0.0);
      expect(
        tracker.downloading(ShareDownloadSource.ente, 0.5).progress,
        closeTo(0.25, 0.001),
      );
      final doneOne = tracker.finishItem(1);
      expect(doneOne.phase, SharePreparePhase.preparing);
      expect(doneOne.progress, closeTo(0.5, 0.001));
    });

    test("resets item progress when falling back from Ente to iCloud", () {
      final tracker = ShareProgressTracker(total: 2, hasMetadataStep: true);

      expect(tracker.startItem(0).progress, 0.0);
      expect(
        tracker.downloading(ShareDownloadSource.ente, 0.7).progress,
        closeTo(0.28, 0.001),
      );

      final fallbackStart = tracker.downloading(
        ShareDownloadSource.iCloud,
        0.25,
      );
      expect(fallbackStart.phase, SharePreparePhase.downloadingFromICloud);
      expect(fallbackStart.progress, closeTo(0.1, 0.001));
    });
  });

  group("resolveOriginalFile", () {
    test(
      "emits Ente progress for remote-only uncached file and ignores 0,0",
      () async {
        final file = EnteFile()
          ..uploadedFileID = 10
          ..fileSize = 200;
        final (resolved, events) = await _resolve(
          file,
          cached: false,
          getFileFromServer: (f, {onDownloadProgress}) async {
            onDownloadProgress?.call(100, 400);
            onDownloadProgress?.call(100, 0);
            onDownloadProgress?.call(0, 0);
            return File("/tmp/ente_remote.mov");
          },
        );

        expect(resolved?.path, "/tmp/ente_remote.mov");
        expect(resolved?.isTemporaryOriginCopy, isFalse);
        expect(events, [
          (ShareDownloadSource.ente, null),
          (ShareDownloadSource.ente, 0.25),
          (ShareDownloadSource.ente, 0.5),
        ]);
      },
    );

    test("skips download progress for remote-only cached file", () async {
      final (resolved, events) = await _resolve(
        EnteFile()..uploadedFileID = 11,
        cached: true,
        getFileFromServer: (f, {onDownloadProgress}) async =>
            File("/tmp/ente_cached.mov"),
      );

      expect(resolved?.path, "/tmp/ente_cached.mov");
      expect(resolved?.isTemporaryOriginCopy, isFalse);
      expect(events, isEmpty);
    });

    test(
      "uses local iOS origin copy without download progress when available",
      () async {
        final asset = _FakeIosAssetHandle(
          locallyAvailable: true,
          localOriginPath: "/tmp/pm_origin.mov",
        );
        final (resolved, events) = await _resolve(
          EnteFile()..localID = "asset-1",
          asset: asset,
        );

        expect(resolved?.path, "/tmp/pm_origin.mov");
        expect(resolved?.isTemporaryOriginCopy, isTrue);
        expect(asset.getLocalOriginCalls, 1);
        expect(asset.loadFromICloudCalls, 0);
        expect(events, isEmpty);
      },
    );

    test("uses Ente cache hit for iCloud-offloaded uploaded file", () async {
      final asset = _FakeIosAssetHandle(
        locallyAvailable: false,
        iCloudResultPath: "/tmp/icloud.mov",
      );
      final (resolved, events) = await _resolve(
        EnteFile()
          ..localID = "asset-2"
          ..uploadedFileID = 12,
        asset: asset,
        cached: true,
        getFileFromServer: (f, {onDownloadProgress}) async =>
            File("/tmp/ente_cached.mov"),
      );

      expect(resolved?.path, "/tmp/ente_cached.mov");
      expect(resolved?.isTemporaryOriginCopy, isFalse);
      expect(asset.loadFromICloudCalls, 0);
      expect(events, isEmpty);
    });

    test(
      "downloads iCloud-offloaded uploaded file from Ente when Ente succeeds",
      () async {
        final asset = _FakeIosAssetHandle(
          locallyAvailable: false,
          iCloudResultPath: "/tmp/icloud.mov",
        );
        final (resolved, events) = await _resolve(
          EnteFile()
            ..localID = "asset-3"
            ..uploadedFileID = 13,
          asset: asset,
          cached: false,
          getFileFromServer: (f, {onDownloadProgress}) async {
            onDownloadProgress?.call(50, 100);
            return File("/tmp/ente_dl.mov");
          },
        );

        expect(resolved?.path, "/tmp/ente_dl.mov");
        expect(resolved?.isTemporaryOriginCopy, isFalse);
        expect(asset.loadFromICloudCalls, 0);
        expect(events, [
          (ShareDownloadSource.ente, null),
          (ShareDownloadSource.ente, 0.5),
        ]);
      },
    );

    test(
      "falls back to iCloud with progress when Ente fails for offloaded uploaded file",
      () async {
        final asset = _FakeIosAssetHandle(
          locallyAvailable: false,
          iCloudResultPath: "/tmp/icloud_fallback.mov",
          iCloudProgressSteps: const [0.3, 0.9],
        );
        final (resolved, events) = await _resolve(
          EnteFile()
            ..localID = "asset-4"
            ..uploadedFileID = 14,
          asset: asset,
          cached: false,
          getFileFromServer: (f, {onDownloadProgress}) async =>
              throw Exception("network down"),
        );

        expect(resolved?.path, "/tmp/icloud_fallback.mov");
        expect(resolved?.isTemporaryOriginCopy, isTrue);
        expect(asset.loadFromICloudCalls, 1);
        expect(events, [
          (ShareDownloadSource.ente, null),
          (ShareDownloadSource.iCloud, null),
          (ShareDownloadSource.iCloud, 0.3),
          (ShareDownloadSource.iCloud, 0.9),
        ]);
      },
    );

    test(
      "does not fall back to iCloud if cancelled during Ente failure",
      () async {
        final asset = _FakeIosAssetHandle(
          locallyAvailable: false,
          iCloudResultPath: "/tmp/icloud.mov",
        );
        var cancelled = false;
        final (resolved, _) = await _resolve(
          EnteFile()
            ..localID = "asset-5"
            ..uploadedFileID = 15,
          asset: asset,
          cached: false,
          isCancelled: () => cancelled,
          getFileFromServer: (f, {onDownloadProgress}) async {
            cancelled = true;
            throw Exception("aborted");
          },
        );

        expect(resolved, isNull);
        expect(asset.loadFromICloudCalls, 0);
      },
    );

    test(
      "loads iCloud-offloaded non-uploaded file directly from iCloud with progress",
      () async {
        final asset = _FakeIosAssetHandle(
          locallyAvailable: false,
          iCloudResultPath: "/tmp/icloud_only.mov",
          iCloudProgressSteps: const [0.3, 0.9],
        );
        final (resolved, events) = await _resolve(
          EnteFile()..localID = "asset-6",
          asset: asset,
        );

        expect(resolved?.path, "/tmp/icloud_only.mov");
        expect(resolved?.isTemporaryOriginCopy, isTrue);
        expect(asset.loadFromICloudCalls, 1);
        expect(events, [
          (ShareDownloadSource.iCloud, null),
          (ShareDownloadSource.iCloud, 0.3),
          (ShareDownloadSource.iCloud, 0.9),
        ]);
      },
    );

    test(
      "falls back to Ente for uploaded file when fetchIosAsset throws, and returns null if not uploaded",
      () async {
        final (resolvedUploaded, _) = await _resolve(
          EnteFile()
            ..localID = "asset-7"
            ..uploadedFileID = 16,
          getIosAsset: (_) async => throw StateError("fetch asset failed"),
          cached: true,
          getFileFromServer: (f, {onDownloadProgress}) async =>
              File("/tmp/ente_fallback_1.mov"),
        );
        expect(resolvedUploaded?.path, "/tmp/ente_fallback_1.mov");
        expect(resolvedUploaded?.isTemporaryOriginCopy, isFalse);

        final (resolvedLocalOnly, _) = await _resolve(
          EnteFile()..localID = "asset-8",
          getIosAsset: (_) async => throw StateError("fetch asset failed"),
        );
        expect(resolvedLocalOnly, isNull);
      },
    );

    test(
      "falls back to Ente for uploaded file when isLocallyAvailable throws",
      () async {
        final (resolved, _) = await _resolve(
          EnteFile()
            ..localID = "asset-9"
            ..uploadedFileID = 17,
          asset: _FakeIosAssetHandle(
            locallyAvailable: true,
            throwOnAvailability: true,
          ),
          cached: true,
          getFileFromServer: (f, {onDownloadProgress}) async =>
              File("/tmp/ente_fallback_2.mov"),
        );

        expect(resolved?.path, "/tmp/ente_fallback_2.mov");
        expect(resolved?.isTemporaryOriginCopy, isFalse);
      },
    );

    test(
      "falls back to Ente for uploaded file when getLocalOriginPath throws",
      () async {
        final (resolved, _) = await _resolve(
          EnteFile()
            ..localID = "asset-10"
            ..uploadedFileID = 18,
          asset: _FakeIosAssetHandle(
            locallyAvailable: true,
            throwOnLocalOrigin: true,
          ),
          cached: true,
          getFileFromServer: (f, {onDownloadProgress}) async =>
              File("/tmp/ente_fallback_3.mov"),
        );

        expect(resolved?.path, "/tmp/ente_fallback_3.mov");
        expect(resolved?.isTemporaryOriginCopy, isFalse);
      },
    );

    test(
      "returns null without rethrowing when loadFromICloud throws",
      () async {
        final asset = _FakeIosAssetHandle(
          locallyAvailable: false,
          throwOnICloud: true,
        );
        final (resolved, _) = await _resolve(
          EnteFile()..localID = "asset-11",
          asset: asset,
        );

        expect(resolved, isNull);
        expect(asset.loadFromICloudCalls, 1);
      },
    );

    test(
      "returns null without rethrowing when getFileFromServer throws for remote-only file",
      () async {
        final (resolved, _) = await _resolve(
          EnteFile()..uploadedFileID = 19,
          cached: false,
          getFileFromServer: (f, {onDownloadProgress}) async =>
              throw StateError("cache write failed"),
        );

        expect(resolved, isNull);
      },
    );

    test(
      "deletes temporary iOS origin copy if cancelled during getLocalOriginPath",
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          "share_prepare_cancel_",
        );
        addTearDown(() async {
          if (tempDir.existsSync()) await tempDir.delete(recursive: true);
        });
        final tempFile = File("${tempDir.path}/origin.mov")
          ..writeAsBytesSync(const [1, 2, 3]);
        var cancelled = false;
        final asset = _FakeIosAssetHandle(
          locallyAvailable: true,
          onGetLocalOrigin: () async {
            cancelled = true;
            return tempFile.path;
          },
        );

        final (resolved, _) = await _resolve(
          EnteFile()..localID = "asset-12",
          asset: asset,
          isCancelled: () => cancelled,
        );

        expect(resolved, isNull);
        expect(tempFile.existsSync(), isFalse);
      },
    );
  });

  group("resolveOriginalFilesBatch", () {
    test(
      "resolves multiple files concurrently while preserving order and progress",
      () async {
        final files = List.generate(5, (i) => EnteFile()..uploadedFileID = i);
        final completers = List.generate(5, (_) => Completer<void>());
        var active = 0;
        var peakActive = 0;
        final updates = <SharePrepareProgress>[];

        final future = resolveOriginalFilesBatch(
          files,
          concurrency: 3,
          onProgress: updates.add,
          isCancelled: () => false,
          resolveFile: (file, {onDownloadProgress, isCancelled}) async {
            final idx = file.uploadedFileID!;
            active++;
            if (active > peakActive) peakActive = active;
            onDownloadProgress?.call(ShareDownloadSource.ente, 0.5);
            await completers[idx].future;
            active--;
            return ResolvedOriginalFile(path: "/tmp/file_$idx.mov");
          },
        );

        await Future<void>.delayed(Duration.zero);
        expect(peakActive, 3);
        // Complete in reverse order for the first 3 workers.
        completers[2].complete();
        completers[1].complete();
        completers[0].complete();
        await Future<void>.delayed(Duration.zero);
        expect(peakActive, 3);
        completers[4].complete();
        completers[3].complete();

        final result = await future;
        expect(result.cancelled, isFalse);
        expect(result.paths, [
          "/tmp/file_0.mov",
          "/tmp/file_1.mov",
          "/tmp/file_2.mov",
          "/tmp/file_3.mov",
          "/tmp/file_4.mov",
        ]);
        expect(updates.last.done, 5);
        expect(updates.last.progress, 1.0);
      },
    );

    test(
      "cancelling mid-batch skips remaining items and deletes temporary copies",
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          "share_batch_cancel_",
        );
        addTearDown(() async {
          if (tempDir.existsSync()) await tempDir.delete(recursive: true);
        });
        final files = List.generate(4, (i) => EnteFile()..uploadedFileID = i);
        final inFlightGate = Completer<void>();
        var cancelled = false;
        var started = 0;

        final future = resolveOriginalFilesBatch(
          files,
          concurrency: 2,
          onProgress: (_) {},
          isCancelled: () => cancelled,
          resolveFile: (file, {onDownloadProgress, isCancelled}) async {
            final idx = file.uploadedFileID!;
            started++;
            final tempFile = File("${tempDir.path}/item_$idx.mov")
              ..writeAsBytesSync(const [1, 2, 3]);
            if (idx < 2) {
              await inFlightGate.future;
            }
            return ResolvedOriginalFile(
              path: tempFile.path,
              isTemporaryOriginCopy: true,
            );
          },
        );

        await Future<void>.delayed(Duration.zero);
        cancelled = true;
        inFlightGate.complete();

        final result = await future;
        expect(result.cancelled, isTrue);
        expect(result.paths, isEmpty);
        expect(started, lessThan(4));
        expect(tempDir.listSync(), isEmpty);
      },
    );
  });
}
