import "dart:async";

import "package:ente_components/ente_components.dart";
import "package:ente_strings/ente_strings.dart";
import "package:ente_ui/components/loading_widget.dart";
import "package:figma_squircle/figma_squircle.dart";
import "package:launcher_icon_switcher/launcher_icon_switcher.dart";
import "package:logging/logging.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/services/christmas_app_icon_service.dart";
import "package:photos/theme/ente_theme.dart";

enum AppIcon {
  iconGreen("Default", "IconGreen", "assets/launcher_icon/icon-green.png"),
  iconLight("Light", "IconLight", "assets/launcher_icon/icon-light.png"),
  iconDark("Dark", "IconDark", "assets/launcher_icon/icon-dark.png"),
  iconOG("OG", "IconOG", "assets/launcher_icon/icon-og.png"),
  iconDuckyHuggingE(
    "Ducky",
    "IconDuckyHuggingE",
    "assets/launcher_icon/icon-ducky-hugging-e.png",
  ),
  iconChristmas(
    "Christmas",
    "IconChristmas",
    "assets/launcher_icon/icon-christmas.png",
  );

  final String name;
  final String id;
  final String path;
  const AppIcon(this.name, this.id, this.path);
}

class AppIconSelectionScreen extends StatefulWidget {
  const AppIconSelectionScreen({super.key});

  @override
  State<AppIconSelectionScreen> createState() => _AppIconSelectionScreenState();
}

class _AppIconSelectionScreenState extends State<AppIconSelectionScreen> {
  final _logger = Logger("_AppIconSelectionScreenState");
  final _iconSwitcher = LauncherIconSwitcher();
  late final AppLifecycleListener _lifecycleListener;
  String? _currentIcon;

  @override
  void initState() {
    super.initState();
    _iconSwitcher.initialize(
      AppIcon.values.map((e) => e.id).toList(),
      AppIcon.iconGreen.id,
    );
    _loadCurrentIcon();
    _lifecycleListener = AppLifecycleListener(
      onResume: () => unawaited(
        ChristmasAppIconService.instance.update().then(
          (_) => _loadCurrentIcon(),
        ),
      ),
    );
  }

  @override
  void dispose() {
    _lifecycleListener.dispose();
    super.dispose();
  }

  void _loadCurrentIcon() {
    _iconSwitcher
        .getCurrentIcon()
        .then((icon) {
          _logger.info("Current icon is " + icon);
          if (!mounted) return;
          setState(() {
            _currentIcon = icon;
          });
        })
        .onError((error, stackTrace) {
          _logger.severe("Error getting current icon", error, stackTrace);
        });
  }

  @override
  Widget build(BuildContext context) {
    final showChristmas = ChristmasAppIconService.instance.isChristmasWindow;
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
                if (icon != AppIcon.iconChristmas ||
                    showChristmas ||
                    icon.id == _currentIcon)
                  _AppIconTile(icon, icon.id == _currentIcon, () {
                    if (icon.id != _currentIcon) {
                      _changeIcon(icon.id);
                    }
                  }),
            ],
    );
  }

  Future<void> _changeIcon(String icon) async {
    try {
      if (icon == AppIcon.iconChristmas.id) {
        await ChristmasAppIconService.instance.rememberIconBeforeChristmas(
          _currentIcon!,
        );
      }
      _logger.info("Changing icon to " + icon);
      await _iconSwitcher.setIcon(icon);
      _logger.info("Icon changed to " + icon);
      setState(() {
        _currentIcon = icon;
      });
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
