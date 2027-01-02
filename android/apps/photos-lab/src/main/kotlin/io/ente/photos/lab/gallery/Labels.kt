package io.ente.photos.lab.gallery

import android.content.Context
import android.text.format.DateFormat
import io.ente.photos.lab.Strings
import java.time.DayOfWeek
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.ZonedDateTime
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import java.util.Date
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap

private val formatterCache = ConcurrentHashMap<String, DateTimeFormatter>()

internal fun dayLabel(date: LocalDate, today: LocalDate): String =
    when {
        date == today -> Strings.today
        date == today.minusDays(1) -> Strings.yesterday
        date.year == today.year -> date.format(localized("EEEdMMM"))
        else -> date.format(localized("dMMMy"))
    }

internal fun weekLabel(weekStart: LocalDate, today: LocalDate): String {
    val currentWeek = today.with(DayOfWeek.MONDAY)
    if (weekStart == currentWeek) return Strings.thisWeek
    if (weekStart == currentWeek.minusWeeks(1)) return Strings.lastWeek
    val weekEnd = weekStart.plusDays(6)
    return when {
        weekStart.year != weekEnd.year ->
            "${weekStart.format(localized("dMMMy"))} – ${weekEnd.format(localized("dMMMy"))}"
        weekStart.year != today.year ->
            "${weekStart.format(localized("dMMM"))} – ${weekEnd.format(localized("dMMMy"))}"
        weekStart.month == weekEnd.month ->
            "${weekStart.format(localized("dMMM"))} – ${weekEnd.dayOfMonth}"
        else -> "${weekStart.format(localized("dMMM"))} – ${weekEnd.format(localized("dMMM"))}"
    }
}

internal fun monthLabel(date: LocalDate): String = date.format(localized("MMMMy"))

internal fun sectionLabel(date: LocalDate, grouping: TimelineGrouping, today: LocalDate): String =
    when (grouping) {
        TimelineGrouping.Day -> dayLabel(date, today)
        TimelineGrouping.Week -> weekLabel(date, today)
        TimelineGrouping.Month -> monthLabel(date)
        TimelineGrouping.Year -> date.year.toString()
    }

internal fun scrubberLabel(date: LocalDate, grouping: TimelineGrouping): String =
    when (grouping) {
        TimelineGrouping.Day,
        TimelineGrouping.Week,
        TimelineGrouping.Month -> monthLabel(date)
        TimelineGrouping.Year -> date.year.toString()
    }

private fun localized(skeleton: String): DateTimeFormatter {
    val locale = Locale.getDefault()
    val key = "${locale.toLanguageTag()}:$skeleton"
    return formatterCache.getOrPut(key) {
        DateTimeFormatter.ofPattern(DateFormat.getBestDateTimePattern(locale, skeleton), locale)
    }
}

internal fun Photo.takenAt(): ZonedDateTime =
    Instant.ofEpochMilli(takenAt).atZone(ZoneId.systemDefault())

internal fun spokenLabel(photo: Photo): String {
    val locale = Locale.getDefault()
    val formatter =
        formatterCache.getOrPut("${locale.toLanguageTag()}:LONG_DATE") {
            DateTimeFormatter.ofLocalizedDate(FormatStyle.LONG).withLocale(locale)
        }
    return listOfNotNull(
            when (photo.badge) {
                Badge.Video -> Strings.video
                Badge.SlowMotion -> Strings.slowMotionVideo
                Badge.Gif -> Strings.gif
                Badge.Raw -> Strings.rawPhoto
                null -> Strings.photo
            },
            Strings.favorite.takeIf { photo.isFavorite },
            photo.takenAt().format(formatter),
        )
        .joinToString()
}

internal fun timeLabel(photo: Photo, context: Context): String =
    DateFormat.getTimeFormat(context).format(Date(photo.takenAt))

internal fun durationLabel(millis: Long): String {
    val seconds = millis / 1_000
    val rest = String.format(Locale.getDefault(), "%02d", seconds % 60)
    return if (seconds < 3_600) "${seconds / 60}:$rest"
    else "${seconds / 3_600}:${String.format(Locale.getDefault(), "%02d", seconds / 60 % 60)}:$rest"
}
