param(
    [string]$RunnerDirectory = (Join-Path $PSScriptRoot '../build/windows/x64/runner/Debug')
)

$ErrorActionPreference = 'Stop'
$version = '16.0.3'
# Recorded after checking the detached signature from Tor Browser Developers.
$expectedHash = 'B70CABE2B93B5B1FD144466E42AFAABE7A1A470228912657B3B5776E9CB7A9F1'
$name = "tor-expert-bundle-windows-x86_64-$version.tar.gz"
$runner = (Resolve-Path -LiteralPath $RunnerDirectory).Path
if (!(Test-Path -LiteralPath (Join-Path $runner 'twopchat_preview.exe') -PathType Leaf)) {
    throw 'Build the Windows runner before preparing Tor.'
}

$cache = (New-Item -ItemType Directory -Force -Path (Join-Path $env:LOCALAPPDATA "2pchat-toolchains/tor-$version")).FullName
$archive = Join-Path $cache $name
$verified = (Test-Path -LiteralPath $archive -PathType Leaf) -and
    ((Get-FileHash -Algorithm SHA256 -LiteralPath $archive).Hash -eq $expectedHash)
if (!$verified) {
    $download = Join-Path $cache ('download-' + [Guid]::NewGuid().ToString('N'))
    try {
        # dist.torproject.org keeps only the current versions.
        Invoke-WebRequest -Uri "https://archive.torproject.org/tor-package-archive/torbrowser/$version/$name" -OutFile $download
        if ((Get-FileHash -Algorithm SHA256 -LiteralPath $download).Hash -ne $expectedHash) {
            throw 'Tor archive checksum mismatch.'
        }
        Move-Item -LiteralPath $download -Destination $archive -Force
    } finally {
        if (Test-Path -LiteralPath $download -PathType Leaf) {
            Remove-Item -LiteralPath $download
        }
    }
}

$tar = Join-Path $env:WINDIR 'System32/tar.exe'
$transport = 'tor/pluggable_transports/lyrebird.exe'
$members = @('tor/tor.exe', $transport, 'docs/tor.txt', 'docs/libevent.txt', 'docs/openssl.txt', 'docs/zlib.txt')
$staging = (New-Item -ItemType Directory -Path (Join-Path $cache ('stage-' + [Guid]::NewGuid().ToString('N')))).FullName
try {
    & $tar -xzf $archive -C $staging @members
    if ($LASTEXITCODE -ne 0) { throw 'Could not extract the verified Tor archive.' }
    $target = (New-Item -ItemType Directory -Force -Path (Join-Path $runner 'tor')).FullName
    foreach ($member in $members) {
        $source = Join-Path $staging $member
        # Tor runs the bridge transport by its path relative to tor.exe.
        $folder = if ($member -eq $transport) {
            (New-Item -ItemType Directory -Force -Path (Join-Path $target 'pluggable_transports')).FullName
        } else { $target }
        $destination = Join-Path $folder (Split-Path -Leaf $member)
        if ((Test-Path -LiteralPath $destination -PathType Leaf) -and
            ((Get-FileHash -LiteralPath $source).Hash -eq (Get-FileHash -LiteralPath $destination).Hash)) {
            continue
        }
        Copy-Item -LiteralPath $source -Destination $destination
    }
} finally {
    foreach ($member in $members) {
        $file = Join-Path $staging $member
        if (Test-Path -LiteralPath $file -PathType Leaf) { Remove-Item -LiteralPath $file }
    }
    foreach ($folder in @((Join-Path $staging 'docs'), (Join-Path $staging 'tor/pluggable_transports'), (Join-Path $staging 'tor'), $staging)) {
        if ((Test-Path -LiteralPath $folder -PathType Container) -and
            @(Get-ChildItem -LiteralPath $folder -Force).Count -eq 0) {
            Remove-Item -LiteralPath $folder
        }
    }
}
Write-Output "Tor installed at $(Join-Path $target 'tor.exe')"
