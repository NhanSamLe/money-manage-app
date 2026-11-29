package vn.lima.app.widgets

import android.animation.ValueAnimator
import android.app.Activity
import android.app.AlertDialog
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.app.StatusBarManager
import android.appwidget.AppWidgetManager
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ServiceInfo
import android.content.pm.ShortcutInfo
import android.content.pm.ShortcutManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.PixelFormat
import android.graphics.RectF
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.Icon
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import android.util.TypedValue
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import android.view.WindowInsets
import android.view.WindowManager
import android.view.animation.OvershootInterpolator
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import android.widget.Toast
import vn.lima.app.MainActivity
import vn.lima.app.R
import java.util.Calendar
import java.util.concurrent.Executor
import java.util.function.Consumer
import kotlin.math.hypot
import kotlin.math.sin

/**
 * "Bơ nổi trên màn hình" (LiMa only, OFF by default): a small draggable Bơ over other apps, like chat heads.
 *
 * Why a foreground service: an overlay window lives only as long as the process, and since Android 8 a plain background
 * service is stopped about a minute after LiMa leaves the screen, which would remove Bơ. Android 14+ requires a type;
 * none of the specific types fit ("a companion bubble the owner turned on"), so it is `specialUse` with the subtype
 * declared in the manifest. The notification is silent (IMPORTANCE_MIN) and has a "Tắt" action.
 *
 * Tapping Bơ opens a small chat in the panel (BoChatView) without opening LiMa.
 *
 * Privacy: the panel shows only what the widget may show plus Bơ's answers to what the owner just asked (nothing but
 * "Mở LiMa" while the app lock or "Ẩn chi tiết" is on). The bubble is never drawn on the lock screen (hidden while the keyguard is up) and the service,
 * receiver and notification PendingIntents are LiMa-only (exported=false, FLAG_IMMUTABLE).
 *
 * Auto-hide (shown again afterwards): quiet hours 23:00 - 06:59, a fullscreen app or game (status bar hidden), the
 * keyboard open, the screen being recorded (Android 15+, DETECT_SCREEN_RECORDING), "Ẩn 1 giờ" / "Ẩn đến mai".
 */
object BoBubble {
    private const val PREFS = "lima_bo_bubble"
    const val CHANNEL = "bo_bubble"
    const val NOTIF_ID = 8190

    @Volatile var service: BoBubbleService? = null

    private fun prefs(ctx: Context) = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
    fun enabled(ctx: Context) = prefs(ctx).getBoolean("enabled", false)
    fun permission(ctx: Context) = Settings.canDrawOverlays(ctx)
    fun hiddenUntil(ctx: Context) = prefs(ctx).getLong("hidden_until", 0L)

    fun status(ctx: Context): Map<String, Any> = mapOf(
        "enabled" to enabled(ctx),
        "permission" to permission(ctx),
        "running" to (service != null),
        "hiddenUntil" to hiddenUntil(ctx),
    )

    /** The one switch (Settings, tile, shortcut, long-press menu, ×). Persisted; respected after reboot. */
    fun setEnabled(ctx: Context, on: Boolean) {
        val app = ctx.applicationContext
        prefs(app).edit().putBoolean("enabled", on).putLong("hidden_until", 0L).apply()
        if (on) {
            BoWorker.schedule(app)
            ensure(app)
        } else {
            app.stopService(Intent(app, BoBubbleService::class.java))
            if (BoStore.widgetIds(app).isEmpty()) BoWorker.cancel(app)
        }
        publishShortcut(app)
        if (Build.VERSION.SDK_INT >= 24) TileService.requestListeningState(app, ComponentName(app, BoBubbleTileService::class.java))
    }

    fun hideUntil(ctx: Context, at: Long) {
        prefs(ctx).edit().putLong("hidden_until", at).apply()
        service?.evaluate()
    }

    fun savePos(ctx: Context, x: Int, y: Int) = prefs(ctx).edit().putInt("x", x).putInt("y", y).apply()
    fun pos(ctx: Context) = prefs(ctx).getInt("x", -1) to prefs(ctx).getInt("y", 360)

