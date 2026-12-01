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
      metadata: CachedMapTileMetadata.fromHttpHeaders({}),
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
  });

  testWidgets("rate-limited tiles wait for Retry-After even without an image", (
    tester,
  ) async {
    final deadline = HttpDate.format(
      DateTime.now().toUtc().add(const Duration(minutes: 2)),
    );
    for (final (i, header, body) in [
      (0, "120", <int>[]),
      (1, deadline, "Too many requests".codeUnits),
    ]) {
      send(i);
      await tester.pump();
      server.received.last.$2.complete(
        StreamedResponse(
          Stream.value(body),
          429,
          headers: {"retry-after": header},
        ),
      );
      await tester.pump();
      final delay = mapTileRetryDelay(errors[i], 0)!;
      final seconds = i == 0
          ? 120
          : HttpDate.parse(header).difference(DateTime.now()).inSeconds;
      expect(delay.inSeconds, inInclusiveRange(seconds, seconds + 1));
    }
  });

  testWidgets("a cached one-pixel tile is replaced at the same URL", (
    tester,
  ) async {
    final cache = MapTileCache(_Cache());
    final replacement = base64Decode(
      "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAD0lEQVR4nGNgaGAAIQgFAA4OAgFhGn2EAAAAAElFTkSuQmCC",
    );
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
