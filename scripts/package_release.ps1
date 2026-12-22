<#
.SYNOPSIS
  Packages verified Windows Release and Android Release APK artifacts for Overhop
  into dist/v<version>/ along with MSVC runtime DLLs and SHA256SUMS.txt.
#>
param(
    [string]$RepoRoot = (Split-Path -Parent $PSScriptRoot)
)

$ErrorActionPreference = 'Stop'

$pubspecPath = Join-Path $RepoRoot 'app\pubspec.yaml'
$versionMatch = Select-String -Path $pubspecPath -Pattern '^\s*version:\s*([0-9]+\.[0-9]+\.[0-9]+)' | Select-Object -First 1
if (-not $versionMatch) {
    throw "Failed to parse version from $pubspecPath"
}
$version = $versionMatch.Matches[0].Groups[1].Value
$distDir = Join-Path $RepoRoot "dist\v$version"
New-Item -ItemType Directory -Force -Path $distDir | Out-Null

# 1. Package Windows portable ZIP (including MSVC runtime DLLs)
$winReleaseDir = Join-Path $RepoRoot 'app\build\windows\x64\runner\Release'
if (-not (Test-Path (Join-Path $winReleaseDir 'Overhop.exe'))) {
    throw "Windows Release executable (Overhop.exe) not found at $winReleaseDir"
}

$stageRoot = Join-Path $distDir "_stage_win"
$stageApp  = Join-Path $stageRoot "Overhop-$version-windows-x64"
if (Test-Path $stageRoot) { Remove-Item -Recurse -Force $stageRoot }
New-Item -ItemType Directory -Force -Path $stageApp | Out-Null

Copy-Item -Path (Join-Path $winReleaseDir '*') -Destination $stageApp -Recurse -Force

# Strip any stale legacy executable left over in Release from pre-0.3.0 builds
$staleExe = Join-Path $stageApp 'lanlink_app.exe'
if (Test-Path $staleExe) { Remove-Item -Force $staleExe }

# Remove PDB debug symbols if any leaked into Release
Get-ChildItem -Path $stageApp -Filter '*.pdb' -Recurse | Remove-Item -Force -ErrorAction SilentlyContinue

# Bundle MSVC runtime DLLs so fresh Windows machines never hit missing msvcp140.dll
$msvcDlls = @('msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll')
$sys32 = Join-Path $env:WINDIR 'System32'
foreach ($dll in $msvcDlls) {
    $dest = Join-Path $stageApp $dll
    if (-not (Test-Path $dest)) {
        $src = Join-Path $sys32 $dll
        if (Test-Path $src) {
            Copy-Item -Path $src -Destination $dest -Force
        } else {
            Write-Warning "MSVC runtime DLL not found in System32: $dll"
        }
    }
}

$winZip = Join-Path $distDir "Overhop-$version-windows-x64.zip"
if (Test-Path $winZip) { Remove-Item -Force $winZip }
Compress-Archive -Path $stageApp -DestinationPath $winZip -CompressionLevel Optimal
Remove-Item -Recurse -Force $stageRoot

# 2. Copy Android Release APK and verify signing certificate
$apkSrc = Join-Path $RepoRoot 'app\build\app\outputs\flutter-apk\app-release.apk'
if (-not (Test-Path $apkSrc)) {
    throw "Android Release APK not found at $apkSrc"
}
$apkDest = Join-Path $distDir "Overhop-$version-android.apk"
Copy-Item -Path $apkSrc -Destination $apkDest -Force

$keytool = 'D:\android studio\jbr\bin\keytool.exe'
if (Test-Path $keytool) {
    Write-Host "=== APK Signing Certificate ==="
    & $keytool -printcert -jarfile $apkDest | Select-String -Pattern 'Owner:|SHA256:' | ForEach-Object { Write-Host $_.Line.Trim() }
}

# 3. Generate SHA256SUMS.txt
$files = @($winZip, $apkDest)
$lines = foreach ($f in $files) {
    $h = (Get-FileHash -Path $f -Algorithm SHA256).Hash.ToLowerInvariant()
    "$h  $(Split-Path -Leaf $f)"
}
$sumPath = Join-Path $distDir 'SHA256SUMS.txt'
[System.IO.File]::WriteAllLines($sumPath, $lines, (New-Object System.Text.UTF8Encoding($false)))

Write-Host "=== PACKAGED v$version ==="
Get-ChildItem $distDir | ForEach-Object {
    $mb = [Math]::Round($_.Length / 1MB, 2)
    Write-Host "$($_.Name) | $mb MB | $($_.LastWriteTime)"
}
Get-Content $sumPath
