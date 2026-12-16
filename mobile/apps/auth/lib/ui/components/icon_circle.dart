import 'package:ente_components/ente_components.dart';
import 'package:material_ui/material_ui.dart';

/// The circle behind every issuer icon. Near-black circles get a thin ring in
/// dark mode so they do not disappear into the card.
class IconCircle extends StatelessWidget {
  const IconCircle({
    super.key,
    required this.size,
    required this.background,
    required this.child,
    this.inset = 0,
  });

  final double size;
  final Color background;

  /// Pulls the background in so it cannot show as a pale hairline around
  /// artwork that fills the circle.
  final double inset;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final needsRing =
        Theme.of(context).brightness == Brightness.dark &&
        background.computeLuminance() < 0.04;
    return SizedBox.square(
      dimension: size,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Padding(
            padding: EdgeInsets.all(inset),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: background,
                shape: BoxShape.circle,
              ),
            ),
          ),
          ClipOval(child: Center(child: child)),
          if (needsRing)
            DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: context.componentColors.strokeDark),
              ),
            ),
        ],
      ),
    );
  }
}
