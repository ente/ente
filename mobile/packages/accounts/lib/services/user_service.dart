import 'dart:async';
import "dart:io";

import 'package:dio/dio.dart';
import 'package:ente_account_settings/account_settings.dart';
import 'package:ente_accounts/models/errors.dart';
import 'package:ente_accounts/models/user_details.dart';
import 'package:ente_accounts/pages/login_page.dart';
import 'package:ente_accounts/pages/ott_verification_page.dart';
import 'package:ente_accounts/pages/passkey_page.dart';
import 'package:ente_accounts/pages/password_entry_page.dart';
import 'package:ente_accounts/pages/password_reentry_page.dart';
import 'package:ente_accounts/pages/recovery_page.dart';
import 'package:ente_accounts/pages/two_factor_authentication_page.dart';
import 'package:ente_accounts/pages/two_factor_recovery_page.dart';
import 'package:ente_accounts/services/install_source_handler.dart';
import 'package:ente_base/models/accounts.dart';
import 'package:ente_base/models/key_attributes.dart';
import 'package:ente_configuration/base_configuration.dart';
import 'package:ente_events/event_bus.dart';
import 'package:ente_events/models/signed_in_event.dart';
import 'package:ente_events/models/user_details_changed_event.dart';
import 'package:ente_network/network.dart';
import 'package:ente_strings/ente_strings.dart';
import "package:ente_ui/components/alert_bottom_sheet.dart";
import 'package:ente_ui/components/buttons/resend_code_button.dart';
import 'package:ente_ui/components/progress_dialog.dart';
import 'package:ente_ui/pages/base_home_page.dart';
import 'package:ente_ui/utils/dialog_util.dart';
import 'package:ente_ui/utils/toast_util.dart';
import 'package:logging/logging.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

typedef PublicKeys = ({String publicKey, String? pqPublicKey});

class UserService {
  static const keyHasEnabledTwoFactor = "has_enabled_two_factor";
  static const keyUserDetails = "user_details";
  static const kReferralSource = "referral_source";
  static const kIsEmailMFAEnabled = "is_email_mfa_enabled";
  final _dio = Network.instance.getDio();
  final _enteDio = Network.instance.enteDio;
  final _logger = Logger((UserService).toString());
  late SharedPreferences _preferences;
  late ValueNotifier<String?> emailValueNotifier;
  late BaseConfiguration _config;
  late BaseHomePage _homePage;
  late CreateAccountsClient _createAccountsClient;
  AccountsClient? _accountsClient;
  String? _accountsClientOrigin;
  InstallSourceHandler? _installSourceHandler;

  UserService._privateConstructor();

  static final UserService instance = UserService._privateConstructor();

  Future<void> init(
    BaseConfiguration config,
    BaseHomePage homePage, {
    required CreateAccountsClient createAccountsClient,
    InstallSourceHandler? installSourceHandler,
  }) async {
    _config = config;
    _homePage = homePage;
    _createAccountsClient = createAccountsClient;
    _accountsClient = null;
    _installSourceHandler = installSourceHandler;
    emailValueNotifier = ValueNotifier<String?>(config.getEmail());
    _preferences = await SharedPreferences.getInstance();
  }

