import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/widgets.dart";
import "package:intl/intl.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/file/local_date_time.dart";

enum GroupType { day, week, month, size, year, none }

extension GroupTypeExtension on GroupType {
  String get name {
    switch (this) {
      case GroupType.day:
        return "Day";
      case GroupType.week:
        return "Week";
      case GroupType.month:
        return "Month";
      case GroupType.size:
        return "Size";
      case GroupType.year:
        return "Year";
      case GroupType.none:
        return "None";
    }
  }

  String getLocalizedName(BuildContext context) {
    switch (this) {
      case GroupType.day:
        return context.strings.groupByDay;
      case GroupType.week:
        return context.strings.groupByWeek;
      case GroupType.month:
        return context.strings.groupByMonth;
      case GroupType.size:
        return "Size";
      case GroupType.year:
        return context.strings.groupByYear;
      case GroupType.none:
        return "None";
    }
  }

  bool timeGrouping() {
    return this == GroupType.day ||
        this == GroupType.week ||
        this == GroupType.month ||
        this == GroupType.year;
  }

  bool showGroupHeader() => timeGrouping();

  bool showScrollbarDivisions() => timeGrouping();

  String getTitle(BuildContext context, EnteFile file) {
    final date = file.galleryDateTime;
    if (this == GroupType.day) {
      return _getDayTitle(context, date);
    } else if (this == GroupType.week) {
      return _getWeekTitle(context, date);
    } else if (this == GroupType.year) {
      return _getYearTitle(context, date);
    } else if (this == GroupType.month) {
      return _getMonthTitle(context, date);
    } else {
      throw UnimplementedError("getTitle not implemented for $this");
    }
  }

  (int, int) getGroupRange(EnteFile file) {
    final date = file.galleryDateTime;
    switch (this) {
      case GroupType.day:
        final startOfDay = DateTime.utc(date.year, date.month, date.day);
        final endOfDay = DateTime.utc(date.year, date.month, date.day + 1);
        return (
          startOfDay.microsecondsSinceEpoch,
          endOfDay.microsecondsSinceEpoch - 1,
        );
      case GroupType.week:
        final startOfWeek = startOfISOWeek(date);
        final endOfWeek = startOfNextISOWeek(date);
        return (
          startOfWeek.microsecondsSinceEpoch,
          endOfWeek.microsecondsSinceEpoch - 1,
        );
      case GroupType.month:
        final startOfMonth = DateTime.utc(date.year, date.month);
        final endOfMonth = DateTime.utc(date.year, date.month + 1);
        return (
          startOfMonth.microsecondsSinceEpoch,
          endOfMonth.microsecondsSinceEpoch - 1,
        );
      case GroupType.year:
        final startOfYear = DateTime.utc(date.year);
        final endOfYear = DateTime.utc(date.year + 1);
        return (
          startOfYear.microsecondsSinceEpoch,
          endOfYear.microsecondsSinceEpoch - 1,
        );
      default:
        throw UnimplementedError("not implemented for $this");
    }
  }

  String _getDayTitle(BuildContext context, DateTime date) {
    final now = wallClockNow();
    if (date.year == now.year && date.month == now.month) {
      if (date.day == now.day) {
        return context.strings.dayToday;
      } else if (date.day == now.day - 1) {
        return context.strings.dayYesterday;
      }
    }
    if (date.year != now.year) {
      return DateFormat.yMMMEd(
        Localizations.localeOf(context).languageCode,
      ).format(date);
    } else {
      return DateFormat.MMMEd(
        Localizations.localeOf(context).languageCode,
      ).format(date);
    }
  }

  String _getWeekTitle(BuildContext context, DateTime date) {
    final now = wallClockNow();

    final startOfWeek = startOfISOWeek(date);
    final nowStartOfWeek = startOfISOWeek(now);

    if (startOfWeek == nowStartOfWeek) {
      return context.strings.thisWeek;
    }

    final lastWeekStart = startOfISOWeek(
      DateTime.utc(now.year, now.month, now.day - 7),
    );
    if (startOfWeek == lastWeekStart) {
      return context.strings.lastWeek;
    }

    final endOfWeek = DateTime.utc(
      startOfWeek.year,
      startOfWeek.month,
      startOfWeek.day + 6,
    );
    return "${DateFormat.MMMd(Localizations.localeOf(context).languageCode).format(startOfWeek)} - ${DateFormat.MMMd(Localizations.localeOf(context).languageCode).format(endOfWeek)}, ${endOfWeek.year}";
  }

  String _getMonthTitle(BuildContext context, DateTime date) {
    final now = wallClockNow();

    if (date.year == now.year && date.month == now.month) {
      return context.strings.thisMonth;
    }

    return DateFormat.yMMM(
      Localizations.localeOf(context).languageCode,
    ).format(date);
  }

  String _getYearTitle(BuildContext context, DateTime date) {
    final now = wallClockNow();

    if (date.year == now.year) {
      return context.strings.thisYear;
    }

    return DateFormat.y(
      Localizations.localeOf(context).languageCode,
    ).format(date);
  }
}
