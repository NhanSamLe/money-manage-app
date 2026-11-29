package vn.lima.app.integrations

import android.app.PendingIntent
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.ShortcutInfo
import android.content.pm.ShortcutManager
import android.graphics.drawable.Icon
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import vn.lima.app.MainActivity
import vn.lima.app.R

/**
 * Quick Settings tile "Nói với LiMa": opens LiMa straight into voice input (free alternative to App Actions).
 * Exported only because the system binds it (protected by BIND_QUICK_SETTINGS_TILE). Unavailable while the toggle is off.
 */
class VoiceTileService : TileService() {
    override fun onStartListening() {
        qsTile?.let {
            it.state = if (IntConfig.load(this).voice) Tile.STATE_INACTIVE else Tile.STATE_UNAVAILABLE
            it.updateTile()
        }
    }

    override fun onClick() {
        if (!IntConfig.load(this).voice) return
        val i = Voice.intent(this).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        if (Build.VERSION.SDK_INT >= 34) {
            startActivityAndCollapse(PendingIntent.getActivity(this, 7501, i, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT))
        } else {
            @Suppress("DEPRECATION")
            startActivityAndCollapse(i)
        }
    }
}

object Voice {
    fun intent(ctx: Context): Intent = Intent(ctx, MainActivity::class.java).setAction(IntegrationsPlugin.ACTION_VOICE)
        .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)

    /** Long-press launcher shortcut "Nói", present only while the voice toggle is on. */
    fun syncShortcut(ctx: Context, on: Boolean) {
        try {
            val sm = ctx.getSystemService(ShortcutManager::class.java)
            if (sm != null) {
                if (on) {
                    sm.dynamicShortcuts = listOf(
                        ShortcutInfo.Builder(ctx, "voice").setShortLabel("Nói").setLongLabel("Nói với LiMa")
                            .setIcon(Icon.createWithResource(ctx, R.mipmap.ic_launcher)).setIntent(intent(ctx)).build()
                    )
                } else {
                    sm.removeAllDynamicShortcuts()
                }
            }
            TileService.requestListeningState(ctx, ComponentName(ctx, VoiceTileService::class.java))
        } catch (_: Exception) {
        }
    }
}
