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

class IncompleteLegacyLock extends StateError {
  IncompleteLegacyLock() : super("Incomplete legacy app lock");
}

enum LockMethod { device, pin, password }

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

  static const _storage = FlutterSecureStorage(
    iOptions: IOSOptions(
      accountName: "io.ente.lock",
      accessibility: KeychainAccessibility.first_unlock_this_device,
    ),
    mOptions: MacOsOptions(
      accountName: "io.ente.lock",
      accessibility: KeychainAccessibility.first_unlock_this_device,
    ),
  );
  static const _legacyStorage = FlutterSecureStorage();
  // libsodium's interactive memory limit and sensitive ops limit.
  static const _legacyMemLimit = 64 << 20;
  static const _legacyOpsLimit = 4;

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
  late _LockConfig _config;
  late _LockState _state;
  bool _loaded = false;
  Future<void>? _pending;
  bool _hasOptedForOfflineMode = false;
  bool _hideAppContentDefault = false;
  String _appLogoAsset = 'assets/svg/app-logo.svg';
  double? _appLogoHeight;

  Future<void> init(
    LockScreenHost config, {
    bool hasOptedForOfflineMode = false,
    bool hideAppContentDefault = false,
    String appLogoAsset = 'assets/svg/app-logo.svg',
    double? appLogoHeight,
  }) async {
    _host = config;
    _hasOptedForOfflineMode = hasOptedForOfflineMode;
    _hideAppContentDefault = hideAppContentDefault;
    _appLogoAsset = appLogoAsset;
    _appLogoHeight = appLogoHeight;
    _preferences = await SharedPreferences.getInstance();
    _loaded = false;

    // Workaround for privacyScreen not working when app is killed and opened.
    await setHideAppContent(getShouldHideAppContent());
  }

  Future<void> _load() async {
    await _waitForForeground();
    // Keychain entries survive uninstall, so clear them after a reinstall.
    final pendingCleanup = _preferences.getBool(_pendingLogoutCleanup) ?? false;
    if (pendingCleanup ||
        (!_host.hasAccountOnDevice && !_hasOptedForOfflineMode)) {
      await _clear();
      for (final key in _legacyPreferenceKeys) {
        await _removePreference(key);
      }
      if (pendingCleanup) await _preferences.remove(_pendingLogoutCleanup);
      return;
    }
    final config = await _storage.readChecked(key: configKey);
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

  Future<void> _loadStoredLock(String config) async {
    _config = _LockConfig.fromJson(jsonDecode(config));
    final state = await _storage.readChecked(key: stateKey);
    _state = state == null
        ? const _LockState()
        : _LockState.fromJson(jsonDecode(state));
    final until = _state.cooldownUntil;
    if (until != null) {
      final nowMs = now();
      final latest = nowMs + _attemptStatus(nowMs).remainingMs;
      if (until > latest) {
        await _setState(
          _LockState(
            failedAttempts: _state.failedAttempts,
            cooldownUntil: latest,
          ),
        );
      }
    }
  }

  Future<void> _migrate() async {
    final salt = await _legacyStorage.readChecked(key: "ls_salt");
    final pin = await _legacyStorage.readChecked(key: "ls_pin");
    final password = await _legacyStorage.readChecked(key: "ls_password");
    final hash = password ?? pin;
    final deviceLock = _preferences.getBool("should_show_lock_screen") == true;
    final markedLocked = _preferences.getBool("ls_is_app_lock_set") == true;
    if ((hash != null && salt == null) ||
        (hash == null && markedLocked && !deviceLock)) {
      throw IncompleteLegacyLock();
    }
    final failedAttempts = hash == null
        ? 0
        : _preferences.getInt("ls_invalid_attempts") ?? 0;
    final legacyDeadline = _preferences.getInt("ls_last_invalid_attempt_time");
    final cooldownLeft = legacyDeadline == null
        ? 0
        : _host.lockPolicy
              .attempts(
                failedAttempts: failedAttempts,
                cooldownUntil: legacyDeadline,
                nowMs: DateTime.now().millisecondsSinceEpoch,
                loggedIn: _host.isLoggedIn(),
              )
              .remainingMs;
    final config = _LockConfig(
      method: password != null
          ? LockMethod.password
          : pin != null
          ? LockMethod.pin
          : deviceLock
          ? LockMethod.device
          : null,
      hash: hash,
      legacyPinHash: password == null ? null : pin,
      salt: hash == null ? null : salt,
      memLimit: hash == null ? null : _legacyMemLimit,
      opsLimit: hash == null ? null : _legacyOpsLimit,
      autoLockMs:
          _preferences.getInt("ls_auto_lock_time") ??
          _LockConfig.defaultAutoLockMs,
    );
    final state = _LockState(
      failedAttempts: failedAttempts,
      cooldownUntil: cooldownLeft > 0 ? now() + cooldownLeft : null,
    );
    // A stored config makes these records authoritative on the next load.
    await _setState(state);
    await _setConfig(config);
  }

  bool get _isForeground =>
      defaultTargetPlatform != TargetPlatform.iOS ||
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  Future<void> _waitForForeground() async {
    while (!_isForeground) {
      final resumed = Completer<void>();
      final listener = AppLifecycleListener(onResume: resumed.complete);
      try {
        await resumed.future;
      } finally {
        listener.dispose();
      }
    }
  }

  Future<void> _setConfig(_LockConfig config) async {
    await _write(configKey, config.encoded);
    _updateConfig(config);
  }

  void _updateConfig(_LockConfig config) {
    final methodChanged = _loaded && _config.method != config.method;
    _config = config;
    if (methodChanged) notifyListeners();
  }

  Future<void> _setState(_LockState state) async {
    await _write(stateKey, state.encoded);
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
    await _storage.deleteChecked(key: stateKey);
    await _storage.deleteChecked(key: configKey);
    _resetLock();
  }

  void _resetLock() {
    _state = const _LockState();
    _updateConfig(const _LockConfig());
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

  Future<bool> shouldShowLockScreen() => _withLoadedLock(getIsAppLockSet);

  LockMethod? get lockMethod => _config.method;

  bool get hasLegacyPinCandidate => _config.legacyPinHash != null;

  bool getIsAppLockSet() => _config.method != null;

  Future<void> setAutoLockTime(Duration duration) => _withLoadedLock(
    () => _setConfig(_config.withAutoLock(duration.inMilliseconds)),
  );

  int getAutoLockTime() => _config.autoLockMs;

  Future<void> setPin(String pin) =>
      _withLoadedLock(() => _setSecret(LockMethod.pin, pin));

  Future<void> setPassword(String password) =>
      _withLoadedLock(() => _setSecret(LockMethod.password, password));

  Future<void> useDeviceLock() => _withLoadedLock(
    () => _replaceLock(
      _LockConfig(method: LockMethod.device, autoLockMs: _config.autoLockMs),
    ),
  );

  Future<void> removeLock() => _withLoadedLock(
    () => _replaceLock(_LockConfig(autoLockMs: _config.autoLockMs)),
  );

  Future<void> _replaceLock(_LockConfig config) async {
    await _setState(const _LockState());
    await _setConfig(config);
  }

  Future<void> _setSecret(LockMethod method, String secret) async {
    final verifier = await _host.lockPolicy.createSecret(secret: secret);
    await _replaceLock(
      _LockConfig(
        method: method,
        hash: verifier.hash,
        salt: verifier.salt,
        memLimit: verifier.memLimit,
        opsLimit: verifier.opsLimit,
        autoLockMs: _config.autoLockMs,
      ),
    );
  }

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
    final attempt = attemptStatus.reservation;
    if (attempt == null) return false;
    // Persist the attempt before hashing so closing the app still counts it.
    await _setState(
      _LockState(
        failedAttempts: attempt.failedAttempts,
        cooldownUntil: attempt.cooldownUntil,
      ),
    );
    final config = _config;
    if (config.hash == null || config.salt == null) return false;
    final verified = await _host.lockPolicy.verifySecret(
      config: config.encoded,
      secret: secret,
    );
    if (verified == null) return false;
    await _clearVerifiedAttempt();
    final hash = verified.replacementHash;
    if (hash != null) {
      final method = switch (verified.method) {
        policy.SecretMethod.pin => LockMethod.pin,
        policy.SecretMethod.password => LockMethod.password,
      };
      // The verified secret remains usable if saving the upgrade fails.
      try {
        await _setConfig(config.withVerifiedSecret(method, hash));
      } catch (_) {}
    }
    return true;
  });

  Future<void> _clearVerifiedAttempt() async {
    const reset = _LockState();
    try {
      await _setState(reset);
    } catch (error, stack) {
      // A missing state record also means zero attempts at the next launch.
      final logger = Logger("LockScreenSettings");
      logger.warning("Could not save the verified attempt reset", error, stack);
      try {
        await _storage.deleteChecked(key: stateKey);
      } catch (error, stack) {
        logger.warning("Could not remove the reserved attempt", error, stack);
      }
      _state = reset;
    }
  }

  String get appLogoAsset => _appLogoAsset;

  double? get appLogoHeight => _appLogoHeight;

  Future<bool> isDeviceSupported() async {
    return await LocalAuthentication().isDeviceSupported();
  }
}

