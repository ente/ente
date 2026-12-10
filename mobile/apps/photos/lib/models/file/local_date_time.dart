import "package:photos/src/rust/api/metadata_api.dart" show photoLocalTime;

const _dateTimeRangeMicros = 8640000000000000000;

int localDateTimeOf(int creationTime, String? dateTime) => photoLocalTime(
  creationTime: creationTime,
  localDateTime: dateTime,
  utcOffsetSeconds: utcOffsetSeconds(creationTime),
);

int utcOffsetSeconds(int instant) {
  if (instant < -_dateTimeRangeMicros || instant > _dateTimeRangeMicros) {
    return 0;
  }
  return DateTime.fromMicrosecondsSinceEpoch(instant).timeZoneOffset.inSeconds;
}

int phoneWallClock(int instant) =>
    instant + utcOffsetSeconds(instant) * Duration.microsecondsPerSecond;

DateTime wallClockDateTime(int wallClock) =>
    DateTime.fromMicrosecondsSinceEpoch(wallClock, isUtc: true);

DateTime wallClockNow() =>
    wallClockDateTime(phoneWallClock(DateTime.now().microsecondsSinceEpoch));

DateTime localFieldsOf(DateTime wallClock) => DateTime(
  wallClock.year,
  wallClock.month,
  wallClock.day,
  wallClock.hour,
  wallClock.minute,
  wallClock.second,
  wallClock.millisecond,
  wallClock.microsecond,
);

DateTime wallClockOfLocalFields(DateTime local) => DateTime.utc(
  local.year,
  local.month,
  local.day,
  local.hour,
  local.minute,
  local.second,
  local.millisecond,
  local.microsecond,
);