    /** Starts the service when it should run (on, permission granted). Safe to call often. */
    fun ensure(ctx: Context) {
        val app = ctx.applicationContext
        if (!enabled(app) || !permission(app) || service != null) return
        try {
            if (Build.VERSION.SDK_INT >= 26) app.startForegroundService(Intent(app, BoBubbleService::class.java))
            else app.startService(Intent(app, BoBubbleService::class.java))
        } catch (_: Exception) {
            // Background start refused (no overlay permission any more): it starts on the next LiMa open.
        }
    }

    fun refresh(ctx: Context) {
        service?.let { s -> Handler(Looper.getMainLooper()).post { s.refresh() } }
    }

    fun react(ctx: Context, loop: String) {
        service?.let { s -> Handler(Looper.getMainLooper()).post { s.react(loop) } }
    }

    fun openOverlaySettings(ctx: Context): Boolean = try {
        ctx.startActivity(
            Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.parse("package:${ctx.packageName}")).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
        )
        true
    } catch (_: Exception) {
        false
    }

    /** Android 13+: ask the system to add the "Bơ nổi" tile. False = add it from the shade's edit mode. */
    fun requestTile(ctx: Context): Boolean {
        if (Build.VERSION.SDK_INT < 33) return false
        return try {
            val sbm = ctx.getSystemService(StatusBarManager::class.java) ?: return false
            sbm.requestAddTileService(
                ComponentName(ctx, BoBubbleTileService::class.java), "Bơ nổi",
                Icon.createWithResource(ctx, R.drawable.lima_w_ic_bo), Executor { it.run() }, Consumer { },
            )
            true
        } catch (_: Exception) {
            false
        }
    }

    /** Launcher long-press shortcut "Bật Bơ nổi" / "Tắt Bơ nổi" (confirms in [BoToggleActivity]). */
    fun publishShortcut(ctx: Context) {
        try {
            val sm = ctx.getSystemService(ShortcutManager::class.java) ?: return
            val label = if (enabled(ctx)) "Tắt Bơ nổi" else "Bật Bơ nổi"
            val s = ShortcutInfo.Builder(ctx, "bo_bubble").setShortLabel(label).setLongLabel(label)
                .setIcon(Icon.createWithResource(ctx, R.drawable.bo_idle_sunrise))
                .setIntent(Intent(ctx, BoToggleActivity::class.java).setAction(Intent.ACTION_VIEW))
                .build()
            sm.dynamicShortcuts = sm.dynamicShortcuts.filter { it.id != "bo_bubble" } + s
        } catch (_: Exception) {
        }
    }

    fun quietNow(): Boolean = BoModel.quiet(Calendar.getInstance().get(Calendar.HOUR_OF_DAY))

    fun tomorrowMorning(): Long = Calendar.getInstance().apply {
        add(Calendar.DAY_OF_YEAR, 1)
        set(Calendar.HOUR_OF_DAY, 7)
        set(Calendar.MINUTE, 0)
        set(Calendar.SECOND, 0)
    }.timeInMillis
}

class BoBubbleService : Service() {
    private lateinit var wm: WindowManager
    private val main = Handler(Looper.getMainLooper())
    private var root: FrameLayout? = null
    private var bubble: BoBubbleView? = null
    private var rootLp: WindowManager.LayoutParams? = null
    private var target: View? = null
    private var panel: View? = null

    /** The chat in the panel, or put aside for a moment (tap outside, recogniser, dialer) until Bơ is tapped again. */
    private var chat: BoChatView? = null
    private var chatSecure = false
    private val forgetChat = Runnable { dropChat() }
    private var outsideAt = -1_000L
    private var fullscreen = false
    private var ime = false
    private var recording = false
    private var screenOn = true
    private var recordingCb: Consumer<Int>? = null

    private val screen = object : BroadcastReceiver() {
        override fun onReceive(c: Context, i: Intent) {
            screenOn = i.action != Intent.ACTION_SCREEN_OFF
            if (screenOn) tick() else main.removeCallbacks(ticker)
            evaluate()
        }
    }
    private val ticker = Runnable { tick() }

