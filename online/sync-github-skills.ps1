<#
.SYNOPSIS
  Harvest public GitHub Skill repositories on an internet-connected machine and
  automatically build updated SkillHub Suite Bundle ZIPs whenever upstream commits change.
  Designed for scheduled or on-demand air-gap transfers into an offline intranet.

.EXAMPLE
  # Sync all repos listed in online/github-skills.txt (only rebuilds when HEAD changes)
  powershell -ExecutionPolicy Bypass -File .\online\sync-github-skills.ps1

  # Force rebuild even if commit hash is unchanged
  powershell -ExecutionPolicy Bypass -File .\online\sync-github-skills.ps1 -Force
#>
[CmdletBinding()]
param(
  [string]$ReposFile = "",
  [switch]$Force
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$RootDir = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
if ([string]::IsNullOrWhiteSpace($ReposFile)) {
  $ReposFile = Join-Path $RootDir "online\github-skills.txt"
}
if (-not (Test-Path $ReposFile)) {
  throw "Repos list file not found: $ReposFile"
}
if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
  throw "Required command 'git' not found in PATH."
}

$CacheDir = Join-Path $RootDir "online\.github-cache"
$StateDir = Join-Path $RootDir "online\.sync-state"
$DistDir = Join-Path $RootDir "dist"
New-Item -ItemType Directory -Force -Path $CacheDir, $StateDir, $DistDir | Out-Null

$PackScript = Join-Path $RootDir "client\pack-suite-bundle.ps1"
$BuiltBundles = New-Object System.Collections.Generic.List[string]

foreach ($rawLine in Get-Content -Encoding UTF8 $ReposFile) {
  $line = ($rawLine -split '#', 2)[0].Trim()
  if ([string]::IsNullOrWhiteSpace($line)) { continue }

  $parts = $line -split '\|' | ForEach-Object { $_.Trim() }
  if ($parts.Count -lt 7) {
    throw "Invalid line in $ReposFile (expected 7 pipe-separated fields): $rawLine"
  }

  $repoUrl = $parts[0]
  $branch = $parts[1]
  $skillsSubdir = $parts[2]
  $namespace = $parts[3]
  $suiteSlug = $parts[4]
  $entrySkill = $parts[5]
  $displayName = $parts[6]

  $repoDir = Join-Path $CacheDir $suiteSlug
  Write-Host "==> Syncing $repoUrl ($branch) -> $repoDir ..."

  if (Test-Path (Join-Path $repoDir ".git")) {
    & git -C $repoDir fetch --depth 1 origin $branch
    if ($LASTEXITCODE -ne 0) { throw "git fetch failed for $repoUrl" }
    & git -C $repoDir checkout -B $branch "origin/$branch"
    if ($LASTEXITCODE -ne 0) { throw "git checkout failed for $repoUrl" }
  } else {
    if (Test-Path $repoDir) { Remove-Item -Recurse -Force $repoDir }
    & git clone --depth 1 --branch $branch $repoUrl $repoDir
    if ($LASTEXITCODE -ne 0) { throw "git clone failed for $repoUrl" }
  }

  $headSha = (& git -C $repoDir rev-parse HEAD).Trim()
  $shortSha = $headSha.Substring(0, 7)
  $commitStateFile = Join-Path $StateDir "github-${suiteSlug}.commit"
  $prevSha = if (Test-Path $commitStateFile) { (Get-Content -Raw $commitStateFile).Trim() } else { "" }

  if (-not $Force -and $headSha -eq $prevSha) {
    Write-Host "    No upstream changes (HEAD=$shortSha). Skipping bundle build."
    continue
  }

  $skillsPath = if ($skillsSubdir -eq "." -or [string]::IsNullOrWhiteSpace($skillsSubdir)) {
    $repoDir
  } else {
    Join-Path $repoDir $skillsSubdir
  }
  if (-not (Test-Path $skillsPath)) {
    throw "Skills directory '$skillsPath' not found inside $repoUrl"
  }

  $buildTime = [DateTimeOffset]::UtcNow.ToOffset([TimeSpan]::FromHours(8))
  $version = '{0}.{1}.{2}' -f $buildTime.ToString("yyyyMMdd"), [int]$buildTime.ToString("HHmmss"), $buildTime.Millisecond
  $outZip = Join-Path $DistDir "${suiteSlug}-suite-bundle-${version}.zip"

  Write-Host "    Upstream commit updated ($shortSha). Building Suite Bundle -> $outZip ..."
  & $PackScript `
    -SkillsDir $skillsPath `
    -Namespace $namespace `
    -Slug $suiteSlug `
    -Version $version `
    -Entry $entrySkill `
    -DisplayName $displayName `
    -Summary "Synced from $repoUrl ($branch @ $shortSha)." `
    -Output $outZip

  Set-Content -Encoding ASCII -Path $commitStateFile -Value $headSha
  $BuiltBundles.Add($outZip)
}

Write-Host ""
if ($BuiltBundles.Count -eq 0) {
  Write-Host "All tracked GitHub Skill repositories are up to date."
} else {
  Write-Host "DONE! Generated $($BuiltBundles.Count) updated Suite Bundle(s) for air-gap import:"
  $BuiltBundles | ForEach-Object { Write-Host "  - $_" }
}
