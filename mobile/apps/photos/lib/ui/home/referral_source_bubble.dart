import "dart:io";
import "dart:math" as math;

import "package:ente_base/models/accounts.dart";
import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/material.dart";
import "package:photos/service_locator.dart";
import "package:photos/src/rust/third_party/ente_frb_lib/accounts.dart"
    show sourceChoiceValue;

enum ReferralSource {
  friend(SourceChoice.friend),
  socialMedia(SourceChoice.socialMedia),
  search(SourceChoice.search),
  appStore(SourceChoice.appStore),
  other(null);

  const ReferralSource(this.choice);

  final SourceChoice? choice;

  String? get value {
    final choice = this.choice;
    return choice == null ? null : sourceChoiceValue(choice: choice);
  }

  String label(StringsLocalizations strings) {
    return switch (this) {
      friend => strings.hearUsWhereFriend,
      socialMedia => strings.hearUsWhereSocialMedia,
      search => strings.hearUsWhereSearch,
      appStore => _storeName ?? strings.hearUsWhereAppStore,
      other => strings.hearUsWhereOther,
    };
  }

  static String? get _storeName {
    if (Platform.isIOS) return "App Store";
    if (!Platform.isAndroid) return null;
    if (updateService.isFDroidFlavor()) return "F-Droid";
    if (updateService.isPlayStoreFlavor()) return "Play Store";
    return null;
  }
}

class ReferralSourceBubble extends StatelessWidget {
  const ReferralSourceBubble({
    super.key,
    required this.selected,
    required this.onSelected,
    required this.otherController,
    required this.otherFocusNode,
    required this.otherTapGroup,
    required this.onOtherSubmitted,
  });

  final ReferralSource? selected;
  final ValueChanged<ReferralSource> onSelected;
  final TextEditingController otherController;
  final FocusNode otherFocusNode;
  final Object otherTapGroup;
  final VoidCallback onOtherSubmitted;

  static const double tailHeight = 16;
  static const double _tailSize = 26;
  static const double _tailRadius = 5;
  static const double _otherButtonSize = 38;
  static const int _maxOtherLength = 100;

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
              const SizedBox(height: Spacing.xl),
              Wrap(
                spacing: Spacing.sm,
                runSpacing: Spacing.sm,
                children: [
                  for (final source in ReferralSource.values)
                    _SourceChip(
                      key: ValueKey("referralSource_${source.name}"),
                      label: source.label(strings),
                      isSelected: source == selected,
                      onTap: () => onSelected(source),
                    ),
                ],
              ),
              if (selected == ReferralSource.other) ...[
                const SizedBox(height: Spacing.xl),
                _buildOtherField(strings),
              ],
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

  Widget _buildOtherField(StringsLocalizations strings) {
    return Row(
      children: [
        Expanded(
          child: TextInputComponent(
            key: const ValueKey("referralSourceOtherField"),
            controller: otherController,
            focusNode: otherFocusNode,
            groupId: otherTapGroup,
            hintText: strings.hearUsWhereOtherHint,
            maxLength: _maxOtherLength,
            autocorrect: false,
            textCapitalization: TextCapitalization.sentences,
            textInputAction: TextInputAction.done,
            onSubmit: (_) => onOtherSubmitted(),
          ),
        ),
        const SizedBox(width: Spacing.xs),
        ListenableBuilder(
          listenable: otherController,
          builder: (context, _) {
            final hasText = otherController.text.trim().isNotEmpty;
            return IconButtonComponent(
              key: const ValueKey("referralSourceOtherSubmit"),
              variant: IconButtonComponentVariant.green,
              size: _otherButtonSize,
              shouldSurfaceExecutionStates: false,
              tooltip: strings.done,
              icon: const HugeIcon(icon: HugeIcons.strokeRoundedTick02),
              onTap: hasText ? onOtherSubmitted : null,
            );
          },
        ),
      ],
    );
  }
}

class _SourceChip extends StatelessWidget {
  const _SourceChip({
    super.key,
    required this.label,
    required this.isSelected,
    required this.onTap,
  });

  final String label;
  final bool isSelected;
  final VoidCallback onTap;

  static const double _borderWidth = 1.5;
  static const double _labelLineHeight = 18;

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    return Semantics(
      button: true,
      selected: isSelected,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedContainer(
          duration: Motion.quick,
          padding: const EdgeInsets.symmetric(
            horizontal: Spacing.lg,
            vertical: 9,
          ),
          decoration: ShapeDecoration(
            color: isSelected ? colors.primary : colors.fillLight,
            shape: StadiumBorder(
              side: BorderSide(
                color: isSelected ? colors.primary : colors.strokeFaint,
                width: _borderWidth,
              ),
            ),
          ),
          child: Text(
            label,
            style: TextStyles.body.copyWith(
              height: _labelLineHeight / TextStyles.body.fontSize!,
              color: isSelected ? colors.specialWhite : colors.textBase,
            ),
          ),
        ),
      ),
    );
  }
}
