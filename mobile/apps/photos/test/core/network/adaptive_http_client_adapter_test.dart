import "dart:io";
import "dart:typed_data";

import "package:dio/dio.dart";
import "package:flutter_test/flutter_test.dart";
import "package:logging/logging.dart";
import "package:photos/core/network/network.dart";

// Same texts package:http2 uses after a GOAWAY frame. Its exception types are
// not exported, so the adapter matches the message.
class _UnprocessedStreamException implements Exception {
  @override
  String toString() =>
      "StreamException(stream id: 3): Remote end was telling us to stop. "
      "This stream was not processed and can therefore be retried "
      "(on a new connection).";
}

class _TerminatedConnectionException implements Exception {
  @override
  String toString() =>
      "HTTP/2 error: Connection error: Connection is being forcefully "
      "terminated. (errorCode: 10)";
}

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter([this.error]);

  final Object? error;
  int calls = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    calls++;
    if (error != null) throw error!;
    return ResponseBody.fromString("ok", 200);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  late _FakeAdapter http2;
  late _FakeAdapter fallback;
  late AdaptiveHttpClientAdapter adapter;

  void setUpAdapter(Object http2Error) {
    http2 = _FakeAdapter(http2Error);
    fallback = _FakeAdapter();
    adapter = AdaptiveHttpClientAdapter(
      http2Adapter: http2,
      fallbackAdapter: fallback,
      logger: Logger("test"),
      fallbackPolicy: Http2FallbackPolicy(),
    );
  }

  final request = RequestOptions(
    path: "https://api.example.org/collections/v2/diff",
  );

  test("retries a refused stream over HTTP/1.1 and sticks to it", () async {
    setUpAdapter(_UnprocessedStreamException());

    final first = await adapter.fetch(request, null, null);
    expect(first.statusCode, 200);
    expect(http2.calls, 1);
    expect(fallback.calls, 1);

    await adapter.fetch(request, null, null);
    expect(http2.calls, 1, reason: "origin should skip HTTP/2 now");
    expect(fallback.calls, 2);
  });

  test("also detects the error when wrapped in a DioException", () async {
    setUpAdapter(
      DioException(
        requestOptions: request,
        error: _UnprocessedStreamException(),
      ),
    );

    final response = await adapter.fetch(request, null, null);
    expect(response.statusCode, 200);
    expect(fallback.calls, 1);
  });

  test("retries requests sent on a connection closed by GOAWAY", () async {
    setUpAdapter(_TerminatedConnectionException());

    final response = await adapter.fetch(request, null, null);
    expect(response.statusCode, 200);
    expect(fallback.calls, 1);
  });

  test("does not replay a mutation after a terminated connection", () async {
    setUpAdapter(_TerminatedConnectionException());
    final delete = RequestOptions(
      path: "https://api.example.org/comments/1",
      method: "DELETE",
    );

    await expectLater(
      adapter.fetch(delete, null, null),
      throwsA(isA<_TerminatedConnectionException>()),
    );
    expect(fallback.calls, 0);

    await adapter.fetch(delete, null, null);
    expect(http2.calls, 1, reason: "origin should skip HTTP/2 now");
    expect(fallback.calls, 1);
  });

  test("does not replay a request body, but switches the origin", () async {
    setUpAdapter(_UnprocessedStreamException());
    final body = Stream<Uint8List>.value(Uint8List.fromList([1]));

    await expectLater(
      adapter.fetch(request, body, null),
      throwsA(isA<_UnprocessedStreamException>()),
    );
    expect(fallback.calls, 0);

    await adapter.fetch(request, null, null);
    expect(http2.calls, 1);
    expect(fallback.calls, 1);
  });

  test("rethrows other errors and keeps using HTTP/2", () async {
    setUpAdapter(const SocketException("Connection reset"));

    await expectLater(
      adapter.fetch(request, null, null),
      throwsA(isA<SocketException>()),
    );
    await expectLater(
      adapter.fetch(request, null, null),
      throwsA(isA<SocketException>()),
    );
    expect(http2.calls, 2);
    expect(fallback.calls, 0);
  });
}
