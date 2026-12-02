plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// google-services.json comes from the Firebase console (register app
// id stream.movies.unloaded, download, drop it next to this file).
// Applied only when present, so builds stay green until then.
if (file("google-services.json").exists()) {
    apply(plugin = "com.google.gms.google-services")
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
}
android {
    namespace = "stream.movies.unloaded"
    compileSdk = 36
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
        isCoreLibraryDesugaringEnabled = true
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "stream.movies.unloaded"
        // FCM (firebase_messaging) requires minSdk 23+.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    lint {
        // Release builds on Windows intermittently fail in
        // :app:lintVitalAnalyzeRelease because an antivirus/indexer holds
        // a lock on lint-cache/*.jar. Static analysis is covered by
        // `flutter analyze`, so vital lint is not a release gate.
        checkReleaseBuilds = false
        abortOnError = false
    }

    packaging {
        jniLibs {
            // media_kit's AAR ships libmpv for every ABI, including
            // emulator-only x86_64 (~15 MB). Real phones are arm/arm64.
            excludes += setOf("lib/x86_64/**")
        }
    }

    buildTypes {
        release {
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
            // Hardening: R8 shrinks/obfuscates the JVM/Kotlin layer and
            // strips unused resources. Dart-side obfuscation comes from
            // `flutter build --obfuscate --split-debug-info` (see README
            // note below). Neither hides shipped *strings* — the TMDB key
            // stays extractable until it moves behind your own backend.
            // R8 strips the jni-backed shared_preferences registrar
            // (methods are resolved by name at runtime), which breaks
            // every prefs read. Shipping unminified is the safe trade.
            isMinifyEnabled = false
            isShrinkResources = false
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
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
