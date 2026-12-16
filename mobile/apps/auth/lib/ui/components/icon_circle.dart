import 'package:ente_components/ente_components.dart';
import 'package:material_ui/material_ui.dart';

class IconCircle extends StatelessWidget {
  const IconCircle({
    super.key,
    required this.size,
    required this.background,
    required this.child,
    this.inset = 0,
    this.edgeColor,
  });

  final double size;
  final Color background;
  final Color? edgeColor;

  // Keep the background from peeking through the antialiased edge.
  final double inset;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final needsRing =
        Theme.of(context).brightness == Brightness.dark &&
        (edgeColor ?? background).computeLuminance() < 0.04;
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
