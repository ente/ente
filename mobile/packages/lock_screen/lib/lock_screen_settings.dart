import "dart:async";
import "dart:convert";

import "package:ente_frb/lock.dart" as policy;
import "package:ente_lock_screen/boot_clock.dart";
import "package:ente_lock_screen/lock_screen_host.dart";
import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:ente_screen_cover/ente_screen_cover.dart";
import "package:ente_secure_storage/secure_storage.dart";
import "package:flutter/foundation.dart";
import "package:flutter/widgets.dart";
import "package:flutter_secure_storage/flutter_secure_storage.dart";
import "package:local_auth/local_auth.dart";
import "package:logging/logging.dart";
import "package:shared_preferences/shared_preferences.dart";

export "package:ente_frb/lock.dart" show LockMethod;

class LockScreenSettings extends ChangeNotifier {
  LockScreenSettings._privateConstructor();

  static final LockScreenSettings instance =
      LockScreenSettings._privateConstructor();

  static const configKey = "lock_config";
  static const stateKey = "lock_state";
  static const _legacyCleanupComplete = "lock_legacy_cleanup_complete";
  static const _pendingLogoutCleanup = "lock_pending_logout_cleanup";
  static const keyHideAppContent = "ls_hide_app_content";
  static const keyShowOfflineModeWarning = "ls_show_offline_mode_warning";
  static const String kIsLightMode = "is_light_mode";

  static const _legacySecureKeys = ["ls_salt", "ls_pin", "ls_password"];
  static const _legacyPreferenceKeys = [
    "ls_auto_lock_time",
    "ls_invalid_attempts",
    "ls_last_invalid_attempt_time",
    "ls_is_app_lock_set",
    "ls_has_migrated_lock_screen_changes",
    "should_show_lock_screen",
  ];

  static FlutterSecureStorage _lockStorage({String? groupId}) =>
      FlutterSecureStorage(
        iOptions: IOSOptions(
          accountName: "io.ente.lock",
          groupId: groupId,
          accessibility: KeychainAccessibility.first_unlock_this_device,
        ),
        mOptions: MacOsOptions(
          accountName: "io.ente.lock",
          groupId: groupId,
          accessibility: KeychainAccessibility.first_unlock_this_device,
        ),
      );

  static final _defaultStorage = _lockStorage();
  static const _legacyStorage = FlutterSecureStorage();
  FlutterSecureStorage _storage = _defaultStorage;
  FlutterSecureStorage? _unsharedLockStorage;

  final List<Duration> autoLockDurations = const [
    Duration(milliseconds: 650),
    Duration(seconds: 5),
    Duration(seconds: 15),
    Duration(minutes: 1),
    Duration(minutes: 5),
    Duration(minutes: 30),
  ];

  int Function() _clock = bootClockMillis;

  int now() => _clock();

  @visibleForTesting
  set clock(int Function() clock) => _clock = clock;

  late LockScreenHost _host;
  late SharedPreferences _preferences;
  late policy.LockRecord? _config;
  static const _noAttempts = policy.Attempt(failedAttempts: 0);
  late policy.Attempt _state;
  bool _loaded = false;
  Future<void>? _pending;
  bool _hideAppContentDefault = false;
  String _appLogoAsset = 'assets/svg/app-logo.svg';
  double? _appLogoHeight;

  Future<void> init(
    LockScreenHost config, {
    bool hideAppContentDefault = false,
    String appLogoAsset = 'assets/svg/app-logo.svg',
    double? appLogoHeight,
    ({String shared, String unshared})? iosKeychainGroups,
  }) async {
    _host = config;
    _hideAppContentDefault = hideAppContentDefault;
    _appLogoAsset = appLogoAsset;
    _appLogoHeight = appLogoHeight;
    if (iosKeychainGroups != null) {
      _storage = _lockStorage(groupId: iosKeychainGroups.shared);
      _unsharedLockStorage = _lockStorage(groupId: iosKeychainGroups.unshared);
    } else {
      _storage = _defaultStorage;
      _unsharedLockStorage = null;
    }
    _preferences = await SharedPreferences.getInstance();
    _loaded = false;

    // Workaround for privacyScreen not working when app is killed and opened.
    await setHideAppContent(getShouldHideAppContent());
  }

