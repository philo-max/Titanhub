import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// --- Release signing ---------------------------------------------------------
// Priority:
//   1. CI environment variables: ANDROID_KEYSTORE_PATH, ANDROID_KEYSTORE_PASSWORD,
//      ANDROID_KEY_ALIAS, ANDROID_KEY_PASSWORD (see docs/android-signing.md)
//   2. Local key.properties file (android/key.properties — git-ignored, use
//      key.properties.example as the template)
//   3. Debug signing fallback — local development only. APKs signed this way
//      CANNOT be installed over a release-signed build (and CI runners mint a
//      fresh debug key every run), so never distribute a debug-signed APK.
val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
}

val envKeystorePath = System.getenv("ANDROID_KEYSTORE_PATH")
val useEnvKeystore = !envKeystorePath.isNullOrBlank()
val useFileKeystore = keystoreProperties.getProperty("storeFile") != null
val hasReleaseSigning = useEnvKeystore || useFileKeystore

if (useEnvKeystore) {
    val missing = listOf("ANDROID_KEYSTORE_PASSWORD", "ANDROID_KEY_ALIAS", "ANDROID_KEY_PASSWORD")
        .filter { System.getenv(it).isNullOrBlank() }
    if (missing.isNotEmpty()) {
        throw GradleException(
            "ANDROID_KEYSTORE_PATH is set but these signing env vars are missing: ${missing.joinToString()}. " +
                "See docs/android-signing.md."
        )
    }
} else if (useFileKeystore) {
    val missing = listOf("keyAlias", "keyPassword", "storePassword")
        .filter { keystoreProperties.getProperty(it) == null }
    if (missing.isNotEmpty()) {
        throw GradleException(
            "key.properties sets storeFile but is missing: ${missing.joinToString()}. See docs/android-signing.md."
        )
    }
} else {
    logger.warn(
        "\n" +
            "================================================================================\n" +
            "WARNING: No Android release signing configured — release builds will be signed\n" +
            "with the DEBUG key. Such APKs cannot update a release-signed install (and CI\n" +
            "debug keys change every run). Configure key.properties or the ANDROID_KEYSTORE_*\n" +
            "environment variables before distributing. See docs/android-signing.md.\n" +
            "================================================================================"
    )
}

android {
    namespace = "com.titanhub.titanhub"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    signingConfigs {
        create("release") {
            if (useEnvKeystore) {
                storeFile = file(envKeystorePath!!)
                storePassword = System.getenv("ANDROID_KEYSTORE_PASSWORD")
                keyAlias = System.getenv("ANDROID_KEY_ALIAS")
                keyPassword = System.getenv("ANDROID_KEY_PASSWORD")
            } else if (useFileKeystore) {
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
                storePassword = keystoreProperties.getProperty("storePassword")
                storeFile = file(keystoreProperties.getProperty("storeFile"))
            }
        }
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.titanhub.titanhub"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {
            signingConfig = if (hasReleaseSigning) {
                signingConfigs.getByName("release")
            } else {
                // Fallback so `flutter run --release` keeps working locally.
                // Never distribute a build signed this way (see warning above).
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
