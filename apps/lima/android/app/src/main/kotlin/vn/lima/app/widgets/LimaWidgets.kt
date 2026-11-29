package vn.lima.app.widgets

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.util.SizeF
import android.view.View
import android.widget.RemoteViews
import org.json.JSONArray
import org.json.JSONObject
import vn.lima.app.MainActivity
import vn.lima.app.R
import vn.lima.app.integrations.SecureBox
import java.util.UUID

/**
 * Home-screen widgets (D-033, canvas board 15). Data is pushed by the app ("lima/widgets" update) and kept encrypted in
 * SecureBox, so every widget renders offline from the last data. When the owner's privacy toggle is on, the app pushes
 * masked text only. Taps either open LiMa or queue an action (WidgetActionReceiver, not exported) that the app or the
 * background sync posts later with its own id (idempotent).
 */
object WidgetStore {
    const val PAYLOAD = "widget_payload"
    const val ACTIONS = "widget_actions"
    const val ROUTE = "vn.lima.app.ROUTE"

    fun payload(ctx: Context): JSONObject = SecureBox.obj(ctx, PAYLOAD)
    fun save(ctx: Context, o: JSONObject) = SecureBox.put(ctx, PAYLOAD, o)

    fun refreshAll(ctx: Context) {
        val m = AppWidgetManager.getInstance(ctx)
        for (cls in listOf(NextWidget::class.java, TodayWidget::class.java, HabitsWidget::class.java, QuickLogWidget::class.java, MoodWidget::class.java, CheckinWidget::class.java)) {
            val ids = m.getAppWidgetIds(ComponentName(ctx, cls))
            if (ids.isEmpty()) continue
            ctx.sendBroadcast(Intent(ctx, cls).setAction(AppWidgetManager.ACTION_APPWIDGET_UPDATE).putExtra(AppWidgetManager.EXTRA_APPWIDGET_IDS, ids))
        }
    }

    fun openApp(ctx: Context, route: String, code: Int): PendingIntent = PendingIntent.getActivity(
        ctx, code,
        Intent(ctx, MainActivity::class.java).putExtra(ROUTE, route).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
    )

    fun action(ctx: Context, type: String, ref: String, value: Int, code: Int): PendingIntent = PendingIntent.getBroadcast(
        ctx, code,
        Intent(ctx, WidgetActionReceiver::class.java).setAction("vn.lima.app.WIDGET_$type").putExtra("type", type).putExtra("ref", ref).putExtra("value", value),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
    )

    fun quickLog(ctx: Context, mic: Boolean, code: Int): PendingIntent = PendingIntent.getActivity(
        ctx, code,
        Intent(ctx, QuickLogActivity::class.java).putExtra("mic", mic).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
    )
}

/**
 * Base for LiMa's widgets. Optional size buckets like MoMa: Android 12+ gets every bucket at once (the launcher switches
 * while resizing); older versions get the bucket matching the current size.
 */
abstract class LimaWidget : AppWidgetProvider() {
    abstract fun render(ctx: Context, p: JSONObject, layout: Int): RemoteViews

    /** Smallest size (dp) each layout needs, smallest first. */
    abstract val buckets: List<Pair<SizeF, Int>>

    override fun onUpdate(ctx: Context, m: AppWidgetManager, ids: IntArray) {
        val p = WidgetStore.payload(ctx)
        for (id in ids) push(ctx, m, id, p)
    }

    override fun onAppWidgetOptionsChanged(ctx: Context, m: AppWidgetManager, id: Int, newOptions: Bundle) =
        push(ctx, m, id, WidgetStore.payload(ctx))

    private fun push(ctx: Context, m: AppWidgetManager, id: Int, p: JSONObject) {
        val views = try {
            if (Build.VERSION.SDK_INT >= 31 && buckets.size > 1) {
                RemoteViews(buckets.associate { (size, layout) -> size to render(ctx, p, layout) })
            } else {
                val o = m.getAppWidgetOptions(id)
                val w = o.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, 0).toFloat()
                val h = o.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT, 0).toFloat()
                val fit = buckets.filter { it.first.width <= w + 0.5f && it.first.height <= h + 0.5f }
                    .maxByOrNull { it.first.width * it.first.height } ?: buckets.last()
                render(ctx, p, fit.second)
            }
        } catch (_: Exception) {
            render(ctx, p, buckets.last().second)
        }
        m.updateAppWidget(id, views)
    }
}

