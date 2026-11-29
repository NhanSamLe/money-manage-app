package vn.lima.app.autofill

import android.os.Bundle
import android.view.View
import android.widget.LinearLayout
import android.widget.Toast
import androidx.fragment.app.FragmentActivity
import java.util.UUID

/**
 * LiMa's own save prompt after a sign-in: "Lưu mật khẩu cho <app / tên miền>?" with Lưu / Không / Không bao giờ.
 * Locked vault → unlock first (biometric or master password). The login is sealed with the vault data key and kept in
 * the offline copy as ciphertext ("pending"); the app uploads that ciphertext through /v1/life/vault/items.
 * Same username for the same target → "Cập nhật mật khẩu" (the existing item keeps every other field).
 */
class VaultSaveActivity : FragmentActivity() {
    private var token: String? = null
    private lateinit var card: LinearLayout

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        token = intent.getStringExtra(FillBuilder.EXTRA_SAVE)
        val s = PendingSaves.peek(token) ?: return finish()
        card = AfUi.sheet(this) { finish() }
        val update = VaultSession.items()?.let { TargetMatcher.existingFor(it, s.target, s.username) } != null
        val what = if (s.target is Target.App) "app này" else "trang này"
        card.addView(AfUi.text(this, (if (update) "Cập nhật mật khẩu cho " else "Lưu mật khẩu cho ") + s.target.label + "?", 20f, bold = true))
        card.addView(AfUi.space(this, 4))
        if (s.username.isNotBlank()) card.addView(AfUi.text(this, s.username, 14f, muted = true))
        card.addView(AfUi.text(this, "Mã hóa ngay trên máy", 13f, muted = true))
        card.addView(AfUi.space(this, 24))
        val actions = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        actions.addView(AfUi.button(this, if (update) "Cập nhật" else "Lưu", true) { save(actions) })
        actions.addView(AfUi.space(this, 8))
        actions.addView(AfUi.button(this, "Không", false) { done() })
        actions.addView(AfUi.space(this, 8))
        actions.addView(AfUi.button(this, "Không bao giờ cho $what", false) {
            VaultStore.addNever(this, s.target.key)
            done()
        })
        card.addView(actions)
    }

    private fun save(actions: View) {
        if (VaultSession.isOpen()) return persist()
        actions.visibility = View.GONE
        val panel = UnlockPanel(this) { persist() }
        panel.addTo(card)
        if (panel.bioReady()) panel.biometric()
    }

    private fun persist() {
        val s = PendingSaves.take(token) ?: return done()
        try {
            val existing = VaultSession.items()?.let { TargetMatcher.existingFor(it, s.target, s.username) }
            val (id, version, json) = if (existing != null) {
                val raw = VaultSession.rawItem(existing.id) ?: return done()
                if (existing.password == s.password) {
                    Toast.makeText(this, "Mật khẩu này đã có trong két", Toast.LENGTH_SHORT).show()
                    return done()
                }
                Triple(existing.id, raw.first, ItemCodec.updatePassword(raw.second, s.password, s.target, s.cert))
            } else {
                Triple(UUID.randomUUID().toString(), 0, ItemCodec.newItem(s.target.label, s.username, s.password, s.target, s.cert))
            }
            val sealed = VaultSession.seal(json.toString()) ?: return done()
            VaultStore.upsertPending(this, id, version, sealed)
            VaultSession.reload(this)
            Toast.makeText(this, if (existing != null) "Đã cập nhật mật khẩu trong két" else "Đã lưu vào két LiMa", Toast.LENGTH_SHORT).show()
        } catch (_: Exception) {
            Toast.makeText(this, "Chưa lưu được, hãy thử lại", Toast.LENGTH_SHORT).show()
        }
        done()
    }

    private fun done() {
        PendingSaves.take(token)
        finish()
    }
}
