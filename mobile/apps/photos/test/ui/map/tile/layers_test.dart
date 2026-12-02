import "dart:async";
import "dart:convert";
import "dart:io" show HttpDate;
import "dart:typed_data";

import "package:flutter/widgets.dart";
import "package:flutter_map/flutter_map.dart";
import "package:flutter_test/flutter_test.dart";
import "package:http/http.dart";
import "package:http/testing.dart";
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
  static const url = "https://tiles.test/cached.png";
  final tiles = {
    url: (
      bytes: TileProvider.transparentImage,
      metadata: CachedMapTileMetadata.fromHttpHeaders(const {}),
    ),
  };

  @override
  bool get isSupported => true;

  @override
  Future<CachedMapTile?> getTile(String url) async => tiles[url];

  @override
  Future<void> putTile({
    required String url,
    required CachedMapTileMetadata metadata,
    Uint8List? bytes,
  }) async {
    tiles[url] = (bytes: bytes ?? tiles[url]!.bytes, metadata: metadata);
  }
}

void main() {
  final replacement = base64Decode(
    "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAD0lEQVR4nGNgaGAAIQgFAA4OAgFhGn2EAAAAAElFTkSuQmCC",
  );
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

  testWidgets("a visible tile recovers after the map is covered and reopened", (
    tester,
  ) async {
    final provider = NetworkTileProvider(
      httpClient: client,
      cachingProvider: const DisabledMapCachingProvider(),
    );
    await tester.binding.setSurfaceSize(const Size.square(128));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    Future<void> showMap(bool visible) => tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: FlutterMap(
          options: const MapOptions(initialZoom: 0),
          children: [
            TickerMode(
              enabled: visible,
              child: OSMTileLayer(tileProvider: provider),
            ),
          ],
        ),
      ),
    );

    await showMap(true);
    final url = server.received.single.$1;
    server.received.single.$2.complete(
      StreamedResponse(const Stream.empty(), 500),
    );
    await tester.pump();
    await showMap(false);
    await tester.pump(const Duration(minutes: 2));
    expect(server.received, hasLength(1));

    await showMap(true);
    server.received.last.$2.complete(
      StreamedResponse(Stream.value(TileProvider.transparentImage), 200),
    );
    await tester.pump(const Duration(seconds: 1));
    expect(server.received.map((request) => request.$1), [url, url, url]);
    server.received.last.$2.complete(
      StreamedResponse(Stream.value(replacement), 200),
    );
    await tester.pump();
    final layer = tester.widget<TileLayer>(find.byType(TileLayer));
    await tester.runAsync(
      () => precacheImage(
        provider.getImageWithCancelLoadingSupport(
          const TileCoordinates(0, 0, 0),
          layer,
          Completer<void>().future,
        ),
        tester.element(find.byType(TileLayer)),
      ),
    );
    await tester.pump();
    final images = tester.widgetList<RawImage>(find.byType(RawImage));
    expect(
      images.any((tile) => tile.image?.width == 2 && tile.image?.height == 2),
      isTrue,
    );
  });

  for (final useDate in [false, true]) {
    testWidgets(
      "Retry-After blocks other tile requests (HTTP date: $useDate)",
      (tester) async {
        var now = DateTime.now().toUtc();
        client = MapTileClient(server, () => now);
        final deadline = now.add(const Duration(minutes: 2));
        final header = useDate ? HttpDate.format(deadline) : "120";
        for (var i = 0; i < 7; i++) {
          send(i);
        }
        await tester.pump();
        server.received.first.$2.complete(
          StreamedResponse(
            Stream.value(useDate ? "Too many requests".codeUnits : <int>[]),
            429,
            headers: {"retry-after": header},
          ),
        );
        await tester.pump();
        send(7);
        await tester.pump();
        expect(server.received, hasLength(6));
        for (final i in [0, 6, 7]) {
          expect(
            mapTileRetryDelay(errors[i], 0)!.inSeconds,
            inInclusiveRange(118, 120),
          );
        }
        now = deadline;
        final retry = client.get(server.received.first.$1);
        await tester.pump();
        expect(server.received, hasLength(7));
        server.received.last.$2.complete(
          StreamedResponse(const Stream.empty(), 200),
        );
        expect((await retry).statusCode, 200);
        await tester.pump(const Duration(seconds: 15));
      },
    );
  }

  testWidgets("a cached one-pixel tile is replaced at the same URL", (
    tester,
  ) async {
    final cache = MapTileCache(_Cache());
    final provider = NetworkTileProvider(
      httpClient: MockClient((_) async => Response.bytes(replacement, 200)),
      cachingProvider: cache,
    );
    final image = provider.getImageWithCancelLoadingSupport(
      const TileCoordinates(0, 0, 0),
      TileLayer(urlTemplate: _Cache.url, tileProvider: provider),
      Completer<void>().future,
    );
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(
      () => precacheImage(image, tester.element(find.byType(SizedBox))),
    );
    expect((await cache.getTile(_Cache.url))?.bytes, replacement);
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
