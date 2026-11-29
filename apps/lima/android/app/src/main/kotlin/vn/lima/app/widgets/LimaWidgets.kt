package vn.lima.app.widgets

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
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
        for (cls in listOf(NextWidget::class.java, TodayWidget::class.java, HabitsWidget::class.java, QuickLogWidget::class.java, MoodWidget::class.java)) {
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

abstract class LimaWidget : AppWidgetProvider() {
    abstract fun render(ctx: Context, p: JSONObject): RemoteViews
    override fun onUpdate(ctx: Context, m: AppWidgetManager, ids: IntArray) {
        val p = WidgetStore.payload(ctx)
        for (id in ids) m.updateAppWidget(id, render(ctx, p))
    }
}

/** "Tiếp theo": the next block with Xong / Dời 15 phút. */
class NextWidget : LimaWidget() {
    override fun render(ctx: Context, p: JSONObject): RemoteViews {
        val v = RemoteViews(ctx.packageName, R.layout.widget_next)
        val n = p.optJSONObject("next")
        v.setOnClickPendingIntent(R.id.w_root, WidgetStore.openApp(ctx, "/", 8101))
        if (n == null) {
            v.setTextViewText(R.id.w_time, "Không còn việc nào")
            v.setTextViewText(R.id.w_title, if (p.length() == 0) "Mở LiMa để tải lịch" else "Hôm nay đã xong")
            v.setViewVisibility(R.id.w_actions, View.GONE)
            return v
        }
        v.setTextViewText(R.id.w_time, n.optString("range"))
        v.setTextViewText(R.id.w_title, n.optString("title"))
        val done = n.optString("status") == "DONE"
        v.setViewVisibility(R.id.w_actions, if (done) View.GONE else View.VISIBLE)
        if (done) v.setTextViewText(R.id.w_time, "Đã xong")
        val id = n.optString("id")
        v.setOnClickPendingIntent(R.id.w_done, WidgetStore.action(ctx, "event_done", id, 0, 8102))
        v.setOnClickPendingIntent(R.id.w_snooze, WidgetStore.action(ctx, "event_snooze", id, 15, 8103))
        return v
    }
}

/** "Hôm nay": progress ring + the next 3 blocks. */
class TodayWidget : LimaWidget() {
    override fun render(ctx: Context, p: JSONObject): RemoteViews {
        val v = RemoteViews(ctx.packageName, R.layout.widget_today)
        val t = p.optJSONObject("today") ?: JSONObject()
        val done = t.optInt("done")
        val total = t.optInt("total")
        val pct = if (total > 0) done * 100 / total else 0
        v.setProgressBar(R.id.w_ring, 100, pct, false)
        v.setTextViewText(R.id.w_pct, "$pct%")
        v.setTextViewText(R.id.w_count, "$done/$total khối đã xong")
        val rows = listOf(R.id.w_b0, R.id.w_b1, R.id.w_b2)
        val blocks = t.optJSONArray("blocks") ?: JSONArray()
        for ((i, r) in rows.withIndex()) {
            val b = blocks.optJSONObject(i)
            v.setViewVisibility(r, if (b == null) View.GONE else View.VISIBLE)
            if (b != null) v.setTextViewText(r, "${b.optString("time")} ${b.optString("title")}")
        }
        v.setOnClickPendingIntent(R.id.w_root, WidgetStore.openApp(ctx, "/", 8111))
        return v
    }
}

/** "Thói quen": up to 4 habits, tap + to tick one. */
class HabitsWidget : LimaWidget() {
    override fun render(ctx: Context, p: JSONObject): RemoteViews {
        val v = RemoteViews(ctx.packageName, R.layout.widget_habits)
        val hs = p.optJSONArray("habits") ?: JSONArray()
        val rows = listOf(Triple(R.id.w_h0, R.id.w_h0_name, R.id.w_h0_add), Triple(R.id.w_h1, R.id.w_h1_name, R.id.w_h1_add),
            Triple(R.id.w_h2, R.id.w_h2_name, R.id.w_h2_add), Triple(R.id.w_h3, R.id.w_h3_name, R.id.w_h3_add))
        val counts = listOf(R.id.w_h0_count, R.id.w_h1_count, R.id.w_h2_count, R.id.w_h3_count)
        for ((i, r) in rows.withIndex()) {
            val h = hs.optJSONObject(i)
            v.setViewVisibility(r.first, if (h == null) View.GONE else View.VISIBLE)
            if (h == null) continue
            v.setTextViewText(r.second, h.optString("name"))
            v.setTextViewText(counts[i], "${h.optInt("today")}/${h.optInt("target")}")
            v.setOnClickPendingIntent(r.third, WidgetStore.action(ctx, "habit_check", h.optString("id"), 1, 8120 + i))
        }
        v.setViewVisibility(R.id.w_empty, if (hs.length() == 0) View.VISIBLE else View.GONE)
        v.setOnClickPendingIntent(R.id.w_root, WidgetStore.openApp(ctx, "/habits", 8119))
        return v
    }
}

/** Quick-log bar: opens the translucent overlay (typing or voice); works offline (outbox). */
class QuickLogWidget : LimaWidget() {
    override fun render(ctx: Context, p: JSONObject): RemoteViews {
        val v = RemoteViews(ctx.packageName, R.layout.widget_quicklog)
        v.setOnClickPendingIntent(R.id.w_root, WidgetStore.quickLog(ctx, false, 8131))
        v.setOnClickPendingIntent(R.id.w_mic, WidgetStore.quickLog(ctx, true, 8132))
        return v
    }
}

/** Mood check-in: one tap = one mood value (no text). */
class MoodWidget : LimaWidget() {
    override fun render(ctx: Context, p: JSONObject): RemoteViews {
        val v = RemoteViews(ctx.packageName, R.layout.widget_mood)
        val today = p.optInt("mood_today", 0)
        v.setTextViewText(R.id.w_title, if (today in 1..5) "Đã ghi: ${MOODS[today - 1]}" else "Bạn thấy thế nào?")
        val ids = listOf(R.id.w_m1, R.id.w_m2, R.id.w_m3, R.id.w_m4, R.id.w_m5)
        for ((i, id) in ids.withIndex()) v.setOnClickPendingIntent(id, WidgetStore.action(ctx, "mood", "", i + 1, 8141 + i))
        return v
    }

    companion object {
        val MOODS = listOf("Tệ", "Buồn", "Ổn", "Vui", "Tuyệt")
    }
}

/**
 * Queues a widget action (encrypted, bounded) with its own id, updates the widget optimistically and asks the
 * background sync to post it. Not exported: only LiMa's own immutable PendingIntents reach it.
 */
class WidgetActionReceiver : BroadcastReceiver() {
    override fun onReceive(ctx: Context, intent: Intent) {
        val type = intent.getStringExtra("type") ?: return
        if (type !in setOf("event_done", "event_snooze", "habit_check", "mood")) return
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
        }
        SecureBox.append(ctx, WidgetStore.ACTIONS, item, 200)
        WidgetStore.save(ctx, p)
        WidgetStore.refreshAll(ctx)
        BgSync.enqueue(ctx)
    }
}