    private fun dp(v: Float) = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v, resources.displayMetrics).toInt()

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        BoBubble.service = this
        wm = getSystemService(WindowManager::class.java)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        startForegroundCompat()
        if (!BoBubble.enabled(this) || !BoBubble.permission(this)) {
            stopSelf()
            return START_NOT_STICKY
        }
        if (root == null) attach()
        return START_STICKY
    }

    private fun startForegroundCompat() {
        val nm = getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= 26 && nm.getNotificationChannel(BoBubble.CHANNEL) == null) {
            nm.createNotificationChannel(NotificationChannel(BoBubble.CHANNEL, "Bơ nổi trên màn hình", NotificationManager.IMPORTANCE_MIN).apply {
                setShowBadge(false)
                lockscreenVisibility = Notification.VISIBILITY_SECRET
            })
        }
        val open = PendingIntent.getActivity(
            this, 8191, Intent(this, MainActivity::class.java).putExtra(WidgetStore.ROUTE, "/settings/bo")
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val off = PendingIntent.getBroadcast(
            this, 8192, Intent(this, BoBubbleReceiver::class.java).setAction(BoBubbleReceiver.ACTION_OFF),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val b = (if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, BoBubble.CHANNEL) else @Suppress("DEPRECATION") Notification.Builder(this))
            .setSmallIcon(R.drawable.lima_w_ic_bo)
            .setContentTitle("Bơ đang nổi trên màn hình")
            .setContentText("Chạm để mở cài đặt Bơ")
            .setContentIntent(open)
            .setOngoing(true)
            .setVisibility(Notification.VISIBILITY_SECRET)
            .addAction(Notification.Action.Builder(null, "Tắt", off).build())
        if (Build.VERSION.SDK_INT >= 34) startForeground(BoBubble.NOTIF_ID, b.build(), ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        else startForeground(BoBubble.NOTIF_ID, b.build())
    }

    private fun overlayParams(w: Int, h: Int, flags: Int) = WindowManager.LayoutParams(
        w, h, WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY, flags, PixelFormat.TRANSLUCENT,
    ).apply { gravity = Gravity.TOP or Gravity.START }

    private fun attach() {
        val size = dp(64f)
        val view = BoBubbleView(this)
        val frame = FrameLayout(this)
        frame.addView(view, FrameLayout.LayoutParams(size, size))
        val lp = overlayParams(
            WindowManager.LayoutParams.WRAP_CONTENT, WindowManager.LayoutParams.WRAP_CONTENT,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS,
        )
        val (x, y) = BoBubble.pos(this)
        val w = resources.displayMetrics.widthPixels
        lp.x = if (x < 0) w - size - dp(4f) else x
        lp.y = y
        if (Build.VERSION.SDK_INT >= 30) {
            frame.setOnApplyWindowInsetsListener { v, insets ->
                fullscreen = !insets.isVisible(WindowInsets.Type.statusBars())
                ime = insets.isVisible(WindowInsets.Type.ime())
                evaluate()
                v.onApplyWindowInsets(insets)
            }
        }
        view.setOnTouchListener(DragTouch(view, frame, lp))
        try {
            wm.addView(frame, lp)
        } catch (_: Exception) {
            stopSelf()
            return
        }
        root = frame
        bubble = view
        rootLp = lp
        registerReceiver(screen, IntentFilter().apply {
            addAction(Intent.ACTION_SCREEN_OFF)
            addAction(Intent.ACTION_SCREEN_ON)
            addAction(Intent.ACTION_USER_PRESENT)
        })
        if (Build.VERSION.SDK_INT >= 35) {
            try {
                val cb = Consumer<Int> { state ->
                    recording = state == WindowManager.SCREEN_RECORDING_STATE_VISIBLE
                    main.post { evaluate() }
                }
                recording = wm.addScreenRecordingCallback(mainExecutor, cb) == WindowManager.SCREEN_RECORDING_STATE_VISIBLE
                recordingCb = cb
            } catch (_: Exception) {
            }
        }
        refresh()
        tick()
    }

    /** Once a minute while the screen is on: quiet hours, "Ẩn 1 giờ" ending. A Handler never wakes the device. */
    private fun tick() {
        main.removeCallbacks(ticker)
        evaluate()
        remind()
        if (screenOn) main.postDelayed(ticker, 60_000)
    }

    // ---- "Bơ nhắc việc": a balloon beside Bơ when a block is due, with "Xong" and "Nhắc lại sau"
    private fun remindPrefs() = getSharedPreferences("bo_remind", Context.MODE_PRIVATE)

    private fun remind() {
        val b = bubble ?: return
        // Never over another panel or chat, and only while Bơ himself is on screen (not locked, quiet or fullscreen).
        if (panel != null || b.visibility != View.VISIBLE) return
        val list = WidgetStore.payload(this).optJSONArray("due") ?: return
        val items = (0 until list.length()).mapNotNull { list.optJSONObject(it) }
            .map { BoDue(it.optString("id"), it.optString("title"), it.optString("time"), it.optLong("start")) }
        val now = System.currentTimeMillis()
        val due = BoRemind.pick(items, now) { remindPrefs().getLong(it, 0L) } ?: return
        showReminder(due)
        b.hop()
    }

    private fun silence(id: String, until: Long) = remindPrefs().edit().putLong(id, until).apply()

    private fun showReminder(due: BoDue) {
        val c = card()
        c.addView(text("Bơ nhắc bạn", 13f, true))
        val (time, timeLp) = spaced(text(due.time, 20f, true), 4)
        c.addView(time, timeLp)
        val (title, titleLp) = spaced(text(due.title, 15f), 2)
        c.addView(title, titleLp)
        val (done, doneLp) = spaced(button("Xong", true) {
            silence(due.id, Long.MAX_VALUE)
            sendBroadcast(Intent(this, WidgetActionReceiver::class.java).putExtra("type", "event_done").putExtra("ref", due.id))
            closePanel()
            bubble?.hop()
        }, 10)
        c.addView(done, doneLp)
        val (later, laterLp) = spaced(button("Nhắc lại sau", false) {
            silence(due.id, System.currentTimeMillis() + BoRemind.LATER_MS)
            closePanel()
        }, 6)
        c.addView(later, laterLp)
        val lp = panelParams(dp(300f), WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_WATCH_OUTSIDE_TOUCH)
        val y = rootLp?.y ?: return
        lp.y = (y + dp(72f)).coerceAtMost(resources.displayMetrics.heightPixels - dp(320f)).coerceAtLeast(dp(24f))
        // Closed by a touch elsewhere: ask again a bit later instead of every minute.
        silence(due.id, System.currentTimeMillis() + BoRemind.LATER_MS)
        showPanelView(c, lp)
        main.postDelayed({ if (panel === c) closePanel() }, 45_000L)
    }

    fun evaluate() {
        val b = bubble ?: return
        val locked = (getSystemService(KEYGUARD_SERVICE) as android.app.KeyguardManager).isKeyguardLocked
        // The keyboard of Bơ's own chat does not hide him.
        val chatting = panel != null && panel === chat
        val show = screenOn && !locked && !BoBubble.quietNow() && !fullscreen && (!ime || chatting) && !recording &&
            System.currentTimeMillis() >= BoBubble.hiddenUntil(this)
        b.visibility = if (show) View.VISIBLE else View.GONE
        b.running = show
        if (!show) closePanel()
        // Screen off, locked or being recorded: the conversation is gone.
        if (!screenOn || locked || recording) dropChat()
    }

    fun refresh() {
        val v = BoStore.view(this)
        bubble?.setAccent(v.accent)
        evaluate()
    }

    fun react(loop: String) {
        if (loop == "celebrate" || loop == "wave") bubble?.hop()
    }

    // ---- touch: drag (eyes follow), × target, snap with a bounce, tap = hop + panel, long-press = menu
    private inner class DragTouch(val view: BoBubbleView, val frame: View, val lp: WindowManager.LayoutParams) : View.OnTouchListener {
        private var downX = 0f
        private var downY = 0f
        private var startX = 0
        private var startY = 0
        private var dragging = false
        private var longPressed = false
        private val slop = ViewConfiguration.get(this@BoBubbleService).scaledTouchSlop
        private val longPress = Runnable {
            longPressed = true
            view.performHapticFeedback(android.view.HapticFeedbackConstants.LONG_PRESS)
            showMenu()
        }

        override fun onTouch(v: View, e: MotionEvent): Boolean {
            when (e.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    downX = e.rawX
                    downY = e.rawY
                    startX = lp.x
                    startY = lp.y
                    dragging = false
                    longPressed = false
                    main.postDelayed(longPress, ViewConfiguration.getLongPressTimeout().toLong())
                }
                MotionEvent.ACTION_MOVE -> {
                    val dx = e.rawX - downX
                    val dy = e.rawY - downY
                    if (!dragging && hypot(dx, dy) > slop && !longPressed) {
                        dragging = true
                        main.removeCallbacks(longPress)
                        closePanel()
                        showTarget()
                    }
                    if (dragging) {
                        lp.x = (startX + dx).toInt()
                        lp.y = (startY + dy).toInt()
                        runCatching { wm.updateViewLayout(frame, lp) }
                        view.look(dx, dy)
                        target?.isActivated = overTarget(e.rawX, e.rawY)
                        target?.scaleX = if (overTarget(e.rawX, e.rawY)) 1.2f else 1f
                        target?.scaleY = target?.scaleX ?: 1f
                    }
                }
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                    main.removeCallbacks(longPress)
                    view.look(0f, 0f)
                    if (dragging) {
                        val drop = overTarget(e.rawX, e.rawY)
                        hideTarget()
                        if (drop) {
                            Toast.makeText(this@BoBubbleService, "Đã ẩn Bơ. Bật lại trong LiMa hoặc ô Cài đặt nhanh", Toast.LENGTH_LONG).show()
                            BoBubble.setEnabled(this@BoBubbleService, false)
                        } else {
                            snap()
                        }
                    } else if (!longPressed && e.actionMasked == MotionEvent.ACTION_UP) {
                        view.hop()
                        togglePanel()
                    }
                }
            }
            return true
        }

        private fun snap() {
            val w = resources.displayMetrics.widthPixels
            val size = view.width
            val to = if (lp.x + size / 2 < w / 2) dp(4f) else w - size - dp(4f)
            ValueAnimator.ofInt(lp.x, to).apply {
                duration = 380
                interpolator = OvershootInterpolator(2.2f)
                addUpdateListener {
                    lp.x = it.animatedValue as Int
                    runCatching { wm.updateViewLayout(frame, lp) }
                }
                start()
            }
            BoBubble.savePos(this@BoBubbleService, to, lp.y)
        }
    }

    private fun showTarget() {
        if (target != null) return
        val t = TextView(this).apply {
            text = "×"
            setTextColor(Color.WHITE)
            textSize = 26f
            gravity = Gravity.CENTER
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(0xCC2A1F33.toInt())
            }
            contentDescription = "Kéo vào đây để ẩn Bơ"
        }
        val size = dp(60f)
        val lp = overlayParams(size, size, WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE)
        lp.gravity = Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL
        lp.y = dp(72f)
        runCatching { wm.addView(t, lp) }.onSuccess { target = t }
    }

    private fun hideTarget() {
        target?.let { runCatching { wm.removeView(it) } }
        target = null
    }

    private fun overTarget(x: Float, y: Float): Boolean {
        val m = resources.displayMetrics
        val cx = m.widthPixels / 2f
        val cy = m.heightPixels - dp(72f) - dp(30f)
        return hypot(x - cx, y - cy) < dp(64f)
    }

    // ---- panel: Bơ's small chat, or the long-press menu
    private fun card(): LinearLayout = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL
        setPadding(dp(16f), dp(14f), dp(16f), dp(14f))
        val night = (resources.configuration.uiMode and android.content.res.Configuration.UI_MODE_NIGHT_MASK) == android.content.res.Configuration.UI_MODE_NIGHT_YES
        background = GradientDrawable().apply {
            cornerRadius = dp(24f).toFloat()
            setColor(if (night) 0xFF1E1726.toInt() else 0xFFFFFDF9.toInt())
            setStroke(dp(1f), if (night) 0xFF342842.toInt() else 0xFFF3E6DC.toInt())
        }
        elevation = dp(8f).toFloat()
    }

    private fun ink() = getColor(R.color.lima_w_ink)

    private fun text(s: String, size: Float, bold: Boolean = false, color: Int = ink()) = TextView(this).apply {
        text = s
        textSize = size
        setTextColor(color)
        if (bold) setTypeface(typeface, android.graphics.Typeface.BOLD)
    }

    private fun button(label: String, primary: Boolean, onTap: () -> Unit) = text(label, 14f, true, if (primary) Color.WHITE else ink()).apply {
        gravity = Gravity.CENTER
        minHeight = dp(40f)
        setPadding(dp(14f), 0, dp(14f), 0)
        background = if (primary) resources.getDrawable(R.drawable.lima_w_sunrise, theme) else resources.getDrawable(R.drawable.lima_w_chip, theme)
        setOnClickListener { onTap() }
    }

    private fun spaced(v: View, top: Int) = LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT).also {
        it.topMargin = dp(top.toFloat())
    }.let { v to it }

    private fun panelParams(width: Int, flags: Int) = overlayParams(width, WindowManager.LayoutParams.WRAP_CONTENT, flags).apply {
        x = ((resources.displayMetrics.widthPixels - width) / 2).coerceAtLeast(0)
    }

    private fun showPanelView(content: View, lp: WindowManager.LayoutParams) {
        closePanel()
        content.setOnTouchListener { _, e ->
            if (e.actionMasked == MotionEvent.ACTION_OUTSIDE) {
                outsideAt = SystemClock.uptimeMillis()
                main.post { if (panel === content) closePanel() }
            }
            false
        }
        runCatching { wm.addView(content, lp) }.onSuccess { panel = content }
    }

    private fun togglePanel() {
        if (panel != null) return closePanel()
        // A tap on Bơ is also a tap "outside" the open panel: that one only closes it.
        if (SystemClock.uptimeMillis() - outsideAt < 600) return
        showChat()
    }

    /** The chat near the top of the screen (the keyboard takes the bottom). It takes focus so the owner can type. */
    private fun showChat() {
        closePanel()
        main.removeCallbacks(forgetChat)
        val m = resources.displayMetrics
        val view = chat ?: BoChatView(this, chatHost, (m.heightPixels * 0.52f).toInt()).also {
            chat = it
            chatSecure = false
        }
        val secure = if (chatSecure) WindowManager.LayoutParams.FLAG_SECURE else 0
        val lp = panelParams(
            minOf(dp(340f), m.widthPixels - dp(24f)),
            WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or WindowManager.LayoutParams.FLAG_WATCH_OUTSIDE_TOUCH or secure,
        )
        lp.y = dp(40f)
        lp.softInputMode = WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE
        showPanelView(view, lp)
    }

    private val chatHost = object : BoChatHost {
        override fun close() {
            main.post { dropChat() } // not while the window is still handling the tap / Back key
        }

        override fun open(route: String) {
            closePanel()
            runCatching { startActivity(BoLinks.intent(this@BoBubbleService, route)) }
        }

        override fun dial(phone: String) {
            closePanel()
            runCatching { startActivity(BoChatView.dialIntent(phone)) }
        }

        override fun listen() {
            closePanel() // the recogniser's own sheet must be on top
            val i = Intent(this@BoBubbleService, BoVoiceActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)
            runCatching { startActivity(i) }.onFailure { showChat() }
        }

        override fun secure(on: Boolean) {
            chatSecure = on
            val v = panel ?: return
            if (v !== chat) return
            val lp = v.layoutParams as? WindowManager.LayoutParams ?: return
            lp.flags = if (on) lp.flags or WindowManager.LayoutParams.FLAG_SECURE else lp.flags and WindowManager.LayoutParams.FLAG_SECURE.inv()
            runCatching { wm.updateViewLayout(v, lp) }
        }

        override fun replied() {
            bubble?.hop()
        }
    }

    /** From [BoVoiceActivity]: back to the chat, with what was said (null = nothing). */
    fun onVoice(text: String?) {
        main.post {
            if (chat == null) return@post // locked or turned off meanwhile
            showChat()
            if (text != null) chat?.heard(text)
        }
    }

    private fun dropChat() {
        if (panel != null && panel === chat) closePanel()
        main.removeCallbacks(forgetChat)
        chat?.release()
        chat = null
        chatSecure = false
    }

    private fun showMenu() {
        val c = card()
        c.addView(text("Bơ nổi", 15f, true))
        val items = listOf(
            "Ẩn 1 giờ" to { BoBubble.hideUntil(this, System.currentTimeMillis() + 60 * 60 * 1000L) },
            "Ẩn đến mai" to { BoBubble.hideUntil(this, BoBubble.tomorrowMorning()) },
            "Tắt Bơ nổi" to { BoBubble.setEnabled(this, false) },
        )
        for ((i, item) in items.withIndex()) {
            val (bt, lp) = spaced(button(item.first, false) {
                closePanel()
                item.second()
            }, if (i == 0) 10 else 6)
            c.addView(bt, lp)
        }
        val lp = panelParams(dp(300f), WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_WATCH_OUTSIDE_TOUCH)
        val y = rootLp?.y ?: return
        lp.y = (y + dp(72f)).coerceAtMost(resources.displayMetrics.heightPixels - dp(320f)).coerceAtLeast(dp(24f))
        showPanelView(c, lp)
    }

    private fun closePanel() {
        val p = panel ?: return
        panel = null
        runCatching { wm.removeViewImmediate(p) }
        // A chat put aside is kept for 2 minutes at most.
        if (p === chat) main.postDelayed(forgetChat, 2 * 60 * 1000L)
    }

    override fun onDestroy() {
        dropChat()
        closePanel()
        main.removeCallbacksAndMessages(null)
        hideTarget()
        root?.let { runCatching { wm.removeView(it) } }
        runCatching { unregisterReceiver(screen) }
        if (Build.VERSION.SDK_INT >= 35) recordingCb?.let { runCatching { wm.removeScreenRecordingCallback(it) } }
        bubble?.running = false
        root = null
        bubble = null
        BoBubble.service = null
        super.onDestroy()
    }
}

