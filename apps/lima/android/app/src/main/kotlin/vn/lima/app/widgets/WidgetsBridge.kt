package vn.lima.app.widgets

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.os.Build
import android.service.quicksettings.TileService
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import io.flutter.FlutterInjector
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.android.FlutterActivityLaunchConfigs
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONArray
import org.json.JSONObject
import vn.lima.app.MainActivity
import vn.lima.app.integrations.Geofences
import vn.lima.app.integrations.SecureBox
import vn.lima.app.life.SpeechBridge

private fun JSONArray.toMaps(): List<Map<String, Any?>> = (0 until length()).mapNotNull { i ->
    val o = optJSONObject(i) ?: return@mapNotNull null
    o.keys().asSequence().associateWith { k -> o.get(k).let { if (it == JSONObject.NULL) null else it } }
}

/** "lima/widgets": push widget data, drain queued widget actions, read a launch route (widget / tile taps). */
class WidgetsBridge(private val activity: Activity) : MethodChannel.MethodCallHandler {
    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val ctx = activity.applicationContext
        when (call.method) {
            "update" -> {
                val raw = call.argument<String>("payload") ?: return result.error("BAD", null, null)
                if (raw.length > 16_000) return result.error("TOO_LARGE", null, null)
                val o = try {
                    JSONObject(raw)
                } catch (_: Exception) {
                    return result.error("BAD", null, null)
                }
                WidgetStore.save(ctx, o)
                WidgetStore.refreshAll(ctx)
                result.success(null)
            }
            "clear" -> {
                SecureBox.write(ctx, WidgetStore.PAYLOAD, null)
                SecureBox.write(ctx, WidgetStore.ACTIONS, null)
                WidgetStore.refreshAll(ctx)
                BoStore.clear(ctx) // signed out: Bơ forgets its last line too
                result.success(null)
            }
            "drainActions" -> result.success(SecureBox.drain(ctx, WidgetStore.ACTIONS).toMaps())
            "launchRoute" -> {
                val r = activity.intent?.getStringExtra(WidgetStore.ROUTE)
                if (r != null) activity.intent = Intent(activity.intent).apply { removeExtra(WidgetStore.ROUTE) }
                result.success(r?.takeIf { it in ALLOWED_ROUTES })
            }
            "launchMic" -> {
                val mic = activity.intent?.getBooleanExtra("mic", false) == true
                if (mic) activity.intent = Intent(activity.intent).apply { removeExtra("mic") }
                result.success(mic)
            }
            "finish" -> {
                result.success(null)
                activity.finish()
            }
            "syncLater" -> {
                BgSync.enqueue(ctx)
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    companion object {
        /** Only these routes may be opened from outside (no arbitrary deep links). */
        val ALLOWED_ROUTES = setOf("/", "/habits", "/checkin", "/journal", "/assistant", "/calendar", "/review", "/bo", "/settings/bo")
    }
}

/** Translucent quick-log overlay (Dart entrypoint quickLogMain). Not exported; opened only by LiMa's widget. */
class QuickLogActivity : FlutterActivity() {
    override fun getDartEntrypointFunctionName(): String = "quickLogMain"
    override fun getBackgroundMode(): FlutterActivityLaunchConfigs.BackgroundMode = FlutterActivityLaunchConfigs.BackgroundMode.transparent
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val m = flutterEngine.dartExecutor.binaryMessenger
        MethodChannel(m, "lima/speech").setMethodCallHandler(SpeechBridge(this))
        MethodChannel(m, "lima/widgets").setMethodCallHandler(WidgetsBridge(this))
    }

    @Deprecated("speech result")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
        vn.lima.app.life.ActivityResults.dispatch(requestCode, resultCode, data)
    }
}

/** Quick Settings tile "Check-in": opens LiMa on the check-in screen. Exported only for the system (BIND_QUICK_SETTINGS_TILE). */
class CheckinTileService : TileService() {
    override fun onClick() {
        val i = Intent(this, MainActivity::class.java).putExtra(WidgetStore.ROUTE, "/checkin")
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        if (Build.VERSION.SDK_INT >= 34) {
            startActivityAndCollapse(android.app.PendingIntent.getActivity(this, 8151, i, android.app.PendingIntent.FLAG_IMMUTABLE or android.app.PendingIntent.FLAG_UPDATE_CURRENT))
        } else {
            @Suppress("DEPRECATION")
            startActivityAndCollapse(i)
        }
    }
}

/**
 * Background sync without opening LiMa: a WorkManager job (network required) runs the Dart entrypoint
 * backgroundSyncMain in a headless engine, which posts queued widget actions, geofence arrivals and the offline
 * outbox, each with its own id (idempotent), then reports "done".
 */
object BgSync {
    fun enqueue(ctx: Context) {
        val req = OneTimeWorkRequestBuilder<BgSyncWorker>()
            .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
            .build()
        WorkManager.getInstance(ctx).enqueueUniqueWork("lima-bg-sync", ExistingWorkPolicy.APPEND_OR_REPLACE, req)
    }
}

class BgSyncWorker(ctx: Context, params: WorkerParameters) : CoroutineWorker(ctx, params) {
    override suspend fun doWork(): Result {
        val done = CompletableDeferred<Boolean>()
        var engine: FlutterEngine? = null
        withContext(Dispatchers.Main) {
            val loader = FlutterInjector.instance().flutterLoader()
            loader.startInitialization(applicationContext)
            loader.ensureInitializationComplete(applicationContext, null)
            val e = FlutterEngine(applicationContext)
            engine = e
            MethodChannel(e.dartExecutor.binaryMessenger, "lima/bg").setMethodCallHandler { call, result ->
                val ctx = applicationContext
                when (call.method) {
                    "drainWidgetActions" -> result.success(SecureBox.drain(ctx, WidgetStore.ACTIONS).toMaps())
                    "drainGeofence" -> result.success(SecureBox.drain(ctx, Geofences.QUEUE).toMaps())
                    "requeue" -> {
                        // Items that could not be posted go back to their queue (kept bounded).
                        val q = if (call.argument<String>("queue") == "geofence") Geofences.QUEUE else WidgetStore.ACTIONS
                        for (m in call.argument<List<Map<String, Any?>>>("items") ?: emptyList()) SecureBox.append(ctx, q, JSONObject(m), 200)
                        result.success(null)
                    }
                    "updateWidgets" -> {
                        call.argument<String>("payload")?.let { runCatching { WidgetStore.save(ctx, JSONObject(it)) } }
                        WidgetStore.refreshAll(ctx)
                        result.success(null)
                    }
                    "done" -> {
                        result.success(null)
                        done.complete(call.argument<Boolean>("ok") == true)
                    }
                    else -> result.notImplemented()
                }
            }
            // Automatic place detection: Dart reads the encrypted samples here to post finished visits.
            MethodChannel(e.dartExecutor.binaryMessenger, "lima/places").setMethodCallHandler(vn.lima.app.places.PlacesChannel(applicationContext))
            BoChannel.attach(e.dartExecutor.binaryMessenger, applicationContext) // Bơ replies update the widget copy
            e.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint(loader.findAppBundlePath(), "backgroundSyncMain"))
        }
        val ok = withTimeoutOrNull(60_000) { done.await() } ?: false
        withContext(Dispatchers.Main) { engine?.destroy() }
        return if (ok) Result.success() else if (runAttemptCount < 3) Result.retry() else Result.failure()
    }
}
