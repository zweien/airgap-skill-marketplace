<#
.SYNOPSIS
  Harvest npm packages on a Windows internet-connected staging machine using
  Docker + Verdaccio, and export either a full or incremental delta tar.gz for
  import into the intranet Verdaccio Artifact Mirror.

.EXAMPLE
  .\online\sync-npm-delta.ps1
  .\online\sync-npm-delta.ps1 -ExtraPackages "@scope/pkg@1.0.0"
  .\online\sync-npm-delta.ps1 -Full -Output .\dist\verdaccio-storage-full.tar.gz
#>
[CmdletBinding()]
param(
  [switch]$Full,
  [string]$Output = "",
  [string[]]$ExtraPackages = @(),
  [string]$PackagesFile = "",
  [string]$RequestWorkspace = "",
  [string]$VerdaccioImage = "verdaccio/verdaccio:6",
  [int]$StagingPort = 48731,
  [ValidateSet("win32", "linux")][string[]]$Platforms = @("win32", "linux")
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$RootDir = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$StagingDir = Join-Path $RootDir "online\.staging-storage"
if ($RequestWorkspace) { $StagingDir = Join-Path $RequestWorkspace "npm" }
$StateDir = Join-Path $RootDir "online\.sync-state"
$MarkerFile = Join-Path $StateDir "last-sync.marker"
$StagingConf = Join-Path $RootDir "online\verdaccio-staging.yaml"
if ([string]::IsNullOrWhiteSpace($PackagesFile)) {
  $PackagesFile = Join-Path $RootDir "online\npm-packages.txt"
}

foreach ($cmd in @("docker", "npm.cmd", "tar")) {
  if (-not (Get-Command $cmd -ErrorAction SilentlyContinue)) {
    throw "Required command '$cmd' not found in PATH."
  }
}

New-Item -ItemType Directory -Force -Path $StagingDir, $StateDir, (Join-Path $RootDir "dist") | Out-Null

$Packages = New-Object System.Collections.Generic.List[string]
if (Test-Path $PackagesFile) {
  foreach ($rawLine in Get-Content $PackagesFile) {
    $clean = ($rawLine -split '#', 2)[0].Trim()
    if (-not [string]::IsNullOrWhiteSpace($clean)) {
      $Packages.Add($clean)
    }
  }
}
foreach ($p in $ExtraPackages) {
  if (-not [string]::IsNullOrWhiteSpace($p)) {
    $Packages.Add($p.Trim())
  }
}

if ($Packages.Count -eq 0) {
  throw "No npm packages specified. Check $PackagesFile or pass -ExtraPackages."
}

$PrevSyncUtc = $null
if (Test-Path $MarkerFile) {
  $PrevSyncUtc = (Get-Item $MarkerFile).LastWriteTimeUtc
}

$ContainerName = "skill-marketplace-verdaccio-staging-$PID"
$TmpWork = Join-Path ([System.IO.Path]::GetTempPath()) "airgap-harvest-$PID"
New-Item -ItemType Directory -Force -Path $TmpWork | Out-Null

try {
  Write-Host "==> Starting staging Verdaccio on http://127.0.0.1:$StagingPort ..."
  & docker run -d --rm `
    --name $ContainerName `
    -p "127.0.0.1:${StagingPort}:4873" `
    -v "${StagingConf}:/verdaccio/conf/config.yaml:ro" `
    -v "${StagingDir}:/verdaccio/storage" `
    $VerdaccioImage | Out-Null

  Write-Host "==> Waiting for staging Verdaccio..."
  $ready = $false
  for ($i = 0; $i -lt 30; $i++) {
    try {
      $resp = Invoke-WebRequest -Uri "http://127.0.0.1:${StagingPort}/-/ping" -UseBasicParsing -TimeoutSec 2
      if ($resp.StatusCode -eq 200) { $ready = $true; break }
    } catch {
      Start-Sleep -Seconds 1
    }
  }
  if (-not $ready) {
    & docker logs $ContainerName
    throw "Staging Verdaccio failed to become ready."
  }

  Write-Host "==> Harvesting packages:"
  $Packages | ForEach-Object { Write-Host "    - $_" }

  $NpmCache = Join-Path $TmpWork "npm-cache"
  foreach ($platform in $Platforms) {
    Write-Host "    Fetching dependencies for $platform x64 ..."
    $HarvestDir = Join-Path $TmpWork "harvest-$platform"
    New-Item -ItemType Directory -Force -Path $HarvestDir, $NpmCache | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $HarvestDir "package.json"), '{"name":"airgap-offline-harvest","private":true,"version":"0.0.0"}' + "`n", (New-Object System.Text.UTF8Encoding($false)))
    $PlatformArgs = @("--os=$platform", "--cpu=x64")
    if ($platform -eq "linux") { $PlatformArgs += "--libc=glibc" }
    & npm.cmd install `
      --prefix $HarvestDir `
      --registry "http://127.0.0.1:$StagingPort" `
      --cache $NpmCache `
      --no-audit `
      --no-fund `
      --ignore-scripts `
      --legacy-peer-deps `
      --prefer-offline `
      --fetch-retries=4 `
      @PlatformArgs `
      @Packages

    if ($LASTEXITCODE -ne 0) {
      throw "npm install failed for $platform with exit code $LASTEXITCODE"
    }
  }
} finally {
  & docker rm -f $ContainerName 2>$null | Out-Null
}

if ($RequestWorkspace) { return }
$Timestamp = (Get-Date).ToUniversalTime().ToString("yyyyMMdd-HHmmss")
if ([string]::IsNullOrWhiteSpace($Output)) {
  $kind = if ($Full) { "full" } else { "delta" }
  $Output = Join-Path $RootDir "dist\verdaccio-storage-${kind}-${Timestamp}.tar.gz"
}
New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Output) | Out-Null

try {
  if ($Full -or ($null -eq $PrevSyncUtc)) {
    Write-Host "==> Exporting FULL Verdaccio storage to $Output ..."
    & tar -czf $Output -C $StagingDir .
  } else {
    Write-Host "==> Computing changed package directories since $PrevSyncUtc UTC ..."
    $ChangedDirs = New-Object System.Collections.Generic.HashSet[string]
    Get-ChildItem -Path $StagingDir -Recurse -File | Where-Object { $_.LastWriteTimeUtc -gt $PrevSyncUtc } | ForEach-Object {
      $rel = $_.FullName.Substring($StagingDir.Length).TrimStart('\', '/').Replace('\', '/')
      $parts = $rel -split '/'
      if ($parts.Length -ge 2) {
        if ($parts[0].StartsWith('@') -and $parts.Length -ge 3) {
          [void]$ChangedDirs.Add("$($parts[0])/$($parts[1])")
        } elseif (-not $parts[0].StartsWith('.')) {
          [void]$ChangedDirs.Add($parts[0])
        }
      }
    }

    if ($ChangedDirs.Count -eq 0) {
      Write-Host "No new or updated packages detected since last sync."
      return
    }

    $ListFile = Join-Path $TmpWork "changed-dirs.txt"
    $SortedDirs = @($ChangedDirs | Sort-Object)
    [System.IO.File]::WriteAllText($ListFile, ($SortedDirs -join "`n") + "`n", (New-Object System.Text.UTF8Encoding($false)))
    Write-Host "==> Exporting DELTA archive ($($ChangedDirs.Count) package directories) to $Output ..."
    & tar -czf $Output -C $StagingDir -T $ListFile
  }

  if ($LASTEXITCODE -ne 0) {
    throw "tar export failed with exit code $LASTEXITCODE"
  }

  Set-Content -Encoding ASCII -Path $MarkerFile -Value $Timestamp
  Write-Host "`nDONE! Exported archive:"
  Get-Item $Output | Format-Table Name, Length, LastWriteTime
} finally {
  Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $TmpWork
}
