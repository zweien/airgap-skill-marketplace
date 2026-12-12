<#
.SYNOPSIS
  Periodic ONE-COMMAND batch delta harvester for air-gapped SkillHub.
  Reads online/skills-catalog.txt, detects only NEW or UPDATED Skills/Suites
  since the last sync watermark, auto-discovers Python/npm dependencies,
  harvests incremental wheels/tarballs, and produces a SINGLE transfer archive:
    dist/skillhub-batch-delta-YYYYMMDD-HHMMSS.tar.gz

.DESCRIPTION
  Designed for effortless periodic syncs (weekly / bi-weekly / monthly):
    1. Append GitHub URLs (or local skill folders) to online/skills-catalog.txt
       (or pass -Add "https://github.com/owner/repo.git").
    2. Run this script on an internet-connected Windows host.
    3. Transfer the SINGLE dist/skillhub-batch-delta-*.tar.gz file into the
       air-gapped intranet and run ONE command:
         ./deploy/scripts/import-batch-delta.sh /tmp/skillhub-batch-delta-*.tar.gz

.EXAMPLE
  # Periodic incremental sync (packs only new/updated skills + new deps)
  powershell -ExecutionPolicy Bypass -File .\online\sync-batch-delta.ps1

  # Quickly add a new GitHub Skill repo to the catalog and sync immediately
  powershell -ExecutionPolicy Bypass -File .\online\sync-batch-delta.ps1 -Add "https://github.com/owner/my-skill.git"

  # Preview what changed without building an archive
  powershell -ExecutionPolicy Bypass -File .\online\sync-batch-delta.ps1 -DryRun

  # Record current catalog HEADs as already synced (useful after migrating from manual imports)
  powershell -ExecutionPolicy Bypass -File .\online\sync-batch-delta.ps1 -MarkCurrentSynced

  # Force full re-pack of all catalog entries (and optionally all deps with -FullDeps)
  powershell -ExecutionPolicy Bypass -File .\online\sync-batch-delta.ps1 -Force

.EXAMPLE
  # Reuse an already harvested npm/PyPI transfer archive
  powershell -ExecutionPolicy Bypass -File .\online\sync-batch-delta.ps1 -DepsArchive .\dist\deps-full.tar.gz
#>
[CmdletBinding()]
param(
  [string]$CatalogFile = "",
  [string]$Add = "",
  [string]$Branch = "",
  [string]$Subpath = "",
  [string]$Namespace = "global",
  [string]$Slug = "",
  [string]$Entry = "",
  [switch]$Force,
  [switch]$DryRun,
  [switch]$MarkCurrentSynced,
  [switch]$SkipDeps,
  [switch]$RefreshDeps,
  [switch]$FullDeps,
  [string]$DepsArchive = "",
  [string]$Output = ""
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

$RootDir = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
if ([string]::IsNullOrWhiteSpace($CatalogFile)) {
  $CatalogFile = Join-Path $RootDir "online\skills-catalog.txt"
}
$CacheDir = Join-Path $RootDir "online\.github-cache"
$StateDir = Join-Path $RootDir "online\.sync-state"
$StateFile = Join-Path $StateDir "batch-state.json"
$PypiListFile = Join-Path $RootDir "online\pypi-packages.txt"
$NpmListFile = Join-Path $RootDir "online\npm-packages.txt"
$DistDir = Join-Path $RootDir "dist"
$PackSuiteScript = Join-Path $RootDir "client\pack-suite-bundle.ps1"
$SyncDepsScript = Join-Path $RootDir "online\sync-deps.ps1"
$AgentRunbookFile = Join-Path $RootDir "docs\agent-import-batch-delta.md"

New-Item -ItemType Directory -Force -Path $CacheDir, $StateDir, $DistDir | Out-Null

$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)

function Write-Utf8File {
  param([string]$Path, [string]$Text)
  $lf = $Text -replace "`r`n", "`n"
  [System.IO.File]::WriteAllText($Path, $lf, $Utf8NoBom)
}

function Sanitize-Slug {
  param([string]$Raw)
  $s = $Raw.ToLowerInvariant() -replace '\.git$', ''
  $s = $s -replace '[^a-z0-9-]+', '-'
  $s = $s.Trim('-')
  if ([string]::IsNullOrWhiteSpace($s)) { return "skill" }
  return $s
}

function Normalize-Pep503Name {
  param([string]$Spec)
  $clean = ($Spec -split '[;#]', 2)[0].Trim()
  if ($clean -match '^([A-Za-z0-9][A-Za-z0-9._-]*)') {
    return ($Matches[1].ToLowerInvariant() -replace '[-_.]+', '-')
  }
  return ""
}

function Read-SkillName {
  param([string]$SkillMdPath)
  $text = [System.IO.File]::ReadAllText($SkillMdPath, [System.Text.Encoding]::UTF8) -replace "`r`n", "`n"
  $name = ""
  if ($text -match '(?s)^---\n(.*?)\n---') {
    $fm = $Matches[1]
    if ($fm -match '(?m)^name:\s*["'']?([^"'':\r\n#]+)["'']?') {
      $name = $Matches[1].Trim()
    }
  }
  return $name
}

