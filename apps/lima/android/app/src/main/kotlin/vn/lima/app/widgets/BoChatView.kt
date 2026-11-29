package vn.lima.app.widgets

import android.annotation.SuppressLint
import android.content.Context
import android.content.Intent
import android.content.res.ColorStateList
import android.content.res.Configuration
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.speech.RecognizerIntent
import android.text.InputFilter
import android.text.InputType
import android.util.TypedValue
import android.view.ContextThemeWrapper
import android.view.Gravity
import android.view.KeyEvent
import android.view.View
import android.view.ViewGroup
import android.view.inputmethod.EditorInfo
import android.widget.EditText
import android.widget.ImageButton
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import vn.lima.app.R

/** What a chat surface (the bubble's panel, the widget dialog) does for the chat. */
interface BoChatHost {
    fun close()

    /** A screen or app the owner asked for ([route] as in [BoLinks.intent]). */
    fun open(route: String)

    fun dial(phone: String)

    /** Run the system speech recogniser; the text comes back through [BoChatView.heard]. */
    fun listen()

    /** "Tâm sự": keep the surface out of screenshots and screen recordings. */
    fun secure(on: Boolean)

    fun replied() {}
}

/**
 * Bơ's small chat, shared by the floating bubble and the widget dialog. Shows only what the widget already shows
 * (nothing while it is hidden) plus the answers to what the owner just typed or tapped. Nothing is stored: the
 * conversation disappears with the view.
 */
