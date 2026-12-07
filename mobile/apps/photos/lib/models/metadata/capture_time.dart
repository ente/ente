import "package:photos/models/metadata/file_magic.dart";

const _quarterHour = 15 * Duration.microsecondsPerMinute;
const _earliestUtcOffset = -12 * Duration.microsecondsPerHour;
const _latestUtcOffset = 14 * Duration.microsecondsPerHour;
const _dateTimeRangeMicros = 8640000000000000000;

int resolveLocalCaptureTime(PubMagicMetadata? metadata, int creationTime) {
  final editedTime = metadata?.editedTime == 0 ? null : metadata?.editedTime;
  return _trustedCaptureWallClock(
        metadata?.dateTime,
        metadata?.offsetTime,
        editedTime,
      ) ??
      _deviceWallClock(editedTime ?? creationTime);
}

int? _trustedCaptureWallClock(
  String? dateTime,
  String? offsetTime,
  int? editedTime,
) {
  final wallClock = _parseWallClock(dateTime);
  if (wallClock == null) return null;
  final isCaptureLocal = editedTime == null
      ? offsetTime != "Z"
      : _isUtcOffset(wallClock - editedTime);
  return isCaptureLocal ? wallClock : null;
}

int? _parseWallClock(String? dateTime) {
  if (dateTime == null || dateTime.isEmpty) return null;
  return DateTime.tryParse("${dateTime}Z")?.microsecondsSinceEpoch;
}

int _deviceWallClock(int instant) {
  if (instant < -_dateTimeRangeMicros || instant > _dateTimeRangeMicros) {
    return instant;
  }
  return instant +
      DateTime.fromMicrosecondsSinceEpoch(
        instant,
      ).timeZoneOffset.inMicroseconds;
}

bool _isUtcOffset(int micros) =>
    micros % _quarterHour == 0 &&
    micros >= _earliestUtcOffset &&
    micros <= _latestUtcOffset;
