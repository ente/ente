import "dart:async";

import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_events/event_bus.dart";
import "package:ente_legacy/events/legacy_kit_created_event.dart";
import "package:ente_strings/ente_strings.dart";
import "package:locker/services/local_settings.dart";
import "package:locker/ui/utils/legacy_utils.dart";
import "package:material_ui/material_ui.dart";
import "package:rive/rive.dart" as rive;

const _titleStyle = TextStyle(
  fontFamily: TextStyles.outfitFontFamily,
  package: TextStyles.fontPackage,
  fontWeight: FontWeight.w600,
  fontSize: 18,
  height: 32 / 18,
);

const _descriptionStyle = TextStyle(
  fontFamily: TextStyles.fontFamily,
  package: TextStyles.fontPackage,
  fontWeight: FontWeight.w600,
  fontSize: 10,
  height: 14 / 10,
  letterSpacing: -0.2,
);

const _buttonStyle = TextStyle(
  fontFamily: TextStyles.outfitFontFamily,
  package: TextStyles.fontPackage,
  fontWeight: FontWeight.w600,
  fontSize: 10,
);

class LegacySetupBanner extends StatefulWidget {
  const LegacySetupBanner({super.key});

  @override
  State<LegacySetupBanner> createState() => _LegacySetupBannerState();
}

class _LegacySetupBannerState extends State<LegacySetupBanner> {
  static const _illustrationWidth = 202.0;
  static const _illustrationHeight = 173.0;
  static const _contentRightReserve = 150.0;

  late final rive.FileLoader _illustrationLoader;
  late final StreamSubscription<LegacyKitCreatedEvent>
  _legacyKitCreatedSubscription;
  bool _shouldShow = false;

  @override
  void initState() {
    super.initState();
    _illustrationLoader = rive.FileLoader.fromAsset(
      "assets/share_your_legacy.riv",
      riveFactory: rive.Factory.flutter,
    );
    _legacyKitCreatedSubscription = Bus.instance
        .on<LegacyKitCreatedEvent>()
        .listen((_) => unawaited(_evaluateVisibility()));
    unawaited(_evaluateVisibility());
  }

  @override
  void dispose() {
    _legacyKitCreatedSubscription.cancel();
    _illustrationLoader.dispose();
    super.dispose();
  }

  Future<void> _evaluateVisibility() async {
    if (LocalSettings.instance.isLegacySetupBannerDismissed) {
      _setShouldShow(false);
      return;
    }
    final legacyKitExists = await hasLegacyKit();
    if (!mounted || legacyKitExists == null) return;
    if (legacyKitExists) {
      _setShouldShow(false);
      await LocalSettings.instance.setLegacySetupBannerDismissed(true);
      return;
    }
    _setShouldShow(!LocalSettings.instance.isLegacySetupBannerDismissed);
  }

  void _setShouldShow(bool value) {
    if (!mounted || _shouldShow == value) return;
    setState(() => _shouldShow = value);
  }

  void _onSetup() {
    unawaited(openLegacyFromHome(context));
  }

  Future<void> _onDismiss() async {
    setState(() => _shouldShow = false);
    await LocalSettings.instance.setLegacySetupBannerDismissed(true);
  }

  @override
  Widget build(BuildContext context) {
    if (!_shouldShow) return const SizedBox.shrink();
    final colors = context.componentColors;
    final l10n = context.strings;

    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.3,
      child: Padding(
        padding: const EdgeInsets.only(bottom: Spacing.xl),
        child: GestureDetector(
          onTap: _onSetup,
          child: Container(
            width: double.infinity,
            clipBehavior: Clip.hardEdge,
            decoration: BoxDecoration(
              color: colors.primary,
              borderRadius: BorderRadius.circular(20),
            ),
            child: Stack(
              children: [
                Positioned(
                  right: -14,
                  bottom: -38,
                  child: IgnorePointer(
                    child: SizedBox(
                      width: _illustrationWidth,
                      height: _illustrationHeight,
                      child: rive.RiveWidgetBuilder(
                        fileLoader: _illustrationLoader,
                        builder: (context, state) {
                          if (state is rive.RiveLoaded) {
                            return rive.RiveWidget(
                              controller: state.controller,
                              fit: rive.Fit.contain,
                            );
                          }
                          return const SizedBox.expand();
                        },
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    17,
                    20,
                    _contentRightReserve,
                    19,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        l10n.shareYourLegacyBannerTitle,
                        style: _titleStyle.copyWith(color: colors.specialWhite),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        l10n.shareYourLegacyBannerDescription,
                        style: _descriptionStyle.copyWith(
                          color: colors.specialWhite.withValues(alpha: 0.79),
                        ),
                      ),
                      const SizedBox(height: 16),
                      _SetupButton(label: l10n.setupLegacy, onTap: _onSetup),
                    ],
                  ),
                ),
                Positioned(
                  top: 20,
                  right: 16,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: _onDismiss,
                    child: SizedBox(
                      width: 32,
                      height: 32,
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: HugeIcon(
                          icon: HugeIcons.strokeRoundedCancel01,
                          color: colors.specialWhite,
                          size: 18,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SetupButton extends StatelessWidget {
  const _SetupButton({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 11),
        decoration: BoxDecoration(
          color: context.componentColors.specialWhite,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Text(label, style: _buttonStyle.copyWith(color: Colors.black)),
      ),
    );
  }
}
