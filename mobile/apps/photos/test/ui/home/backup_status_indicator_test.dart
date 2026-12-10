import "dart:async";
import "dart:convert";
import "dart:io";

import "package:dio/dio.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/material.dart";
import "package:flutter/services.dart";
import "package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart"
    show ExternalLibrary;
import "package:flutter_svg/flutter_svg.dart";
import "package:flutter_test/flutter_test.dart";
import "package:photos/core/configuration.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/ente_theme_data.dart";
import "package:photos/events/backup_updated_event.dart";
import "package:photos/events/collection_updated_event.dart";
import "package:photos/events/file_uploaded_event.dart";
import "package:photos/events/files_updated_event.dart";
import "package:photos/events/local_photos_updated_event.dart";
import "package:photos/events/sync_status_update_event.dart";
import "package:photos/models/backup/backup_item.dart";
import "package:photos/models/backup/backup_item_status.dart";
import "package:photos/models/backup/backup_items_change.dart";
import "package:photos/models/collection/collection.dart";
import "package:photos/models/file/file.dart";
import "package:photos/module/upload/service/file_uploader.dart";
import "package:photos/services/collections_service.dart";
import "package:photos/src/rust/frb_generated.dart";
import "package:photos/ui/home/backup_status_indicator.dart";
import "package:photos/ui/home/status_bar_widget.dart";

