package vn.lima.app.integrations

import android.app.Notification
import android.os.Bundle
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import org.json.JSONObject

/**
 * Reads notifications of Gmail, Messenger and Zalo ONLY, and only while the matching LiMa toggle is on
 * ("Thư cần chú ý" / "Nhắc trả lời tin nhắn"). Everything else is ignored at the first line.
 * - Gmail: sender + subject/snippet go to an encrypted queue for on-device scoring; OTP / security mails are dropped
 *   here and never stored.
 * - Messenger / Zalo: ChatTracker keeps sender, time and a hash (no message text). Live texts are read from the active
 *   notification only when the owner opens the suggestion card, and kept in memory only.
 * Exported only because the system binds it (BIND_NOTIFICATION_LISTENER_SERVICE protects it).
 */
class LimaNotificationListener : NotificationListenerService() {
    companion object {
        const val GMAIL = "com.google.android.gm"
        const val MESSENGER = "com.facebook.orca"
        const val ZALO = "com.zing.zalo"
        val PACKAGES = setOf(GMAIL, MESSENGER, ZALO)

        @Volatile
        var instance: LimaNotificationListener? = null

        private val SECRET = Regex(
            "(\\botp\\b|mã\\s*(xác\\s*(thực|nhận|minh)|otp|bảo\\s*mật|đăng\\s*nhập)|verification\\s*code|security\\s*code|mật\\s*khẩu|password)",
            RegexOption.IGNORE_CASE
        )

        fun isSecret(text: String) = SECRET.containsMatchIn(text)

        /** MessagingStyle messages as (sender, or null when sent by the owner; text). */
        @Suppress("DEPRECATION")
        fun messages(n: Notification): List<Pair<String?, String>> {
            val arr = n.extras.getParcelableArray(Notification.EXTRA_MESSAGES) ?: return emptyList()
            return arr.mapNotNull { p ->
                val b = p as? Bundle ?: return@mapNotNull null
                val text = b.getCharSequence("text")?.toString() ?: return@mapNotNull null
                val sender = b.getCharSequence("sender")?.toString() ?: (if (b.containsKey("sender_person")) "?" else null)
                sender to text
            }
        }
    }

    override fun onListenerConnected() {
        instance = this
    }

    override fun onListenerDisconnected() {
        if (instance === this) instance = null
    }

    override fun onNotificationPosted(sbn: StatusBarNotification) {
        val pkg = sbn.packageName
        if (pkg !in PACKAGES) return
        val n = sbn.notification ?: return
        if (n.flags and Notification.FLAG_GROUP_SUMMARY != 0) return
        val cfg = IntConfig.load(this)
        val ex = n.extras
        val title = ex.getCharSequence(Notification.EXTRA_TITLE)?.toString().orEmpty().take(120)
        val text = (ex.getCharSequence(Notification.EXTRA_BIG_TEXT) ?: ex.getCharSequence(Notification.EXTRA_TEXT))?.toString().orEmpty()
        if (pkg == GMAIL) {
            if (!cfg.mail) return
            val sub = ex.getCharSequence(Notification.EXTRA_SUB_TEXT)?.toString().orEmpty()
            if (isSecret("$text $sub")) return
            SecureBox.append(
                this, "mail_queue",
                JSONObject().put("key", sbn.key).put("at", sbn.postTime).put("title", title)
                    .put("text", text.take(300)).put("subText", sub.take(80)),
                100
            )
            return
        }
        if (!cfg.replies) return
        val msgs = messages(n)
        val isGroup = ex.getBoolean(Notification.EXTRA_IS_GROUP_CONVERSATION, false)
        val convTitle = ex.getCharSequence(Notification.EXTRA_CONVERSATION_TITLE)?.toString()
        val fromSelf = msgs.isNotEmpty() && msgs.last().first == null
        val hasReply = n.actions?.any { !it.remoteInputs.isNullOrEmpty() } == true
        ChatTracker.onPosted(
            this, cfg,
            ChatTracker.Incoming(pkg, sbn.key, sbn.postTime, title, msgs.lastOrNull()?.second ?: text, convTitle, isGroup, hasReply, fromSelf)
        )
    }

    override fun onNotificationRemoved(sbn: StatusBarNotification, rankingMap: RankingMap, reason: Int) {
        val pkg = sbn.packageName
        if (pkg !in PACKAGES || pkg == GMAIL) return
        if (!IntConfig.load(this).replies) return
        val ex = sbn.notification?.extras ?: return
        val title = ex.getCharSequence(Notification.EXTRA_TITLE)?.toString().orEmpty()
        val convTitle = ex.getCharSequence(Notification.EXTRA_CONVERSATION_TITLE)?.toString()
        ChatTracker.onRemoved(this, pkg, convTitle ?: title, reason)
    }

    fun active(key: String): StatusBarNotification? = try {
        activeNotifications?.firstOrNull { it.key == key }
    } catch (_: Exception) {
        null
    }
}
