package vn.lima.app.widgets

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.SizeF
import android.view.View
import android.widget.RemoteViews
import androidx.work.CoroutineWorker
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONArray
import org.json.JSONObject
import vn.lima.app.MainActivity
import vn.lima.app.R
import vn.lima.app.integrations.SecureBox
import java.util.Calendar
import java.util.concurrent.TimeUnit

/**
 * Bơ, the ONE companion for MoMa + LiMa, on the home screen (only LiMa ships the widget; it covers both domains).
 *
 * Data: the app (Dart, BoSync) calls GET /v1/companion/now?app=all on app open and from [BoWorker] every 30 min, and
 * pushes a normalised copy here ("lima/bo" save). It is kept encrypted in SecureBox. Rendering never touches the
 * network: when the copy is older than [BoModel.FRESH_MS] (offline, API not deployed) a local line by time of day is
 * shown, quiet hours 23:00 - 06:59 always show the sleepy Bơ with no actions, and when the app lock or "Ẩn chi tiết
 * trên widget" is on only "Mở LiMa để xem" is shown (the copy itself says hidden; Dart decides).
 */
data class BoChip(val label: String, val kind: String, val route: String, val action: String, val domain: String)

data class BoView(
    val state: String,
    val domain: String,
    val lines: List<String>,
    val chips: List<BoChip>,
    val quiet: Boolean,
    val hidden: Boolean,
    val route: String,
) {
    /** Emerald when the line is about money (MoMa), sunrise for life (LiMa). */
    val accent: String get() = if (domain == "money") "emerald" else "sunrise"

    /** Which animation suits the line. */
    val loop: String get() = when (state) {
        "wave" -> "wave"
        "celebrate", "proud" -> "celebrate"
        else -> "idle"
    }
}

object BoModel {
    const val FRESH_MS = 90L * 60 * 1000
    const val POKE_MS = 2L * 60 * 1000
    val STATES = setOf("idle", "wave", "thinking", "talking", "celebrate", "sleepy", "concerned", "curious", "proud", "supportive", "listening", "offline")
    val TIPS = listOf("Uống một ngụm nước nhé.", "Đứng dậy vươn vai một chút nào.", "Hít thở sâu 3 lần nhé.", "Ghi lại khoản chi vừa rồi nha.", "Xem việc tiếp theo của bạn nhé.")

    fun quiet(hour: Int) = hour >= 23 || hour < 7

    /** Up to the API's label size (about 18 characters) a chip fits half a 4x2 row on 2 lines; longer: one per row. */
    const val PAIR_MAX = 18

    /**
     * Grid slots (0 1 / 2 3) for the 4x2 quick replies. Short labels: [c0 c1] [c2]. Any long label: [c0] [c1]
     * (one per row, at most 2 so the card keeps its height). Labels are never truncated.
     */
    fun chipSlots(chips: List<BoChip>): List<Pair<Int, BoChip>> =
        if (chips.any { it.label.length > PAIR_MAX }) chips.take(2).mapIndexed { i, c -> (i * 2) to c }
        else chips.take(3).mapIndexed { i, c -> i to c }

    private fun chip(label: String, route: String, domain: String = "life") = BoChip(label, "app", route, "", domain)

    /** Local line when there is no fresh answer (offline, API missing). Same text as Dart's boFallback. */
    fun fallback(hour: Int): BoView = when {
        quiet(hour) -> BoView("sleepy", "life", listOf("Khuya rồi nè.", "Ngủ ngon nhé!"), emptyList(), true, false, "/bo")
        hour < 11 -> BoView("wave", "life", listOf("Chào buổi sáng!", "Chúc bạn một ngày nhẹ nhàng."),
            listOf(chip("Xem hôm nay", "/"), chip("Nhắn cho Bơ", "/bo")), false, false, "/")
        hour < 14 -> BoView("talking", "life", listOf("Trưa rồi, nghỉ tay chút nhé.", "Nhớ ăn trưa và ghi chi tiêu."),
            listOf(chip("Ghi chi tiêu", "moma:quick-entry", "money"), chip("Nhắn cho Bơ", "/bo")), false, false, "/bo")
        hour < 18 -> BoView("talking", "life", listOf("Chiều rồi, uống miếng nước nhé.", "Xem việc tiếp theo của bạn."),
            listOf(chip("Xem hôm nay", "/"), chip("Nhắn cho Bơ", "/bo")), false, false, "/")
        else -> BoView("talking", "life", listOf("Hôm nay của bạn thế nào?", "Ghi lại một chút nhé."),
            listOf(chip("Viết nhật ký", "/journal"), chip("Nhắn cho Bơ", "/bo")), false, false, "/bo")
    }

