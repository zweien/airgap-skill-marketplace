<#
.SYNOPSIS
  Idempotent SkillHub Suite Bundle importer (Windows 10 PowerShell 5.1+).
  Automatically handles preview -> confirm -> poll -> retry on REPREVIEW_REQUIRED
  and HTTP 429 backoff until SUITE_DRAFT_CREATED (or WAITING_FOR_MEMBERS).

.EXAMPLE
  # Authenticate with an API Token (recommended with Authentik SSO)
  powershell -ExecutionPolicy Bypass -File .\deploy\scripts\import-suite-bundle.ps1 `
    -Url "https://skillhub.internal.example.com" `
    -Bundle ".\dist\matt-pocock-skills-suite-bundle-1.0.0.zip" `
    -Token "sk_your_token"

.EXAMPLE
  # Authenticate with local bootstrap admin (local test / initial PoC)
  powershell -ExecutionPolicy Bypass -File .\deploy\scripts\import-suite-bundle.ps1 `
    -Url "http://127.0.0.1:18080" `
    -Bundle ".\dist\matt-pocock-skills-suite-bundle-1.0.0.zip" `
    -Username "admin" -Password "ChangeMe!2026"
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory = $true)]
  [string]$Bundle,

  [string]$Url = "",
  [string]$Token = "",
  [string]$Username = "",
  [string]$Password = "",
  [string]$CaCert = "",
  [int]$MaxRounds = 25,
  [int]$PollSeconds = 2
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

if ([string]::IsNullOrWhiteSpace($Url)) {
  $Url = if (-not [string]::IsNullOrWhiteSpace($env:SKILLHUB_REGISTRY)) { $env:SKILLHUB_REGISTRY } else { "http://127.0.0.1:18080" }
}
if ([string]::IsNullOrWhiteSpace($Token) -and -not [string]::IsNullOrWhiteSpace($env:SKILLHUB_TOKEN)) {
  $Token = $env:SKILLHUB_TOKEN
}
if ([string]::IsNullOrWhiteSpace($Username) -and -not [string]::IsNullOrWhiteSpace($env:SKILLHUB_ADMIN_USERNAME)) {
  $Username = $env:SKILLHUB_ADMIN_USERNAME
}
if ([string]::IsNullOrWhiteSpace($Password) -and -not [string]::IsNullOrWhiteSpace($env:SKILLHUB_ADMIN_PASSWORD)) {
  $Password = $env:SKILLHUB_ADMIN_PASSWORD
}

if (-not (Test-Path $Bundle)) {
  throw "Bundle ZIP not found: $Bundle"
}
if ([string]::IsNullOrWhiteSpace($Token) -and ([string]::IsNullOrWhiteSpace($Username) -or [string]::IsNullOrWhiteSpace($Password))) {
  throw "Provide either -Token (or SKILLHUB_TOKEN) OR both -Username and -Password (or SKILLHUB_ADMIN_USERNAME / SKILLHUB_ADMIN_PASSWORD)."
}

$BaseUrl = $Url.TrimEnd('/')
$ResolvedZip = (Resolve-Path $Bundle).Path
$TmpDir = Join-Path ([System.IO.Path]::GetTempPath()) "skillhub-bundle-import-$PID"
New-Item -ItemType Directory -Force -Path $TmpDir | Out-Null

$CookieJar = Join-Path $TmpDir "cookies.txt"
$LoginFile = Join-Path $TmpDir "login.json"
$ConfirmFile = Join-Path $TmpDir "confirm.json"
$RespBodyFile = Join-Path $TmpDir "resp.json"
$TlsArgs = if (-not [string]::IsNullOrWhiteSpace($CaCert)) { @("--cacert", (Resolve-Path $CaCert).Path) } else { @() }
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)

function Invoke-CurlWith429Retry {
  param([string[]]$CurlArgs, [string]$ActionName)
  for ($try = 1; $try -le 4; $try++) {
    if (Test-Path $RespBodyFile) { Remove-Item -Force $RespBodyFile }
    $httpCode = (& curl.exe -sS -o $RespBodyFile -w "%{http_code}" @CurlArgs).Trim()
    if ($httpCode -eq "429" -and $try -lt 4) {
      Write-Host "    Rate-limited (HTTP 429) during $ActionName; backing off 10s..."
      Start-Sleep -Seconds 10
      continue
    }
    $body = if (Test-Path $RespBodyFile) { [System.IO.File]::ReadAllText($RespBodyFile, [System.Text.Encoding]::UTF8) } else { "" }
    if ($httpCode -ne "200") {
      throw "$ActionName returned HTTP $httpCode : $body"
    }
    return $body
  }
}

