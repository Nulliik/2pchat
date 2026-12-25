# Puts the package in the folder release in place of a damaged copy of itself, the way
# the application updates itself, and checks that the result is whole and starts.
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
$package = @(Get-ChildItem (Join-Path $root 'release/2PChat-Preview-*-windows-x64.zip'))
if ($package.Count -ne 1) { throw 'One Windows package was expected.' }
$work = Join-Path ([IO.Path]::GetTempPath()) ('2pchat-update-' + [Guid]::NewGuid().ToString('N'))
$new = Join-Path $work 'new'
$old = Join-Path $work 'old'
Add-Type -AssemblyName System.IO.Compression.FileSystem
$app = $null
try {
    [IO.Compression.ZipFile]::ExtractToDirectory($package[0].FullName, $new)
    Copy-Item -Recurse $new $old
    Set-Content -Encoding ascii (Join-Path $old 'flutter_windows.dll') 'old'
    Remove-Item (Join-Path $old '2pchat_mesh.exe')

    $running = Start-Process powershell -ArgumentList '-NoProfile', '-Command', 'Start-Sleep 5' -PassThru -WindowStyle Hidden
    $helper = Start-Process (Join-Path $new '2pchat_update.exe') -ArgumentList '-pid', $running.Id, '-to', "`"$old`"" -PassThru
    # Reading the handle keeps the exit code.
    $null = $helper.Handle
    if (-not $helper.WaitForExit(120000)) { $helper.Kill(); throw 'The update did not end.' }
    if ($helper.ExitCode -ne 0) { throw "The update failed: $($helper.ExitCode)" }
    if (-not $running.HasExited) { throw 'The update did not wait for the application.' }

    foreach ($file in Get-ChildItem $new -Recurse -File) {
        $copy = Join-Path $old $file.FullName.Substring($new.Length + 1)
        if ((Get-FileHash $file.FullName).Hash -ne (Get-FileHash $copy).Hash) { throw "Not replaced: $copy" }
    }
    if (Get-ChildItem $old -Force -Filter '.previous-*') { throw 'Old files were left.' }

    Start-Sleep 5
    $app = Get-Process twopchat_preview -ErrorAction SilentlyContinue |
        Where-Object { $_.Path -eq (Join-Path $old 'twopchat_preview.exe') }
    if (-not $app) { throw 'The updated application does not run.' }
    Write-Host 'Updated, and the new version runs.'
} finally {
    if ($app) { $app | Stop-Process -Force; Start-Sleep 2 }
    Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
}
