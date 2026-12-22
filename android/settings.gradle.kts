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
    id("com.android.application") version "8.11.1" apply false
    id("com.android.library") version "8.11.1" apply false
    id("org.jetbrains.kotlin.android") version "2.2.20" apply false
}

include(":app")

// The Discord Social SDK is optional. See docs/discord-mobile.md.
val discordSdkEnabled = providers.gradleProperty("dart-defines").orElse("").get()
    .split(",")
    .mapNotNull {
        runCatching { String(java.util.Base64.getDecoder().decode(it), Charsets.UTF_8) }.getOrNull()
    }
    .contains("MIRUSHIN_DISCORD_SDK=true")
if (discordSdkEnabled) {
    include(":discord_presence")
}
val legacyRuntimeDirectory = file("vendor/android-js-runtimes/quickjs")
if (legacyRuntimeDirectory.isDirectory) {
    include(":fastdev-jsruntimes-quickjs")
    project(":fastdev-jsruntimes-quickjs").projectDir = legacyRuntimeDirectory
}
