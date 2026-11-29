package vn.lima.app.integrations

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
 * Integrations' on-device storage: small JSON documents encrypted with an AES-256-GCM key that never leaves the
 * Android Keystore. Files live in noBackupFilesDir (never in cloud backups). Unreadable data is treated as empty.
 * Never logs contents.
 */
object SecureBox {
    private const val ALIAS = "lima_integrations_v1"
    private const val TAG_BITS = 128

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

    private fun file(ctx: Context, name: String) = File(ctx.noBackupFilesDir, "int_$name.bin")

    @Synchronized
    fun read(ctx: Context, name: String): String? {
        val f = file(ctx, name)
        if (!f.exists()) return null
        return try {
            val all = f.readBytes()
            val c = Cipher.getInstance("AES/GCM/NoPadding")
            c.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(TAG_BITS, all, 0, 12))
            String(c.doFinal(all, 12, all.size - 12), Charsets.UTF_8)
        } catch (_: Exception) {
            null
        }
    }

    @Synchronized
    fun write(ctx: Context, name: String, value: String?) {
        val f = file(ctx, name)
        if (value == null) {
            f.delete()
            return
        }
        try {
            val c = Cipher.getInstance("AES/GCM/NoPadding")
            c.init(Cipher.ENCRYPT_MODE, key())
            val out = c.iv + c.doFinal(value.toByteArray(Charsets.UTF_8))
            val tmp = File(f.parentFile, f.name + ".tmp")
            tmp.writeBytes(out)
            if (!tmp.renameTo(f)) tmp.delete()
        } catch (_: Exception) {
            // storage unavailable: drop silently (no PII in logs)
        }
    }

    fun obj(ctx: Context, name: String): JSONObject = read(ctx, name)?.let { runCatching { JSONObject(it) }.getOrNull() } ?: JSONObject()
    fun arr(ctx: Context, name: String): JSONArray = read(ctx, name)?.let { runCatching { JSONArray(it) }.getOrNull() } ?: JSONArray()
    fun put(ctx: Context, name: String, o: JSONObject) = write(ctx, name, o.toString())
    fun put(ctx: Context, name: String, a: JSONArray) = write(ctx, name, a.toString())

    /** Appends to a bounded queue (oldest dropped). */
    @Synchronized
    fun append(ctx: Context, name: String, item: JSONObject, max: Int) {
        val a = arr(ctx, name)
        a.put(item)
        val keep = JSONArray()
        for (i in maxOf(0, a.length() - max) until a.length()) keep.put(a.get(i))
        put(ctx, name, keep)
    }

    /** Returns and clears a queue. */
    @Synchronized
    fun drain(ctx: Context, name: String): JSONArray {
        val a = arr(ctx, name)
        write(ctx, name, null)
        return a
    }
}

/** Owner settings mirrored from the Flutter side (which features are on, work groups, reminder delay). */
data class IntConfig(val mail: Boolean, val replies: Boolean, val voice: Boolean, val workGroups: List<String>, val delayMinutes: Int) {
    companion object {
        fun load(ctx: Context): IntConfig {
            val o = SecureBox.obj(ctx, "config")
            val g = o.optJSONArray("workGroups") ?: JSONArray()
            return IntConfig(
                mail = o.optBoolean("mail", false),
                replies = o.optBoolean("replies", false),
                voice = o.optBoolean("voice", false),
                workGroups = (0 until g.length()).map { g.optString(it) }.filter { it.isNotBlank() },
                delayMinutes = o.optInt("delayMinutes", 180).coerceIn(15, 24 * 60),
            )
        }

        fun save(ctx: Context, c: IntConfig) = SecureBox.put(
            ctx, "config",
            JSONObject().put("mail", c.mail).put("replies", c.replies).put("voice", c.voice)
                .put("workGroups", JSONArray(c.workGroups)).put("delayMinutes", c.delayMinutes)
        )
    }
}
