<#
.SYNOPSIS
  Manage an isolated local test environment for SkillHub + air-gapped Verdaccio
  on this machine without touching deploy/.env or deploy/verdaccio/storage/.

.EXAMPLE
  # Start local test environment (auto-loads dist/skillhub-offline-bundle-v0.2.29/verdaccio-storage-full.tar.gz)
  powershell -ExecutionPolicy Bypass -File .\deploy\scripts\local-test.ps1 -Action up

  # Run automated end-to-end health & offline npm mirror smoke checks
  powershell -ExecutionPolicy Bypass -File .\deploy\scripts\local-test.ps1 -Action smoke

  # Stop containers (keep volumes) or wipe test environment completely
  powershell -ExecutionPolicy Bypass -File .\deploy\scripts\local-test.ps1 -Action down
  powershell -ExecutionPolicy Bypass -File .\deploy\scripts\local-test.ps1 -Action clean
#>
[CmdletBinding()]
param(
  [ValidateSet("up", "smoke", "status", "logs", "down", "clean")]
  [string]$Action = "up",

  [string]$SkillHubVersion = "v0.2.29",
  [int]$WebPort = 18088,
  [int]$ApiPort = 18080,
  [int]$VerdaccioPort = 14873,
  [int]$PypiPort = 18081,
  [string]$VerdaccioArchive = "",
  [string]$PypiArchive = "",
  [string]$LlmBaseUrl = "",
  [string]$LlmApiKey = "",
  [string]$LlmModel = "",
  [switch]$EnableGitHubSync,
  [string]$Service = ""
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$RootDir = (Resolve-Path (Join-Path $PSScriptRoot "..\..")).Path
$ComposeFile = Join-Path $RootDir "deploy\docker-compose.yml"
$TestDir = Join-Path $RootDir ".local-test"
$TestEnv = Join-Path $TestDir ".env"
$TestOverride = Join-Path $TestDir "compose.override.yml"
$TestVerdaccioStorage = Join-Path $TestDir "verdaccio-storage"
$TestPypiPackages = Join-Path $TestDir "pypi-packages"
$ProjectName = "skill-marketplace-local-test"

function Ensure-TestFiles {
  New-Item -ItemType Directory -Force -Path $TestDir, $TestVerdaccioStorage, $TestPypiPackages | Out-Null

  if ([string]::IsNullOrWhiteSpace($VerdaccioArchive)) {
    $Candidate = Join-Path $RootDir "dist\skillhub-offline-bundle-${SkillHubVersion}\verdaccio-storage-full.tar.gz"
    if (Test-Path $Candidate) {
      $VerdaccioArchive = $Candidate
    }
  }

  if (-not [string]::IsNullOrWhiteSpace($VerdaccioArchive) -and (Test-Path $VerdaccioArchive)) {
    $existingItems = @(Get-ChildItem -Path $TestVerdaccioStorage -Force -ErrorAction SilentlyContinue)
    if ($existingItems.Count -eq 0) {
      Write-Host "==> Extracting Verdaccio offline archive into $TestVerdaccioStorage ..."
      & tar -xzf $VerdaccioArchive -C $TestVerdaccioStorage
      if ($LASTEXITCODE -ne 0) {
        throw "Failed to extract $VerdaccioArchive"
      }
    }
  } else {
    Write-Warning "No Verdaccio offline archive found yet. Run online\export-bundle.ps1 first if you want @astron-team/skillhub pre-loaded in local Verdaccio."
  }

  if ([string]::IsNullOrWhiteSpace($PypiArchive)) {
    $PypiCandidate = Join-Path $RootDir "dist\skillhub-offline-bundle-${SkillHubVersion}\pypi-packages-full.tar.gz"
    if (-not (Test-Path $PypiCandidate)) {
      $LatestPypi = Get-ChildItem -Path (Join-Path $RootDir "dist") -Filter "pypi-packages-*.tar.gz" -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
      if ($LatestPypi) { $PypiCandidate = $LatestPypi.FullName }
    }
    if (Test-Path $PypiCandidate) {
      $PypiArchive = $PypiCandidate
    }
  }

  if (-not [string]::IsNullOrWhiteSpace($PypiArchive) -and (Test-Path $PypiArchive)) {
    $existingWheels = @(Get-ChildItem -Path $TestPypiPackages -Force -ErrorAction SilentlyContinue)
    if ($existingWheels.Count -eq 0) {
      Write-Host "==> Extracting PyPI offline archive into $TestPypiPackages ..."
      & tar -xzf $PypiArchive -C $TestPypiPackages
      if ($LASTEXITCODE -ne 0) {
        throw "Failed to extract $PypiArchive"
      }
    }
  }

  if (-not (Test-Path $TestEnv)) {
    $bytes = New-Object byte[] 32
    [System.Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
    $cookieSecret = ([System.BitConverter]::ToString($bytes) -replace '-', '').ToLowerInvariant()

    $envContent = @(
      "SKILLHUB_VERSION=$SkillHubVersion"
      "SKILLHUB_SERVER_IMAGE=ghcr.io/iflytek/skillhub-server"
      "SKILLHUB_WEB_IMAGE=ghcr.io/iflytek/skillhub-web"
      "SKILLHUB_SCANNER_IMAGE=ghcr.io/iflytek/skillhub-scanner"
      "POSTGRES_IMAGE=postgres:16-alpine"
      "REDIS_IMAGE=redis:7-alpine"
      "VERDACCIO_IMAGE=verdaccio/verdaccio:6"
      "PYPISERVER_IMAGE=pypiserver/pypiserver:v2.3.2"
      "SKILLHUB_PUBLIC_BASE_URL=http://localhost:$WebPort"
      "SKILLHUB_TRUST_FORWARDED_PROTO=false"
      "SESSION_COOKIE_SECURE=false"
      "WEB_BIND_ADDRESS=127.0.0.1"
      "WEB_PORT=$WebPort"
      "API_BIND_ADDRESS=127.0.0.1"
      "API_PORT=$ApiPort"
      "VERDACCIO_BIND_ADDRESS=127.0.0.1"
      "VERDACCIO_PORT=$VerdaccioPort"
      "PYPI_BIND_ADDRESS=127.0.0.1"
      "PYPI_PORT=$PypiPort"
      "POSTGRES_BIND_ADDRESS=127.0.0.1"
      "POSTGRES_PORT=15432"
      "POSTGRES_DB=skillhub"
      "POSTGRES_USER=skillhub"
      "POSTGRES_PASSWORD=skillhub_local_test_pw"
      "REDIS_BIND_ADDRESS=127.0.0.1"
      "REDIS_PORT=16379"
      "SKILLHUB_STORAGE_PROVIDER=local"
      "SKILLHUB_DOWNLOAD_ANON_COOKIE_SECRET=$cookieSecret"
      "BOOTSTRAP_ADMIN_ENABLED=true"
      "BOOTSTRAP_ADMIN_USER_ID=docker-admin"
      "BOOTSTRAP_ADMIN_USERNAME=admin"
      "BOOTSTRAP_ADMIN_PASSWORD=ChangeMe!2026"
      "BOOTSTRAP_ADMIN_DISPLAY_NAME=Local Test Admin"
      "BOOTSTRAP_ADMIN_EMAIL=admin@skillhub.local"
      "SKILLHUB_BUILTIN_SKILLS_ENABLED=false"
      "SKILLHUB_SUITE_BUNDLE_CONFIRMATION_ENABLED=true"
      "SKILLHUB_SUITE_REVIEW_WRITES_ENABLED=true"
      "SKILLHUB_SECURITY_SCANNER_ENABLED=true"
      "SKILL_SCANNER_LLM_BASE_URL=$LlmBaseUrl"
      "SKILL_SCANNER_LLM_API_KEY=$LlmApiKey"
      "SKILL_SCANNER_LLM_MODEL=$LlmModel"
    ) -join "`n"
    [System.IO.File]::WriteAllText($TestEnv, $envContent + "`n", (New-Object System.Text.UTF8Encoding($false)))
  }

  $VerdaccioStorageDockerPath = $TestVerdaccioStorage.Replace('\', '/')
  $VerdaccioConfigDockerPath = (Join-Path $RootDir "deploy\verdaccio\config.yaml").Replace('\', '/')
  $PypiPackagesDockerPath = $TestPypiPackages.Replace('\', '/')
  $PortalConfig = Join-Path $TestDir "portal-config.js"
  $TestPorts = @{}
  foreach ($line in Get-Content -LiteralPath $TestEnv) {
    if ($line -match '^(WEB_PORT|VERDACCIO_PORT|PYPI_PORT)=(\d+)$') {
      $TestPorts[$Matches[1]] = [int]$Matches[2]
    }
  }
  $PortalSettings = @{
    skillhubPort = $TestPorts['WEB_PORT']
    npmPort = $TestPorts['VERDACCIO_PORT']
    pypiPort = $TestPorts['PYPI_PORT']
  } | ConvertTo-Json -Compress
  $ConfigSource = Get-Content -LiteralPath (Join-Path $RootDir 'deploy\mirror-portal\config.js') -Raw -Encoding UTF8
  [System.IO.File]::WriteAllText($PortalConfig, "$ConfigSource`nObject.assign(window.PORTAL_CONFIG, $PortalSettings);`n", (New-Object System.Text.UTF8Encoding($false)))
  $PortalConfigDockerPath = $PortalConfig.Replace('\', '/')
  $UpdateState = (Join-Path $TestDir "portal-state").Replace('\', '/')
  $overrideContent = @"
services:
  mirror-portal:
    volumes:
      - "${PortalConfigDockerPath}:/usr/share/nginx/mirror-portal/config.js:ro"
  verdaccio:
    volumes: !override
      - "${VerdaccioConfigDockerPath}:/verdaccio/conf/config.yaml:ro"
      - "${VerdaccioStorageDockerPath}:/verdaccio/storage"
  pypiserver:
    volumes: !override
      - "${PypiPackagesDockerPath}:/data/packages:ro"
  mirror-catalog:
    volumes:
      - "${VerdaccioStorageDockerPath}:/mirror/npm:ro"
      - "${PypiPackagesDockerPath}:/mirror/pypi:ro"
  mirror-updates:
    volumes:
      - "${VerdaccioStorageDockerPath}:/mirror/npm"
      - "${PypiPackagesDockerPath}:/mirror/pypi"
      - "${UpdateState}:/state"
"@
  [System.IO.File]::WriteAllText($TestOverride, $overrideContent, (New-Object System.Text.UTF8Encoding($false)))
}

function Invoke-TestCompose {
  param([string[]]$ComposeArgs)
  $profileArgs = if ($EnableGitHubSync) { @("--profile", "github-sync") } else { @() }
  & docker compose -p $ProjectName -f $ComposeFile -f $TestOverride --env-file $TestEnv @profileArgs @ComposeArgs
  if ($LASTEXITCODE -ne 0) {
    throw "docker compose failed: $($ComposeArgs -join ' ')"
  }
}

switch ($Action) {
  "up" {
    Ensure-TestFiles
    Write-Host "==> Starting isolated local test stack ($ProjectName)..."
    Invoke-TestCompose @("up", "-d", "--wait")
    Write-Host ""
    Write-Host "Local test environment is UP:"
    Write-Host "  Resource catalog : http://127.0.0.1:18089"
    Write-Host "  SkillHub Web UI  : http://localhost:$WebPort"
    Write-Host "  SkillHub API     : http://127.0.0.1:$ApiPort"
    Write-Host "  Offline Verdaccio: http://127.0.0.1:$VerdaccioPort"
    Write-Host "  Offline PyPI     : http://127.0.0.1:$PypiPort/simple/"
    Write-Host "  Bootstrap Admin  : admin / ChangeMe!2026"
    Write-Host ""
    Write-Host "Next: run smoke checks with:"
    Write-Host "  powershell -ExecutionPolicy Bypass -File .\deploy\scripts\local-test.ps1 -Action smoke"
  }

  "smoke" {
    if (-not (Test-Path $TestEnv)) {
      throw "Local test environment not initialized. Run '-Action up' first."
    }
    Write-Host "==> [1/5] Checking Docker Compose service statuses..."
    Invoke-TestCompose @("ps")

    Write-Host "==> [2/5] Checking SkillHub Web UI & Server health endpoints..."
    $webHealth = Invoke-WebRequest -Uri "http://127.0.0.1:$WebPort/nginx-health" -UseBasicParsing -TimeoutSec 5
    Write-Host "    Web /nginx-health    : HTTP $($webHealth.StatusCode)"
    $apiHealth = Invoke-WebRequest -Uri "http://127.0.0.1:$ApiPort/actuator/health" -UseBasicParsing -TimeoutSec 5
    $apiBody = if ($apiHealth.Content -is [byte[]]) { [System.Text.Encoding]::UTF8.GetString($apiHealth.Content) } else { "$($apiHealth.Content)" }
    Write-Host "    API /actuator/health : HTTP $($apiHealth.StatusCode) $apiBody"

    Write-Host "==> [3/5] Checking air-gapped Verdaccio ping & @astron-team/skillhub metadata..."
    $ping = Invoke-WebRequest -Uri "http://127.0.0.1:$VerdaccioPort/-/ping" -UseBasicParsing -TimeoutSec 5
    Write-Host "    Verdaccio /-/ping    : HTTP $($ping.StatusCode) $($ping.Content)"

    Write-Host "==> [4/5] Verifying offline npm query against local Verdaccio..."
    $pkgVersion = & npm.cmd view "@astron-team/skillhub" version --registry "http://127.0.0.1:$VerdaccioPort"
    if ($LASTEXITCODE -ne 0) {
      throw "Offline npm view @astron-team/skillhub failed against http://127.0.0.1:$VerdaccioPort"
    }
    Write-Host "    Offline CLI version  : @astron-team/skillhub@$($pkgVersion.Trim())"

    Write-Host "==> [5/5] Checking air-gapped pypiserver health & /simple/ index..."
    $pypiHealth = Invoke-WebRequest -Uri "http://127.0.0.1:$PypiPort/health" -UseBasicParsing -TimeoutSec 5
    Write-Host "    PyPI /health         : HTTP $($pypiHealth.StatusCode)"
    $pypiSimple = Invoke-WebRequest -Uri "http://127.0.0.1:$PypiPort/simple/" -UseBasicParsing -TimeoutSec 5
    Write-Host "    PyPI /simple/        : HTTP $($pypiSimple.StatusCode)"
    Write-Host ""
    Write-Host "ALL SMOKE CHECKS PASSED!"
  }

  "status" {
    Ensure-TestFiles
    Invoke-TestCompose @("ps")
  }

  "logs" {
    Ensure-TestFiles
    if ([string]::IsNullOrWhiteSpace($Service)) {
      Invoke-TestCompose @("logs", "--tail", "80")
    } else {
      Invoke-TestCompose @("logs", "--tail", "120", $Service)
    }
  }

  "down" {
    if (Test-Path $TestEnv) {
      Invoke-TestCompose @("down")
    } else {
      Write-Host "Local test environment is not initialized."
    }
  }

  "clean" {
    if (Test-Path $TestEnv) {
      Invoke-TestCompose @("down", "-v", "--remove-orphans")
    }
    if (Test-Path $TestDir) {
      Remove-Item -Recurse -Force $TestDir
    }
    Write-Host "Local test environment and .local-test/ cleaned."
  }
}