function Pack-SingleSkillZip {
  param([string]$SourceDir, [string]$OutZip, [string]$OverrideVersion, [string]$RepoRoot)
  $resolvedSrc = (Resolve-Path $SourceDir).Path.TrimEnd('\', '/')
  if (Test-Path $OutZip) { Remove-Item -Force $OutZip }
  $zip = [System.IO.Compression.ZipFile]::Open($OutZip, [System.IO.Compression.ZipArchiveMode]::Create)
  try {
    $fileCount = 0
    $files = Get-ChildItem -LiteralPath $resolvedSrc -Recurse -File
    foreach ($f in $files) {
      $rel = $f.FullName.Substring($resolvedSrc.Length + 1).Replace('\', '/')
      # Skip VCS / OS / installer junk files
      if ($rel -match '(^|/)\.git(/|$)' -or $rel -match '(^|/)\.skillhub(/|$)' -or $rel -match '(^|/)__pycache__(/|$)' -or $rel -match '(^|/)\.DS_Store$') {
        continue
      }
      $fileCount++
      if (-not [string]::IsNullOrWhiteSpace($OverrideVersion) -and $rel -eq "SKILL.md") {
        $rawMd = [System.IO.File]::ReadAllText($f.FullName, [System.Text.Encoding]::UTF8) -replace "`r`n", "`n"
        if ($rawMd -match '(?s)^(---\n)(.*?)(\n---[ \t]*(?:\n.*|$))$') {
          $fmHead = $Matches[1]
          $fmBody = $Matches[2]
          $fmTail = $Matches[3]
          if ($fmBody -match '(?m)^version:[^\n]*') {
            $fmBody = [regex]::Replace($fmBody, '(?m)^version:[^\n]*', ('version: "{0}"' -f $OverrideVersion))
          } else {
            $fmBody = $fmBody + "`nversion: `"$OverrideVersion`""
          }
          $rawMd = $fmHead + $fmBody + $fmTail
        } else {
          throw "Invalid SKILL.md frontmatter in $resolvedSrc"
        }
        $entry = $zip.CreateEntry($rel, [System.IO.Compression.CompressionLevel]::Optimal)
        $stream = $entry.Open()
        try {
          $bytes = $Utf8NoBom.GetBytes($rawMd)
          $stream.Write($bytes, 0, $bytes.Length)
        } finally {
          $stream.Dispose()
        }
        continue
      }
      [System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
        $zip, $f.FullName, $rel, [System.IO.Compression.CompressionLevel]::Optimal
      ) | Out-Null
    }
    $license = Join-Path $RepoRoot "LICENSE"
    if ($resolvedSrc -ne $RepoRoot -and (Test-Path -LiteralPath $license -PathType Leaf) -and
        -not (Test-Path -LiteralPath (Join-Path $resolvedSrc "LICENSE"))) {
      [System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
        $zip, $license, "LICENSE", [System.IO.Compression.CompressionLevel]::Optimal
      ) | Out-Null
      $fileCount++
    }
    return $fileCount
  } finally {
    $zip.Dispose()
  }
}

function Get-DirectoryContentHash {
  param([string]$DirPath)
  $resolved = (Resolve-Path $DirPath).Path.TrimEnd('\', '/')
  $sha256 = [System.Security.Cryptography.SHA256]::Create()
  try {
    $sb = New-Object System.Text.StringBuilder
    $files = Get-ChildItem -Path $resolved -Recurse -File | Sort-Object FullName
    foreach ($f in $files) {
      $rel = $f.FullName.Substring($resolved.Length + 1).Replace('\', '/')
      if ($rel -match '(^|/)\.git(/|$)' -or $rel -match '(^|/)__pycache__(/|$)') { continue }
      $fh = (Get-FileHash -Algorithm SHA256 -Path $f.FullName).Hash.ToLowerInvariant()
      [void]$sb.AppendLine("${rel}:${fh}")
    }
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($sb.ToString())
    return ([System.BitConverter]::ToString($sha256.ComputeHash($bytes)) -replace '-', '').ToLowerInvariant()
  } finally {
    $sha256.Dispose()
  }
}

function Discover-SkillLayout {
  param([string]$BaseDir, [string]$ExplicitSubpath)
  $target = if ([string]::IsNullOrWhiteSpace($ExplicitSubpath) -or $ExplicitSubpath -eq ".") {
    $BaseDir
  } else {
    Join-Path $BaseDir ($ExplicitSubpath -replace '/', '\')
  }
  if (-not (Test-Path $target)) {
    throw "Configured subpath '$ExplicitSubpath' not found inside $BaseDir"
  }

  # Case 1: Target directory itself is a single Skill (contains SKILL.md)
  if (Test-Path (Join-Path $target "SKILL.md")) {
    return @{ Kind = "skill"; Path = $target; SkillDirs = @($target) }
  }

  # Case 2: Check direct child directories containing SKILL.md
  $directChildren = @(
    Get-ChildItem -Path $target -Directory |
      Where-Object { Test-Path (Join-Path $_.FullName "SKILL.md") } |
      Sort-Object Name
  )
  if ($directChildren.Count -eq 1) {
    return @{ Kind = "skill"; Path = $directChildren[0].FullName; SkillDirs = @($directChildren[0].FullName) }
  }
  if ($directChildren.Count -gt 1) {
    return @{ Kind = "suite"; Path = $target; SkillDirs = @($directChildren | ForEach-Object { $_.FullName }) }
  }

  # Case 3: Common convention <repo>/skills/<name>/SKILL.md when user only gave repo URL
  $skillsSub = Join-Path $target "skills"
  if (Test-Path $skillsSub) {
    $subChildren = @(
      Get-ChildItem -Path $skillsSub -Directory |
        Where-Object { Test-Path (Join-Path $_.FullName "SKILL.md") } |
        Sort-Object Name
    )
    if ($subChildren.Count -eq 1) {
      return @{ Kind = "skill"; Path = $subChildren[0].FullName; SkillDirs = @($subChildren[0].FullName) }
    }
    if ($subChildren.Count -gt 1) {
      return @{ Kind = "suite"; Path = $skillsSub; SkillDirs = @($subChildren | ForEach-Object { $_.FullName }) }
    }
  }

  throw "Could not find any SKILL.md under '$target'. Specify a subpath in online/skills-catalog.txt."
}

function Collect-SkillDependencies {
  param([string[]]$SkillDirs)
  $pyReqs = New-Object System.Collections.Generic.List[string]
  $npmDeps = New-Object System.Collections.Generic.List[string]

  foreach ($dir in $SkillDirs) {
    # Scan requirements.txt (top-level inside skill folder)
    $reqFile = Join-Path $dir "requirements.txt"
    if (Test-Path $reqFile) {
      foreach ($rawLine in Get-Content -Encoding UTF8 -Path $reqFile) {
        $line = ($rawLine -split '#', 2)[0].Trim()
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        if ($line -match '^-' -or $line -match '^(git\+|https?://)') { continue }
        $pyReqs.Add($line)
      }
    }

    # Scan package.json (top-level inside skill folder, runtime dependencies only)
    $pkgFile = Join-Path $dir "package.json"
    if (Test-Path $pkgFile) {
      try {
        $pkgObj = Get-Content -Encoding UTF8 -Raw -Path $pkgFile | ConvertFrom-Json
        if ($pkgObj.PSObject.Properties.Name -contains "dependencies" -and $null -ne $pkgObj.dependencies) {
          foreach ($prop in $pkgObj.dependencies.PSObject.Properties) {
            $ver = [string]$prop.Value
            if ($ver -match '^(file:|workspace:|link:|git\+|https?://)') { continue }
            $npmDeps.Add("$($prop.Name)@$ver")
          }
        }
      } catch {
        Write-Warning "Skipping unreadable package.json at $pkgFile : $_"
      }
    }
  }

  return @{ Python = $pyReqs; Npm = $npmDeps }
}

function Merge-PypiPackages {
  param([string]$ListPath, [string]$SourceLabel, [string[]]$Specs)
  if ($Specs.Count -eq 0) { return 0 }
  $existingSpecs = @{}
  $existingText = ""
  if (Test-Path $ListPath) {
    $existingText = [System.IO.File]::ReadAllText($ListPath, [System.Text.Encoding]::UTF8)
    foreach ($line in ($existingText -split "`r?`n")) {
      $clean = ($line -split '#', 2)[0].Trim()
      if ([string]::IsNullOrWhiteSpace($clean)) { continue }
      $norm = Normalize-Pep503Name $clean
      if (-not [string]::IsNullOrWhiteSpace($norm)) {
        $hasConstraint = ($clean -match '[<>=!~]')
        if (-not $existingSpecs.ContainsKey($norm) -or $hasConstraint) {
          $existingSpecs[$norm] = $hasConstraint
        }
      }
    }
  }

  $toAdd = New-Object System.Collections.Generic.List[string]
  foreach ($spec in $Specs) {
    $norm = Normalize-Pep503Name $spec
    if ([string]::IsNullOrWhiteSpace($norm)) { continue }
    $specHasConstraint = ($spec -match '[<>=!~]')
    if (-not $existingSpecs.ContainsKey($norm)) {
      $existingSpecs[$norm] = $specHasConstraint
      $toAdd.Add($spec)
    } elseif (-not $existingSpecs[$norm] -and $specHasConstraint) {
      # Existing list only had bare package name; append constrained requirement so pip resolves newer minimum
      $existingSpecs[$norm] = $true
      $toAdd.Add($spec)
    }
  }
  if ($toAdd.Count -eq 0) { return 0 }

  $block = "`n# Auto-discovered from $SourceLabel`n" + ($toAdd -join "`n") + "`n"
  $newText = ($existingText.TrimEnd("`r", "`n")) + "`n" + $block
  Write-Utf8File -Path $ListPath -Text $newText
  Write-Host "    Auto-added $($toAdd.Count) Python package(s) to online/pypi-packages.txt: $($toAdd -join ', ')"
  return $toAdd.Count
}

function Merge-NpmPackages {
  param([string]$ListPath, [string]$SourceLabel, [string[]]$Specs)
  if ($Specs.Count -eq 0) { return 0 }
  $existing = New-Object 'System.Collections.Generic.HashSet[string]'
  $existingText = ""
  if (Test-Path $ListPath) {
    $existingText = [System.IO.File]::ReadAllText($ListPath, [System.Text.Encoding]::UTF8)
    foreach ($line in ($existingText -split "`r?`n")) {
      $clean = ($line -split '#', 2)[0].Trim()
      if (-not [string]::IsNullOrWhiteSpace($clean)) { [void]$existing.Add($clean) }
    }
  }

  $toAdd = New-Object System.Collections.Generic.List[string]
  foreach ($spec in $Specs) {
    if ($existing.Add($spec)) { $toAdd.Add($spec) }
  }
  if ($toAdd.Count -eq 0) { return 0 }

  $block = "`n# Auto-discovered from $SourceLabel`n" + ($toAdd -join "`n") + "`n"
  $newText = ($existingText.TrimEnd("`r", "`n")) + "`n" + $block
  Write-Utf8File -Path $ListPath -Text $newText
  Write-Host "    Auto-added $($toAdd.Count) npm package(s) to online/npm-packages.txt: $($toAdd -join ', ')"
  return $toAdd.Count
}

# --- Optional: -Add appends a new entry to online/skills-catalog.txt ----------
if (-not [string]::IsNullOrWhiteSpace($Add)) {
  if (-not (Test-Path $CatalogFile)) {
    Write-Utf8File -Path $CatalogFile -Text "# Unified Air-Gap Skill Catalog`n"
  }
  $existingCatalog = [System.IO.File]::ReadAllText($CatalogFile, [System.Text.Encoding]::UTF8)
  $already = $false
  foreach ($rawLine in ($existingCatalog -split "`r?`n")) {
    $clean = ($rawLine -split '#', 2)[0].Trim()
    if ([string]::IsNullOrWhiteSpace($clean)) { continue }
    $parts = $clean -split '\|' | ForEach-Object { $_.Trim() }
    $existingSrc = $parts[0]
    $existingSub = if ($parts.Count -ge 3) { $parts[2] } else { "" }
    if ($existingSrc -eq $Add.Trim() -and $existingSub -eq $Subpath.Trim()) {
      $already = $true
      break
    }
  }
  if ($already) {
    Write-Host "Catalog already contains '$Add' (subpath='$Subpath')."
  } else {
    $fields = @($Add.Trim())
    if (-not [string]::IsNullOrWhiteSpace($Branch) -or -not [string]::IsNullOrWhiteSpace($Subpath) -or ($Namespace -ne "global") -or -not [string]::IsNullOrWhiteSpace($Slug) -or -not [string]::IsNullOrWhiteSpace($Entry)) {
      $fields += $Branch.Trim()
      $fields += $Subpath.Trim()
      $fields += $Namespace.Trim()
      if (-not [string]::IsNullOrWhiteSpace($Slug) -or -not [string]::IsNullOrWhiteSpace($Entry)) {
        $fields += $Slug.Trim()
      }
      if (-not [string]::IsNullOrWhiteSpace($Entry)) {
        $fields += $Entry.Trim()
      }
    }
    $newLine = ($fields -join " | ")
    $updatedCatalog = ($existingCatalog.TrimEnd("`r", "`n")) + "`n" + $newLine + "`n"
    Write-Utf8File -Path $CatalogFile -Text $updatedCatalog
    Write-Host "==> Added to online/skills-catalog.txt: $newLine"
  }
}

if (-not (Test-Path $CatalogFile)) {
  throw "Catalog file not found: $CatalogFile"
}
if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
  throw "Required command 'git' not found in PATH."
}

# Load existing watermark state
$State = @{}
if (Test-Path $StateFile) {
  $stateObj = Get-Content -Encoding UTF8 -Raw -Path $StateFile | ConvertFrom-Json
  if ($null -ne $stateObj) {
    foreach ($p in $stateObj.PSObject.Properties) {
      $State[$p.Name] = $p.Value
    }
  }
}
$NextState = @{}
foreach ($k in $State.Keys) { $NextState[$k] = $State[$k] }

# Parse catalog entries
$Entries = New-Object System.Collections.Generic.List[hashtable]
foreach ($rawLine in Get-Content -Encoding UTF8 -Path $CatalogFile) {
  $clean = ($rawLine -split '#', 2)[0].Trim()
  if ([string]::IsNullOrWhiteSpace($clean)) { continue }
  $parts = @($clean -split '\|' | ForEach-Object { $_.Trim() })
  $src = $parts[0]
  if ([string]::IsNullOrWhiteSpace($src)) { continue }
  $eBranch = if ($parts.Count -ge 2) { $parts[1] } else { "" }
  $eSubpath = if ($parts.Count -ge 3) { $parts[2] } else { "" }
  $eNs = if ($parts.Count -ge 4 -and -not [string]::IsNullOrWhiteSpace($parts[3])) { $parts[3] } else { "global" }
  $eSlug = if ($parts.Count -ge 5) { $parts[4] } else { "" }
  $eEntry = if ($parts.Count -ge 6) { $parts[5] } else { "" }
  $Entries.Add(@{
    Source    = $src
    Branch    = $eBranch
    Subpath   = $eSubpath
    Namespace = $eNs
    Slug      = $eSlug
    Entry     = $eEntry
  })
}

if ($Entries.Count -eq 0) {
  Write-Host "Catalog $CatalogFile has no active entries."
  return
}

$BatchTime = [DateTimeOffset]::UtcNow.ToOffset([TimeSpan]::FromHours(8))
$Timestamp = $BatchTime.ToString("yyyyMMdd-HHmmss")
# Numeric SemVer components cannot contain leading zeroes.
$BatchVersion = '{0}.{1}.{2}' -f $BatchTime.ToString("yyyyMMdd"), [int]$BatchTime.ToString("HHmmss"), $BatchTime.Millisecond
$TmpBatch = Join-Path ([System.IO.Path]::GetTempPath()) "airgap-batch-delta-$PID"
New-Item -ItemType Directory -Force -Path $TmpBatch, (Join-Path $TmpBatch "skills"), (Join-Path $TmpBatch "suites") | Out-Null

$ManifestSkills = New-Object System.Collections.Generic.List[hashtable]
$ManifestSuites = New-Object System.Collections.Generic.List[hashtable]
$BatchVerifyReqs = New-Object System.Collections.Generic.List[string]
$BatchVerifyNames = New-Object 'System.Collections.Generic.HashSet[string]'
$ChangedCount = 0

try {
  Write-Host "==> Checking $($Entries.Count) catalog entries against sync watermark..."

  foreach ($item in $Entries) {
    $src = $item.Source
    $isGit = ($src -match '^(https?://|git@|ssh://)')

    $cacheSlug = if (-not [string]::IsNullOrWhiteSpace($item.Slug)) {
      Sanitize-Slug $item.Slug
    } else {
      $leaf = ($src.TrimEnd('/', '\') -split '[/\\]')[-1]
      Sanitize-Slug $leaf
    }

    $localBase = ""
    $currentSha = ""
    $shortSha = ""

    if ($isGit) {
      $repoDir = Join-Path $CacheDir $cacheSlug
      $branchLabel = if ([string]::IsNullOrWhiteSpace($item.Branch)) { "default" } else { $item.Branch }
      Write-Host "==> [Git] $src ($branchLabel, subpath='$($item.Subpath)') ..."

      $useSparse = (-not [string]::IsNullOrWhiteSpace($item.Subpath) -and $item.Subpath -ne ".")
      function Invoke-GitRetry {
        param([string[]]$GitArgs, [int]$MaxAttempts = 4, [string]$CleanDirOnFail = "")
        for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
          & git @GitArgs
          if ($LASTEXITCODE -eq 0) { return }
          if ($attempt -lt $MaxAttempts) {
            Write-Warning "git failed (attempt $attempt/$MaxAttempts, exit $LASTEXITCODE); retrying in 3s..."
            if ($CleanDirOnFail -and (Test-Path $CleanDirOnFail)) {
              Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $CleanDirOnFail
            }
            Start-Sleep -Seconds 3
          }
        }
        throw "git command failed after $MaxAttempts attempts: git $($GitArgs -join ' ')"
      }

      if (Test-Path (Join-Path $repoDir ".git")) {
        if ($useSparse) {
          & git -C $repoDir sparse-checkout set $item.Subpath 2>$null
        }
        if ([string]::IsNullOrWhiteSpace($item.Branch)) {
          Invoke-GitRetry -GitArgs @("-C", $repoDir, "fetch", "--depth", "1", "origin")
          & git -C $repoDir checkout -f FETCH_HEAD
          if ($LASTEXITCODE -ne 0) { throw "git checkout FETCH_HEAD failed for $src" }
        } else {
          Invoke-GitRetry -GitArgs @("-C", $repoDir, "fetch", "--depth", "1", "origin", $item.Branch)
          & git -C $repoDir checkout -B $item.Branch "origin/$($item.Branch)"
          if ($LASTEXITCODE -ne 0) { throw "git checkout failed for $src ($($item.Branch))" }
        }
      } else {
        if (Test-Path $repoDir) { Remove-Item -Recurse -Force $repoDir }
        $cloneArgs = @("clone", "--depth", "1")
        if ($useSparse) {
          $cloneArgs += @("--filter=blob:none", "--sparse")
        }
        if (-not [string]::IsNullOrWhiteSpace($item.Branch)) {
          $cloneArgs += @("--branch", $item.Branch)
        }
        $cloneArgs += @($src, $repoDir)
        Invoke-GitRetry -GitArgs $cloneArgs -CleanDirOnFail $repoDir
        if ($useSparse) {
          Invoke-GitRetry -GitArgs @("-C", $repoDir, "sparse-checkout", "set", $item.Subpath)
        }
      }
      $currentSha = (& git -C $repoDir rev-parse HEAD).Trim()
      $shortSha = $currentSha.Substring(0, 7)
      $localBase = $repoDir
    } else {
      $resolvedLocal = if ([System.IO.Path]::IsPathRooted($src)) { $src } else { Join-Path $RootDir $src }
      if (-not (Test-Path $resolvedLocal)) {
        throw "Local skill path not found: $resolvedLocal"
      }
      $localBase = (Resolve-Path $resolvedLocal).Path
      Write-Host "==> [Local] $localBase ..."
      $currentSha = Get-DirectoryContentHash -DirPath $localBase
      $shortSha = $currentSha.Substring(0, 7)
    }

    $layout = Discover-SkillLayout -BaseDir $localBase -ExplicitSubpath $item.Subpath
    $kind = $layout.Kind
    $resolvedSlug = $item.Slug
    if ($kind -eq "skill") {
      $skillName = Read-SkillName -SkillMdPath (Join-Path $layout.Path "SKILL.md")
      if ([string]::IsNullOrWhiteSpace($resolvedSlug)) {
        $resolvedSlug = if (-not [string]::IsNullOrWhiteSpace($skillName)) { $skillName } else { Sanitize-Slug (Split-Path -Leaf $layout.Path) }
      }
    } else {
      if ([string]::IsNullOrWhiteSpace($resolvedSlug)) {
        $resolvedSlug = $cacheSlug
      }
    }

    $stateKey = "$($item.Namespace)/${resolvedSlug}"
    $previous = $State[$stateKey]
    $prevSha = if ($previous) { [string]$previous.sha } else { "" }
    $statusTag = if (-not $prevSha) { "NEW" } elseif ($prevSha -ne $currentSha -or $previous.subpath -ne $item.Subpath) {
      "UPDATED"
    } else { "UNCHANGED" }

    if ($MarkCurrentSynced) {
      if ($statusTag -eq "UNCHANGED") { continue }
      Write-Host "    [MARK] ${stateKey} ($kind, $shortSha) recorded as synced."
      $NextState[$stateKey] = @{
        kind     = $kind
        source   = $src
        subpath  = $item.Subpath
        sha      = $currentSha
        version  = ""
        syncedAt = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
      }
      continue
    }

    if (-not $Force -and $statusTag -eq "UNCHANGED") {
      Write-Host "    [SKIP] ${stateKey} ($kind @ $shortSha) unchanged since last sync."
      continue
    }

    $ChangedCount++
    Write-Host "    [$statusTag] ${stateKey} ($kind @ $shortSha, version=$BatchVersion)"

    if ($DryRun) {
      continue
    }

    # Auto-discover Python & npm dependencies declared inside the skill(s)
    $deps = Collect-SkillDependencies -SkillDirs $layout.SkillDirs
    if ($deps.Python.Count -gt 0) {
      [void](Merge-PypiPackages -ListPath $PypiListFile -SourceLabel "${resolvedSlug}" -Specs $deps.Python.ToArray())
      foreach ($spec in $deps.Python) {
        $norm = Normalize-Pep503Name $spec
        if (-not [string]::IsNullOrWhiteSpace($norm) -and $BatchVerifyNames.Add($norm)) {
          $BatchVerifyReqs.Add($spec)
        }
      }
    }
    if ($deps.Npm.Count -gt 0) {
      [void](Merge-NpmPackages -ListPath $NpmListFile -SourceLabel "${resolvedSlug}" -Specs $deps.Npm.ToArray())
    }

    if ($kind -eq "skill") {
      $zipName = "${resolvedSlug}-${BatchVersion}-${shortSha}.zip"
      $zipRel = "skills/$zipName"
      $zipFull = Join-Path $TmpBatch ($zipRel -replace '/', '\')
      Write-Host "    Packing single Skill ZIP -> $zipRel ..."
      $fileCount = Pack-SingleSkillZip -SourceDir $layout.Path -OutZip $zipFull -OverrideVersion $BatchVersion -RepoRoot $localBase
      $zipSha = (Get-FileHash -Algorithm SHA256 -Path $zipFull).Hash.ToLowerInvariant()
      $ManifestSkills.Add(@{
        namespace  = $item.Namespace
        slug       = $resolvedSlug
        version    = $BatchVersion
        commit     = $shortSha
        sourceCommit = $currentSha
        source     = $src
        file       = $zipRel
        fileCount  = $fileCount
        sha256     = $zipSha
        visibility = "PUBLIC"
      })
    } else {
      $zipName = "${resolvedSlug}-suite-bundle-${BatchVersion}-${shortSha}.zip"
      $zipRel = "suites/$zipName"
      $zipFull = Join-Path $TmpBatch ($zipRel -replace '/', '\')
      Write-Host "    Packing Suite Bundle ZIP -> $zipRel ..."
      $packArgs = @{
        SkillsDir   = $layout.Path
        Namespace   = $item.Namespace
        Slug        = $resolvedSlug
        Version     = $BatchVersion
        DisplayName = $resolvedSlug
        Summary     = "Synced from $src ($shortSha)."
        Output      = $zipFull
      }
      if (-not [string]::IsNullOrWhiteSpace($item.Entry)) {
        $packArgs["Entry"] = $item.Entry
      }
      & $PackSuiteScript @packArgs
      $zipSha = (Get-FileHash -Algorithm SHA256 -Path $zipFull).Hash.ToLowerInvariant()
      $ManifestSuites.Add(@{
        namespace = $item.Namespace
        slug      = $resolvedSlug
        version   = $BatchVersion
        commit    = $shortSha
        sourceCommit = $currentSha
        source    = $src
        file      = $zipRel
        sha256    = $zipSha
      })
    }

    $NextState[$stateKey] = @{
      kind     = $kind
      source   = $src
      subpath  = $item.Subpath
      sha      = $currentSha
      version  = $BatchVersion
      syncedAt = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
    }
  }

  if ($MarkCurrentSynced) {
    $pypiHashMark = if (Test-Path $PypiListFile) { (Get-FileHash -Algorithm SHA256 -Path $PypiListFile).Hash.ToLowerInvariant() } else { "" }
    $npmHashMark = if (Test-Path $NpmListFile) { (Get-FileHash -Algorithm SHA256 -Path $NpmListFile).Hash.ToLowerInvariant() } else { "" }
    $NextState["__deps_watermark__"] = @{
      pypiHash = $pypiHashMark
      npmHash  = $npmHashMark
      syncedAt = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
    }
    Write-Utf8File -Path $StateFile -Text (($NextState | ConvertTo-Json -Depth 6) + "`n")
    Write-Host "`nWatermark updated in online/.sync-state/batch-state.json. Future runs will only pack newly added or updated skills."
    return
  }

  if ($DryRun) {
    Write-Host "`n[DryRun] $ChangedCount skill/suite item(s) would be packed. No files or state were modified."
    return
  }

  # Harvest incremental npm + PyPI dependencies when lists changed (or on first sync / -RefreshDeps / -FullDeps)
  $pypiHash = if (Test-Path $PypiListFile) { (Get-FileHash -Algorithm SHA256 -Path $PypiListFile).Hash.ToLowerInvariant() } else { "" }
  $npmHash = if (Test-Path $NpmListFile) { (Get-FileHash -Algorithm SHA256 -Path $NpmListFile).Hash.ToLowerInvariant() } else { "" }
  $prevPypiHash = if ($State.ContainsKey("__deps_watermark__")) { [string]$State["__deps_watermark__"].pypiHash } else { "" }
  $prevNpmHash = if ($State.ContainsKey("__deps_watermark__")) { [string]$State["__deps_watermark__"].npmHash } else { "" }
  $pypiChanged = ($pypiHash -ne $prevPypiHash)
  $npmChanged = ($npmHash -ne $prevNpmHash)

  $depsArchiveRel = ""
  $depsArchiveSha = ""
  if ($DepsArchive) {
    $archiveContents = & tar -tzf $DepsArchive
    if ($LASTEXITCODE -ne 0 -or -not ($archiveContents -match '^(\./)?DEPS-MANIFEST\.txt$')) {
      throw "Expected a unified dependency archive generated by sync-deps: $DepsArchive"
    }
    $depsArchiveRel = "deps-delta.tar.gz"
    $depsOut = Join-Path $TmpBatch $depsArchiveRel
    Copy-Item -LiteralPath $DepsArchive -Destination $depsOut
    $depsArchiveSha = (Get-FileHash -Algorithm SHA256 -Path $depsOut).Hash.ToLowerInvariant()
  } elseif (-not $SkipDeps) {
    $runNpm = ($FullDeps -or $RefreshDeps -or $npmChanged)
    $runPypi = ($FullDeps -or $RefreshDeps -or $pypiChanged)
    if (-not $runNpm -and -not $runPypi) {
      Write-Host "`n==> npm/PyPI package lists unchanged since last sync; skipping dependency harvest (use -RefreshDeps to force)."
    } else {
      Write-Host "`n==> Checking & harvesting incremental npm / PyPI dependencies (npm=$runNpm, pypi=$runPypi)..."
      $depsOut = Join-Path $TmpBatch "deps-delta.tar.gz"
      $depsArgs = @{ Output = $depsOut }
      if ($FullDeps) { $depsArgs["Full"] = $true }
      if (-not $runNpm) { $depsArgs["SkipNpm"] = $true }
      if (-not $runPypi) { $depsArgs["SkipPypi"] = $true }
      & $SyncDepsScript @depsArgs
      if (Test-Path $depsOut) {
        $depsArchiveRel = "deps-delta.tar.gz"
        $depsArchiveSha = (Get-FileHash -Algorithm SHA256 -Path $depsOut).Hash.ToLowerInvariant()
        # Remove redundant sidecar inside inner staging dir; top-level batch has its own .sha256
        if (Test-Path "${depsOut}.sha256") { Remove-Item -Force "${depsOut}.sha256" }
      }
      $NextState["__deps_watermark__"] = @{
        pypiHash = $pypiHash
        npmHash  = $npmHash
        syncedAt = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
      }
    }
  }

  if ($ManifestSkills.Count -eq 0 -and $ManifestSuites.Count -eq 0 -and [string]::IsNullOrWhiteSpace($depsArchiveRel)) {
    Write-Host "`nEverything is already up to date (no skill/suite changes and no new npm/PyPI dependencies). Nothing to transfer."
    return
  }

  # Write merged requirements.txt for offline intranet verification
  $verifyReqRel = ""
  if ($BatchVerifyReqs.Count -gt 0) {
    $verifyReqRel = "verify-requirements.txt"
    Write-Utf8File -Path (Join-Path $TmpBatch $verifyReqRel) -Text (($BatchVerifyReqs -join "`n") + "`n")
  }

  # Embed universal intranet Agent runbook & quick readme inside the batch archive
  if (Test-Path $AgentRunbookFile) {
    Copy-Item -Path $AgentRunbookFile -Destination (Join-Path $TmpBatch "AGENT-IMPORT-BATCH.md") -Force
  }
  $readmeLines = @(
    "Air-Gapped SkillHub Periodic Batch Delta Archive"
    "Generated at: $($BatchTime.ToString('yyyy-MM-ddTHH:mm:ss.fffzzz'))"
    "Batch version: $BatchVersion"
    "Contents: $($ManifestSkills.Count) single skill(s), $($ManifestSuites.Count) suite(s), deps=$(if ($depsArchiveRel) {'yes'} else {'no'})"
    ""
    "Import on the intranet Ubuntu server with ONE command:"
    "  cd /mnt/airgap-skill-marketplace"
    "  ./deploy/scripts/import-batch-delta.sh /tmp/<this-archive>.tar.gz"
  ) -join "`n"
  Write-Utf8File -Path (Join-Path $TmpBatch "README-IMPORT.txt") -Text ($readmeLines + "`n")

  # Write BATCH-MANIFEST.json
  $manifestObj = @{
    schemaVersion      = 1
    kind               = "skillhub-batch-delta"
    version            = $BatchVersion
    createdAt          = $BatchTime.ToString("yyyy-MM-ddTHH:mm:ss.fffzzz")
    skills             = @($ManifestSkills)
    suites             = @($ManifestSuites)
    depsArchive        = $depsArchiveRel
    depsSha256         = $depsArchiveSha
    verifyRequirements = $verifyReqRel
  }
  Write-Utf8File -Path (Join-Path $TmpBatch "BATCH-MANIFEST.json") -Text (($manifestObj | ConvertTo-Json -Depth 8) + "`n")

  if ([string]::IsNullOrWhiteSpace($Output)) {
    $Output = Join-Path $DistDir "skillhub-batch-delta-${Timestamp}.tar.gz"
  }
  New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Output) | Out-Null

  Write-Host "`n==> Packing unified batch delta archive -> $Output ..."
  & tar -czf $Output -C $TmpBatch .
  if ($LASTEXITCODE -ne 0) { throw "tar failed creating batch delta archive" }

  $outSha = (Get-FileHash -Algorithm SHA256 -Path $Output).Hash.ToLowerInvariant()
  Write-Utf8File -Path "${Output}.sha256" -Text ("$outSha  $(Split-Path -Leaf $Output)`n")

  # Persist watermark ONLY after the archive is safely created
  Write-Utf8File -Path $StateFile -Text (($NextState | ConvertTo-Json -Depth 6) + "`n")

  Write-Host ""
  Write-Host "========================================================================"
  Write-Host "BATCH DELTA READY!"
  Write-Host "  Archive : $Output"
  Write-Host "  Size    : $([math]::Round((Get-Item $Output).Length / 1MB, 2)) MB"
  Write-Host "  Skills  : $($ManifestSkills.Count) single skill(s)"
  Write-Host "  Suites  : $($ManifestSuites.Count) suite bundle(s)"
  Write-Host "  Deps    : $(if ($depsArchiveRel) {'included (deps-delta.tar.gz)'} else {'none (unchanged)'})"
  Write-Host ""
  Write-Host "Copy this SINGLE .tar.gz (+ .sha256) to your intranet Ubuntu server and run:"
  Write-Host "  ./deploy/scripts/import-batch-delta.sh /tmp/$(Split-Path -Leaf $Output)"
  Write-Host "========================================================================"
} finally {
  Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $TmpBatch
}
