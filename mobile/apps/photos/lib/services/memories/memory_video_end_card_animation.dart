import "dart:math" as math;
import "dart:typed_data";

class MemoryVideoEndCardAnimation {
  MemoryVideoEndCardAnimation(List<int> photoIndices) {
    final random = _Random(7);
    _photos = _placePhotos(photoIndices, random);
    _stars = List.generate(_starCount, (_) => _Star(random));
    _hearts = [
      for (final lane in [0.0, -1.0, 1.0]) _Heart(lane, random),
    ];
    _arrivals = [for (final photo in _photos) photo.landsAt]..sort();
  }

  static const frameCount = 72;
  static const frameRate = 30;
  static const width = 1080.0;
  static const height = 1920.0;
  static const markCenterX = width / 2;
  static const markCenterY = 878.0;

  static const _starCount = 220;
  late final List<_PhotoPlacement> _photos;
  late final List<_Star> _stars;
  late final List<_Heart> _hearts;
  late final List<double> _arrivals;

  MemoryVideoEndCardFrame frame(int index) {
    final time = index / frameRate;
    final camera = _Camera(time);
    final photos =
        [
          for (var index = 0; index < _photos.length; index++)
            ?_photos[index].project(camera, index),
        ]..sort((a, b) {
          final depth = a.depth.compareTo(b.depth);
          return depth == 0 ? a.index.compareTo(b.index) : depth;
        });
    final sky = _Sky(time);
    final stars = Float32List(_starCount * 4);
    for (var index = 0; index < _stars.length; index++) {
      _stars[index].render(sky, _arrivals, stars, index * 4);
    }
    final mark = math.max(0.0, _spring(time - (_popTime - 0.1), 260, 14));
    final recoil = time >= _popTime
        ? 1.0 + 0.03 * (1.0 - _spring(time - _popTime, 200, 18))
        : 1.0;
    final wordmark = _spring(time - (_popTime + 0.32), 170, 26);
    return MemoryVideoEndCardFrame(
      stars: stars,
      photos: [for (final photo in photos) photo.photo],
      hearts: [
        for (var index = 0; index < _hearts.length; index++)
          ?_hearts[index].render(time, index),
      ],
      markScale: _singlePrecision(mark * recoil),
      markShinePosition: _sweep(
        time,
        _popTime + 0.12,
        _popTime + 0.7,
        100,
        -50,
      ),
      headlineOffsets: [
        for (var index = 0; index < 3; index++)
          _singlePrecision(
            _lerp(
              1.05,
              0,
              _spring(time - (_popTime + 0.16 + index * 0.07), 190, 24),
            ),
          ),
      ],
      wordmarkOpacity: _singlePrecision(_clampUnit(wordmark * 1.4)),
      wordmarkOffsetY: _singlePrecision(_lerp(24, 0, wordmark)),
    );
  }
}

class MemoryVideoEndCardFrame {
  const MemoryVideoEndCardFrame({
    required this.stars,
    required this.photos,
    required this.hearts,
    required this.markScale,
    required this.markShinePosition,
    required this.headlineOffsets,
    required this.wordmarkOpacity,
    required this.wordmarkOffsetY,
  });

  final Float32List stars;
  final List<MemoryVideoEndCardPhoto> photos;
  final List<MemoryVideoEndCardHeart> hearts;
  final double markScale;
  final double? markShinePosition;
  final List<double> headlineOffsets;
  final double wordmarkOpacity;
  final double wordmarkOffsetY;
}

class MemoryVideoEndCardPhoto {
  const MemoryVideoEndCardPhoto({
    required this.sourceIndex,
    required this.centerX,
    required this.centerY,
    required this.width,
    required this.height,
    required this.cornerRadius,
    required this.brightness,
    required this.sheenPosition,
  });

  final int sourceIndex;
  final double centerX;
  final double centerY;
  final double width;
  final double height;
  final double cornerRadius;
  final double brightness;
  final double? sheenPosition;
}

class MemoryVideoEndCardHeart {
  const MemoryVideoEndCardHeart({
    required this.centerX,
    required this.centerY,
    required this.scale,
    required this.rotationDegrees,
  });

  final double centerX;
  final double centerY;
  final double scale;
  final double rotationDegrees;
}