    private fun strings(a: JSONArray?): List<String> =
        (0 until (a?.length() ?: 0)).mapNotNull { a!!.optString(it).trim().takeIf { s -> s.isNotEmpty() } }

    private fun chips(a: JSONArray?): List<BoChip> = (0 until (a?.length() ?: 0)).mapNotNull {
        val o = a!!.optJSONObject(it) ?: return@mapNotNull null
        val label = o.optString("label").trim()
        val kind = o.optString("kind")
        if (label.isEmpty() || kind !in setOf("post", "app", "dismiss")) return@mapNotNull null
        BoChip(label, kind, o.optString("route", "/bo"), o.optJSONObject("action")?.toString() ?: "", o.optString("domain", "life"))
    }.take(3)

    /** What to draw now from the stored copy [c]. */
    fun view(c: JSONObject, now: Long, hour: Int): BoView {
        val hidden = c.optBoolean("hidden", false)
        val poked = c.optLong("poked_at", 0L).let { it > 0 && now - it in 0..POKE_MS }
        if (quiet(hour)) return fallback(hour).copy(hidden = hidden)
        if (hidden) {
            val lines = if (poked) listOf("Bơ đây!", TIPS[c.optInt("tip_i", 0).mod(TIPS.size)]) else listOf("Chạm để nhắn cho Bơ")
            return BoView(if (poked) "wave" else "idle", "life", lines, emptyList(), false, true, "/")
        }
        val fetched = c.optLong("fetched", 0L)
        val fresh = fetched > 0 && now - fetched in 0..FRESH_MS
        val base = if (fresh) {
            val lines = strings(c.optJSONArray("lines")).take(3)
            val state = c.optString("state").takeIf { it in STATES } ?: "idle"
            if (lines.isEmpty()) fallback(hour) else BoView(
                if (state == "thinking") "talking" else state, if (c.optString("domain") == "money") "money" else "life",
                lines, chips(c.optJSONArray("chips")), false, false, c.optString("route", "/bo"),
            )
        } else fallback(hour)
        if (!poked) return base
        val pool = base.lines + TIPS
        return base.copy(state = "wave", lines = listOf("Bơ đây!", pool[c.optInt("tip_i", 0).mod(pool.size)]))
    }
}

/** The stored copy (encrypted), plus the small native-only state (poke, optimistic reply). */
object BoStore {
    const val KEY = "bo_widget"

    fun read(ctx: Context): JSONObject = SecureBox.obj(ctx, KEY)

    fun view(ctx: Context, now: Long = System.currentTimeMillis()): BoView =
        BoModel.view(read(ctx), now, Calendar.getInstance().apply { timeInMillis = now }.get(Calendar.HOUR_OF_DAY))

    /** From Dart. Keeps the native poke counter; plays the matching loop when the line changed. */
    fun save(ctx: Context, o: JSONObject) {
        val old = read(ctx)
        o.put("tip_i", old.optInt("tip_i", 0))
        val changed = old.optJSONArray("lines")?.toString() != o.optJSONArray("lines")?.toString() || old.optBoolean("hidden") != o.optBoolean("hidden")
        SecureBox.put(ctx, KEY, o)
        if (changed) BoAnim.play(ctx, view(ctx).loop) else refreshAll(ctx)
    }

    /** The lock / privacy flag only (no network needed). */
    fun setHidden(ctx: Context, hidden: Boolean) {
        val o = read(ctx)
        if (o.optBoolean("hidden") == hidden && o.has("hidden")) return
        SecureBox.put(ctx, KEY, o.put("hidden", hidden))
        refreshAll(ctx)
    }

    fun mutate(ctx: Context, f: (JSONObject) -> Unit) {
        val o = read(ctx)
        f(o)
        SecureBox.put(ctx, KEY, o)
    }

    fun clear(ctx: Context) {
        SecureBox.write(ctx, KEY, null)
        refreshAll(ctx)
    }

    fun widgetIds(ctx: Context): IntArray = AppWidgetManager.getInstance(ctx).getAppWidgetIds(ComponentName(ctx, BoWidget::class.java))