/**
 * Bơ drawn live: the eyeless body frame (scripts/gen-bo-frames.py) breathing (squash / stretch on the feet), eyes that
 * blink every ~3 s and follow the drag direction, and a happy hop. ~20 frames per second only while visible.
 */
class BoBubbleView(ctx: Context) : View(ctx) {
    private var accent = "sunrise"
    private var body: Bitmap = BitmapFactory.decodeResource(resources, BoArt.body(accent))
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
    private val eye = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = 0xFF2A2238.toInt() }
    private val shine = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.WHITE }
    private val lid = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = 0xFF2A2238.toInt()
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.ROUND
    }
    private var lookX = 0f
    private var lookY = 0f
    private var hopUntil = 0L
    private val start = SystemClock.uptimeMillis()
    private val rect = RectF()

    var running = false
        set(v) {
            field = v
            if (v) invalidate()
        }

    init {
        contentDescription = "Bơ"
    }

    fun setAccent(a: String) {
        if (a == accent) return
        accent = a
        body = BitmapFactory.decodeResource(resources, BoArt.body(a))
        invalidate()
    }

    /** Eyes follow the drag direction (max ~2 units of the 120-unit art). */
    fun look(dx: Float, dy: Float) {
        val d = hypot(dx, dy)
        if (d < 1f) {
            lookX = 0f
            lookY = 0f
        } else {
            lookX = dx / d * 2.2f
            lookY = dy / d * 2.2f
        }
        invalidate()
    }

    fun hop() {
        hopUntil = SystemClock.uptimeMillis() + 520
        invalidate()
    }

    override fun onDraw(c: Canvas) {
        val now = SystemClock.uptimeMillis()
        val t = (now - start) / 1000f
        val w = width.toFloat()
        val h = height.toFloat()
        val u = w / 120f // art units -> px (the art is 120 x 120)
        // Breathing: a slow squash / stretch with the feet as pivot.
        val breathe = sin(t * 2.4f) * 0.025f
        var sx = 1f + breathe
        var sy = 1f - breathe
        var lift = 0f
        if (now < hopUntil) {
            val p = 1f - (hopUntil - now) / 520f
            lift = sin(p * Math.PI.toFloat()) * 12f * u
            if (p < 0.15f || p > 0.85f) {
                sx = 1.06f
                sy = 0.94f
            }
        }
        c.save()
        c.translate(0f, -lift)
        c.scale(sx, sy, w / 2f, 104f * u)
        rect.set(0f, 0f, w, h)
        c.drawBitmap(body, null, rect, paint)
        // Blink ~140 ms every 3.2 s.
        val blink = (t % 3.2f) < 0.14f
        for (cx in floatArrayOf(49f, 71f)) {
            val x = (cx + lookX) * u
            val y = (68f + lookY) * u
            if (blink) {
                lid.strokeWidth = 2.6f * u
                c.drawLine(x - 4.6f * u, y + 0.5f * u, x + 4.6f * u, y + 0.5f * u, lid)
            } else {
                rect.set(x - 4.6f * u, y - 6f * u, x + 4.6f * u, y + 6f * u)
                c.drawOval(rect, eye)
                c.drawCircle(x + 1.0f * u, y - 2.3f * u, 1.7f * u, shine)
            }
        }
        c.restore()
        if (running && isShown) postInvalidateDelayed(50)
    }
}

