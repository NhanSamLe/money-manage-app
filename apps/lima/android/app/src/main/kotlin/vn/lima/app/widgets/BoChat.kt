package vn.lima.app.widgets

import android.content.Context
import android.os.Handler
import android.os.Looper
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject

/** One thing Bơ says: a line of text, or a button that opens the dialer ([phone] set). */
data class BoChatBlock(val text: String, val strong: Boolean = false, val phone: String = "")

/** kind: act (send a quick reply) | open (a screen) | vent | exit_vent | today | prefill | dismiss. */
data class BoChatChip(
    val label: String,
    val kind: String,
    val route: String = "",
    val action: String = "",
    val domain: String = "life",
    val text: String = "",
    val ask: Boolean = false,
    val confirmed: Boolean = false,
)

/** An answer of boChatMain (lib/features/home_widgets/bo_chat.dart). */
data class BoChatAnswer(val kind: String, val state: String, val domain: String, val blocks: List<BoChatBlock>, val chips: List<BoChatChip>)

/** The small pure rules of the chat surface (unit tested); everything about the server lives in Dart. */
object BoChatModel {

    /** Routes that mean "talk to Bơ": the widget opens the small chat instead of an app. */
    val CHAT_ROUTES = setOf("/bo", "moma:ai")
    private val PHONE = Regex("^\\+?[0-9]{3,15}$")
    private val KINDS = setOf("act", "open", "vent", "prefill", "dismiss")

    fun parse(o: JSONObject): BoChatAnswer {
        val blocks = o.optJSONArray("blocks")
        val chips = o.optJSONArray("chips")
        return BoChatAnswer(
            o.optString("kind", "error"),
            o.optString("state").takeIf { it in BoModel.STATES } ?: "idle",
            if (o.optString("domain") == "money") "money" else "life",
            (0 until (blocks?.length() ?: 0)).mapNotNull { i ->
                val b = blocks!!.optJSONObject(i) ?: return@mapNotNull null
                val phone = b.optString("phone")
                val label = if (b.optString("type") == "call") b.optString("label") else b.optString("text")
                when {
                    label.isBlank() -> null
                    b.optString("type") != "call" -> BoChatBlock(label, b.optBoolean("strong"))
                    PHONE.matches(phone) -> BoChatBlock(label, true, phone)
                    else -> null
                }
            },
            (0 until (chips?.length() ?: 0)).mapNotNull { i ->
                val c = chips!!.optJSONObject(i) ?: return@mapNotNull null
                val label = c.optString("label").trim()
                val kind = c.optString("kind")
                if (label.isEmpty() || kind !in KINDS) null else BoChatChip(
                    label, kind, c.optString("route"), c.optString("action"), c.optString("domain", "life"), c.optString("text"),
                    c.optBoolean("ask"), c.optBoolean("confirmed"),
                )
            },
        )
    }

    /** "Ghi chi tiêu": MoMa's quick entry when MoMa is installed, else LiMa's quick log overlay. */
    fun expenseRoute(momaInstalled: Boolean) = if (momaInstalled) "moma:quick-entry" else "quicklog"

    /**
     * The chips under the chat: the 3 fixed ones, then the quick replies already on the widget ([view]). Venting shows
     * only the way out. While hidden only expense and venting.
     */
    fun startChips(view: BoView, vent: Boolean, momaInstalled: Boolean): List<BoChatChip> {
        if (vent) return listOf(BoChatChip("Thôi tâm sự", "exit_vent"))
        val fixed = listOf(
            BoChatChip("Hôm nay có gì?", "today"),
            BoChatChip("Ghi chi tiêu", "open", route = expenseRoute(momaInstalled)),
            BoChatChip("Tâm sự", "vent"),
        )
        val server = view.chips.mapNotNull { c ->
            when {
                c.kind == "post" -> BoChatChip(c.label, "act", action = c.action, domain = c.domain)
                c.kind == "app" && c.route !in CHAT_ROUTES && c.route != "moma:quick-entry" -> BoChatChip(c.label, "open", route = c.route)
                else -> null // talking to Bơ and logging an expense are already fixed chips; "dismiss" has no use here
            }
        }
        // "Ẩn chi tiết": nothing that comes from stored data.
        return if (view.hidden) fixed.filter { it.kind != "today" } else fixed + server
    }
}

/**
 * A headless Flutter engine running boChatMain while a chat surface is open: the same Dart API client as the app
 * (stored session, fallback address), so no token ever reaches native code. Started on the first message, destroyed
 * with the surface. Main thread only.
 */
class BoChatEngine(ctx: Context) {
    private val app = ctx.applicationContext
    private val main = Handler(Looper.getMainLooper())
    private var engine: FlutterEngine? = null
    private var channel: MethodChannel? = null
    private var ready = false
    private val waiting = mutableListOf<() -> Unit>()
    private var calls = 0
    private val pending = mutableMapOf<Int, (BoChatAnswer?) -> Unit>()

    /** [done] gets null when the engine or the call failed or took too long. */
    fun call(method: String, args: Map<String, Any?>, done: (BoChatAnswer?) -> Unit) {
        val id = ++calls
        pending[id] = done
        main.postDelayed({ finish(id, null) }, TIMEOUT_MS)
        val run = {
            channel?.invokeMethod(method, args, object : MethodChannel.Result {
                override fun success(result: Any?) =
                    finish(id, runCatching { BoChatModel.parse(JSONObject(result as String)) }.getOrNull())
                override fun error(code: String, message: String?, details: Any?) = finish(id, null)
                override fun notImplemented() = finish(id, null)
            }) ?: finish(id, null)
        }
        if (ready) run() else {
            waiting.add(run)
            if (engine == null) start()
        }
    }

    private fun finish(id: Int, answer: BoChatAnswer?) {
        pending.remove(id)?.invoke(answer)
    }

    private fun start() {
        try {
            val loader = FlutterInjector.instance().flutterLoader()
            loader.startInitialization(app)
            loader.ensureInitializationComplete(app, null)
            val e = FlutterEngine(app)
            engine = e
            val ch = MethodChannel(e.dartExecutor.binaryMessenger, "lima/bochat")
            channel = ch
            ch.setMethodCallHandler { call, result ->
                if (call.method != "ready") return@setMethodCallHandler result.notImplemented()
                result.success(null)
                if (call.argument<Boolean>("ok") != true) return@setMethodCallHandler fail()
                ready = true
                waiting.toList().also { waiting.clear() }.forEach { it() }
            }
            e.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint(loader.findAppBundlePath(), "boChatMain"))
        } catch (_: Exception) {
            fail()
        }
    }

    private fun fail() {
        waiting.clear()
        pending.keys.toList().forEach { finish(it, null) }
        destroyEngine()
    }

    private fun destroyEngine() {
        ready = false
        channel?.setMethodCallHandler(null)
        channel = null
        engine?.destroy()
        engine = null
    }

    fun close() {
        main.removeCallbacksAndMessages(null)
        pending.clear()
        waiting.clear()
        destroyEngine()
    }

    private companion object {
        const val TIMEOUT_MS = 90_000L
    }
}
