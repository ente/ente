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

  test('a transparent cutout stays visible inside a dark tile or disc', () {
    for (final round in [true, false]) {
      final fit = websiteIconFitForPixels(
        _pixels((x, y) {
          if (round && !_disc(x, y, 32)) return _transparent;
          return _inset(x, y, 20) ? _transparent : _black;
        }),
      );
      expect(fit.background.toARGB32(), _white);
      expect(fit.scale, 1);
    }
  });

  test('a large glyph crossing a colored tile rim keeps its corners', () {
    for (final ink in [_white, _black]) {
      final fit = websiteIconFitForPixels(
        _pixels((x, y) => _inset(x, y, 6) ? ink : _green),
      );
      expect(fit.background.toARGB32(), _green);
      expect(fit.scale * 25.5 * 1.4142 / 32, inInclusiveRange(0.85, 0.87));
    }
  });

  test('a round badge with transparent margins keeps its full size', () {
    final fit = websiteIconFitForPixels(
      _pixels((x, y) {
        if (!_disc(x, y, 30)) return _transparent;
        return _inset(x, y, 22) ? _white : _green;
      }),
    );
    expect(fit.scale, 1);
    expect(fit.background.toARGB32(), _green);
  });

  test('white artwork on transparency gets a contrasting background', () {
    final fit = websiteIconFitForPixels(
      _pixels((x, y) => _inset(x, y, 18) ? _white : _transparent),
    );
    expect(fit.background.computeLuminance(), lessThan(0.2));
    expect(fit.scale, 1);
  });

  test('a disc on a white square hides the square corners', () {
    final fit = websiteIconFitForPixels(
      _pixels((x, y) => _disc(x, y, 32) ? _black : _white),
    );
    expect(fit.scale, 1);
    expect(fit.edgeColor?.toARGB32(), _black);
  });

  test('a transparent square with rounded corners still fits', () {
    final fit = websiteIconFitForPixels(
      _pixels(
        (x, y) => _inset(x, y, 3) && !_inset(x, y, 16) ? _green : _transparent,
      ),
    );
    expect(fit.scale, lessThan(0.75));
  });

  test('a white tile with a transparent symbol keeps a dark cutout', () {
    final fit = websiteIconFitForPixels(
      _pixels((x, y) => _inset(x, y, 20) ? _transparent : _white),
    );
    expect(fit.background.computeLuminance(), lessThan(0.2));
    expect(fit.edgeColor?.toARGB32(), _white);
    expect(fit.scale, 1);
  });

  test('a gradient tile fills the circle', () {
    final fit = websiteIconFitForPixels(
      _pixels((x, y) => 0xFF0000FF | (x * 3) << 16),
    );
    expect(fit.scale, 1);
  });
}

bool _disc(int x, int y, int radius) {
  final dx = x + 0.5 - 32;
  final dy = y + 0.5 - 32;
  return dx * dx + dy * dy <= radius * radius;
}

bool _inset(int x, int y, int margin) =>
    x >= margin && x < 64 - margin && y >= margin && y < 64 - margin;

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
