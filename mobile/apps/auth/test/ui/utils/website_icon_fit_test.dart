import 'dart:typed_data';

import 'package:ente_auth/ui/utils/website_icon_fit.dart';
import 'package:flutter_test/flutter_test.dart';

const _transparent = 0x00000000;
const _white = 0xFFFFFFFF;
const _green = 0xFF00B700;
const _black = 0xFF000000;

void main() {
  test('a solid tile fills the circle in its own color', () {
    final fit = websiteIconFitForPixels(
      _pixels((x, y) => _inset(x, y, 20) ? _white : _green),
    );
    expect(fit.background.toARGB32(), _green);
    expect(fit.scale, 1);
  });

  test('a tile shrinks when its logo would touch the edge', () {
    final fit = websiteIconFitForPixels(
      _pixels((x, y) => _inset(x, y, 11) ? _white : _green),
    );
    expect(fit.background.toARGB32(), _green);
    expect(fit.scale, inExclusiveRange(0.8, 1));
  });

  test('stray corner pixels on a tile do not shrink its logo', () {
    final fit = websiteIconFitForPixels(
      _pixels((x, y) {
        if (x < 4 && y < 4) return _black;
        return _inset(x, y, 20) ? _white : _green;
      }),
    );
    expect(fit.scale, 1);
  });

  test('a transparent logo goes on white without being clipped', () {
    final fit = websiteIconFitForPixels(
      _pixels(
        (x, y) =>
            x < 32 && y < 32 || x >= 32 && y >= 32 ? _green : _transparent,
      ),
    );
    expect(fit.background.toARGB32(), _white);
    // Its corners reach sqrt(2) from the center and must end up within 0.86.
    expect(fit.scale * 1.4142, lessThan(0.88));
  });

  test('a logo on a white square that passes the rim stays on white', () {
    final fit = websiteIconFitForPixels(
      _pixels((x, y) => x >= 14 && x < 50 ? _black : _white),
    );
    expect(fit.background.toARGB32(), _white);
    expect(fit.scale, lessThan(1));
  });

  test('a gradient tile fills the circle', () {
    final fit = websiteIconFitForPixels(
      _pixels((x, y) => 0xFF0000FF | (x * 3) << 16),
    );
    expect(fit.scale, 1);
  });
}

bool _inset(int x, int y, int margin) =>
    x >= margin && x < 64 - margin && y >= margin && y < 64 - margin;

/// A 64x64 RGBA image where [argbAt] gives the color of each pixel.
Uint8List _pixels(int Function(int x, int y) argbAt) {
  final data = Uint8List(64 * 64 * 4);
  for (var y = 0; y < 64; y++) {
    for (var x = 0; x < 64; x++) {
      final argb = argbAt(x, y);
      data.setAll((y * 64 + x) * 4, [
        (argb >> 16) & 0xff,
        (argb >> 8) & 0xff,
        argb & 0xff,
        (argb >> 24) & 0xff,
      ]);
    }
  }
  return data;
}
