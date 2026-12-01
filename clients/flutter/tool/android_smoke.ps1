# Installs the debug APK on every running emulator and checks that the app
# starts, keeps its foreground service and survives leaving the window.
# Usage from the repository root:
#   powershell -ExecutionPolicy Bypass -File clients\flutter\tool\android_smoke.ps1
param([string]$Apk = '')

$ErrorActionPreference = 'Continue'
$root = Resolve-Path (Join-Path $PSScriptRoot '..\..\..')
if (-not $Apk) { $Apk = Join-Path $root 'clients\flutter\build\app\outputs\flutter-apk\app-debug.apk' }
$package = 'org.twopchat.twopchat_preview'
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$logs = Join-Path $root "logs\android-smoke-$stamp"
New-Item -ItemType Directory -Force -Path $logs | Out-Null
$summary = Join-Path $logs 'summary.txt'

function Note([string]$line) {
    Add-Content -Encoding utf8 -Path $summary -Value $line
    Write-Host $line
}

function Check([string]$device, [string]$name, [bool]$ok, [string]$detail = '') {
    $result = if ($ok) { 'PASS' } else { 'FAIL' }
    Note ("{0,-16} {1,-34} {2} {3}" -f $device, $name, $result, $detail)
}

function ServiceRunning([string]$device) {
    $out = adb -s $device shell dumpsys activity services $package 2>&1 | Out-String
    return $out -match 'EngineKeeperService' -and $out -match 'isForeground=true'
}

function ProcessId([string]$device) {
    return ((adb -s $device shell pidof $package 2>&1) | Out-String).Trim()
}

if (-not (Test-Path $Apk)) { Note "missing APK: $Apk"; exit 1 }
$devices = (adb devices) | Select-String '^(emulator-\d+)\s+device' | ForEach-Object { $_.Matches[0].Groups[1].Value }
if (-not $devices) { Note 'no emulator'; exit 1 }

foreach ($device in $devices) {
    adb -s $device install -r $Apk *> (Join-Path $logs "$device-install.txt")
    Check $device 'install' ($LASTEXITCODE -eq 0)
    adb -s $device shell pm grant $package android.permission.POST_NOTIFICATIONS 2>&1 | Out-Null
    adb -s $device logcat -c
    adb -s $device shell am force-stop $package
    adb -s $device shell am start -W -n "$package/.MainActivity" *> (Join-Path $logs "$device-start.txt")
    Start-Sleep -Seconds 8
    $pid1 = ProcessId $device
    Check $device 'process after start' ($pid1 -ne '') "pid=$pid1"
    Check $device 'foreground service after start' (ServiceRunning $device)
    $opened = (adb -s $device logcat -d -s 2PChat:I 2>&1 | Out-String)
    Check $device 'engine opened' ($opened -match 'engine opened') (($opened -split "`n" | Select-String 'engine') -join ' ')
    $ports = (adb -s $device shell run-as $package cat no_backup/engine/engine-ports.json 2>&1 | Out-String).Trim()
    Check $device 'engine kept a listening port' ($ports -match '"direct":\s*(\d+)') $ports
    if ($ports -match '"direct":\s*(\d+)') {
        $port = [int]$Matches[1]
        $hex = '{0:X4}' -f $port
        $tcp = (adb -s $device shell cat /proc/net/tcp /proc/net/tcp6 2>&1 | Out-String)
        $listening = $tcp -match (":$hex\s+0+:0000\s+0A")
        Check $device 'direct port is listening' $listening "port=$port"
    }

    adb -s $device shell input keyevent KEYCODE_HOME
    Start-Sleep -Seconds 15
    $pid2 = ProcessId $device
    Check $device 'process in background' ($pid2 -ne '' -and $pid2 -eq $pid1) "pid=$pid2"
    Check $device 'service in background' (ServiceRunning $device)

    adb -s $device shell am start -W -n "$package/.MainActivity" *> $null
    Start-Sleep -Seconds 4
    $pid3 = ProcessId $device
    Check $device 'same process after return' ($pid3 -eq $pid1) "pid=$pid3"

    $log = Join-Path $logs "$device-logcat.txt"
    adb -s $device logcat -d *> $log
    $crash = Select-String -Path $log -Pattern 'FATAL EXCEPTION|AndroidRuntime: Process|Fatal signal' -Quiet
    $flutterErrors = Select-String -Path $log -Pattern 'E/flutter' | Select-Object -First 5
    Check $device 'no crash in logcat' (-not $crash)
    Check $device 'no Dart errors in logcat' (-not $flutterErrors) ($flutterErrors -join ' | ')
}
Note "logs: $logs"
