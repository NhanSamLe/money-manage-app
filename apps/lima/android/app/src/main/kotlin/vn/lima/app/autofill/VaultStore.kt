package vn.lima.app.autofill

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Offline copy of the vault for autofill, in noBackupFilesDir (never in a cloud or adb backup):
 * - "cache": the envelope (wrapped key, salt, KDF params, verifier) and every item as the server's ciphertext
 *   ({id, version, ciphertext, pending}). Pending rows were saved by autofill and wait for the app to upload them.
 * - "prefs": auto-lock minutes, "never save" targets and the Keystore-wrapped biometric copy of the data key.
 * Both files are additionally sealed with a non-exportable Android Keystore AES-GCM key. No plaintext password,
 * master password or data key is ever written here.
 */
object VaultStore {
    private const val ALIAS = "lima_autofill_store_v1"
    const val DEFAULT_LOCK_MINUTES = 5

    data class Row(val id: String, val version: Int, val ciphertext: String, val pending: Boolean)

    private fun key(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getKey(ALIAS, null) as? SecretKey)?.let { return it }
        val g = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        g.init(
            KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build()
        )
        return g.generateKey()
    }

    private fun file(ctx: Context, name: String): File {
        val dir = File(ctx.noBackupFilesDir, "autofill")
        if (!dir.exists()) dir.mkdirs()
        return File(dir, "$name.bin")
    }

    @Synchronized
    private fun read(ctx: Context, name: String): JSONObject {
        val f = file(ctx, name)
        if (!f.exists()) return JSONObject()
        return try {
            val all = f.readBytes()
            val c = Cipher.getInstance("AES/GCM/NoPadding")
            c.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, all, 0, 12))
            JSONObject(String(c.doFinal(all, 12, all.size - 12), Charsets.UTF_8))
        } catch (_: Exception) {
            JSONObject() // unreadable (e.g. Keystore reset): start empty, the app re-syncs
        }
    }

    @Synchronized
    private fun write(ctx: Context, name: String, o: JSONObject) {
        try {
            val c = Cipher.getInstance("AES/GCM/NoPadding")
            c.init(Cipher.ENCRYPT_MODE, key())
            val f = file(ctx, name)
            val tmp = File(f.parentFile, f.name + ".tmp")
            tmp.writeBytes(c.iv + c.doFinal(o.toString().toByteArray(Charsets.UTF_8)))
            if (!tmp.renameTo(f)) tmp.delete()
        } catch (_: Exception) {
            // storage unavailable: nothing is logged (no PII)
        }
    }

    // ---- envelope + rows
    fun envelope(ctx: Context): JSONObject? = read(ctx, "cache").optJSONObject("envelope")
    fun hasVault(ctx: Context): Boolean = envelope(ctx)?.optString("verifier", "")?.isNotEmpty() == true

    fun rows(ctx: Context): List<Row> {
        val a = read(ctx, "cache").optJSONArray("rows") ?: return emptyList()
        return (0 until a.length()).mapNotNull { i ->
            val o = a.optJSONObject(i) ?: return@mapNotNull null
            val ct = o.optString("ciphertext", "")
            if (ct.isEmpty()) null else Row(o.optString("id"), o.optInt("version", 0), ct, o.optBoolean("pending", false))
        }
    }

    private fun putRows(ctx: Context, cache: JSONObject, rows: List<Row>) {
        val a = JSONArray()
        for (r in rows) a.put(JSONObject().put("id", r.id).put("version", r.version).put("ciphertext", r.ciphertext).put("pending", r.pending))
        cache.put("rows", a)
        write(ctx, "cache", cache)
    }

    /**
     * Replace the cache with the server's full list (ciphertext only). Rows saved by autofill and not yet uploaded
     * stay (the app uploads them next; last write wins on the server).
     */
    @Synchronized
    fun sync(ctx: Context, envelope: JSONObject?, serverRows: JSONArray) {
        val cache = read(ctx, "cache")
        if (envelope != null) cache.put("envelope", envelope)
        val pending = rows(ctx).filter { it.pending }.associateBy { it.id }
        val out = ArrayList<Row>()
        for (i in 0 until serverRows.length()) {
            val o = serverRows.optJSONObject(i) ?: continue
            val id = o.optString("id")
            if (id.isEmpty() || id in pending) continue
            if (o.optBoolean("deleted", false) || o.isNull("ciphertext")) continue
            out.add(Row(id, o.optInt("version", 1), o.optString("ciphertext"), false))
        }
        out.addAll(pending.values)
        putRows(ctx, cache, out)
    }

    @Synchronized
    fun upsertPending(ctx: Context, id: String, version: Int, ciphertext: String) {
        val cache = read(ctx, "cache")
        val rows = rows(ctx).filter { it.id != id } + Row(id, version, ciphertext, true)
        putRows(ctx, cache, rows)
    }

    fun pending(ctx: Context): List<Row> = rows(ctx).filter { it.pending }

    /** The app uploaded [id]; only clears the flag when the ciphertext is still the one uploaded. */
    @Synchronized
    fun ack(ctx: Context, id: String, version: Int, ciphertext: String) {
        val cache = read(ctx, "cache")
        val rows = rows(ctx).map { if (it.id == id && it.ciphertext == ciphertext) Row(id, version, ciphertext, false) else it }
        putRows(ctx, cache, rows)
    }

    /** Sign-out / vault removed: forget everything (wrapped key, ciphertext, biometric copy). */
    @Synchronized
    fun clear(ctx: Context) {
        file(ctx, "cache").delete()
        val p = read(ctx, "prefs")
        p.remove("bio")
        write(ctx, "prefs", p)
    }

    // ---- prefs
    fun lockMinutes(ctx: Context): Int = read(ctx, "prefs").optInt("lockMinutes", DEFAULT_LOCK_MINUTES).coerceIn(1, 60)

    @Synchronized
    fun setLockMinutes(ctx: Context, m: Int) {
        val p = read(ctx, "prefs")
        write(ctx, "prefs", p.put("lockMinutes", m.coerceIn(1, 60)))
    }

    fun never(ctx: Context): Set<String> {
        val a = read(ctx, "prefs").optJSONArray("never") ?: return emptySet()
        return (0 until a.length()).map { a.optString(it) }.filter { it.isNotEmpty() }.toSet()
    }

    @Synchronized
    fun addNever(ctx: Context, targetKey: String) {
        val p = read(ctx, "prefs")
        val a = p.optJSONArray("never") ?: JSONArray()
        for (i in 0 until a.length()) if (a.optString(i) == targetKey) return
        write(ctx, "prefs", p.put("never", a.put(targetKey)))
    }

    @Synchronized
    fun clearNever(ctx: Context) {
        val p = read(ctx, "prefs")
        p.remove("never")
        write(ctx, "prefs", p)
    }

    /** base64(iv || Keystore-GCM(dataKey)) made by the app's biometric enrolment (Keystore alias lima_bio_vault). */
    fun bioBlob(ctx: Context): String? = read(ctx, "prefs").optString("bio", "").ifEmpty { null }

    @Synchronized
    fun setBioBlob(ctx: Context, blob: String?) {
        val p = read(ctx, "prefs")
        if (blob.isNullOrEmpty()) p.remove("bio") else p.put("bio", blob)
        write(ctx, "prefs", p)
    }
}
