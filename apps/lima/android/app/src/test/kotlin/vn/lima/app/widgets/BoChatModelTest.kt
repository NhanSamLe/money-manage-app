package vn.lima.app.widgets

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** The native half of the small chat; the Dart half is apps/lima/test/bo_chat_test.dart. */
class BoChatModelTest {
    private fun view(hidden: Boolean = false, chips: List<BoChip> = emptyList()) =
        BoView("talking", "life", listOf("Chào bạn!"), chips, false, hidden, "/bo")

    @Test fun parsesAnAnswerAndDropsWhatItDoesNotKnow() {
        val a = BoChatModel.parse(
            JSONObject().put("kind", "crisis").put("state", "supportive").put("domain", "life")
                .put(
                    "blocks",
                    JSONArray()
                        .put(JSONObject().put("type", "text").put("text", "Mình ở đây với bạn").put("strong", true))
                        .put(JSONObject().put("type", "call").put("label", "Gọi cấp cứu 115").put("phone", "115"))
                        .put(JSONObject().put("type", "call").put("label", "Xấu").put("phone", "*#06#"))
                        .put(JSONObject().put("type", "text").put("text", "")),
                )
                .put(
                    "chips",
                    JSONArray()
                        .put(JSONObject().put("label", "Có").put("kind", "act").put("action", "{}").put("confirmed", true))
                        .put(JSONObject().put("label", "Lạ").put("kind", "delete")),
                ),
        )
        assertEquals("crisis", a.kind)
        assertEquals(listOf("Mình ở đây với bạn", "Gọi cấp cứu 115"), a.blocks.map { it.text })
        assertEquals("115", a.blocks[1].phone)
        assertEquals(listOf("Có"), a.chips.map { it.label })
        assertTrue(a.chips[0].confirmed)
        assertEquals("idle", BoChatModel.parse(JSONObject().put("state", "x")).state)
    }

    @Test fun fixedChipsThenTheWidgetOnes() {
        val server = listOf(
            BoChip("Bánh mì", "post", "", "{\"type\":\"routine_record\"}", "money"),
            BoChip("Xem hôm nay", "app", "/", "", "life"),
            BoChip("Nhắn cho Bơ", "app", "/bo", "", "life"),
            BoChip("Để sau", "dismiss", "", "", "life"),
        )
        val chips = BoChatModel.startChips(view(chips = server), vent = false, momaInstalled = true)
        assertEquals(listOf("Hôm nay có gì?", "Ghi chi tiêu", "Tâm sự", "Bánh mì", "Xem hôm nay"), chips.map { it.label })
        assertEquals("moma:quick-entry", chips[1].route)
        assertEquals("act", chips[3].kind)
        assertTrue(!chips[3].confirmed)
    }

    @Test fun expenseFallsBackToLimaQuickLog() {
        assertEquals("quicklog", BoChatModel.startChips(view(), false, momaInstalled = false)[1].route)
    }

    @Test fun hiddenOnlyChatsAndVentingOnlyAWayOut() {
        assertEquals(listOf("open", "vent"), BoChatModel.startChips(view(hidden = true), false, true).map { it.kind })
        assertEquals(listOf("exit_vent"), BoChatModel.startChips(view(), true, true).map { it.kind })
    }
}
