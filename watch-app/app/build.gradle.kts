plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
}

android {
    namespace = "io.github.marcoslor.watchunlock"
    compileSdk = 36

    defaultConfig {
        applicationId = "io.github.marcoslor.watchunlock"
        minSdk = 33
        targetSdk = 36
        versionCode = 2
        val versionFile = rootProject.file("../VERSION")
        versionName = if (versionFile.exists()) versionFile.readText().trim() else "0.1.0"
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions {
        jvmTarget = "17"
    }
    buildFeatures { compose = true }
    testOptions { unitTests.isReturnDefaultValues = true }
    // Release signing: a keystore named by WATCHUNLOCK_KEYSTORE (+ _PASSWORD, _KEY_ALIAS,
    // _KEY_PASSWORD). Without one, release builds use the debug key, so a local release
    // build installs over a debug one (adb install -r) and keeps the pairing.
    val releaseKeystore = System.getenv("WATCHUNLOCK_KEYSTORE")?.let { file(it) }?.takeIf { it.exists() }
    signingConfigs {
        if (releaseKeystore != null) {
            create("release") {
                storeFile = releaseKeystore
                storePassword = System.getenv("WATCHUNLOCK_KEYSTORE_PASSWORD")
                keyAlias = System.getenv("WATCHUNLOCK_KEY_ALIAS")
                keyPassword = System.getenv("WATCHUNLOCK_KEY_PASSWORD") ?: System.getenv("WATCHUNLOCK_KEYSTORE_PASSWORD")
            }
        }
    }
    buildTypes {
        release {
            // Compose is slow without R8: a debug or unminified build renders far below
            // the watch's frame rate (WATCH-9, 2026-12-02).
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
            signingConfig = signingConfigs.findByName("release") ?: signingConfigs.getByName("debug")
        }
    }
}

dependencies {
    // Wear OS Material 3 Expressive (docs/DESIGN.md §2). 1.6.2 is the newest stable that builds with compileSdk 36 and AGP 8.11 (1.7 needs 37 and AGP 9.1).
    implementation("androidx.wear.compose:compose-material3:1.6.2")
    implementation("androidx.wear.compose:compose-foundation:1.6.2")
    implementation("androidx.activity:activity-compose:1.10.0")
    testImplementation("junit:junit:4.13.2")
}
