import "package:dio/dio.dart";
import "package:ente_cast/ente_cast.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter_test/flutter_test.dart";
import "package:material_ui/material_ui.dart";
import "package:package_info_plus/package_info_plus.dart";
import "package:photos/ente_theme_data.dart";
import "package:photos/gateways/cast/cast_gateway.dart";
import "package:photos/models/collection/collection.dart";
import "package:photos/service_locator.dart";
import "package:photos/src/rust/api/cast_api.dart";
import "package:photos/ui/cast/cast.dart";
import "package:shared_preferences/shared_preferences.dart";

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({
      "remote_flags": '{"castUrl":"https://cast.example.com"}',
    });
    final preferences = await SharedPreferences.getInstance();
    ServiceLocator.instance.init(
      preferences,
      Dio(),
      Dio(),
      Dio(),
      PackageInfo(
        appName: "Photos",
        packageName: "photos",
        version: "1.0.0",
        buildNumber: "1",
      ),
    );
    await localSettings.setInternalUserDisabled(true);
    expect(flagService.internalUser, isFalse);
  });

  testWidgets(
    "Cast lists existing sessions alongside pairing without a rollout flag",
    (tester) async {
      final gateway = _FakeCastGateway()
        ..sessions = [
          CastSession(
            collectionId: 42,
            deviceId: "device",
            deviceIp: "127.0.0.1",
            deviceName: "Living room",
            lastUsedAt: DateTime.now().microsecondsSinceEpoch,
          ),
        ];
      await _pumpCastButton(tester, gateway);
      await tester.tap(find.text("Cast"));
      await tester.pumpAndSettle();

      expect(gateway.listCount, 1);
      expect(find.textContaining("Living room"), findsOneWidget);
      expect(find.text("Auto pair"), findsOneWidget);
      expect(find.text("Pair using code"), findsOneWidget);
    },
  );

  testWidgets("a failed session lookup can be retried before pairing by code", (
    tester,
  ) async {
    final gateway = _FakeCastGateway();
    await _pumpCastButton(tester, gateway);
    await tester.tap(find.text("Cast"));
    await tester.pumpAndSettle();
    expect(find.text("Error"), findsOneWidget);
    expect(find.text("Pair using code"), findsNothing);

    await tester.tap(find.text("OK"));
    await tester.pumpAndSettle();
    gateway.sessions = [];
    await tester.tap(find.text("Cast"));
    await tester.pumpAndSettle();
    await tester.tap(find.text("Pair using code"));
    await tester.pumpAndSettle();
    expect(find.textContaining("https://cast.example.com"), findsOneWidget);
    await tester.enterText(find.byType(TextField), "ABC123");
    await tester.tap(find.text("Pair"));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(gateway.pairings, [("ABC123", 42)]);
    expect(find.text("Error"), findsOneWidget);
    await tester.tap(find.text("OK"));
    await tester.pumpAndSettle();
  });
}

Future<void> _pumpCastButton(WidgetTester tester, CastGateway gateway) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: lightThemeData,
      localizationsDelegates: StringsLocalizations.localizationsDelegates,
      supportedLocales: StringsLocalizations.supportedLocales,
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showCastSheet(
              context,
              _FakeCollection(),
              gateway: gateway,
              transport: _FakeCastService(),
            ),
            child: const Text("Cast"),
          ),
        ),
      ),
    ),
  );
}

class _FakeCastGateway extends Fake implements CastGateway {
  List<CastSession>? sessions;
  int listCount = 0;
  final pairings = <(String, int)>[];

  @override
  Future<List<CastSession>> getAllCastSessions() async {
    listCount++;
    return sessions ?? (throw StateError("failed"));
  }

  @override
  Future<String?> pair(String code, int collectionID) async {
    pairings.add((code, collectionID));
    throw StateError("failed");
  }
}

class _FakeCastService extends Fake implements CastService {
  @override
  bool get isSupported => true;
}

class _FakeCollection extends Fake implements Collection {
  @override
  int get id => 42;
}
