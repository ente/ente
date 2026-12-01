import 'package:ente_frb/lock.dart';

export 'package:ente_frb/lock.dart' show LockPolicy;

abstract class LockScreenHost {
  LockPolicy get lockPolicy;

  bool get hasAccountOnDevice;

  bool isLoggedIn();

  Future<void> logout();
}