try {
  $AuthArgs = @()
  if (-not [string]::IsNullOrWhiteSpace($Token)) {
    $AuthArgs = @("-H", "Authorization: Bearer $Token")
  } else {
    Write-Host "==> Signing in to $BaseUrl as $Username ..."
    & curl.exe -fsS @TlsArgs -c $CookieJar -b $CookieJar "$BaseUrl/api/v1/auth/providers" 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) {
      & curl.exe -fsS @TlsArgs -c $CookieJar -b $CookieJar "$BaseUrl/api/v1/auth/methods" | Out-Null
    }
    $xsrf = (Get-Content -Encoding UTF8 $CookieJar | Where-Object { $_ -match 'XSRF-TOKEN' } | ForEach-Object { ($_ -split "`t")[-1] } | Select-Object -Last 1)
    $loginJson = (@{ username = $Username; password = $Password } | ConvertTo-Json -Compress)
    [System.IO.File]::WriteAllText($LoginFile, $loginJson, $Utf8NoBom)
    $loginResp = & curl.exe -fsS @TlsArgs -c $CookieJar -b $CookieJar -X POST "$BaseUrl/api/v1/auth/local/login" `
      -H "Content-Type: application/json" -H "X-XSRF-TOKEN: $xsrf" --data-binary "@$LoginFile"
    Remove-Item -Force -ErrorAction SilentlyContinue $LoginFile
    $loginObj = $loginResp | ConvertFrom-Json
    if ($loginObj.code -ne 0) { throw "Login failed: $loginResp" }
    $xsrf = (Get-Content -Encoding UTF8 $CookieJar | Where-Object { $_ -match 'XSRF-TOKEN' } | ForEach-Object { ($_ -split "`t")[-1] } | Select-Object -Last 1)
    $AuthArgs = @("-c", $CookieJar, "-b", $CookieJar, "-H", "X-XSRF-TOKEN: $xsrf")
  }

  for ($round = 1; $round -le $MaxRounds; $round++) {
    Write-Host "==> [Round $round/$MaxRounds] Previewing $ResolvedZip ..."
    $previewArgs = @() + $TlsArgs + $AuthArgs + @("-X", "POST", "$BaseUrl/api/v1/suite-bundles/preview", "-F", "file=@$ResolvedZip;type=application/zip")
    $previewResp = Invoke-CurlWith429Retry -CurlArgs $previewArgs -ActionName "preview"
    $previewObj = $previewResp | ConvertFrom-Json
    if ($previewObj.code -ne 0 -or [string]::IsNullOrWhiteSpace($previewObj.data.previewToken)) {
      throw "Suite Bundle preview failed: $previewResp"
    }

    $pt = $previewObj.data.previewToken
    $wd = if ($null -ne $previewObj.data.warningDigest) { "$($previewObj.data.warningDigest)" } else { "" }
    $members = @($previewObj.data.members)
    $reuseCnt = @($members | Where-Object { $_.publishAction -in @("REUSE_VERSION", "REFERENCE") }).Count
    $createCnt = $members.Count - $reuseCnt
    Write-Host "    Preview OK: reuse/ref=$reuseCnt, create/update=$createCnt"

    $idemKey = [guid]::NewGuid().ToString()
    $confirmJson = (@{ warningDigest = $wd } | ConvertTo-Json -Compress)
    [System.IO.File]::WriteAllText($ConfirmFile, $confirmJson, $Utf8NoBom)

    $confirmArgs = @() + $TlsArgs + $AuthArgs + @(
      "-X", "POST", "$BaseUrl/api/v1/suite-bundles/previews/$pt/confirm",
      "-H", "Content-Type: application/json",
      "-H", "Idempotency-Key: $idemKey",
      "--data-binary", "@$ConfirmFile"
    )
    $confirmResp = Invoke-CurlWith429Retry -CurlArgs $confirmArgs -ActionName "confirm"
    $confirmObj = $confirmResp | ConvertFrom-Json
    if ($confirmObj.code -ne 0) { throw "Suite Bundle confirm failed: $confirmResp" }

    $opId = $confirmObj.data.operationId
    $status = "RUNNING"
    $opResp = ""
    for ($p = 0; $p -lt 60; $p++) {
      Start-Sleep -Seconds $PollSeconds
      $opResp = & curl.exe -fsS @TlsArgs @AuthArgs "$BaseUrl/api/v1/suite-bundles/operations/$opId"
      $opObj = $opResp | ConvertFrom-Json
      $status = $opObj.data.status
      if ($status -ne "RUNNING") { break }
    }
    Write-Host "    Operation $opId -> status=$status"

    if ($status -eq "SUITE_DRAFT_CREATED") {
      Write-Host "`nDONE! Suite draft created cleanly. Open $BaseUrl/dashboard/suites to review and publish."
      return
    }
    if ($status -eq "WAITING_FOR_MEMBERS") {
      Write-Host "`nSubmitted! Some member Skills are awaiting scan/review: $BaseUrl/dashboard/suites/publishing/$opId"
      return
    }
    if ($status -eq "REPREVIEW_REQUIRED") {
      Write-Host "    Member state shifted mid-batch; pausing 6s before idempotent re-preview..."
      Start-Sleep -Seconds 6
      continue
    }
    throw "Unexpected operation status '$status': $opResp"
  }

  throw "Reached MaxRounds ($MaxRounds) without completing Suite draft."
} finally {
  Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $TmpDir
}
