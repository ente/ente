package io.ente.space

import android.content.Context
import android.text.format.DateUtils

internal fun Context.shortAge(
    createdAtMs: Long,
    nowMs: Long = System.currentTimeMillis(),
): String {
    val minutes = ((nowMs - createdAtMs) / DateUtils.MINUTE_IN_MILLIS).toInt()
    return when {
        minutes < 1 -> getString(R.string.age_now)
        minutes < 60 -> getString(R.string.age_minutes, minutes)
        minutes < 24 * 60 -> getString(R.string.age_hours, minutes / 60)
        minutes < 7 * 24 * 60 -> getString(R.string.age_days, minutes / (24 * 60))
        else ->
            DateUtils.formatDateTime(
                this,
                createdAtMs,
                DateUtils.FORMAT_SHOW_DATE or DateUtils.FORMAT_ABBREV_MONTH,
            )
    }
}

internal fun Context.longAge(createdAtMs: Long, nowMs: Long): String {
    val minutes = ((nowMs - createdAtMs) / DateUtils.MINUTE_IN_MILLIS).toInt()
    return when {
        minutes < 1 -> getString(R.string.post_just_now)
        minutes < 7 * 24 * 60 -> getString(R.string.post_ago, shortAge(createdAtMs, nowMs))
        else -> shortAge(createdAtMs, nowMs)
    }
}
