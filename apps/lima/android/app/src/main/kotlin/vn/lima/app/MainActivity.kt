package vn.lima.app

import android.content.Intent
import android.view.WindowManager
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import vn.lima.app.life.ActivityResults
import vn.lima.app.life.LifePlugins

/**
 * LiMa host. "lima/secure" toggles FLAG_SECURE (no screenshots / recents preview) for the journal and the vault.
 * A FragmentActivity so BiometricPrompt can attach (vault / journal biometric unlock, D-033).
 */
class MainActivity : FlutterFragmentActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "lima/secure").setMethodCallHandler { call, result ->
            if (call.method == "secure") {
                if (call.argument<Boolean>("on") == true) window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                else window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                result.success(null)
            } else {
                result.notImplemented()
            }
        }
        vn.lima.app.integrations.IntegrationsPlugin.register(this, flutterEngine)
        LifePlugins.register(this, flutterEngine)
        vn.lima.app.autofill.AutofillChannel.register(this, flutterEngine)
        ApkInstaller.attach(flutterEngine.dartExecutor.binaryMessenger, applicationContext) // in-app update
        vn.lima.app.widgets.BoChannel.attach(flutterEngine.dartExecutor.binaryMessenger, applicationContext) // Bơ widget + bubble
        // Automatic place detection (sampling, encrypted raw samples, Geocoder).
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "lima/places").setMethodCallHandler(vn.lima.app.places.PlacesChannel(applicationContext))
    }

    // Quick Settings tile / widget / reminder taps arrive here while LiMa is open (singleTop); read via "launchAction"
    // (integrations) or "launchRoute" (lima/widgets).
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
    }

    @Deprecated("Activity results for speech input and the Health Connect permission screen")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
        ActivityResults.dispatch(requestCode, resultCode, data)
    }
}