  Future<void> sendOtt(
    BuildContext? context,
    String email, {
    bool isChangeEmail = false,
    bool isCreateAccountScreen = false,
    bool isResetPasswordScreen = false,
    String? purpose,
    bool isResend = false,
  }) async {
    final dialog = context != null && context.mounted
        ? createProgressDialog(context, context.strings.pleaseWait)
        : null;
    await dialog?.show();
    try {
      await _withAccountsClient(
        (client) => client.sendOtp(
          email: email,
          purpose: isChangeEmail ? "change" : purpose ?? "",
          mobile: Platform.isIOS || Platform.isAndroid,
        ),
      );
      ResendCodeButton.recordSend(email);
      await dialog?.hide();
      if (context == null || !context.mounted) return;
      if (isResend) {
        showShortToast(context, context.strings.codeResent);
        return;
      }
      unawaited(
        Navigator.of(context).push(
          MaterialPageRoute(
            builder: (BuildContext context) {
              return OTTVerificationPage(
                email,
                isChangeEmail: isChangeEmail,
                isCreateAccountScreen: isCreateAccountScreen,
                isResetPasswordScreen: isResetPasswordScreen,
              );
            },
          ),
        ),
      );
      return;
    } catch (e, s) {
      await dialog?.hide();
      if (context == null || !context.mounted) return;
      final message = switch (e) {
        const AccountsError.emailCodeRateLimited() =>
          context.strings.tooManyCodeRequests,
        const AccountsError.alreadyRegistered() =>
          context.strings.emailAlreadyRegistered,
        const AccountsError.notRegistered() =>
          context.strings.emailNotRegistered,
        const AccountsError.signupIncomplete() =>
          context.strings.accountSetupIncompleteCreateAccount,
        const AccountsError.emailAlreadyInUse() =>
          context.strings.thisEmailIsAlreadyInUse,
        _ => null,
      };
      if (message == null) {
        _logger.warning("Failed to send OTT", e, s);
        unawaited(showGenericErrorDialog(context: context, error: e));
      } else {
        _logger.info(e);
        unawaited(
          showAlertBottomSheet(
            context,
            title: context.strings.oops,
            message: message,
            assetPath: 'assets/warning-grey.png',
          ),
        );
      }
    }
  }

  Future<void> sendFeedback(
    BuildContext context,
    String feedback, {
    String type = "SubCancellation",
  }) async {
    await _dio.post(
      "${_config.getHttpEndpoint()}/anonymous/feedback",
      data: {"feedback": feedback, "type": "type"},
    );
  }

  Future<PublicKeys?> getPublicKey(String email) async {
    try {
      final response = await _enteDio.get(
        "/users/public-key",
        queryParameters: {"email": email},
      );
      final publicKey = response.data["publicKey"] as String?;
      if (publicKey == null) return null;
      return (
        publicKey: publicKey,
        pqPublicKey: response.data["pqPublicKey"] as String?,
      );
    } on DioException catch (e) {
      if (e.response != null && e.response?.statusCode == 404) {
        return null;
      }
      rethrow;
    }
  }

  Future<UserDetails> getUserDetails() async {
    final email = _config.getEmail();
    final String json;
    try {
      json = await _withCurrentAccount(
        AccountSettings.instance.host.session().accountDetailsJson,
      );
    } on AccountsError_SessionInvalid {
      throw UnauthorizedError();
    }
    if (_config.getEmail() != email) {
      throw const AccountsError.sessionExpired();
    }
    final userDetails = UserDetails.fromJson(json);
    await _preferences.setString(keyUserDetails, userDetails.toJson());
    final profile = userDetails.profileData;
    if (profile != null) {
      await _preferences.setBool(kIsEmailMFAEnabled, profile.isEmailMFAEnabled);
    }
    final serverEmail = userDetails.email.trim().toLowerCase();
    if (serverEmail != _config.getEmail()) {
      await setEmail(serverEmail);
    }
    return userDetails;
  }

  UserDetails? getCachedUserDetails() {
    if (_preferences.containsKey(keyUserDetails)) {
      return UserDetails.fromJson(_preferences.getString(keyUserDetails)!);
    }
    return null;
  }

  Future<void> logout(BuildContext context) async {
    try {
      final token = _config.getToken();
      if (token != null) {
        await logoutRemotely(
          _getAccountsClient(),
          token: token,
          isProduction: _config.isEnteProduction(),
        );
        if (_config.getToken() != token) return;
      }
      _accountsClient = null;
      await _config.logout();
      if (!context.mounted) return;
      unawaited(
        Navigator.of(context).pushNamedAndRemoveUntil('/', (route) => false),
      );
    } catch (e) {
      _logger.severe(e);
      // Let the logout dialog close before showing the error.
      Future.delayed(const Duration(milliseconds: 150), () {
        if (context.mounted) {
          unawaited(showGenericErrorDialog(context: context, error: e));
        }
      });
      rethrow;
    }
  }

