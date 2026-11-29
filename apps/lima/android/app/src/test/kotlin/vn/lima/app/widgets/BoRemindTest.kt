package vn.lima.app.widgets

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class BoRemindTest {
    private val now = 10_000_000L
    private fun due(id: String, inMin: Long) = BoDue(id, id, "07:30", now + inMin * 60_000)

    @Test fun picksTheEarliestBlockInsideItsWindow() {
        val items = listOf(due("late", -31), due("far", 11), due("soon", 8), due("started", -5))
        assertEquals("started", BoRemind.pick(items, now) { 0L }?.id)
    }

    @Test fun silencedBlocksStayQuietUntilTheirTime() {
        val items = listOf(due("a", 0))
        assertNull(BoRemind.pick(items, now) { now + 1 })
        assertEquals("a", BoRemind.pick(items, now) { now }?.id)
    }
}
