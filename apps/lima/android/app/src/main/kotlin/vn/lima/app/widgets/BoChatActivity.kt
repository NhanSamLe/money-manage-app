package vn.lima.app.widgets

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.view.Gravity
import android.view.ViewGroup
import android.view.WindowInsets
import android.view.WindowManager
import android.widget.FrameLayout

/**
 * Bơ's small chat over the current screen, opened by the Bơ widget (card and "Nhắn cho Bơ"). A separate translucent
 * dialog, never MainActivity: it has no route into LiMa's data, shows only what the widget shows plus the answers to
 * what the owner just asked, and says "Mở LiMa" while the app lock or "Ẩn chi tiết" hides the widget. Not exported
 * (only LiMa's own immutable PendingIntents reach it), not in recents, closed as soon as it leaves the screen, and
 * never drawn over the lock screen.
 */
class BoChatActivity : Activity(), BoChatHost {
    private lateinit var chat: BoChatView

    /** The recogniser or the dialer is in front: keep the conversation until the owner comes back. */
    private var away = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val margin = (12 * resources.displayMetrics.density).toInt()
        chat = BoChatView(this, this, (resources.displayMetrics.heightPixels * 0.8f).toInt())
        val root = FrameLayout(this).apply {
            setPadding(margin, margin, margin, margin)
            setOnClickListener { finish() } // a tap outside the card closes
            addView(chat, FrameLayout.LayoutParams(FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.WRAP_CONTENT, Gravity.BOTTOM))
        }
        if (Build.VERSION.SDK_INT >= 30) {
            window.setDecorFitsSystemWindows(false)
            root.setOnApplyWindowInsetsListener { v, insets ->
                // Stay above the keyboard and the system bars.
                val s = insets.getInsets(WindowInsets.Type.systemBars() or WindowInsets.Type.ime() or WindowInsets.Type.displayCutout())
                v.setPadding(margin + s.left, margin + s.top, margin + s.right, margin + s.bottom)
                insets
            }
        }
        setContentView(root, ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        chat.requestFocus()
        if (savedInstanceState == null) autoToday(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        autoToday(intent)
    }

    private fun autoToday(i: Intent?) {
        if (i?.getBooleanExtra(TODAY, false) == true) chat.today()
    }

    override fun onResume() {
        super.onResume()
        away = false
    }

    override fun onStop() {
        super.onStop()
        if (!away && !isChangingConfigurations) finish()
    }

    override fun onDestroy() {
        chat.release()
        super.onDestroy()
    }

    override fun close() = finish()

    override fun open(route: String) {
        runCatching { startActivity(BoLinks.intent(this, route)) }
        finish()
    }

    override fun dial(phone: String) {
        away = true
        runCatching { startActivity(BoChatView.dialIntent(phone)) }.onFailure { away = false }
    }

    override fun listen() {
        away = true
        try {
            @Suppress("DEPRECATION")
            startActivityForResult(BoChatView.speechIntent(), REQ_SPEECH)
        } catch (_: Exception) {
            away = false
        }
    }

    override fun secure(on: Boolean) {
        if (on) window.addFlags(WindowManager.LayoutParams.FLAG_SECURE) else window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
    }

    @Deprecated("speech result")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == REQ_SPEECH && resultCode == RESULT_OK) BoChatView.spoken(data)?.let { chat.heard(it) }
    }

    companion object {
        /** Boolean extra: answer "Hôm nay có gì?" right away (a widget quick reply that continues in the chat). */
        const val TODAY = "today"
        private const val REQ_SPEECH = 7611

        fun intent(ctx: Context, today: Boolean = false): Intent = Intent(ctx, BoChatActivity::class.java).putExtra(TODAY, today)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
    }
}

/**
 * The speech recogniser for the floating bubble (an overlay cannot receive an activity result): no screen of its own,
 * hands the text back to the bubble's chat. Not exported; started only by LiMa's bubble service.
 */
class BoVoiceActivity : Activity() {
    private var delivered = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (savedInstanceState != null) return
        try {
            @Suppress("DEPRECATION")
            startActivityForResult(BoChatView.speechIntent(), REQ)
        } catch (_: Exception) {
            finish()
        }
    }

    @Deprecated("speech result")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
        deliver(if (requestCode == REQ && resultCode == RESULT_OK) BoChatView.spoken(data) else null)
        finish()
    }

    override fun onDestroy() {
        if (isFinishing) deliver(null)
        super.onDestroy()
    }

    private fun deliver(text: String?) {
        if (delivered) return
        delivered = true
        BoBubble.service?.onVoice(text)
    }

    private companion object {
        const val REQ = 7612
    }
}
