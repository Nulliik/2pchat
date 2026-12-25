# Makes the two keys that releases are signed with. Run it once:
#   powershell -ExecutionPolicy Bypass -File clients\flutter\tool\release_keys.ps1
# It needs Go and keytool (from Java or Android Studio).
# The keys lie in -Folder, outside the repository. Keep a copy elsewhere: without
# them installed applications can never be updated. The repository gets only the
# public key, in pkg/update/key.go. The values for GitHub lie in github-secrets.
param([string]$Folder = (Join-Path $HOME '2pchat-release-keys'))

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
$core = Join-Path $root '2pchatGO/android/core-go'
$source = Join-Path $core 'pkg/update/key.go'
$empty = 'const publicKey = ""'
if (Test-Path -LiteralPath $Folder) { throw "The keys are there already: $Folder" }
$code = [IO.File]::ReadAllText($source)
if (-not $code.Contains($empty)) { throw "The project has a key already, see $source" }

$java = @($env:JAVA_HOME, "$env:ProgramFiles\Android\Android Studio\jbr", "$env:ProgramFiles\Android\Android Studio\jre") |
    Where-Object { $_ } | ForEach-Object { Join-Path $_ 'bin/keytool.exe' } |
    Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $java) {
    $found = Get-Command keytool -ErrorAction SilentlyContinue
    if (-not $found) { throw 'keytool is missing: install Java 17 or Android Studio.' }
    $java = $found.Source
}
if (-not (Get-Command go -ErrorAction SilentlyContinue)) { throw 'Go is missing.' }

$Folder = (New-Item -ItemType Directory -Path $Folder).FullName
$secrets = (New-Item -ItemType Directory -Path (Join-Path $Folder 'github-secrets')).FullName
function Save([string]$path, [string]$text) {
    [IO.File]::WriteAllText($path, $text, (New-Object Text.UTF8Encoding $false))
}

# The key of the updates.
$key = Join-Path $Folder 'update.key'
Push-Location $core
try {
    $printed = go run ./cmd/2pchat-release key $key
    if ($LASTEXITCODE -ne 0) { throw 'The update key was not made.' }
} finally {
    Pop-Location
}
$line = $printed | Where-Object { $_ -match '^const publicKey = "[A-Za-z0-9+/=]{44}"$' }
if (-not $line) { throw 'The public key is missing.' }

# The key of the APKs.
$random = New-Object byte[] 24
$generator = [Security.Cryptography.RandomNumberGenerator]::Create()
$generator.GetBytes($random)
$password = -join ($random | ForEach-Object { $_.ToString('x2') })
$store = Join-Path $Folder 'android.p12'
$env:RELEASE_KEY_PASSWORD = $password
try {
    # keytool writes its progress to the error stream, which is no failure.
    $ErrorActionPreference = 'Continue'
    & $java -genkeypair -keystore $store -storetype PKCS12 -alias 2pchat -keyalg RSA -keysize 4096 -validity 18250 -dname 'CN=2PChat' '-storepass:env' RELEASE_KEY_PASSWORD 2>&1 | Out-Null
    $made = $LASTEXITCODE
} finally {
    $ErrorActionPreference = 'Stop'
    Remove-Item Env:\RELEASE_KEY_PASSWORD
}
if ($made -ne 0 -or -not (Test-Path -LiteralPath $store)) { throw 'The key of the APKs was not made.' }

Save (Join-Path $secrets 'UPDATE_KEY.txt') ([IO.File]::ReadAllText($key).Trim())
Save (Join-Path $secrets 'ANDROID_KEYSTORE.txt') ([Convert]::ToBase64String([IO.File]::ReadAllBytes($store)))
Save (Join-Path $secrets 'ANDROID_KEYSTORE_PASSWORD.txt') $password
# For APKs that are built on this computer: copy it to clients/flutter/android.
Save (Join-Path $Folder 'key.properties') (@(
    "storeFile=$($store.Replace('\', '/'))", "storePassword=$password", 'keyAlias=2pchat', "keyPassword=$password") -join "`n")
Save $source $code.Replace($empty, $line)

Write-Host "The keys: $Folder"
Write-Host "The public key, now in pkg/update/key.go, is to be committed:"
Write-Host $line
Write-Host 'Add each file of github-secrets as a secret of the same name, without .txt:'
Write-Host 'https://github.com/Nulliik/2pchat/settings/secrets/actions'
