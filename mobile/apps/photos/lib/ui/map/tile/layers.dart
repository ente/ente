import "dart:async";
import "dart:collection";
import "dart:io" show HttpClient, HttpDate, HttpException;
import "dart:math";
import "dart:typed_data";

import "package:ente_strings/ente_strings.dart";
import "package:flutter/material.dart";
import "package:flutter_map/flutter_map.dart";
import "package:http/http.dart";
import "package:http/io_client.dart";
import "package:photos/service_locator.dart";
import "package:photos/theme/ente_theme.dart";
import "package:photos/ui/map/tile/attribution/map_attribution.dart";
import "package:url_launcher/url_launcher.dart";
import "package:url_launcher/url_launcher_string.dart";

const _tileCacheSizeBytes = 200 * 1024 * 1024;

final _httpClient = MapTileClient();

NetworkTileProvider get _tileProvider => NetworkTileProvider(
  headers: {'User-Agent': _userAgent},
  httpClient: _httpClient,
  cachingProvider: MapTileCache(
    BuiltInMapCachingProvider.getOrCreateInstance(
      maxCacheSize: _tileCacheSizeBytes,
      overrideFreshAge: const Duration(days: 7),
    ),
  ),
);

class MapTileCache implements MapCachingProvider {
  const MapTileCache(this._inner);

  final MapCachingProvider _inner;

  @override
  bool get isSupported => _inner.isSupported;

  @override
  Future<CachedMapTile?> getTile(String url) async {
    final tile = await _inner.getTile(url);
    return tile != null && _isOnePixelPng(tile.bytes) ? null : tile;
  }

  @override
  Future<void> putTile({
    required String url,
    required CachedMapTileMetadata metadata,
    Uint8List? bytes,
  }) => _inner.putTile(url: url, metadata: metadata, bytes: bytes);
}

class MapTileClient extends BaseClient {
  MapTileClient([Client? inner])
    : _inner =
          inner ??
          IOClient(
            HttpClient()..connectionTimeout = const Duration(seconds: 10),
          );

  static const _stallLimit = Duration(seconds: 15);
  static const _maxActive = 6;

  final Client _inner;
  final _waiting = Queue<Completer<void>>();
  var _active = 0;

  @override
  Future<StreamedResponse> send(BaseRequest request) async {
    final cancelled = request is Abortable ? request.abortTrigger : null;
    if (_active < _maxActive) {
      _active++;
    } else {
      final turn = Completer<void>();
      _waiting.add(turn);
      var left = false;
      await Future.any([
        turn.future,
        if (cancelled != null)
          cancelled.then((_) => left = _waiting.remove(turn)),
      ]);
      if (left) throw RequestAbortedException(request.url);
    }
    var held = true;
    void release() {
      if (!held) return;
      held = false;
      if (_waiting.isEmpty) {
        _active--;
      } else {
        _waiting.removeFirst().complete();
      }
    }

    final stalled = Completer<void>();
    void stall() {
      if (!stalled.isCompleted) stalled.complete();
      release();
    }

    var timer = Timer(_stallLimit, stall);
    Object failure(Object error) =>
        stalled.isCompleted && error is RequestAbortedException
        ? ClientException("Tile request stalled", request.url)
        : error;
    try {
      final guarded =
          AbortableStreamedRequest(
              request.method,
              request.url,
              abortTrigger: cancelled == null
                  ? stalled.future
                  : Future.any([cancelled, stalled.future]),
            )
            ..headers.addAll(request.headers)
            ..followRedirects = request.followRedirects
            ..maxRedirects = request.maxRedirects
            ..persistentConnection = request.persistentConnection
            ..contentLength = request.contentLength;
      request.finalize().listen(
        guarded.sink.add,
        onError: guarded.sink.addError,
        onDone: guarded.sink.close,
      );
      final response = await _inner.send(guarded);
      final head = <int>[];
      return StreamedResponse(
        response.stream.transform(
          StreamTransformer.fromHandlers(
            handleData: (chunk, sink) {
              timer.cancel();
              timer = Timer(_stallLimit, stall);
              head.addAll(chunk.take(24 - head.length));
              sink.add(chunk);
            },
            handleError: (error, stackTrace, sink) {
              timer.cancel();
              release();
              sink.addError(failure(error), stackTrace);
            },
            handleDone: (sink) {
              timer.cancel();
              release();
              if (response.statusCode == 429) {
                sink.addError(_TileRateLimit(response.headers["retry-after"]));
              } else if (const {403, 404, 410}.contains(response.statusCode)) {
                sink.addError(
                  NetworkImageLoadException(
                    statusCode: response.statusCode,
                    uri: request.url,
                  ),
                );
              } else if (_isOnePixelPng(head)) {
                sink.addError(ClientException("Tile is empty", request.url));
              }
              sink.close();
            },
          ),
        ),
        response.statusCode,
        contentLength: response.contentLength,
        request: request,
        headers: response.headers,
        isRedirect: response.isRedirect,
        persistentConnection: response.persistentConnection,
        reasonPhrase: response.reasonPhrase,
      );
    } catch (error, stackTrace) {
      timer.cancel();
      release();
      Error.throwWithStackTrace(failure(error), stackTrace);
    }
  }
}

