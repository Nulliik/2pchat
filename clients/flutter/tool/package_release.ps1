# Builds what is published and checks that it says nothing about this computer.
# Usage from the repository root:
#   powershell -ExecutionPolicy Bypass -File clients\flutter\tool\package_release.ps1
# -Flutter names flutter.bat if it is not in PATH. Without
# clients\flutter\android\key.properties the APKs get the debug key of this computer.
# -Key names the file with the key that signs versions, -Notes a text about this one;
# without a key the result offers no update to anyone.
# The results lie in the folder release. The exit code is 1 when a step failed.
param([string]$Flutter = 'flutter', [string]$Key = '', [string]$Notes = '')

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$out = Join-Path $root 'release'
if (Test-Path -LiteralPath $out) { throw "Remove the previous results first: $out" }

# Dart keeps the path of the project in the program, so it is built from a drive
# of its own.
$drive = 'R','S','T','U','V','W','X','Y' |
    Where-Object { -not (Test-Path "${_}:\") } | Select-Object -First 1
if (-not $drive) { throw 'No free drive letter.' }
subst "${drive}:" $root
try {
    Push-Location "${drive}:\clients\flutter"
    try {
        # Other paths are in what an earlier build left.
        & $Flutter clean | Out-Null
        & $Flutter pub get
        if ($LASTEXITCODE -ne 0) { throw 'flutter pub get' }
        & $Flutter build windows --release --split-debug-info=build\symbols\windows
        if ($LASTEXITCODE -ne 0) { throw 'The Windows build failed.' }
        $runner = 'build\windows\x64\runner\Release'
        & (Join-Path $PSScriptRoot 'prepare_windows_tor.ps1') -RunnerDirectory $runner
        # Its caches cannot hold packages of another drive.
        & $Flutter build apk --release --split-per-abi --split-debug-info=build\symbols\android -P kotlin.incremental=false
        if ($LASTEXITCODE -ne 0) { throw 'The Android build failed.' }

        $version = ((Get-Content pubspec.yaml) -match '^version:')[0] -replace '^version:\s*([0-9.]+).*', '$1'
        New-Item -ItemType Directory -Path $out | Out-Null
        foreach ($notice in 'LICENSE.txt', 'THIRD_PARTY.md') {
            Copy-Item (Join-Path $root $notice) $runner
        }
        # A computer without Visual Studio may not have them.
        $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
        $studio = & $vswhere -latest -products * -property installationPath
        $crt = Get-ChildItem (Join-Path $studio 'VC\Redist\MSVC\*\x64\Microsoft.VC*.CRT') -Directory |
            Sort-Object FullName | Select-Object -Last 1
        foreach ($library in 'msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll') {
            Copy-Item -LiteralPath (Join-Path $crt.FullName $library) $runner
        }
        # Compress-Archive writes backslashes, which other systems do not understand.
        & (Join-Path $env:WINDIR 'System32\tar.exe') -a -c -f (Join-Path $out "2PChat-Preview-$version-windows-x64.zip") -C $runner .
        if ($LASTEXITCODE -ne 0) { throw 'The archive failed.' }
        foreach ($apk in Get-ChildItem build\app\outputs\flutter-apk -Filter 'app-*-release*.apk') {
            $abi = $apk.Name -replace '^app-(.+?)-release.*$', '$1'
            Copy-Item $apk.FullName (Join-Path $out "2PChat-Preview-$version-android-$abi.apk")
        }
    } finally {
        Pop-Location
    }
} finally {
    subst "${drive}:" /d
}

# What is in the packages, unpacked: they compress.
$failed = $false
$look = Join-Path ([IO.Path]::GetTempPath()) ('2pchat-look-' + [Guid]::NewGuid().ToString('N'))
Add-Type -AssemblyName System.IO.Compression.FileSystem
try {
    $latin = [Text.Encoding]::GetEncoding('iso-8859-1')
    foreach ($package in Get-ChildItem $out) {
        $folder = Join-Path $look $package.BaseName
        [IO.Compression.ZipFile]::ExtractToDirectory($package.FullName, $folder)
        foreach ($file in Get-ChildItem $folder -Recurse -File) {
            $text = $latin.GetString([IO.File]::ReadAllBytes($file.FullName))
            foreach ($name in "\Users\$env:USERNAME", "/Users/$env:USERNAME") {
                if ($text.IndexOf($name, [StringComparison]::OrdinalIgnoreCase) -ge 0) {
                    Write-Host "names the user of this computer: $($package.Name) $($file.Name)"
                    $failed = $true
                    break
                }
            }
        }
    }
} finally {
    if (Test-Path -LiteralPath $look) { Remove-Item -LiteralPath $look -Recurse -Force }
}
if ($Key) {
    if ($failed) { throw 'Not signed: see above.' }
    if (-not $Notes) { throw 'A signed version needs -Notes.' }
    $signed = & { $Key, $Notes | ForEach-Object { (Resolve-Path $_).Path } }
    Push-Location (Join-Path $root '2pchatGO\android\core-go')
    try {
        go run ./cmd/2pchat-release sign $signed[0] $version $signed[1] $out
        if ($LASTEXITCODE -ne 0) { throw 'The version was not signed.' }
    } finally {
        Pop-Location
    }
}
Get-ChildItem $out -File | Get-FileHash -Algorithm SHA256 |
    ForEach-Object { '{0}  {1}' -f $_.Hash.ToLower(), (Split-Path $_.Path -Leaf) } |
    Set-Content -Encoding ascii (Join-Path $out 'SHA256SUMS.txt')
Get-Content (Join-Path $out 'SHA256SUMS.txt')
if (-not (Test-Path (Join-Path $root 'clients\flutter\android\key.properties'))) {
    Write-Host 'The APKs have the debug key of this computer: do not publish them.'
}
if ($failed) { exit 1 }
