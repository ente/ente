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
  });

  final bool locallyAvailable;
  final String? localOriginPath;
  final String? iCloudResultPath;
  final List<double> iCloudProgressSteps;
  final bool throwOnAvailability;
  final bool throwOnLocalOrigin;
  final bool throwOnICloud;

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

void main() {
  group("ShareProgressTracker", () {
    test("tracks single-item download and metadata removal phases", () {
      final tracker = ShareProgressTracker(total: 1, hasMetadataStep: true);

      var state = tracker.startItem(0);
      expect(state.phase, SharePreparePhase.preparing);
      expect(state.progress, isNull);
      expect(state.itemPercent, isNull);

      state = tracker.downloading(ShareDownloadSource.iCloud, null);
      expect(state.phase, SharePreparePhase.downloadingFromICloud);
      expect(state.progress, isNull);
      expect(state.itemPercent, isNull);

      state = tracker.downloading(ShareDownloadSource.iCloud, 0.42);
      expect(state.phase, SharePreparePhase.downloadingFromICloud);
      expect(state.progress, closeTo(0.42, 0.001));
      expect(state.itemPercent, 42);

      state = tracker.removingMetadata();
      expect(state.phase, SharePreparePhase.removingMetadata);
      expect(state.progress, isNull);
      expect(state.itemPercent, isNull);

      state = tracker.removingMetadata(fraction: 0.75);
      expect(state.phase, SharePreparePhase.removingMetadata);
      expect(state.progress, closeTo(0.75, 0.001));
      expect(state.itemPercent, 75);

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
      // Transitioning to removingMetadata keeps bar at 0.4 instead of dropping.
      final stripStart = tracker.removingMetadata();
      expect(stripStart.phase, SharePreparePhase.removingMetadata);
      expect(stripStart.progress, closeTo(0.4, 0.001));
      expect(stripStart.itemPercent, isNull);

      expect(
        tracker.removingMetadata(fraction: 0.5).progress,
        closeTo(0.45, 0.001),
      );
      expect(tracker.finishItem(1).progress, closeTo(0.5, 0.001));

      // Second item is local (no download phase): strip spans the full item slice.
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
  });

  group("resolveOriginalFile", () {
    test(
      "emits Ente progress for remote-only uncached file and ignores 0,0",
      () async {
        final file = EnteFile()
          ..uploadedFileID = 10
          ..fileSize = 200;
        final events = <(ShareDownloadSource, double?)>[];

        final resolved = await resolveOriginalFile(
          file,
          onDownloadProgress: (source, progress) =>
              events.add((source, progress)),
          deps: ShareOriginalFileDeps(
            isIOS: true,
            isFileCached: (_) async => false,
            getFileFromServer: (f, {onDownloadProgress}) async {
              onDownloadProgress?.call(100, 400);
              onDownloadProgress?.call(100, 0);
              onDownloadProgress?.call(0, 0);
              return File("/tmp/ente_remote.mov");
            },
          ),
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
      final file = EnteFile()..uploadedFileID = 11;
      final events = <(ShareDownloadSource, double?)>[];

      final resolved = await resolveOriginalFile(
        file,
        onDownloadProgress: (source, progress) =>
            events.add((source, progress)),
        deps: ShareOriginalFileDeps(
          isIOS: true,
          isFileCached: (_) async => true,
          getFileFromServer: (f, {onDownloadProgress}) async =>
              File("/tmp/ente_cached.mov"),
        ),
      );

      expect(resolved?.path, "/tmp/ente_cached.mov");
      expect(resolved?.isTemporaryOriginCopy, isFalse);
      expect(events, isEmpty);
    });

    test(
      "uses local iOS origin copy without download progress when available",
      () async {
        final file = EnteFile()..localID = "asset-1";
        final asset = _FakeIosAssetHandle(
          locallyAvailable: true,
          localOriginPath: "/tmp/pm_origin.mov",
        );
        final events = <(ShareDownloadSource, double?)>[];

        final resolved = await resolveOriginalFile(
          file,
          onDownloadProgress: (source, progress) =>
              events.add((source, progress)),
          deps: ShareOriginalFileDeps(
            isIOS: true,
            getIosAsset: (_) async => asset,
          ),
        );

        expect(resolved?.path, "/tmp/pm_origin.mov");
        expect(resolved?.isTemporaryOriginCopy, isTrue);
        expect(asset.getLocalOriginCalls, 1);
        expect(asset.loadFromICloudCalls, 0);
        expect(events, isEmpty);
      },
    );

    test("uses Ente cache hit for iCloud-offloaded uploaded file", () async {
      final file = EnteFile()
        ..localID = "asset-2"
        ..uploadedFileID = 12;
      final asset = _FakeIosAssetHandle(
        locallyAvailable: false,
        iCloudResultPath: "/tmp/icloud.mov",
      );
      final events = <(ShareDownloadSource, double?)>[];

      final resolved = await resolveOriginalFile(
        file,
        onDownloadProgress: (source, progress) =>
            events.add((source, progress)),
        deps: ShareOriginalFileDeps(
          isIOS: true,
          getIosAsset: (_) async => asset,
          isFileCached: (_) async => true,
          getFileFromServer: (f, {onDownloadProgress}) async =>
              File("/tmp/ente_cached.mov"),
        ),
      );

      expect(resolved?.path, "/tmp/ente_cached.mov");
      expect(resolved?.isTemporaryOriginCopy, isFalse);
      expect(asset.loadFromICloudCalls, 0);
      expect(events, isEmpty);
    });

    test(
      "downloads iCloud-offloaded uploaded file from Ente when Ente succeeds",
      () async {
        final file = EnteFile()
          ..localID = "asset-3"
          ..uploadedFileID = 13;
        final asset = _FakeIosAssetHandle(
          locallyAvailable: false,
          iCloudResultPath: "/tmp/icloud.mov",
        );
        final events = <(ShareDownloadSource, double?)>[];

        final resolved = await resolveOriginalFile(
          file,
          onDownloadProgress: (source, progress) =>
              events.add((source, progress)),
          deps: ShareOriginalFileDeps(
            isIOS: true,
            getIosAsset: (_) async => asset,
            isFileCached: (_) async => false,
            getFileFromServer: (f, {onDownloadProgress}) async {
              onDownloadProgress?.call(50, 100);
              return File("/tmp/ente_dl.mov");
            },
          ),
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
        final file = EnteFile()
          ..localID = "asset-4"
          ..uploadedFileID = 14;
        final asset = _FakeIosAssetHandle(
          locallyAvailable: false,
          iCloudResultPath: "/tmp/icloud_fallback.mov",
          iCloudProgressSteps: const [0.3, 0.9],
        );
        final events = <(ShareDownloadSource, double?)>[];

        final resolved = await resolveOriginalFile(
          file,
          onDownloadProgress: (source, progress) =>
              events.add((source, progress)),
          deps: ShareOriginalFileDeps(
            isIOS: true,
            getIosAsset: (_) async => asset,
            isFileCached: (_) async => false,
            getFileFromServer: (f, {onDownloadProgress}) async =>
                throw Exception("network down"),
          ),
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
        final file = EnteFile()
          ..localID = "asset-5"
          ..uploadedFileID = 15;
        final asset = _FakeIosAssetHandle(
          locallyAvailable: false,
          iCloudResultPath: "/tmp/icloud.mov",
        );
        var cancelled = false;

        final resolved = await resolveOriginalFile(
          file,
          isCancelled: () => cancelled,
          deps: ShareOriginalFileDeps(
            isIOS: true,
            getIosAsset: (_) async => asset,
            isFileCached: (_) async => false,
            getFileFromServer: (f, {onDownloadProgress}) async {
              cancelled = true;
              throw Exception("aborted");
            },
          ),
        );

        expect(resolved, isNull);
        expect(asset.loadFromICloudCalls, 0);
      },
    );

    test(
      "loads iCloud-offloaded non-uploaded file directly from iCloud with progress",
      () async {
        final file = EnteFile()..localID = "asset-6";
        final asset = _FakeIosAssetHandle(
          locallyAvailable: false,
          iCloudResultPath: "/tmp/icloud_only.mov",
          iCloudProgressSteps: const [0.3, 0.9],
        );
        final events = <(ShareDownloadSource, double?)>[];

        final resolved = await resolveOriginalFile(
          file,
          onDownloadProgress: (source, progress) =>
              events.add((source, progress)),
          deps: ShareOriginalFileDeps(
            isIOS: true,
            getIosAsset: (_) async => asset,
          ),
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
        final uploaded = EnteFile()
          ..localID = "asset-7"
          ..uploadedFileID = 16;
        final localOnly = EnteFile()..localID = "asset-8";

        final resolvedUploaded = await resolveOriginalFile(
          uploaded,
          deps: ShareOriginalFileDeps(
            isIOS: true,
            getIosAsset: (_) async => throw StateError("fetch asset failed"),
            isFileCached: (_) async => true,
            getFileFromServer: (f, {onDownloadProgress}) async =>
                File("/tmp/ente_fallback_1.mov"),
          ),
        );
        expect(resolvedUploaded?.path, "/tmp/ente_fallback_1.mov");
        expect(resolvedUploaded?.isTemporaryOriginCopy, isFalse);

        final resolvedLocalOnly = await resolveOriginalFile(
          localOnly,
          deps: ShareOriginalFileDeps(
            isIOS: true,
            getIosAsset: (_) async => throw StateError("fetch asset failed"),
          ),
        );
        expect(resolvedLocalOnly, isNull);
      },
    );

    test(
      "falls back to Ente for uploaded file when isLocallyAvailable throws",
      () async {
        final uploaded = EnteFile()
          ..localID = "asset-9"
          ..uploadedFileID = 17;
        final asset = _FakeIosAssetHandle(
          locallyAvailable: true,
          throwOnAvailability: true,
        );

        final resolved = await resolveOriginalFile(
          uploaded,
          deps: ShareOriginalFileDeps(
            isIOS: true,
            getIosAsset: (_) async => asset,
            isFileCached: (_) async => true,
            getFileFromServer: (f, {onDownloadProgress}) async =>
                File("/tmp/ente_fallback_2.mov"),
          ),
        );

        expect(resolved?.path, "/tmp/ente_fallback_2.mov");
        expect(resolved?.isTemporaryOriginCopy, isFalse);
      },
    );

    test(
      "falls back to Ente for uploaded file when getLocalOriginPath throws",
      () async {
        final uploaded = EnteFile()
          ..localID = "asset-10"
          ..uploadedFileID = 18;
        final asset = _FakeIosAssetHandle(
          locallyAvailable: true,
          throwOnLocalOrigin: true,
        );

        final resolved = await resolveOriginalFile(
          uploaded,
          deps: ShareOriginalFileDeps(
            isIOS: true,
            getIosAsset: (_) async => asset,
            isFileCached: (_) async => true,
            getFileFromServer: (f, {onDownloadProgress}) async =>
                File("/tmp/ente_fallback_3.mov"),
          ),
        );

        expect(resolved?.path, "/tmp/ente_fallback_3.mov");
        expect(resolved?.isTemporaryOriginCopy, isFalse);
      },
    );

    test(
      "returns null without rethrowing when loadFromICloud throws",
      () async {
        final localOnly = EnteFile()..localID = "asset-11";
        final asset = _FakeIosAssetHandle(
          locallyAvailable: false,
          throwOnICloud: true,
        );

        final resolved = await resolveOriginalFile(
          localOnly,
          deps: ShareOriginalFileDeps(
            isIOS: true,
            getIosAsset: (_) async => asset,
          ),
        );

        expect(resolved, isNull);
        expect(asset.loadFromICloudCalls, 1);
      },
    );

    test(
      "returns null without rethrowing when getFileFromServer throws for remote-only file",
      () async {
        final remoteOnly = EnteFile()..uploadedFileID = 19;

        final resolved = await resolveOriginalFile(
          remoteOnly,
          deps: ShareOriginalFileDeps(
            isIOS: true,
            isFileCached: (_) async => false,
            getFileFromServer: (f, {onDownloadProgress}) async =>
                throw StateError("cache write failed"),
          ),
        );

        expect(resolved, isNull);
      },
    );
  });
}
