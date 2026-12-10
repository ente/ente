import "dart:convert";
import "dart:io";

import "package:ente_strings/ente_strings.dart";
import "package:flutter/material.dart";
import "package:flutter/services.dart";
import "package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart"
    show ExternalLibrary;
import "package:flutter_test/flutter_test.dart";
import "package:photos/core/configuration.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/ente_theme_data.dart";
import "package:photos/events/backup_preview_event.dart";
import "package:photos/events/collection_updated_event.dart";
import "package:photos/events/files_updated_event.dart";
import "package:photos/events/local_photos_updated_event.dart";
import "package:photos/events/sync_status_update_event.dart";
import "package:photos/models/backup/backup_item.dart";
import "package:photos/models/backup/backup_item_status.dart";
import "package:photos/models/file/file.dart";
import "package:photos/module/upload/service/file_uploader.dart";
import "package:photos/services/collections_service.dart";
import "package:photos/src/rust/frb_generated.dart";
import "package:photos/ui/home/backup_status_indicator.dart";
import "package:photos/ui/home/status_bar_widget.dart";

import "../account/accounts_test_support.dart";
import "../sharing/library_sharing_test_helpers.dart";

void main() {
  setUpAll(() async {
    await initializeAccountsTest(FakeAccountsClient());
    await Configuration.instance.setUserID(1);
  });

  testWidgets("a retry holds progress on Wi-Fi and cellular", (tester) async {
    final bar = _Bar(tester);
    final original = FileUploader.instance;
    FileUploader.instance = _InterruptedUpload();
    addTearDown(() => FileUploader.instance = original);
    const channel = MethodChannel("dev.fluttercommunity.plus/connectivity");
    final messenger = tester.binding.defaultBinaryMessenger;
    var transport = "wifi";
    messenger.setMockMethodCallHandler(channel, (_) async => [transport]);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await bar.show();
    await bar.status(SyncStatus.inProgress, count: (1, 2));
    await bar.status(SyncStatus.completedBackup);
    bar.check("No internet connection", "50%");
    await tester.pumpWidget(const SizedBox.shrink());
    await bar.show();
    bar.check("No internet connection", "50%");
    transport = "mobile";
    await bar.status(SyncStatus.paused);
    bar.check("Waiting for WiFi...", "50%");
    await bar.status(SyncStatus.preparingForUpload, count: (null, 2));
    bar.check("Waiting for WiFi...", "50%");
    await bar.status(SyncStatus.inProgress, progress: (1, 2));
    bar.check("Preserving your memories", "67%");
    await bar.status(SyncStatus.preparingForUpload, progress: (2, 4));
    bar.check("Preserving your memories", "60%");
  });

  final library = Platform.environment["ENTE_PHOTOS_FRB_LIBRARY"] ?? "";
  testWidgets("backup progress and preview follow the whole batch", (
    tester,
  ) async {
    await tester.runAsync(() async {
      EntePhotosRust.dispose();
      await EntePhotosRust.init(externalLibrary: ExternalLibrary.open(library));
    });
    final bar = _Bar(tester);
    await bar.show();
    final collections = CollectionsService.instance.collectionIDToCollections;
    collections[1] = librarySharingTestAlbum(1);
    addTearDown(collections.clear);
    final bytes = base64Decode(
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==",
    );
    EnteFile file(int id, [int owner = 1]) => EnteFile()
      ..uploadedFileID = 42
      ..collectionID = id
      ..ownerID = owner;
    final photo = file(1), other = file(2);
    BackupPreviewEvent preview(EnteFile file) =>
        BackupPreviewEvent(file, thumbnail: bytes);
    final image = find.byType(Image);

    await bar.status(SyncStatus.preparingForUpload, count: (null, 8));
    for (final candidate in [other, file(1, 2)]) {
      await bar.fire(preview(candidate));
      expect(image, findsNothing);
    }
    await bar.fire(preview(photo));
    await bar.status(SyncStatus.inProgress, count: (3, 4), progress: (3, 8));
    expect(bar.progress, 3 / 8);
    await bar.status(SyncStatus.preparingForUpload, progress: (4, 8));
    bar.check("Preserving your memories", "50%");
    await bar.status(SyncStatus.inProgress, count: (1, 4), progress: (5, 8));
    expect(bar.progress, 5 / 8);
    expect(image, findsOneWidget);

    const removal = EventType.deletedFromRemote;
    for (final update in [
      FilesUpdatedEvent([photo], type: EventType.deletedFromDevice),
      CollectionUpdatedEvent(2, [photo], "removeFrom", type: removal),
      LocalPhotosUpdatedEvent([photo], source: "removeFrom", type: removal),
    ]) {
      await bar.fire(update);
      expect(image, findsOneWidget);
    }
    for (final update in [
      CollectionUpdatedEvent(1, [other], "moveFrom", type: removal),
      CollectionUpdatedEvent(2, [other], "deleteFromRemoteOnly", type: removal),
      FilesUpdatedEvent([photo], type: EventType.hide),
    ]) {
      await bar.fire(preview(photo));
      expect(image, findsOneWidget);
      await bar.fire(update);
      expect(image, findsNothing);
    }
  }, skip: library.isEmpty);
}

class _Bar {
  _Bar(this.tester);
  final WidgetTester tester;
  final indicator = find.byType(BackupStatusIndicator);
  double? get progress =>
      tester.widget<BackupStatusIndicator>(indicator).progress;

  Future<void> show() => tester.pumpWidget(
    MaterialApp(
      theme: darkThemeData,
      localizationsDelegates: StringsLocalizations.localizationsDelegates,
      supportedLocales: StringsLocalizations.supportedLocales,
      home: const Scaffold(
        body: SizedBox(width: 320, child: StatusBarWidget()),
      ),
    ),
  );

  void check(String label, String value) => expect(
    tester.getSemantics(indicator),
    isSemantics(label: label, value: value),
  );

  Future<void> status(
    SyncStatus status, {
    (int?, int?)? count,
    (int, int)? progress,
  }) => fire(
    SyncStatusUpdate(
      status,
      completed: count?.$1,
      total: count?.$2,
      backupProgress: progress == null
          ? null
          : (completed: progress.$1, total: progress.$2),
    ),
  );

  Future<void> fire(Object event) async {
    Bus.instance.fire(event);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }
}

class _InterruptedUpload extends Fake implements FileUploader {
  @override
  bool get hasPendingUploads => true;
  @override
  bool get isUploading => false;
  @override
  final allBackups = {
    "retry": BackupItem(
      status: BackupItemStatus.retry,
      file: EnteFile(),
      collectionID: 1,
      error: const SocketException("Connection terminated"),
    ),
  };
}