/** "Tiếp theo": the next block (title, time range) with Xong / Dời 15 phút. */
class NextWidget : LimaWidget() {
    override val buckets = listOf(SizeF(180f, 110f) to R.layout.widget_next)

    override fun render(ctx: Context, p: JSONObject, layout: Int): RemoteViews {
        val v = RemoteViews(ctx.packageName, layout)
        val n = p.optJSONObject("next")
        v.setOnClickPendingIntent(R.id.w_root, WidgetStore.openApp(ctx, "/", 8101))
        if (n == null) {
            v.setTextViewText(R.id.w_title, if (p.length() == 0) "Mở LiMa để tải lịch" else "Hôm nay đã xong")
            v.setTextViewText(R.id.w_time, "Không còn việc nào")
            v.setViewVisibility(R.id.w_actions, View.GONE)
            return v
        }
        v.setTextViewText(R.id.w_title, n.optString("title"))
        val done = n.optString("status") == "DONE"
        v.setTextViewText(R.id.w_time, if (done) "Đã xong" else n.optString("range"))
        v.setViewVisibility(R.id.w_actions, if (done) View.GONE else View.VISIBLE)
        val id = n.optString("id")
        v.setOnClickPendingIntent(R.id.w_done, WidgetStore.action(ctx, "event_done", id, 0, 8102))
        v.setOnClickPendingIntent(R.id.w_snooze, WidgetStore.action(ctx, "event_snooze", id, 15, 8103))
        return v
    }
}

/** "Hôm nay": progress ring + the next 3 blocks (time and title in their own columns). */
class TodayWidget : LimaWidget() {
    override val buckets = listOf(SizeF(250f, 110f) to R.layout.widget_today)

    override fun render(ctx: Context, p: JSONObject, layout: Int): RemoteViews {
        val v = RemoteViews(ctx.packageName, layout)
        val t = p.optJSONObject("today") ?: JSONObject()
        val done = t.optInt("done")
        val total = t.optInt("total")
        val pct = if (total > 0) done * 100 / total else 0
        v.setProgressBar(R.id.w_ring, 100, pct, false)
        v.setTextViewText(R.id.w_pct, "$pct%")
        v.setTextViewText(R.id.w_count, if (p.length() == 0) "Mở LiMa để tải lịch" else "$done/$total việc đã xong")
        val rows = listOf(Triple(R.id.w_r0, R.id.w_t0, R.id.w_b0), Triple(R.id.w_r1, R.id.w_t1, R.id.w_b1), Triple(R.id.w_r2, R.id.w_t2, R.id.w_b2))
        val blocks = t.optJSONArray("blocks") ?: JSONArray()
        for ((i, r) in rows.withIndex()) {
            val b = blocks.optJSONObject(i)
            v.setViewVisibility(r.first, if (b == null) View.GONE else View.VISIBLE)
            if (b != null) {
                v.setTextViewText(r.second, b.optString("time"))
                v.setTextViewText(r.third, b.optString("title"))
            }
        }
        v.setViewVisibility(R.id.w_empty, if (blocks.length() == 0 && p.length() > 0) View.VISIBLE else View.GONE)
        v.setOnClickPendingIntent(R.id.w_root, WidgetStore.openApp(ctx, "/", 8111))
        return v
    }
}

/** "Thói quen": up to 4 habits; tap the circle to check (a habit at its target shows a tick and opens the list). */
class HabitsWidget : LimaWidget() {
    override val buckets = listOf(SizeF(180f, 180f) to R.layout.widget_habits)

