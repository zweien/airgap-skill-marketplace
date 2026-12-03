<#
.SYNOPSIS
  Package a folder of Agent Skills (each containing SKILL.md) into a single
  iflytek/skillhub Suite Bundle ZIP (SUITE.yaml + skills/<slug>/...) ready for
  one-shot Web UI import.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\client\pack-suite-bundle.ps1 `
    -SkillsDir "C:\path\to\my-plugin\skills" `
    -Namespace "global" `
    -Slug "engineering-skills" `
    -Entry "setup-guide" `
    -DisplayName "Engineering Workflow Skills" `
    -Summary "Curated engineering workflow skills"
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory = $true)]
  [string]$SkillsDir,

  [Parameter(Mandatory = $true)]
  [string]$Slug,

  [string]$Namespace = "global",
  [string]$Version = "1.0.0",
  [string]$Entry = "",
  [string]$DisplayName = "",
  [string]$Summary = "",
  [string]$Overview = "",

  [ValidateSet("PUBLIC", "NAMESPACE_ONLY", "PRIVATE")]
  [string]$Visibility = "PUBLIC",

  [ValidateSet("CREATE", "UPDATE")]
  [string]$Mode = "CREATE",

  [string]$BaseVersion = "",
  [string]$Output = ""
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

$ResolvedSkillsDir = (Resolve-Path $SkillsDir).Path
$RootDir = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path

$SkillFolders = @(
  Get-ChildItem -Path $ResolvedSkillsDir -Directory |
    Where-Object { Test-Path (Join-Path $_.FullName "SKILL.md") } |
    Sort-Object Name
)

if ($SkillFolders.Count -eq 0) {
  throw "No skill directories containing SKILL.md found under $ResolvedSkillsDir"
}
if ($SkillFolders.Count -gt 100) {
  throw "SkillHub supports at most 100 members per Suite (found $($SkillFolders.Count))."
}

if ([string]::IsNullOrWhiteSpace($Entry)) {
  $Entry = $SkillFolders[0].Name
} elseif (-not ($SkillFolders.Name -contains $Entry)) {
  throw "Entry skill '$Entry' was not found among discovered skills: $($SkillFolders.Name -join ', ')"
}

if ([string]::IsNullOrWhiteSpace($DisplayName)) {
  $DisplayName = $Slug
}
if ([string]::IsNullOrWhiteSpace($Summary)) {
  $Summary = "Skill Suite containing $($SkillFolders.Count) skills (entry: $Entry)."
}
if ([string]::IsNullOrWhiteSpace($Overview)) {
  $Overview = "Start with the entry Skill '$Entry' and follow its guidance to invoke member Skills."
}
if ($Mode -eq "UPDATE" -and [string]::IsNullOrWhiteSpace($BaseVersion)) {
  throw "-BaseVersion is required when -Mode is UPDATE."
}