import "../account/accounts_test_support.dart";

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final branding = find.byWidgetPredicate(
    (widget) =>
        widget is SvgPicture &&
        widget.bytesLoader == const SvgAssetLoader("assets/ente-branding.svg"),
  );

  setUpAll(() async {
    await initializeAccountsTest(FakeAccountsClient());
    await Configuration.instance.setUserID(1);
  });

  Future<void> showHeader(
    WidgetTester tester, {
    bool largeText = false,
    Locale? locale,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: largeText ? darkThemeData : lightThemeData,
        localizationsDelegates: StringsLocalizations.localizationsDelegates,
        supportedLocales: StringsLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            disableAnimations: largeText,
            textScaler: TextScaler.linear(largeText ? 3 : 1),
          ),
          child: Localizations.override(
            context: context,
            locale: locale,
            child: child,
          ),
        ),
        home: const Scaffold(
          body: SizedBox(width: 320, child: StatusBarWidget()),
        ),
      ),
    );
  }

  Future<void> send(WidgetTester tester, Object event) async {
    Bus.instance.fire(event);
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 550));
  }

  BackupUpdatedEvent uploadStarted() => BackupUpdatedEvent(
    BackupItemsChange(
      upserts: {
        "next": BackupItem(
          status: BackupItemStatus.uploading,
          file: EnteFile(),
          collectionID: 1,
        ),
      },
    ),
  );

  testWidgets("a new backup cancels the previous completion timer", (
    tester,
  ) async {
    await showHeader(tester);
    await send(
      tester,
      SyncStatusUpdate(SyncStatus.completedBackup, completed: 4),
    );
    expect(find.text("All memories preserved"), findsOneWidget);
    await send(
      tester,
      SyncStatusUpdate(SyncStatus.preparingForUpload, total: 2),
    );
    await tester.pump(const Duration(seconds: 3));
    expect(find.text("Encrypting backup..."), findsOneWidget);
    await send(tester, uploadStarted());
    expect(find.text("Preserving your memories"), findsOneWidget);
    await send(
      tester,
      SyncStatusUpdate(SyncStatus.completedBackup, wasStopped: true),
    );
    expect(find.text("Sync stopped"), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(branding, findsOneWidget);
  });

  testWidgets("a paused backup holds its progress until an upload resumes", (
    tester,
  ) async {
    final uploader = FileUploader.instance;
    final interrupted = _InterruptedUpload();
    FileUploader.instance = interrupted;
    addTearDown(() => FileUploader.instance = uploader);
    const channel = MethodChannel("dev.fluttercommunity.plus/connectivity");
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final connectivity = Completer<List<String>>();
    var reconnecting = false;
    var network = "none";
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => reconnecting ? connectivity.future : [network],
    );
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await showHeader(tester);
    await send(
      tester,
      SyncStatusUpdate(SyncStatus.paused, reason: "Waiting for network..."),
    );
    expect(find.byIcon(Icons.pause_rounded), findsOneWidget);
    expect(
      tester.getSemantics(find.bySemanticsLabel("Waiting for network...")),
      isSemantics(isButton: true, hasTapAction: true, value: ""),
    );
    await send(
      tester,
      SyncStatusUpdate(SyncStatus.inProgress, completed: 1, total: 2),
    );
    await send(tester, SyncStatusUpdate(SyncStatus.completedBackup));
    expect(
      tester.getSemantics(find.bySemanticsLabel("No internet connection")),
      isSemantics(value: "50%"),
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await showHeader(tester);
    expect(
      tester.getSemantics(find.bySemanticsLabel("No internet connection")),
      isSemantics(value: "50%"),
    );
    network = "mobile";
    await send(tester, SyncStatusUpdate(SyncStatus.applyingRemoteDiff));
    await send(
      tester,
      SyncStatusUpdate(SyncStatus.preparingForUpload, total: 1),
    );
    await send(tester, SyncStatusUpdate(SyncStatus.completedBackup));
    await send(tester, SyncStatusUpdate(SyncStatus.applyingRemoteDiff));
    expect(find.text("Waiting for WiFi..."), findsOneWidget);
    double? progress() => tester
        .widget<BackupStatusIndicator>(find.byType(BackupStatusIndicator))
        .progress;
    expect(progress(), 0.5);
    await send(
      tester,
      SyncStatusUpdate(SyncStatus.preparingForUpload, total: 2),
    );
    expect(find.text("Waiting for WiFi..."), findsOneWidget);
    await send(tester, uploadStarted());
    expect(find.text("Preserving your memories"), findsOneWidget);
    expect(progress(), 0.5);
    await send(
      tester,
      SyncStatusUpdate(SyncStatus.inProgress, completed: 1, total: 2),
    );
    expect(progress(), 0.75);
    reconnecting = true;
    await send(tester, SyncStatusUpdate(SyncStatus.completedBackup));
    await send(
      tester,
      SyncStatusUpdate(SyncStatus.completedBackup, completed: 2),
    );
    connectivity.complete(["mobile"]);
    await tester.pump();
    await tester.pump();
    expect(
      tester
          .widget<BackupStatusIndicator>(find.byType(BackupStatusIndicator))
          .event
          .status,
      SyncStatus.completedBackup,
    );
    await tester.pump(const Duration(seconds: 3));
    reconnecting = false;
    for (final connection in ["wifi", "none", "mobile"]) {
      network = connection;
      interrupted.hasPendingUploads = true;
      await send(
        tester,
        SyncStatusUpdate(SyncStatus.inProgress, completed: 1, total: 2),
      );
      await send(tester, SyncStatusUpdate(SyncStatus.completedBackup));
      final reason = connection == "mobile"
          ? "Waiting for WiFi..."
          : "No internet connection";
      expect(
        tester.getSemantics(find.bySemanticsLabel(reason)),
        isSemantics(value: "50%"),
      );
      await send(tester, SyncStatusUpdate(SyncStatus.completedBackup));
      expect(progress(), 0.5);
      interrupted.hasPendingUploads = false;
      await send(tester, SyncStatusUpdate(SyncStatus.applyingRemoteDiff));
      await send(tester, SyncStatusUpdate(SyncStatus.completedBackup));
      await send(
        tester,
        SyncStatusUpdate(SyncStatus.preparingForUpload, total: 4),
      );
      await send(
        tester,
        SyncStatusUpdate(SyncStatus.inProgress, completed: 1, total: 4),
      );
      expect(progress(), 0.25);
    }
  });

  testWidgets("progress is announced for a locale without number symbols", (
    tester,
  ) async {
    await showHeader(tester, locale: const Locale("ckb"));
    await send(
      tester,
      SyncStatusUpdate(SyncStatus.inProgress, completed: 1, total: 2),
    );
    expect(
      tester.getSemantics(find.byType(BackupStatusIndicator)),
      isSemantics(value: "50%"),
    );
  });

  testWidgets("large backup captions fit inside the tappable header", (
    tester,
  ) async {
    await showHeader(tester, largeText: true);
    for (final (event, caption) in [
      (SyncStatusUpdate(SyncStatus.applyingRemoteDiff), "Syncing..."),
      (
        SyncStatusUpdate(SyncStatus.completedBackup, wasStopped: true),
        "Sync stopped",
      ),
      (
        SyncStatusUpdate(SyncStatus.preparingForUpload, total: 1),
        "Encrypting backup...",
      ),
    ]) {
      await send(tester, event);
      final label = find.text(caption);
      expect(tester.getSize(label).height, greaterThanOrEqualTo(48));
      expect(
        tester.getSize(find.byType(BackupStatusIndicator)).height,
        greaterThan(48),
      );
      expect(
        tester.getSemantics(find.bySemanticsLabel(caption)),
        isSemantics(isButton: true, hasTapAction: true),
      );
    }
  });

  final library = Platform.environment["ENTE_PHOTOS_FRB_LIBRARY"] ?? "";
  testWidgets(
    "only visible uploads get a preview and a hide removes it immediately",
    (tester) async {
      await tester.runAsync(() async {
        EntePhotosRust.dispose();
        await EntePhotosRust.init(
          externalLibrary: ExternalLibrary.open(library),
        );
      });
      await showHeader(tester, largeText: true);
      await send(
        tester,
        SyncStatusUpdate(SyncStatus.preparingForUpload, total: 3),
      );
      final collections = CollectionsService.instance.collectionIDToCollections;
      collections[1] = _Album();
      collections[2] = _Album(hidden: true);
      collections[3] = _Album(archived: true);
      addTearDown(collections.clear);
      final bytes = base64Decode(
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==",
      );
      final file = EnteFile()
        ..uploadedFileID = 42
        ..ownerID = 1;
      final image = find.descendant(
        of: find.byType(BackupStatusIndicator),
        matching: find.byType(Image),
      );
      for (final id in [2, 3, 4]) {
        await send(
          tester,
          FileUploadedEvent(file..collectionID = id, thumbnail: bytes),
        );
        expect(image, findsNothing);
      }
      await send(
        tester,
        FileUploadedEvent(file..collectionID = 1, thumbnail: bytes),
      );
      expect(image, findsOneWidget);
      const remoteDelete = EventType.deletedFromRemote;
      final other = EnteFile()
        ..uploadedFileID = file.uploadedFileID
        ..collectionID = 2;
      for (final event in [
        FileUploadedEvent(other, thumbnail: bytes),
        FilesUpdatedEvent([file], type: EventType.deletedFromDevice),
        CollectionUpdatedEvent(2, [other], "addTo"),
        CollectionUpdatedEvent(2, [file], "removeFrom", type: remoteDelete),
        LocalPhotosUpdatedEvent(
          [file],
          source: "removeFrom",
          type: remoteDelete,
        ),
      ]) {
        await send(tester, event);
        expect(image, findsOneWidget);
      }
      for (final event in [
        FileUploadedEvent(file),
        CollectionUpdatedEvent(1, [other], "moveFrom", type: remoteDelete),
        CollectionUpdatedEvent(
          2,
          [other],
          "deleteFromRemoteOnly",
          type: remoteDelete,
        ),
      ]) {
        await send(tester, event);
        expect(image, findsNothing);
        await send(tester, FileUploadedEvent(file, thumbnail: bytes));
        expect(image, findsOneWidget);
      }
      await send(tester, FilesUpdatedEvent([file], type: EventType.hide));
      expect(image, findsNothing);
      await send(
        tester,
        FileUploadedEvent(file..ownerID = 2, thumbnail: bytes),
      );
      expect(image, findsNothing);
    },
    skip: library.isEmpty,
  );
}

class _InterruptedUpload extends Fake implements FileUploader {
  @override
  bool hasPendingUploads = false;

  @override
  bool get isUploading => false;

  @override
  final allBackups = {
    "video": BackupItem(
      status: BackupItemStatus.retry,
      file: EnteFile(),
      collectionID: 1,
      error: DioException(
        requestOptions: RequestOptions(),
        error: const HandshakeException("Connection terminated"),
      ),
    ),
  };
}

class _Album extends Fake implements Collection {
  _Album({this.hidden = false, this.archived = false});
  final bool hidden;
  final bool archived;
  @override
  bool get isDeleted => false;
  @override
  bool isHidden() => hidden;
  @override
  bool isArchived() => archived;
}