    override fun render(ctx: Context, p: JSONObject, layout: Int): RemoteViews {
        val v = RemoteViews(ctx.packageName, layout)
        val hs = p.optJSONArray("habits") ?: JSONArray()
        val rows = listOf(R.id.w_h0, R.id.w_h1, R.id.w_h2, R.id.w_h3)
        val names = listOf(R.id.w_h0_name, R.id.w_h1_name, R.id.w_h2_name, R.id.w_h3_name)
        val counts = listOf(R.id.w_h0_count, R.id.w_h1_count, R.id.w_h2_count, R.id.w_h3_count)
        val buttons = listOf(R.id.w_h0_add, R.id.w_h1_add, R.id.w_h2_add, R.id.w_h3_add)
        var doneCount = 0
        for (i in rows.indices) {
            val h = hs.optJSONObject(i)
            v.setViewVisibility(rows[i], if (h == null) View.INVISIBLE else View.VISIBLE)
            if (h == null) continue
            val today = h.optInt("today")
            val target = h.optInt("target").coerceAtLeast(1)
            val done = today >= target
            if (done) doneCount++
            v.setTextViewText(names[i], h.optString("name"))
            v.setTextViewText(counts[i], "$today/$target")
            v.setImageViewResource(buttons[i], if (done) R.drawable.lima_w_ic_check else R.drawable.lima_w_ic_add)
            v.setInt(buttons[i], "setBackgroundResource", if (done) R.drawable.lima_w_circle_done else R.drawable.lima_w_circle_sunrise)
            v.setOnClickPendingIntent(
                buttons[i],
                if (done) WidgetStore.openApp(ctx, "/habits", 8124 + i) else WidgetStore.action(ctx, "habit_check", h.optString("id"), 1, 8120 + i),
            )
        }
        val shown = minOf(hs.length(), 4)
        v.setTextViewText(R.id.w_summary, if (shown == 0) "" else "$doneCount/$shown xong")
        v.setViewVisibility(R.id.w_empty, if (shown == 0) View.VISIBLE else View.GONE)
        v.setOnClickPendingIntent(R.id.w_root, WidgetStore.openApp(ctx, "/habits", 8119))
        return v
    }
}

/** "Ghi nhanh": opens the translucent overlay (typing or voice); works offline (outbox). */
class QuickLogWidget : LimaWidget() {
    override val buckets = listOf(SizeF(180f, 40f) to R.layout.widget_quicklog)

    override fun render(ctx: Context, p: JSONObject, layout: Int): RemoteViews {
        val v = RemoteViews(ctx.packageName, layout)
        v.setOnClickPendingIntent(R.id.w_root, WidgetStore.quickLog(ctx, false, 8131))
        v.setOnClickPendingIntent(R.id.w_field, WidgetStore.quickLog(ctx, false, 8131))
        v.setOnClickPendingIntent(R.id.w_mic, WidgetStore.quickLog(ctx, true, 8132))
        return v
    }
}

/** "Tâm trạng": 5 faces, one tap = one mood value (no text). The 4x2 bucket adds the question. */
class MoodWidget : LimaWidget() {
    override val buckets = listOf(SizeF(180f, 40f) to R.layout.widget_mood_small, SizeF(180f, 110f) to R.layout.widget_mood)

    override fun render(ctx: Context, p: JSONObject, layout: Int): RemoteViews {
        val v = RemoteViews(ctx.packageName, layout)
        val today = p.optInt("mood_today", 0)
        if (layout == R.layout.widget_mood) v.setTextViewText(R.id.w_title, if (today in 1..5) "Hôm nay: ${MOODS[today - 1]}" else "Bạn thấy thế nào?")
        val ids = listOf(R.id.w_m1, R.id.w_m2, R.id.w_m3, R.id.w_m4, R.id.w_m5)
        for ((i, id) in ids.withIndex()) {
            v.setOnClickPendingIntent(id, WidgetStore.action(ctx, "mood", "", i + 1, 8141 + i))
            v.setInt(id, "setBackgroundResource", if (today == i + 1) R.drawable.lima_w_mood_sel else 0)
        }
        return v
    }

    companion object {
        val MOODS = listOf("Tệ", "Buồn", "Ổn", "Vui", "Tuyệt")
    }
}

/** "Check-in" tile: one tap opens LiMa on the check-in screen (the app lock applies there). */
class CheckinWidget : LimaWidget() {
    override val buckets = listOf(SizeF(40f, 40f) to R.layout.widget_checkin_small, SizeF(110f, 40f) to R.layout.widget_checkin)