bool _isOnePixelPng(List<int> bytes) =>
    bytes.length >= 24 &&
    String.fromCharCodes(bytes, 12, 16) == "IHDR" &&
    bytes.getRange(16, 24).join() == "00010001";

final _tileAttempts = Expando<int>();
final _emptyTiles = Expando<ImageInfo>();

class _TileRateLimit implements Exception {
  const _TileRateLimit(this.retryAfter);
  final String? retryAfter;
}

Duration? mapTileRetryDelay(Object? error, int attempt) {
  if (error case NetworkImageLoadException(statusCode: 403 || 404 || 410)) {
    return null;
  }
  final backoff = const [0, 1, 2, 4, 8, 16, 30][min(attempt, 6)];
  if (error is _TileRateLimit) {
    final value = error.retryAfter ?? "";
    final seconds = int.tryParse(value);
    if (seconds != null && seconds >= 0) {
      return Duration(seconds: max(backoff, seconds));
    }
    try {
      final delay = HttpDate.parse(value).difference(DateTime.now());
      if (delay > Duration(seconds: backoff)) return delay;
    } on HttpException {
      return const Duration(seconds: 30);
    }
  }
  return Duration(seconds: backoff);
}

void _retryTile(TileImage tile, [Object? error, StackTrace? stackTrace]) {
  final attempt = _tileAttempts[tile] ?? 0;
  final delay = mapTileRetryDelay(error, attempt);
  if (delay == null) return;
  _tileAttempts[tile] = attempt + 1;
  final timer = Timer(delay, tile.load);
  if (error is _TileRateLimit) {
    unawaited(tile.cancelLoading.future.then((_) => timer.cancel()));
  }
}

Widget _retryEmptyTile(BuildContext context, Widget child, TileImage tile) {
  final image = tile.imageInfo;
  if (!tile.loadError &&
      image?.image.width == 1 &&
      !identical(image, _emptyTiles[tile])) {
    _emptyTiles[tile] = image;
    _retryTile(tile);
  }
  return child;
}

String get _userAgent {
  try {
    final version = ServiceLocator.instance.packageInfo.version;
    return "Ente Photos/$version (+https://ente.com; contact: team@ente.com)";
  } catch (_) {
    return "Ente Photos/unknown (+https://ente.com; contact: team@ente.com)";
  }
}

class MapAttributionOptions {
  final double permanentHeight;
  final BorderRadius popupBorderRadius;
  final double iconSize;

  const MapAttributionOptions({
    this.permanentHeight = 24,
    this.popupBorderRadius = const BorderRadius.all(Radius.circular(12)),
    this.iconSize = 20,
  });
}

class OSMTileLayer extends StatelessWidget {
  const OSMTileLayer({this.dark = false, super.key});

  final bool dark;

