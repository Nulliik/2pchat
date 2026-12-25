# Former Android client (Kotlin)

This client is no longer developed. The main client is [clients/flutter](../../clients/flutter/README.md).

Kotlin/Jetpack Compose owns UI, relay, groups and SQLCipher storage; [core-go](core-go/README.md) owns native sessions, crypto and transport through CGO/JNI.

The Android build of the Flutter client still takes files from this tree, so they cannot be removed with the rest:

- `core-go/`, the whole core;
- `app/libs/yggdrasil.aar`;
- `YggdrasilUserSpaceStack.kt`, `MeshTransport.kt` and `UdpRelaySessions.kt` in `app/src/main/java/com/example/twopchat/yggdrasil`.

## Build inputs

Source-controlled configuration currently declares:

| Input | Value / source |
| --- | --- |
| Go | see [go.mod](core-go/go.mod) |
| Gradle wrapper | `9.5.0` in [gradle-wrapper.properties](gradle/wrapper/gradle-wrapper.properties) |
| Android Gradle Plugin / Kotlin | `9.3.1` / `2.3.20` in [libs.versions.toml](gradle/libs.versions.toml) |
| JVM toolchain | 17 in [app/build.gradle.kts](app/build.gradle.kts) |
| Android SDK | compile 37, target 36, minimum 24 |
| NDK | `26.3.11579264` |
| Application ID | `com.example.twopchat.go`; QA override: `groupQaApplicationId` |
| App version | `0.0.9.5`, code 35 |

These are repository settings, not a new toolchain compatibility certification. Install the declared SDK/NDK and provide `ANDROID_NDK_HOME` or `ANDROID_NDK_ROOT`. Gradle builds native libraries through `buildGoCoreBinaries`; that task is skipped if the NDK is absent, so an APK build alone must not be treated as proof of a fresh Go build.

## Build and test

From `2pchatGO/android` in PowerShell:

```powershell
Push-Location core-go
go build ./...
go test ./...
Pop-Location
.\gradlew.bat testDebugUnitTest assembleDebug
```

On POSIX use `./gradlew`. Host `go build` validates Go packages; it does not generate the Android JNI binaries. Gradle handles the Android cross-compilation (via Make on POSIX and PowerShell on Windows).

APK: `app/build/outputs/apk/debug/app-debug.apk`.

Android instrumentation requires a device/emulator.

## CI scope

[android-release.yml](../../.github/workflows/android-release.yml) builds this tree on `ci-v*` tags or manual dispatch. It assembles a debug APK and runs no tests. [android-legacy.yml](../../.github/workflows/android-legacy.yml) runs the unit tests and lint when files of this client change.

## Documents

- [Documentation index](../../docs/README.md)
- [ADR 001: Primary Android tree](docs/ADR_001_PRIMARY_ANDROID_TREE.md)
- [ADR 002: JNI contract](docs/ADR_002_JNI_BRIDGE_SAFETY_CONTRACT.md)
- [ADR 003: Testing and CI](docs/ADR_003_TESTING_AND_CI_REPRODUCIBILITY.md)
- [Engineering rules](RULES.md), [security policy](SECURITY.md)

## Diagnostic reports for GitHub

Open **Settings → Diagnostic report**, enable local collection, reproduce the
problem, then choose **Preview report**. Inspect the complete text before **Save
ZIP**, **Share ZIP**, or **Copy report**. Nothing is uploaded automatically.

Reports use coarse connection counters and crash categories, without raw logs,
addresses, contact identifiers, device models or timestamps. Publishing still
links the report to your GitHub account and issue text. Do not attach `app.log`,
logcat, system bugreports, or screenshots showing contacts or network details.

Counters reset on restart or Clear. One crash summary can survive a restart for
up to seven days; expiry is checked on startup/report access. Disable collection
to clear local collected reports. Saved/shared copies must be deleted separately.
Native counters require freshly built Go libraries; an older library is shown as
unavailable. See the [data contract and threat model](../../docs/BETA_TELEMETRY_ARCHITECTURE.md).
