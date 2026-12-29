import "dart:async";

import "package:ente_account_settings/account_settings.dart";
import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_lock_screen/local_authentication_service.dart";
import "package:ente_lock_screen/ui/lock_screen_options.dart";
import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:ente_strings/ente_strings.dart";
import "package:local_auth/local_auth.dart";
import "package:logging/logging.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/core/configuration.dart";
import "package:photos/core/error-reporting/super_logging.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/events/user_details_changed_event.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/account/user_service.dart";
import "package:photos/ui/notification/toast.dart";
import "package:photos/ui/settings/security/two_factor_settings_page.dart";
import "package:photos/utils/dialog_util.dart";

class SecuritySettingsPage extends StatefulWidget {
  const SecuritySettingsPage({super.key});

  @override
  State<SecuritySettingsPage> createState() => _SecuritySettingsPageState();
}

class _SecuritySettingsPageState extends State<SecuritySettingsPage> {
  final _config = Configuration.instance;
  late StreamSubscription<UserDetailsChangedEvent> _userDetailsChangedEvent;
  Future<bool?>? _pendingTwoFactorStatus;
  final Logger _logger = Logger("SecuritySettingsPage");

  @override
  void initState() {
    super.initState();
    _userDetailsChangedEvent = Bus.instance
        .on<UserDetailsChangedEvent>()
        .listen((_) {
          if (!mounted) return;
          setState(() {});
        });
    final refresh = _refreshSecurityDetails();
    _pendingTwoFactorStatus = refresh;
    unawaited(
      refresh.whenComplete(() {
        if (_pendingTwoFactorStatus == refresh) {
          _pendingTwoFactorStatus = null;
        }
      }),
    );
  }

  @override
  void dispose() {
    _userDetailsChangedEvent.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.strings;
    final showAccountSecurity =
        _config.hasConfiguredAccount() && !isLocalGalleryMode;

    return SettingsPageScaffold(
      title: l10n.security,
      children: [
        if (showAccountSecurity) ...[
          SettingsItem(
            title: l10n.twoFactorAuthTitle,
            icon: HugeIcons.strokeRoundedSmartPhone01,
            onTap: () async {
              await routeToPage(
                context,
                TwoFactorSettingsPage(
                  initialTwoFactorStatus: _pendingTwoFactorStatus,
                ),
              );
            },
          ),
          const SizedBox(height: 8),
          SettingsItem(
            title: l10n.emailVerificationToggle,
            icon: HugeIcons.strokeRoundedMailSecure01,
            trailing: ToggleSwitchComponent.async(
              value: () => UserService.instance.hasEmailMFAEnabled(),
              onChanged: () => _onEmailMFAToggle(context),
            ),
          ),
          const SizedBox(height: 8),
        ],
        SettingsItem(
          title: l10n.appLock,
          icon: HugeIcons.strokeRoundedSquareLock02,
          onTap: () async => _onAppLockTap(context),
        ),
        const SizedBox(height: 8),
        SettingsItem(
          title: l10n.crashReporting,
          icon: HugeIcons.strokeRoundedBug02,
          trailing: ToggleSwitchComponent.async(
            value: () => SuperLogging.shouldReportCrashes(),
            onChanged: () async {
              await SuperLogging.setShouldReportCrashes(
                !SuperLogging.shouldReportCrashes(),
              );
              if (mounted) {
                setState(() {});
              }
            },
          ),
        ),
        if (showAccountSecurity) ...[
          const SizedBox(height: 8),
          SettingsItem(
            title: l10n.activeSessions,
            icon: HugeIcons.strokeRoundedComputerPhoneSync,
            showOnlyLoadingState: true,
            onTap: () async => _onActiveSessionsTap(context),
          ),
        ],
      ],
    );
  }

  Future<bool?> _refreshSecurityDetails() async {
    if (!_config.hasConfiguredAccount() || isLocalGalleryMode) {
      return null;
    }
    try {
      final details = await UserService.instance.getUserDetails();
      return details.profileData?.isTwoFactorEnabled;
    } catch (e, s) {
      _logger.warning("failed to refresh security details", e, s);
      return null;
    }
  }

  Future<void> _onEmailMFAToggle(BuildContext context) async {
    final hasAuthenticated = await LocalAuthenticationService.instance
        .requestLocalAuthentication(
          context,
          context.strings.authToChangeEmailVerificationSetting,
        );
    final isEmailMFAEnabled = UserService.instance.hasEmailMFAEnabled();
    if (hasAuthenticated) {
      await _updateEmailMFA(!isEmailMFAEnabled);
    }
  }

  Future<void> _updateEmailMFA(bool isEnabled) async {
    try {
      await setEmailVerification(context, isEnabled);
    } catch (e) {
      if (!mounted) return;
      showToast(context, context.strings.somethingWentWrong);
    }
  }

  Future<void> _onAppLockTap(BuildContext context) async {
    if (await LocalAuthentication().isDeviceSupported()) {
      if (!context.mounted) return;
      final result = await LocalAuthenticationService.instance
          .requestLocalAuthentication(
            context,
            context.strings.authToChangeLockscreenSetting,
            useDebugAuthCache: false,
          );
      if (result) {
        if (!context.mounted) return;
        await Navigator.of(context).push(
          MaterialPageRoute(
            builder: (BuildContext context) {
              return const LockScreenOptions();
            },
          ),
        );
      }
    } else {
      if (!context.mounted) return;
      await showErrorDialog(
        context,
        context.strings.noSystemLockFound,
        context.strings.toEnableAppLockPleaseSetupDevicePasscodeOrScreen,
      );
    }
  }

  Future<void> _onActiveSessionsTap(BuildContext context) async {
    final hasAuthenticated = await LocalAuthenticationService.instance
        .requestLocalAuthentication(
          context,
          context.strings.authToViewYourActiveSessions,
        );
    if (hasAuthenticated) {
      if (!context.mounted) return;
      unawaited(
        Navigator.of(context).push(
          MaterialPageRoute(
            builder: (BuildContext context) {
              return const ActiveSessionsPage();
            },
          ),
        ),
      );
    }
  }
}
