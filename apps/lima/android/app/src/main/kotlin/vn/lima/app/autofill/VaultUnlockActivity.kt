package vn.lima.app.autofill

import android.app.Activity
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.view.autofill.AutofillId
import android.view.autofill.AutofillManager
import android.widget.Toast
import android.widget.inline.InlinePresentationSpec
import androidx.fragment.app.FragmentActivity

/**
 * Opened by the system when the owner taps "LiMa - Mở két để điền" (not exported; reached only through LiMa's own
 * immutable PendingIntent). After unlock it returns the matching logins for exactly the target that asked; the owner
 * still taps one of them to fill. FLAG_SECURE: no screenshots, no recents preview.
 */
class VaultUnlockActivity : FragmentActivity() {
    private var target: Target? = null
    private var userIds: List<AutofillId> = emptyList()
    private var passIds: List<AutofillId> = emptyList()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        target = TargetCodec.decode(intent.getStringExtra(FillBuilder.EXTRA_TARGET))
        userIds = ids(FillBuilder.EXTRA_USER_IDS)
        passIds = ids(FillBuilder.EXTRA_PASS_IDS)
        val t = target
        if (t == null || (userIds.isEmpty() && passIds.isEmpty())) return cancel()
        if (VaultSession.isOpen()) return deliver()

        val card = AfUi.sheet(this) { cancel() }
        card.addView(AfUi.text(this, "Mở két LiMa", 20f, bold = true))
        card.addView(AfUi.space(this, 4))
        card.addView(AfUi.text(this, "Để điền cho ${t.label}", 14f, muted = true))
        card.addView(AfUi.space(this, 24))
        val panel = UnlockPanel(this) { deliver() }
        panel.addTo(card)
        if (savedInstanceState == null && panel.bioReady()) panel.biometric()
    }

    @Suppress("DEPRECATION")
    private fun ids(key: String): List<AutofillId> =
        (if (Build.VERSION.SDK_INT >= 33) intent.getParcelableArrayListExtra(key, AutofillId::class.java) else intent.getParcelableArrayListExtra<AutofillId>(key)) ?: emptyList()

    @Suppress("DEPRECATION")
    private fun specs(): List<InlinePresentationSpec>? = if (Build.VERSION.SDK_INT >= 33) intent.getParcelableArrayListExtra(FillBuilder.EXTRA_INLINE, InlinePresentationSpec::class.java)
        else if (Build.VERSION.SDK_INT >= 30) intent.getParcelableArrayListExtra<InlinePresentationSpec>(FillBuilder.EXTRA_INLINE) else null

    private fun deliver() {
        val t = target ?: return cancel()
        val items = VaultSession.items() ?: return cancel()
        val form = ParsedForm(pkg = (t as? Target.App)?.pkg ?: "", webDomain = (t as? Target.Web)?.host, usernameIds = userIds, passwordIds = passIds, usernameValue = null, passwordValue = null)
        if (items.any { TargetMatcher.spoofed(it, t) } && TargetMatcher.select(items, t).isEmpty()) {
            Toast.makeText(this, "Chữ ký của app không khớp lúc lưu. LiMa không điền vào app giả mạo.", Toast.LENGTH_LONG).show()
            return cancel()
        }
        val matched = TargetMatcher.select(items, t)
        if (matched.isEmpty()) Toast.makeText(this, "Chưa có mật khẩu cho ${t.label}", Toast.LENGTH_SHORT).show()
        val allowSave = t.key !in VaultStore.never(this)
        val response = FillBuilder.openResponse(this, form, matched, specs(), allowSave) ?: return cancel()
        setResult(Activity.RESULT_OK, Intent().putExtra(AutofillManager.EXTRA_AUTHENTICATION_RESULT, response))
        finish()
    }

    private fun cancel() {
        setResult(Activity.RESULT_CANCELED)
        finish()
    }
}
