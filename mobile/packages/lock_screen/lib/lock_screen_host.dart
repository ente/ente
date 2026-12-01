import 'package:ente_frb/lock.dart';
import 'package:flutter/widgets.dart';

export 'package:ente_frb/lock.dart' show LockPolicy;

class LockScreenData {
  const LockScreenData({this.logoutThisDevice});

  final Future<void> Function(BuildContext)? logoutThisDevice;
}

abstract class LockScreenHost {
  LockPolicy get lockPolicy;

  LockScreenData? get lockScreenData;

  bool isLoggedIn();

  Future<void> logout();
}
