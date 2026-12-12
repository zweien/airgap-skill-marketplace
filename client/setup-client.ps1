<#
.SYNOPSIS
  Intranet developer workstation bootstrap script (Windows PowerShell).
  1. Verifies Node.js & npm
  2. Optionally configures intranet private CA trust (npm cafile + user NODE_EXTRA_CA_CERTS)
  3. Sets the user's default npm registry and @astron-team registry to Verdaccio
  4. Installs @astron-team/skillhub globally from Verdaccio
  5. Persists the intranet SkillHub registry URL in ~/.skillhub/config.json
  6. Ensures the universal ~/.agents/skills directory exists

.EXAMPLE
  .\client\setup-client.ps1 `
    -SkillHubUrl "https://skillhub.internal.example.com" `
    -NpmRegistry "http://192.0.2.10:14873"

.EXAMPLE
  .\client\setup-client.ps1 `
    -SkillHubUrl "https://skillhub.internal.example.com" `
    -NpmRegistry "https://npm.internal.example.com" `
    -CaCert "C:\certs\internal-ca.crt"
#>
[CmdletBinding()]
param(
  [string]$SkillHubUrl = "",
  [string]$NpmRegistry = "",
  [string]$PypiIndexUrl = "",
  [string]$CaCert = "",
  [string]$CliVersion = "latest",
  # Compatibility with existing setup commands. Verdaccio is now the default.
  [switch]$SetGlobalNpm
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

if ([string]::IsNullOrWhiteSpace($SkillHubUrl)) { $SkillHubUrl = "$($env:SKILLHUB_REGISTRY)" }
if ([string]::IsNullOrWhiteSpace($NpmRegistry)) { $NpmRegistry = "$($env:AIRGAP_NPM_REGISTRY)" }
if ([string]::IsNullOrWhiteSpace($PypiIndexUrl)) { $PypiIndexUrl = "$($env:AIRGAP_PYPI_INDEX_URL)" }
if ([string]::IsNullOrWhiteSpace($SkillHubUrl) -or [string]::IsNullOrWhiteSpace($NpmRegistry)) {
  throw "Both -SkillHubUrl (or SKILLHUB_REGISTRY) and -NpmRegistry (or AIRGAP_NPM_REGISTRY) are required."
}

$SkillHubUrl = $SkillHubUrl.TrimEnd('/')
$NpmRegistry = $NpmRegistry.TrimEnd('/')

foreach ($cmd in @("node", "npm.cmd")) {
  if (-not (Get-Command $cmd -ErrorAction SilentlyContinue)) {
    throw "Required command '$cmd' not found in PATH. Please install Node.js (v18+) first."
  }
}

if (-not [string]::IsNullOrWhiteSpace($CaCert)) {
  if (-not (Test-Path $CaCert)) {
    throw "CA cert file not found: $CaCert"
  }
  $ResolvedCa = (Resolve-Path $CaCert).Path
  Write-Host "==> Configuring private CA trust ($ResolvedCa)..."
  $env:NODE_EXTRA_CA_CERTS = $ResolvedCa
  [Environment]::SetEnvironmentVariable("NODE_EXTRA_CA_CERTS", $ResolvedCa, "User")
  & npm.cmd config set cafile $ResolvedCa
  if ($LASTEXITCODE -ne 0) { throw "npm config set cafile failed" }
}

Write-Host "==> Setting the current user's npm registries to $NpmRegistry..."
& npm.cmd config set --location=user "registry=$NpmRegistry" "@astron-team:registry=$NpmRegistry"
if ($LASTEXITCODE -ne 0) { throw "npm config set registry failed" }

$EffectiveRegistries = & npm.cmd config get registry "@astron-team:registry"
if ($LASTEXITCODE -ne 0) { throw "npm config get registry failed" }
if ($EffectiveRegistries -notcontains "registry=$NpmRegistry" -or
    $EffectiveRegistries -notcontains "@astron-team:registry=$NpmRegistry") {
  Write-Warning "A project or environment override is taking precedence over the user's npm registries. Check the project's .npmrc and npm environment variables."
}

Write-Host "==> Installing @astron-team/skillhub@$CliVersion from $NpmRegistry..."
& npm.cmd install -g "@astron-team/skillhub@$CliVersion" `
  --registry $NpmRegistry `
  --no-audit `
  --no-fund
if ($LASTEXITCODE -ne 0) { throw "npm install failed with exit code $LASTEXITCODE" }

