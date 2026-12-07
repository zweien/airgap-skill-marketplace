<#
.SYNOPSIS
  Build a complete air-gapped Offline Bundle on a Windows internet-connected machine:
    1. Pulls pinned Docker images (default linux/amd64) for iflytek/skillhub + Verdaccio
    2. Saves and compresses images into docker-images-<version>.tar.gz (using .NET GZipStream)
    3. Harvests npm packages in online/npm-packages.txt via online/sync-npm-delta.ps1 -Full
    4. Packages repo deploy/client/skills/docs files and writes MANIFEST.txt + SHA256SUMS.txt

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\online\export-bundle.ps1
  powershell -ExecutionPolicy Bypass -File .\online\export-bundle.ps1 -SkillHubVersion v0.2.29 -ImagePlatform linux/amd64
#>
[CmdletBinding()]
param(
  [string]$SkillHubVersion = "v0.2.29",
  [string]$SkillHubServerImage = "ghcr.io/iflytek/skillhub-server",
  [string]$SkillHubWebImage = "ghcr.io/iflytek/skillhub-web",
  [string]$SkillHubScannerImage = "ghcr.io/iflytek/skillhub-scanner",
  [string]$PostgresImage = "postgres:16-alpine",
  [string]$RedisImage = "redis:7-alpine",
  [string]$VerdaccioImage = "verdaccio/verdaccio:6",
  [string]$PypiServerImage = "pypiserver/pypiserver:v2.3.2",
  [string]$ImagePlatform = "linux/amd64",
  [switch]$SkipImageSave,
  [switch]$SkipPypi
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$RootDir = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$BundleName = "skillhub-offline-bundle-$SkillHubVersion"
$OutDir = Join-Path $RootDir "dist\$BundleName"

foreach ($cmd in @("docker", "tar")) {
  if (-not (Get-Command $cmd -ErrorAction SilentlyContinue)) {
    throw "Required command '$cmd' not found in PATH."
  }
}

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$Images = @(
  "${SkillHubServerImage}:${SkillHubVersion}",
  "${SkillHubWebImage}:${SkillHubVersion}",
  "${SkillHubScannerImage}:${SkillHubVersion}",
  $PostgresImage,
  $RedisImage,
  $VerdaccioImage,
  $PypiServerImage
)

Write-Host "==> [1/5] Pulling Docker images (platform=$ImagePlatform)..."
foreach ($img in $Images) {
  Write-Host "    docker pull --platform $ImagePlatform $img"
  & docker pull --platform $ImagePlatform $img
  if ($LASTEXITCODE -ne 0) {
    throw "docker pull failed for $img"
  }
}

$ImagesTar = Join-Path $OutDir "docker-images-${SkillHubVersion}.tar"
$ImagesTarGz = "${ImagesTar}.gz"

if ($SkipImageSave) {
  Write-Host "==> [2/5] Skipping docker save (-SkipImageSave set)."
} else {
  Write-Host "==> [2/5] Saving Docker images to $ImagesTarGz ..."
  if (Test-Path $ImagesTar) { Remove-Item -Force $ImagesTar }
  if (Test-Path $ImagesTarGz) { Remove-Item -Force $ImagesTarGz }

  & docker save -o $ImagesTar @Images
  if ($LASTEXITCODE -ne 0) {
    throw "docker save failed with exit code $LASTEXITCODE"
  }

  # Compress with .NET GZipStream (Fastest) so no external gzip binary is required on Windows.
  $inStream = [System.IO.File]::OpenRead($ImagesTar)
  try {
    $outStream = [System.IO.File]::Create($ImagesTarGz)
    try {
      $gzipStream = New-Object System.IO.Compression.GZipStream($outStream, [System.IO.Compression.CompressionLevel]::Fastest)
      try {
        $inStream.CopyTo($gzipStream)
      } finally {
        $gzipStream.Dispose()
      }
    } finally {
      $outStream.Dispose()
    }
  } finally {
    $inStream.Dispose()
  }
  Remove-Item -Force $ImagesTar
}

$VerdaccioTarGz = Join-Path $OutDir "verdaccio-storage-full.tar.gz"
Write-Host "==> [3/5] Harvesting initial npm packages via staging Verdaccio..."
& (Join-Path $PSScriptRoot "sync-npm-delta.ps1") `
  -Full `
  -Output $VerdaccioTarGz `
  -VerdaccioImage $VerdaccioImage
if ($LASTEXITCODE -ne 0) {
  throw "sync-npm-delta.ps1 failed with exit code $LASTEXITCODE"
}

if (-not $SkipPypi) {
  $PypiTarGz = Join-Path $OutDir "pypi-packages-full.tar.gz"
  Write-Host "==> [4/5] Harvesting initial Python wheels via Docker pip download..."
  & (Join-Path $PSScriptRoot "sync-pypi-delta.ps1") `
    -Full `
    -Output $PypiTarGz
  if ($LASTEXITCODE -ne 0) {
    throw "sync-pypi-delta.ps1 failed with exit code $LASTEXITCODE"
  }
} else {
  Write-Host "==> [4/5] Skipping Python wheel harvest (-SkipPypi set)."
}

$FilesTarGz = Join-Path $OutDir "skill-marketplace-files.tar.gz"
Write-Host "==> [5/5] Packaging repo assets and generating MANIFEST.txt + SHA256SUMS.txt..."
if (Test-Path $FilesTarGz) { Remove-Item -Force $FilesTarGz }
& tar `
  --exclude="deploy/.env" `
  --exclude="deploy/oidc.env" `
  --exclude="deploy/*.bak*" `
  --exclude="deploy/scripts/*.bak*" `
  --exclude="deploy/certs/*.crt" `
  --exclude="deploy/certs/*.pem" `
  --exclude="deploy/certs/cacerts" `
  --exclude="deploy/verdaccio/storage/*" `
  --exclude="deploy/pypi/packages/*" `
  -czf $FilesTarGz -C $RootDir README.md README.zh-CN.md CHANGELOG.md VERSION LICENSE GLOSSARY.md docs deploy client skills
if ($LASTEXITCODE -ne 0) {
  throw "tar packaging of repo files failed with exit code $LASTEXITCODE"
}

$CreatedAt = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
$ManifestLines = @(
  "bundle=$BundleName",
  "created_at=$CreatedAt",
  "skillhub_version=$SkillHubVersion",
  "platform=$ImagePlatform",
  "images:"
) + ($Images | ForEach-Object { "  - $_" })
$ManifestPath = Join-Path $OutDir "MANIFEST.txt"
[System.IO.File]::WriteAllText($ManifestPath, ($ManifestLines -join "`n") + "`n", (New-Object System.Text.UTF8Encoding($false)))

# Write GNU sha256sum-compatible checksum file (lowercase hex, two spaces, LF endings).
$ChecksumEntries = New-Object System.Collections.Generic.List[string]
Get-ChildItem -Path $OutDir -File | Where-Object { $_.Name -ne "SHA256SUMS.txt" } | Sort-Object Name | ForEach-Object {
  $hash = (Get-FileHash -Algorithm SHA256 -Path $_.FullName).Hash.ToLowerInvariant()
  $ChecksumEntries.Add("$hash  $($_.Name)")
}
$ChecksumsPath = Join-Path $OutDir "SHA256SUMS.txt"
[System.IO.File]::WriteAllText($ChecksumsPath, ($ChecksumEntries -join "`n") + "`n", (New-Object System.Text.UTF8Encoding($false)))

Write-Host ""
Write-Host "DONE! Offline Bundle created at:"
Write-Host "  $OutDir"
Get-ChildItem -Path $OutDir | Format-Table Name, @{N="SizeMB";E={[math]::Round($_.Length/1MB,2)}}, LastWriteTime