/** Quick Settings tile "Bơ nổi": one tap on / off. Exported only for the system (BIND_QUICK_SETTINGS_TILE). */
class BoBubbleTileService : TileService() {
    override fun onStartListening() {
        val t = qsTile ?: return
        t.state = if (BoBubble.enabled(this)) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
        t.label = "Bơ nổi"
        t.updateTile()
    }

    override fun onClick() {
        if (!BoBubble.permission(this)) {
            // Needs "Hiển thị trên ứng dụng khác" first: open LiMa's Bơ settings (explains and asks).
            val i = Intent(this, MainActivity::class.java).putExtra(WidgetStore.ROUTE, "/settings/bo")
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            if (Build.VERSION.SDK_INT >= 34) {
                startActivityAndCollapse(PendingIntent.getActivity(this, 8193, i, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT))
            } else {
                @Suppress("DEPRECATION")
                startActivityAndCollapse(i)
            }
            return
        }
        BoBubble.setEnabled(this, !BoBubble.enabled(this))
        onStartListening()
    }
}

/** Boot / update: bring the bubble back when it was on. "Tắt" from the notification. LiMa only (exported=false). */
class BoBubbleReceiver : BroadcastReceiver() {
    override fun onReceive(ctx: Context, intent: Intent) {
        when (intent.action) {
            ACTION_OFF -> BoBubble.setEnabled(ctx, false)
            Intent.ACTION_BOOT_COMPLETED, Intent.ACTION_MY_PACKAGE_REPLACED -> {
                if (BoBubble.enabled(ctx) || BoStore.widgetIds(ctx).isNotEmpty()) BoWorker.schedule(ctx)
                BoBubble.ensure(ctx)
                BoBubble.publishShortcut(ctx)
            }
        }
    }

