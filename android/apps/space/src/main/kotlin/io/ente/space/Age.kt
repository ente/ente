package io.ente.space

import android.content.Context
import android.text.format.DateUtils
import androidx.annotation.StringRes

internal sealed interface Age {
    data object Now : Age

    data class Ago(@StringRes val unit: Int, val count: Int) : Age

    data object Dated : Age
}

internal fun age(createdAtMs: Long, nowMs: Long): Age {
    val minutes = ((nowMs - createdAtMs) / DateUtils.MINUTE_IN_MILLIS).toInt()
    return when {
        minutes < 1 -> Age.Now
        minutes < 60 -> Age.Ago(R.string.age_minutes, minutes)
        minutes < 24 * 60 -> Age.Ago(R.string.age_hours, minutes / 60)
        minutes < 7 * 24 * 60 -> Age.Ago(R.string.age_days, minutes / (24 * 60))
        else -> Age.Dated
    }
}

internal fun Context.shortAge(
    createdAtMs: Long,
    nowMs: Long = System.currentTimeMillis(),
): String =
    when (val age = age(createdAtMs, nowMs)) {
        Age.Now -> getString(R.string.age_now)
        is Age.Ago -> getString(age.unit, age.count)
        Age.Dated -> date(createdAtMs)
    }

internal fun Context.longAge(createdAtMs: Long, nowMs: Long): String =
    when (val age = age(createdAtMs, nowMs)) {
        Age.Now -> getString(R.string.post_just_now)
        is Age.Ago -> getString(R.string.post_ago, getString(age.unit, age.count))
        Age.Dated -> date(createdAtMs)
    }

private fun Context.date(ms: Long): String =
    DateUtils.formatDateTime(
        this,
        ms,
        DateUtils.FORMAT_SHOW_DATE or DateUtils.FORMAT_ABBREV_MONTH,
    )
