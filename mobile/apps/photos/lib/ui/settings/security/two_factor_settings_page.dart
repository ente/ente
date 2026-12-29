import "dart:async";

import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_lock_screen/local_authentication_service.dart";
import "package:ente_strings/ente_strings.dart";
import "package:logging/logging.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/core/configuration.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/events/user_details_changed_event.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/account/passkey_service.dart";
import "package:photos/services/account/user_service.dart";

class TwoFactorSettingsPage extends StatefulWidget {
  const TwoFactorSettingsPage({super.key, this.initialTwoFactorStatus});

  final Future<bool?>? initialTwoFactorStatus;

  @override
  State<TwoFactorSettingsPage> createState() => _TwoFactorSettingsPageState();
}

class _TwoFactorSettingsPageState extends State<TwoFactorSettingsPage> {
  final _config = Configuration.instance;
  late StreamSubscription<UserDetailsChangedEvent> _userDetailsChangedEvent;
  late Future<bool?> _twoFactorStatus;
  final Logger _logger = Logger("TwoFactorSettingsPage");

  @override
  void initState() {
    super.initState();
    _userDetailsChangedEvent = Bus.instance
        .on<UserDetailsChangedEvent>()
        .listen((event) async {
          final status = await _twoFactorStatus;
          if (!mounted) return;
          setState(() {
            if (status == null) _twoFactorStatus = _refreshSecurityDetails();
          });
        });
    _twoFactorStatus =
        widget.initialTwoFactorStatus ?? _refreshSecurityDetails();
  }

  @override
  void dispose() {
    _userDetailsChangedEvent.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.strings;

    return SettingsPageScaffold(
      title: l10n.twoFactorAuthTitle,
      children: [
        SettingsItem(
          title: l10n.authenticatorApp,
          icon: HugeIcons.strokeRoundedSmartPhone01,
          trailing: _buildTwoFactorControl(),
        ),
        const SizedBox(height: 8),
        SettingsItem(
          title: l10n.passkeys,
          icon: HugeIcons.strokeRoundedFingerAccess,
          onTap: () async => _onPasskeyTap(context),
        ),
      ],
    );
  }

  Widget _buildTwoFactorControl() {
    return FutureBuilder<bool?>(
      future: _twoFactorStatus,
      builder: (context, snapshot) {
        final done = snapshot.connectionState == ConnectionState.done;
        if (done && snapshot.hasData) {
          return ToggleSwitchComponent.async(
            value: () => UserService.instance.hasEnabledTwoFactor() == true,
            onChanged: () => _onTwoFactorToggle(context),
          );
        }
        final cached = UserService.instance.hasEnabledTwoFactor();
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (done)
              IconButton(
                tooltip: context.strings.retry,
                icon: const Icon(Icons.refresh),
                onPressed: () {
                  setState(() {
                    _twoFactorStatus = _refreshSecurityDetails();
                  });
                },
              ),
            if (cached != null)
              ToggleSwitchComponent(
                selected: cached,
                onChanged: null,
                showStateIcon: true,
              )
            else if (!done)
              const LoadingComponent(size: LoadingComponentSize.small),
          ],
        );
      },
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

  Future<void> _onTwoFactorToggle(BuildContext context) async {
    final completer = Completer();
    final hasAuthenticated = await LocalAuthenticationService.instance
        .requestLocalAuthentication(
          context,
          context.strings.authToConfigureTwofactorAuthentication,
        );
    final isTwoFactorEnabled =
        UserService.instance.hasEnabledTwoFactor() == true;
    if (hasAuthenticated) {
      if (isTwoFactorEnabled) {
        await _disableTwoFactor();
        completer.isCompleted ? null : completer.complete();
      } else {
        if (!context.mounted) return;
        await UserService.instance.setupTwoFactor(context, completer);
      }
      return completer.future;
    }
  }

  Future<void> _disableTwoFactor() async {
    final l10n = context.strings;
    await showBottomSheetComponent<void>(
      context: context,
      builder: (sheetContext) => BottomSheetComponent(
        title: l10n.turnOffAuthenticatorAppQuestion,
        message: l10n.confirm2FADisable,
        illustration: Image.asset("assets/warning-grey.png"),
        actions: [
          ButtonComponent(
            label: l10n.yes,
            variant: ButtonComponentVariant.critical,
            onTap: () async {
              await UserService.instance.disableTwoFactor(context);
              if (sheetContext.mounted) {
                Navigator.of(sheetContext).pop();
              }
            },
          ),
        ],
      ),
    );
  }

  Future<void> _onPasskeyTap(BuildContext context) async {
    final hasAuthenticated = await LocalAuthenticationService.instance
        .requestLocalAuthentication(context, context.strings.authToViewPasskey);
    if (hasAuthenticated && mounted && context.mounted) {
      await PasskeyService.instance.openPasskeyPage(context);
    }
  }
}
