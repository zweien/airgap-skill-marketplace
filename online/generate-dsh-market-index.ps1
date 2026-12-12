<#
.SYNOPSIS
  Generate the DSH Format-1 plugin market index (deploy/mirror-portal/dsh-market/index.json)
  from online/dsh-market-meta.json and the local Verdaccio staging storage cache.

.DESCRIPTION
  Reads curated titles/categories/intranet notes from online/dsh-market-meta.json,
  enriches each plugin with the exact latest version, engines.dsh, author, repository,
  and publishTimestamp from online/.staging-storage/<pkg>/package.json (when present),
  and writes a valid DSH Format-1 index.json for both the Web UI and DSH Desktop Discover.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\online\generate-dsh-market-index.ps1
#>
[CmdletBinding()]
param(
  [string]$MetaPath = "",
  [string]$StagingDir = "",
  [string]$OutputPath = ""
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$RootDir = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
if ([string]::IsNullOrWhiteSpace($MetaPath)) {
  $MetaPath = Join-Path $RootDir "online\dsh-market-meta.json"
}
if ([string]::IsNullOrWhiteSpace($StagingDir)) {
  $StagingDir = Join-Path $RootDir "online\.staging-storage"
}
if ([string]::IsNullOrWhiteSpace($OutputPath)) {
  $OutputPath = Join-Path $RootDir "deploy\mirror-portal\dsh-market\index.json"
}

if (-not (Test-Path $MetaPath)) {
  throw "Metadata file not found: $MetaPath"
}

$meta = [System.IO.File]::ReadAllText($MetaPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json

function Get-VerdaccioPkgMeta {
  param([string]$PkgName, [string]$StorageRoot)
  $rel = $PkgName -replace '/', '\'
  $pkgJsonPath = Join-Path (Join-Path $StorageRoot $rel) "package.json"
  if (-not (Test-Path $pkgJsonPath)) {
    return $null
  }
  try {
    return ([System.IO.File]::ReadAllText($pkgJsonPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json)
  } catch {
    Write-Warning "Failed to parse Verdaccio metadata for ${PkgName}: $_"
    return $null
  }
}

$pluginsOut = New-Object System.Collections.Generic.List[object]

foreach ($entry in $meta.plugins) {
  $pkgName = $entry.name
  $vMeta = Get-VerdaccioPkgMeta -PkgName $pkgName -StorageRoot $StagingDir

  $version = $entry.fallbackVersion
  $engines = $entry.fallbackEngines
  $publishTs = [int64][DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
  $authorObj = $null
  $repoObj = $null

  if ($null -ne $vMeta) {
    $latestVer = $null
    if ($vMeta.PSObject.Properties["dist-tags"] -and $vMeta."dist-tags".PSObject.Properties["latest"]) {
      $latestVer = $vMeta."dist-tags".latest
    }
    if ($latestVer -and $vMeta.versions.PSObject.Properties[$latestVer]) {
      $verData = $vMeta.versions.$latestVer
      $version = $latestVer

      if ($verData.PSObject.Properties["engines"] -and $null -ne $verData.engines) {
        if ($verData.engines.PSObject.Properties["dsh"] -and -not [string]::IsNullOrWhiteSpace([string]$verData.engines.dsh)) {
          $engines = [PSCustomObject]@{ dsh = [string]$verData.engines.dsh }
        }
      }

      if ($vMeta.PSObject.Properties["time"] -and $vMeta.time.PSObject.Properties[$latestVer]) {
        try {
          $dt = [DateTimeOffset]::Parse([string]$vMeta.time.$latestVer)
          $publishTs = [int64]$dt.ToUnixTimeSeconds()
        } catch {}
      }

      if ($verData.PSObject.Properties["author"] -and $null -ne $verData.author) {
        if ($verData.author -is [string] -and -not [string]::IsNullOrWhiteSpace($verData.author)) {
          $authorObj = $verData.author.Trim()
        } elseif ($verData.author.PSObject.Properties["name"] -and -not [string]::IsNullOrWhiteSpace([string]$verData.author.name)) {
          $authorObj = ([string]$verData.author.name).Trim()
        }
      }

      if ($verData.PSObject.Properties["repository"] -and $null -ne $verData.repository) {
        $repoUrl = ""
        if ($verData.repository -is [string]) {
          $repoUrl = $verData.repository
        } elseif ($verData.repository.PSObject.Properties["url"]) {
          $repoUrl = [string]$verData.repository.url
        }
        $repoUrl = $repoUrl -replace '^git\+', '' -replace '\.git$', ''
        if ($repoUrl -match '^https?://') {
          $repoObj = [ordered]@{ url = $repoUrl }
        }
      }
    }
  }

  $verEntry = [PSCustomObject]@{
    version          = $version
    publishTimestamp = $publishTs
    source           = [PSCustomObject]@{
      type = "npm"
    }
  }
  if ($null -ne $engines -and $engines.PSObject.Properties["dsh"] -and -not [string]::IsNullOrWhiteSpace([string]$engines.dsh)) {
    $verEntry | Add-Member -NotePropertyName "engines" -NotePropertyValue ([PSCustomObject]@{ dsh = [string]$engines.dsh })
  }

  $pluginMeta = [PSCustomObject]@{
    category = $entry.category
    labels   = @($entry.labels)
  }

  $pluginObj = [PSCustomObject]@{
    name        = $pkgName
    title       = $entry.title
    description = $entry.description
    metadata    = $pluginMeta
    keywords    = @($entry.keywords)
    versions    = @($verEntry)
  }
  if (-not [string]::IsNullOrWhiteSpace($authorObj)) {
    $pluginObj | Add-Member -NotePropertyName "author" -NotePropertyValue $authorObj
  }
  if ($null -ne $repoObj) {
    $pluginObj | Add-Member -NotePropertyName "repository" -NotePropertyValue ([PSCustomObject]$repoObj)
  }
  if ($entry.PSObject.Properties["intranetNote"] -and -not [string]::IsNullOrWhiteSpace($entry.intranetNote)) {
    $pluginObj | Add-Member -NotePropertyName "intranetNote" -NotePropertyValue ([string]$entry.intranetNote)
  }

  $pluginsOut.Add($pluginObj)
}

$indexObj = [PSCustomObject]@{
  format      = [int]$meta.format
  generatedAt = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
  title       = $meta.title
  description = $meta.description
  metadata    = $meta.metadata
  plugins     = $pluginsOut.ToArray()
}

$outDir = Split-Path -Parent $OutputPath
New-Item -ItemType Directory -Force -Path $outDir | Out-Null
$json = $indexObj | ConvertTo-Json -Depth 12
[System.IO.File]::WriteAllText($OutputPath, $json + "`n", (New-Object System.Text.UTF8Encoding($false)))

Write-Host "==> Generated DSH plugin market index ($($pluginsOut.Count) plugins): $OutputPath"
