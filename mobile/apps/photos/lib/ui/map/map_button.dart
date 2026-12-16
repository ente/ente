import "package:material_ui/material_ui.dart";
import "package:photos/theme/ente_theme.dart";

class MapButton extends StatelessWidget {
  final String heroTag;
  final IconData icon;
  final VoidCallback onPressed;
  final String? tooltip;
  final bool outlined;

  const MapButton({
    super.key,
    required this.icon,
    required this.onPressed,
    required this.heroTag,
    this.tooltip,
    this.outlined = false,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = getEnteColorScheme(context);
    return FloatingActionButton(
      elevation: 2,
      heroTag: heroTag,
      tooltip: tooltip,
      shape: outlined
          ? RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: colorScheme.strokeFaint),
            )
          : null,
      highlightElevation: 3,
      backgroundColor: colorScheme.backgroundElevated,
      mini: true,
      onPressed: onPressed,
      splashColor: Colors.transparent,
      child: Icon(icon, color: colorScheme.textBase),
    );
  }
}