const _popTime = 0.95;
const _lastArrival = _popTime - 0.04;
const _tau = 2 * math.pi;
const _radius = MemoryVideoEndCardAnimation.width / 2;
const _perspective = 2200.0;
const _projectionY = 900.0;
const _zoomOriginY = MemoryVideoEndCardAnimation.height / 2;
const _centerX = MemoryVideoEndCardAnimation.markCenterX;
const _centerY = MemoryVideoEndCardAnimation.markCenterY;
const _smallMemorySpots = [
  (-0.55, 0.32, -0.3),
  (0.55, -0.3, -0.3),
  (0.05, -0.62, -0.35),
];

class _Random {
  _Random(this._state);

  int _state;

  double nextUnit() {
    _state = _state * 16807 % 2147483647;
    return _state / 2147483647;
  }
}

List<_PhotoPlacement> _placePhotos(List<int> indices, _Random random) {
  final count = indices.length;
  final photos = [
    _PhotoPlacement(indices.first, true, (0, 0, 1), 1),
    for (var index = 1; index < count; index++)
      _orbitPhoto(indices[index], index, count, random),
  ];
  if (count <= 4) {
    for (var index = 1; index < count; index++) {
      photos[index]
        ..position = _smallMemorySpots[index - 1]
        ..size = 0.62;
    }
  } else {
    var meanX = 0.0;
    var meanY = 0.0;
    var meanZ = 0.0;
    for (final photo in photos.skip(1)) {
      final (x, y, z) = photo.position;
      meanX += x;
      meanY += y;
      meanZ += z;
    }
    meanX /= count - 1;
    meanY /= count - 1;
    meanZ /= count - 1;
    for (final photo in photos.skip(1)) {
      final (x, y, z) = photo.position;
      photo.position = (x - meanX, y - meanY, z - meanZ);
    }
    if (count == 10) {
      final photo = photos.last;
      final (x, y, z) = photo.position;
      photo.position = (-x, y, -z);
    }
  }

  final spin = _radians(_spin(0.55));
  final sin = math.sin(spin);
  final cos = math.cos(spin);
  double angle(int index) {
    final (x, y, z) = photos[index].position;
    return (math.atan2(y, x * cos + z * sin) + 2.5 * math.pi) % _tau;
  }

  final order = [for (var index = 1; index < count; index++) index]
    ..sort((a, b) {
      final result = angle(a).compareTo(angle(b));
      return result == 0 ? a.compareTo(b) : result;
    });
  final half = (order.length + 1) ~/ 2;
  final (firstArrival, travelTime) = count <= 4 ? (0.62, 0.30) : (0.34, 0.26);
  for (var index = 0; index < order.length; index++) {
    final rank = index < half ? index * 2 : (index - half) * 2 + 1;
    final landsAt =
        firstArrival + rank * ((_lastArrival - firstArrival) / (count - 1));
    photos[order[index]]
      ..landsAt = landsAt
      ..leavesAt = landsAt - travelTime;
  }
  return photos;
}

_PhotoPlacement _orbitPhoto(
  int sourceIndex,
  int index,
  int count,
  _Random random,
) {
  final y = 1.0 - 2.0 * (index + 0.5) / count;
  final radius = math.sqrt(1.0 - y * y);
  final angle = index * 2.39996;
  final jitter = 0.85 + random.nextUnit() * 0.3;
  return _PhotoPlacement(sourceIndex, false, (
    math.cos(angle) * radius * jitter,
    y * 0.9 * jitter,
    math.sin(angle) * radius * jitter,
  ), 0.5 + random.nextUnit() * 0.25);
}

class _Camera {
  _Camera(this.time)
    : progress = _clampUnit(time / _popTime),
      pullback =
          0.5 - 0.5 * math.cos(math.pi * math.pow(_clampUnit(time / 0.8), 0.8)),
      spin = _spin(time) {
    zoom = _lerp(3, 1.05, pullback) * (1.0 + 0.12 * _cube(progress));
    spinSin = math.sin(_radians(spin));
    spinCos = math.cos(_radians(spin));
    final tilt = _radians(-10 * pullback);
    tiltSin = math.sin(tilt);
    tiltCos = math.cos(tilt);
    ringTop = _lerp(_zoomOriginY, _centerY, pullback);
  }

  final double time;
  final double pullback;
  final double progress;
  final double spin;
  late final double zoom;
  late final double spinSin;
  late final double spinCos;
  late final double tiltSin;
  late final double tiltCos;
  late final double ringTop;
}

