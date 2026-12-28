package io.ente.space

import org.junit.Assert.assertEquals
import org.junit.Test

class AgeTest {
    @Test
    fun theUnitGrowsWithTheAge() {
        val minute = 60_000L
        val hour = 60 * minute
        val day = 24 * hour
        fun minutes(count: Int) = Age.Ago(R.string.age_minutes, count)
        fun hours(count: Int) = Age.Ago(R.string.age_hours, count)
        fun days(count: Int) = Age.Ago(R.string.age_days, count)
        val ages =
            mapOf(
                -minute to Age.Now,
                minute - 1 to Age.Now,
                minute to minutes(1),
                26 * minute to minutes(26),
                hour - 1 to minutes(59),
                hour to hours(1),
                day - 1 to hours(23),
                day to days(1),
                7 * day - 1 to days(6),
                7 * day to Age.Dated,
            )
        for ((passed, age) in ages) assertEquals(age, age(5, 5 + passed))
    }
}
