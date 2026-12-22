plugins {
    id("com.android.library")
    id("org.jetbrains.kotlin.android")
}

val nativeRoot = rootProject.file("../native/discord_presence")
val discordSdk = nativeRoot.resolve("sdk/discord_partner_sdk.aar")
require(discordSdk.isFile) {
    "The Discord Social SDK is missing. See docs/discord-mobile.md."
}

// The root build script evaluates the app first.
val app = project(":app").extensions
    .getByType(com.android.build.api.dsl.ApplicationExtension::class.java)

android {
    namespace = "com.emp0ry.mirushin.discord"
    compileSdk = app.compileSdk
    ndkVersion = app.ndkVersion

    defaultConfig {
        minSdk = 24
        manifestPlaceholders["discordApplicationId"] = "1507695411635159110"
        consumerProguardFiles("consumer-rules.pro")
        ndk {
            // The same list as Flutter. It has no 32-bit x86 engine.
            abiFilters += listOf("armeabi-v7a", "arm64-v8a", "x86_64")
        }
        externalNativeBuild {
            cmake {
                arguments += "-DMIRUSHIN_DISCORD_ROOT=${nativeRoot.absolutePath}"
            }
        }
    }

    buildFeatures {
        prefab = true
    }

    externalNativeBuild {
        cmake {
            path = file("src/main/cpp/CMakeLists.txt")
            version = "3.22.1"
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }
}

dependencies {
    // Gradle cannot package a local AAR inside a library. The app adds it.
    compileOnly(files(discordSdk))
    implementation("androidx.browser:browser:1.8.0")
}
