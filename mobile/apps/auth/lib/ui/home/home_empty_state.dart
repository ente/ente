import 'package:ente_auth/ui/settings/data/import_page.dart';
import 'package:ente_auth/utils/platform_util.dart';
import 'package:ente_components/ente_components.dart';
import 'package:ente_pure_utils/ente_pure_utils.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';

class HomeEmptyStateWidget extends StatelessWidget {
  final VoidCallback? onScanTap;
  final VoidCallback? onImportImageTap;
  final VoidCallback? onManuallySetupTap;

  const HomeEmptyStateWidget({
    super.key,
    required this.onScanTap,
    required this.onImportImageTap,
    required this.onManuallySetupTap,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.strings;
    final colors = context.componentColors;
    final isDarkTheme = Theme.of(context).brightness == Brightness.dark;
    final bgSvgPath = isDarkTheme
        ? 'assets/svg/empty-state-bg-dark.svg'
        : 'assets/svg/empty-state-bg-light.svg';
    final bottomPadding = MediaQuery.of(context).padding.bottom;
    final extraBottomPadding = PlatformDetector.isMobile()
        ? (bottomPadding > 0 ? bottomPadding : 24.0)
        : 24.0;

    final linkStyle = TextButton.styleFrom(
      foregroundColor: colors.textBase,
      textStyle: TextStyles.bodyBold.copyWith(
        decoration: TextDecoration.underline,
      ),
    );

    return Semantics(
      container: true,
      identifier: 'auth_empty_state',
      child: LayoutBuilder(
        builder: (context, constraints) => SingleChildScrollView(
          physics: const BouncingScrollPhysics(),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: constraints.maxHeight),
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                Spacing.xl,
                Spacing.xl,
                Spacing.xl,
                extraBottomPadding,
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const SizedBox.shrink(),
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        height: 188,
                        child: Stack(
                          alignment: Alignment.center,
                          clipBehavior: Clip.none,
                          children: [
                            Positioned(
                              bottom: 6,
                              child: SvgPicture.asset(
                                bgSvgPath,
                                width: 224,
                                height: 142,
                              ),
                            ),
                            Image.asset('assets/onboarding-2.png', height: 188),
                          ],
                        ),
                      ),
                      const SizedBox(height: Spacing.xxl),
                      SizedBox(
                        width: 240,
                        child: Text(
                          l10n.setupFirstAccount,
                          textAlign: TextAlign.center,
                          style: TextStyles.h1.copyWith(color: colors.textBase),
                        ),
                      ),
                    ],
                  ),
                  Padding(
                    padding: const EdgeInsets.only(top: Spacing.xxl),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 360),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (PlatformDetector.isMobile()) ...[
                            Semantics(
                              identifier: 'auth_empty_scan',
                              child: ButtonComponent(
                                label: l10n.scanAQrCode,
                                onTap: onScanTap,
                              ),
                            ),
                          ] else ...[
                            Semantics(
                              identifier: 'auth_empty_gallery',
                              child: ButtonComponent(
                                label: l10n.importFromGallery,
                                onTap: onImportImageTap,
                              ),
                            ),
                          ],
                          const SizedBox(height: Spacing.md),
                          Semantics(
                            identifier: 'auth_empty_manual_setup',
                            child: ButtonComponent(
                              label: l10n.importEnterSetupKey,
                              variant: ButtonComponentVariant.secondary,
                              onTap: onManuallySetupTap,
                            ),
                          ),
                          const SizedBox(height: Spacing.sm),
                          Wrap(
                            alignment: WrapAlignment.spaceBetween,
                            children: [
                              TextButton(
                                style: linkStyle,
                                onPressed: () => routeToPage(
                                  context,
                                  const ImportCodePage(),
                                ),
                                child: Text(l10n.importCodes),
                              ),
                              TextButton(
                                style: linkStyle,
                                child: Text(l10n.faq),
                                onPressed: () {
                                  PlatformUtil.openUrlInBrowser(
                                    'https://ente.com/help/auth/faq',
                                  );
                                },
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
