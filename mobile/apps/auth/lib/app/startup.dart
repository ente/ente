import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

class StartupInitializer {
  StartupInitializer(this._steps);

  final List<Future<void> Function()> _steps;
  int _nextStep = 0;

  Future<void> run() async {
    while (_nextStep < _steps.length) {
      await _steps[_nextStep]();
      _nextStep++;
    }
  }
}

bool isKeyringStartupError(Object error) {
  return error is PlatformException && error.code == 'Libsecret error';
}

String formatStartupError(Object error) {
  if (error is! PlatformException) return error.toString();
  final parts = <String>[
    error.code,
    if (error.message != null && error.message!.isNotEmpty) error.message!,
    if (error.details != null) error.details.toString(),
  ];
  return 'PlatformException(${parts.join(': ')})';
}

String formatStartupErrorDetails(
  Object error, {
  StackTrace? stackTrace,
  String? appVersion,
  String? logFilePath,
}) {
  final buffer = StringBuffer();
  if (appVersion != null && appVersion.isNotEmpty) {
    buffer.writeln('Ente Auth $appVersion');
  }
  buffer.write(formatStartupError(error));
  if (logFilePath != null) {
    buffer.write('\nLog file: $logFilePath');
  }
  if (stackTrace != null && stackTrace.toString().isNotEmpty) {
    buffer
      ..writeln()
      ..writeln()
      ..write(stackTrace);
  }
  return buffer.toString();
}

Future<void> runAuthStartup({
  required StartupInitializer initializer,
  required void Function(Widget app) runAppFn,
  required FutureOr<Widget> Function() buildApp,
  required FutureOr<Widget> Function(
    Object error,
    StackTrace stackTrace,
    int retryFailures,
    Future<void> Function() onRetry,
  )
  buildErrorApp,
  required void Function(Object error, StackTrace stackTrace) onError,
}) async {
  var hasFailedOnce = false;
  var retryFailures = 0;

  Future<void> start() async {
    try {
      await initializer.run();
      runAppFn(await buildApp());
    } catch (e, s) {
      onError(e, s);
      if (hasFailedOnce) {
        retryFailures++;
      } else {
        hasFailedOnce = true;
      }
      runAppFn(await buildErrorApp(e, s, retryFailures, start));
    }
  }

  await start();
}
