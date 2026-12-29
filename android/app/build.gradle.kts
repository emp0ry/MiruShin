import java.io.FileInputStream
import java.util.Base64
import java.util.Properties

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Load a stable release signing key from android/key.properties when present.
// A consistent signing key is what lets users INSTALL AN UPDATE over an
// existing install. APKs signed with a different (e.g. per-machine debug) key
// are rejected by Android with a signature mismatch, forcing an uninstall.
val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
val hasReleaseKeystore = keystorePropertiesFile.exists()
val miruBuildDefines = providers.gradleProperty("dart-defines")
    .orElse("")
    .get()
    .split(",")
    .mapNotNull { runCatching { String(Base64.getDecoder().decode(it), Charsets.UTF_8) }.getOrNull() }
val miruProfiles = miruBuildDefines.filter { it.startsWith("MIRUSHIN_DISTRIBUTION=") }
require(miruProfiles.size <= 1 && miruBuildDefines.none { it.startsWith("MIRUSHIN_EDITION=") }) {
    "Use exactly one MIRUSHIN_DISTRIBUTION and remove MIRUSHIN_EDITION."
}
val miruProfile = miruProfiles.singleOrNull()?.substringAfter('=')
if (gradle.startParameter.taskNames.any { it.contains("release", ignoreCase = true) }) {
    require(miruProfile in setOf("google-play", "android-independent")) {
        "Android release builds require the google-play or android-independent distribution."
    }
}
val usesPlayAgeSignals = miruProfile == "google-play"
val usesAndroidUpdate = miruProfile == "android-independent"
val discordPresence = rootProject.findProject(":discord_presence")
if (hasReleaseKeystore) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
}

android {
    namespace = "com.emp0ry.mirushin"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion
    sourceSets.getByName("main").java.srcDir(
        if (usesPlayAgeSignals) "src/playAge/kotlin" else "src/noPlayAge/kotlin"
    )
    sourceSets.getByName("main").java.srcDir(
        if (discordPresence != null) "src/discord/kotlin" else "src/noDiscord/kotlin"
    )

    sourceSets.getByName("main").java.srcDir(
        if (usesAndroidUpdate) "src/androidUpdate/kotlin" else "src/noAndroidUpdate/kotlin"
    )
    if (usesAndroidUpdate) {
        sourceSets.getByName("main").res.srcDir("src/androidUpdate/res")
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
        isCoreLibraryDesugaringEnabled = true
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    defaultConfig {
        applicationId = "com.emp0ry.mirushin"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        externalNativeBuild {
            cmake {
                cppFlags += "-std=c++17"
            }
        }
    }

    externalNativeBuild {
        cmake {
            path = file("src/main/cpp/CMakeLists.txt")
            version = "3.22.1"
        }
    }

    signingConfigs {
        if (hasReleaseKeystore) {
            create("release") {
                keyAlias = keystoreProperties["keyAlias"] as String
                keyPassword = keystoreProperties["keyPassword"] as String
                storeFile = file(keystoreProperties["storeFile"] as String)
                storePassword = keystoreProperties["storePassword"] as String
            }
        }
    }

    buildTypes {
        release {
            // Use the stable release key when key.properties is present;
            // otherwise fall back to debug so `flutter run --release` still works
            // (debug-signed builds can't be updated over each other, though).
            signingConfig = if (hasReleaseKeystore) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
        }
    }
}

androidComponents {
    onVariants {
        if (discordPresence != null) {
            it.sources.manifests.addStaticManifestFile("src/discord/AndroidManifest.xml")
        }
        if (usesAndroidUpdate) {
            it.sources.manifests.addStaticManifestFile("src/androidUpdate/AndroidManifest.xml")
        }
    }
}

flutter {
    source = "../.."
}

dependencies {
    if (usesPlayAgeSignals) {
        implementation("com.google.android.play:age-signals:0.0.6")
    }
    discordPresence?.let {
        implementation(it)
        implementation(files("../../native/discord_presence/sdk/discord_partner_sdk.aar"))
    }
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.7.3")
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.5")
}
