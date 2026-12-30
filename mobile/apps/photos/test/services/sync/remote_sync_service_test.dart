import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:photos/core/configuration.dart';
import 'package:photos/core/errors.dart';
import 'package:photos/core/event_bus.dart';
import 'package:photos/db/files_db.dart';
import 'package:photos/events/local_photos_updated_event.dart';
import 'package:photos/events/sync_status_update_event.dart';
import 'package:photos/main.dart' as app;
import 'package:photos/service_locator.dart';
import 'package:photos/services/collections_service.dart';
import 'package:photos/services/sync/local_sync_service.dart';
import 'package:photos/services/sync/remote_sync_service.dart';
import 'package:photos/services/sync/sync_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final collections = _Collections();
  final local = _LocalSync();
  final events = <SyncStatusUpdate>[];
  late RemoteSyncService remote;
  late SyncService backup;

  setUpAll(() async {
    final wasBackground = app.isProcessBg;
    app.isProcessBg = false;
    addTearDown(() => app.isProcessBg = wasBackground);
    SharedPreferences.setMockInitialValues({
      'ls.internal_user_disabled': true,
      'remote_flags': '{}',
    });
    final prefs = await SharedPreferences.getInstance();
    ServiceLocator.instance.init(
      prefs,
      Dio(),
      Dio(),
      Dio(),
      PackageInfo(
        appName: 'test',
        packageName: 'test',
        version: '1',
        buildNumber: '1',
      ),
    );
    remote = RemoteSyncService.forTesting(
      filesDB: FilesDB.instance,
      configuration: _Configuration(),
      collectionsService: collections,
    );
    remote.init(prefs);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('dev.fluttercommunity.plus/connectivity_status'),
          (_) async => null,
        );
    backup = SyncService.forTesting(local, remote);
    await backup.init(prefs);
    final subscription = Bus.instance.on<SyncStatusUpdate>().listen(events.add);
    addTearDown(subscription.cancel);
  });

  setUp(() {
    events.clear();
    local.syncAllCalls = 0;
  });

  Future<void> expectPermissionFailure(
    Future<bool> result,
    NoMediaLocationAccessError denied,
  ) async {
    expect(await result, isFalse);
    await pumpEventQueue();
    expect(events.single.status, SyncStatus.error);
    expect(events.single.error, same(denied));
  }

  test(
    'photo updates show one access error and stop a joining backup',
    () async {
      final started = Completer<void>();
      final pending = Completer<void>();
      collections.onSync = () {
        started.complete();
        return pending.future;
      };
      Bus.instance.fire(LocalPhotosUpdatedEvent([], source: 'test'));
      await started.future;
      final joined = backup.sync();
      await pumpEventQueue();
      final denied = NoMediaLocationAccessError();
      pending.completeError(denied);

      await expectPermissionFailure(joined, denied);
      expect(local.syncAllCalls, 0);
    },
  );

  test('a silent sync handles missing access and allows retry', () async {
    final denied = NoMediaLocationAccessError();
    collections.onSync = () async => throw denied;
    await expectPermissionFailure(remote.sync(silently: true), denied);

    collections.onSync = () async => throw WiFiUnavailableError();
    expect(await backup.sync(), isFalse);
    await pumpEventQueue();
    expect(events.last.status, SyncStatus.paused);
  });

  test('share approval pulls again after an in-flight sync', () async {
    final started = Completer<void>();
    final pending = Completer<void>();
    var pulls = 0;
    collections.onSync = () async {
      if (++pulls == 1) {
        started.complete();
        await pending.future;
      }
      throw Exception('remote failure');
    };

    final first = remote.sync();
    await started.future;
    final approval = remote.syncAfterShareAcceptance();
    pending.complete();
    await first;
    await approval;
    expect(pulls, 2);
  });

  test('a non-fatal remote error still lets both callers continue', () async {
    collections.onSync = () async => throw Exception('remote failure');
    final owner = remote.sync();
    final joined = remote.sync();
    expect(await owner, isTrue);
    expect(await joined, isTrue);
    await pumpEventQueue();
    expect(events, isEmpty);
  });

  test('missing access on the second remote sync stops backup', () async {
    final denied = NoMediaLocationAccessError();
    collections.onSync = () async {
      if (local.syncAllCalls == 0) throw Exception('remote failure');
      throw denied;
    };
    await expectPermissionFailure(backup.sync(), denied);
    expect(local.syncAllCalls, 1);
  });
}

class _LocalSync extends Fake implements LocalSyncService {
  int syncAllCalls = 0;

  @override
  Future<void> sync() async {}

  @override
  bool hasCompletedFirstImportOrBypassed() => true;

  @override
  Future<bool> syncAll() async {
    syncAllCalls++;
    return true;
  }
}

class _Configuration extends Fake implements Configuration {
  @override
  bool hasConfiguredAccount() => true;
}

class _Collections extends Fake implements CollectionsService {
  late Future<void> Function() onSync;

  @override
  bool hasSyncedCollections() => true;

  @override
  Future<void> sync() => onSync();
}
