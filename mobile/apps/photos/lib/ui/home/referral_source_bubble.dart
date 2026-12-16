import "dart:math" as math;

import "package:ente_components/ente_components.dart";
import "package:ente_strings/ente_strings.dart";
import "package:material_ui/material_ui.dart";

class ReferralSourceBubble extends StatelessWidget {
  const ReferralSourceBubble({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.tapGroup,
    required this.onSubmitted,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final Object tapGroup;
  final VoidCallback onSubmitted;

  static const double tailHeight = 16;
  static const double _tailSize = 26;
  static const double _tailRadius = 5;
  static const int _maxAnswerLength = 100;

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    final strings = context.strings;
    return Stack(
      children: [
        Positioned(
          top: (_tailSize * math.sqrt2 - _tailSize) / 2,
          left: 0,
          right: 0,
          child: Center(
            child: Transform.rotate(
              angle: math.pi / 4,
              child: Container(
                width: _tailSize,
                height: _tailSize,
                decoration: BoxDecoration(
                  color: colors.fillLight,
                  borderRadius: BorderRadius.circular(_tailRadius),
                ),
              ),
            ),
          ),
        ),
        Container(
          width: double.infinity,
          margin: const EdgeInsets.only(top: tailHeight),
          padding: const EdgeInsets.symmetric(
            horizontal: Spacing.xl,
            vertical: 22,
          ),
          decoration: BoxDecoration(
            color: colors.fillLight,
            borderRadius: BorderRadius.circular(Radii.sheet),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              _buildLabel(colors, strings),
              const SizedBox(height: Spacing.lg),
              TextInputComponent(
                key: const ValueKey("referralSourceField"),
                controller: controller,
                focusNode: focusNode,
                groupId: tapGroup,
                hintText: strings.hearUsWhereOtherHint,
                maxLength: _maxAnswerLength,
                autocorrect: false,
                textCapitalization: TextCapitalization.sentences,
                textInputAction: TextInputAction.done,
                onSubmit: (_) => onSubmitted(),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildLabel(ColorTokens colors, StringsLocalizations strings) {
    final title = strings.hearUsWhereTitle;
    final optionalTitle = strings.hearUsWhereOptionalTitle;
    final style = TextStyles.bodyBold.copyWith(color: colors.textBase);
    if (!optionalTitle.startsWith(title)) {
      return Text(optionalTitle, style: style);
    }
    return Text.rich(
      TextSpan(
        text: title,
        children: [
          TextSpan(
            text: optionalTitle.substring(title.length),
            style: TextStyle(color: colors.textLighter),
          ),
        ],
      ),
      style: style,
    );
  }
}
