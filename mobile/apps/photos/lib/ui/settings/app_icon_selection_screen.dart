import "dart:async";

import "package:ente_components/ente_components.dart";
import "package:ente_strings/ente_strings.dart";
import "package:ente_ui/components/loading_widget.dart";
import "package:figma_squircle/figma_squircle.dart";
import "package:flutter/material.dart";
import "package:logging/logging.dart";
import "package:photos/models/app_icon.dart";
import "package:photos/services/app_icon_service.dart";
import "package:photos/theme/ente_theme.dart";

class AppIconSelectionScreen extends StatefulWidget {
  const AppIconSelectionScreen({super.key});

  @override
  State<AppIconSelectionScreen> createState() => _AppIconSelectionScreenState();
}

class _AppIconSelectionScreenState extends State<AppIconSelectionScreen> {
  final _logger = Logger("_AppIconSelectionScreenState");
  final _appIcons = AppIconService.instance;
  late final AppLifecycleListener _lifecycleListener;
  String? _currentIcon;

  @override
  void initState() {
    super.initState();
    _lifecycleListener = AppLifecycleListener(
      onResume: () => unawaited(_loadIcon()),
    );
    unawaited(_loadIcon());
  }

  @override
  void dispose() {
    _lifecycleListener.dispose();
    super.dispose();
  }

  Future<void> _loadIcon() async {
    try {
      final icon = await _appIcons.currentSelection();
      if (!mounted) return;
      setState(() => _currentIcon = icon);
    } catch (error, stackTrace) {
      _logger.severe("Error getting current icon", error, stackTrace);
    }
  }

  @override
  Widget build(BuildContext context) {
    final showChristmas = isChristmasAppIconPeriod(DateTime.now());
    return SettingsPageScaffold(
      title: context.strings.appIcon,
      children: _currentIcon == null
          ? [
              SizedBox(
                height: MediaQuery.sizeOf(context).height / 2,
                child: EnteLoadingWidget(
                  color: context.componentColors.strokeDark,
                ),
              ),
            ]
          : [
              for (final icon in AppIcon.values)
                if (icon != AppIcon.iconChristmas || showChristmas)
                  _AppIconTile(icon, icon.id == _currentIcon, () {
                    if (icon.id != _currentIcon ||
                        (showChristmas && icon == AppIcon.iconGreen)) {
                      unawaited(_changeIcon(icon));
                    }
                  }),
            ],
    );
  }

  Future<void> _changeIcon(AppIcon icon) async {
    try {
      final selected = await _appIcons.select(icon);
      _logger.info("Selected app icon: $selected");
      if (!mounted) return;
      setState(() => _currentIcon = selected);
    } catch (error, stackTrace) {
      _logger.severe("Error changing icon", error, stackTrace);
    }
  }
}

class _AppIconTile extends StatelessWidget {
  final AppIcon appIcon;
  final bool isSelected;
  final Function() onSelect;
  const _AppIconTile(this.appIcon, this.isSelected, this.onSelect);

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: GestureDetector(
        onTap: () {
          onSelect();
        },
        child: Container(
          decoration: BoxDecoration(
            color: colors.fillLight,
            borderRadius: const BorderRadius.all(Radius.circular(Radii.sm)),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Row(
            children: [
              RadioGroup<bool>(
                groupValue: true,
                onChanged: (_) {
                  onSelect();
                },
                child: Radio<bool>(
                  value: isSelected,
                  fillColor: WidgetStateProperty.resolveWith<Color>((states) {
                    if (isSelected) {
                      return getEnteColorScheme(context).primary700;
                    } else {
                      return getEnteColorScheme(context).fillMuted;
                    }
                  }),
                  visualDensity: VisualDensity.compact,
                  splashRadius: 0,
                ),
              ),
              const SizedBox(width: 8),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Row(
                  children: [
                    ClipSmoothRect(
                      radius: SmoothBorderRadius(
                        cornerRadius: 12,
                        cornerSmoothing: 1,
                      ),
                      child: Image(
                        width: 60,
                        height: 60,
                        image: AssetImage(appIcon.path),
                      ),
                    ),
                    const SizedBox(width: 12),
                    AnimatedSwitcher(
                      duration: const Duration(milliseconds: 200),
                      switchInCurve: Curves.easeOutQuart,
                      switchOutCurve: Curves.easeInQuart,
                      child: Text(
                        key: ValueKey(isSelected),
                        appIcon.name,
                        style: isSelected
                            ? TextStyles.bodyBold.copyWith(
                                color: colors.textBase,
                              )
                            : TextStyles.body.copyWith(color: colors.textLight),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
