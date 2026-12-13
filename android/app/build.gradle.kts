import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release signing comes from android/key.properties, which is gitignored and holds the
// path to a keystore that lives outside the repository. Without it (a fresh clone, CI)
// the release build falls back to debug signing rather than failing: an unsigned release
// proves nothing, and a build that breaks for everyone without the owner's key is worse.
val keystorePropertiesFile = rootProject.file("key.properties")
val keystoreProperties = Properties().apply {
    if (keystorePropertiesFile.exists()) FileInputStream(keystorePropertiesFile).use { load(it) }
}

dependencies {
    // Periodic proactive wake-up when the app is closed. WorkManager persists
    // the schedule across reboots and handles Doze deferral.
    implementation("androidx.work:work-runtime:2.10.1")
    // Device tools run as the shell UID through the user's own Shizuku install.
    implementation("dev.rikka.shizuku:api:13.1.5")
    implementation("dev.rikka.shizuku:provider:13.1.5")
}

android {
    namespace = "app.pocketassistant"
    compileSdk = 37
    ndkVersion = flutter.ndkVersion

    // Shizuku binds IRemoteService in a separate shell-UID process; AIDL
    // generates the binder stub the channel talks to.
    buildFeatures {
        aidl = true
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    // The runtime payload must stay byte-identical: aapt2 otherwise decompresses
    // .gz assets and renames them (rootfs.tar.gz became rootfs.tar, 114 MB).
    androidResources {
        noCompress += listOf("bin", "pi", "gz")
    }

    // PRoot is a program, but Android only lets an app exec files from
    // nativeLibraryDir, so it ships as jniLibs/libproot.so. Under AGP 9's default
    // (modern) packaging the .so files stay compressed inside the APK and
    // nativeLibraryDir is empty: there is then nothing to exec at all.
    // useLegacyPackaging extracts them on install (android:extractNativeLibs=true),
    // which is what makes an exec-able nativeLibraryDir. Verified by opening the
    // built APK and looking for lib/arm64-v8a/libproot.so, not just by the build
    // succeeding.
    packaging {
        jniLibs {
            useLegacyPackaging = true
            // The payload is already stripped; stripping again would either do
            // nothing or damage the loader stubs. Keep them byte-identical.
            keepDebugSymbols += listOf(
                "**/libproot.so",
                "**/libproot-loader.so",
                "**/libtalloc.so",
                "**/libandroid-shmem.so",
            )
        }
    }

    defaultConfig {
        applicationId = "app.pocketassistant"
        minSdk = 37
        targetSdk = 37
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (keystorePropertiesFile.exists()) {
            create("release") {
                storeFile = file(keystoreProperties.getProperty("storeFile"))
                storePassword = keystoreProperties.getProperty("storePassword")
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        debug {
            // A debug build must install beside the release-signed app and have
            // its own data, key and runtime. When the release key is available
            // (local builds, the canary runner) sign with it so successive
            // developer builds can update each other.
            applicationIdSuffix = ".debug"
            versionNameSuffix = "-debug"
            if (keystorePropertiesFile.exists()) {
                signingConfig = signingConfigs.getByName("release")
            }
        }
        release {
            // R8 strips classes that the engine and plugin registration reach by
            // name; a stripped class is a blank first frame, not a build error.
            // The Dart code is the app; the Java here is a thin shell.
            isMinifyEnabled = false
            isShrinkResources = false
            signingConfig = if (keystorePropertiesFile.exists()) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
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
