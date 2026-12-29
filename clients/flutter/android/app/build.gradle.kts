import java.security.MessageDigest
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val goCore = rootProject.file("../../../2pchatGO/android/core-go")
val asrOutput = layout.buildDirectory.dir("generated/voiceAsr")
val previewLibraries = layout.buildDirectory.dir("generated/previewJniLibs")

// The bridge transport executable, pinned by hash.
val bridgeTransport by configurations.creating
val bridgeLibraries = layout.buildDirectory.dir("generated/bridgeJniLibs")
val unpackBridgeTransport by tasks.registering(Sync::class) {
    from(bridgeTransport.elements.map { files -> files.map { zipTree(it) } }) { include("**/*.so") }
    into(bridgeLibraries)
    doFirst {
        val digest = MessageDigest.getInstance("SHA-256").digest(bridgeTransport.singleFile.readBytes())
        check(digest.joinToString("") { "%02x".format(it) } ==
            "2d70a38393ee6f1760a65a33dd971210efa06b5a355ebea829196b61fd9fd11a") { "Lyrebird artifact checksum mismatch" }
    }
}

android {
    namespace = "org.twopchat.twopchat_preview"
    compileSdk = 37 // Required by the bundled tor-android AAR.
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "org.twopchat.twopchat_preview"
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

    sourceSets.getByName("main").assets.srcDir(asrOutput.get().dir("assets"))
    sourceSets.getByName("main").jniLibs.srcDir(asrOutput.get().dir("jniLibs"))
    // Let Android map the weights directly while keeping Flutter's kernel_blob.bin compressed.
    androidResources.noCompress += listOf("tzf", "onnx", "tinylid.bin")
    sourceSets.getByName("main").jniLibs.srcDir(previewLibraries.get().asFile)
    sourceSets.getByName("main").jniLibs.srcDir(bridgeLibraries.get().asFile)
    packaging.jniLibs.keepDebugSymbols.add("**/liblyrebird.so")
    packaging.jniLibs.useLegacyPackaging = true // Android launches bundled libtor.so as an executable.

    // Not in the repository; see README.md.
    val signing = rootProject.file("key.properties")
    if (signing.isFile) {
        val values = Properties().apply { signing.inputStream().use(::load) }
        signingConfigs.create("release") {
            storeFile = rootProject.file(values.getProperty("storeFile"))
            storePassword = values.getProperty("storePassword")
            keyAlias = values.getProperty("keyAlias")
            keyPassword = values.getProperty("keyPassword")
        }
    }

    // Tests of the Yggdrasil stack reach android.util.Log.
    testOptions.unitTests.isReturnDefaultValues = true

    buildTypes {
        release {
            // Local sideloadable release builds use the Android debug key until
            // a private release key is configured. Android cannot install an
            // unsigned APK; replace this fallback with the release key before
            // publishing so later updates use the same signing identity.
            signingConfig = signingConfigs.findByName("release")
                ?: signingConfigs.getByName("debug")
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

val previewNdk = androidComponents.sdkComponents.ndkDirectory
val buildPreviewCore by tasks.registering {
    inputs.files(goCore.resolve("go.mod"), goCore.resolve("go.sum"))
    inputs.dir(goCore.resolve("pkg"))
    inputs.dir(goCore.resolve("cmd/2pchat-flutter"))
    inputs.file(previewNdk.map { it.file("source.properties") })
    outputs.dir(previewLibraries)
    doLast {
        val hostOS = System.getProperty("os.name").lowercase()
        val hostTag = when {
            hostOS.startsWith("windows") -> "windows-x86_64"
            hostOS.startsWith("mac") -> "darwin-x86_64"
            else -> "linux-x86_64"
        }
        val binary = if (hostTag.startsWith("windows")) "clang.exe" else "clang"
        val clang = previewNdk.get().asFile.resolve("toolchains/llvm/prebuilt/$hostTag/bin/$binary")
        check(clang.isFile) { "Android NDK compiler missing: $clang" }
        val targets = listOf(
            Triple("x86_64", "amd64", "x86_64-linux-android24"),
            Triple("arm64-v8a", "arm64", "aarch64-linux-android24"),
            Triple("armeabi-v7a", "arm", "armv7a-linux-androideabi24"),
        )
        for ((abi, arch, triple) in targets) {
            val output = previewLibraries.get().asFile.resolve("$abi/lib2pchat_preview.so")
            output.parentFile.mkdirs()
            val process = ProcessBuilder(
                "go", "build", "-trimpath", "-buildmode=c-shared",
                "-ldflags=-s -w -extldflags=-Wl,-z,max-page-size=16384",
                "-o", output.absolutePath, "./cmd/2pchat-flutter",
            ).directory(goCore).inheritIO()
            process.environment().putAll(mapOf(
                "GOOS" to "android", "GOARCH" to arch, "CGO_ENABLED" to "1",
                "CC" to "\"${clang.absolutePath.replace('\\', '/')}\" --target=$triple",
            ))
            if (arch == "arm") process.environment()["GOARM"] = "7"
            check(process.start().waitFor() == 0) { "Go preview core failed for $abi" }
            output.resolveSibling("lib2pchat_preview.h").delete()
        }
    }
}

val buildVoiceAsr by tasks.registering {
    val script = rootProject.file("../tool/build_tinyasr.py")
    inputs.file(goCore.resolve("pkg/engine/speech_models.json"))
    inputs.files(script, rootProject.file("../tool/build_tinyasr.sha256"), file("src/main/cpp/transcribe.c"))
    inputs.file(previewNdk.map { it.file("source.properties") })
    outputs.dir(asrOutput)
    doLast {
        val os = System.getProperty("os.name").lowercase()
        val windows = os.startsWith("windows")
        val host = if (windows) "windows" else if (os.startsWith("mac")) "darwin" else "linux"
        val bin = previewNdk.get().asFile.resolve("toolchains/llvm/prebuilt/$host-x86_64/bin")
        val clang = bin.resolve(if (windows) "clang.exe" else "clang")
        val process = ProcessBuilder(
            if (windows) "python" else "python3", script.absolutePath, clang.absolutePath,
            asrOutput.get().asFile.absolutePath,
        ).redirectErrorStream(true).start()
        process.inputStream.bufferedReader().useLines { lines -> lines.forEach { logger.lifecycle(it) } }
        check(process.waitFor() == 0) { "TinyASR build failed. See clients/flutter/README.md" }
    }
}

tasks.named("preBuild") { dependsOn(buildPreviewCore, unpackBridgeTransport, buildVoiceAsr) }

dependencies {
    implementation(files("libs/yggdrasil.aar"))
    implementation("info.guardianproject:tor-android:0.4.9.11")
    implementation("com.journeyapps:zxing-android-embedded:4.3.0")
    testImplementation("junit:junit:4.13.2")
    bridgeTransport("org.briarproject:lyrebird-android:0.6.2")
}
