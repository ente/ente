import 'package:ente_auth/ui/utils/icon_utils.dart';
import 'package:ente_auth/utils/totp_util.dart';
import 'package:ente_components/ente_components.dart';
import 'package:figma_squircle/figma_squircle.dart';
import 'package:material_ui/material_ui.dart';

class CustomIconWidget extends StatelessWidget {
  final String iconData;
  final String? iconSrc;

  CustomIconWidget({super.key, required this.iconData, this.iconSrc});

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    return SizedBox(
      height: 90,
      width: 90,
      child: Stack(
        children: [
          Container(
            width: 80,
            height: 80,
            decoration: ShapeDecoration(
              shape: SmoothRectangleBorder(
                side: BorderSide(width: 1.5, color: colors.primaryStroke),
                borderRadius: SmoothBorderRadius(
                  cornerRadius: 15.5,
                  cornerSmoothing: 1.0,
                ),
              ),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: FittedBox(
              fit: BoxFit.contain,
              child: IconUtils.instance.getIcon(
                context,
                safeDecode(iconData).trim(),
                width: 50,
                iconSrc: iconSrc,
              ),
            ),
          ),
          _getEditIcon(colors),
        ],
      ),
    );
  }

  Widget _getEditIcon(ColorTokens colors) {
    return Positioned(
      left: 60,
      top: 60,
      child: Center(
        child: Container(
          height: 28,
          width: 28,
          decoration: ShapeDecoration(
            color: colors.fillLight,
            shadows: Shadows.soft,
            shape: SmoothRectangleBorder(
              borderRadius: SmoothBorderRadius(
                cornerRadius: 8,
                cornerSmoothing: 1.0,
              ),
            ),
          ),
          child: Icon(Icons.edit, size: 16, color: colors.textBase),
        ),
      ),
    );
  }
}
