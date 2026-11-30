import 'package:ente_lock_screen/lock_screen_settings.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:flutter/material.dart';
import 'package:logging/logging.dart';

class AppLockGate extends StatefulWidget {
  const AppLockGate({super.key, required this.builder, this.locale});

  final Widget Function(bool enabled) builder;
  final Locale? locale;

  @override
  State<AppLockGate> createState() => _AppLockGateState();
}

class _AppLockGateState extends State<AppLockGate> {
  late Future<bool> _enabled = _load();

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
      if (snapshot.connectionState != ConnectionState.done) {
        return const SizedBox.shrink();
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
                    onPressed: () => setState(() {
                      _enabled = _load();
                    }),
                    child: Text(context.strings.retry),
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
