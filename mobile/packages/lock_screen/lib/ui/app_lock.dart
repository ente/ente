import 'dart:async';
import 'dart:math';

import "package:ente_lock_screen/lock_screen_settings.dart";
import 'package:ente_lock_screen/ui/lock_load_error.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:logging/logging.dart';

@visibleForTesting
const appLockContentObscurerKey = ValueKey('app_lock_content_obscurer');

// ignore_for_file: unnecessary_this, library_private_types_in_public_api
class AppLock extends StatefulWidget {
  final Widget Function(Object?) builder;
  final Widget lockScreen;
  final bool? enabled;
  final bool Function()? forceLockOnLaunch;
  final ThemeData? darkTheme;
  final ThemeData? lightTheme;
  final ThemeMode savedThemeMode;
  final Locale? locale;
  final List<Locale>? supportedLocales;
  final List<LocalizationsDelegate<dynamic>> localizationsDelegates;
  final LocaleListResolutionCallback? localeListResolutionCallback;
  final bool debugShowCheckedModeBanner;

  final VoidCallback? onUnlock;
  final ValueChanged<bool>? onLockStateChanged;

  const AppLock({
    super.key,
    required this.builder,
    required this.lockScreen,
    required this.savedThemeMode,
    required this.supportedLocales,
    required this.localizationsDelegates,
    required this.localeListResolutionCallback,
    this.debugShowCheckedModeBanner = true,
    this.enabled,
    this.forceLockOnLaunch,
    this.locale,
    this.darkTheme,
    this.lightTheme,
    this.onUnlock,
    this.onLockStateChanged,
  });

  static _AppLockState? of(BuildContext context) =>
      context.findAncestorStateOfType<_AppLockState>();

  @override
  State<AppLock> createState() => _AppLockState();
}

enum _LockPhase {
  loading,
  loadFailed,
  invalidRecord,
  loggingOut,
  lockedOnLaunch,
  unlocked,
  covered,
}

class _AppLockState extends State<AppLock> with WidgetsBindingObserver {
  final GlobalKey<NavigatorState> _navigatorKey = GlobalKey();
  Future<void>? _lockRoute;

  _LockPhase _phase = _LockPhase.loading;
  bool _firstFrameDeferred = false;
  bool _lockedAtLaunch = false;
  bool _isInactive = false;
  bool _authenticating = false;
  bool _enabled = false;
  late ThemeMode _themeMode;
  int? _backgroundedAt;

  Timer? _autoLockTimer;

  @override
  void initState() {
    super.initState();

    WidgetsBinding.instance.addObserver(this);
    LockScreenSettings.instance.addListener(_updateLockMethod);

    _themeMode = widget.savedThemeMode;
    final enabled = widget.enabled;
    if (enabled != null) {
      _start(enabled);
    } else {
      WidgetsBinding.instance.deferFirstFrame();
      _firstFrameDeferred = true;
      unawaited(_load());
    }
  }

  void _start(bool enabled, {bool? lockedOnLaunch}) {
    final locked = lockedOnLaunch ?? enabled;
    _lockedAtLaunch = locked;
    _enabled = enabled;
    _phase = locked ? _LockPhase.lockedOnLaunch : _LockPhase.unlocked;
    widget.onLockStateChanged?.call(locked);
  }

  Future<void> _retry({Future<void> Function()? logout}) async {
    if (_phase != _LockPhase.invalidRecord && _phase != _LockPhase.loadFailed) {
      return;
    }
    if (logout == null) {
      setState(() => _phase = _LockPhase.loading);
    } else {
      setState(() => _phase = _LockPhase.loggingOut);
      try {
        await logout();
      } catch (error, stack) {
        Logger('AppLock').warning('Recovery logout failed', error, stack);
      }
      if (!mounted) return;
    }
    await _load();
  }