    override fun render(ctx: Context, p: JSONObject, layout: Int): RemoteViews {
        val v = RemoteViews(ctx.packageName, layout)
        v.setOnClickPendingIntent(R.id.w_root, WidgetStore.openApp(ctx, "/checkin", 8150))
        return v
    }
}

/**
 * Queues a widget action (encrypted, bounded) with its own id, updates the widget optimistically and asks the
 * background sync to post it. Not exported: only LiMa's own immutable PendingIntents reach it.
 */
class WidgetActionReceiver : BroadcastReceiver() {
    override fun onReceive(ctx: Context, intent: Intent) {
        val type = intent.getStringExtra("type") ?: return
        when (type) {
            "bo_poke" -> return poke(ctx)
            "bo_dismiss" -> {
                BoStore.mutate(ctx) { it.put("chips", JSONArray()) }
                BoStore.refreshAll(ctx)
                return
            }
        }
        if (type !in setOf("event_done", "event_snooze", "habit_check", "mood", "bo_reply")) return
        val ref = intent.getStringExtra("ref") ?: ""
        val value = intent.getIntExtra("value", 0)
        val p = WidgetStore.payload(ctx)
        val item = JSONObject().put("id", UUID.randomUUID().toString()).put("type", type).put("ref", ref).put("value", value)
            .put("at", System.currentTimeMillis())
        when (type) {
            "event_done" -> p.optJSONObject("next")?.takeIf { it.optString("id") == ref }?.put("status", "DONE")
            "event_snooze" -> p.optJSONObject("next")?.takeIf { it.optString("id") == ref }?.let {
                item.put("start", it.optString("start")).put("end", it.optString("end"))
                it.put("range", "Đã dời $value phút")
            }
            "habit_check" -> {
                val hs = p.optJSONArray("habits") ?: JSONArray()
                for (i in 0 until hs.length()) hs.optJSONObject(i)?.takeIf { it.optString("id") == ref }?.let { it.put("today", it.optInt("today") + 1) }
            }
            "mood" -> if (value in 1..5) p.put("mood_today", value) else return
            "bo_reply" -> {
                // A Bơ quick reply the server performs (mood_log, meal_skip, habit_check, routine_record). The app posts
                // it with POST /v1/companion/reply; replies that need confirmation never get here (they open the app).
                val raw = intent.getStringExtra("action") ?: return
                val action = runCatching { JSONObject(raw) }.getOrNull() ?: return
                if (raw.length > 1_000 || action.optString("type") !in BO_POST_TYPES) return
                item.put("action", raw) // a string: queued items cross the channel as flat maps
                BoStore.mutate(ctx) {
                    it.put("lines", JSONArray().put("Bơ nhận rồi nha!").put("Mình gửi ngay khi có mạng."))
                        .put("state", "proud").put("chips", JSONArray()).put("fetched", System.currentTimeMillis())
                }
                SecureBox.append(ctx, WidgetStore.ACTIONS, item, 200)
                BoAnim.play(ctx, "celebrate", keep(this))
                BgSync.enqueue(ctx)
                return
            }
        }
        SecureBox.append(ctx, WidgetStore.ACTIONS, item, 200)
        WidgetStore.save(ctx, p)
        WidgetStore.refreshAll(ctx)
        BgSync.enqueue(ctx)
    }

    /** Tap on Bơ: a short wave, "Bơ đây!" and the next tip; nothing is sent. */
    private fun poke(ctx: Context) {
        BoStore.mutate(ctx) { it.put("tip_i", it.optInt("tip_i", -1) + 1).put("poked_at", System.currentTimeMillis()) }
        BoAnim.play(ctx, "wave", keep(this))
    }

    companion object {
        val BO_POST_TYPES = setOf("mood_log", "meal_skip", "habit_check", "routine_record")

        /** Keeps the receiver's process alive for the ~2 s loop, then lets it go. */
        fun keep(r: BroadcastReceiver): () -> Unit {
            val pending = r.goAsync()
            return { runCatching { pending.finish() } }
        }
    }
}
