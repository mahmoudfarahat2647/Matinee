plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val releaseSigningEnv = linkedMapOf(
    "ANDROID_KEYSTORE_PATH" to System.getenv("ANDROID_KEYSTORE_PATH"),
    "ANDROID_KEYSTORE_PASSWORD" to System.getenv("ANDROID_KEYSTORE_PASSWORD"),
    "ANDROID_KEY_ALIAS" to System.getenv("ANDROID_KEY_ALIAS"),
    "ANDROID_KEY_PASSWORD" to System.getenv("ANDROID_KEY_PASSWORD"),
)
val missingSigningEnv = releaseSigningEnv.filterValues { it.isNullOrBlank() }.keys
val hasReleaseSigning = missingSigningEnv.isEmpty()
if (missingSigningEnv.isNotEmpty() && missingSigningEnv.size < releaseSigningEnv.size) {
    throw GradleException(
        "Incomplete release signing configuration. Missing: ${missingSigningEnv.joinToString(", ")}",
    )
}
val releaseKeystoreFile = if (hasReleaseSigning) {
    file(releaseSigningEnv.getValue("ANDROID_KEYSTORE_PATH")!!).also {
        if (!it.isFile) {
            throw GradleException("ANDROID_KEYSTORE_PATH does not point to a file: ${it.path}")
        }
    }
} else {
    null
}

android {
    namespace = "com.example.downloader"
    compileSdk = 36
    // ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.example.downloader"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = 34
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    packaging {
        jniLibs {
            // Python, FFmpeg and QuickJS are executed as files, so they must
            // be extracted on install. The *.zip.so files are archives.
            useLegacyPackaging = true
            keepDebugSymbols += "**/*.zip.so"
        }
    }

    signingConfigs {
        if (hasReleaseSigning) {
            create("release") {
                storeFile = releaseKeystoreFile
                storePassword = releaseSigningEnv.getValue("ANDROID_KEYSTORE_PASSWORD")
                keyAlias = releaseSigningEnv.getValue("ANDROID_KEY_ALIAS")
                keyPassword = releaseSigningEnv.getValue("ANDROID_KEY_PASSWORD")
            }
        }
    }

    buildTypes {
        release {
            // Uses the fixed key when all signing env vars are set (CI releases);
            // falls back to debug keys for local runs and builds without secrets.
            signingConfig = if (hasReleaseSigning) {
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

dependencies {
    // GPL-3.0; see LICENSE.
    implementation("io.github.junkfood02.youtubedl-android:library:0.18.1")
    implementation("io.github.junkfood02.youtubedl-android:ffmpeg:0.18.1")
}

// Workaround: receive_sharing_intent 1.9.0 declares `compileSdk 37`, but the
// only published Platform 37 package ("37.0") ships metadata AGP cannot
// resolve as android-37. The plugin uses no API above 33, so pin it to the
// installed SDK 36 instead of failing the whole build.
rootProject.subprojects {
    if (name == "receive_sharing_intent") {
        afterEvaluate {
            extensions.configure<com.android.build.api.dsl.LibraryExtension> {
                compileSdk = 36
            }
        }
    }
}
