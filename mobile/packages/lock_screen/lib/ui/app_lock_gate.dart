import 'package:ente_lock_screen/lock_screen_settings.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:flutter/material.dart';
import 'package:logging/logging.dart';

class AppLockGate extends StatefulWidget {
  const AppLockGate({
    super.key,
    required this.builder,
    this.locale,
    this.onLogout,
  });

  final Widget Function(bool enabled) builder;
  final Locale? locale;
  final Future<void> Function(BuildContext)? onLogout;

  @override
  State<AppLockGate> createState() => _AppLockGateState();
}

class _AppLockGateState extends State<AppLockGate> {
  late Future<bool> _enabled;
  bool _firstFrameDeferred = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.deferFirstFrame();
    _enabled = _load();
  }

  void _releaseFirstFrame() {
    if (!_firstFrameDeferred) return;
    _firstFrameDeferred = false;
    WidgetsBinding.instance.allowFirstFrame();
  }

  @override
  void dispose() {
    _releaseFirstFrame();
    super.dispose();
  }

  Future<void> _confirmLogout(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        content: Text(context.strings.areYouSureYouWantToLogout),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.strings.cancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(context.strings.logout),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted && context.mounted) {
      setState(() {
        _enabled = widget.onLogout!(context).then((_) => _load());
      });
    }
  }

  Future<bool> _load() async {
    try {
      return await LockScreenSettings.instance.shouldShowLockScreen();
    } catch (error, stack) {
      Logger('AppLock').warning('Could not load the app lock', error, stack);
      rethrow;
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<bool>(
    future: _enabled,
    builder: (context, snapshot) {
      final loading = snapshot.connectionState != ConnectionState.done;
      if (loading && _firstFrameDeferred) return const SizedBox.shrink();
      if (_firstFrameDeferred) {
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => _releaseFirstFrame(),
        );
      }
      if (snapshot.hasData) return widget.builder(snapshot.requireData);
      return MaterialApp(
        locale: widget.locale,
        supportedLocales: StringsLocalizations.supportedLocales,
        localizationsDelegates: StringsLocalizations.localizationsDelegates,
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(context.strings.somethingWentWrong),
                  TextButton(
                    onPressed: loading
                        ? null
                        : () => setState(() {
                            _enabled = _load();
                          }),
                    child: Text(context.strings.retry),
                  ),
                  if (snapshot.error is IncompleteLegacyLock &&
                      widget.onLogout != null)
                    TextButton(
                      onPressed: loading ? null : () => _confirmLogout(context),
                      child: Text(context.strings.logout),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}
