import 'package:ente_components/ente_components.dart';
import 'package:material_ui/material_ui.dart';

final lightThemeData = _buildAuthTheme(Brightness.light);
final darkThemeData = _buildAuthTheme(Brightness.dark);

ThemeData _buildAuthTheme(Brightness brightness) {
  final base = ComponentTheme.themeForApp(
    ComponentApp.auth,
    brightness: brightness,
  );
  final colors = ComponentTheme.colorsForApp(
    ComponentApp.auth,
    brightness: brightness,
  );
  final cardColor = brightness == Brightness.light
      ? colors.backgroundBase
      : colors.fillLight;

  final selectedColor = WidgetStateProperty.resolveWith<Color?>((states) {
    if (states.contains(WidgetState.disabled)) return null;
    return states.contains(WidgetState.selected) ? colors.primary : null;
  });

  return base.copyWith(
    cardColor: cardColor,
    dividerTheme: DividerThemeData(color: colors.strokeFaint),
    hintColor: colors.textLighter,
    iconTheme: IconThemeData(color: colors.iconColor),
    colorScheme: base.colorScheme.copyWith(
      onPrimary: colors.specialWhite,
      secondary: colors.primaryDark,
      onSecondary: colors.specialWhite,
      onError: colors.specialWhite,
      onSurface: colors.textBase,
      surfaceContainerLowest: colors.fillDark,
      surfaceContainerLow: colors.backgroundBase,
      surfaceContainer: colors.backgroundBase,
      surfaceContainerHigh: colors.fillLight,
      surfaceContainerHighest: colors.fillLight,
      outline: colors.strokeDark,
      outlineVariant: colors.strokeFaint,
      surfaceTint: Colors.transparent,
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: colors.backgroundBase,
      foregroundColor: colors.textBase,
      iconTheme: IconThemeData(color: colors.textBase),
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
    ),
    drawerTheme: DrawerThemeData(
      scrimColor: Colors.black54,
      backgroundColor: colors.backgroundBase,
      surfaceTintColor: Colors.transparent,
    ),
    bottomSheetTheme: BottomSheetThemeData(
      modalBarrierColor: Colors.black54,
      backgroundColor: colors.backgroundBase,
      surfaceTintColor: Colors.transparent,
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: colors.fillLight,
      surfaceTintColor: Colors.transparent,
    ),
    dialogTheme: DialogThemeData(
      barrierColor: Colors.black54,
      backgroundColor: colors.fillLight,
      surfaceTintColor: Colors.transparent,
      titleTextStyle: TextStyles.h2.copyWith(color: colors.textBase),
      contentTextStyle: TextStyles.body.copyWith(color: colors.textLight),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(Radii.sheet),
      ),
    ),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      backgroundColor: colors.fillBase,
      foregroundColor: colors.textReverse,
    ),
    textTheme: _buildTextTheme(colors),
    inputDecorationTheme: InputDecorationTheme(
      focusedBorder: UnderlineInputBorder(
        borderSide: BorderSide(color: colors.primary),
      ),
    ),
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: colors.primary,
      selectionColor: colors.primaryLight,
      selectionHandleColor: colors.primary,
    ),
    checkboxTheme: CheckboxThemeData(
      side: BorderSide(color: colors.strokeDark, width: 2),
      fillColor: WidgetStateProperty.resolveWith((states) {
        return states.contains(WidgetState.selected)
            ? colors.primary
            : Colors.transparent;
      }),
      checkColor: WidgetStatePropertyAll(colors.specialWhite),
    ),
    radioTheme: RadioThemeData(fillColor: selectedColor),
    switchTheme: SwitchThemeData(
      thumbColor: selectedColor,
      trackColor: selectedColor,
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(color: colors.primary),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        foregroundColor: colors.textReverse,
        backgroundColor: colors.fillBase,
        disabledForegroundColor: colors.textLightest,
        disabledBackgroundColor: colors.fillDark,
        elevation: 0,
        alignment: Alignment.center,
        textStyle: TextStyles.bodyBold,
        padding: const EdgeInsets.symmetric(
          horizontal: Spacing.xl,
          vertical: Spacing.md,
        ),
        shape: const RoundedRectangleBorder(borderRadius: Radii.buttonBorder),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: colors.textBase,
        backgroundColor: colors.fillLight,
        disabledForegroundColor: colors.textLightest,
        disabledBackgroundColor: colors.fillDark,
        side: BorderSide(color: colors.strokeDark),
        alignment: Alignment.center,
        textStyle: TextStyles.bodyBold,
        padding: const EdgeInsets.symmetric(
          horizontal: Spacing.xl,
          vertical: Spacing.md,
        ),
        shape: const RoundedRectangleBorder(borderRadius: Radii.buttonBorder),
      ),
    ),
  );
}

TextTheme _buildTextTheme(ColorTokens colors) {
  return TextTheme(
    displayLarge: TextStyles.display1.copyWith(color: colors.textBase),
    displayMedium: TextStyles.display2.copyWith(color: colors.textBase),
    displaySmall: TextStyles.display3.copyWith(color: colors.textBase),
    headlineLarge: TextStyles.h1.copyWith(color: colors.textBase),
    headlineMedium: TextStyles.display1.copyWith(color: colors.textBase),
    headlineSmall: TextStyles.display2.copyWith(color: colors.textBase),
    titleLarge: TextStyles.h2.copyWith(color: colors.textBase),
    titleMedium: TextStyles.large.copyWith(color: colors.textBase),
    titleSmall: TextStyles.bodyBold.copyWith(color: colors.textBase),
    bodyLarge: TextStyles.large.copyWith(color: colors.textBase),
    bodyMedium: TextStyles.body.copyWith(color: colors.textBase),
    bodySmall: TextStyles.mini.copyWith(color: colors.textLight),
    labelLarge: TextStyles.bodyBold.copyWith(color: colors.textBase),
    labelMedium: TextStyles.mini.copyWith(color: colors.textBase),
    labelSmall: TextStyles.bodyLink.copyWith(color: colors.textBase),
  );
}
