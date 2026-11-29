package vn.lima.app.widgets

/** One block Bơ may remind about, from the widget payload ("due"). */
data class BoDue(val id: String, val title: String, val time: String, val start: Long)

/** Which block the floating Bơ speaks up about. Pure, so it is unit tested. */
object BoRemind {
    const val LEAD_MS = 10 * 60_000L
    const val LATE_MS = 30 * 60_000L
    const val LATER_MS = 10 * 60_000L

    /** The earliest block inside its window that is not silenced ([quietUntil]: id -> do not show before). */
    fun pick(items: List<BoDue>, now: Long, quietUntil: (String) -> Long): BoDue? =
        items.filter { it.id.isNotEmpty() && now >= it.start - LEAD_MS && now <= it.start + LATE_MS && now >= quietUntil(it.id) }
            .minByOrNull { it.start }
}
