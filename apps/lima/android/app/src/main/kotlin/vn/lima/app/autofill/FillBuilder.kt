package vn.lima.app.autofill

import android.annotation.SuppressLint
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.graphics.drawable.Icon
import android.os.Build
import android.service.autofill.Dataset
import android.service.autofill.FillResponse
import android.service.autofill.InlinePresentation
import android.service.autofill.SaveInfo
import android.view.autofill.AutofillId
import android.view.autofill.AutofillValue
import android.widget.RemoteViews
import android.widget.inline.InlinePresentationSpec
import androidx.annotation.RequiresApi
import androidx.autofill.inline.UiVersions
import androidx.autofill.inline.v1.InlineSuggestionUi
import vn.lima.app.MainActivity
import vn.lima.app.R

/**
 * Builds what the system shows. Every suggestion is a Dataset the owner must tap (never filled silently); each
 * Dataset only sets the form's username / password ids. Locked vault → one "Mở két LiMa" entry whose
 * authentication opens [VaultUnlockActivity]. All PendingIntents are explicit and FLAG_IMMUTABLE.
 */
object FillBuilder {
    const val EXTRA_USER_IDS = "lima.af.user_ids"
    const val EXTRA_PASS_IDS = "lima.af.pass_ids"
    const val EXTRA_TARGET = "lima.af.target"
    const val EXTRA_INLINE = "lima.af.inline"
    const val EXTRA_SAVE = "lima.af.save"

    fun presentation(ctx: Context, text: String): RemoteViews =
        RemoteViews(ctx.packageName, R.layout.lima_autofill_item).apply { setTextViewText(R.id.lima_af_text, text) }

    /** Matching logins as Datasets (max 5), or null when there are none. */
    fun datasets(ctx: Context, form: ParsedForm, items: List<Credential>, specs: List<InlinePresentationSpec>?): List<Dataset> {
        val out = ArrayList<Dataset>()
        for ((i, c) in items.withIndex()) {
            val label = "LiMa - " + c.username.ifBlank { c.title }
            val p = presentation(ctx, label)
            val inline = inline(ctx, specs, i, label, c.title)
            @Suppress("DEPRECATION")
            val b = Dataset.Builder(p)
            for (id in form.usernameIds) if (c.username.isNotEmpty()) set(b, id, c.username, p, inline)
            for (id in form.passwordIds) set(b, id, c.password, p, inline)
            if (form.usernameIds.isEmpty() && form.passwordIds.isEmpty()) continue
            if (form.passwordIds.isEmpty() && c.username.isEmpty()) continue
            out.add(b.build())
        }
        return out
    }

    @SuppressLint("NewApi")
    private fun set(b: Dataset.Builder, id: AutofillId, v: String, p: RemoteViews, inline: Any?) {
        @Suppress("DEPRECATION")
        if (Build.VERSION.SDK_INT >= 30 && inline is InlinePresentation) b.setValue(id, AutofillValue.forText(v), p, inline)
        else b.setValue(id, AutofillValue.forText(v), p)
    }

    fun saveInfo(form: ParsedForm): SaveInfo? {
        if (form.passwordIds.isEmpty()) return null
        val type = if (form.usernameIds.isNotEmpty()) SaveInfo.SAVE_DATA_TYPE_PASSWORD or SaveInfo.SAVE_DATA_TYPE_USERNAME else SaveInfo.SAVE_DATA_TYPE_PASSWORD
        val b = SaveInfo.Builder(type, form.passwordIds.toTypedArray())
        if (form.usernameIds.isNotEmpty()) b.setOptionalIds(form.usernameIds.toTypedArray())
        b.setFlags(SaveInfo.FLAG_SAVE_ON_ALL_VIEWS_INVISIBLE)
        return b.build()
    }

