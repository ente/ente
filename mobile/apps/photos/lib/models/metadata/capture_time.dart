import "dart:math" as math;

import "package:photos/models/metadata/file_magic.dart";

const _zero = 0x30;
const _dash = 0x2D;
const _colon = 0x3A;
const _dot = 0x2E;
const _timeSeparator = 0x54;
const _powersOfTen = [1, 10, 100, 1000, 10000, 100000];
const _quarterHour = 15 * Duration.microsecondsPerMinute;
const _earliestUtcOffset = -12 * Duration.microsecondsPerHour;
const _latestUtcOffset = 14 * Duration.microsecondsPerHour;
final _utcOffsetPattern = RegExp(r"^([+-])(\d{2}):?([0-5]\d)$");

int resolveLocalCaptureTime({
  required String? dateTime,
  required String? offsetTime,
  required int? editedTime,
  required int creationTime,
}) {
  final edited = editedTime == 0 ? null : editedTime;
  return trustedCaptureWallClock(
        dateTime: dateTime,
        offsetTime: offsetTime,
        editedTime: edited,
      ) ??
      deviceWallClock(edited ?? creationTime);
}

int? trustedCaptureWallClock({
  required String? dateTime,
  required String? offsetTime,
  required int? editedTime,
}) {
  final wallClock = parseWallClock(dateTime);
  if (wallClock == null) return null;
  final isCaptureLocal = editedTime == null || editedTime == 0
      ? offsetTime != "Z"
      : isUtcOffset(wallClock - editedTime);
  return isCaptureLocal ? wallClock : null;
}

Map<String, dynamic> editedCaptureTimeMetadata(
  int wallClock,
  String? offsetTime,
) {
  final offset = parseUtcOffset(offsetTime);
  final instant = offset != null
      ? wallClock - offset
      : localFieldsFromWallClock(wallClock).microsecondsSinceEpoch;
  return {
    editTimeKey: instant,
    dateTimeKey: formatPubMagicDateTime(wallClockDateTime(wallClock)),
  };
}

int? parseWallClock(String? dateTime) {
  if (dateTime == null || dateTime.isEmpty) return null;
  return _parseIsoWallClock(dateTime) ??
      DateTime.tryParse("${dateTime}Z")?.microsecondsSinceEpoch;
}

int? _parseIsoWallClock(String value) {
  if (value.length < 19 ||
      value.codeUnitAt(4) != _dash ||
      value.codeUnitAt(7) != _dash ||
      value.codeUnitAt(10) != _timeSeparator ||
      value.codeUnitAt(13) != _colon ||
      value.codeUnitAt(16) != _colon) {
    return null;
  }
  final year = _parseField(value, 0, 4, 0, 9999);
  final month = _parseField(value, 5, 7, 1, 12);
  final day = _parseField(value, 8, 10, 1, 31);
  final hour = _parseField(value, 11, 13, 0, 23);
  final minute = _parseField(value, 14, 16, 0, 59);
  final second = _parseField(value, 17, 19, 0, 59);
  final microsecond = _parseFraction(value);
  if (year == null ||
      month == null ||
      day == null ||
      hour == null ||
      minute == null ||
      second == null ||
      microsecond == null) {
    return null;
  }
  return DateTime.utc(
    year,
    month,
    day,
    hour,
    minute,
    second,
    0,
    microsecond,
  ).microsecondsSinceEpoch;
}

int? _parseFraction(String value) {
  if (value.length == 19) return 0;
  if (value.length == 20 || value.codeUnitAt(19) != _dot) return null;
  final digits = value.length - 20;
  final fraction = _parseDigits(value, 20, 20 + math.min(digits, 6));
  if (fraction == null || _parseDigits(value, 26, value.length) == null) {
    return null;
  }
  return digits >= 6 ? fraction : fraction * _powersOfTen[6 - digits];
}

int? _parseField(String value, int start, int end, int min, int max) {
  final field = _parseDigits(value, start, end);
  return field != null && field >= min && field <= max ? field : null;
}

int? _parseDigits(String value, int start, int end) {
  var result = 0;
  for (var i = start; i < end; i++) {
    final digit = value.codeUnitAt(i) - _zero;
    if (digit < 0 || digit > 9) return null;
    result = result * 10 + digit;
  }
  return result;
}

int deviceWallClock(int instant) =>
    instant +
    DateTime.fromMicrosecondsSinceEpoch(instant).timeZoneOffset.inMicroseconds;

DateTime wallClockDateTime(int wallClock) =>
    DateTime.fromMicrosecondsSinceEpoch(wallClock, isUtc: true);

DateTime wallClockNow() =>
    wallClockDateTime(deviceWallClock(DateTime.now().microsecondsSinceEpoch));

DateTime wallClockFromLocalFields(DateTime local) => DateTime.utc(
  local.year,
  local.month,
  local.day,
  local.hour,
  local.minute,
  local.second,
  local.millisecond,
  local.microsecond,
);

DateTime localFieldsFromWallClock(int wallClock) {
  final date = wallClockDateTime(wallClock);
  return DateTime(
    date.year,
    date.month,
    date.day,
    date.hour,
    date.minute,
    date.second,
    date.millisecond,
    date.microsecond,
  );
}

bool isUtcOffset(int micros) =>
    micros % _quarterHour == 0 &&
    micros >= _earliestUtcOffset &&
    micros <= _latestUtcOffset;

int? parseUtcOffset(String? offsetTime) {
  final match = _utcOffsetPattern.firstMatch(offsetTime ?? "");
  if (match == null) return null;
  final sign = match.group(1) == "-" ? -1 : 1;
  final micros =
      sign *
      (int.parse(match.group(2)!) * Duration.microsecondsPerHour +
          int.parse(match.group(3)!) * Duration.microsecondsPerMinute);
  return isUtcOffset(micros) ? micros : null;
}