function ConvertTo-YamlDoubleQuoted {
  param([string]$Value)
  $escaped = $Value.Replace('\', '\\').Replace('"', '\"').Replace("`r", '').Replace("`n", '\n')
  return '"' + $escaped + '"'
}

$YamlLines = New-Object System.Collections.Generic.List[string]
$YamlLines.Add("apiVersion: skillhub.iflytek.com/v1alpha1")
$YamlLines.Add("kind: SkillSuiteBundle")
$YamlLines.Add("metadata:")
$YamlLines.Add("  namespace: $Namespace")
$YamlLines.Add("  slug: $Slug")
$YamlLines.Add("spec:")
$YamlLines.Add("  mode: $Mode")
if ($Mode -eq "UPDATE") {
  $YamlLines.Add("  baseVersion: $BaseVersion")
}
$YamlLines.Add("  version: $Version")
$YamlLines.Add("  displayName: $(ConvertTo-YamlDoubleQuoted $DisplayName)")
$YamlLines.Add("  summary: $(ConvertTo-YamlDoubleQuoted $Summary)")
$YamlLines.Add("  overview: $(ConvertTo-YamlDoubleQuoted $Overview)")
$YamlLines.Add("  visibility: $Visibility")
$YamlLines.Add("  entry: $(ConvertTo-YamlDoubleQuoted "@$Namespace/$Entry")")
$YamlLines.Add("  members:")

foreach ($folder in $SkillFolders) {
  $memberSlug = $folder.Name
  $YamlLines.Add("    - skill: $(ConvertTo-YamlDoubleQuoted "@$Namespace/$memberSlug")")
  $YamlLines.Add("      package:")
  $YamlLines.Add("        path: skills/$memberSlug")
  $YamlLines.Add("        visibility: $Visibility")
}

$SuiteYaml = ($YamlLines -join "`n") + "`n"

if ([string]::IsNullOrWhiteSpace($Output)) {
  $DistDir = Join-Path $RootDir "dist"
  New-Item -ItemType Directory -Force -Path $DistDir | Out-Null
  $Output = Join-Path $DistDir "${Slug}-suite-bundle-${Version}.zip"
} else {
  $OutParent = Split-Path -Parent $Output
  if (-not [string]::IsNullOrWhiteSpace($OutParent)) {
    New-Item -ItemType Directory -Force -Path $OutParent | Out-Null
  }
}

if (Test-Path $Output) {
  Remove-Item -Force $Output
}

# Build ZIP using forward-slash POSIX paths so Linux/Java ZipInputStream reads it cleanly.
$zipStream = [System.IO.File]::Create($Output)
try {
  $archive = New-Object System.IO.Compression.ZipArchive($zipStream, [System.IO.Compression.ZipArchiveMode]::Create, $false)
  try {
    # 1. Write root SUITE.yaml (UTF-8 without BOM, LF endings)
    $yamlEntry = $archive.CreateEntry("SUITE.yaml", [System.IO.Compression.CompressionLevel]::Optimal)
    $writer = New-Object System.IO.StreamWriter($yamlEntry.Open(), (New-Object System.Text.UTF8Encoding($false)))
    try {
      $writer.Write($SuiteYaml)
    } finally {
      $writer.Dispose()
    }

    # 2. Add each member skill's files under skills/<slug>/...
    $fileCount = 0
    foreach ($folder in $SkillFolders) {
      $memberSlug = $folder.Name
      $baseLen = $folder.FullName.Length
      Get-ChildItem -Path $folder.FullName -Recurse -File | ForEach-Object {
        $relPath = $_.FullName.Substring($baseLen).TrimStart('\', '/').Replace('\', '/')
        if ($relPath -match '(^|/)\.skillhub(/|$)' -or $relPath -match '(^|/)(\.DS_Store|Thumbs\.db)$') {
          return
        }
        $entryName = "skills/$memberSlug/$relPath"
        $zipEntry = $archive.CreateEntry($entryName, [System.IO.Compression.CompressionLevel]::Optimal)
        $zipEntryStream = $zipEntry.Open()
        try {
          $srcStream = [System.IO.File]::OpenRead($_.FullName)
          try {
            $srcStream.CopyTo($zipEntryStream)
          } finally {
            $srcStream.Dispose()
          }
        } finally {
          $zipEntryStream.Dispose()
        }
        $fileCount++
      }
    }
  } finally {
    $archive.Dispose()
  }
} finally {
  $zipStream.Dispose()
}

Write-Host "DONE! Suite Bundle created:"
Write-Host "  Output    : $Output"
Write-Host "  Coordinate: @$Namespace/$Slug@$Version (entry: @$Namespace/$Entry)"
Write-Host "  Members   : $($SkillFolders.Count) skills ($fileCount files)"
Get-Item $Output | Format-Table Name, @{N="SizeKB";E={[math]::Round($_.Length/1KB,2)}}, LastWriteTime