class _PhotoPlacement {
  _PhotoPlacement(this.sourceIndex, this.hero, this.position, this.size);

  final int sourceIndex;
  final bool hero;
  (double, double, double) position;
  double size;
  double landsAt = _lastArrival;
  double leavesAt = 0.10;

  ({int index, double depth, MemoryVideoEndCardPhoto photo})? project(
    _Camera camera,
    int index,
  ) {
    if (camera.time >= landsAt) return null;
    final flight = _segment(camera.time, leavesAt, landsAt);
    final progress = hero
        ? 0.5 * flight * flight + 0.5 * _smoothstep(flight)
        : flight * flight * (1.6 - 0.6 * flight);
    final radius =
        _radius *
        (1.0 - 0.35 * (camera.progress * camera.progress)) *
        (1.0 - progress);
    final off =
        (_spin(leavesAt) - camera.spin) * _smoothstep(_clampUnit(flight * 2.2));
    final (x, y, z) = position;
    final push = hero ? 300.0 * (1.0 - progress) : 0.0;
    final baseDepth = -_radius + z * radius;
    final correction =
        (_perspective - baseDepth - push) / (_perspective - baseDepth);
    final ringTop =
        (_zoomOriginY - _projectionY) +
        camera.zoom * (camera.ringTop - _zoomOriginY);
    final rise = ringTop * (correction - 1.0) / camera.zoom;
    final yaw = _radians(hero ? off : camera.spin + off);
    final sin = math.sin(yaw);
    final cos = math.cos(yaw);
    final rotatedX = cos * (x * radius) + sin * (z * radius + push);
    final rotatedZ = -sin * (x * radius) + cos * (z * radius + push);
    final rotatedY = y * radius + rise;
    final worldY = camera.tiltCos * rotatedY - camera.tiltSin * rotatedZ;
    final worldZ =
        -_radius + camera.tiltSin * rotatedY + camera.tiltCos * rotatedZ;
    final perspective = _perspective / (_perspective - worldZ);
    final shrink = hero ? _lerp(1, 0.7, camera.pullback) : size;
    final scale =
        math.max(0.001, shrink * math.pow(1.0 - progress, 0.55) * correction) *
        camera.zoom *
        perspective;
    final cornerRadius = hero ? _lerp(0, 40, camera.pullback) : 40.0;
    final litDepth = x * camera.spinSin + z * camera.spinCos;
    final light = math.min(
      1.0,
      _lerp(0.72, 1, (litDepth + 1.0) / 2.0) + progress * 0.5,
    );
    final brightness = hero
        ? _lerp(1, light, _smoothstep(camera.pullback))
        : light;
    return (
      index: index,
      depth: worldZ,
      photo: MemoryVideoEndCardPhoto(
        sourceIndex: sourceIndex,
        centerX: _singlePrecision(
          _centerX + camera.zoom * rotatedX * perspective,
        ),
        centerY: _singlePrecision(
          _projectionY + (ringTop + camera.zoom * worldY) * perspective,
        ),
        width: _singlePrecision(360 * scale),
        height: _singlePrecision(640 * scale),
        cornerRadius: _singlePrecision(cornerRadius * scale),
        brightness: _singlePrecision(brightness),
        sheenPosition: hero ? _sweep(camera.time, 0.03, 0.52, 115, -15) : null,
      ),
    );
  }
}

class _Sky {
  _Sky(this.time)
    : warp =
          _smoothstep(_segment(time, 0.4, _popTime)) *
          (1.0 - _smoothstep(_segment(time, _popTime, _popTime + 0.7))) {
    final progress = _clampUnit((time - _popTime) / 1.3);
    final remaining = 1.0 - progress;
    ripple = -60.0 + 1500.0 * (1.0 - remaining * remaining);
    final strength = math.sin(math.pi * progress);
    rippleStrength = strength * strength;
  }

  final double time;
  final double warp;
  late final double ripple;
  late final double rippleStrength;
}

class _Star {
  _Star(_Random random) {
    final angle = random.nextUnit() * _tau;
    sin = math.sin(angle);
    cos = math.cos(angle);
    distance = 30 + math.pow(random.nextUnit(), 0.7).toDouble() * 1150;
    size = 0.7 + random.nextUnit() * 2;
    phase = random.nextUnit() * _tau;
    speed = 1.5 + random.nextUnit() * 3;
  }

