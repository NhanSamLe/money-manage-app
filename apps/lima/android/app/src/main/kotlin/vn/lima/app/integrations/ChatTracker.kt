package vn.lima.app.integrations

import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import org.json.JSONArray
import org.json.JSONObject
import vn.lima.app.MainActivity
import java.util.Calendar

/**
 * Native mirror of lib/integrations/reply_tracker.dart (same rules; the Dart tests are the specification):
 * 1:1 chats only, groups and owner-listed work groups excluded, answered when the owner's own message appears or the
 * notification is opened/cancelled by the app, reminder after the delay, quiet hours 23:00-06:59, one batched notice.
 * Stored (encrypted): sender, conversation key, time of the first unanswered message, hash of the last text. No text.
 */
object ChatTracker {
    data class Incoming(
        val pkg: String, val key: String, val at: Long, val title: String, val text: String,
        val conversationTitle: String?, val isGroup: Boolean, val canReply: Boolean, val fromSelf: Boolean,
    )

    private const val STORE = "chats"
    private const val CHANNEL = "lima_reply_reminder"
    private const val REASON_CLICK = 1
    private const val REASON_APP_CANCEL = 8

    /** FNV-1a 64 over UTF-16 code units; identical to shortHash() in notices.dart. */
    fun shortHash(s: String): String {
        var h = 0xcbf29ce484222325UL
        for (c in s) {
            h = h xor c.code.toULong()
            h *= 0x100000001b3UL
        }
        return h.toString(16).padStart(16, '0')
    }

    private fun norm(s: String) = s.lowercase().replace(Regex("\\s+"), " ").trim()

    fun conversationKey(pkg: String, convOrTitle: String) = shortHash("$pkg|${norm(convOrTitle)}")

    fun excluded(e: Incoming, workGroups: List<String>): Boolean {
        if (e.isGroup) return true
        val title = norm(e.conversationTitle ?: "")
        val sender = norm(e.title)
        if (title.isNotEmpty() && title != sender) return true
        if (e.pkg == LimaNotificationListener.ZALO && Regex("^.+:\\s").containsMatchIn(e.title)) return true
        return workGroups.any { g -> val x = norm(g); x.isNotEmpty() && (title.contains(x) || sender.contains(x)) }
    }

    private fun appName(pkg: String) = if (pkg == LimaNotificationListener.ZALO) "zalo" else "messenger"
    private fun appLabel(app: String) = if (app == "zalo") "Zalo" else "Messenger"

    @Synchronized
    fun onPosted(ctx: Context, cfg: IntConfig, e: Incoming) {
        val key = conversationKey(e.pkg, e.conversationTitle ?: e.title)
        val all = SecureBox.obj(ctx, STORE)
        if (excluded(e, cfg.workGroups) || e.fromSelf) {
            if (all.remove(key) != null) SecureBox.put(ctx, STORE, all)
            return
        }
        val prev = all.optJSONObject(key)
        val o = prev ?: JSONObject().put("app", appName(e.pkg)).put("sender", e.title.trim()).put("conversationKey", key).put("since", e.at)
        o.put("textHash", shortHash(e.text)).put("notificationKey", e.key).put("canReply", e.canReply)
        all.put(key, o)
        SecureBox.put(ctx, STORE, all)
        if (prev == null) schedule(ctx, deferQuiet(e.at + cfg.delayMinutes * 60_000L))
    }

    @Synchronized
    fun onRemoved(ctx: Context, pkg: String, convOrTitle: String, reason: Int) {
        if (reason != REASON_CLICK && reason != REASON_APP_CANCEL) return
        val all = SecureBox.obj(ctx, STORE)
        if (all.remove(conversationKey(pkg, convOrTitle)) != null) SecureBox.put(ctx, STORE, all)
    }

    @Synchronized
    fun dismiss(ctx: Context, key: String) {
        val all = SecureBox.obj(ctx, STORE)
        if (all.remove(key) != null) SecureBox.put(ctx, STORE, all)
    }

    fun pending(ctx: Context): JSONArray {
        val all = SecureBox.obj(ctx, STORE)
        val out = JSONArray()
        all.keys().forEach { k -> all.optJSONObject(k)?.let { out.put(it) } }
        return out
    }

