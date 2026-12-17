import 'package:ente_account_settings/account_settings.dart';
import 'package:ente_accounts/services/user_service.dart';
import 'package:ente_base/models/accounts.dart' show accountsKeyAttributes;
import 'package:ente_configuration/base_configuration.dart';
import 'package:ente_frb/accounts.dart' as frb;
import 'package:ente_lock_screen/lock_screen_host.dart';
import 'package:ente_lock_screen/lock_screen_settings.dart';
import 'package:flutter/widgets.dart';
import 'package:locker/services/authenticated_session.dart';
import 'package:locker/services/collections/collections_service.dart';
import 'package:locker/services/favorites_service.dart';
import 'package:locker/services/files/offline/offline_file_storage.dart';
import 'package:locker/src/rust/third_party/ente_frb_lib/account_deletion.dart'
    as account_deletion;
import 'package:locker/src/rust/third_party/ente_frb_lib/accounts.dart'
    as accounts;
import 'package:locker/src/rust/third_party/ente_frb_lib/active_sessions.dart'
    as active_sessions;
import 'package:locker/src/rust/third_party/ente_frb_lib/lock.dart' as lock;
import 'package:locker/src/rust/third_party/ente_frb_lib/recovery.dart'
    as recovery;
import 'package:logging/logging.dart';

class Configuration extends BaseConfiguration
    implements LockScreenHost, AccountSettingsHost {
  Configuration._privateConstructor();

  static final Configuration instance = Configuration._privateConstructor();

  @override
  LockScreenData? get lockScreenData {
    if (hasConfiguredAccount()) {
      return LockScreenData(logoutThisDevice: logoutThisDevice);
    }
    return hasAccountOnDevice ? const LockScreenData() : null;
  }

  @override
  late final LockPolicy lockPolicy = lock.lockPolicy(legacyPhotos: false);

  final _logger = Logger('Configuration');

  @override
  EnteAppIdentity get appIdentity => const EnteAppIdentity(
    app: "locker",
    clientPackageName: "io.ente.locker",
    passkeyRedirectUrl: "entelocker://passkey",
    referralSourcePrefix: "locker",
  );

  @override
  List<String> get secureStorageKeys => [
    ...BaseConfiguration.accountSecureStorageKeys,
  ];

  @override
  Future<AccountDeletionSummary?> getDeletionSummary() =>
      account_deletion.getDeletionSummary(session: authenticatedSession());

  @override
  Future<String> getDeleteChallenge() =>
      account_deletion.getDeleteChallenge(session: authenticatedSession());

  @override
  Future<void> deleteAccount({
    required String challenge,
    required String reason,
    String? feedback,
  }) => account_deletion.deleteAccount(
    session: authenticatedSession(),
    challenge: challenge,
    reason: reason,
    feedback: feedback,
  );

  @override
  Future<void> logoutLocally() => logout();

  @override
  Future<List<ActiveSession>> listActiveSessions() =>
      active_sessions.listActiveSessions(session: authenticatedSession());

  @override
  Future<void> revokeActiveSession(String id) => active_sessions
      .revokeActiveSession(session: authenticatedSession(), id: id);

  @override
  Future<void> logoutThisDevice(BuildContext context) =>
      UserService.instance.logout(context);

  @override
  Future<String> passkeyManagementUrl() =>
      accounts.passkeyManagementUrl(session: authenticatedSession());

  @override
  Future<void> changeEmail(String email, String ott) => accounts.changeEmail(
    session: authenticatedSession(),
    email: email,
    ott: ott,
  );

  @override
  Future<void> setEmailMfa(bool enabled) async {
    await accounts.setEmailMfa(
      session: authenticatedSession(),
      enabled: enabled,
    );
    await UserService.instance.setEmailMFAStatus(enabled);
  }

  @override
  Future<String> accountDetailsJson() =>
      accounts.accountDetailsJson(session: authenticatedSession());

  @override
  Future<frb.KeyAttributes> changePassword(
    String password, {
    required bool logoutOtherDevices,
  }) => accounts.changePassword(
    session: authenticatedSession(),
    password: password,
    keyAttributes: accountsKeyAttributes(getKeyAttributes()!.toMap()),
    logOutOtherDevices: logoutOtherDevices,
  );

  @override
  Future<void> setupSrp(String password) => accounts.setupSrp(
    session: authenticatedSession(),
    password: password,
    keyAttributes: accountsKeyAttributes(getKeyAttributes()!.toMap()),
  );

  @override
  String recoveryKeyToMnemonic(String recoveryKeyHex) =>
      recovery.recoveryKeyToMnemonic(recoveryKeyHex: recoveryKeyHex);

  @override
  String verificationId(String publicKey, {String? pqPublicKey}) =>
      recovery.verificationId(publicKey: publicKey, pqPublicKey: pqPublicKey);

  @override
  Future<String> ownVerificationId() async => recovery.ownVerificationId(
    session: await authenticatedSessionWithPqKey(),
  );

  @override
  Future<void> logout({bool autoLogout = false}) async {
    CollectionService.instance.clearCache();
    FavoritesService.instance.clearCache();
    await super.logout(autoLogout: autoLogout);
    clearAuthenticatedSession();
    try {
      await clearAllOfflineFileCopies();
    } catch (e, s) {
      _logger.warning('Failed to clear offline file copies on logout', e, s);
    }
    await LockScreenSettings.instance.clearAfterLogout();
  }
}