  late final double sin;
  late final double cos;
  late final double distance;
  late final double size;
  late final double phase;
  late final double speed;

  void render(_Sky sky, List<double> arrivals, Float32List stars, int offset) {
    var distance = this.distance * (1.0 + 0.06 * sky.warp);
    var light = 0.0;
    if (sky.ripple > 0.0) {
      final x = (distance - sky.ripple) / 150;
      final envelope = sky.rippleStrength * math.exp(-x * x * 0.5);
      distance += 55 * x * envelope;
      light = envelope;
    }
    for (final arrival in arrivals) {
      final elapsed = sky.time - arrival;
      if (elapsed > 0 && elapsed < 0.55) {
        final x = (distance - elapsed * 1500) / 90;
        final remaining = 1.0 - elapsed / 0.55;
        final envelope = remaining * remaining * math.exp(-x * x * 0.5);
        distance += 26 * x * envelope;
        light += 0.8 * envelope;
      }
    }
    final twinkle = 0.45 + 0.55 * math.sin(sky.time * speed + phase).abs();
    final alpha = math.min(
      0.7,
      (twinkle * (0.5 + sky.warp) + light * 0.25) * 0.6,
    );
    final size = this.size * 6.5 * (1.0 + light * 0.3);
    stars[offset] = _centerX + cos * distance - size / 2;
    stars[offset + 1] = _centerY + sin * distance * 1.15 - size / 2;
    stars[offset + 2] = size;
    stars[offset + 3] = alpha;
  }
}

class _Heart {
  _Heart(double lane, _Random random) : lane = lane * 110 {
    final values = List.generate(8, (_) => random.nextUnit());
    lifetime = 1.05 + values[4] * 0.25;
    rise = 420 + values[4] * 160;
    phase = values[6] * 6;
    variation = values[7];
  }

  final double lane;
  late final double lifetime;
  late final double rise;
  late final double phase;
  late final double variation;

  MemoryVideoEndCardHeart? render(double time, int index) {
    final elapsed = time - (_popTime - 0.09 + index * 0.08);
    if (elapsed <= 0 || elapsed >= lifetime) return null;
    final progress = _clampUnit(elapsed / lifetime);
    final rise = progress * (1.0 - 0.35 * progress);
    final sway = math.sin(elapsed * 4.5 + phase) * (22.0 + variation * 18.0);
    final scale =
        (0.8 + variation * 0.7) *
        _spring(elapsed, 300, 18) *
        (1.0 - _smoothstep(_segment(progress, 0.7, 1)));
    return MemoryVideoEndCardHeart(
      centerX: _singlePrecision(
        _centerX +
            lane * math.min(elapsed * 2.2, 1) +
            sway * math.min(elapsed * 3, 1),
      ),
      centerY: _singlePrecision(_centerY - 40 - rise * this.rise),
      scale: _singlePrecision(scale),
      rotationDegrees: _singlePrecision(math.sin(elapsed * 5.5 + phase) * 12),
    );
  }
}

double _clampUnit(double value) => value.clamp(0.0, 1.0);

double _segment(double time, double start, double end) =>
    _clampUnit((time - start) / (end - start));

double _lerp(double start, double end, double progress) =>
    start + (end - start) * progress;

double _smoothstep(double value) => value * value * (3.0 - 2.0 * value);

double _cube(double value) => value * value * value;

double _radians(double degrees) => degrees * (math.pi / 180);

double _spin(double time) =>
    -18 * time - 40 * _cube(_clampUnit(time / _popTime));

double _spring(double time, double stiffness, double damping) {
  if (time <= 0) return 0;
  final frequency = math.sqrt(stiffness);
  final ratio = damping / (2.0 * frequency);
  if (ratio < 1.0) {
    final damped = frequency * math.sqrt(1.0 - ratio * ratio);
    final phase = damped * time;
    return 1.0 -
        math.exp(-ratio * frequency * time) *
            (math.cos(phase) + ratio * frequency / damped * math.sin(phase));
  }
  return 1.0 - math.exp(-frequency * time) * (1.0 + frequency * time);
}

double? _sweep(double time, double start, double end, double from, double to) {
  final progress = _segment(time, start, end);
  return progress > 0 && progress < 1
      ? _singlePrecision(_lerp(from, to, progress))
      : null;
}

final _float32 = Float32List(1);

double _singlePrecision(double value) {
  _float32[0] = value;
  return _float32[0];
}