  Future<void> _load() async {
    // Keychain entries survive uninstall, so clear them after a reinstall.
    final pendingCleanup = _preferences.getBool(_pendingLogoutCleanup) ?? false;
    if (pendingCleanup || _host.lockScreenData == null) {
      await _clear();
      for (final key in _legacyPreferenceKeys) {
        await _removePreference(key);
      }
      if (pendingCleanup) await _preferences.remove(_pendingLogoutCleanup);
      return;
    }
    String? config = await _storage.readChecked(key: configKey);
    if (config == null && _unsharedLockStorage != null) {
      config = await _migrateFromUnsharedGroup();
    }
    if (config == null) {
      await _removePreference(_legacyCleanupComplete);
      await _migrate();
    } else {
      await _loadStoredLock(config);
      if (_preferences.getBool(_legacyCleanupComplete) == true) return;
    }
    for (final key in _legacySecureKeys) {
      if (await _legacyStorage.readChecked(key: key) != null) {
        await _legacyStorage.deleteChecked(key: key);
      }
    }
    for (final key in _legacyPreferenceKeys) {
      await _removePreference(key);
    }
    await _preferences.setBool(_legacyCleanupComplete, true);
  }

  Future<void> _removePreference(String key) async {
    if (!await _preferences.remove(key)) {
      throw StateError("App lock preference removal failed: $key");
    }
  }

  Future<String?> _migrateFromUnsharedGroup() async {
    final unshared = _unsharedLockStorage!;
    final config = await unshared.readChecked(key: configKey);
    if (config == null) return null;
    try {
      _host.lockPolicy.readConfig(encoded: config);
    } on String catch (message) {
      throw FormatException(message);
    }
    final state = await unshared.readChecked(key: stateKey);
    if (state != null) {
      _decodeAttempts(state);
      await _write(stateKey, state);
    }
    await _write(configKey, config);
    await unshared.deleteChecked(key: stateKey);
    await unshared.deleteChecked(key: configKey);
    return config;
  }

  Future<void> _loadStoredLock(String config) async {
    try {
      _config = _host.lockPolicy.readConfig(encoded: config);
    } on String catch (message) {
      throw FormatException(message);
    }
    await _readAttemptsState();
  }

  Future<void> _readAttemptsState() async {
    final state = await _storage.readChecked(key: stateKey);
    _state = state == null ? _noAttempts : _decodeAttempts(state);
    final until = _state.cooldownUntil;
    if (until != null) {
      final nowMs = now();
      final latest = nowMs + _attemptStatus(nowMs).remainingMs;
      if (until > latest) {
        await _setState(
          policy.Attempt(
            failedAttempts: _state.failedAttempts,
            cooldownUntil: latest,
          ),
        );
      }
    }
  }

  bool get sharesAttempts => _unsharedLockStorage != null;

  Future<void> reloadAttempts() => _withLoadedLock(() async {
    if (_unsharedLockStorage != null) {
      await _readAttemptsState();
    }
  });

  Future<void> ensurePersisted() => _withLoadedLock(() async {
    if (_config != null || _host.lockScreenData == null) return;
    await _setConfig(_host.lockPolicy.withoutSecret(deviceLock: false));
  });

  Future<void> _migrate() async {
    final migration = _host.lockPolicy.migrate(
      legacy: policy.LegacyLock(
        salt: await _legacyStorage.readChecked(key: "ls_salt"),
        pinHash: await _legacyStorage.readChecked(key: "ls_pin"),
        passwordHash: await _legacyStorage.readChecked(key: "ls_password"),
        deviceLock: _preferences.getBool("should_show_lock_screen") == true,
        markedLocked: _preferences.getBool("ls_is_app_lock_set") == true,
        autoLockMs: _preferences.getInt("ls_auto_lock_time"),
        attempts: policy.Attempt(
          failedAttempts: _preferences.getInt("ls_invalid_attempts") ?? 0,
          cooldownUntil: _preferences.getInt("ls_last_invalid_attempt_time"),
        ),
      ),
      wallNowMs: DateTime.now().millisecondsSinceEpoch,
      bootNowMs: now(),
    );
    if (migration == null) {
      throw const FormatException("Invalid legacy app lock");
    }
    await _setState(migration.attempts);
    await _setConfig(migration.config);
  }

