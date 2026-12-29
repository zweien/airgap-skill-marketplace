<#
.SYNOPSIS
  Unified ONE-COMMAND dependency harvester for internet-connected Windows hosts.
  Harvests both npm (online/npm-packages.txt) and Python/PyPI (online/pypi-packages.txt)
  dependencies and packs any changes into a SINGLE transfer archive:
    dist/deps-delta-YYYYMMDD-HHMMSS.tar.gz
  Import on the intranet server with ONE command:
    ./deploy/scripts/import-deps.sh /path/to/deps-delta-*.tar.gz

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\online\sync-deps.ps1
  powershell -ExecutionPolicy Bypass -File .\online\sync-deps.ps1 -NpmPackages "tsx@latest" -PypiPackages "requests"
  powershell -ExecutionPolicy Bypass -File .\online\sync-deps.ps1 -Full
#>
[CmdletBinding()]
param(
  [switch]$Full,
  [switch]$SkipNpm,
  [switch]$SkipPypi,
  [string[]]$NpmPackages = @(),
  [string[]]$PypiPackages = @(),
  [string]$Output = ""
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$RootDir = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$Timestamp = (Get-Date).ToUniversalTime().ToString("yyyyMMdd-HHmmss")
$TmpBundle = Join-Path ([System.IO.Path]::GetTempPath()) "airgap-deps-bundle-$PID"
New-Item -ItemType Directory -Force -Path $TmpBundle, (Join-Path $RootDir "dist") | Out-Null

$Included = New-Object System.Collections.Generic.List[string]

try {
  if (-not $SkipNpm) {
    $npmOut = Join-Path $TmpBundle "verdaccio-delta.tar.gz"
    Write-Host "================ [1/2] Harvesting npm dependencies ================"
    $npmArgs = @{ Output = $npmOut }
    if ($Full) { $npmArgs["Full"] = $true }
    if ($NpmPackages.Count -gt 0) { $npmArgs["ExtraPackages"] = $NpmPackages }
    & (Join-Path $PSScriptRoot "sync-npm-delta.ps1") @npmArgs
    if (Test-Path $npmOut) {
      $Included.Add("verdaccio-delta.tar.gz")
      & (Join-Path $PSScriptRoot "generate-dsh-market-index.ps1") -OutputPath (Join-Path $TmpBundle "dsh-market.json")
      $Included.Add("dsh-market.json")
    }
  }

  if (-not $SkipPypi) {
    $pypiOut = Join-Path $TmpBundle "pypi-delta.tar.gz"
    Write-Host "================ [2/2] Harvesting PyPI dependencies ==============="
    $pypiArgs = @{ Output = $pypiOut }
    if ($Full) { $pypiArgs["Full"] = $true }
    if ($PypiPackages.Count -gt 0) { $pypiArgs["ExtraPackages"] = $PypiPackages }
    & (Join-Path $PSScriptRoot "sync-pypi-delta.ps1") @pypiArgs
    if (Test-Path $pypiOut) { $Included.Add("pypi-delta.tar.gz") }
  }

  if ($Included.Count -eq 0) {
    Write-Host "`nNo new npm or PyPI dependencies detected since last sync. Nothing to transfer."
    return
  }

  $manifest = @(
    "kind=unified-deps-bundle"
    "mode=$(if ($Full) { 'full' } else { 'delta' })"
    "created_at=$((Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ'))"
    "parts=$($Included -join ',')"
  ) -join "`n"
  [System.IO.File]::WriteAllText((Join-Path $TmpBundle "DEPS-MANIFEST.txt"), $manifest + "`n", (New-Object System.Text.UTF8Encoding($false)))

  if ([string]::IsNullOrWhiteSpace($Output)) {
    $kind = if ($Full) { "full" } else { "delta" }
    $Output = Join-Path $RootDir "dist\deps-${kind}-${Timestamp}.tar.gz"
  }
  New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Output) | Out-Null

  Write-Host "`n==> Packing unified transfer archive -> $Output ..."
  & tar -czf $Output -C $TmpBundle .
  if ($LASTEXITCODE -ne 0) { throw "tar failed creating unified deps bundle" }

  $sha = (Get-FileHash -Algorithm SHA256 -Path $Output).Hash.ToLowerInvariant()
  [System.IO.File]::WriteAllText("${Output}.sha256", "$sha  $(Split-Path -Leaf $Output)`n", (New-Object System.Text.UTF8Encoding($false)))

  Write-Host "`nDONE! Transfer this SINGLE file to the intranet and run ./deploy/scripts/import-deps.sh:"
  Get-Item $Output | Format-Table Name, @{N="SizeMB";E={[math]::Round($_.Length/1MB,2)}}, LastWriteTime
} finally {
  Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $TmpBundle
}
