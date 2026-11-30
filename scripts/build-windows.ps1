# Repackage the official windows.php.net PHP build into a uniform archive.
#
#   pwsh -File scripts/build-windows.ps1 -Version 8.6.0 -VsBuild vs18
#
# The official archives are the only practical Windows build of PHP (the
# MSVC toolchain is not available on hosted runners), so this script keeps
# the official binaries and adds a ready-to-use php.ini plus a launcher.

param(
    [Parameter(Mandatory = $true)][string]$Version,
    [Parameter(Mandatory = $true)][string]$VsBuild
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$Root = Split-Path -Parent $PSScriptRoot
$Name = "php-$Version-windows-x86_64"
$Work = Join-Path $Root "work/windows-$Version"
$Stage = Join-Path $Work 'stage'
$Pkg = Join-Path $Stage $Name
$ZipName = "php-$Version-nts-Win32-$VsBuild-x64.zip"
$Url = "https://windows.php.net/downloads/releases/$ZipName"
$OutZip = Join-Path $Root "$Name.zip"

function Log([string]$Message) {
    Write-Host "`n==> $Message"
}

function Download([string]$Uri, [string]$OutFile) {
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        try {
            Invoke-WebRequest -Uri $Uri -OutFile $OutFile -UseBasicParsing -MaximumRedirection 10
            return
        }
        catch {
            if ($attempt -eq 3) { throw }
            Start-Sleep -Seconds 3
        }
    }
}

New-Item -ItemType Directory -Force -Path $Work | Out-Null
New-Item -ItemType Directory -Force -Path $Stage | Out-Null

$LocalZip = Join-Path $Work $ZipName
Log "download $ZipName"
Download $Url $LocalZip

Log 'verify SHA256'
$Sums = Join-Path $Work 'sha256sum.txt'
Download 'https://windows.php.net/downloads/releases/sha256sum.txt' $Sums
$Line = Get-Content $Sums | Where-Object { $_ -match [regex]::Escape($ZipName) } | Select-Object -First 1
if (-not $Line) { throw "no checksum entry for $ZipName" }
$Expected = ($Line -split '\s+')[0].ToLowerInvariant()
$Actual = (Get-FileHash -Path $LocalZip -Algorithm SHA256).Hash.ToLowerInvariant()
if ($Expected -ne $Actual) {
    throw "sha256 mismatch: expected $Expected, got $Actual"
}
Write-Host "sha256 ok: $Actual"

Log 'extract'
if (Test-Path $Pkg) { Remove-Item -Recurse -Force $Pkg }
Expand-Archive -Path $LocalZip -DestinationPath $Pkg -Force

Log 'prune development files'
$Remove = @(
    'dev',
    'deplister.exe',
    'php8embed.lib',
    'snapshot.txt',
    'php.ini-development',
    'php.ini-production'
)
foreach ($item in $Remove) {
    $path = Join-Path $Pkg $item
    if (Test-Path $path) { Remove-Item -Recurse -Force $path }
}

Log 'write php.ini'
$Extensions = @(
    'openssl', 'curl', 'fileinfo', 'gd', 'gmp', 'intl', 'mbstring', 'mysqli',
    'pdo_mysql', 'pdo_pgsql', 'pdo_sqlite', 'pgsql', 'sockets', 'sodium',
    'sqlite3', 'zip', 'exif', 'ftp', 'soap', 'shmop'
)
$ExtLines = foreach ($ext in $Extensions) {
    if (Test-Path (Join-Path $Pkg "ext/php_$ext.dll")) { "extension=$ext" }
}
$ZendLines = @()
if (Test-Path (Join-Path $Pkg 'ext/php_opcache.dll')) {
    $ZendLines += 'zend_extension=opcache'
}

$Ini = @'
[PHP]
; php-archive: run php.exe from the package root, or use php-cli.cmd which
; pins extension_dir to this package.
extension_dir = "ext"
date.timezone = UTC
expose_php = Off
memory_limit = 256M
error_reporting = E_ALL & ~E_DEPRECATED
display_errors = Off
log_errors = On
post_max_size = 32M
upload_max_filesize = 16M
max_execution_time = 60
default_charset = "UTF-8"

'@
$Ini += ($ExtLines -join "`r`n") + "`r`n"
$Ini += ($ZendLines -join "`r`n") + "`r`n"
$Ini += @'

[opcache]
opcache.enable = 1
opcache.enable_cli = 0
opcache.jit = disable
'@

$IniPath = Join-Path $Pkg 'php.ini'
[System.IO.File]::WriteAllText($IniPath, $Ini, (New-Object System.Text.UTF8Encoding($false)))

Log 'write php-cli.cmd'
$Launcher = @'
@echo off
"%~dp0php.exe" -c "%~dp0php.ini" -d extension_dir="%~dp0ext" %*
'@
$LauncherPath = Join-Path $Pkg 'php-cli.cmd'
$Launcher = $Launcher.Replace("`r`n", "`n").Replace("`n", "`r`n")
[System.IO.File]::WriteAllText($LauncherPath, $Launcher, (New-Object System.Text.UTF8Encoding($false)))

Log 'organize licenses'
$Licenses = Join-Path $Pkg 'licenses'
New-Item -ItemType Directory -Force -Path $Licenses | Out-Null
foreach ($item in @('license.txt', 'readme-redist-bins.txt')) {
    $path = Join-Path $Pkg $item
    if (Test-Path $path) { Move-Item -Force $path (Join-Path $Licenses $item) }
}

Log 'smoke test (from package directory)'
Push-Location $Pkg
try {
    & (Join-Path $Pkg 'php.exe') -c (Join-Path $Pkg 'php.ini') -v
    if ($LASTEXITCODE -ne 0) { throw 'php -v failed' }
}
finally {
    Pop-Location
}

Log 'smoke test (from a different directory via php-cli.cmd)'
$Smoke = Join-Path $Work 'smoke.php'
Copy-Item (Join-Path $PSScriptRoot 'php-smoke.php') $Smoke
Push-Location $env:TEMP
try {
    $Modules = & (Join-Path $Pkg 'php-cli.cmd') -m
    $ModuleText = ($Modules -join "`n").ToLowerInvariant()
    foreach ($required in @('curl', 'gd', 'intl', 'mbstring', 'openssl', 'pdo_mysql', 'zend opcache')) {
        if ($ModuleText -notmatch "(?m)^$([regex]::Escape($required))$") {
            throw "missing extension: $required"
        }
    }
    & (Join-Path $Pkg 'php-cli.cmd') $Smoke
    if ($LASTEXITCODE -ne 0) { throw 'functional smoke test failed' }
}
finally {
    Pop-Location
}

Log "create $Name.zip"
if (Test-Path $OutZip) { Remove-Item -Force $OutZip }
Compress-Archive -Path $Pkg -DestinationPath $OutZip -CompressionLevel Optimal

$Hash = (Get-FileHash -Path $OutZip -Algorithm SHA256).Hash.ToLowerInvariant()
$ShaPath = "$OutZip.sha256"
[System.IO.File]::WriteAllText($ShaPath, "$Hash  $Name.zip`n", (New-Object System.Text.UTF8Encoding($false)))
Write-Host "`ndone: $OutZip"
