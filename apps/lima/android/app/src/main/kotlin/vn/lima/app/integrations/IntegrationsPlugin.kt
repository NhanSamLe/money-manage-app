package vn.lima.app.integrations

import android.app.Activity
import android.app.Notification
import android.app.RemoteInput
import android.content.ClipData
import android.content.ClipboardManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.provider.Settings
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject

/**
 * "lima/integrations" channel. A chat reply is sent ONLY by the "reply" method, which the Flutter UI calls from an
 * explicit tap on a suggestion; there is no other sending path. No PII is logged.
 */
class IntegrationsPlugin private constructor(private val activity: Activity) : MethodChannel.MethodCallHandler {
    companion object {
        const val ACTION_VOICE = "vn.lima.app.VOICE"
        const val ACTION_REPLIES = "vn.lima.app.REPLIES"

        fun register(activity: Activity, engine: FlutterEngine) {
            MethodChannel(engine.dartExecutor.binaryMessenger, "lima/integrations").setMethodCallHandler(IntegrationsPlugin(activity))
        }

        private fun toList(a: JSONArray): List<Map<String, Any?>> = (0 until a.length()).mapNotNull { i ->
            val o = a.optJSONObject(i) ?: return@mapNotNull null
            o.keys().asSequence().associateWith { k -> o.get(k).let { if (it == JSONObject.NULL) null else it } }
        }
    }

    private val ctx: Context get() = activity.applicationContext

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "notificationAccess" -> result.success(
                    Settings.Secure.getString(ctx.contentResolver, "enabled_notification_listeners")
                        ?.split(":")?.any { ComponentName.unflattenFromString(it)?.packageName == ctx.packageName } == true
                )
                "openNotificationAccess" -> {
                    activity.startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))
                    result.success(null)
                }
                "configure" -> {
                    val c = IntConfig(
                        mail = call.argument<Boolean>("mail") == true,
                        replies = call.argument<Boolean>("replies") == true,
                        voice = call.argument<Boolean>("voice") == true,
                        workGroups = call.argument<List<String>>("workGroups") ?: emptyList(),
                        delayMinutes = call.argument<Int>("delayMinutes") ?: 180,
                    )
                    IntConfig.save(ctx, c)
                    if (!c.mail) SecureBox.write(ctx, "mail_queue", null)
                    if (!c.replies) SecureBox.write(ctx, "chats", null)
                    Voice.syncShortcut(ctx, c.voice)
                    result.success(null)
                }
                "drainMail" -> result.success(if (IntConfig.load(ctx).mail) toList(SecureBox.drain(ctx, "mail_queue")) else emptyList<Any>())
                "pendingChats" -> result.success(if (IntConfig.load(ctx).replies) toList(ChatTracker.pending(ctx)) else emptyList<Any>())
                "dismissChat" -> {
                    ChatTracker.dismiss(ctx, call.argument<String>("key") ?: "")
                    result.success(null)
                }
                "recentMessages" -> {
                    val sbn = LimaNotificationListener.instance?.active(call.argument<String>("key") ?: "")
                    val n = sbn?.notification
                    if (n == null || sbn.packageName == LimaNotificationListener.GMAIL) {
                        result.success(emptyList<String>())
                    } else {
                        val msgs = LimaNotificationListener.messages(n).filter { it.first != null }.map { it.second }
                        val texts = msgs.ifEmpty { listOfNotNull(n.extras.getCharSequence(Notification.EXTRA_TEXT)?.toString()) }
                        result.success(texts.takeLast(6))
                    }
                }
                "reply" -> result.success(reply(call.argument<String>("key") ?: "", call.argument<String>("text") ?: ""))
                "copyAndOpen" -> {
                    val pkg = call.argument<String>("package") ?: ""
                    if (pkg == LimaNotificationListener.MESSENGER || pkg == LimaNotificationListener.ZALO) {
                        ctx.getSystemService(ClipboardManager::class.java)
                            ?.setPrimaryClip(ClipData.newPlainText("LiMa", call.argument<String>("text") ?: ""))
                        ctx.packageManager.getLaunchIntentForPackage(pkg)?.let { activity.startActivity(it) }
                    }
                    result.success(null)
                }
                "setGeofences" -> {
                    val places = JSONArray()
                    (call.argument<List<Map<String, Any?>>>("places") ?: emptyList()).forEach { places.put(JSONObject(it)) }
                    Geofences.set(ctx, places)
                    result.success(null)
                }
                "clearGeofences" -> {
                    Geofences.clear(ctx)
                    result.success(null)
                }
                "drainGeofence" -> result.success(toList(SecureBox.drain(ctx, Geofences.QUEUE)))
                "wipe" -> {
                    when (call.argument<String>("feature")) {
                        "mail" -> SecureBox.write(ctx, "mail_queue", null)
                        "replies" -> SecureBox.write(ctx, "chats", null)
                        "geofence" -> Geofences.clear(ctx)
                    }
                    result.success(null)
                }
                "launchAction" -> {
                    val out = when (activity.intent?.action) {
                        ACTION_VOICE -> "voice"
                        ACTION_REPLIES -> "replies"
                        else -> null
                    }
                    if (out != null) activity.intent = Intent(activity.intent).setAction(Intent.ACTION_MAIN)
                    result.success(out)
                }
                else -> result.notImplemented()
            }
        } catch (_: Exception) {
            result.error("INTEGRATION_FAILED", "failed", null)
        }
    }

    /** Fills the notification's own RemoteInput and fires its reply action. False when it is gone or has none. */
    private fun reply(key: String, text: String): Boolean {
        if (text.isBlank() || text.length > 1000) return false
        val sbn = LimaNotificationListener.instance?.active(key) ?: return false
        if (sbn.packageName != LimaNotificationListener.MESSENGER && sbn.packageName != LimaNotificationListener.ZALO) return false
        val action = sbn.notification.actions?.firstOrNull { !it.remoteInputs.isNullOrEmpty() } ?: return false
        val intent = Intent().addFlags(Intent.FLAG_RECEIVER_FOREGROUND)
        val results = Bundle()
        action.remoteInputs.forEach { results.putCharSequence(it.resultKey, text) }
        RemoteInput.addResultsToIntent(action.remoteInputs, intent, results)
        return try {
            action.actionIntent.send(ctx, 0, intent)
            true
        } catch (_: Exception) {
            false
        }
    }
}
