import "package:flutter_test/flutter_test.dart";
import "package:photos/services/memories/memory_video_end_card_animation.dart";

void main() {
  test(
    "the final photo fills the seam and stays in front as it pulls back",
    () {
      final animation = MemoryVideoEndCardAnimation([
        9,
        0,
        1,
        2,
        3,
        4,
        5,
        6,
        7,
        8,
      ]);
      final hero = animation.frame(0).photos.last;
      expect(
        (hero.sourceIndex, hero.centerX, hero.centerY, hero.width, hero.height),
        (9, 540.0, 960.0, 1080.0, 1920.0),
      );
      expect((hero.cornerRadius, hero.brightness), (0.0, 1.0));

      for (final (index, x, y, width) in [
        (4, 540.7, 991.4, 943.0),
        (14, 709.6, 974.9, 333.0),
        (27, 545.8, 872.9, 21.0),
      ]) {
        final photo = animation.frame(index).photos.last;
        expect(photo.sourceIndex, 9, reason: "frame $index");
        expect(photo.centerX, closeTo(x, 0.1), reason: "frame $index");
        expect(photo.centerY, closeTo(y, 0.1), reason: "frame $index");
        expect(photo.width, closeTo(width, 0.51), reason: "frame $index");
      }
      expect(animation.frame(28).photos, isEmpty);
    },
  );

  test("a one-photo memory plays the full branding sequence", () {
    final animation = MemoryVideoEndCardAnimation([0]);
    expect(animation.frame(25).markScale, 0);
    expect(animation.frame(26).markScale, greaterThan(0));
    expect(animation.frame(35).hearts, hasLength(3));
    expect(animation.frame(36).markShinePosition, isNotNull);
    const frameCount = MemoryVideoEndCardAnimation.frameCount;
    final holdFrames = (1.5 * MemoryVideoEndCardAnimation.frameRate).ceil();
    for (var index = frameCount - holdFrames; index < frameCount; index++) {
      expect(animation.frame(index).wordmarkOpacity, 1, reason: "frame $index");
    }
  });

  test("star ripples use actual photo landings in chronological order", () {
    for (final (count, frame, star, opacity) in [
      (4, 16, 209, 0.379068),
      (4, 25, 209, 0.680507),
      (10, 18, 124, 0.662455),
    ]) {
      final animation = MemoryVideoEndCardAnimation(
        List.generate(count, (index) => index),
      );
      expect(
        animation.frame(frame).stars[star * 4 + 3],
        closeTo(opacity, 0.0001),
        reason: "$count photos at frame $frame",
      );
    }
  });
}
