package vn.lima.app.widgets

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** Same rules as apps/lima/test/bo_widget_test.dart (Dart boFallback / boView). */
class BoModelTest {
    private val now = 1_800_000_000_000L

    private fun copy(fetched: Long, hidden: Boolean = false) = JSONObject()
        .put("fetched", fetched).put("hidden", hidden).put("state", "curious").put("domain", "money")
        .put("lines", JSONArray().put("Sáng nay bạn ăn gì?").put("Chạm một cái là mình ghi liền."))
        .put("chips", JSONArray().put(JSONObject().put("label", "Bánh mì 20.000 ₫").put("kind", "post").put("domain", "money")
            .put("action", JSONObject().put("type", "routine_record"))))
        .put("route", "moma:ai")

    @Test fun quietHours() {
        assertTrue(BoModel.quiet(23))
        assertTrue(BoModel.quiet(6))
        assertTrue(!BoModel.quiet(7))
        assertTrue(!BoModel.quiet(22))
        val v = BoModel.view(copy(now), now, 23)
        assertEquals("sleepy", v.state)
        assertTrue(v.chips.isEmpty())
    }

    @Test fun freshCopyShownWithEmeraldAccent() {
        val v = BoModel.view(copy(now - 10 * 60 * 1000), now, 9)
        assertEquals(listOf("Sáng nay bạn ăn gì?", "Chạm một cái là mình ghi liền."), v.lines)
        assertEquals("emerald", v.accent)
        assertEquals(1, v.chips.size)
    }

    @Test fun staleCopyFallsBackToTimeOfDay() {
        val v = BoModel.view(copy(now - 91 * 60 * 1000), now, 8)
        assertEquals("Chào buổi sáng!", v.lines.first())
        assertEquals("wave", v.state)
        assertEquals("Hôm nay của bạn thế nào?", BoModel.fallback(20).lines.first())
    }

    @Test fun hiddenShowsNoDetails() {
        val v = BoModel.view(copy(now, hidden = true), now, 10)
        assertEquals(listOf("Chạm để nhắn cho Bơ"), v.lines)
        assertTrue(v.chips.isEmpty())
    }

    @Test fun pokeShowsTipThenReturns() {
        val c = copy(now).put("poked_at", now - 1000).put("tip_i", 0)
        assertEquals("Bơ đây!", BoModel.view(c, now, 10).lines.first())
        assertEquals("Sáng nay bạn ăn gì?", BoModel.view(c, now + 3 * 60 * 1000, 10).lines.first())
        val hidden = copy(now, hidden = true).put("poked_at", now).put("tip_i", 1)
        assertEquals(listOf("Bơ đây!", BoModel.TIPS[1]), BoModel.view(hidden, now, 10).lines)
    }

    private fun chip(label: String) = BoChip(label, "app", "/bo", "", "life")

    @Test fun chipsTwoPerRowOrStacked() {
        // Short labels: [0 1] [2]; the lone third chip takes its whole row.
        val short = BoModel.chipSlots(listOf(chip("Bánh mì 20.000 ₫"), chip("Xôi 15.000 ₫"), chip("Không ghi bữa này")))
        assertEquals(listOf(0, 1, 2), short.map { it.first })
        // A label over 18 characters: one per row, at most 2, full labels.
        val long = BoModel.chipSlots(listOf(chip("Một nhãn rất dài không có số tiền"), chip("Để sau"), chip("Thừa")))
        assertEquals(listOf(0, 2), long.map { it.first })
        assertEquals("Một nhãn rất dài không có số tiền", long.first().second.label)
    }
}