class _LockConfig {
  const _LockConfig({
    this.method,
    this.hash,
    this.legacyPinHash,
    this.salt,
    this.memLimit,
    this.opsLimit,
    this.autoLockMs = defaultAutoLockMs,
  });

  factory _LockConfig.fromJson(Map<String, dynamic> json) {
    if (json["v"] != 1) {
      throw const FormatException("Unsupported app lock version");
    }
    return _LockConfig(
      method: switch (json["method"]) {
        final String name => LockMethod.values.byName(name),
        _ => null,
      },
      hash: json["hash"] as String?,
      legacyPinHash: json["legacyPinHash"] as String?,
      salt: json["salt"] as String?,
      memLimit: json["memLimit"] as int?,
      opsLimit: json["opsLimit"] as int?,
      autoLockMs: json["autoLockMs"] as int,
    );
  }

  static const defaultAutoLockMs = 5000;

  final LockMethod? method;
  final String? hash;
  // An interrupted legacy method change can leave both hashes for one salt.
  final String? legacyPinHash;
  final String? salt;
  final int? memLimit;
  final int? opsLimit;
  final int autoLockMs;

  String get encoded => jsonEncode({
    "v": 1,
    "method": ?method?.name,
    "hash": ?hash,
    "legacyPinHash": ?legacyPinHash,
    "salt": ?salt,
    "memLimit": ?memLimit,
    "opsLimit": ?opsLimit,
    "autoLockMs": autoLockMs,
  });

  _LockConfig withAutoLock(int autoLockMs) => _LockConfig(
    method: method,
    hash: hash,
    legacyPinHash: legacyPinHash,
    salt: salt,
    memLimit: memLimit,
    opsLimit: opsLimit,
    autoLockMs: autoLockMs,
  );

  _LockConfig withVerifiedSecret(LockMethod method, String hash) => _LockConfig(
    method: method,
    hash: hash,
    salt: salt,
    memLimit: memLimit,
    opsLimit: opsLimit,
    autoLockMs: autoLockMs,
  );
}

class _LockState {
  const _LockState({this.failedAttempts = 0, this.cooldownUntil});

  factory _LockState.fromJson(Map<String, dynamic> json) => _LockState(
    failedAttempts: json["failedAttempts"] as int,
    cooldownUntil: json["cooldownUntil"] as int?,
  );

  final int failedAttempts;

  // Boot clock milliseconds.
  final int? cooldownUntil;

  String get encoded => jsonEncode({
    "v": 1,
    "failedAttempts": failedAttempts,
    "cooldownUntil": ?cooldownUntil,
  });
}
