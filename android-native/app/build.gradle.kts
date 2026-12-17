import java.util.Properties

plugins {
    id("com.android.application") version "8.13.2"
    id("org.jetbrains.kotlin.android") version "2.2.20"
    id("org.jetbrains.kotlin.plugin.compose") version "2.2.20"
}

val repo = rootProject.projectDir.parentFile
val legacyApp = repo.resolve("android/app")
val abi = "arm64-v8a"
val libraries = legacyApp.resolve("src/main/jniLibs")
val release = Regex("""(?m)^version:\s*([0-9.]+)\+(\d+)\s*$""")
    .find(repo.resolve("pubspec.yaml").readText()) ?: error("Missing Auralis release version")
// Use the same build-time Telegram application credentials as Flutter.
val telegramApiId = providers.environmentVariable("TELEGRAM_API_ID").orNull.orEmpty().trim()
val telegramApiHash = providers.environmentVariable("TELEGRAM_API_HASH").orNull.orEmpty().trim()
require((telegramApiId.isEmpty() && telegramApiHash.isEmpty()) ||
    ((telegramApiId.toLongOrNull() ?: 0L) in 1L..2147483647L && telegramApiHash.matches(Regex("[a-fA-F0-9]{32}")))) {
    "Telegram build credentials must be a valid ID and 32-character hash, or both empty."
}
val signingFile = repo.resolve("android/key.properties")
val signing = Properties().apply {
    if (signingFile.isFile) signingFile.inputStream().use { load(it) }
}

android {
    namespace = "com.auralis.siam"
    compileSdk = 36
    buildToolsVersion = "36.0.0"
    ndkVersion = "28.2.13676358"
    defaultConfig {
        applicationId = "com.auralis.siam"
        minSdk = 24
        targetSdk = 36
        versionName = release.groupValues[1]
        versionCode = release.groupValues[2].toInt() + 2000
        ndk.abiFilters.add(abi)
        externalNativeBuild {
            cmake {
                arguments += "-DAURALIS_MPV_LIBRARY=${libraries.resolve("$abi/libmpv.so")}"
                arguments += "-DAURALIS_CORE_LIBRARY=${libraries.resolve("$abi/libauralis_core.so")}"
            }
        }
        buildConfigField("String", "TELEGRAM_API_ID", "\"$telegramApiId\"")
        buildConfigField("String", "TELEGRAM_API_HASH", "\"$telegramApiHash\"")
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
    }
    externalNativeBuild {
        cmake {
            path = project.file("src/main/cpp/CMakeLists.txt")
            version = "3.22.1"
        }
    }
    if (signingFile.isFile) {
        signingConfigs.create("release") {
            storeFile = signingFile.parentFile.resolve(signing.getProperty("storeFile"))
            storePassword = signing.getProperty("storePassword")
            keyAlias = signing.getProperty("keyAlias")
            keyPassword = signing.getProperty("keyPassword")
        }
    }
    buildTypes {
        debug {
            applicationIdSuffix = ".native.debug"
        }
        release {
            if (signingFile.isFile) signingConfig = signingConfigs.getByName("release")
        }
    }
    buildFeatures { compose = true; buildConfig = true }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    sourceSets["main"].java.srcDirs(
        repo.resolve("native/bindings/kotlin/src/main/java"),
    )
    sourceSets["main"].jniLibs.srcDir(layout.buildDirectory.dir("runtime-libraries"))
    sourceSets["main"].res.srcDir(layout.buildDirectory.dir("shared-res"))
    sourceSets["main"].assets.srcDir(layout.buildDirectory.dir("shared-assets"))
    packaging.jniLibs.useLegacyPackaging = false
}

kotlin {
    compilerOptions { jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17 }
    sourceSets["main"].kotlin.srcDirs(
        repo.resolve("native/bindings/kotlin/src/main/kotlin"),
        repo.resolve("android/shared/src/main/kotlin"),
    )
}

val prepareNativeInputs by tasks.registering(Sync::class) {
    from(libraries.resolve(abi)) {
        include("libtdjson.so", "libauralis_core.so", "libmpv.so")
        into(abi)
    }
    into(layout.buildDirectory.dir("runtime-libraries"))
}
val prepareSharedResources by tasks.registering(Sync::class) {
    from(legacyApp.resolve("src/main/res")) {
        include("mipmap-*/**", "drawable/ic_launcher_*", "xml/data_extraction_rules.xml", "xml/update_paths.xml")
    }
    into(layout.buildDirectory.dir("shared-res"))
}
val prepareVisualizerAssets by tasks.registering(Sync::class) {
    from(repo.resolve("native/material-icons")) { into("material-icons") }
    from(repo.resolve("assets/shaders/hdr-toys")) { into("hdr-toys") }
    from(repo.resolve("assets/visualizer")) { into("visualizer") }
    into(layout.buildDirectory.dir("shared-assets"))
}
tasks.named("preBuild").configure { dependsOn(prepareNativeInputs, prepareSharedResources, prepareVisualizerAssets) }
tasks.matching { it.name == "packageRelease" || it.name == "packageDebug" }.configureEach {
    doFirst {
        listOf("libtdjson.so", "libauralis_core.so", "libmpv.so").forEach {
            check(libraries.resolve("$abi/$it").isFile) { "Build $it using the Android tools in tool/." }
        }
    }
}
tasks.matching { it.name == "packageRelease" }.configureEach {
    doFirst {
        check(signingFile.isFile) { "Auralis release signing identity is required" }
        check(repo.resolve("native/material-icons/MaterialIcons-Regular.otf").isFile &&
            repo.resolve("native/material-icons/glyphs.json").isFile) { "Import the original Flutter MaterialIcons font using tool/import-flutter-material-icons.py" }
    }
}

dependencies {
    implementation("com.google.zxing:core:3.5.3")
    implementation("com.google.android.material:material:1.13.0")
    implementation("androidx.activity:activity-compose:1.12.0")
    implementation("androidx.lifecycle:lifecycle-viewmodel-ktx:2.10.0")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.10.0")
    implementation("androidx.compose.material3:material3:1.5.0-alpha01")
    implementation("androidx.media3:media3-exoplayer:1.8.0")
    implementation("androidx.media3:media3-session:1.8.0")
    implementation("androidx.media3:media3-ui:1.8.0")
    testImplementation("junit:junit:4.13.2")
    androidTestImplementation("androidx.test.ext:junit:1.2.1")
    androidTestImplementation("androidx.test:runner:1.6.2")
}
