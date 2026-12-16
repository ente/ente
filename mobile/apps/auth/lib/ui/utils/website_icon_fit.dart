import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

class WebsiteIconFit {
  const WebsiteIconFit({
    required this.background,
    required this.scale,
    this.edgeColor,
  });

  final ui.Color background;
  final double scale;
  final ui.Color? edgeColor;
}

const _size = 64;
const _center = _size / 2;
const _white = ui.Color(0xFFFFFFFF);

// Both radii are relative to the circle's radius.
const _rimRadius = 0.95;
const _safeRadius = 0.86;

Future<WebsiteIconFit> measureWebsiteIcon(Uint8List bytes) async {
  final codec = await ui.instantiateImageCodec(bytes);
  final ui.Image image;
  try {
    image = (await codec.getNextFrame()).image;
  } finally {
    codec.dispose();
  }

  final ratio = _size / math.max(image.width, image.height);
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawImageRect(
    image,
    ui.Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
    ui.Rect.fromCenter(
      center: const ui.Offset(_center, _center),
      width: image.width * ratio,
      height: image.height * ratio,
    ),
    ui.Paint()..filterQuality = ui.FilterQuality.medium,
  );
  final picture = recorder.endRecording();
  final ui.Image small;
  try {
    small = await picture.toImage(_size, _size);
  } finally {
    picture.dispose();
    image.dispose();
  }
  try {
    final data = await small.toByteData(
      format: ui.ImageByteFormat.rawStraightRgba,
    );
    return websiteIconFitForPixels(Uint8List.sublistView(data!));
  } finally {
    small.dispose();
  }
}

// Expects 64x64 straight-alpha RGBA pixels.
WebsiteIconFit websiteIconFitForPixels(Uint8List rgba) {
  const white = [255, 255, 255];
  const dark = ui.Color(0xff212121);
  final border = <int>[];
  var extent = 0.0;
  var cutout = false;
  var whiteOnly = true;
  for (var y = 0; y < _size; y++) {
    for (var x = 0; x < _size; x++) {
      final offset = (y * _size + x) * 4;
      final radius = _radius(x, y);
      if (rgba[offset + 3] < 128) {
        if (radius <= _safeRadius) cutout = true;
        continue;
      }
      extent = math.max(extent, radius);
      if (_distance(rgba, offset, white) > 40) whiteOnly = false;
      if (x == 0 || y == 0 || x == _size - 1 || y == _size - 1) {
        border.add(offset);
      }
    }
  }

  // Sample inside the antialiased edge of already round artwork.
  final round = extent <= 1 + 1 / _center;
  final radius = round ? _safeRadius : _rimRadius;
  const samples = 96;
  final rim = <int>[];
  for (var i = 0; i < samples; i++) {
    final angle = i / samples * 2 * math.pi;
    final x = (_center * (1 + radius * math.cos(angle))).floor();
    final y = (_center * (1 + radius * math.sin(angle))).floor();
    final offset = (y * _size + x) * 4;
    if (rgba[offset + 3] >= 230) rim.add(offset);
  }
  if (rim.length < samples * 0.9) {
    return WebsiteIconFit(
      background: whiteOnly ? dark : _white,
      scale: _scaleFor(extent),
    );
  }

  final edge = _medianColor(rgba, rim);
  final edgeColor = ui.Color.fromARGB(255, edge[0], edge[1], edge[2]);
  if (cutout) {
    return WebsiteIconFit(
      background: edgeColor.computeLuminance() > 0.7 ? dark : _white,
      edgeColor: edgeColor,
      scale: 1,
    );
  }
  if (round) return WebsiteIconFit(background: edgeColor, scale: 1);

  // Extend only a uniform outer border. Corners may contain part of the logo.
  if (border.isNotEmpty) {
    final color = _medianColor(rgba, border);
    final matching = border
        .where((o) => _distance(rgba, o, color) <= 24)
        .length;
    if (matching >= border.length * 0.95) {
      return WebsiteIconFit(
        background: ui.Color.fromARGB(255, color[0], color[1], color[2]),
        scale: _tileScale(rgba, color),
      );
    }
  }
  final whiteRim = rim.where((o) => _distance(rgba, o, white) <= 20).length;
  if (whiteRim >= samples * 0.25) {
    return WebsiteIconFit(background: _white, scale: _tileScale(rgba, white));
  }
  return WebsiteIconFit(background: _white, edgeColor: edgeColor, scale: 1);
}

double _radius(int x, int y) {
  final dx = x + 0.5 - _center;
  final dy = y + 0.5 - _center;
  return math.sqrt(dx * dx + dy * dy) / _center;
}

double _scaleFor(double reach) =>
    reach <= _safeRadius ? 1 : _safeRadius / reach;

double _tileScale(Uint8List rgba, List<int> color) {
  var reach = 0.0;
  var crossesRim = false;
  for (var y = 0; y < _size; y++) {
    for (var x = 0; x < _size; x++) {
      final offset = (y * _size + x) * 4;
      if (rgba[offset + 3] < 128 || _distance(rgba, offset, color) <= 40) {
        continue;
      }
      final radius = _radius(x, y);
      reach = math.max(reach, radius);
      if (radius >= _safeRadius && radius <= 1) crossesRim = true;
    }
  }
  return crossesRim ? _scaleFor(reach) : 1;
}

List<int> _medianColor(Uint8List rgba, List<int> offsets) => [
  for (var channel = 0; channel < 3; channel++)
    _median([for (final offset in offsets) rgba[offset + channel]]),
];

int _distance(Uint8List rgba, int offset, List<int> color) {
  var largest = 0;
  for (var channel = 0; channel < 3; channel++) {
    largest = math.max(
      largest,
      (rgba[offset + channel] - color[channel]).abs(),
    );
  }
  return largest;
}

int _median(List<int> values) {
  values.sort();
  return values[values.length ~/ 2];
}
