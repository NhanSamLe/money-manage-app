import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release signing material lives outside the repository (android/key.properties, git-ignored). Never commit it.
// Security audit 2026-11-29 (pre-release, H-01): no fallback to the debug key for release builds.
val keyProperties = Properties().apply {
    val f = rootProject.file("key.properties")
    if (f.exists()) f.inputStream().use { load(it) }
}
val hasReleaseKey = keyProperties.getProperty("storeFile") != null

android {
    namespace = "vn.lima.app"
    // flutter_local_notifications 23 needs API 37 to compile (installed: android-37.0); targetSdk stays Flutter's.
    compileSdk = 37
    ndkVersion = flutter.ndkVersion

    compileOptions {
        // flutter_local_notifications needs java.time on older Android versions.
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "vn.lima.app"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        // Health Connect client needs API 26 (D-033).
        minSdk = maxOf(26, flutter.minSdkVersion)
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (hasReleaseKey) {
            create("release") {
                storeFile = file(keyProperties.getProperty("storeFile"))
                storePassword = keyProperties.getProperty("storePassword")
                keyAlias = keyProperties.getProperty("keyAlias")
                keyPassword = keyProperties.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            // No silent fallback to debug keys: a release build without a real key must fail.
            signingConfig = if (hasReleaseKey) signingConfigs.getByName("release") else null
        }
    }
}

// Fail fast when a release artifact is requested without a signing key.
gradle.taskGraph.whenReady {
    val wantsRelease = allTasks.any { it.name.contains("Release", ignoreCase = true) && it.name.startsWith("assemble") || it.name.startsWith("bundleRelease") }
    if (wantsRelease && !hasReleaseKey) {
        throw GradleException("Release build requires android/key.properties. Refusing to sign with debug keys.")
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.5")
    // Integrations (D-031): geofence auto check-in.
    implementation("com.google.android.gms:play-services-location:21.3.0")
    // Phase 2 (D-033): Health Connect (read), biometric vault/journal unlock, background sync of widget actions/geofences.
    implementation("androidx.health.connect:connect-client:1.1.0")
    implementation("androidx.biometric:biometric:1.1.0")
    implementation("androidx.work:work-runtime-ktx:2.8.1")
    // Password-vault autofill: inline suggestion chips on Android 11+ keyboards.
    implementation("androidx.autofill:autofill:1.1.0")
    // JVM unit tests for the autofill matching / crypto rules (src/test). org.json: the real one, not the Android stub.
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.json:json:20180813")
}
