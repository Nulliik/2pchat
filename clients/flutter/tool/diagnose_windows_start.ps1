# Starts the debug Windows build with one profile and reports whether it stays up.
# Writes logs\start-<time>.txt with exit code, stdout/stderr and recent crash events.
param([string]$Profile = 'alice', [int]$Seconds = 15)

$root = Resolve-Path (Join-Path $PSScriptRoot '..\..\..')
$exe = Join-Path $root 'clients\flutter\build\windows\x64\runner\Debug\twopchat_preview.exe'
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$report = Join-Path $root "logs\start-$stamp.txt"
$out = Join-Path $root "logs\start-$stamp.stdout.txt"
$err = Join-Path $root "logs\start-$stamp.stderr.txt"
$since = Get-Date

$process = Start-Process -FilePath $exe -ArgumentList "--profile=$Profile" -PassThru `
    -WorkingDirectory (Split-Path $exe) -RedirectStandardOutput $out -RedirectStandardError $err
Start-Sleep -Seconds $Seconds
$process.Refresh()
$lines = @("exe: $exe", "profile: $Profile", "pid: $($process.Id)", "exited: $($process.HasExited)")
if ($process.HasExited) { $lines += ('exitCode: 0x{0:X8}' -f $process.ExitCode) }
$lines += "--- application events since start"
$events = Get-WinEvent -FilterHashtable @{ LogName = 'Application'; StartTime = $since } -ErrorAction SilentlyContinue |
    Where-Object { $_.Message -match 'twopchat_preview|flutter_windows|2pchat_preview' }
foreach ($event in $events) { $lines += "[$($event.Id)] $($event.ProviderName): $($event.Message)" }
$lines += "--- dll next to exe"
$lines += (Get-ChildItem (Split-Path $exe) -Filter *.dll | ForEach-Object { $_.Name })
$lines | Set-Content -Encoding utf8 $report
$lines | Write-Host
Write-Host "report: $report"