  bool get _isForeground =>
      defaultTargetPlatform != TargetPlatform.iOS ||
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  Future<void> _setConfig(policy.LockRecord config) async {
    await _write(configKey, config.encode());
    _updateConfig(config);
  }

  void _updateConfig(policy.LockRecord? config) {
    final methodChanged = _loaded && lockMethod != config?.method();
    _config = config;
    if (methodChanged) notifyListeners();
  }

  Future<void> _setState(policy.Attempt state) async {
    if (state == _noAttempts) {
      await _storage.deleteChecked(key: stateKey);
    } else {
      await _write(
        stateKey,
        jsonEncode({
          "v": 1,
          "failedAttempts": state.failedAttempts,
          "cooldownUntil": ?state.cooldownUntil,
        }),
      );
    }
    _state = state;
  }

  Future<void> _write(String key, String value) async {
    await _storage.write(key: key, value: value);
    if (await _storage.readChecked(key: key) != value) {
      throw StateError("App lock write failed: $key");
    }
  }

  Future<T> _serialize<T>(Future<T> Function() operation) async {
    final previous = _pending;
    final done = Completer<void>();
    _pending = done.future;
    try {
      if (previous != null) await previous;
      return await operation();
    } finally {
      if (identical(_pending, done.future)) _pending = null;
      done.complete();
    }
  }

  Future<void> clearAfterLogout() => _serialize(() async {
    try {
      await _clear();
    } catch (error, stack) {
      Logger(
        "LockScreenSettings",
      ).warning("Deferring lock cleanup after logout", error, stack);
      final preferences = await SharedPreferences.getInstance();
      await preferences.setBool(_pendingLogoutCleanup, true);
      _resetLock();
      _loaded = false;
    }
  });

  Future<void> _clear() async {
    for (final key in _legacySecureKeys) {
      await _legacyStorage.deleteChecked(key: key);
    }
    if (_unsharedLockStorage case final unshared?) {
      await unshared.deleteChecked(key: stateKey);
      await unshared.deleteChecked(key: configKey);
    }
    await _storage.deleteChecked(key: stateKey);
    await _storage.deleteChecked(key: configKey);
    _resetLock();
  }

  void _resetLock() {
    _state = _noAttempts;
    _updateConfig(null);
  }

  Future<void> setOfflineModeWarningStatus(bool value) async {
    await _preferences.setBool(keyShowOfflineModeWarning, value);
  }

  bool getOfflineModeWarningStatus() {
    return _preferences.getBool(keyShowOfflineModeWarning) ?? true;
  }

  Future<void> setLightMode(bool isLightMode) async {
    if (isLightMode != (_preferences.getBool(kIsLightMode) ?? true)) {
      await _preferences.setBool(kIsLightMode, isLightMode);
    }
  }

  Future<void> setHideAppContent(
    bool hideContent, {
    bool persist = true,
  }) async {
    if (PlatformDetector.isDesktop()) return;
    !hideContent ? EnteScreenCover.disable() : await EnteScreenCover.enable();
    if (persist) {
      await _preferences.setBool(keyHideAppContent, hideContent);
    }
  }

  bool getShouldHideAppContent() {
    return _preferences.getBool(keyHideAppContent) ?? _hideAppContentDefault;
  }

  Future<T> _withLoadedLock<T>(FutureOr<T> Function() operation) =>
      _serialize(() async {
        if (!_loaded) {
          await _load();
          _loaded = true;
        }
        return operation();
      });

  Future<bool> shouldShowLockScreen() async {
    while (!_loaded && !_isForeground) {
      final resumed = Completer<void>();
      final listener = AppLifecycleListener(onResume: resumed.complete);
      try {
        await resumed.future;
      } finally {
        listener.dispose();
      }
    }
    return _withLoadedLock(getIsAppLockSet);
  }

