import "package:dio/dio.dart";
import "package:flutter_test/flutter_test.dart";
import "package:photos/gateways/collections/collections_gateway.dart";
import "package:photos/models/api/collection/user.dart";
import "package:photos/services/collections_service.dart";

void main() {
  final calls = <RequestOptions>[];

  group("Pending share requests", () {
    final inviter = User(id: 2, email: "ivy@example.com");
    final camping = (inviter: inviter, collectionID: 10, albumName: "Camping");
    final hiking = (inviter: inviter, collectionID: 11, albumName: "Hiking");
    final service = CollectionsService.instance;
    final requests = service.pendingShareRequests;

    tearDown(service.clearPendingShareRequests);

    test("an omitted snapshot keeps requests and an empty one clears them", () {
      service.replacePendingShareRequests([camping]);
      service.replacePendingShareRequests(null);
      expect(requests.value, [camping]);

      service.replacePendingShareRequests([]);
      expect(requests.value, isEmpty);
    });

    test("empty refreshes invalidate older results without notifying", () {
      var notifications = 0;
      void onChange() => notifications++;
      requests.addListener(onChange);
      addTearDown(() => requests.removeListener(onChange));

      final earlier = service.beginShareRequestRefresh();
      service.replacePendingShareRequests([]);
      service.replacePendingShareRequests([camping], generation: earlier);
      expect(requests.value, isEmpty);
      expect(notifications, 0);

      service.replacePendingShareRequests([camping]);
      service.replacePendingShareRequests([]);
      service.replacePendingShareRequests([]);
      expect(notifications, 2);
    });

    test("a newer refresh without a snapshot keeps the earlier result", () {
      final first = service.beginShareRequestRefresh();
      final second = service.beginShareRequestRefresh();
      service.replacePendingShareRequests(null, generation: second);
      service.replacePendingShareRequests([camping], generation: first);
      expect(requests.value, [camping]);
    });

    test("refreshes can finish in order while both are in flight", () {
      final first = service.beginShareRequestRefresh();
      final second = service.beginShareRequestRefresh();
      service.replacePendingShareRequests([camping], generation: first);
      expect(requests.value, [camping]);
      service.replacePendingShareRequests([hiking], generation: second);
      expect(requests.value, [hiking]);
    });

    test("a slower refresh cannot replace a newer invitation list", () {
      final first = service.beginShareRequestRefresh();
      final second = service.beginShareRequestRefresh();
      service.replacePendingShareRequests([hiking], generation: second);
      service.replacePendingShareRequests([camping], generation: first);
      expect(requests.value, [hiking]);
    });

    test("logout clears requests", () {
      service.replacePendingShareRequests([camping]);
      final refresh = service.beginShareRequestRefresh();
      service.clearPendingShareRequests();
      service.replacePendingShareRequests([camping], generation: refresh);
      expect(requests.value, isEmpty);
    });
  });

  final dio = Dio()
    ..interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          calls.add(options);
          handler.resolve(
            Response(requestOptions: options, data: <String, dynamic>{}),
          );
        },
      ),
    );
  setUp(calls.clear);

  test("collection sync omits pending shares by default", () async {
    final gateway = CollectionsGateway(dio);
    await gateway.getAll(sinceTime: 9, source: "bg", pq: false);
    await gateway.getAll(sinceTime: 9, source: "fg", pq: true);
    expect(calls.map((call) => call.queryParameters), [
      {"sinceTime": 9, "source": "bg"},
      {"sinceTime": 9, "source": "fg", "pq": true},
    ]);
  });

  test("collection sync requests pending shares when opted in", () async {
    final gateway = CollectionsGateway(dio);
    await gateway.getAll(
      sinceTime: 9,
      source: "fg",
      pq: true,
      includePendingShares: true,
    );
    expect(calls.single.method, "GET");
    expect(calls.single.path, "/collections/v2");
    expect(calls.single.queryParameters, {
      "sinceTime": 9,
      "source": "fg",
      "pq": true,
      "includePendingShares": true,
    });
  });
}
