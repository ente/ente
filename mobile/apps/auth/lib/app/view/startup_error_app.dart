import 'package:ente_auth/app/startup.dart';
import 'package:ente_auth/ente_theme_data.dart';
import 'package:ente_auth/locale.dart';
import 'package:ente_components/ente_components.dart';
import 'package:ente_components/hugeicons.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

class StartupErrorApp extends StatelessWidget {
  const StartupErrorApp({
    super.key,
    required this.error,
    required this.onRetry,
    this.stackTrace,
    this.appVersion,
    this.logFilePath,
    this.onOpenLogsFolder,
    this.retryFailures = 0,
    this.locale,
    this.savedThemeMode = ThemeMode.system,
  });

  final Object error;
  final StackTrace? stackTrace;
  final String? appVersion;
  final String? logFilePath;
  final Future<void> Function()? onOpenLogsFolder;
  final int retryFailures;
  final Locale? locale;
  final ThemeMode savedThemeMode;
  final Future<void> Function() onRetry;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Ente Auth',
      themeMode: savedThemeMode,
      theme: lightThemeData,
      darkTheme: darkThemeData,
      debugShowCheckedModeBanner: false,
      locale: locale,
      supportedLocales: appSupportedLocales,
      localeListResolutionCallback: localResolutionCallBack,
      localizationsDelegates: StringsLocalizations.localizationsDelegates,
      home: Builder(
        builder: (context) {
          final l10n = context.strings;
          final colors = context.componentColors;
          final isKeyringError = isKeyringStartupError(error);

          return Scaffold(
            body: SafeArea(
              child: Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(Spacing.xl),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 480),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            HugeIcon(
                              icon: HugeIcons.strokeRoundedAlert02,
                              size: 24,
                              color: colors.warning,
                            ),
                            const SizedBox(width: Spacing.sm),
                            Flexible(
                              child: Text(
                                l10n.authStartupErrorTitle,
                                style: TextStyles.h2.copyWith(
                                  color: colors.textBase,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: Spacing.md),
                        Text(
                          isKeyringError
                              ? l10n.authStartupKeyringErrorMessage
                              : l10n.authStartupErrorMessage,
                          style: TextStyles.body.copyWith(
                            color: colors.textLight,
                          ),
                        ),
                        const SizedBox(height: Spacing.lg),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.fromLTRB(
                            Spacing.md,
                            Spacing.sm,
                            Spacing.xs,
                            Spacing.sm,
                          ),
                          decoration: BoxDecoration(
                            color: colors.fillLight,
                            borderRadius: BorderRadius.circular(Radii.md),
                            border: Border.all(color: colors.strokeFaint),
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxHeight: 160,
                                  ),
                                  child: SingleChildScrollView(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: Spacing.xs,
                                    ),
                                    child: SelectableText(
                                      formatStartupError(error),
                                      style: TextStyles.mini.copyWith(
                                        color: colors.textLight,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: Spacing.xs),
                              IconButtonComponent(
                                icon: HugeIcon(
                                  icon: HugeIcons.strokeRoundedCopy01,
                                  color: colors.iconColor,
                                ),
                                variant: IconButtonComponentVariant.unfilled,
                                size: 36,
                                iconSize: 18,
                                shouldShowSuccessConfirmation: true,
                                tooltip: l10n.copyErrorDetails,
                                onTap: () => Clipboard.setData(
                                  ClipboardData(
                                    text: formatStartupErrorDetails(
                                      error,
                                      stackTrace: stackTrace,
                                      appVersion: appVersion,
                                      logFilePath: logFilePath,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (retryFailures > 0) ...[
                          const SizedBox(height: Spacing.sm),
                          Text(
                            l10n.authStartupRetryFailed,
                            style: TextStyles.mini.copyWith(
                              color: colors.warning,
                            ),
                          ),
                        ],
                        const SizedBox(height: Spacing.xl),
                        Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            ButtonComponent(
                              label: l10n.retry,
                              shouldShowSuccessState: false,
                              onTap: onRetry,
                            ),
                            if (onOpenLogsFolder != null) ...[
                              const SizedBox(height: Spacing.sm),
                              Center(
                                child: ButtonComponent(
                                  label: l10n.openLogsFolder,
                                  variant: ButtonComponentVariant.link,
                                  size: ButtonComponentSize.small,
                                  density: ButtonComponentDensity.compact,
                                  shouldSurfaceExecutionStates: false,
                                  onTap: onOpenLogsFolder,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