  Future<LoginResult?> pollPasskey(LoginChallenge challenge) {
    return _withAccountsClient(
      (client) => client.pollPasskey(challenge: challenge),
    );
  }

  Future<void> onPassKeyVerified(
    BuildContext? context,
    LoginResult result,
  ) async {
    final ProgressDialog? dialog = context != null && context.mounted
        ? createProgressDialog(context, context.strings.pleaseWait)
        : null;
    await dialog?.show();
    try {
      final page = await _loginPage(result);
      await dialog?.hide();
      if (context != null && context.mounted) {
        _showLoginPage(context, page);
      }
    } catch (e) {
      _logger.severe(e);
      await dialog?.hide();
      rethrow;
    }
  }

  Future<void> verifyEmail(
    BuildContext context,
    String ott, {
    bool isResettingPasswordScreen = false,
  }) async {
    final dialog = createProgressDialog(context, context.strings.pleaseWait);
    await dialog.show();
    try {
      final result = await _withAccountsClient(
        (client) => client.verifyEmail(
          email: _config.getEmail()!,
          code: ott,
          source: !_config.isLoggedIn()
              ? '${_config.appIdentity.referralSourcePrefix}:${_getRefSource()}'
              : null,
        ),
      );
      await dialog.hide();
      final page = await _loginPage(
        result,
        isResettingPasswordScreen: isResettingPasswordScreen,
      );
      if (context.mounted) _showLoginPage(context, page);
    } catch (e) {
      await dialog.hide();
      _logger.severe(e);
      if (!context.mounted) return;
      if (e == const AccountsError.emailCodeExpired()) {
        await showAlertBottomSheet(
          context,
          title: context.strings.oops,
          message: context.strings.yourVerificationCodeHasExpired,
          assetPath: 'assets/warning-grey.png',
        );
        if (context.mounted) {
          Navigator.of(context).pop();
        }
      } else if (e == const AccountsError.incorrectEmailCode()) {
        // ignore: unawaited_futures
        showAlertBottomSheet(
          context,
          title: context.strings.incorrectCode,
          message: context.strings.sorryTheCodeYouveEnteredIsIncorrect,
          assetPath: 'assets/warning-grey.png',
        );
      } else {
        await showAlertBottomSheet(
          context,
          title: context.strings.oops,
          message: context.strings.verificationFailedPleaseTryAgain,
          assetPath: 'assets/warning-grey.png',
        );
      }
    }
  }

  Future<void> setEmail(String email) async {
    final normalized = email.trim().toLowerCase();
    await _config.setEmail(normalized);
    emailValueNotifier.value = normalized;
  }

  Future<void> changeEmail(
    BuildContext context,
    String email,
    String ott,
  ) async {
    final normalizedEmail = email.trim().toLowerCase();
    final dialog = createProgressDialog(context, context.strings.pleaseWait);
    await dialog.show();
    try {
      final userID = _config.getUserID();
      await AccountSettings.instance.host.session().changeEmail(
        email: normalizedEmail,
        ott: ott,
      );
      if (_config.getUserID() != userID || _config.getToken() == null) {
        await dialog.hide();
        return;
      }
      await setEmail(normalizedEmail);
      await dialog.hide();
      Bus.instance.fire(UserDetailsChangedEvent());
      if (context.mounted) {
        showShortToast(
          context,
          context.strings.emailChangedTo(newEmail: normalizedEmail),
        );
        Navigator.of(context).popUntil((route) => route.isFirst);
      }
    } catch (e) {
      await dialog.hide();
      _logger.warning(e);
      if (!context.mounted) return;
      final (title, message) = changeEmailError(context, e);
      await showErrorDialog(context, title, message);
    }
  }

  Future<SignupResult> finishSignup(Signup signup) {
    return _withAccountsClient((client) => client.finishSignup(signup: signup));
  }

  Future<void> saveSignup(SignupResult result) async {
    await _config.setUserID(result.userId.toInt());
    await _config.setKeyAttributes(
      KeyAttributes.fromMap(result.keyAttributes.toMap()),
    );
    await _saveUnlockedAccount(result.account);
    unawaited(autoAttributeSource(isSignUp: true));
  }

