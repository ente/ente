import 'package:material_ui/material_ui.dart';

double capCodeWidgetTextScaleForIOS(double textScaleFactor) {
  return textScaleFactor > 2.0 ? 2.0 : textScaleFactor;
}

class CodeCardMetrics {
  const CodeCardMetrics({
    required this.contentPadding,
    required this.rowGap,
    required this.headerGap,
    required this.avatarSize,
    required this.codeRowGap,
    required this.nextColumnMaxWidthFraction,
  });

  final EdgeInsets contentPadding;
  final double rowGap;
  final double headerGap;
  final double avatarSize;
  final double codeRowGap;
  final double nextColumnMaxWidthFraction;
}

CodeCardMetrics resolveCodeCardMetrics({
  required double availableWidth,
  required bool isDesktop,
  required bool isCompactMode,
  required bool showLargeIcons,
}) {
  final bool isNarrow = availableWidth < 260;

  final double innerHorizontal;
  if (isNarrow) {
    innerHorizontal = 12;
  } else if (availableWidth < 300 || isCompactMode) {
    innerHorizontal = 16;
  } else {
    innerHorizontal = 24;
  }

  final double innerVertical = isCompactMode ? 12 : (isNarrow ? 16 : 20);
  final double rowGap = isCompactMode ? 8 : (isNarrow ? 12 : 18);
  final double headerGap = isNarrow ? 10 : 14;

  double avatarSize;
  if (isCompactMode) {
    avatarSize = showLargeIcons ? (isDesktop ? 40 : 36) : (isDesktop ? 32 : 28);
  } else if (isDesktop) {
    avatarSize = showLargeIcons ? 56 : 48;
  } else {
    avatarSize = showLargeIcons ? 48 : 32;
  }
  if (isNarrow) {
    avatarSize = avatarSize.clamp(24, isCompactMode ? 28 : 32);
  }

  return CodeCardMetrics(
    contentPadding: EdgeInsets.symmetric(
      horizontal: innerHorizontal,
      vertical: innerVertical,
    ),
    rowGap: rowGap,
    headerGap: headerGap,
    avatarSize: avatarSize,
    codeRowGap: isNarrow ? 8 : 12,
    nextColumnMaxWidthFraction: isNarrow ? 0.38 : 0.42,
  );
}