  @override
  Widget build(BuildContext context) {
    final tiles = TileLayer(
      urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
      tileProvider: _tileProvider,
      tileUpdateTransformer: TileUpdateTransformers.throttle(
        const Duration(milliseconds: 100),
      ),
      errorTileCallback: _retryTile,
      tileBuilder: _retryEmptyTile,
    );
    if (!dark) return tiles;
    return ColorFiltered(
      colorFilter: const ColorFilter.matrix([
        ...[0.458, -1.297, -0.096, 0, 249.8],
        ...[0.005, -0.857, -0.101, 0, 251.5],
        ...[-0.178, -1.206, 0.456, 0, 253.9],
        ...[-1.2, -0.96, -0.24, 2.4, 0],
      ]),
      child: tiles,
    );
  }
}

class OSMFranceTileLayer extends StatelessWidget {
  const OSMFranceTileLayer({super.key});

  @override
  Widget build(BuildContext context) {
    return TileLayer(
      urlTemplate: 'https://{s}.tile.openstreetmap.fr/hot/{z}/{x}/{y}.png',
      fallbackUrl: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
      subdomains: const ['a', 'b', 'c'],
      tileProvider: _tileProvider,
      panBuffer: 1,
    );
  }
}

class OSMTileAttributes extends StatelessWidget {
  final MapAttributionOptions options;
  final bool dark;
  const OSMTileAttributes({
    this.options = const MapAttributionOptions(),
    this.dark = false,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final textTheme = getEnteTextTheme(context).tinyBold;
    return MapAttributionWidget(
      alignment: AttributionAlignment.bottomLeft,
      showFlutterMapAttribution: false,
      permanentHeight: options.permanentHeight,
      popupBackgroundColor: getEnteColorScheme(context).backgroundElevated,
      popupBorderRadius: options.popupBorderRadius,
      iconSize: options.iconSize,
      iconColor: dark ? getEnteColorScheme(context).strokeBase : null,
      attributions: [
        TextSourceAttribution(
          context.strings.openstreetmapContributors,
          textStyle: textTheme,
          onTap: () => launchUrlString('https://openstreetmap.org/copyright'),
        ),
        TextSourceAttribution(
          'HOT Tiles',
          textStyle: textTheme,
          onTap: () => launchUrl(Uri.parse('https://www.hotosm.org/')),
        ),
      ],
    );
  }
}

class OSMFranceTileAttributes extends StatelessWidget {
  final MapAttributionOptions options;
  const OSMFranceTileAttributes({
    this.options = const MapAttributionOptions(),
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final textTheme = getEnteTextTheme(context).tinyBold;
    return MapAttributionWidget(
      alignment: AttributionAlignment.bottomLeft,
      showFlutterMapAttribution: false,
      permanentHeight: options.permanentHeight,
      popupBackgroundColor: getEnteColorScheme(context).backgroundElevated,
      popupBorderRadius: options.popupBorderRadius,
      iconSize: options.iconSize,
      attributions: [
        TextSourceAttribution(
          context.strings.openstreetmapContributors,
          textStyle: textTheme,
          onTap: () => launchUrlString('https://openstreetmap.org/copyright'),
        ),
        TextSourceAttribution(
          'HOT Tiles',
          textStyle: textTheme,
          onTap: () => launchUrl(Uri.parse('https://www.hotosm.org/')),
        ),
        TextSourceAttribution(
          context.strings.hostedAtOsmFrance,
          textStyle: textTheme,
          onTap: () => launchUrl(Uri.parse('https://www.openstreetmap.fr/')),
        ),
      ],
    );
  }
}

class MapBoxTilesLayer extends StatelessWidget {
  const MapBoxTilesLayer({super.key});

  @override
  Widget build(BuildContext context) {
    return TileLayer(
      urlTemplate:
          "https://api.mapbox.com/styles/v1/{mb_user}/{mb_style_id}/tiles/{z}/{x}/{y}?access_token={mb_token}",
      fallbackUrl: 'https://{s}.tile.openstreetmap.fr/hot/{z}/{x}/{y}.png',
      subdomains: const ['a', 'b', 'c'],
      tileProvider: _tileProvider,
      additionalOptions: const {
        "mb_token": String.fromEnvironment("mb_token"),
        "mb_style_id": String.fromEnvironment("mb_style_id"),
        "mb_user": String.fromEnvironment("mb_user"),
      },
    );
  }
}
