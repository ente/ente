import 'dart:async';
import 'dart:typed_data';

import 'package:ente_account_settings/account_settings.dart';
import 'package:ente_accounts/services/user_service.dart';
import 'package:ente_auth/services/authenticated_session.dart';
import 'package:ente_auth/services/autofill_service.dart';
import 'package:ente_auth/services/remote_icon_service.dart';
import 'package:ente_auth/services/watch/service.dart';
import 'package:ente_auth/src/rust/third_party/ente_frb_lib/account_deletion.dart'
    as account_deletion;
import 'package:ente_auth/src/rust/third_party/ente_frb_lib/accounts.dart'
    as accounts;
import 'package:ente_auth/src/rust/third_party/ente_frb_lib/active_sessions.dart'
    as active_sessions;
import 'package:ente_auth/src/rust/third_party/ente_frb_lib/lock.dart' as lock;
import 'package:ente_auth/src/rust/third_party/ente_frb_lib/recovery.dart'
    as recovery;
import 'package:ente_base/models/accounts.dart' show accountsKeyAttributes;
import 'package:ente_base/models/database.dart';
import 'package:ente_configuration/base_configuration.dart';
import 'package:ente_crypto_api/ente_crypto_api.dart';
import 'package:ente_frb/accounts.dart' as frb;
import 'package:ente_lock_screen/lock_screen_host.dart';
import 'package:ente_lock_screen/lock_screen_settings.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class Configuration extends BaseConfiguration
    implements LockScreenHost, AccountSettingsHost {
  Configuration._privateConstructor();

  static final Configuration instance = Configuration._privateConstructor();

  @override
  LockScreenData? get lockScreenData {
    if (hasOptedForOfflineMode()) return const LockScreenData();
    if (hasConfiguredAccount()) {
      return LockScreenData(logoutThisDevice: logoutThisDevice);
    }
    return hasAccountOnDevice ? const LockScreenData() : null;
  }

  @override
  late final LockPolicy lockPolicy = lock.lockPolicy(legacyPhotos: false);

  @override
  EnteAppIdentity get appIdentity => const EnteAppIdentity(
    app: "auth",
    clientPackageName: "io.ente.auth",
    passkeyRedirectUrl: "enteauth://passkey",
    referralSourcePrefix: "auth",
  );

  static const authSecretKeyKey = "auth_secret_key";
  static const offlineAuthSecretKey = "offline_auth_secret_key";
  static const hasOptedForOfflineModeKey = "has_opted_for_offline_mode";
  static const autoBackupPasswordKey = "autoBackupPassword";
  static const remoteIconCacheKeyKey = "remote_icon_cache_key";

  late SharedPreferences _preferences;
  String? _authSecretKey;
  String? _offlineAuthKey;
  final FlutterSecureStorage _secureStorage = const FlutterSecureStorage(
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.first_unlock_this_device,
    ),
  );

  @override
  Future<void> init(List<EnteBaseDatabase> dbs) async {
    await super.init(dbs);
    _preferences = await SharedPreferences.getInstance();
    sqfliteFfiInit();
    await _initOfflineAccount();
    await _initOnlineAccount();
  }

  Future<void> _initOfflineAccount() async {
    _offlineAuthKey = await _secureStorage.read(key: offlineAuthSecretKey);
  }

  Future<void> _initOnlineAccount() async {
    if (hasConfiguredAccount()) {
      _authSecretKey = await _secureStorage.read(key: authSecretKeyKey);
    }
  }

  @override
  // This includes both base keys (key, secretKey) and auth-specific keys.
  List<String> get secureStorageKeys => [
    ...BaseConfiguration.accountSecureStorageKeys,
    authSecretKeyKey,
    // Note: offlineAuthSecretKey is intentionally not included here
    // as it persists across logouts for offline mode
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
    clearAuthenticatedSession();
    await WatchService.clearBeforeLogout();
    await AutoFillService.clearBeforeLogout();
    _authSecretKey = null;
    await RemoteIconService.instance.closeAndClear();
    await super.logout();
    await LockScreenSettings.instance.clearAfterLogout();
  }

  Future<void> setAuthSecretKey(String? authSecretKey) async {
    _authSecretKey = authSecretKey;
    await _secureStorage.write(key: authSecretKeyKey, value: authSecretKey);
  }

  Uint8List? getAuthSecretKey() {
    return _authSecretKey == null
        ? null
        : CryptoUtil.base642bin(_authSecretKey!);
  }

  Uint8List? getOfflineSecretKey() {
    return _offlineAuthKey == null
        ? null
        : CryptoUtil.base642bin(_offlineAuthKey!);
  }

  bool hasOptedForOfflineMode() {
    return _preferences.getBool(hasOptedForOfflineModeKey) ?? false;
  }

  Future<void> optForOfflineMode() async {
    if ((await _secureStorage.containsKey(key: offlineAuthSecretKey))) {
      _offlineAuthKey = await _secureStorage.read(key: offlineAuthSecretKey);
    } else {
      _offlineAuthKey = CryptoUtil.bin2base64(CryptoUtil.generateKey());
      await _secureStorage.write(
        key: offlineAuthSecretKey,
        value: _offlineAuthKey,
      );
    }
    await _preferences.setBool(hasOptedForOfflineModeKey, true);
  }

  Future<Uint8List> getOrCreateRemoteIconCacheKey() async {
    final stored = await _secureStorage.read(key: remoteIconCacheKeyKey);
    if (stored != null) return CryptoUtil.base642bin(stored);
    final key = CryptoUtil.generateKey();
    await _secureStorage.write(
      key: remoteIconCacheKeyKey,
      value: CryptoUtil.bin2base64(key),
    );
    return key;
  }

  Future<void> clearRemoteIconCacheKey() =>
      _secureStorage.delete(key: remoteIconCacheKeyKey);

  Future<String?> getBackupPassword() async {
    return _secureStorage.read(key: autoBackupPasswordKey);
  }

  Future<void> setBackupPassword(String password) async {
    await _secureStorage.write(key: autoBackupPasswordKey, value: password);
  }

  Future<void> clearBackupPassword() async {
    await _secureStorage.delete(key: autoBackupPasswordKey);
  }
}