# Raise hardcoded 500-file ZIP extraction limit in @astron-team/skillhub CLI so icon-rich skills (e.g. ppt-master) install cleanly.
# Resolve via PowerShell/.NET Unicode APIs (Get-Command / $env:APPDATA) first so non-ASCII Windows usernames
# are never garbled by PowerShell 5.1's default GBK/OEM console decoding of `npm.cmd root -g` UTF-8 stdout.
try {
  $CliCandidates = New-Object System.Collections.Generic.List[string]
  $shCmd = Get-Command "skillhub.cmd" -ErrorAction SilentlyContinue
  if ($shCmd -and $shCmd.Source) {
    $CliCandidates.Add((Join-Path (Split-Path -Parent $shCmd.Source) "node_modules\@astron-team\skillhub\dist\index.js"))
  }
  if (-not [string]::IsNullOrWhiteSpace($env:APPDATA)) {
    $CliCandidates.Add((Join-Path $env:APPDATA "npm\node_modules\@astron-team\skillhub\dist\index.js"))
  }
  $prevEnc = [Console]::OutputEncoding
  try {
    [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
    $GlobalNpmRoot = (& npm.cmd root -g).Trim()
    if (-not [string]::IsNullOrWhiteSpace($GlobalNpmRoot)) {
      $CliCandidates.Add((Join-Path $GlobalNpmRoot "@astron-team\skillhub\dist\index.js"))
    }
  } finally {
    [Console]::OutputEncoding = $prevEnc
  }

  $CliEntryJs = $CliCandidates | Where-Object { Test-Path $_ } | Select-Object -First 1
  if ($CliEntryJs) {
    $CliSrc = [System.IO.File]::ReadAllText($CliEntryJs, [System.Text.Encoding]::UTF8)
    if ($CliSrc -match 'var MAX_ZIP_ENTRIES = (\d+);' -and ([int]$Matches[1] -lt 20000)) {
      $oldLimit = $Matches[1]
      $CliSrc = [regex]::Replace($CliSrc, 'var MAX_ZIP_ENTRIES = \d+;', 'var MAX_ZIP_ENTRIES = 20000;')
      [System.IO.File]::WriteAllText($CliEntryJs, $CliSrc, (New-Object System.Text.UTF8Encoding($false)))
      Write-Host "==> Raised @astron-team/skillhub CLI MAX_ZIP_ENTRIES from $oldLimit to 20000 ($CliEntryJs)."
    }
  } else {
    Write-Warning "Could not locate @astron-team/skillhub dist\index.js to patch MAX_ZIP_ENTRIES."
  }
} catch {
  Write-Warning "Could not patch CLI MAX_ZIP_ENTRIES (large >500-file skills may require Web ZIP download): $_"
}

$SkillsDir = Join-Path $HOME ".agents\skills"
$SkillHubDir = Join-Path $HOME ".skillhub"
Write-Host "==> Ensuring universal skills directory $SkillsDir exists..."
New-Item -ItemType Directory -Force -Path $SkillsDir, $SkillHubDir | Out-Null

$CfgPath = Join-Path $SkillHubDir "config.json"
Write-Host "==> Writing registry URL into $CfgPath (preserving existing keys, UTF-8 without BOM)..."
$CfgData = @{}
if (Test-Path $CfgPath) {
  try {
    $RawCfg = [System.IO.File]::ReadAllText($CfgPath, [System.Text.Encoding]::UTF8).TrimStart([char]0xFEFF)
    $Parsed = $RawCfg | ConvertFrom-Json
    foreach ($prop in $Parsed.PSObject.Properties) {
      $CfgData[$prop.Name] = $prop.Value
    }
  } catch {
    $CfgData = @{}
  }
}
$CfgData["registry"] = $SkillHubUrl
[System.IO.File]::WriteAllText($CfgPath, ($CfgData | ConvertTo-Json -Depth 10) + "`n", (New-Object System.Text.UTF8Encoding($false)))

if (-not [string]::IsNullOrWhiteSpace($PypiIndexUrl)) {
  $PypiUrl = $PypiIndexUrl.TrimEnd('/')
  if (-not $PypiUrl.EndsWith("/simple")) {
    $PypiUrl = "$PypiUrl/simple/"
  } else {
    $PypiUrl = "$PypiUrl/"
  }
  $PypiHost = ([System.Uri]$PypiUrl).Host
  $PipDir = Join-Path $env:APPDATA "pip"
  $PipIni = Join-Path $PipDir "pip.ini"
  New-Item -ItemType Directory -Force -Path $PipDir | Out-Null

  $pipLines = New-Object System.Collections.Generic.List[string]
  $pipLines.Add("[global]")
  $pipLines.Add("index-url = $PypiUrl")
  if ($PypiUrl.StartsWith("http://")) {
    $pipLines.Add("trusted-host = $PypiHost")
  }
  if (-not [string]::IsNullOrWhiteSpace($CaCert)) {
    $pipLines.Add("cert = $((Resolve-Path $CaCert).Path)")
  }
  [System.IO.File]::WriteAllText($PipIni, ($pipLines -join "`r`n") + "`r`n", (New-Object System.Text.UTF8Encoding($false)))
  Write-Host "==> Configured pip offline index in $PipIni -> $PypiUrl"
}

Write-Host ""
Write-Host "=================================================================="
Write-Host "Setup complete! Verified CLI version:"
try { & skillhub.cmd --version } catch { Write-Host "(Restart terminal if 'skillhub' is not yet on PATH)" }
Write-Host ""
Write-Host "Quick start (default universal directory: $SkillsDir):"
Write-Host "  1. Sign in via Authentik SSO (Device Flow):"
Write-Host "       skillhub.cmd login"
Write-Host "  2. Search skills:"
Write-Host '       skillhub.cmd search ""'
Write-Host "  3. Install a skill globally ($SkillsDir):"
Write-Host '       skillhub.cmd install <namespace>/<slug> --dir "$HOME\.agents\skills"'
Write-Host "  4. Install a skill into the current repo only (.\.agents\skills):"
Write-Host '       skillhub.cmd install <namespace>/<slug> --dir ".\.agents\skills"'
Write-Host "  5. Check and apply updates:"
Write-Host '       skillhub.cmd outdated --dir "$HOME\.agents\skills"'
Write-Host '       skillhub.cmd upgrade <namespace>/<slug> --dir "$HOME\.agents\skills"'
Write-Host "=================================================================="