  Future<PasswordLogin?> prepareLogin(String email) {
    return _withAccountsClient((client) => client.prepareLogin(email: email));
  }

  Future<void> unlockAccount(
    String password,
    KeyAttributes attributes, {
    String? srpEmail,
  }) async {
    final response = AuthResponse(
      id: _config.getUserID()!,
      keyAttributes: accountsKeyAttributes(attributes.toMap()),
      encryptedToken: _config.getEncryptedToken(),
      pqEncryptedToken: _config.getPqEncryptedToken(),
      token: _config.hasEncryptedToken() ? null : _config.getToken(),
    );
    final result = await _withAccountsClient(
      (client) => client.unlockWithPassword(
        response: response,
        password: password,
        srpEmail: srpEmail,
      ),
    );
    await _saveUnlockedAccount(result);
  }

  Future<Widget> _loginPage(
    LoginResult result, {
    bool isResettingPasswordScreen = false,
  }) async {
    switch (result) {
      case LoginResult_Signup():
        return PasswordEntryPage.signup(_config, result, _homePage);
      case LoginResult_SecondFactor():
        if (result.passkeySessionId != null) {
          return PasskeyPage(_config, result);
        }
        return TwoFactorAuthenticationPage(result.challenge);
      case LoginResult_PasswordRequired(:final response):
        await _saveLogin(response);
        if (isResettingPasswordScreen) {
          return RecoveryPage(_config, _homePage);
        }
        return PasswordReentryPage(_config, _homePage);
      case LoginResult_Unlocked(:final response, :final account):
        await _saveLogin(response);
        await _saveUnlockedAccount(account);
        unawaited(autoAttributePendingSource());
        return _homePage;
    }
  }

  Future<void> _saveUnlockedAccount(UnlockedAccount result) async {
    await _config.setKey(result.masterKey);
    await _config.setSecretKey(result.secretKey);
    await _config.setToken(result.token);
    Bus.instance.fire(SignedInEvent());
  }

  Future<void> loginWithPassword(
    BuildContext? context,
    PasswordLogin login,
    String userPassword,
    ProgressDialog dialog,
  ) async {
    final result = await _withAccountsClient(
      (client) =>
          client.loginWithPassword(login: login, password: userPassword),
    );
    final page = await _loginPage(result);
    await dialog.hide();
    if (context != null && context.mounted) {
      _showLoginPage(context, page);
    }
  }

