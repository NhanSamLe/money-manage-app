# google_mlkit_text_recognition declares the non-Latin script models as compileOnly; MoMa only uses Latin.
# Without these, R8 fails the release build with "Missing classes detected".
-dontwarn com.google.mlkit.vision.text.chinese.**
-dontwarn com.google.mlkit.vision.text.devanagari.**
-dontwarn com.google.mlkit.vision.text.japanese.**
-dontwarn com.google.mlkit.vision.text.korean.**

# ML Kit text recognition loads its components through reflection (ComponentRegistrar / dynamite modules);
# keep them so release builds can read receipt photos on the device.
-keep class com.google.mlkit.** { *; }
-keep class com.google.android.gms.internal.mlkit_vision_text_common.** { *; }
-keep class com.google.android.gms.internal.mlkit_vision_common.** { *; }
-keep class com.google.android.gms.internal.mlkit_common.** { *; }
-keep class com.google_mlkit_commons.** { *; }
-keep class com.google_mlkit_text_recognition.** { *; }

# WorkManager (background sync / reminders) opens its Room database through reflection (Class.forName of
# "<canonicalName>_Impl"); R8 renamed/removed it and the release app crashed at startup.
-keep class * extends androidx.room.RoomDatabase { <init>(); }
-keep class androidx.work.impl.WorkDatabase_Impl { *; }
-keep class androidx.work.** { *; }
-keep class androidx.room.** { *; }
-dontwarn androidx.room.paging.**

# Automatic place detection: WorkManager creates PlacesWorker by class name; receivers are referenced from the manifest.
-keep class vn.lima.app.places.PlacesWorker { public <init>(android.content.Context, androidx.work.WorkerParameters); }
-keep class vn.lima.app.places.LocationSampleReceiver { <init>(); }
-keep class vn.lima.app.places.StayExitReceiver { <init>(); }

# Bơ widget / bubble: WorkManager creates BoRefreshWorker by class name; the background engine looks up the Dart
# entry point companionRefreshMain (kept by @pragma on the Dart side).
-keep class vn.lima.app.widgets.BoRefreshWorker { public <init>(android.content.Context, androidx.work.WorkerParameters); }
-keep class vn.lima.app.widgets.BgSyncWorker { public <init>(android.content.Context, androidx.work.WorkerParameters); }
