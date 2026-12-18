import 'dart:async';

import 'package:app_links/app_links.dart';
import 'package:ente_accounts/ente_accounts.dart';
import 'package:ente_accounts/widgets/account_app_bar_logo.dart';
import 'package:ente_components/ente_components.dart';
import 'package:ente_configuration/base_configuration.dart';
import 'package:ente_pure_utils/ente_pure_utils.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:ente_ui/components/alert_bottom_sheet.dart';
import 'package:ente_ui/theme/ente_theme.dart';
import 'package:ente_ui/utils/dialog_util.dart';
import 'package:ente_ui/utils/toast_util.dart';
import 'package:logging/logging.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher_string.dart';

class PasskeyPage extends StatefulWidget {
  final BaseConfiguration config;
  final LoginResult_SecondFactor factor;

  const PasskeyPage(this.config, this.factor, {super.key});

  @override
  State<PasskeyPage> createState() => _PasskeyPageState();
}

class _PasskeyPageState extends State<PasskeyPage> {
  final Logger _logger = Logger("PasskeyPage");

  @override
  void initState() {
    launchPasskey();
    _initDeepLinks();
    super.initState();
  }

  @override
  void dispose() {
    super.dispose();
  }

  Future<void> launchPasskey() async {
    await launchUrlString(
      widget.factor.challenge.passkeyUrl(
        clientPackage: widget.config.appIdentity.clientPackageName,
        redirect: widget.config.appIdentity.passkeyRedirectUrl,
      ),
      mode: LaunchMode.externalApplication,
    );
  }

  Future<void> checkStatus() async {
    LoginResult? result;
    try {
      result = await UserService.instance.pollPasskey(widget.factor.challenge);
    } on AccountsError_SessionExpired {
      if (!mounted) {
        return;
      }
      await showAlertBottomSheet(
        context,
        title: context.strings.loginSessionExpired,
        message: context.strings.loginSessionExpiredDetails,
        assetPath: 'assets/warning-grey.png',
      );
      if (mounted) {
        Navigator.of(context).pop();
      }
      return;
    } catch (e, s) {
      _logger.severe("failed to check status", e, s);
      if (mounted) {
        showGenericErrorDialog(context: context, error: e).ignore();
      }
      return;
    }
    if (result == null) {
      if (mounted) {
        showToast(context, context.strings.passKeyPendingVerification);
      }
      return;
    }
    await UserService.instance.onPassKeyVerified(
      mounted ? context : null,
      result,
    );
  }

  Future<void> _handleDeeplink(String? link) async {
    if (!context.mounted ||
        widget.config.hasConfiguredAccount() ||
        link == null) {
      _logger.warning('ignored deeplink: contextMounted ${context.mounted}');
      return;
    }
    try {
      final expectedPrefix = widget.config.appIdentity.passkeyRedirectUrl
          .toLowerCase();
      if (mounted && link.toLowerCase().startsWith(expectedPrefix)) {
        if (widget.config.isLoggedIn()) {
          _logger.info('ignored deeplink: already configured');
          showToast(context, 'Account is already configured.');
          return;
        }
        final parsedUri = Uri.parse(link);
        final sessionID = parsedUri.queryParameters['passkeySessionID'];
        if (sessionID != widget.factor.passkeySessionId) {
          showToast(context, "Session ID mismatch");
          _logger.warning('ignored deeplink: sessionID mismatch');
          return;
        }
        await checkStatus();
      } else {
        _logger.info(
          'ignored deeplink: ${baseUrlForLogging(link)} mounted $mounted',
        );
      }
    } catch (e, s) {
      _logger.severe('passKey: failed to handle deeplink', e, s);
      if (mounted) {
        showGenericErrorDialog(context: context, error: e).ignore();
      }
    }
  }

  Future<bool> _initDeepLinks() async {
    final appLinks = AppLinks();
    appLinks.stringLinkStream.listen(
      _handleDeeplink,
      onError: (err) {
        _logger.severe(err);
      },
    );
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = getEnteColorScheme(context);

    return Scaffold(
      backgroundColor: colorScheme.backgroundBase,
      appBar: AppBar(
        elevation: 0,
        scrolledUnderElevation: 0,
        backgroundColor: colorScheme.backgroundBase,
        centerTitle: true,
        title: const AccountAppBarLogo(),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          color: getAccountAppBarColor(context),
          onPressed: () {
            Navigator.of(context).pop();
          },
        ),
      ),
      body: _getBody(),
    );
  }

  Widget _getBody() {
    final colorScheme = getEnteColorScheme(context);
    final textTheme = getEnteTextTheme(context);

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: 12),
            Text(
              context.strings.passkeyAuthTitle,
              style: textTheme.h3Bold.copyWith(color: colorScheme.textBase),
            ),
            Text(
              context.strings.waitingForVerification,
              style: textTheme.body.copyWith(color: colorScheme.textMuted),
            ),
            const SizedBox(height: 24),
            ButtonComponent(
              label: context.strings.tryAgain,
              onTap: () => unawaited(launchPasskey()),
              shouldSurfaceExecutionStates: false,
            ),
            const SizedBox(height: 16),
            ButtonComponent(
              label: context.strings.checkStatus,
              variant: ButtonComponentVariant.secondary,
              onTap: () async {
                try {
                  await checkStatus();
                } catch (e) {
                  debugPrint('failed to check status %e');
                  if (mounted) {
                    showGenericErrorDialog(context: context, error: e).ignore();
                  }
                }
              },
              shouldSurfaceExecutionStates: false,
            ),
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                widget.factor.totpAvailable
                    ? GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () {
                          routeToPage(
                            context,
                            TwoFactorAuthenticationPage(
                              widget.factor.challenge,
                            ),
                          );
                        },
                        child: Text(
                          context.strings.loginWithTOTP,
                          style: textTheme.body.copyWith(
                            color: colorScheme.primary700,
                            decoration: TextDecoration.underline,
                            decorationColor: colorScheme.primary700,
                          ),
                        ),
                      )
                    : const SizedBox.shrink(),
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    UserService.instance.recoverTwoFactor(
                      context,
                      widget.factor.challenge,
                      TwoFactorType.passkey,
                    );
                  },
                  child: Text(
                    context.strings.recoverAccount,
                    style: textTheme.body.copyWith(
                      color: colorScheme.primary700,
                      decoration: TextDecoration.underline,
                      decorationColor: colorScheme.primary700,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
