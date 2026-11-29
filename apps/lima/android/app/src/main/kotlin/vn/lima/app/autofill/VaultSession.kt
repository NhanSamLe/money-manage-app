package vn.lima.app.autofill

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import androidx.core.content.ContextCompat
import org.json.JSONObject

/**
 * The unlocked vault, in memory only: the 32-byte data key and the decrypted logins. It locks itself (key bytes
 * zeroed, logins dropped) after the auto-lock window (default 5 min, VaultStore.lockMinutes), when the screen turns
 * off, when the app's vault page locks, or when the process dies. Nothing here is ever written anywhere.
 */
object VaultSession {
    private var key: ByteArray? = null
    private var items: List<Credential> = emptyList()
    private var raw: Map<String, Pair<Int, JSONObject>> = emptyMap()
    private var expiresAt = 0L
    private val main = Handler(Looper.getMainLooper())
    private val expire = Runnable { lock() }
    private var receiver: BroadcastReceiver? = null

    @Synchronized
    fun isOpen(): Boolean {
        if (key != null && SystemClock.elapsedRealtime() >= expiresAt) lock()
        return key != null
    }

    /** Opens with a key already checked against the verifier and decrypts the offline copy. */
    @Synchronized
    fun open(ctx: Context, dataKey: ByteArray) {
        key?.fill(0)
        key = dataKey.copyOf()
        reload(ctx)
        val ms = VaultStore.lockMinutes(ctx) * 60_000L
        expiresAt = SystemClock.elapsedRealtime() + ms
        main.removeCallbacks(expire)
        main.postDelayed(expire, ms)
        watchScreen(ctx.applicationContext)
    }

    /** Re-reads the offline copy (after a sync or a save). Items that do not open with this key are skipped. */
    @Synchronized
    fun reload(ctx: Context) {
        val k = key ?: return
        val list = ArrayList<Credential>()
        val map = HashMap<String, Pair<Int, JSONObject>>()
        for (r in VaultStore.rows(ctx)) {
            try {
                val o = JSONObject(VaultCipher.openString(k, r.ciphertext))
                list.add(ItemCodec.fromObject(r.id, o))
                map[r.id] = r.version to o
            } catch (_: Exception) {
                // sealed with another key or damaged: never used
            }
        }
        items = list
        raw = map
    }

    @Synchronized
    fun lock() {
        key?.fill(0)
        key = null
        items = emptyList()
        raw = emptyMap()
        main.removeCallbacks(expire)
    }

    @Synchronized
    fun items(): List<Credential>? = if (isOpen()) items else null

    @Synchronized
    fun rawItem(id: String): Pair<Int, JSONObject>? = if (isOpen()) raw[id]?.let { it.first to JSONObject(it.second.toString()) } else null

    /** Seals [plain] with the open key, or null when locked. */
    @Synchronized
    fun seal(plain: String): String? = if (isOpen()) VaultCipher.sealString(key!!, plain) else null

    private fun watchScreen(app: Context) {
        if (receiver != null) return
        val r = object : BroadcastReceiver() {
            override fun onReceive(c: Context, i: Intent) {
                if (i.action == Intent.ACTION_SCREEN_OFF) lock()
            }
        }
        try {
            ContextCompat.registerReceiver(app, r, IntentFilter(Intent.ACTION_SCREEN_OFF), ContextCompat.RECEIVER_NOT_EXPORTED)
            receiver = r
        } catch (_: Exception) {
        }
    }
}
