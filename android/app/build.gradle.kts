import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release signing lives outside the repo: android/key.properties points at
// the private keystore (both gitignored). Falls back to debug signing when
// absent so CI/another machine can still produce an installable build.
val keystoreProperties = Properties().apply {
    val f = rootProject.file("key.properties")
    if (f.exists()) f.inputStream().use { load(it) }
}
val hasReleaseKeystore = keystoreProperties.getProperty("storeFile") != null

// The release workflow builds with EXPENSE_TRACKER_UNSIGNED_RELEASE=true so
// the build job never holds the key: the release APK comes out unsigned and
// a separate job, which runs no project code, signs it with apksigner.
// Without the variable, signing is exactly as described above.
val unsignedRelease =
    providers.environmentVariable("EXPENSE_TRACKER_UNSIGNED_RELEASE").orNull == "true"

android {
    namespace = "com.fabletest.expense_tracker"
    // 37, above Flutter 3.50's default of 36: flutter_local_notifications 23
    // compiles against 37 and needs apps to do the same. Go back to
    // flutter.compileSdkVersion once that reaches 37.
    compileSdk = 37
    ndkVersion = flutter.ndkVersion

    compileOptions {
        // Required by flutter_local_notifications (uses java.time APIs).
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.fabletest.expense_tracker"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (hasReleaseKeystore) {
            create("release") {
                storeFile = file(keystoreProperties.getProperty("storeFile"))
                storePassword = keystoreProperties.getProperty("storePassword")
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            // A debug-signed release APK can be re-signed and installed OVER
            // the user's install by anyone (the debug key is a public
            // constant), inheriting its data and permission grants.
            signingConfig = when {
                unsignedRelease -> null
                hasReleaseKeystore -> signingConfigs.getByName("release")
                else -> signingConfigs.getByName("debug")
            }
        }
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
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
    // Theme.AppCompat for the launch and normal themes: local_auth's
    // biometric dialog crashes on Android 8 and older without it.
    implementation("androidx.appcompat:appcompat:1.7.1")
    // Background SMS import: the SMS-arrival and 6-hour runs (SmsImportWorker).
    implementation("androidx.work:work-runtime:2.10.5")
}