@SuppressLint("ViewConstructor")
class BoChatView(base: Context, private val host: BoChatHost, private val maxHeightPx: Int) :
    LinearLayout(themed(base)) {
    private val engine = BoChatEngine(base)
    private var vent = false
    private var busy = false
    private var accent = "sunrise"

    private val face = ImageView(context)
    private val subtitle = text("", 13f, color = muted())
    private val talk = column()
    private val chips = FlowLayout(context, dp(6f))
    private val scroll = ScrollView(context)
    private val inputRow = LinearLayout(context)
    private val input = EditText(context)

    init {
        orientation = VERTICAL
        setPadding(dp(14f), dp(10f), dp(14f), dp(10f))
        background = shape(R.color.lima_w_bg, 24f, R.color.lima_w_border)
        elevation = dp(8f).toFloat()
        isClickable = true // taps on the card never fall through to the "tap outside" area
        isFocusableInTouchMode = true
        filterTouchesWhenObscured = true // a covering window can never make the owner confirm something

        val header = LinearLayout(context).apply { gravity = Gravity.CENTER_VERTICAL }
        header.addView(face, LayoutParams(dp(44f), dp(44f)))
        val name = column().apply {
            setPadding(dp(10f), 0, 0, 0)
            addView(text("Bơ", 16f, true))
            addView(subtitle)
        }
        header.addView(name, LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f))
        header.addView(text("×", 24f, color = muted()).apply {
            gravity = Gravity.CENTER
            contentDescription = "Đóng"
            tooltipText = "Đóng"
            setOnClickListener { host.close() }
        }, LayoutParams(dp(44f), dp(44f)))
        addView(header)

        val body = column()
        body.addView(talk)
        body.addView(chips, spaced(10))
        scroll.addView(body)
        // Weight 1 with wrap height: when the card is taller than allowed, only the conversation shrinks and scrolls.
        addView(scroll, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT, 1f).also { it.topMargin = dp(6f) })

        input.apply {
            hint = "Nhập lời nhắn"
            textSize = 15f
            setTextColor(ink())
            setHintTextColor(muted())
            background = shape(R.color.lima_w_soft, 20f)
            setPadding(dp(14f), dp(9f), dp(14f), dp(9f))
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_CAP_SENTENCES
            setHorizontallyScrolling(false)
            maxLines = 3
            imeOptions = EditorInfo.IME_ACTION_SEND or EditorInfo.IME_FLAG_NO_EXTRACT_UI or EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING
            filters = arrayOf(InputFilter.LengthFilter(4000))
            importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO
            isSaveEnabled = false
            setOnEditorActionListener { _, id, _ ->
                if (id == EditorInfo.IME_ACTION_SEND) submit()
                id == EditorInfo.IME_ACTION_SEND
            }
        }
        inputRow.gravity = Gravity.CENTER_VERTICAL
        inputRow.addView(input, LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f))
        if (canListen(base)) {
            inputRow.addView(ImageButton(context).apply {
                setImageResource(R.drawable.lima_w_ic_mic)
                imageTintList = ColorStateList.valueOf(ink())
                background = shape(R.color.lima_w_soft, 22f)
                contentDescription = "Nói thay vì gõ"
                tooltipText = "Nói thay vì gõ"
                setOnClickListener { if (!busy) host.listen() }
            }, LayoutParams(dp(44f), dp(44f)).also { it.marginStart = dp(6f) })
        }
        inputRow.addView(button("Gửi", true) { submit() }, LayoutParams(LayoutParams.WRAP_CONTENT, dp(44f)).also { it.marginStart = dp(6f) })
        addView(inputRow, spaced(8))

        addView(text("Mở LiMa", 13f, true, muted()).apply {
            gravity = Gravity.CENTER
            minHeight = dp(34f)
            setOnClickListener { host.open("/bo") }
        }, spaced(2))

        greet()
    }

    /** The opening state: what the widget shows now; while details are hidden just an invitation to chat. */
    private fun greet() {
        val v = BoStore.view(context)
        accent = v.accent
        mood(v.state)
        say((if (v.hidden) listOf("Bơ đây!", "Bạn nhắn cho mình nha.") else v.lines).map { BoChatBlock(it) })
        showChips(emptyList())
    }

    fun release() = engine.close()

    /** Text from the speech recogniser: sent like a typed line. */
    fun heard(text: String) {
        val t = text.trim().take(4000)
        if (t.isNotEmpty()) send(t)
    }

    private fun submit() {
        val t = input.text.toString().trim()
        if (t.isNotEmpty()) send(t)
    }

    private fun send(t: String) {
        if (busy) return
        input.text.clear()
        mine(t)
        ask("send", mapOf("text" to t, "vent" to vent), unsent = t)
    }

    /** "Hôm nay có gì?" */
    fun today() {
        if (busy) return
        if (vent) setVent(false)
        mine("Hôm nay có gì?")
        ask("today", emptyMap())
    }

    private fun ask(method: String, args: Map<String, Any?>, unsent: String? = null) {
        busy = true
        chips.removeAllViews()
        mood("thinking")
        subtitle("Bơ đang nghĩ")
        engine.call(method, args) { answer ->
            busy = false
            subtitle(if (vent) "Đang tâm sự" else "")
                val a = answer ?: BoChatAnswer("error", "concerned", "life", listOf(BoChatBlock("Bơ chưa trả lời được lúc này.")), emptyList())
            // An unsent message goes back into the box, ready to try again.
            if (unsent != null && a.kind != "reply" && a.kind != "crisis" && input.text.isEmpty()) input.setText(unsent)
            accent = if (a.domain == "money") "emerald" else "sunrise"
            mood(a.state)
            if (a.kind == "crisis") host.secure(true)
            say(a.blocks, card = a.kind == "crisis")
            showChips(a.chips)
            // A quick reply was recorded: refresh the widget so it stops asking.
            if (method == "act" && a.kind == "reply" && a.chips.none { it.confirmed }) {
                BoStore.mutate(context) { it.put("chips", org.json.JSONArray()) }
                BoStore.refreshAll(context)
                BoWorker.runNow(context)
            }
            host.replied()
        }
    }

    private fun tap(c: BoChatChip) {
        if (busy) return
        when (c.kind) {
            "today" -> today()
            "open" -> host.open(c.route)
            "vent" -> setVent(true)
            "exit_vent" -> setVent(false)
            "prefill" -> {
                input.setText(c.text)
                input.setSelection(input.text.length)
                input.requestFocus()
            }
            "dismiss" -> {
                say(listOf(BoChatBlock("Ok nha, Bơ ở đây khi bạn cần.")))
                mood("idle")
                showChips(emptyList())
            }
            "act" -> {
                mine(c.label)
                ask("act", mapOf("action" to c.action, "domain" to c.domain, "label" to c.label, "ask" to c.ask, "confirmed" to c.confirmed))
            }
        }
    }

    /** Switching modes starts a clean conversation: vented words never stay on screen in the normal chat. */
    private fun setVent(on: Boolean) {
        vent = on
        host.secure(on)
        talk.removeAllViews()
        subtitle(if (on) "Đang tâm sự" else "")
        mood(if (on) "listening" else "idle")
        say(
            if (on) listOf(BoChatBlock("Mình đang nghe nè."), BoChatBlock("Bơ không lưu nguyên văn lời bạn kể."))
            else listOf(BoChatBlock("Bơ ở đây nè.")),
        )
        showChips(emptyList())
    }

    private fun showChips(answer: List<BoChatChip>) {
        chips.removeAllViews()
        // A pending question ("Có" / "Thôi") stands alone.
        val own = if (answer.any { it.confirmed }) emptyList()
        else BoChatModel.startChips(BoStore.view(context), vent, BoLinks.momaInstalled(context))
        for (c in (answer + own).distinctBy { it.label }) chips.addView(button(c.label, c.confirmed) { tap(c) })
    }

    private fun subtitle(s: String) {
        subtitle.text = s
        subtitle.visibility = if (s.isEmpty()) View.GONE else View.VISIBLE
    }

    private fun mood(state: String) {
        subtitle.visibility = if (subtitle.text.isEmpty()) View.GONE else View.VISIBLE
        face.setImageResource(BoArt.still(state, accent))
        face.contentDescription = "Bơ"
        face.animate().cancel()
        face.scaleX = 0.85f
        face.scaleY = 0.85f
        face.animate().scaleX(1f).scaleY(1f).setDuration(220).start()
    }

    /** The owner's line, on the right. */
    private fun mine(s: String) {
        val t = text(s, 14f, color = ink()).apply {
            background = shape(R.color.lima_w_track, 16f)
            setPadding(dp(12f), dp(8f), dp(12f), dp(8f))
        }
        append(t, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT).also {
            it.gravity = Gravity.END
            it.marginStart = dp(40f)
        })
    }

    /** Bơ's bubble: one fact per line; [card] = the fixed crisis card (call buttons included). */
    private fun say(blocks: List<BoChatBlock>, card: Boolean = false) {
        val b = column().apply {
            background = shape(R.color.lima_w_soft, 16f, if (card) R.color.lima_w_primary else null)
            setPadding(dp(12f), dp(8f), dp(12f), dp(8f))
        }
        for (block in blocks) {
            if (block.phone.isNotEmpty()) b.addView(button(block.text, true) { host.dial(block.phone) }, spaced(6))
            else b.addView(text(block.text, 14f, block.strong), spaced(1))
        }
        append(b, LayoutParams(if (card) LayoutParams.MATCH_PARENT else LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT).also {
            if (!card) it.marginEnd = dp(24f)
        })
        // Show the start of a long answer (the card's 115 button first).
        scroll.post { scroll.smoothScrollTo(0, b.top) }
    }

    private fun append(v: View, lp: LayoutParams) {
        lp.topMargin = dp(6f)
        talk.addView(v, lp)
        while (talk.childCount > 20) talk.removeViewAt(0)
        scroll.post { scroll.smoothScrollTo(0, v.top) }
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val given = MeasureSpec.getSize(heightMeasureSpec)
        val max = if (MeasureSpec.getMode(heightMeasureSpec) == MeasureSpec.UNSPECIFIED) maxHeightPx else minOf(given, maxHeightPx)
        super.onMeasure(widthMeasureSpec, MeasureSpec.makeMeasureSpec(max, MeasureSpec.AT_MOST))
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (event.keyCode != KeyEvent.KEYCODE_BACK) return super.dispatchKeyEvent(event)
        if (event.action == KeyEvent.ACTION_UP) host.close()
        return true
    }

    private fun dp(v: Float) = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v, resources.displayMetrics).toInt()
    private fun ink() = context.getColor(R.color.lima_w_ink)
    private fun muted() = context.getColor(R.color.lima_w_muted)
    private fun column() = LinearLayout(context).apply { orientation = VERTICAL }
    private fun spaced(top: Int) = LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT).also { it.topMargin = dp(top.toFloat()) }

    private fun shape(color: Int, radius: Float, stroke: Int? = null) = GradientDrawable().apply {
        cornerRadius = dp(radius).toFloat()
        setColor(context.getColor(color))
        if (stroke != null) setStroke(dp(1f), context.getColor(stroke))
    }

    private fun text(s: String, size: Float, bold: Boolean = false, color: Int = ink()) = TextView(context).apply {
        text = s
        textSize = size
        setTextColor(color)
        if (bold) setTypeface(typeface, Typeface.BOLD)
    }

    private fun button(label: String, primary: Boolean, onTap: () -> Unit) = text(label, 14f, true, if (primary) context.getColor(R.color.lima_w_on_accent) else ink()).apply {
        gravity = Gravity.CENTER
        minHeight = dp(40f)
        setPadding(dp(14f), dp(6f), dp(14f), dp(6f))
        background = if (primary) context.getDrawable(R.drawable.lima_w_sunrise) else context.getDrawable(R.drawable.lima_w_chip)
        setOnClickListener { onTap() }
    }

    companion object {
        /** A service has no theme of its own: the text field needs one. */
        private fun themed(base: Context): Context {
            val night = (base.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES
            return ContextThemeWrapper(base, if (night) android.R.style.Theme_DeviceDefault else android.R.style.Theme_DeviceDefault_Light)
        }

        fun speechIntent(): Intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH)
            .putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            .putExtra(RecognizerIntent.EXTRA_LANGUAGE, "vi-VN")
            .putExtra(RecognizerIntent.EXTRA_PROMPT, "Nói với Bơ")
            .putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)

        /** No recogniser on the phone: no mic button. */
        fun canListen(ctx: Context) = speechIntent().resolveActivity(ctx.packageManager) != null

        fun spoken(data: Intent?): String? = data?.getStringArrayListExtra(RecognizerIntent.EXTRA_RESULTS)?.firstOrNull()

        fun dialIntent(phone: String): Intent =
            Intent(Intent.ACTION_DIAL, android.net.Uri.fromParts("tel", phone, null)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
    }
}

/** Chips side by side, wrapping to the next row: a label is never cut. */
class FlowLayout(ctx: Context, private val gap: Int) : ViewGroup(ctx) {
    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val width = MeasureSpec.getSize(widthMeasureSpec)
        val childW = MeasureSpec.makeMeasureSpec(width, MeasureSpec.AT_MOST)
        val childH = MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED)
        for (i in 0 until childCount) getChildAt(i).measure(childW, childH)
        setMeasuredDimension(width, place(width, false))
    }

    override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) {
        place(r - l, true)
    }

    /** Returns the total height. */
    private fun place(width: Int, apply: Boolean): Int {
        var x = 0
        var y = 0
        var row = 0
        for (i in 0 until childCount) {
            val c = getChildAt(i)
            if (x > 0 && x + c.measuredWidth > width) {
                x = 0
                y += row + gap
                row = 0
            }
            if (apply) c.layout(x, y, x + c.measuredWidth, y + c.measuredHeight)
            x += c.measuredWidth + gap
            row = maxOf(row, c.measuredHeight)
        }
        return y + row
    }
}
