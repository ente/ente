import "package:ente_account_settings/account_settings.dart";
import "package:ente_accounts/services/passkey_service.dart";
import "package:ente_accounts/services/user_service.dart";
import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_lock_screen/local_authentication_service.dart";
import "package:ente_lock_screen/lock_screen_settings.dart";
import "package:ente_lock_screen/ui/lock_screen_options.dart";
import "package:ente_strings/ente_strings.dart";
import "package:locker/services/configuration.dart";
import "package:locker/utils/bottom_sheet_illustration.dart";
import "package:logging/logging.dart";
import "package:material_ui/material_ui.dart";

class SecuritySettingsPage extends StatefulWidget {
  const SecuritySettingsPage({super.key});

  @override
  State<SecuritySettingsPage> createState() => _SecuritySettingsPageState();
}

class _SecuritySettingsPageState extends State<SecuritySettingsPage> {
  final _config = Configuration.instance;
  final Logger _logger = Logger('SecuritySettingsPage');
  late bool _hasLoggedIn;

  @override
  void initState() {
    _hasLoggedIn = _config.hasConfiguredAccount();
    super.initState();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.strings;

    return SettingsPageScaffold(
      title: l10n.security,
      children: [
        if (_hasLoggedIn) ...[
          _buildEmailVerificationItem(context),
          const SizedBox(height: 8),
          _buildPasskeyItem(context),
          const SizedBox(height: 8),
        ],
        _buildAppLockItem(context),
        if (_hasLoggedIn) ...[
          const SizedBox(height: 8),
          _buildActiveSessionsItem(context),
        ],
      ],
    );
  }

  Widget _buildEmailVerificationItem(BuildContext context) {
    final l10n = context.strings;

    return SettingsItem(
      title: l10n.emailVerificationToggle,
      icon: HugeIcons.strokeRoundedMailSecure01,
      showChevron: false,
      trailing: ToggleSwitchComponent.async(
        value: () => UserService.instance.hasEmailMFAEnabled(),
        onChanged: () => _onEmailMFAToggle(context),
      ),
    );
  }

  Future<void> _onEmailMFAToggle(BuildContext context) async {
    final hasAuthenticated = await LocalAuthenticationService.instance
        .requestLocalAuthentication(
          context,
          context.strings.authToChangeEmailVerificationSetting,
        );
    if (!hasAuthenticated) {
      return;
    }
    final isEmailMFAEnabled = UserService.instance.hasEmailMFAEnabled();
    await _updateEmailMFA(!isEmailMFAEnabled);
  }

  Widget _buildPasskeyItem(BuildContext context) {
    final l10n = context.strings;
    return SettingsItem(
      title: l10n.passkey,
      icon: HugeIcons.strokeRoundedFingerAccess,
      showOnlyLoadingState: true,
      onTap: () => _onPasskeyClick(context),
    );
  }

  Widget _buildActiveSessionsItem(BuildContext context) {
    final l10n = context.strings;
    return SettingsItem(
      title: l10n.viewActiveSessions,
      icon: HugeIcons.strokeRoundedSmartPhone01,
      showOnlyLoadingState: true,
      onTap: () async {
        final hasAuthenticated = await LocalAuthenticationService.instance
            .requestLocalAuthentication(
              context,
              l10n.authToViewYourActiveSessions,
            );
        if (!context.mounted || !hasAuthenticated) {
          return;
        }
        // ignore: unawaited_futures
        Navigator.of(context).push(
          MaterialPageRoute(
            builder: (BuildContext context) {
              return const ActiveSessionsPage();
            },
          ),
        );
      },
    );
  }

  Widget _buildAppLockItem(BuildContext context) {
    final l10n = context.strings;
    return SettingsItem(
      title: l10n.appLock,
      icon: HugeIcons.strokeRoundedSquareLock02,
      showOnlyLoadingState: true,
      onTap: () => _onAppLockTapped(context),
    );
  }

  Future<void> _onAppLockTapped(BuildContext context) async {
    final l10n = context.strings;
    final isDeviceSupported = await LockScreenSettings.instance
        .isDeviceSupported();
    if (!context.mounted) {
      return;
    }
    if (isDeviceSupported) {
      final hasAuthenticated = await LocalAuthenticationService.instance
          .requestLocalAuthentication(
            context,
            l10n.authToChangeLockscreenSetting,
          );
      if (!context.mounted || !hasAuthenticated) {
        return;
      }
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (BuildContext context) {
            return const LockScreenOptions();
          },
        ),
      );
    } else {
      await showBottomSheetComponent<void>(
        context: context,
        builder: (sheetContext) => BottomSheetComponent(
          title: l10n.noSystemLockFound,
          message: l10n.toEnableAppLockPleaseSetupDevicePasscodeOrScreen,
          illustration: LockerBottomSheetIllustration.warningGrey,
          actions: [
            ButtonComponent(
              label: l10n.ok,
              onTap: () => Navigator.of(sheetContext).pop(),
            ),
          ],
        ),
      );
    }
  }

  Future<void> _onPasskeyClick(BuildContext buildContext) async {
    try {
      final reason = buildContext.strings.authToViewPasskeyGeneric;
      final hasAuthenticated = await LocalAuthenticationService.instance
          .requestLocalAuthentication(
            buildContext,
            reason,
            refocusWindows: false,
          );
      if (!buildContext.mounted || !hasAuthenticated) {
        return;
      }
      await PasskeyService.instance.openPasskeyPage(buildContext);
    } catch (e, s) {
      _logger.severe("failed to open passkey page", e, s);
      if (!buildContext.mounted) {
        return;
      }
      await showErrorBottomSheetComponent<void>(
        context: buildContext,
        message: e.toString(),
        title: buildContext.strings.somethingWentWrong,
      );
    }
  }

  Future<void> _updateEmailMFA(bool isEnabled) async {
    try {
      await setEmailVerification(context, isEnabled);
    } catch (e) {
      if (!mounted) {
        return;
      }
      await showErrorBottomSheetComponent<void>(
        context: context,
        message: e.toString(),
        title: context.strings.somethingWentWrong,
      );
    }
  }
}
