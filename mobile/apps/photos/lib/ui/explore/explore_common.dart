import "dart:math" as math;

import "package:flutter/widgets.dart";

/// The prototype is drawn on a 390 point wide phone. Every screen of the
/// Explore flow is laid out in those points and scaled to the real screen.
const double kExploreW = 390;
const double kExploreH = 844;

const Color kExploreGreen = Color(0xFF1AC435);
const Color kExploreButtonGreen = Color(0xFF1DB954);
const Color kExploreInk = Color(0xFF1B1B1B);
const Color kExploreCream = Color(0xFFF8F7F2);
const Color kExplorePrint = Color(0xFFFDFCF8);

TextStyle exploreOutfit(
  double size,
  FontWeight weight,
  Color color, {
  double? line,
  double spacing = 0,
}) {
  return TextStyle(
    fontFamily: "Outfit",
    package: "ente_components",
    fontSize: size,
    fontWeight: weight,
    color: color,
    height: line == null ? null : line / size,
    letterSpacing: spacing,
    decoration: TextDecoration.none,
  );
}

TextStyle exploreInter(
  double size,
  FontWeight weight,
  Color color, {
  double? line,
}) {
  return TextStyle(
    fontFamily: "Inter",
    fontSize: size,
    fontWeight: weight,
    color: color,
    height: line == null ? null : line / size,
    decoration: TextDecoration.none,
  );
}

TextStyle exploreHand(double size, Color color, {double? line}) {
  return TextStyle(
    fontFamily: "Gochi Hand",
    package: "ente_components",
    fontSize: size,
    fontWeight: FontWeight.w400,
    color: color,
    height: line == null ? null : line / size,
    letterSpacing: 0.5,
    decoration: TextDecoration.none,
  );
}

/// One photo of the person's own library, as the flow uses it.
class ExplorePhoto {
  const ExplorePhoto({
    required this.small,
    required this.large,
    required this.aspect,
    this.focus = const Alignment(0, -0.2),
    this.faces = const [],
  });

  /// For tiles, prints and strips.
  final ImageProvider small;

  /// For anything that fills the screen.
  final ImageProvider large;

  /// Width over height.
  final double aspect;

  /// Where the photo is cropped from when it has to fill another shape.
  final Alignment focus;

  /// Where the faces in the photo are, as parts of its width and height.
  final List<Rect> faces;
}

/// Everything the flow shows once the library has been looked through.
class ExploreData {
  const ExploreData({
    required this.pool,
    required this.place,
    required this.person,
  });

  /// A wide mix of photos for the analysing screen and the closing card.
  final List<ExplorePhoto> pool;

  /// The photos of the first part of the memory.
  final List<ExplorePhoto> place;

  /// The photos of one person, chosen by the app.
  final List<ExplorePhoto> person;
}

/// Lays its child out on a 390 point wide page that is as tall as the screen
/// allows, and scales the page to the screen.
class ExploreFrame extends StatelessWidget {
  const ExploreFrame({required this.builder, this.color, super.key});

  final Widget Function(BuildContext context, double height) builder;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        final scale = box.maxWidth / kExploreW;
        final height = box.maxHeight / scale;
        return ColoredBox(
          color: color ?? const Color(0x00000000),
          child: ClipRect(
            child: FittedBox(
              fit: BoxFit.fill,
              child: SizedBox(
                width: kExploreW,
                height: height,
                child: MediaQuery.withNoTextScaling(
                  child: Directionality(
                    textDirection: TextDirection.ltr,
                    child: builder(context, height),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// A photo that fills its box.
class ExploreCover extends StatelessWidget {
  const ExploreCover(
    this.image, {
    this.focus = Alignment.center,
    this.opacity = 1,
    super.key,
  });

  final ImageProvider image;
  final Alignment focus;

  /// Fades the photo itself, which costs far less than fading a layer.
  final double opacity;

  @override
  Widget build(BuildContext context) {
    return Image(
      image: image,
      fit: BoxFit.cover,
      alignment: focus,
      gaplessPlayback: true,
      opacity: opacity >= 1 ? null : AlwaysStoppedAnimation(opacity),
      filterQuality: FilterQuality.low,
      errorBuilder: (_, _, _) => const ColoredBox(color: Color(0xFFE9E7DF)),
    );
  }
}

/// A plain pill button, as on the prototype's screens.
class ExploreButton extends StatefulWidget {
  const ExploreButton({
    required this.label,
    required this.onTap,
    required this.color,
    required this.textColor,
    this.height = 52,
    this.radius = 999,
    this.style,
    this.padding = const EdgeInsets.symmetric(horizontal: 20),
    super.key,
  });

  final String label;
  final VoidCallback onTap;
  final Color color;
  final Color textColor;
  final double height;
  final double radius;
  final TextStyle? style;
  final EdgeInsets padding;

  @override
  State<ExploreButton> createState() => _ExploreButtonState();
}

class _ExploreButtonState extends State<ExploreButton> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => setState(() => _down = true),
      onTapCancel: () => setState(() => _down = false),
      onTapUp: (_) => setState(() => _down = false),
      onTap: widget.onTap,
      child: AnimatedScale(
        scale: _down ? 0.98 : 1,
        duration: const Duration(milliseconds: 150),
        child: Container(
          height: widget.height,
          padding: widget.padding,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: widget.color,
            borderRadius: BorderRadius.circular(
              math.min(widget.radius, widget.height / 2),
            ),
          ),
          child: Text(
            widget.label,
            maxLines: 1,
            style:
                widget.style ??
                exploreInter(16, FontWeight.w600, widget.textColor),
          ),
        ),
      ),
    );
  }
}

/// The curves the prototype uses.
const Cubic kExploreExpo = Cubic(0.16, 1, 0.3, 1);
const Cubic kExploreSettle = Cubic(0.5, 0, 0.2, 1);
const Cubic kExploreGrow = Cubic(0.6, 0, 0.15, 1);
const Cubic kExploreOut = Cubic(0.2, 0.8, 0.2, 1);

double exploreClamp(double v) => v < 0 ? 0 : (v > 1 ? 1 : v);

double exploreLerp(double a, double b, double t) => a + (b - a) * t;

double exploreSmooth(double v) {
  final u = exploreClamp(v);
  return u * u * (3 - 2 * u);
}

/// Progress of something that starts at [start] and lasts [length], both in
/// milliseconds, at time [now].
double exploreAt(double now, double start, double length) {
  if (length <= 0) return now >= start ? 1 : 0;
  return exploreClamp((now - start) / length);
}
