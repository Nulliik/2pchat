# Signs the packages in the folder release: the APKs, then the list of all files.
# -Secrets is the folder github-secrets that release_keys.ps1 makes.
param([Parameter(Mandatory)][string]$Version, [Parameter(Mandatory)][string]$Secrets)

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
$out = Join-Path $root 'release'
$Secrets = (Resolve-Path $Secrets).Path
$sdk = @($env:ANDROID_HOME, "$env:LOCALAPPDATA\Android\Sdk") | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
$signer = Get-ChildItem (Join-Path $sdk 'build-tools/*/apksigner.bat') |
    Where-Object { $_.Directory.Name -match '^[0-9.]+$' } |
    Sort-Object { [version]$_.Directory.Name } | Select-Object -Last 1
if (-not $signer) { throw 'apksigner is missing.' }

$apks = @(Get-ChildItem $out -Filter "2PChat-Preview-$Version-android-*.apk")
if ($apks.Count -ne 3) { throw "Three APKs were expected, found $($apks.Count)." }
if (-not (Test-Path (Join-Path $out "2PChat-Preview-$Version-windows-x64.zip"))) { throw 'The Windows package is missing.' }

$store = Join-Path $Secrets 'android.p12'
[IO.File]::WriteAllBytes($store, [Convert]::FromBase64String([IO.File]::ReadAllText((Join-Path $Secrets 'ANDROID_KEYSTORE.txt'))))
try {
    foreach ($apk in $apks) {
        & $signer.FullName sign --ks $store --ks-key-alias 2pchat --ks-pass "file:$Secrets/ANDROID_KEYSTORE_PASSWORD.txt" $apk.FullName
        if ($LASTEXITCODE -ne 0) { throw "Not signed: $($apk.Name)" }
        $about = & $signer.FullName verify --print-certs $apk.FullName
        if ($LASTEXITCODE -ne 0 -or -not ($about -match 'DN: CN=2PChat$')) { throw "The signature is wrong: $($apk.Name)" }
        $about | Where-Object { $_ -match 'SHA-256' } | Write-Host
    }
} finally {
    Remove-Item -LiteralPath $store
    # apksigner leaves them for incremental installation.
    Remove-Item (Join-Path $out '*.idsig') -ErrorAction SilentlyContinue
}

Push-Location (Join-Path $root '2pchatGO/android/core-go')
try {
    go run ./cmd/2pchat-release sign "$Secrets/UPDATE_KEY.txt" $Version "$root/clients/flutter/release_notes.md" $out
    if ($LASTEXITCODE -ne 0) { throw 'The list of files was not signed.' }
} finally {
    Pop-Location
}
Get-ChildItem $out -File | Where-Object { $_.Name -ne 'SHA256SUMS.txt' } | Get-FileHash -Algorithm SHA256 |
    ForEach-Object { '{0}  {1}' -f $_.Hash.ToLower(), (Split-Path $_.Path -Leaf) } |
    Set-Content -Encoding ascii (Join-Path $out 'SHA256SUMS.txt')
Get-Content (Join-Path $out 'SHA256SUMS.txt')