    /** Widgets + the floating bubble. */
    fun refreshAll(ctx: Context) {
        val m = AppWidgetManager.getInstance(ctx)
        for (id in widgetIds(ctx)) BoWidget.push(ctx, m, id)
        BoBubble.refresh(ctx)
    }

    fun active(ctx: Context) = widgetIds(ctx).isNotEmpty() || BoBubble.enabled(ctx)
}

/** Opens LiMa on an allowed route, or MoMa (moma://app/<path>) for a money item; LiMa when MoMa is not installed. */
object BoLinks {
    const val MOMA = "vn.moma.app"
    val MOMA_PATHS = setOf("quick-entry", "planning", "home", "ai", "receive")

    fun momaInstalled(ctx: Context): Boolean = try {
        ctx.packageManager.getPackageInfo(MOMA, 0)
        true
    } catch (_: Exception) {
        false
    }

    fun intent(ctx: Context, route: String): Intent {
        if (route.startsWith("moma:")) {
            val path = route.removePrefix("moma:")
            if (path in MOMA_PATHS && momaInstalled(ctx)) {
                return Intent(Intent.ACTION_VIEW, Uri.parse("moma://app/$path")).setPackage(MOMA)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            }
            return if (path == "quick-entry") quickLog(ctx) else lima(ctx, "/bo")
        }
        if (route == "quicklog") return quickLog(ctx)
        return lima(ctx, route.takeIf { it in WidgetsBridge.ALLOWED_ROUTES } ?: "/bo")
    }

    private fun quickLog(ctx: Context) =
        Intent(ctx, QuickLogActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)

    private fun lima(ctx: Context, route: String) = Intent(ctx, MainActivity::class.java).putExtra(WidgetStore.ROUTE, route)
        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)

    fun pending(ctx: Context, route: String, code: Int): PendingIntent =
        PendingIntent.getActivity(ctx, code, intent(ctx, route), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)

    /** Bơ's small chat over the home screen (the app is not opened). */
    fun chat(ctx: Context, code: Int, today: Boolean = false): PendingIntent =
        PendingIntent.getActivity(ctx, code, BoChatActivity.intent(ctx, today), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)

    /**
     * Tap on a quick reply: talking to Bơ stays here (the small chat; a reply other than "Nhắn cho Bơ" also asks for
     * today's quick replies), "app" opens its screen, "post" / "dismiss" go to the non-exported action receiver.
     */
    fun chip(ctx: Context, c: BoChip, code: Int): PendingIntent = when (c.kind) {
        "app" -> if (c.route in BoChatModel.CHAT_ROUTES) chat(ctx, code, c.label != "Nhắn cho Bơ") else pending(ctx, c.route, code)
        else -> PendingIntent.getBroadcast(
            ctx, code,
            Intent(ctx, WidgetActionReceiver::class.java).setAction("vn.lima.app.WIDGET_BO_$code")
                .putExtra("type", if (c.kind == "post") "bo_reply" else "bo_dismiss").putExtra("ref", c.domain).putExtra("action", c.action),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
    }

    fun poke(ctx: Context): PendingIntent = PendingIntent.getBroadcast(
        ctx, 8170, Intent(ctx, WidgetActionReceiver::class.java).setAction("vn.lima.app.WIDGET_BO_POKE").putExtra("type", "bo_poke"),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
    )
}

/**
 * Short frame loops (RemoteViews cannot run Flutter or Lottie): a ViewFlipper (220 ms per frame) is shown for one
 * loop after a new line or a tap, then the widget settles on the still frame (no flipper, nothing ticking). The
 * switch back is a one-shot main-thread callback; nothing wakes the device.
 */
object BoAnim {
    const val FRAME_MS = 220
    private const val LOOP_MS = 8L * FRAME_MS + 120
    private val main = Handler(Looper.getMainLooper())

    @Volatile var loop: String? = null
    @Volatile private var until = 0L

    fun animating(now: Long = System.currentTimeMillis()) = loop != null && now < until

    fun play(ctx: Context, which: String, done: (() -> Unit)? = null) {
        val app = ctx.applicationContext
        if (BoStore.view(app).quiet) {
            loop = null
            BoStore.refreshAll(app)
            done?.invoke()
            return
        }
        loop = which
        until = System.currentTimeMillis() + LOOP_MS
        BoStore.refreshAll(app)
        BoBubble.react(app, which)
        main.removeCallbacksAndMessages(this)
        main.postAtTime({
            loop = null
            BoStore.refreshAll(app)
            done?.invoke()
        }, this, android.os.SystemClock.uptimeMillis() + LOOP_MS)
    }
}

