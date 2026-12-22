pluginManagement {
    val flutterSdkPath =
        run {
            val properties = java.util.Properties()
            file("local.properties").inputStream().use { properties.load(it) }
            val flutterSdkPath = properties.getProperty("flutter.sdk")
            require(flutterSdkPath != null) { "flutter.sdk not set in local.properties" }
            flutterSdkPath
        }

    includeBuild("$flutterSdkPath/packages/flutter_tools/gradle")

    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}

plugins {
    id("dev.flutter.flutter-plugin-loader") version "1.0.0"
    // 9.3.1: Flutter 3.50 warns that support for anything older will soon
    // be dropped (flutter_local_notifications 23 needs 9.1.1 at a minimum).
    // Keep it in step with the Gradle wrapper, 9.5.0 for Flutter 3.50.
    id("com.android.application") version "9.3.1" apply false
    // 2.4.20: Flutter 3.50 warns that support for anything older will soon
    // be dropped, and it is the version Flutter 3.50's app template uses.
    id("org.jetbrains.kotlin.android") version "2.4.20" apply false
}

include(":app")
