import "dart:ffi";
import "dart:io";

import "package:ffi/ffi.dart";

final class _Timespec extends Struct {
  @Long()
  external int seconds;

  @Long()
  external int nanoseconds;
}

const _darwinClockMonotonicRaw = 4;
const _linuxClockBoottime = 7;

/// Milliseconds since boot, including time asleep. Changing the date does not
/// move it, and it restarts from zero after a reboot.
final int Function() bootClockMillis = _bootClock();

int Function() _bootClock() {
  if (Platform.isWindows) {
    return DynamicLibrary.open(
      "kernel32.dll",
    ).lookupFunction<Uint64 Function(), int Function()>(
      "GetTickCount64",
      isLeaf: true,
    );
  }
  final clockId = Platform.isIOS || Platform.isMacOS
      ? _darwinClockMonotonicRaw
      : _linuxClockBoottime;
  final clockGettime = DynamicLibrary.process()
      .lookupFunction<
        Int Function(Int, Pointer<_Timespec>),
        int Function(int, Pointer<_Timespec>)
      >("clock_gettime", isLeaf: true);
  return () => using((arena) {
    final time = arena<_Timespec>();
    clockGettime(clockId, time);
    return time.ref.seconds * 1000 + time.ref.nanoseconds ~/ 1000000;
  });
}
