# Runs the 2PChat verification set on a Windows host and writes one log per step.
# Usage from the repository root:
#   powershell -ExecutionPolicy Bypass -File clients\flutter\tool\verify_windows.ps1 [-Launch]
# -GoOnly runs only the Go checks.
# -Stress repeats the network packages under the race detector to expose flaky timing.
# The exit code is 1 when any step failed.
# -Launch also starts two Windows windows (profiles alice and bob) after a successful build.
param([switch]$Launch, [switch]$SkipRace, [switch]$GoOnly, [switch]$Stress, [string]$FlutterRoot = '')

$ErrorActionPreference = 'Continue'
$root = Resolve-Path (Join-Path $PSScriptRoot '..\..\..')
$flutterDir = Join-Path $root 'clients\flutter'
$goDir = Join-Path $root '2pchatGO\android\core-go'
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$logs = Join-Path $root "logs\verify-$stamp"
New-Item -ItemType Directory -Force -Path $logs | Out-Null
$summary = Join-Path $logs 'summary.txt'

# Flutter is often installed outside PATH; use an explicit root, the project's
# local.properties, or the project toolchain folder, in that order.
if (-not (Get-Command flutter -ErrorAction SilentlyContinue)) {
    $candidates = @($FlutterRoot)
    $props = Join-Path $flutterDir 'android\local.properties'
    if (Test-Path $props) {
        $line = Select-String -Path $props -Pattern '^flutter\.sdk=(.+)$' | Select-Object -First 1
        if ($line) { $candidates += ($line.Matches[0].Groups[1].Value -replace '\\\\', '\') }
    }
    $candidates += (Join-Path $env:LOCALAPPDATA '2pchat-toolchains\flutter')
    foreach ($candidate in $candidates) {
        if ($candidate -and (Test-Path (Join-Path $candidate 'bin\flutter.bat'))) {
            $env:PATH = (Join-Path $candidate 'bin') + ';' + $env:PATH
            break
        }
    }
}
$script:failed = @()
"verify $stamp" | Set-Content -Encoding utf8 $summary

function Note([string]$line) {
    Add-Content -Encoding utf8 -Path $summary -Value $line
    Write-Host $line
}

function Step([string]$name, [string]$dir, [scriptblock]$body) {
    $log = Join-Path $logs "$name.log"
    Push-Location $dir
    $start = Get-Date
    try {
        & $body *>&1 | Out-File -Encoding utf8 $log
        $code = $LASTEXITCODE
    } catch {
        $_ | Out-File -Append -Encoding utf8 $log
        $code = 1
    } finally {
        Pop-Location
    }
    $seconds = [int]((Get-Date) - $start).TotalSeconds
    $result = if ($code -eq 0) { 'PASS' } else { "FAIL($code)" }
    $line = "{0,-28} {1,-10} {2}s" -f $name, $result, $seconds
    Add-Content -Encoding utf8 -Path $summary -Value $line
    Write-Host $line
    if ($code -ne 0) { $script:failed += $name }
    return ($code -eq 0)
}

function Finish {
    if ($script:failed) { Note ("failed: " + ($script:failed -join ', ')) }
    Note "logs: $logs"
    exit $(if ($script:failed) { 1 } else { 0 })
}

Step 'tools' $root {
    foreach ($tool in 'go', 'flutter', 'adb', 'gcc') {
        $cmd = Get-Command $tool -ErrorAction SilentlyContinue
        "{0}: {1}" -f $tool, ($(if ($cmd) { $cmd.Source } else { 'missing' }))
    }
    go version; flutter --version; adb devices -l
    $global:LASTEXITCODE = 0
} | Out-Null

Step 'go-build' $goDir { go build ./... } | Out-Null
Step 'go-vet' $goDir { go vet ./... } | Out-Null
Step 'go-test' $goDir { go test -count=1 ./... -timeout 10m } | Out-Null
if (-not $SkipRace) {
    $env:CGO_ENABLED = '1'
    Step 'go-test-race' $goDir { go test -count=1 -race ./... -timeout 15m } | Out-Null
}

if ($Stress) {
    $env:CGO_ENABLED = '1'
    Step 'go-stress' $goDir { go test -race -count=15 ./pkg/engine ./pkg/session ./pkg/preview -timeout 90m } | Out-Null
}
if ($GoOnly) { Finish }

$meshDir = Join-Path $flutterDir 'windows\mesh_go'
Step 'mesh-vet' $meshDir { go vet ./... } | Out-Null
Step 'mesh-test' $meshDir { go test -count=1 ./... } | Out-Null

Step 'flutter-pub-get' $flutterDir { flutter pub get } | Out-Null
Step 'flutter-analyze' $flutterDir { flutter analyze } | Out-Null
Step 'flutter-test' $flutterDir { flutter test } | Out-Null
# A running debug window locks the exe (LNK1168). Stop only instances started
# from this build folder; other installations are left alone.
$buildExe = Join-Path $flutterDir 'build\windows\x64\runner\Debug\twopchat_preview.exe'
Get-Process twopchat_preview -ErrorAction SilentlyContinue |
    Where-Object { $_.Path -and ($_.Path -ieq $buildExe) } |
    ForEach-Object { Note ("stopped running test window pid " + $_.Id); Stop-Process -Id $_.Id -Force }
Start-Sleep -Milliseconds 500
Step 'integration-sqlcipher' $flutterDir {
    flutter test integration_test/sqlcipher_test.dart -d windows
} | Out-Null
Step 'integration-windows' $flutterDir {
    flutter test integration_test/peer_history_test.dart -d windows
} | Out-Null
Step 'integration-engine' $flutterDir {
    flutter test integration_test/engine_test.dart -d windows
} | Out-Null
Step 'integration-hub' $flutterDir {
    flutter test integration_test/messenger_hub_test.dart -d windows
} | Out-Null
Step 'integration-groups' $flutterDir {
    flutter test integration_test/groups_test.dart -d windows
} | Out-Null
Step 'integration-pictures' $flutterDir {
    flutter test integration_test/pictures_test.dart -d windows
} | Out-Null
Step 'integration-lock' $flutterDir {
    flutter test integration_test/lock_test.dart -d windows
} | Out-Null
Step 'integration-media' $flutterDir {
    flutter test integration_test/media_test.dart -d windows
} | Out-Null
Step 'integration-voice' $flutterDir {
    flutter test integration_test/voice_transcription_test.dart -d windows
} | Out-Null
# `flutter test -d windows` leaves its own entry point in this build folder, so
# the application must be built last or -Launch starts a hidden test harness.
$windowsBuilt = Step 'flutter-build-windows' $flutterDir { flutter build windows --debug }
$apkBuilt = Step 'flutter-build-apk' $flutterDir { flutter build apk --debug --target-platform android-x64 }

Step 'android-unit-test' (Join-Path $flutterDir 'android') { .\gradlew.bat :app:testDebugUnitTest } | Out-Null

if ($apkBuilt) {
    $apk = Join-Path $flutterDir 'build\app\outputs\flutter-apk\app-debug.apk'
    $emulators = (adb devices) | Select-String '^(emulator-\d+)\s+device' | ForEach-Object { $_.Matches[0].Groups[1].Value }
    foreach ($device in $emulators) {
        Step "install-$device" $flutterDir { adb -s $device install -r $apk } | Out-Null
    }
    if (-not $emulators) { Note 'install-apk                  UNVERIFIED no emulator' }
}

if ($Launch -and $windowsBuilt) {
    $exe = Join-Path $flutterDir 'build\windows\x64\runner\Debug\twopchat_preview.exe'
    Start-Process -FilePath $exe -ArgumentList '--profile=alice'
    Start-Process -FilePath $exe -ArgumentList '--profile=bob'
    Note 'launch                       started alice and bob'
}

Finish
