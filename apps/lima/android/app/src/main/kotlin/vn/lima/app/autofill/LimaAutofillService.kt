package vn.lima.app.autofill

import android.app.PendingIntent
import android.content.Intent
import android.os.Build
import android.os.CancellationSignal
import android.service.autofill.AutofillService
import android.service.autofill.FillCallback
import android.service.autofill.FillRequest
import android.service.autofill.SaveCallback
import android.service.autofill.SaveRequest
import android.widget.inline.InlinePresentationSpec

/**
 * "Két mật khẩu" as the Android autofill service (docs/security/vault-autofill.md).
 *
 * Fill: parse the screen → resolve the target (app = package + signing certificate; web = registrable domain, only
 * from a verified browser) → locked: one "Mở két" entry (authentication) → open: at most 5 logins for exactly that
 * target. Save: capture username + password → LiMa's own confirm screen ([VaultSaveActivity]) → sealed with the data
 * key → offline copy, uploaded by the app as ciphertext. Nothing is logged; plaintext never leaves memory.
 */
class LimaAutofillService : AutofillService() {
    override fun onFillRequest(request: FillRequest, cancellationSignal: CancellationSignal, callback: FillCallback) {
        try {
            val ctxs = request.fillContexts
            val form = StructureParser.parse(ctxs[ctxs.size - 1].structure)
            if (!form.isLogin || !VaultStore.hasVault(this)) return callback.onSuccess(null)
            val target = Targets.resolve(this, form) ?: return callback.onSuccess(null)
            val allowSave = target.key !in VaultStore.never(this)
            val specs = inlineSpecs(request)
            val items = VaultSession.items()
            if (items == null) return callback.onSuccess(FillBuilder.lockedResponse(this, form, target, specs, allowSave))
            val matched = TargetMatcher.select(items, target)
            callback.onSuccess(FillBuilder.openResponse(this, form, matched, specs, allowSave))
        } catch (_: Exception) {
            callback.onSuccess(null) // never crash the client app; nothing logged
        }
    }

    private fun inlineSpecs(request: FillRequest): List<InlinePresentationSpec>? =
        if (Build.VERSION.SDK_INT >= 30) request.inlineSuggestionsRequest?.inlinePresentationSpecs else null

    override fun onSaveRequest(request: SaveRequest, callback: SaveCallback) {
        try {
            var user: String? = null
            var pass: String? = null
            var last: ParsedForm? = null
            for (c in request.fillContexts) {
                val f = StructureParser.parse(c.structure)
                if (f.usernameValue != null) user = f.usernameValue
                if (f.passwordValue != null) pass = f.passwordValue
                last = f
            }
            val form = last ?: return callback.onSuccess()
            val password = pass ?: return callback.onSuccess()
            val target = Targets.resolve(this, form) ?: return callback.onSuccess()
            if (target.key in VaultStore.never(this) || !VaultStore.hasVault(this)) return callback.onSuccess()
            val cert = (target as? Target.App)?.let { Targets.currentCert(packageManager, it.pkg) }
            val token = PendingSaves.put(PendingSaves.Save(user ?: "", password, target, cert))
            val i = Intent(this, VaultSaveActivity::class.java).putExtra(FillBuilder.EXTRA_SAVE, token)
            if (Build.VERSION.SDK_INT >= 28) {
                val pi = PendingIntent.getActivity(this, token.hashCode(), i, PendingIntent.FLAG_CANCEL_CURRENT or PendingIntent.FLAG_IMMUTABLE)
                callback.onSuccess(pi.intentSender)
            } else {
                startActivity(i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                callback.onSuccess()
            }
        } catch (_: Exception) {
            callback.onSuccess()
        }
    }
}

/** Captured credentials waiting for the owner's answer: memory only, keyed by a random token, gone after 5 min. */
object PendingSaves {
    data class Save(val username: String, val password: String, val target: Target, val cert: String?, val at: Long = System.currentTimeMillis())

    private val map = HashMap<String, Save>()
    private val rng = java.security.SecureRandom()

    @Synchronized
    fun put(s: Save): String {
        val now = System.currentTimeMillis()
        map.entries.removeAll { now - it.value.at > 5 * 60_000 }
        val token = ByteArray(16).also { rng.nextBytes(it) }.joinToString("") { "%02x".format(it) }
        map[token] = s
        return token
    }

    @Synchronized
    fun take(token: String?): Save? = token?.let { map.remove(it) }?.takeIf { System.currentTimeMillis() - it.at <= 5 * 60_000 }

    @Synchronized
    fun peek(token: String?): Save? = token?.let { map[it] }
}
