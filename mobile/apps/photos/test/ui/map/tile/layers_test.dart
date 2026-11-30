import "dart:async";
import "dart:typed_data";

import "package:flutter_map/flutter_map.dart";
import "package:flutter_test/flutter_test.dart";
import "package:http/http.dart";
import "package:photos/ui/map/tile/layers.dart";

class _Server extends BaseClient {
  final received = <(Uri, Completer<StreamedResponse>)>[];

  @override
  Future<StreamedResponse> send(BaseRequest request) {
    final response = Completer<StreamedResponse>();
    received.add((request.url, response));
    (request as Abortable).abortTrigger?.then((_) {
      if (!response.isCompleted) {
        response.completeError(RequestAbortedException(request.url));
      }
    });
    return response.future;
  }
}

class _Cache implements MapCachingProvider {
  @override
  bool get isSupported => true;

  @override
  Future<CachedMapTile?> getTile(String url) async => (
    bytes: url == "empty" ? TileProvider.transparentImage : Uint8List(40),
    metadata: CachedMapTileMetadata(
      staleAt: DateTime(2100),
      lastModified: null,
      etag: null,
    ),
  );

  @override
  Future<void> putTile({
    required String url,
    required CachedMapTileMetadata metadata,
    Uint8List? bytes,
  }) async {}
}

void main() {
  late _Server server;
  late MapTileClient client;
  late Map<int, Object> errors;

  void send(int i, [Future<void>? cancel]) => unawaited(
    client
        .send(
          AbortableRequest(
            "GET",
            Uri.parse("https://tiles.test/$i.png"),
            abortTrigger: cancel,
          ),
        )
        .then((response) => response.stream.drain<void>())
        .catchError((Object error) => errors[i] = error),
  );

  setUp(() {
    server = _Server();
    client = MapTileClient(server);
    errors = {};
  });

  testWidgets("sends six tiles at a time and skips a cancelled one", (
    tester,
  ) async {
    final cancel = Completer<void>();
    for (var i = 0; i < 6; i++) {
      send(i);
    }
    send(6, cancel.future);
    send(7);
    await tester.pump();
    expect(server.received, hasLength(6));

    cancel.complete();
    await tester.pump();
    expect(errors[6], isA<RequestAbortedException>());
    expect(server.received, hasLength(6));

    server.received.first.$2.complete(StreamedResponse(Stream.value([0]), 200));
    await tester.pump();
    expect(server.received, hasLength(7));
    expect(server.received.last.$1.path, "/7.png");

    await tester.pump(const Duration(seconds: 15));
  });

  testWidgets("a one-pixel tile is refused", (tester) async {
    send(0);
    await tester.pump();
    server.received.single.$2.complete(
      StreamedResponse(Stream.value(TileProvider.transparentImage), 200),
    );
    await tester.pump();

    expect(errors[0], isA<ClientException>());

    await tester.pump(const Duration(seconds: 15));
  });

  test("a cached one-pixel tile is fetched again", () async {
    final cache = MapTileCache(_Cache());
    expect(await cache.getTile("empty"), isNull);
    expect((await cache.getTile("filled"))?.bytes, hasLength(40));
  });

  testWidgets("a stalled tile fails and frees its place", (tester) async {
    for (var i = 0; i < 7; i++) {
      send(i);
    }
    await tester.pump();
    expect(server.received, hasLength(6));

    await tester.pump(const Duration(seconds: 15));

    expect(errors.keys, [0, 1, 2, 3, 4, 5]);
    expect(errors.values, everyElement(isNot(isA<RequestAbortedException>())));
    expect(server.received.last.$1.path, "/6.png");

    await tester.pump(const Duration(seconds: 15));
  });
}