    companion object {
        const val ACTION_OFF = "vn.lima.app.BO_BUBBLE_OFF"
    }
}

/**
 * "Bật/Tắt Bơ nổi" from the launcher shortcut and from the Bơ widget's long-press menu ("Cài đặt tiện ích", Android
 * 12+ reconfigure). Exported because the launcher starts it; it never changes anything without the owner tapping the
 * dialog. As a widget configuration screen it always returns OK so placing the widget is never blocked.
 */
class BoToggleActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val widgetId = intent?.getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, AppWidgetManager.INVALID_APPWIDGET_ID) ?: AppWidgetManager.INVALID_APPWIDGET_ID
        if (widgetId != AppWidgetManager.INVALID_APPWIDGET_ID) setResult(RESULT_OK, Intent().putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, widgetId))
        val on = BoBubble.enabled(this)
        val hasPermission = BoBubble.permission(this)
        val msg = when {
            on -> "Bơ đang nổi trên màn hình. Tắt để ẩn Bơ khỏi các ứng dụng khác."
            hasPermission -> "Bơ sẽ nổi trên màn hình, kéo đi đâu cũng được.\nKéo vào dấu × để ẩn."
            else -> "Bơ cần quyền Hiển thị trên ứng dụng khác.\nMở cài đặt Bơ trong LiMa để bật."
        }
        val dialog = AlertDialog.Builder(this, android.R.style.Theme_DeviceDefault_Dialog_Alert)
            .setTitle("Bơ nổi trên màn hình")
            .setMessage(msg)
            .setNegativeButton("Đóng", null)
            .setPositiveButton(if (on) "Tắt Bơ nổi" else if (hasPermission) "Bật Bơ nổi" else "Mở cài đặt") { _, _ ->
                if (on || hasPermission) {
                    BoBubble.setEnabled(this, !on)
                    Toast.makeText(this, if (on) "Đã tắt Bơ nổi" else "Đã bật Bơ nổi", Toast.LENGTH_SHORT).show()
                } else {
                    startActivity(
                        Intent(this, MainActivity::class.java).putExtra(WidgetStore.ROUTE, "/settings/bo")
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP),
                    )
                }
            }
            .create()
        dialog.setOnDismissListener { finish() }
        dialog.show()
    }
}

