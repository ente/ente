import 'dart:async';
import 'dart:typed_data';

import 'package:ente_account_settings/account_settings.dart';
import 'package:ente_accounts/services/user_service.dart';
import 'package:ente_auth/services/authenticated_session.dart';
import 'package:ente_auth/services/remote_icon_service.dart';
import 'package:ente_auth/services/watch/service.dart';
import 'package:ente_auth/src/rust/third_party/ente_frb_lib/account_deletion.dart'
    as account_deletion;
import 'package:ente_auth/src/rust/third_party/ente_frb_lib/active_sessions.dart'
    as active_sessions;
import 'package:ente_auth/src/rust/third_party/ente_frb_lib/lock.dart' as lock;
import 'package:ente_auth/src/rust/third_party/ente_frb_lib/recovery.dart'
    as recovery;
import 'package:ente_auth/src/rust/third_party/ente_frb_lib/security.dart'
    as security;
import 'package:ente_base/models/accounts.dart' show accountsKeyAttributes;
import 'package:ente_base/models/database.dart';
import 'package:ente_configuration/base_configuration.dart';
import 'package:ente_crypto_api/ente_crypto_api.dart';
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
  Uint8List? _remoteIconCacheKey;
  int _remoteIconKeyEpoch = 0;
  late FlutterSecureStorage _secureStorage;

  @override
  Future<void> init(List<EnteBaseDatabase> dbs) async {
    await super.init(dbs);
    _preferences = await SharedPreferences.getInstance();
    _secureStorage = const FlutterSecureStorage(
      iOptions: IOSOptions(
        accessibility: KeychainAccessibility.first_unlock_this_device,
      ),
    );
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
    remoteIconCacheKeyKey,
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
    required String encryptedChallenge,
    required String reason,
    String? feedback,
  }) => account_deletion.deleteAccount(
    session: authenticatedSession(),
    encryptedChallenge: encryptedChallenge,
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
  Future<void> setEmailMfa(bool enabled) async {
    await security.setEmailMfa(
      session: authenticatedSession(),
      enabled: enabled,
    );
    await UserService.instance.setEmailMFAStatus(enabled);
  }

  @override
  Future<void> setupSrp(String password) => security.setupSrp(
    session: authenticatedSession(),
    password: password,
    keyAttributes: accountsKeyAttributes(getKeyAttributes()!.toMap()),
  );

  @override
  String recoveryKeyToMnemonic(String recoveryKeyHex) =>
      recovery.recoveryKeyToMnemonic(recoveryKeyHex: recoveryKeyHex);

  @override
  String verificationId(String publicKey) =>
      recovery.verificationId(publicKey: publicKey);

  @override
  Future<void> logout({bool autoLogout = false}) async {
    clearAuthenticatedSession();
    await WatchService.clearBeforeLogout();
    _authSecretKey = null;
    _remoteIconCacheKey = null;
    _remoteIconKeyEpoch++;
    await RemoteIconService.instance.clearAllCache();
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

  Future<void> clearRemoteIconCacheKey() async {
    _remoteIconCacheKey = null;
    _remoteIconKeyEpoch++;
    try {
      await _secureStorage.delete(key: remoteIconCacheKeyKey);
    } catch (_) {}
  }

  Future<Uint8List?> getOrCreateRemoteIconCacheKey() async {
    final epoch = _remoteIconKeyEpoch;
    final cached = _remoteIconCacheKey;
    if (cached != null) return cached;
    final stored = await _secureStorage.read(key: remoteIconCacheKeyKey);
    if (_remoteIconKeyEpoch != epoch) return null;
    if (stored != null && stored.isNotEmpty) {
      try {
        final decoded = CryptoUtil.base642bin(stored);
        if (decoded.length == 32) {
          _remoteIconCacheKey = decoded;
          return decoded;
        }
      } catch (_) {}
    }
    final generated = CryptoUtil.generateKey();
    if (_remoteIconKeyEpoch != epoch) return null;
    await _secureStorage.write(
      key: remoteIconCacheKeyKey,
      value: CryptoUtil.bin2base64(generated),
    );
    if (_remoteIconKeyEpoch != epoch) {
      try {
        await _secureStorage.delete(key: remoteIconCacheKeyKey);
      } catch (_) {}
      return null;
    }
    _remoteIconCacheKey = generated;
    return generated;
  }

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
