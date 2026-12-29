<#
.SYNOPSIS
  Harvest Python wheels on an internet-connected Windows machine using a Docker
  Python container (no host Python installation required) across multiple target
  platforms & Python versions, and export either a full or incremental delta
  tar.gz for import into the intranet pypiserver Artifact Mirror.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\online\sync-pypi-delta.ps1
  powershell -ExecutionPolicy Bypass -File .\online\sync-pypi-delta.ps1 -ExtraPackages "requests","pyyaml"
  powershell -ExecutionPolicy Bypass -File .\online\sync-pypi-delta.ps1 -Full -Output .\dist\pypi-packages-full.tar.gz
#>
[CmdletBinding()]
param(
  [switch]$Full,
  [string]$Output = "",
  [string[]]$ExtraPackages = @(),
  [string]$PackagesFile = "",
  [string]$RequestWorkspace = "",
  [string[]]$PythonVersions = @("3.12", "3.13"),
  [string[]]$Platforms = @("win_amd64", "manylinux_2_28_x86_64"),
  [string]$PythonImage = "python:3.12-slim",
  [string]$PipIndexUrl = ""
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$RootDir = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$StagingDir = Join-Path $RootDir "online\.pypi-staging"
if ($RequestWorkspace) { $StagingDir = Join-Path $RequestWorkspace "python" }
$StateDir = Join-Path $RootDir "online\.sync-state"
$MarkerFile = Join-Path $StateDir "last-pypi-sync.marker"
if ([string]::IsNullOrWhiteSpace($PackagesFile)) {
  $PackagesFile = Join-Path $RootDir "online\pypi-packages.txt"
}

foreach ($cmd in @("docker", "tar")) {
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
  throw "No Python packages specified. Check $PackagesFile or pass -ExtraPackages."
}

$PrevSyncUtc = $null
if (Test-Path $MarkerFile) {
  $PrevSyncUtc = (Get-Item $MarkerFile).LastWriteTimeUtc
}

$TmpWork = Join-Path ([System.IO.Path]::GetTempPath()) "airgap-pypi-harvest-$PID"
New-Item -ItemType Directory -Force -Path $TmpWork | Out-Null
$Downloads = @()

try {
  $ReqFile = Join-Path $TmpWork "requirements.txt"
  [System.IO.File]::WriteAllText($ReqFile, ($Packages -join "`n") + "`n", (New-Object System.Text.UTF8Encoding($false)))

  Write-Host "==> Harvesting Python wheels using $PythonImage ..."
  Write-Host "    Packages : $($Packages -join ', ')"
  Write-Host "    Targets  : Platforms=[$($Platforms -join ', ')] x Python=[$($PythonVersions -join ', ')]"

  $StagingDockerPath = $StagingDir.Replace('\', '/')
  $TmpDockerPath = $TmpWork.Replace('\', '/')
  $IndexArgs = if (-not [string]::IsNullOrWhiteSpace($PipIndexUrl)) { @("-i", $PipIndexUrl) } else { @() }

  foreach ($plat in $Platforms) {
    $PlatformArgs = @("--platform", $plat)
    if ($plat -eq "manylinux_2_28_x86_64") {
      # pip treats explicitly requested manylinux tags as separate platforms.
      foreach ($minor in 27..17) {
        $PlatformArgs += @("--platform", "manylinux_2_${minor}_x86_64")
      }
      $PlatformArgs += @("--platform", "manylinux2014_x86_64")
    }
    foreach ($pyVer in $PythonVersions) {
      $target = "${plat}-${pyVer}"
      $targetDir = Join-Path $TmpWork $target
      New-Item -ItemType Directory -Force -Path $targetDir | Out-Null
      $dockerArgs = @(
        "run", "--rm", "-v", "${TmpDockerPath}:/work:ro", "-v", "${StagingDockerPath}:/previous:ro",
        "-v", "${TmpDockerPath}/${target}:/out", $PythonImage, "pip", "download", "--dest", "/out",
        "--find-links", "/previous", "--only-binary=:all:", "--python-version", $pyVer,
        "--implementation", "cp", "--no-cache-dir", "--timeout", "120", "--retries", "6"
      ) + $PlatformArgs + $IndexArgs + @("-r", "/work/requirements.txt")
      Write-Host "  -> Starting binary wheel download for platform=$plat, python=$pyVer ..."
      $job = Start-Job -Name $target -ArgumentList (,$dockerArgs) -ScriptBlock {
        param([string[]]$DockerArgs)
        & docker @DockerArgs
        if ($LASTEXITCODE -ne 0) { throw "pip download failed (exit code $LASTEXITCODE)" }
      }
      $Downloads += @{ Job = $job; Directory = $targetDir }
    }
  }

  foreach ($download in $Downloads) {
    Receive-Job -Job $download.Job -Wait -ErrorAction Continue
    if ($download.Job.State -ne "Completed") {
      throw "pip download failed for $($download.Job.Name)"
    }
  }
  foreach ($download in $Downloads) {
    foreach ($wheel in Get-ChildItem -LiteralPath $download.Directory -Filter "*.whl" -File) {
      if (-not (Test-Path -LiteralPath (Join-Path $StagingDir $wheel.Name))) {
        Move-Item -LiteralPath $wheel.FullName -Destination $StagingDir
      }
    }
  }

  if ($RequestWorkspace) { return }
  $Timestamp = (Get-Date).ToUniversalTime().ToString("yyyyMMdd-HHmmss")
  if ([string]::IsNullOrWhiteSpace($Output)) {
    $kind = if ($Full -or ($null -eq $PrevSyncUtc)) { "full" } else { "delta" }
    $Output = Join-Path $RootDir "dist\pypi-packages-${kind}-${Timestamp}.tar.gz"
  }
  New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Output) | Out-Null

  if ($Full -or ($null -eq $PrevSyncUtc)) {
    $allCount = @(Get-ChildItem -Path $StagingDir -File).Count
    Write-Host "==> Exporting FULL PyPI packages ($allCount files) to $Output ..."
    & tar -czf $Output -C $StagingDir .
  } else {
    $ChangedFiles = @(
      Get-ChildItem -Path $StagingDir -File |
        Where-Object { $_.LastWriteTimeUtc -gt $PrevSyncUtc } |
        Select-Object -ExpandProperty Name |
        Sort-Object
    )
    if ($ChangedFiles.Count -eq 0) {
      Write-Host "No new Python wheels detected since last sync."
      return
    }
    $ListFile = Join-Path $TmpWork "changed-wheels.txt"
    [System.IO.File]::WriteAllText($ListFile, ($ChangedFiles -join "`n") + "`n", (New-Object System.Text.UTF8Encoding($false)))
    Write-Host "==> Exporting DELTA PyPI archive ($($ChangedFiles.Count) new wheels) to $Output ..."
    & tar -czf $Output -C $StagingDir -T $ListFile
  }

  if ($LASTEXITCODE -ne 0) {
    throw "tar export failed with exit code $LASTEXITCODE"
  }

  Set-Content -Encoding ASCII -Path $MarkerFile -Value $Timestamp
  Write-Host "`nDONE! Exported PyPI archive:"
  Get-Item $Output | Format-Table Name, @{N="SizeMB";E={[math]::Round($_.Length/1MB,2)}}, LastWriteTime
} finally {
  foreach ($download in $Downloads) {
    Remove-Job -Job $download.Job -Force
  }
  Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $TmpWork
}
