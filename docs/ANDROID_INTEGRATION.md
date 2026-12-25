# Android integration

How the Android build of the [Flutter client](../clients/flutter/README.md) is put together. Reviewed 2026-12-25 against `clients/flutter/android/app/build.gradle.kts`.

## Parts

| Part | Source | How it gets in |
| --- | --- | --- |
| Interface | `clients/flutter/lib` | Flutter build |
| Go core, `lib2pchat_preview.so` | `2pchatGO/android/core-go/cmd/2pchat-flutter` | Gradle task `buildPreviewCore`, for `arm64-v8a`, `armeabi-v7a` and `x86_64` |
| Yggdrasil node, `libgojni.so` | `2pchatGO/android/app/libs/yggdrasil.aar` | Gradle dependency |
| User-space network stack for Yggdrasil | three Kotlin files of `2pchatGO/android/app/src/main/java/com/example/twopchat/yggdrasil` | Gradle task `syncPreviewMesh` copies them |
| Tor | `info.guardianproject:tor-android` | Gradle dependency |
| Tor bridges, `liblyrebird.so` | `org.briarproject:lyrebird-android` | Gradle task `unpackBridgeTransport`, checked by SHA-256 |
| Routes, background service, notifications, media, storage keys | `clients/flutter/android/app/src/main/kotlin` | Gradle |

Go and the Android NDK are required: the build stops when the core cannot be built. Dart calls the core through FFI (`lib/engine/engine_native.dart`); keys and protocol frames do not reach Dart.

Native libraries are linked for 16 KiB pages, see [ANDROID_16KB.md](../2pchatGO/android/docs/ANDROID_16KB.md).

## Former clients

The [Kotlin client](../2pchatGO/android/README.md) in `2pchatGO/android/app` is no longer developed. It calls the same core through JNI (`cmd/lib2pcore`, `NativeBridge`). The Chaquopy client was removed on 2026-09-09 and the Python client on 2026-12-02; their sources remain in Git history.