  void _showLoginPage(BuildContext context, Widget page) {
    unawaited(
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => page),
        identical(page, _homePage)
            ? (route) => false
            : (route) => route.isFirst,
      ),
    );
  }

  Future<void> changePassword(
    String password, {
    required bool logoutOtherDevices,
  }) async {
    final host = AccountSettings.instance.host;
    final attributes = await _withCurrentAccount(
      () => host.session().changePassword(
        password: password,
        keyAttributes: host.keyAttributes,
        logOutOtherDevices: logoutOtherDevices,
      ),
    );
    await _config.setKeyAttributes(KeyAttributes.fromMap(attributes.toMap()));
  }

  Future<void> recoverAccount(String recoveryKey) async {
    final result = await _withAccountsClient(
      (client) => client.recoverAccount(
        response: AuthResponse(
          id: _config.getUserID()!,
          keyAttributes: accountsKeyAttributes(
            _config.getKeyAttributes()!.toMap(),
          ),
          encryptedToken: _config.getEncryptedToken(),
          pqEncryptedToken: _config.getPqEncryptedToken(),
          token: _config.hasEncryptedToken() ? null : _config.getToken(),
        ),
        recoveryKey: recoveryKey,
      ),
    );
    await _saveUnlockedAccount(result);
  }

  Future<String> passkeyManagementUrl() => _withCurrentAccount(
    AccountSettings.instance.host.session().passkeyManagementUrl,
  );

  Future<T> _withCurrentAccount<T>(Future<T> Function() request) async {
    final userID = _config.getUserID();
    final token = _config.getToken();
    final origin = _config.getHttpEndpoint();
    final result = await request();
    if (_config.getUserID() != userID ||
        _config.getHttpEndpoint() != origin ||
        _config.getToken() != token) {
      throw const AccountsError.sessionExpired();
    }
    return result;
  }

  Future<void> verifyTwoFactor(
    BuildContext context,
    LoginChallenge challenge,
    String code,
  ) async {
    final dialog = createProgressDialog(context, context.strings.pleaseWait);
    await dialog.show();
    try {
      final result = await _withAccountsClient(
        (client) => client.verifyTotp(challenge: challenge, code: code),
      );
      final page = await _loginPage(result);
      await dialog.hide();
      if (context.mounted) {
        showShortToast(context, context.strings.authenticationSuccessful);
        _showLoginPage(context, page);
      }
    } catch (e) {
      await dialog.hide();
      _logger.severe(e);
      if (!context.mounted) return;
      if (e == const AccountsError.sessionExpired()) {
        showToast(context, "Session expired");
        // ignore: unawaited_futures
        Navigator.of(context).pushAndRemoveUntil(
          MaterialPageRoute(
            builder: (BuildContext context) {
              return LoginPage(_config);
            },
          ),
          (route) => route.isFirst,
        );
      } else if (e == const AccountsError.incorrectTotp()) {
        // ignore: unawaited_futures
        showAlertBottomSheet(
          context,
          title: context.strings.incorrectCode,
          message: context.strings.authenticationFailedPleaseTryAgain,
          assetPath: 'assets/warning-grey.png',
        );
      } else {
        await showAlertBottomSheet(
          context,
          title: context.strings.oops,
          message: context.strings.authenticationFailedPleaseTryAgain,
          assetPath: 'assets/warning-grey.png',
        );
      }
    }
  }

  Future<T> _withAccountsClient<T>(
    Future<T> Function(AccountsClient client) request,
  ) async {
    final client = _getAccountsClient();
    final email = _config.getEmail();
    final result = await request(client);
    if (client != _getAccountsClient() || email != _config.getEmail()) {
      throw const AccountsError.sessionExpired();
    }
    return result;
  }

  AccountsClient _getAccountsClient() {
    final origin = _config.getHttpEndpoint();
    if (_accountsClient == null || _accountsClientOrigin != origin) {
      final headers = _enteDio.options.headers;
      final client = _createAccountsClient(
        config: AccountsClientConfig(
          origin: origin,
          clientPackage: headers['X-Client-Package'] as String,
          clientVersion: headers['X-Client-Version'] as String,
          userAgent: headers[HttpHeaders.userAgentHeader] as String,
        ),
      );
      _accountsClient = client;
      _accountsClientOrigin = origin;
    }
    return _accountsClient!;
  }

  Future<void> recoverTwoFactor(
    BuildContext context,
    LoginChallenge challenge,
    TwoFactorType type,
  ) async {
    final dialog = createProgressDialog(context, context.strings.pleaseWait);
    await dialog.show();
    try {
      final client = _getAccountsClient();
      final response = await client.getTwoFactorRecovery(
        challenge: challenge,
        twoFactorType: type,
      );
      await dialog.hide();
      if (context.mounted) {
        // ignore: unawaited_futures
        Navigator.of(context).pushAndRemoveUntil(
          MaterialPageRoute(
            builder: (BuildContext context) {
              return TwoFactorRecoveryPage(client, type, challenge, response);
            },
          ),
          (route) => route.isFirst,
        );
      }
    } catch (e) {
      await dialog.hide();
      _logger.severe(e);
      if (!context.mounted) {
        return;
      }
      if (e == const AccountsError.sessionExpired()) {
        showToast(context, context.strings.sessionExpired);
        // ignore: unawaited_futures
        Navigator.of(context).pushAndRemoveUntil(
          MaterialPageRoute(
            builder: (BuildContext context) {
              return LoginPage(_config);
            },
          ),
          (route) => route.isFirst,
        );
      } else if (e == const AccountsError.twoFactorRecoveryNotConfigured()) {
        // ignore: unawaited_futures
        showAlertBottomSheet(
          context,
          title: context.strings.contactSupport,
          message: context.strings.pleaseContactSupportAndWeWillBeHappyToHelp,
          assetPath: 'assets/warning-grey.png',
        );
      } else {
        // ignore: unawaited_futures
        showAlertBottomSheet(
          context,
          title: context.strings.oops,
          message: context.strings.somethingWentWrongPleaseTryAgain,
          assetPath: 'assets/warning-grey.png',
        );
      }
    } finally {
      await dialog.hide();
    }
  }

  Future<void> removeTwoFactor(
    BuildContext context,
    AccountsClient client,
    TwoFactorType type,
    LoginChallenge challenge,
    String recoveryKey,
    TwoFactorRecoveryResponse recoveryResponse,
  ) async {
    final dialog = createProgressDialog(context, context.strings.pleaseWait);
    await dialog.show();
    try {
      if (client != _getAccountsClient()) {
        throw const AccountsError.sessionExpired();
      }
      final result = await client.recoverTwoFactor(
        twoFactorType: type,
        challenge: challenge,
        recoveryResponse: recoveryResponse,
        recoveryKey: recoveryKey,
      );
      if (client != _getAccountsClient()) {
        throw const AccountsError.sessionExpired();
      }
      final page = await _loginPage(result);
      await dialog.hide();
      if (context.mounted) {
        showShortToast(
          context,
          context.strings.twofactorAuthenticationSuccessfullyReset,
        );
        _showLoginPage(context, page);
      }
    } catch (e) {
      await dialog.hide();
      _logger.severe(e);
      if (!context.mounted) {
        return;
      }
      if (e == const AccountsError.incorrectRecoveryKey() ||
          e == const AccountsError.malformedRecoveryKey()) {
        await showAlertBottomSheet(
          context,
          title: context.strings.incorrectRecoveryKey,
          message: e == const AccountsError.malformedRecoveryKey()
              ? context.strings.invalidRecoveryKey
              : context.strings.theRecoveryKeyYouEnteredIsIncorrect,
          assetPath: 'assets/warning-grey.png',
        );
      } else if (e == const AccountsError.sessionExpired()) {
        showToast(context, "Session expired");
        // ignore: unawaited_futures
        Navigator.of(context).pushAndRemoveUntil(
          MaterialPageRoute(
            builder: (BuildContext context) {
              return LoginPage(_config);
            },
          ),
          (route) => route.isFirst,
        );
      } else {
        // ignore: unawaited_futures
        showAlertBottomSheet(
          context,
          title: context.strings.oops,
          message: context.strings.somethingWentWrongPleaseTryAgain,
          assetPath: 'assets/warning-grey.png',
        );
      }
    } finally {
      await dialog.hide();
    }
  }

  Future<void> _saveLogin(AuthResponse response) async {
    await _config.setUserID(response.id.toInt());
    await _config.setEncryptedToken(
      response.encryptedToken,
      response.pqEncryptedToken,
    );
    await _config.setKeyAttributes(
      KeyAttributes.fromMap(response.keyAttributes!.toMap()),
    );
    unawaited(autoAttributeSource(isSignUp: false));
  }

  Future<bool> hasInstallSource() async {
    return await _installSourceHandler?.hasInstallSource() ?? false;
  }

  Future<void> autoAttributeSource({required bool isSignUp}) async {
    await _installSourceHandler?.autoAttributeSource(isSignUp: isSignUp);
  }

  Future<void> autoAttributePendingSource() async {
    await _installSourceHandler?.autoAttributePendingSource();
  }

  bool hasEmailMFAEnabled() {
    return _preferences.getBool(kIsEmailMFAEnabled) ?? false;
  }

  Future<void> setEmailMFAStatus(bool isEnabled) async {
    await _preferences.setBool(kIsEmailMFAEnabled, isEnabled);
  }

  Future<void> setRefSource(String refSource) async {
    await _preferences.setString(kReferralSource, refSource);
  }

  String _getRefSource() {
    return _preferences.getString(kReferralSource) ?? "";
  }
}
