import "dart:ui" as ui show ImageFilter;

import "package:ente_components/theme/theme.dart";
import "package:material_ui/material_ui.dart";

class MapFooterBlend extends StatelessWidget {
  const MapFooterBlend({super.key});

  static const height = 124.0;

  static const overlap = 44.0;

  static const _steps = 16;
  static final _lightBlur = ui.ImageFilter.blur(sigmaX: 4, sigmaY: 4);
  static final _heavyBlur = ui.ImageFilter.blur(sigmaX: 12, sigmaY: 12);

  static double _ease(double t) => t * t * t * (t * (6 * t - 15) + 10);

  static Widget _blur(
    ui.ImageFilter filter,
    List<double> stops,
    List<double> strength,
  ) => ClipRect(
    child: BackdropFilter(
      filter: filter,
      child: DecoratedBox(
        decoration: BoxDecoration(
          backgroundBlendMode: BlendMode.dstIn,
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            stops: stops,
            colors: [
              for (final s in strength) Colors.white.withValues(alpha: s),
            ],
          ),
        ),
        child: const SizedBox.expand(),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final sheet = context.componentColors.backgroundBase;
    return IgnorePointer(
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              for (var i = 0; i <= _steps; i++)
                sheet.withValues(alpha: _ease(i / _steps)),
            ],
          ),
        ),
        child: Stack(
          fit: StackFit.expand,
          children: [
            _blur(_lightBlur, const [0, 0.35, 0.7], const [0, 0.5, 1]),
            _blur(_heavyBlur, const [0.45, 1], const [0, 1]),
          ],
        ),
      ),
    );
  }
}