    /** Response when the vault is locked: tapping the entry opens the unlock screen. */
    fun lockedResponse(ctx: Context, form: ParsedForm, target: Target, specs: List<InlinePresentationSpec>?, allowSave: Boolean): FillResponse {
        val i = Intent(ctx, VaultUnlockActivity::class.java)
            .putParcelableArrayListExtra(EXTRA_USER_IDS, ArrayList(form.usernameIds))
            .putParcelableArrayListExtra(EXTRA_PASS_IDS, ArrayList(form.passwordIds))
            .putExtra(EXTRA_TARGET, TargetCodec.encode(target))

        if (Build.VERSION.SDK_INT >= 30 && specs != null) i.putParcelableArrayListExtra(EXTRA_INLINE, ArrayList(specs))
        val pi = PendingIntent.getActivity(ctx, (target.key + form.fillIds.hashCode()).hashCode(), i, PendingIntent.FLAG_CANCEL_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val text = "LiMa - Mở két để điền"
        val b = FillResponse.Builder()
        val inline = inline(ctx, specs, 0, text, target.label)
        @Suppress("DEPRECATION")
        if (Build.VERSION.SDK_INT >= 30 && inline is InlinePresentation) b.setAuthentication(form.fillIds.toTypedArray(), pi.intentSender, presentation(ctx, text), inline)
        else b.setAuthentication(form.fillIds.toTypedArray(), pi.intentSender, presentation(ctx, text))
        if (allowSave) saveInfo(form)?.let { b.setSaveInfo(it) }
        return b.build()
    }

    /** Response with datasets (or only SaveInfo); null when there is nothing to offer. */
    fun openResponse(ctx: Context, form: ParsedForm, items: List<Credential>, specs: List<InlinePresentationSpec>?, allowSave: Boolean): FillResponse? {
        val ds = datasets(ctx, form, items, specs)
        val save = if (allowSave) saveInfo(form) else null
        if (ds.isEmpty() && save == null) return null
        val b = FillResponse.Builder()
        ds.forEach { b.addDataset(it) }
        save?.let { b.setSaveInfo(it) }
        return b.build()
    }

    /** Inline suggestion chip for Android 11+ keyboards (null when unsupported or out of slots). */
    private fun inline(ctx: Context, specs: List<InlinePresentationSpec>?, index: Int, title: String, subtitle: String): Any? {
        if (Build.VERSION.SDK_INT < 30 || specs.isNullOrEmpty()) return null
        return inline30(ctx, specs, index, title, subtitle)
    }

    @RequiresApi(30)
    private fun inline30(ctx: Context, specs: List<InlinePresentationSpec>, index: Int, title: String, subtitle: String): InlinePresentation? {
        val spec = specs[minOf(index, specs.size - 1)]
        if (!UiVersions.getVersions(spec.style).contains(UiVersions.INLINE_UI_VERSION_1)) return null
        val attribution = PendingIntent.getActivity(ctx, 0, Intent(ctx, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE)
        val slice = InlineSuggestionUi.newContentBuilder(attribution)
            .setTitle(title)
            .setSubtitle(subtitle)
            .setStartIcon(Icon.createWithResource(ctx, R.drawable.ic_launcher_monochrome))
            .setContentDescription(title)
            .build().slice
        return InlinePresentation(slice, spec, false)
    }
}

/** Target ↔ intent extra (non-secret: package, cert digests, domain, label). */
object TargetCodec {
    fun encode(t: Target): String = when (t) {
        is Target.App -> org.json.JSONObject().put("k", "app").put("pkg", t.pkg).put("certs", org.json.JSONArray(t.certs.toList())).put("label", t.appLabel).toString()
        is Target.Web -> org.json.JSONObject().put("k", "web").put("domain", t.domain).put("host", t.host).put("browser", t.browser).toString()
    }

    fun decode(s: String?): Target? {
        val o = try {
            org.json.JSONObject(s ?: return null)
        } catch (_: Exception) {
            return null
        }
        return when (o.optString("k")) {
            "app" -> {
                val a = o.optJSONArray("certs") ?: return null
                Target.App(o.optString("pkg"), (0 until a.length()).map { a.optString(it) }.toSet(), o.optString("label"))
            }
            "web" -> Target.Web(o.optString("domain"), o.optString("host"), o.optString("browser"))
            else -> null
        }
    }
}
