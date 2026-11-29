package vn.lima.app.places

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDate

class AutoPlacesRulesTest {
    private val min = 60_000.0

    @Test
    fun stillAfterEightMinutesWithinRadius() {
        val pts = (0..5).map { doubleArrayOf(it * 2 * min, 10.7769 + (it % 2) * 0.0002, 106.7009, 30.0) }
        val c = StillRule.stillCentroid(pts)
        assertNotNull(c)
        assertEquals(10.7770, c!![0], 0.0005)
    }

    @Test
    fun notStillWhileMovingOrTooShort() {
        val moving = (0..5).map { doubleArrayOf(it * 2 * min, 10.77 + it * 0.003, 106.70, 30.0) }
        assertNull(StillRule.stillCentroid(moving))
        val short = (0..2).map { doubleArrayOf(it * 2 * min, 10.77, 106.70, 30.0) }
        assertNull(StillRule.stillCentroid(short))
    }

    @Test
    fun inaccurateFixesIgnored() {
        val pts = (0..5).map { doubleArrayOf(it * 2 * min, 10.77, 106.70, 30.0) } + listOf(doubleArrayOf(11 * min, 10.80, 106.70, 900.0))
        assertNotNull(StillRule.stillCentroid(pts))
    }

    @Test
    fun coarseIndoorFixesStillCountAsStill() {
        val pts = (0..5).map { doubleArrayOf(it * 2 * min, 10.77 + (it % 2) * 0.0015, 106.70, 600.0) }
        assertNotNull(StillRule.stillCentroid(pts))
        val far = (0..5).map { doubleArrayOf(it * 2 * min, 10.77 + it * 0.004, 106.70, 600.0) }
        assertNull(StillRule.stillCentroid(far))
    }

    @Test
    fun distanceIsMetres() {
        val d = StillRule.distanceM(10.0, 106.0, 10.001, 106.0)
        assertTrue(d in 110.0..112.5)
    }

    @Test
    fun rawSamplesPrunedAfterSevenDays() {
        val today = LocalDate.of(2026, 11, 29)
        assertFalse(LocStore.expired(today, today))
        assertFalse(LocStore.expired(today.minusDays(6), today))
        assertTrue(LocStore.expired(today.minusDays(7), today))
        assertTrue(LocStore.expired(today.minusDays(30), today))
    }
}