/** "Bơ" home-screen widget: 2x2 (Bơ + one line) and 4x2 (Bơ + lines + up to 3 quick replies). */
class BoWidget : AppWidgetProvider() {
    override fun onUpdate(ctx: Context, m: AppWidgetManager, ids: IntArray) {
        BoWorker.schedule(ctx)
        for (id in ids) push(ctx, m, id)
    }

    override fun onAppWidgetOptionsChanged(ctx: Context, m: AppWidgetManager, id: Int, newOptions: Bundle) = push(ctx, m, id)

    override fun onEnabled(ctx: Context) {
        BoWorker.schedule(ctx)
        BoWorker.runNow(ctx)
    }

    override fun onDisabled(ctx: Context) {
        if (!BoBubble.enabled(ctx)) BoWorker.cancel(ctx)
    }

    companion object {
        private val SMALL = SizeF(110f, 110f)
        private val WIDE = SizeF(250f, 110f)

        fun push(ctx: Context, m: AppWidgetManager, id: Int) {
            val v = BoStore.view(ctx)
            val anim = BoAnim.loop.takeIf { BoAnim.animating() }
            val views = try {
                if (Build.VERSION.SDK_INT >= 31) {
                    RemoteViews(mapOf(SMALL to build(ctx, v, false, anim), WIDE to build(ctx, v, true, anim)))
                } else {
                    val o = m.getAppWidgetOptions(id)
                    build(ctx, v, o.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, 0) >= 250, anim)
                }
            } catch (_: Exception) {
                build(ctx, v, false, null)
            }
            m.updateAppWidget(id, views)
        }

        fun build(ctx: Context, v: BoView, wide: Boolean, anim: String?): RemoteViews {
            val layout = when {
                wide && anim != null -> R.layout.widget_bo_wide_anim
                wide -> R.layout.widget_bo_wide
                anim != null -> R.layout.widget_bo_small_anim
                else -> R.layout.widget_bo_small
            }
            val r = RemoteViews(ctx.packageName, layout)
            if (anim != null) {
                val frames = BoArt.frames(anim, v.accent)
                for ((i, f) in FRAMES.withIndex()) r.setImageViewResource(f, frames[i])
                r.setOnClickPendingIntent(R.id.w_flip, BoLinks.poke(ctx))
            } else {
                r.setImageViewResource(R.id.w_bo, BoArt.still(v.state, v.accent))
                r.setOnClickPendingIntent(R.id.w_bo, BoLinks.poke(ctx))
            }
            // The card opens the small chat.
            r.setOnClickPendingIntent(R.id.w_root, BoLinks.chat(ctx, 8171))
            val lineIds = if (wide) listOf(R.id.w_l0, R.id.w_l1, R.id.w_l2) else listOf(R.id.w_l0)
            for ((i, id) in lineIds.withIndex()) {
                // Each line on its own row, never joined. The 2x2 shows the first line only.
                val t = v.lines.getOrNull(i)
                r.setViewVisibility(id, if (t == null) View.GONE else View.VISIBLE)
                if (t != null) r.setTextViewText(id, t)
            }
            if (wide) {
                // Quick replies are never cut: 2 per row, or one per row (at most 2) when a label is long.
                val slots = listOf(R.id.w_c0, R.id.w_c1, R.id.w_c2, R.id.w_c3)
                val placed = BoModel.chipSlots(v.chips)
                r.setViewVisibility(R.id.w_chips, if (v.chips.isEmpty()) View.GONE else View.VISIBLE)
                r.setViewVisibility(R.id.w_cr1, if (placed.any { it.first >= 2 }) View.VISIBLE else View.GONE)
                // Stacked chips need the room: drop the third line.
                if (placed.any { it.first == 2 } && placed.none { it.first == 1 }) r.setViewVisibility(R.id.w_l2, View.GONE)
                for ((s, id) in slots.withIndex()) {
                    val c = placed.firstOrNull { it.first == s }?.second
                    r.setViewVisibility(id, if (c == null) View.GONE else View.VISIBLE)
                    if (c != null) {
                        r.setTextViewText(id, c.label)
                        r.setOnClickPendingIntent(id, BoLinks.chip(ctx, c, 8172 + s))
                    }
                }
            }
            return r
        }

