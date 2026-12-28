package io.ente.space

import io.ente.space.bindings.SpaceLimits
import io.ente.space.ui.capped
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

internal val testLimits =
    SpaceLimits(
        maxPostPhotos = 10u,
        maxTextChars = 1000u,
        maxVideoBytes = 15_728_598uL,
        maxVideoDurationMs = 20_000u,
        minClipDurationMs = 1000u,
    )

class ClipEditTest {
    @Test
    fun textLimitCountsUnicodeCodePoints() {
        assertEquals("a🌞", capped("a🌞b", 2))
        assertEquals("🌞🌞", capped("🌞🌞", 2))
    }

    private val long = ClipEdit(durationMs = 90_000, rules = testLimits)

    private fun ClipEdit.spans() = Triple(startMs, endMs, coverMs)

    @Test
    fun startsWithTheFirstTwentySecondsAndTheirFirstFrame() {
        assertEquals(Triple(0L, 20_000L, 0L), long.spans())
        assertEquals(
            Triple(0L, 3_450L, 0L),
            ClipEdit(durationMs = 3_450, rules = testLimits).spans(),
        )
        assertTrue(long.sound)
    }

    @Test
    fun aHandleStopsAtTwentySecondsAtOneSecondAndAtTheEnds() {
        assertEquals(Triple(0L, 20_000L, 0L), long.startingAt(-500).spans())
        assertEquals(Triple(19_000L, 20_000L, 19_000L), long.startingAt(60_000).spans())
        assertEquals(Triple(0L, 1_000L, 0L), long.endingAt(200).spans())
        assertEquals(Triple(0L, 20_000L, 0L), long.endingAt(60_000).spans())

        val last = long.movedTo(89_000)
        assertEquals(Triple(70_000L, 90_000L, 70_000L), last.spans())
        assertEquals(90_000, last.startingAt(80_000).endingAt(200_000).endMs)
        assertEquals(70_000, last.startingAt(0).startMs)

        val short = ClipEdit(durationMs = 600, rules = testLimits)
        assertEquals(Triple(0L, 600L, 0L), short.startingAt(300).endingAt(100).spans())
    }

    @Test
    fun theCoverStaysInsideTheClipAndTravelsWithIt() {
        val edit = long.coveredAt(8_000)
        assertEquals(Triple(30_000L, 50_000L, 38_000L), edit.movedTo(30_000).spans())
        assertEquals(10_000, edit.startingAt(10_000).coverMs)
        assertEquals(4_999, edit.endingAt(5_000).coverMs)
        assertEquals(19_999, edit.coveredAt(25_000).coverMs)
    }

    @Test
    fun aCoverNearTheEndIsTakenFromInsideTheExportedClip() {
        val edit = long.movedTo(30_000)
        assertEquals(8_000, edit.coveredAt(38_000).coverIn(19_950))
        assertEquals(19_850, edit.coveredAt(49_999).coverIn(19_950))
        assertEquals(0, ClipEdit(durationMs = 80, rules = testLimits).coveredAt(79).coverIn(80))
    }

    @Test
    fun onlyTheCutAndTheSoundNeedAnotherExport() {
        assertTrue(long.cutsLike(long.coveredAt(4_000)))
        assertFalse(long.cutsLike(long.copy(sound = false)))
        assertFalse(long.cutsLike(long.endingAt(9_000)))
        // Room for the last frame and the last of the sound.
        assertEquals(19_900, long.cutEndMs)
        assertEquals(9_000, long.endingAt(9_000).cutEndMs)
    }

    @Test
    fun lengthsRoundUpAndAnythingOverTheLimitsIsRefused() {
        assertEquals(3_451, testLimits.postedClipMs(bytes = 1, durationUs = 3_450_001))
        assertEquals(3_450, testLimits.postedClipMs(bytes = 1, durationUs = 3_450_000))
        assertEquals(20_000, testLimits.postedClipMs(bytes = 15_728_598, durationUs = 20_000_000))

        val large =
            assertThrows(ClipException::class.java) {
                testLimits.postedClipMs(15_728_599, 5_000_000)
            }
        assertEquals(R.string.clip_too_large, large.line)
        for (length in listOf(0L, 20_000_001L)) {
            val failure =
                assertThrows(ClipException::class.java) { testLimits.postedClipMs(1, length) }
            assertEquals(R.string.clip_failed, failure.line)
        }
    }

    @Test
    fun timesReadAsMinutesAndSeconds() {
        assertEquals(listOf("0:01", "0:12", "1:05"), listOf(200L, 12_400L, 64_600L).map(::clipTime))
    }
}