    fun isQuiet(hour: Int) = hour >= 23 || hour < 7

    fun deferQuiet(t: Long): Long {
        val c = Calendar.getInstance().apply { timeInMillis = t }
        val h = c.get(Calendar.HOUR_OF_DAY)
        if (!isQuiet(h)) return t
        if (h >= 23) c.add(Calendar.DAY_OF_MONTH, 1)
        c.set(Calendar.HOUR_OF_DAY, 7)
        c.set(Calendar.MINUTE, 0)
        c.set(Calendar.SECOND, 0)
        c.set(Calendar.MILLISECOND, 0)
        return c.timeInMillis
    }

    /** Inexact alarm (no exact-alarm permission needed); the receiver is not exported. */
    fun schedule(ctx: Context, at: Long) {
        val am = ctx.getSystemService(AlarmManager::class.java) ?: return
        val pi = PendingIntent.getBroadcast(
            ctx, 7301, Intent(ctx, ReplyReminderReceiver::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        am.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, pi)
    }

    /** Posts one batched reminder for overdue chats; each chat is reminded once. */
    @Synchronized
    fun remindDue(ctx: Context) {
        val cfg = IntConfig.load(ctx)
        if (!cfg.replies) return
        val now = System.currentTimeMillis()
        if (isQuiet(Calendar.getInstance().get(Calendar.HOUR_OF_DAY))) {
            schedule(ctx, deferQuiet(now))
            return
        }
        val all = SecureBox.obj(ctx, STORE)
        val due = mutableListOf<JSONObject>()
        var next = Long.MAX_VALUE
        all.keys().forEach { k ->
            val o = all.optJSONObject(k) ?: return@forEach
            if (o.optBoolean("reminded")) return@forEach
            val at = o.optLong("since") + cfg.delayMinutes * 60_000L
            if (at <= now) due.add(o) else next = minOf(next, at)
        }
        if (next != Long.MAX_VALUE) schedule(ctx, deferQuiet(next))
        if (due.isEmpty()) return
        due.sortBy { it.optLong("since") }
        val lines = due.take(5).map {
            val c = Calendar.getInstance().apply { timeInMillis = it.optLong("since") }
            "Bạn chưa trả lời ${it.optString("sender")} (${appLabel(it.optString("app"))}) từ %02d:%02d"
                .format(c.get(Calendar.HOUR_OF_DAY), c.get(Calendar.MINUTE))
        }.toMutableList()
        if (due.size > 5) lines.add("Và ${due.size - 5} cuộc trò chuyện khác")
        due.forEach { it.put("reminded", true) }
        SecureBox.put(ctx, STORE, all)
        post(ctx, lines)
    }

    private fun post(ctx: Context, lines: List<String>) {
        val nm = ctx.getSystemService(NotificationManager::class.java) ?: return
        if (Build.VERSION.SDK_INT >= 26) {
            nm.createNotificationChannel(NotificationChannel(CHANNEL, "Nhắc trả lời tin nhắn", NotificationManager.IMPORTANCE_DEFAULT))
        }
        if (!nm.areNotificationsEnabled()) return
        val open = PendingIntent.getActivity(
            ctx, 7302,
            Intent(ctx, MainActivity::class.java).setAction(IntegrationsPlugin.ACTION_REPLIES)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val b = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(ctx, CHANNEL) else @Suppress("DEPRECATION") Notification.Builder(ctx)
        b.setSmallIcon(vn.lima.app.R.drawable.ic_stat_lima)
            .setContentTitle("Tin nhắn chưa trả lời")
            .setContentText(lines.first())
            .setStyle(Notification.BigTextStyle().bigText(lines.joinToString("\n")))
            .setVisibility(Notification.VISIBILITY_PRIVATE) // names hidden on the lock screen
            .setContentIntent(open)
            .setAutoCancel(true)
        nm.notify(7303, b.build())
    }
}

/** Fires the batched reminder. Not exported: only LiMa's own alarm reaches it. */
class ReplyReminderReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        ChatTracker.remindDue(context)
    }
}