  Future<void> _load() async {
    try {
      final enabled = await LockScreenSettings.instance.shouldShowLockScreen();
      if (!mounted) return;
      setState(
        () => _start(
          enabled,
          lockedOnLaunch:
              enabled || (widget.forceLockOnLaunch?.call() ?? false),
        ),
      );
    } catch (error, stack) {
      Logger('AppLock').warning('Could not load the app lock', error, stack);
      if (!mounted) return;
      setState(
        () => _phase = error is FormatException
            ? _LockPhase.invalidRecord
            : _LockPhase.loadFailed,
      );
    }
    if (_firstFrameDeferred) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _releaseFirstFrame());
    }
  }

  void _releaseFirstFrame() {
    if (!_firstFrameDeferred) return;
    _firstFrameDeferred = false;
    WidgetsBinding.instance.allowFirstFrame();
  }

  @override
  void didUpdateWidget(covariant AppLock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.savedThemeMode != this.widget.savedThemeMode) {
      this._themeMode = this.widget.savedThemeMode;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      setState(() {
        this._isInactive = state != AppLifecycleState.resumed;
      });
    }

    if (!this._enabled) {
      return;
    }

    if (state == AppLifecycleState.paused) _onPause();

    if (state == AppLifecycleState.resumed) {
      this._autoLockTimer?.cancel();
      if (this._authenticating) {
        if (!this._backgroundTimeExpired) {
          this._backgroundedAt = null;
        }
      } else {
        this._checkBackgroundTime();
      }
    }

    super.didChangeAppLifecycleState(state);
  }

  bool get _sessionStarted =>
      _phase == _LockPhase.unlocked || _phase == _LockPhase.covered;

  void _onPause() {
    if (_phase != _LockPhase.unlocked) return;
    _backgroundedAt ??= LockScreenSettings.instance.now();
    if (!_authenticating) _lockAfterDelay();
  }

  bool get _backgroundTimeExpired {
    final int? backgroundedAt = this._backgroundedAt;
    return backgroundedAt != null &&
        LockScreenSettings.instance.now() - backgroundedAt >=
            LockScreenSettings.instance.getAutoLockTime();
  }

  void _lockAfterDelay() {
    _setPhase(_LockPhase.covered);
    final int elapsed =
        LockScreenSettings.instance.now() - this._backgroundedAt!;
    this._autoLockTimer = Timer(
      Duration(
        milliseconds: max(
          0,
          LockScreenSettings.instance.getAutoLockTime() - elapsed,
        ),
      ),
      () {
        this._backgroundedAt = null;
        unawaited(this.showLockScreen());
      },
    );
  }

  void _checkBackgroundTime() {
    if (this._backgroundedAt == null) {
      return;
    }
    final bool expired = this._backgroundTimeExpired;
    this._backgroundedAt = null;
    if (expired) {
      unawaited(this.showLockScreen());
    } else {
      _setPhase(_LockPhase.unlocked);
    }
  }

  // System prompts can background the app, so pauses during an in-app
  // authentication are timed and enforced once it ends.
  bool suspendForAuthentication() {
    if (_authenticating || _phase != _LockPhase.unlocked) return false;
    setState(() {
      this._authenticating = true;
    });
    return true;
  }

  void resumeAfterAuthentication({required bool succeeded}) {
    if (!mounted) {
      return;
    }
    setState(() {
      this._authenticating = false;
    });
    if (!this._enabled || _phase != _LockPhase.unlocked) {
      this._backgroundedAt = null;
      return;
    }
    final bool paused =
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.paused;
    if (succeeded) {
      this._backgroundedAt = paused ? LockScreenSettings.instance.now() : null;
    }
    if (this._backgroundedAt == null) {
      return;
    }
    if (paused) {
      this._lockAfterDelay();
    } else {
      this._checkBackgroundTime();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    LockScreenSettings.instance.removeListener(_updateLockMethod);

    this._autoLockTimer?.cancel();
    _releaseFirstFrame();

    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: widget.debugShowCheckedModeBanner,
      home: _home(),
      navigatorKey: _navigatorKey,
      themeMode: this._themeMode,
      theme: widget.lightTheme,
      darkTheme: widget.darkTheme,
      locale: widget.locale,
      supportedLocales:
          widget.supportedLocales ?? const <Locale>[Locale('en', 'US')],
      localeListResolutionCallback: widget.localeListResolutionCallback,
      localizationsDelegates: widget.localizationsDelegates,
      onGenerateRoute: (settings) {
        if (!_sessionStarted) return null;
        switch (settings.name) {
          case '/lock-screen':
            return PageRouteBuilder(
              pageBuilder: (_, _, _) => this._lockScreen,
              settings: settings,
            );
          case '/unlocked':
            return PageRouteBuilder(
              pageBuilder: (_, _, _) =>
                  this._unlockedContent(settings.arguments),
              settings: settings,
            );
        }
        return null;
      },
    );
  }

  Widget _home() {
    switch (_phase) {
      case _LockPhase.loading:
        return _firstFrameDeferred
            ? const SizedBox.shrink()
            : const Scaffold(body: Center(child: CircularProgressIndicator()));
      case _LockPhase.loadFailed:
      case _LockPhase.invalidRecord:
      case _LockPhase.loggingOut:
        final logout = _phase == _LockPhase.loadFailed
            ? null
            : LockScreenSettings.instance.recoveryLogout;
        return LockLoadError(
          enabled: _phase != _LockPhase.loggingOut,
          onRetry: _retry,
          onLogout: logout == null
              ? null
              : (context) => _retry(logout: () => logout(context)),
        );
      case _LockPhase.lockedOnLaunch:
        return _lockScreen;
      case _LockPhase.unlocked:
      case _LockPhase.covered:
        return _lockedAtLaunch ? _lockScreen : _unlockedContent(null);
    }
  }

  Widget get _lockScreen {
    return PopScope(canPop: false, child: this.widget.lockScreen);
  }

  Widget _unlockedContent(Object? args) {
    return Stack(
      fit: StackFit.expand,
      children: [
        this.widget.builder(args),
        if (this.isHidingContent)
          Positioned.fill(
            key: appLockContentObscurerKey,
            child: AbsorbPointer(
              child: Builder(
                builder: (context) => ColoredBox(
                  color: Theme.of(context).scaffoldBackgroundColor,
                ),
              ),
            ),
          ),
      ],
    );
  }

  bool get isHidingContent =>
      _phase != _LockPhase.unlocked ||
      (this._enabled && !this._authenticating && this._isInactive);

  void didUnlock([Object? args]) {
    final wasLaunch = _phase == _LockPhase.lockedOnLaunch;
    if (!wasLaunch && _phase != _LockPhase.covered) return;
    widget.onUnlock?.call();
    _setPhase(_LockPhase.unlocked);
    final navigator = _navigatorKey.currentState!;
    if (wasLaunch) {
      navigator.pushReplacementNamed('/unlocked', arguments: args);
    } else {
      navigator.pop();
    }
  }

  Future<void> didLogOut(ModalRoute<void> lockRoute) async {
    final navigator = lockRoute.navigator!;
    // Dispose the account navigator before mounting the signed-out app.
    while (!lockRoute.isFirst) {
      navigator.removeRouteBelow(lockRoute);
    }
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    _autoLockTimer?.cancel();
    _backgroundedAt = null;
    _enabled = false;
    _authenticating = false;
    _setPhase(_LockPhase.unlocked);
    navigator.pushReplacementNamed('/unlocked');
  }

  void _updateLockMethod() {
    if (_phase == _LockPhase.loading) return;
    final enabled = LockScreenSettings.instance.getIsAppLockSet();
    if (_enabled == enabled) return;
    setState(() => _enabled = enabled);
    if (!enabled) {
      _autoLockTimer?.cancel();
      _backgroundedAt = null;
      if (_phase == _LockPhase.covered && _lockRoute == null) {
        _setPhase(_LockPhase.unlocked);
      }
    } else if (WidgetsBinding.instance.lifecycleState ==
        AppLifecycleState.paused) {
      _onPause();
    }
  }

  void setThemeMode(ThemeMode themeMode) {
    if (this._themeMode == themeMode) {
      return;
    }
    setState(() {
      this._themeMode = themeMode;
    });
  }

  Future<void> showLockScreen({bool manual = false}) {
    if (!_sessionStarted) return Future.value();
    return _lockRoute ??= _presentLockScreen(manual);
  }

  Future<void> _presentLockScreen(bool manual) async {
    _setPhase(_LockPhase.covered);
    try {
      await _navigatorKey.currentState!.pushNamed(
        '/lock-screen',
        arguments: {'manual': manual},
      );
    } finally {
      _lockRoute = null;
    }
  }

  void _setPhase(_LockPhase phase) {
    if (_phase == phase) return;
    setState(() => _phase = phase);
    widget.onLockStateChanged?.call(phase != _LockPhase.unlocked);
  }
}