        private val FRAMES = listOf(R.id.w_f0, R.id.w_f1, R.id.w_f2, R.id.w_f3, R.id.w_f4, R.id.w_f5, R.id.w_f6, R.id.w_f7)
    }
}

/**
 * Every 30 min while a Bơ widget or the bubble exists: redraw (time-of-day fallback, quiet hours) and, with a network,
 * run the headless Dart entry point companionRefreshMain which fetches /companion/now and pushes it ("lima/bo").
 * Unique periodic work, no network constraint (the redraw must also happen offline).
 */
object BoWorker {
    private const val NAME = "lima-bo-refresh"

    fun schedule(ctx: Context) {
        val req = PeriodicWorkRequestBuilder<BoRefreshWorker>(30, TimeUnit.MINUTES).build()
        WorkManager.getInstance(ctx).enqueueUniquePeriodicWork(NAME, ExistingPeriodicWorkPolicy.KEEP, req)
    }

    fun runNow(ctx: Context) {
        WorkManager.getInstance(ctx).enqueueUniqueWork(
            "$NAME-now", androidx.work.ExistingWorkPolicy.KEEP,
            androidx.work.OneTimeWorkRequestBuilder<BoRefreshWorker>().build(),
        )
    }

    fun cancel(ctx: Context) = WorkManager.getInstance(ctx).cancelUniqueWork(NAME)
}

class BoRefreshWorker(ctx: Context, params: WorkerParameters) : CoroutineWorker(ctx, params) {
    override suspend fun doWork(): Result {
        val app = applicationContext
        withContext(Dispatchers.Main) { BoStore.refreshAll(app) }
        if (!BoStore.active(app) || !online(app)) return Result.success()
        val done = CompletableDeferred<Boolean>()
        var engine: FlutterEngine? = null
        withContext(Dispatchers.Main) {
            val loader = FlutterInjector.instance().flutterLoader()
            loader.startInitialization(app)
            loader.ensureInitializationComplete(app, null)
            val e = FlutterEngine(app)
            engine = e
            BoChannel.attach(e.dartExecutor.binaryMessenger, app) { done.complete(it) }
            e.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint(loader.findAppBundlePath(), "companionRefreshMain"))
        }
        withTimeoutOrNull(30_000) { done.await() }
        withContext(Dispatchers.Main) { engine?.destroy() }
        return Result.success()
    }

    private fun online(ctx: Context): Boolean {
        val cm = ctx.getSystemService(ConnectivityManager::class.java) ?: return false
        val caps = cm.getNetworkCapabilities(cm.activeNetwork) ?: return false
        return caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
    }
}

/** "lima/bo": Dart pushes Bơ's copy and the hidden flag; also the bubble settings. Main app and headless engines. */
object BoChannel {
    fun attach(messenger: BinaryMessenger, ctx: Context, onDone: ((Boolean) -> Unit)? = null) {
        val app = ctx.applicationContext
        MethodChannel(messenger, "lima/bo").setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "save" -> {
                        val raw = call.argument<String>("payload") ?: return@setMethodCallHandler result.error("BAD", null, null)
                        if (raw.length > 8_000) return@setMethodCallHandler result.error("TOO_LARGE", null, null)
                        BoStore.save(app, JSONObject(raw))
                        result.success(null)
                    }
                    "setHidden" -> {
                        BoStore.setHidden(app, call.argument<Boolean>("hidden") == true)
                        result.success(null)
                    }
                    "clear" -> {
                        BoStore.clear(app)
                        result.success(null)
                    }
                    "active" -> result.success(BoStore.active(app))
                    "lastFetch" -> result.success(BoStore.read(app).optLong("fetched", 0L))
                    "bubbleStatus" -> result.success(BoBubble.status(app))
                    "setBubble" -> {
                        BoBubble.setEnabled(app, call.argument<Boolean>("enabled") == true)
                        result.success(BoBubble.status(app))
                    }
                    "ensureBubble" -> {
                        BoBubble.ensure(app)
                        result.success(null)
                    }
                    "openOverlaySettings" -> result.success(BoBubble.openOverlaySettings(app))
                    "requestTile" -> result.success(BoBubble.requestTile(app))
                    "done" -> {
                        result.success(null)
                        onDone?.invoke(call.argument<Boolean>("ok") == true)
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.error("BO", e.message, null)
            }
        }
    }
}
