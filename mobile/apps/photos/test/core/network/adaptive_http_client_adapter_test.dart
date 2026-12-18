import "dart:async";
import "dart:typed_data";

import "package:dio/dio.dart";
import "package:flutter_test/flutter_test.dart";
import "package:logging/logging.dart";
import "package:photos/core/network/network.dart";

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this.onFetch);

  final Future<ResponseBody> Function(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  )
  onFetch;

  int fetchCount = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    fetchCount++;
    return onFetch(options, requestStream, cancelFuture);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  group("AdaptiveHttpClientAdapter", () {
    test(
      "falls back to IO adapter and remembers origin on HTTP/2 COMPRESSION_ERROR",
      () async {
        final http2Adapter = _FakeAdapter((options, _, _) async {
          throw DioException(
            requestOptions: options,
            error: Exception(
              "StreamException(stream id: 5): Remote end was telling us to stop. "
              "This stream was not processed and can therefore be retried (on a new connection). "
              "HTTP/2 error: Connection error: Connection is being forcefully terminated. (errorCode: 10)",
            ),
          );
        });
        final fallbackAdapter = _FakeAdapter(
          (_, _, _) async => ResponseBody.fromString("ok", 200),
        );
        final policy = Http2FallbackPolicy();
        final adapter = AdaptiveHttpClientAdapter(
          http2Adapter: http2Adapter,
          fallbackAdapter: fallbackAdapter,
          logger: Logger("test"),
          fallbackPolicy: policy,
        );

        final options = RequestOptions(
          path: "https://photos.example.com/collections/v2/diff",
          method: "GET",
        );

        final firstResponse = await adapter.fetch(options, null, null);
        expect(firstResponse.statusCode, 200);
        expect(http2Adapter.fetchCount, 1);
        expect(fallbackAdapter.fetchCount, 1);
        expect(policy.isUnsupported(options.uri), isTrue);

        // Subsequent requests to the same origin bypass HTTP/2 directly.
        final secondResponse = await adapter.fetch(options, null, null);
        expect(secondResponse.statusCode, 200);
        expect(http2Adapter.fetchCount, 1);
        expect(fallbackAdapter.fetchCount, 2);
      },
    );

    test(
      "marks origin unsupported and rethrows original error if single-subscription stream was consumed",
      () async {
        final http2Adapter = _FakeAdapter((options, requestStream, _) async {
          await requestStream!.drain<void>();
          throw Exception(
            "HTTP/2 error: Connection is being forcefully terminated. (errorCode: 10)",
          );
        });
        final fallbackAdapter = _FakeAdapter((_, requestStream, _) async {
          await requestStream!.drain<void>();
          return ResponseBody.fromString("ok", 200);
        });
        final policy = Http2FallbackPolicy();
        final adapter = AdaptiveHttpClientAdapter(
          http2Adapter: http2Adapter,
          fallbackAdapter: fallbackAdapter,
          logger: Logger("test"),
          fallbackPolicy: policy,
        );

        final options = RequestOptions(
          path: "https://photos.example.com/files/upload",
          method: "POST",
        );
        final stream = Stream<Uint8List>.value(Uint8List.fromList([1, 2, 3]));

        await expectLater(
          adapter.fetch(options, stream, null),
          throwsA(
            isA<Exception>().having(
              (e) => e.toString(),
              "message",
              contains("errorCode: 10"),
            ),
          ),
        );
        expect(policy.isUnsupported(options.uri), isTrue);
      },
    );

    test("does not fall back on unrelated errors", () async {
      final http2Adapter = _FakeAdapter((options, _, _) async {
        throw DioException(
          requestOptions: options,
          error: Exception("Some unrelated network error"),
        );
      });
      final fallbackAdapter = _FakeAdapter(
        (_, _, _) async => ResponseBody.fromString("ok", 200),
      );
      final policy = Http2FallbackPolicy();
      final adapter = AdaptiveHttpClientAdapter(
        http2Adapter: http2Adapter,
        fallbackAdapter: fallbackAdapter,
        logger: Logger("test"),
        fallbackPolicy: policy,
      );

      final options = RequestOptions(
        path: "https://photos.example.com/collections/v2/diff",
        method: "GET",
      );

      await expectLater(adapter.fetch(options, null, null), throwsException);
      expect(fallbackAdapter.fetchCount, 0);
      expect(policy.isUnsupported(options.uri), isFalse);
    });
  });
}
