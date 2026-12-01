# Adds Start menu shortcuts for the debug Windows build and the Android emulator
# window, so desktop automation tools can be granted access to them by name.
# Remove them later with: register_test_shortcuts.ps1 -Remove
param([switch]$Remove)

$folder = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\2PChat Dev'
if ($Remove) {
    if (Test-Path $folder) { Remove-Item -Recurse -Force $folder }
    Write-Host "Removed $folder"
    return
}

$root = Resolve-Path (Join-Path $PSScriptRoot '..')
$targets = @{
    '2PChat Preview Debug' = Join-Path $root 'build\windows\x64\runner\Debug\twopchat_preview.exe'
    'Android Emulator Window' = Join-Path $env:LOCALAPPDATA 'Android\Sdk\emulator\qemu\windows-x86_64\qemu-system-x86_64.exe'
}
New-Item -ItemType Directory -Force -Path $folder | Out-Null
$shell = New-Object -ComObject WScript.Shell
foreach ($name in $targets.Keys) {
    $target = $targets[$name]
    if (-not (Test-Path $target)) { Write-Host "missing: $target"; continue }
    $link = $shell.CreateShortcut((Join-Path $folder "$name.lnk"))
    $link.TargetPath = $target
    $link.WorkingDirectory = Split-Path $target
    $link.Save()
    Write-Host "added: $name -> $target"
}
