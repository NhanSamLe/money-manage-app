package vn.lima.app.autofill

import android.app.assist.AssistStructure
import android.view.View
import android.view.autofill.AutofillId

/** The login form found in one screen: only these ids are ever filled. */
data class ParsedForm(
    val pkg: String,
    val webDomain: String?,
    val usernameIds: List<AutofillId>,
    val passwordIds: List<AutofillId>,
    val usernameValue: String?,
    val passwordValue: String?,
) {
    val fillIds: List<AutofillId> get() = usernameIds + passwordIds
    val isLogin: Boolean get() = passwordIds.isNotEmpty() || usernameIds.isNotEmpty()
}

/**
 * Walks an AssistStructure and keeps only username / password fields (FieldClassifier). When a password field has
 * no labelled username, the closest plain text field before it is used, never a field after it and never a search,
 * code or PIN box. Hidden views and non-text views are skipped.
 */
object StructureParser {
    private class Seen(val id: AutofillId, val kind: FieldKind, val value: String?, val order: Int)

    fun parse(s: AssistStructure): ParsedForm {
        val pkg = s.activityComponent?.packageName ?: ""
        val seen = ArrayList<Seen>()
        var web: String? = null
        var order = 0
        fun walk(n: AssistStructure.ViewNode) {
            if (n.visibility != View.VISIBLE) return
            if (web == null && !n.webDomain.isNullOrBlank()) web = n.webDomain
            val id = n.autofillId
            if (id != null && n.autofillType == View.AUTOFILL_TYPE_TEXT) {
                val html = n.htmlInfo
                val attrs = HashMap<String, String>()
                html?.attributes?.forEach { p -> if (p.first != null && p.second != null) attrs[p.first.lowercase()] = p.second }
                val info = FieldInfo(
                    hints = n.autofillHints?.toList() ?: emptyList(),
                    inputType = n.inputType,
                    idEntry = n.idEntry,
                    hint = n.hint,
                    htmlTag = html?.tag,
                    htmlAttrs = attrs,
                    className = n.className,
                )
                val kind = FieldClassifier.classify(info)
                if (kind != FieldKind.NONE) seen.add(Seen(id, kind, n.autofillValue?.takeIf { it.isText }?.textValue?.toString(), order++))
            }
            for (i in 0 until n.childCount) walk(n.getChildAt(i))
        }
        for (i in 0 until s.windowNodeCount) walk(s.getWindowNodeAt(i).rootViewNode)

        val pw = seen.filter { it.kind == FieldKind.PASSWORD }
        var users = seen.filter { it.kind == FieldKind.USERNAME }
        if (users.isEmpty() && pw.isNotEmpty()) {
            val first = pw.first().order
            users = listOfNotNull(seen.lastOrNull { it.kind == FieldKind.MAYBE_USERNAME && it.order < first })
        }
        return ParsedForm(
            pkg = pkg,
            webDomain = web,
            usernameIds = users.map { it.id }.take(1),
            passwordIds = pw.map { it.id }.take(2),
            usernameValue = users.firstOrNull()?.value?.takeIf { it.isNotBlank() },
            passwordValue = pw.firstNotNullOfOrNull { it.value?.takeIf { v -> v.isNotEmpty() } },
        )
    }
}
