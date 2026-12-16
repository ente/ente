import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

/// Where a website icon sits inside its circle.
class WebsiteIconFit {
  const WebsiteIconFit({required this.background, required this.scale});

  final ui.Color background;

  /// Icon size as a fraction of the circle's diameter.
  final double scale;
}

const _size = 64;
const _center = _size / 2;
const _white = ui.Color(0xFFFFFFFF);

/// Radii below are fractions of the circle's radius.
const _rimRadius = 0.95;

/// Logos are kept within this radius so they never touch the edge.
const _safeRadius = 0.86;

Future<WebsiteIconFit> measureWebsiteIcon(Uint8List bytes) async {
  final codec = await ui.instantiateImageCodec(bytes);
  final image = (await codec.getNextFrame()).image;
  codec.dispose();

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
  final small = await picture.toImage(_size, _size);
  final data = await small.toByteData(
    format: ui.ImageByteFormat.rawStraightRgba,
  );
  picture.dispose();
  small.dispose();
  image.dispose();
  return websiteIconFitForPixels(data!.buffer.asUint8List());
}

/// Decides the fit from a 64x64 straight-alpha RGBA image.
///
/// If the artwork already covers the circle's rim, it fills the circle.
/// Otherwise it is a logo with a transparent background and goes on white.
WebsiteIconFit websiteIconFitForPixels(Uint8List rgba) {
  const samples = 96;
  final rim = <int>[];
  for (var i = 0; i < samples; i++) {
    final angle = i / samples * 2 * math.pi;
    final x = (_center * (1 + _rimRadius * math.cos(angle))).floor();
    final y = (_center * (1 + _rimRadius * math.sin(angle))).floor();
    final offset = (y * _size + x) * 4;
    if (rgba[offset + 3] >= 230) rim.add(offset);
  }

  if (rim.length < samples * 0.9) {
    return WebsiteIconFit(
      background: _white,
      scale: _scaleFor(_reach(rgba, null)),
    );
  }

  final color = [
    for (var channel = 0; channel < 3; channel++)
      _median([for (final offset in rim) rgba[offset + channel]]),
  ];
  final matching = rim.where((o) => _distance(rgba, o, color) <= 24).length;
  if (matching >= samples * 0.95) {
    // A solid tile. Extending its own color hides the edge if it must shrink.
    // The rim is one color, so anything past it is not part of the logo.
    return WebsiteIconFit(
      background: ui.Color.fromARGB(255, color[0], color[1], color[2]),
      scale: _scaleFor(_reach(rgba, color, within: _rimRadius)),
    );
  }

  const white = [255, 255, 255];
  final whiteRim = rim.where((o) => _distance(rgba, o, white) <= 20).length;
  if (whiteRim >= samples * 0.25) {
    // A logo on a white square that runs past the circle, such as Notion.
    return WebsiteIconFit(
      background: _white,
      scale: _scaleFor(_reach(rgba, white)),
    );
  }

  // A gradient, photo or ready-made circle.
  return const WebsiteIconFit(background: _white, scale: 1);
}

double _scaleFor(double reach) =>
    reach <= _safeRadius ? 1 : _safeRadius / reach;

/// Distance from the center to the farthest visible pixel, where 1 is the
/// circle's edge. Pixels close to [ignore] or past [within] do not count.
double _reach(
  Uint8List rgba,
  List<int>? ignore, {
  double within = double.infinity,
}) {
  var farthest = 0.0;
  for (var y = 0; y < _size; y++) {
    for (var x = 0; x < _size; x++) {
      final offset = (y * _size + x) * 4;
      if (rgba[offset + 3] < 128) continue;
      if (ignore != null && _distance(rgba, offset, ignore) <= 40) continue;
      final dx = x + 0.5 - _center;
      final dy = y + 0.5 - _center;
      final radius = math.sqrt(dx * dx + dy * dy) / _center;
      if (radius <= within) farthest = math.max(farthest, radius);
    }
  }
  return farthest;
}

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
