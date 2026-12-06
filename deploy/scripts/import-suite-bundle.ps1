<#
.SYNOPSIS
  Idempotent SkillHub Suite Bundle importer (Windows 10 PowerShell 5.1+).
  Automatically handles preview -> confirm -> poll -> retry on REPREVIEW_REQUIRED
  until SUITE_DRAFT_CREATED (or WAITING_FOR_MEMBERS).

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

  [string]$Url = "http://127.0.0.1:18080",
  [string]$Token = "",
  [string]$Username = "",
  [string]$Password = "",
  [string]$CaCert = "",
  [int]$MaxRounds = 10,
  [int]$PollSeconds = 2
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

if (-not (Test-Path $Bundle)) {
  throw "Bundle ZIP not found: $Bundle"
}
if ([string]::IsNullOrWhiteSpace($Token) -and ([string]::IsNullOrWhiteSpace($Username) -or [string]::IsNullOrWhiteSpace($Password))) {
  throw "Provide either -Token OR both -Username and -Password."
}

$BaseUrl = $Url.TrimEnd('/')
$ResolvedZip = (Resolve-Path $Bundle).Path
$TmpDir = Join-Path ([System.IO.Path]::GetTempPath()) "skillhub-bundle-import-$PID"
New-Item -ItemType Directory -Force -Path $TmpDir | Out-Null

$CookieJar = Join-Path $TmpDir "cookies.txt"
$LoginFile = Join-Path $TmpDir "login.json"
$ConfirmFile = Join-Path $TmpDir "confirm.json"
$TlsArgs = if (-not [string]::IsNullOrWhiteSpace($CaCert)) { @("--cacert", (Resolve-Path $CaCert).Path) } else { @() }

try {
  $AuthArgs = @()
  if (-not [string]::IsNullOrWhiteSpace($Token)) {
    $AuthArgs = @("-H", "Authorization: Bearer $Token")
  } else {
    Write-Host "==> Signing in to $BaseUrl as $Username ..."
    & curl.exe -fsS @TlsArgs -c $CookieJar -b $CookieJar "$BaseUrl/api/v1/auth/methods" | Out-Null
    $xsrf = (Get-Content $CookieJar | Where-Object { $_ -match 'XSRF-TOKEN' } | ForEach-Object { ($_ -split "`t")[-1] } | Select-Object -Last 1)
    $loginJson = (@{ username = $Username; password = $Password } | ConvertTo-Json -Compress)
    [System.IO.File]::WriteAllText($LoginFile, $loginJson, (New-Object System.Text.UTF8Encoding($false)))
    $loginResp = & curl.exe -fsS @TlsArgs -c $CookieJar -b $CookieJar -X POST "$BaseUrl/api/v1/auth/local/login" `
      -H "Content-Type: application/json" -H "X-XSRF-TOKEN: $xsrf" --data-binary "@$LoginFile"
    $loginObj = $loginResp | ConvertFrom-Json
    if ($loginObj.code -ne 0) { throw "Login failed: $loginResp" }
    $xsrf = (Get-Content $CookieJar | Where-Object { $_ -match 'XSRF-TOKEN' } | ForEach-Object { ($_ -split "`t")[-1] } | Select-Object -Last 1)
    $AuthArgs = @("-c", $CookieJar, "-b", $CookieJar, "-H", "X-XSRF-TOKEN: $xsrf")
  }

  for ($round = 1; $round -le $MaxRounds; $round++) {
    Write-Host "==> [Round $round/$MaxRounds] Previewing $ResolvedZip ..."
    $previewResp = & curl.exe -fsS @TlsArgs @AuthArgs -X POST "$BaseUrl/api/v1/suite-bundles/preview" `
      -F "file=@$ResolvedZip;type=application/zip"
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
    [System.IO.File]::WriteAllText($ConfirmFile, $confirmJson, (New-Object System.Text.UTF8Encoding($false)))

    $confirmResp = & curl.exe -fsS @TlsArgs @AuthArgs -X POST "$BaseUrl/api/v1/suite-bundles/previews/$pt/confirm" `
      -H "Content-Type: application/json" -H "Idempotency-Key: $idemKey" --data-binary "@$ConfirmFile"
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
      Write-Host "    Member state shifted mid-batch; pausing 4s before idempotent re-preview..."
      Start-Sleep -Seconds 4
      continue
    }
    throw "Unexpected operation status '$status': $opResp"
  }

  throw "Reached MaxRounds ($MaxRounds) without completing Suite draft."
} finally {
  Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $TmpDir
}