  policy.LockMethod? get lockMethod => _config?.method();

  bool get hasLegacyPinCandidate => _config?.hasLegacyPin() ?? false;

  int get newPinLength => _host.lockPolicy.newPinLength(debugBuild: kDebugMode);

  int get pinLength => _config?.pinLength() ?? newPinLength;

  bool getIsAppLockSet() => lockMethod != null;

  Future<void> Function(BuildContext)? get recoveryLogout =>
      _host.lockScreenData?.logoutThisDevice;

  policy.LockRecord get _currentConfig =>
      _config ??= _host.lockPolicy.withoutSecret(deviceLock: false);

  Future<void> setAutoLockTime(Duration duration) => _withLoadedLock(
    () => _setConfig(
      _currentConfig.withAutoLock(autoLockMs: duration.inMilliseconds),
    ),
  );

  int getAutoLockTime() => _currentConfig.autoLockMs();

  Future<void> setPin(String pin) => _setSecret(policy.SecretMethod.pin, pin);

  Future<void> setPassword(String password) =>
      _setSecret(policy.SecretMethod.password, password);

  Future<void> useDeviceLock() => _setDeviceLock(true);

  Future<void> removeLock() => _setDeviceLock(false);

  Future<void> _setDeviceLock(bool enabled) => _withLoadedLock(
    () => _replaceLock(
      _host.lockPolicy.withoutSecret(
        deviceLock: enabled,
        autoLockMs: getAutoLockTime(),
      ),
    ),
  );

  Future<void> _replaceLock(policy.LockRecord config) async {
    await _setState(_noAttempts);
    await _setConfig(config);
  }

  Future<void> _setSecret(policy.SecretMethod method, String secret) =>
      _withLoadedLock(() async {
        final config = await _host.lockPolicy.createSecret(
          method: method,
          secret: secret,
          autoLockMs: getAutoLockTime(),
        );
        await _replaceLock(config);
      });

  policy.AttemptStatus _attemptStatus(int nowMs) => _host.lockPolicy.attempts(
    failedAttempts: _state.failedAttempts,
    cooldownUntil: _state.cooldownUntil,
    nowMs: nowMs,
    loggedIn: _host.isLoggedIn(),
  );

  policy.AttemptStatus get attemptStatus => _attemptStatus(now());

  int getInvalidAttemptCount() => _state.failedAttempts;

  bool get canAttempt => attemptStatus.reservation != null;

  Duration cooldownRemaining() =>
      Duration(milliseconds: attemptStatus.remainingMs);

  Future<bool> verifySecret(String secret) => _withLoadedLock(() async {
    if (_unsharedLockStorage != null) {
      await _readAttemptsState();
    }
    final attempt = attemptStatus.reservation;
    if (attempt == null) return false;
    // Persist the attempt before hashing so closing the app still counts it.
    await _setState(attempt);
    final config = _config;
    if (config == null) return false;
    final verified = await _host.lockPolicy.verifySecret(
      config: config,
      secret: secret,
    );
    if (verified == null) return false;
    await _setState(_noAttempts);
    final replacement = verified.replacement;
    if (replacement != null) {
      try {
        await _setConfig(replacement);
      } catch (error, stack) {
        Logger(
          "LockScreenSettings",
        ).warning("Could not upgrade the verified lock", error, stack);
      }
    }
    return true;
  });

  String get appLogoAsset => _appLogoAsset;

  double? get appLogoHeight => _appLogoHeight;

  Future<bool> isDeviceSupported() async {
    return await LocalAuthentication().isDeviceSupported();
  }
}

policy.Attempt _decodeAttempts(String encoded) {
  final json = jsonDecode(encoded);
  if (json case {
    "v": 1,
    "failedAttempts": final int attempts,
  } when attempts >= 0) {
    if (json["cooldownUntil"] case final int? until) {
      return policy.Attempt(failedAttempts: attempts, cooldownUntil: until);
    }
  }
  throw const FormatException("Invalid app lock attempt state");
}
