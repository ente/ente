import 'package:ente_components/ente_components.dart';
import 'package:material_ui/material_ui.dart';

enum RoundedButtonType { primary, secondary, primaryInverse, secondaryInverse }

class RoundedButton extends StatelessWidget {
  final String label;
  final VoidCallback? onPressed;
  final double? width;
  final RoundedButtonType type;

  const RoundedButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.width,
    this.type = RoundedButtonType.primary,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    final (backgroundColor, textColor) = switch (type) {
      RoundedButtonType.primary => (colors.primary, colors.specialWhite),
      RoundedButtonType.secondary => (colors.primaryLight, colors.textBase),
      RoundedButtonType.primaryInverse => (colors.specialWhite, colors.primary),
      RoundedButtonType.secondaryInverse => (
        colors.specialWhiteOverlay,
        colors.specialWhite,
      ),
    };

    return GestureDetector(
      onTap: onPressed,
      child: Container(
        width: width,
        height: 56,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 18),
        decoration: ShapeDecoration(
          color: backgroundColor,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
          ),
        ),
        child: Center(
          child: Text(
            label,
            style: TextStyles.body.copyWith(
              color: textColor,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );
  }
}
