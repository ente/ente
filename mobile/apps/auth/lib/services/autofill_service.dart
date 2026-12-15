import 'dart:async';
import 'dart:convert';

import 'package:ente_auth/core/configuration.dart';
import 'package:ente_auth/events/codes_updated_event.dart';
import 'package:ente_auth/models/code.dart';
import 'package:ente_auth/services/preference_service.dart';
import 'package:ente_auth/src/rust/api/autofill_api.dart' as rust;
import 'package:ente_auth/store/code_store.dart';
import 'package:ente_auth/utils/code_sort.dart';
import 'package:ente_events/event_bus.dart';
import 'package:ente_events/models/signed_in_event.dart';
import 'package:ente_events/models/signed_out_event.dart';
import 'package:ente_lock_screen/lock_screen_settings.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:logging/logging.dart';

class AutoFillService with WidgetsBindingObserver {
  AutoFillService._();

  static const channel = MethodChannel('io.ente.auth/autofill');
  static final _logger = Logger('AutoFillService');
  static AutoFillService? _instance;

  @visibleForTesting
  static Future<List<Code>> Function()? loadCodesOverride;

  static bool get _isApple =>
      defaultTargetPlatform == TargetPlatform.iOS ||
      defaultTargetPlatform == TargetPlatform.macOS;
  static bool _supported = false;

  static bool get isSupported => _supported;

  Future<void> _tail = Future.value();
  Timer? _debounce;
  StreamSubscription<CodesUpdatedEvent>? _codesSubscription;
  StreamSubscription<SignedInEvent>? _signedInSubscription;
  StreamSubscription<SignedOutEvent>? _signedOutSubscription;
  bool _locked = true;
  bool _loggingOut = false;
  int _generation = 0;

  static Future<({String shared, String unshared})?>
  lockKeychainGroups() async {
    if (!_isApple) return null;
    final groups = await _invoke<Map<Object?, Object?>>('lockKeychainGroups');
    if (groups case {
      'shared': final String shared,
      'unshared': final String unshared,
    }) {
      _supported = true;
      return (shared: shared, unshared: unshared);
    }
    return null;
  }

  static Future<bool> isEnabled() async =>
      _isApple && await _invoke<bool>('isEnabled') == true;

  static Future<bool> openSettings() async {
    if (!_isApple) return false;
    try {
      await channel.invokeMethod<void>('openSettings');
      return true;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  static void initialize() {
    if (!_isApple) return;
    _disposeInstance();
    final service = _instance = AutoFillService._();
    WidgetsBinding.instance.addObserver(service);
    service._codesSubscription = Bus.instance.on<CodesUpdatedEvent>().listen(
      (_) => service._schedule(),
    );
    service._signedInSubscription = Bus.instance.on<SignedInEvent>().listen((
      _,
    ) {
      service._loggingOut = false;
      service._schedule();
    });
    service._signedOutSubscription = Bus.instance.on<SignedOutEvent>().listen((
      _,
    ) {
      service._loggingOut = false;
      service._schedule();
    });
    LockScreenSettings.instance.addListener(service._schedule);
    service._refresh();
  }

  @visibleForTesting
  static void resetForTest() {
    _disposeInstance();
    loadCodesOverride = null;
    _supported = false;
  }

  static void _disposeInstance() {
    final previous = _instance;
    if (previous == null) return;
    _instance = null;
    previous._generation++;
    previous._debounce?.cancel();
    previous._codesSubscription?.cancel();
    previous._signedInSubscription?.cancel();
    previous._signedOutSubscription?.cancel();
    LockScreenSettings.instance.removeListener(previous._schedule);
    WidgetsBinding.instance.removeObserver(previous);
  }

  static Future<void> clearBeforeLogout() async {
    final service = _instance;
    if (service == null) {
      if (!_isApple) return;
      await _invoke<void>('clear');
      return;
    }
    service._loggingOut = true;
    service._generation++;
    service._debounce?.cancel();
    await service._enqueue(() => _invoke<void>('clear'));
  }

  static void scheduleRefresh() => _instance?._schedule();

  static void appLockChanged(bool locked) {
    final service = _instance;
    if (service == null) return;
    service._locked = locked;
    service._generation++;
    if (!locked) service._refresh();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refresh();
    } else if (defaultTargetPlatform == TargetPlatform.iOS) {
      _generation++;
    }
  }

  void _refresh() {
    if (_loggingOut) return;
    final generation = _generation;
    unawaited(_enqueue(() => _sync(generation)));
  }

  void _schedule() {
    if (_loggingOut) return;
    _generation++;
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 150), _refresh);
  }

  Future<void> _enqueue(Future<void> Function() action) =>
      _tail = _tail.then((_) => action()).catchError((Object e, StackTrace s) {
        _logger.warning('Could not update AutoFill codes', e, s);
      });

  static Future<T?> _invoke<T>(String method, [Object? arguments]) async {
    try {
      return await channel.invokeMethod<T>(method, arguments);
    } on MissingPluginException {
      return null;
    }
  }

  static String _vaultScope() {
    final config = Configuration.instance;
    if (config.hasConfiguredAccount()) return 'account:${config.getUserID()}';
    return config.hasOptedForOfflineMode() ? 'offline' : 'none';
  }

  bool _stillCurrent(int generation, String scope) =>
      !_locked &&
      !_loggingOut &&
      generation == _generation &&
      scope == _vaultScope();

  Future<void> _sync(int generation) async {
    final scope = _vaultScope();
    if (scope == 'none' || await _invoke<bool>('isEnabled') != true) {
      if (generation == _generation) {
        await _invoke<void>('clear');
      }
      return;
    }
    if (_locked) return;
    await LockScreenSettings.instance.ensurePersisted();
    if (!_stillCurrent(generation, scope)) return;
    final config = Configuration.instance;
    final idKey = config.hasConfiguredAccount()
        ? config.getKey()
        : config.getOfflineSecretKey();
    if (idKey == null) return;
    final codes =
        await (loadCodesOverride ??
            () => CodeStore.instance.getAllCodes(requireCompleteRead: true))();
    if (!_stillCurrent(generation, scope)) return;
    sortAuthCodes(codes, PreferenceService.instance.codeSortKey());
    final autoFillCodes = [
      for (final code in codes)
        if (!code.hasError)
          rust.AutoFillCode(
            id: jsonEncode([
              scope,
              code.generatedID,
              code.issuer,
              code.account,
            ]),
            record: code.toOTPAuthUrlFormat(),
          ),
    ];
    final bundle = await rust.buildAutofillBundle(
      codes: autoFillCodes,
      timeOffsetMs: PreferenceService.instance.timeOffsetInMilliSeconds(),
      loggedIn: config.hasConfiguredAccount(),
      idKey: idKey,
      hideAccountLabels: LockScreenSettings.instance.lockMethod != null,
    );
    if (!_stillCurrent(generation, scope)) return;
    await _invoke<void>('publish', {
      'payload': bundle.payload,
      'identities': [
        for (final identity in bundle.identities)
          {
            'id': identity.id,
            'domain': identity.domain,
            'label': identity.label,
          },
      ],
    });
  }
}
