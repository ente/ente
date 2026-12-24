import 'dart:async';
import 'dart:io';

import 'package:ente_auth/core/configuration.dart';
import 'package:ente_auth/events/codes_updated_event.dart';
import 'package:ente_auth/models/code.dart';
import 'package:ente_auth/models/watch/state.dart';
import 'package:ente_auth/services/preference_service.dart';
import 'package:ente_auth/src/rust/api/watch_api.dart' as rust;
import 'package:ente_auth/store/code_store.dart';
import 'package:ente_auth/utils/code_sort.dart';
import 'package:ente_events/event_bus.dart';
import 'package:ente_events/models/signed_out_event.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class WatchService extends ChangeNotifier with WidgetsBindingObserver {
  WatchService._(this._preferences);

  static const _preferenceKey = 'watchScope';
  static const _channel = MethodChannel('io.ente.auth/watch');
  static const _events = EventChannel('io.ente.auth/watch/state');
  static WatchService? _instance;
  static WatchService get instance => _instance!;

  static bool get isSupported =>
      Platform.isIOS || (Platform.isAndroid && appFlavor != 'fdroid');

  static Future<void> initialize() async {
    if (!Platform.isIOS && !Platform.isAndroid) return;
    final service = WatchService._(await SharedPreferences.getInstance());
    _instance = service;
    unawaited(service._start());
  }

  static void appLockChanged(bool locked) => _instance?._setLocked(locked);

  static void scheduleRefresh() => _instance?._schedule();

  static Future<void> clearBeforeLogout() async {
    if (_instance == null && !Platform.isIOS && !Platform.isAndroid) return;
    try {
      if (_instance case final service?) {
        await service._clearForLogout();
      } else {
        await _clearNative(await SharedPreferences.getInstance());
      }
    } on MissingPluginException {
      return;
    } on Object {
      _instance?._failed('watchUnavailable');
    }
  }

  final SharedPreferences _preferences;

  String vaultScope() {
    final config = Configuration.instance;
    if (config.hasConfiguredAccount()) return 'account:${config.getUserID()}';
    return config.hasOptedForOfflineMode() ? 'offline' : 'none';
  }

  WatchState state = const WatchState();
  String? errorCode;
  List<OmittedAccount> omittedCodes = const [];
  bool _available = false;
  bool get isPlatformSupported => _available;
  bool get isUnlocked => !_locked && _foreground;
  bool _locked = true;
  bool _foreground = false;
  bool _pendingClear = false;
  int _generation = 0;
  Future<void> _tail = Future.value();
  Timer? _debounce;
  Completer<void>? _resumed;

  Future<void> _start() async {
    _foreground =
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
    Bus.instance.on<SignedOutEvent>().listen((_) {
      if (_pendingClear) _schedule();
    });
    try {
      await _readNative();
    } on MissingPluginException {
      notifyListeners();
      return;
    } on Object {
      _failed('watchUnavailable');
    }
    _available = true;
    _events.receiveBroadcastStream().listen(
      (_) => _schedule(),
      onError: (Object _) => _failed('watchUnavailable'),
    );
    Bus.instance.on<CodesUpdatedEvent>().listen((_) => _schedule());
    await refresh();
  }

  static Future<_Native> _readNative() async {
    final value = (await _channel.invokeMapMethod<Object?, Object?>('state'))!;
    return (
      available: value['available']! as bool,
      vaultEpoch: value['vaultEpoch']! as String,
      device: WatchDevice.values.byName(value['device']! as String),
      record: value['record'] as Uint8List?,
      statuses: [
        for (final status in value['statuses']! as List<Object?>)
          if (status case {
            'connected': final bool connected,
            'data': final Uint8List data,
          })
            rust.WatchSeenStatus(connected: connected, data: data),
      ],
    );
  }

  Future<bool> _sync(
    Future<rust.WatchPhoneUpdate> Function(_Native native)? operation, {
    bool Function()? allowStore,
  }) async {
    final native = await _readNative();
    final epoch = native.vaultEpoch;
    if (!native.available) {
      _accept(WatchState(device: native.device, vaultEpoch: epoch));
      return false;
    }
    final rust.WatchPhoneUpdate update;
    try {
      update =
          await (operation ??
              (native) => rust.watchRefresh(
                record: native.record,
                epoch: epoch,
                statuses: native.statuses,
              ))(native);
    } on rust.WatchPhoneError catch (error) {
      throw PlatformException(code: error.name);
    }
    if (allowStore != null && !allowStore()) return false;
    await _store(update);
    _accept(
      WatchState(
        phase: WatchPhase.values.byName(update.phase.name),
        device: native.device,
        enrollmentID: update.enrollmentId,
        requestID: update.requestId,
        vaultEpoch: epoch,
      ),
    );
    return true;
  }

  static Future<void> _store(rust.WatchPhoneUpdate update) =>
      _channel.invokeMethod<void>('store', {
        'record': update.record,
        'envelope': update.envelope,
        'enrollmentID': update.enrollmentId,
      });

  Future<void> _apply(
    Future<rust.WatchPhoneUpdate> Function(_Native native) operation, {
    required String scope,
  }) async {
    if (!await _sync(
      operation,
      allowStore: () {
        if (_locked || !_foreground) {
          throw PlatformException(code: 'phoneLocked');
        }
        if (scope != vaultScope()) {
          throw PlatformException(code: 'wrongEnrollment');
        }
        return true;
      },
    )) {
      throw PlatformException(code: 'watchUnavailable');
    }
  }

  void _accept(WatchState next) {
    if (!next.canPublish ||
        next.enrollmentID != state.enrollmentID ||
        next.vaultEpoch != state.vaultEpoch) {
      omittedCodes = const [];
    }
    state = next;
    notifyListeners();
  }

  void _failed(String code) {
    errorCode = code;
    notifyListeners();
  }

  Future<T> _enqueue<T>(Future<T> Function() operation) {
    final result = _tail.then((_) => operation());
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  void _schedule() {
    if (!isUnlocked && omittedCodes.isNotEmpty) {
      omittedCodes = const [];
      notifyListeners();
    }
    _generation++;
    _debounce?.cancel();
    _debounce = Timer(
      const Duration(milliseconds: 150),
      () => unawaited(refresh()),
    );
  }

  void _setLocked(bool locked) {
    _locked = locked;
    _schedule();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState lifecycle) {
    _foreground = lifecycle == AppLifecycleState.resumed;
    if (_foreground) {
      _resumed?.complete();
      _resumed = null;
    }
    _schedule();
  }

  Future<void> refresh() => _enqueue(() async {
    if (!_available && !_pendingClear) return;
    try {
      errorCode = null;
      if (_pendingClear) {
        await _clear();
        _pendingClear = false;
        _available = true;
        await _saveScope(vaultScope());
        return;
      }
      await _sync(null);
      if (_locked || !_foreground) return;
      await _reconcile();
      final generation = _generation;
      final scope = vaultScope();
      if (scope == 'none' ||
          !_current(generation, scope) ||
          !state.canPublish) {
        return;
      }
      final id = state.enrollmentID!;
      final epoch = state.vaultEpoch!;
      bool stillCurrent() =>
          _current(generation, scope) &&
          state.enrollmentID == id &&
          state.vaultEpoch == epoch &&
          state.canPublish;
      final codes = await CodeStore.instance.getAllCodes(
        requireCompleteRead: true,
      );
      await _preferences.reload();
      if (!stillCurrent()) return;
      sortAuthCodes(codes, PreferenceService.instance.codeSortKey());
      final watchCodes = [
        for (final code in codes)
          if (!code.hasError)
            rust.WatchCode(
              id: code.generatedID!.toString(),
              record: code.toOTPAuthUrlFormat(),
            ),
      ];
      late Set<String> omittedIDs;
      final published = await _sync((native) async {
        final result = await rust.watchPublish(
          record: native.record,
          epoch: native.vaultEpoch,
          statuses: native.statuses,
          codes: watchCodes,
          enrollmentId: id,
          vaultEpoch: epoch,
        );
        omittedIDs = result.omitted.toSet();
        return result.update;
      }, allowStore: stillCurrent);
      if (published && stillCurrent()) {
        omittedCodes = [
          for (final code in codes)
            if (code.hasError ||
                omittedIDs.contains(code.generatedID!.toString()))
              (
                label: code.issuer.isEmpty ? code.account : code.issuerAccount,
                isHotp: code.type == Type.hotp,
              ),
        ];
        notifyListeners();
      }
    } on PlatformException catch (error) {
      _failed(error.code);
    } on Object {
      _failed('watchUnavailable');
    }
  });

  bool _current(int generation, String scope) =>
      !_locked &&
      _foreground &&
      generation == _generation &&
      scope == vaultScope();

  Future<void> _saveScope(String scope) async {
    if (!await _preferences.setString(_preferenceKey, scope)) {
      throw StateError('Could not save watch scope.');
    }
  }

  Future<void> _reconcile() async {
    await _preferences.reload();
    final scope = vaultScope();
    if (_preferences.getString(_preferenceKey) == scope) return;
    await _clear();
    await _saveScope(scope);
  }

  static Future<void> _clearNative(SharedPreferences preferences) async {
    Object? preferenceError;
    try {
      if (!await preferences.remove(_preferenceKey)) {
        preferenceError = StateError('Could not clear watch scope.');
      }
    } on Object catch (error) {
      preferenceError = error;
    }
    await _channel.invokeMethod<void>('clear');
    final native = await _readNative();
    if (native.record case final record?) {
      await _store(
        await rust.watchRefresh(
          record: record,
          epoch: native.vaultEpoch,
          statuses: native.statuses,
        ),
      );
    }
    if (preferenceError != null) throw preferenceError;
  }

  Future<void> _clear() async {
    omittedCodes = const [];
    await _clearNative(_preferences);
    await _sync(null);
  }

  Future<void> _clearForLogout() {
    _generation++;
    return _enqueue(() async {
      _pendingClear = true;
      try {
        await _clear();
        _pendingClear = false;
      } on MissingPluginException {
        _pendingClear = false;
        rethrow;
      }
    });
  }

  Future<void> install() => _channel.invokeMethod<void>('install');

  Future<void> approve(WatchState target, String scope) => _enqueue(() async {
    await _prepareChange(target, scope);
    final id = state.requestID;
    if (id == null) {
      throw PlatformException(code: 'wrongEnrollment');
    }
    await _apply(
      scope: scope,
      (native) => rust.watchApprove(
        record: native.record,
        epoch: native.vaultEpoch,
        statuses: native.statuses,
        enrollmentId: id,
      ),
    );
    _schedule();
  });

  Future<void> disable(WatchState target, String scope) => _enqueue(() async {
    await _prepareChange(target, scope);
    final id = target.enrollmentID;
    if (id == null) throw PlatformException(code: 'wrongEnrollment');
    await _apply(
      scope: scope,
      (native) => rust.watchDisable(
        record: native.record,
        epoch: native.vaultEpoch,
        statuses: native.statuses,
        enrollmentId: id,
      ),
    );
  });

  Future<void> _prepareChange(WatchState target, String scope) async {
    if (!_foreground && !_locked) {
      _resumed ??= Completer<void>();
      await _resumed!.future.timeout(
        const Duration(seconds: 2),
        onTimeout: () => throw PlatformException(code: 'phoneLocked'),
      );
    }
    if (_locked || !_foreground) throw PlatformException(code: 'phoneLocked');
    await _sync(null);
    if (state.phase == WatchPhase.unavailable) {
      throw PlatformException(code: 'watchUnavailable');
    }
    await _reconcile();
    if (_locked || !_foreground) {
      throw PlatformException(code: 'phoneLocked');
    }
    if (scope != vaultScope() ||
        target.vaultEpoch != state.vaultEpoch ||
        target.enrollmentID != state.enrollmentID ||
        target.requestID != state.requestID) {
      throw PlatformException(code: 'wrongEnrollment');
    }
  }
}

typedef _Native = ({
  bool available,
  String vaultEpoch,
  WatchDevice device,
  Uint8List? record,
  List<rust.WatchSeenStatus> statuses,
});
