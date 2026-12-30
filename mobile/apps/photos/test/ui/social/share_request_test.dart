import "dart:async";

import "package:dio/dio.dart";
import "package:ente_components/ente_components.dart";
import "package:ente_frb/session.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/services.dart";
import "package:flutter_test/flutter_test.dart";
import "package:material_ui/material_ui.dart";
import "package:package_info_plus/package_info_plus.dart";
import "package:photos/core/configuration.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/db/ml/db.dart";
import "package:photos/ente_theme_data.dart";
import "package:photos/events/tab_changed_event.dart";
import "package:photos/models/api/collection/user.dart";
import "package:photos/models/home_tab.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/collections_service.dart";
import "package:photos/services/entity_service.dart";
import "package:photos/services/machine_learning/face_ml/person/person_service.dart";
import "package:photos/src/rust/frb_generated.dart";
import "package:photos/ui/social/feed_screen.dart";
import "package:photos/ui/social/share_request_sheet.dart";
import "package:photos/ui/social/widgets/feed_empty_state.dart";
import "package:photos/ui/tabs/albums_tab.dart";
import "package:shared_preferences/shared_preferences.dart";

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final rust = _ShareApi();
  setUpAll(() async {
    EntePhotosRust.initMock(api: rust);
    SharedPreferences.setMockInitialValues({"remote_flags": "{}"});
    final preferences = await SharedPreferences.getInstance();
    final dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            handler.resolve(Response(requestOptions: options, data: {}));
          },
        ),
      );
    ServiceLocator.instance.init(
      preferences,
      dio,
      Dio(),
      Dio(),
      PackageInfo(
        appName: "Photos",
        packageName: "photos",
        version: "1.0.0",
        buildNumber: "1",
      ),
    );
    expect(flagService.shareRequests, isTrue);
    try {
      await Configuration.instance.init(preferences);
    } on MissingPluginException catch (_) {}
    PersonService.init(_FakeEntityService(), _FakeMLDataDB(), preferences);
  });

  final request = (
    inviter: User(id: 2, email: "ivy@example.com", label: "Ivy"),
    collectionID: 10,
    albumName: "Camping",
  );

  testWidgets("Received counts each pending album and opens Feed", (
    tester,
  ) async {
    final service = CollectionsService.instance;
    addTearDown(service.clearPendingShareRequests);
    service.replacePendingShareRequests([
      request,
      (inviter: request.inviter, collectionID: 11, albumName: "Hiking"),
    ]);
    await tester.pumpWidget(_app(const AlbumsTab()));
    await tester.pumpAndSettle();
    expect(find.text("Review in Feed"), findsNothing);
    await tester.tap(find.text("Received"));
    await tester.pumpAndSettle();
    expect(find.text("2 share requests"), findsOneWidget);
    final tabChange = Bus.instance.on<TabChangedEvent>().first;
    await tester.tap(find.text("Review in Feed"));
    await tester.pump();
    expect((await tabChange).selectedIndex, feedTabIndex);

    service.replacePendingShareRequests([request]);
    await tester.pump();
    expect(find.text("1 share request"), findsOneWidget);
    service.clearPendingShareRequests();
    await tester.pump();
    expect(find.text("Review in Feed"), findsNothing);
  });

  testWidgets("Feed hides cached invitations outside the internal trial", (
    tester,
  ) async {
    await localSettings.setInternalUserDisabled(true);
    addTearDown(() => localSettings.setInternalUserDisabled(false));
    final service = CollectionsService.instance;
    addTearDown(service.clearPendingShareRequests);
    service.replacePendingShareRequests([request]);
    await tester.pumpWidget(_app(const FeedScreen()));
    await tester.pumpAndSettle();
    expect(find.byType(FeedEmptyState), findsOneWidget);
    expect(find.byTooltip("Review"), findsNothing);
    await tester.drag(find.byType(FeedEmptyState), const Offset(0, 300));
    await tester.pump();
    expect(find.byType(RefreshProgressIndicator), findsNothing);
  });

  testWidgets("Feed highlights the album name even when it repeats a word", (
    tester,
  ) async {
    final service = CollectionsService.instance;
    addTearDown(service.clearPendingShareRequests);
    service.replacePendingShareRequests([
      (inviter: request.inviter, collectionID: 10, albumName: "album"),
    ]);
    await tester.pumpWidget(_app(const FeedScreen()));
    await tester.pumpAndSettle();

    const text = "wants to share the album “album”";
    final span = tester
        .widget<RichText>(find.text(text, findRichText: true))
        .text;
    final title = span.getSpanForPosition(
      TextPosition(offset: text.lastIndexOf("album")),
    );
    expect(title?.style?.fontWeight, FontWeight.w700);
  });

  testWidgets("Feed and review show Untitled for blank album names", (
    tester,
  ) async {
    final service = CollectionsService.instance;
    addTearDown(service.clearPendingShareRequests);
    service.replacePendingShareRequests([
      (inviter: request.inviter, collectionID: 10, albumName: ""),
      (inviter: request.inviter, collectionID: 11, albumName: "   "),
    ]);
    await tester.pumpWidget(_app(const FeedScreen()));
    await tester.pumpAndSettle();

    final rows = find.text(
      "wants to share the album “Untitled”",
      findRichText: true,
    );
    expect(rows, findsNWidgets(2));
    await tester.tap(rows.last);
    await tester.pumpAndSettle();
    expect(
      find.text("ivy@example.com wants to share the album “Untitled”."),
      findsOneWidget,
    );
  });

  testWidgets(
    "Feed can approve and reject separate albums from the same sender",
    (tester) async {
      final service = CollectionsService.instance;
      addTearDown(service.clearPendingShareRequests);
      await tester.pumpWidget(_app(const FeedScreen()));
      await tester.pumpAndSettle();
      expect(find.byType(FeedEmptyState), findsOneWidget);
      await tester.drag(find.byType(FeedEmptyState), const Offset(0, 300));
      await tester.pump();
      expect(find.byType(RefreshProgressIndicator), findsOneWidget);
      await tester.pumpAndSettle();
      service.replacePendingShareRequests([
        request,
        (inviter: request.inviter, collectionID: 11, albumName: "Hiking"),
      ]);
      await tester.pumpAndSettle();
      final camping = find.text(
        "wants to share the album “Camping”",
        findRichText: true,
      );
      final hiking = find.text(
        "wants to share the album “Hiking”",
        findRichText: true,
      );
      expect(find.byTooltip("Review"), findsNWidgets(2));
      expect(find.text("Ivy"), findsNWidgets(2));
      expect(hiking, findsOneWidget);
      await tester.tap(camping);
      await tester.pumpAndSettle();
      expect(find.text("Approve request?"), findsOneWidget);
      expect(
        find.text("ivy@example.com wants to share the album “Camping”."),
        findsOneWidget,
      );
      expect(
        find.text("Auto-accept future albums from ivy@example.com"),
        findsOneWidget,
      );
      final checkbox = find.byType(CheckboxComponent);
      expect(tester.widget<CheckboxComponent>(checkbox).selected, isFalse);
      final original = service.shareRequestSession;
      service.shareRequestSession = _Session.new;
      addTearDown(() => service.shareRequestSession = original);
      rust.failNext = true;
      await tester.tap(find.text("Approve"));
      await tester.pumpAndSettle();
      expect(service.pendingShareRequests.value, hasLength(2));
      await tester.tap(find.text("Retry"));
      await tester.pumpAndSettle();
      expect(rust.decisions.single, (2, 10, true, false));
      expect(camping, findsNothing);
      await tester.tap(hiking);
      await tester.pumpAndSettle();
      expect(
        find.text("ivy@example.com wants to share the album “Hiking”."),
        findsOneWidget,
      );
      final refresh = service.beginShareRequestRefresh();
      final pending = service.pendingShareRequests.value;
      await tester.tap(find.text("Reject"));
      await tester.pumpAndSettle();
      expect(rust.decisions.last, (2, 11, false, false));
      service.replacePendingShareRequests(pending, generation: refresh);
      await tester.pumpAndSettle();
      expect(find.byType(FeedEmptyState), findsOneWidget);
    },
  );

  final calls = <(bool, bool)>[];
  setUp(calls.clear);

  Future<void> openSheet(WidgetTester tester, {bool failOnce = false}) async {
    await tester.pumpWidget(_app(const SizedBox.shrink()));
    unawaited(
      showShareRequestSheet(
        tester.element(find.byType(Scaffold)),
        request: request,
        onRespond: (accept, future) async {
          calls.add((accept, future));
          if (failOnce && calls.length == 1) throw Exception("offline");
        },
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  testWidgets("closing discards the opt-in and sends nothing", (tester) async {
    await openSheet(tester);
    await tap(tester, find.byType(CheckboxComponent));
    await tap(tester, find.byTooltip("Close"));
    expect(calls, isEmpty);

    await openSheet(tester);
    await tap(tester, find.text("Approve"));
    expect(calls, [(true, false)]);
  });

  testWidgets("Reject ignores the future albums checkbox", (tester) async {
    await openSheet(tester);
    await tap(tester, find.byType(CheckboxComponent));
    await tap(tester, find.text("Reject"));
    expect(calls, [(false, false)]);
  });

  testWidgets("the sheet waits for a retry to finish", (tester) async {
    await tester.pumpWidget(_app(const SizedBox.shrink()));
    final retry = Completer<void>();
    var finished = false;
    final result = showShareRequestSheet(
      tester.element(find.byType(Scaffold)),
      request: request,
      onRespond: (accept, future) async {
        calls.add((accept, future));
        if (calls.length == 1) throw Exception("offline");
        await retry.future;
      },
    ).whenComplete(() => finished = true);
    await tester.pumpAndSettle();
    await tap(tester, find.text("Approve"));
    await tester.tap(find.text("Retry"));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(calls, [(true, false), (true, false)]);
    expect(finished, isFalse);
    retry.complete();
    await tester.pumpAndSettle();
    await result;
  });

  testWidgets("Retry preserves the album decision and opt-in", (tester) async {
    await openSheet(tester, failOnce: true);
    await tap(
      tester,
      find.text("Auto-accept future albums from ivy@example.com"),
    );
    await tap(tester, find.text("Approve"));
    await tap(tester, find.text("Retry"));
    expect(calls, [(true, true), (true, true)]);
  });
}

Widget _app(Widget home) => MaterialApp(
  theme: lightThemeData.copyWith(platform: TargetPlatform.android),
  localizationsDelegates: StringsLocalizations.localizationsDelegates,
  supportedLocales: StringsLocalizations.supportedLocales,
  home: Scaffold(body: home),
);

class _FakeEntityService extends Fake implements EntityService {}

class _FakeMLDataDB extends Fake implements MLDataDB {}

class _ShareApi extends Fake implements EntePhotosRustApi {
  final decisions = <(int, int, bool, bool)>[];
  bool failNext = false;

  @override
  Future<void> crateApiShareApiRespondToCollectionShareRequest({
    required Session session,
    required int inviterUserId,
    required int collectionId,
    required bool accept,
    required bool autoAcceptFuture,
  }) async {
    if (failNext) {
      failNext = false;
      throw Exception("offline");
    }
    decisions.add((inviterUserId, collectionId, accept, autoAcceptFuture));
  }
}

class _Session extends Fake implements Session {}
