# Run with a portal JSON export or use the native picker on an internet-connected Windows host.
[CmdletBinding()]
param([string]$RequestFile, [string]$OutputDirectory)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (!$RequestFile) {
  Add-Type -AssemblyName System.Windows.Forms
  $picker = New-Object System.Windows.Forms.OpenFileDialog
  $picker.Filter = 'IDRL requests (*.json)|*.json'
  if ($picker.ShowDialog() -ne 'OK') { return }
  $RequestFile = $picker.FileName
}
$RequestFile = (Resolve-Path -LiteralPath $RequestFile).Path
$body = Get-Content -LiteralPath $RequestFile -Raw -Encoding UTF8 | ConvertFrom-Json
if ($body.format -cne 'idrl-deps-v1' -or $body.batch -cnotmatch '^[0-9]{8}-[0-9]{6}-[a-f0-9]{8}\z' -or
    $body.items.Count -lt 1 -or $body.items.Count -gt 100) {
  throw 'Invalid IDRL request manifest.'
}
$npmSpecs = @()
$pySpecs = @()
foreach ($item in $body.items) {
  $name = $item.name
  $ver = $item.version
  if ($name -isnot [string] -or $ver -isnot [string] -or $name.Length -gt 214 -or $ver.Length -gt 60) {
    throw 'Invalid name or version.'
  }
  if ($item.kind -ceq 'npm' -and $name -cmatch '^(?:@[a-z0-9][a-z0-9._-]*/)?[a-z0-9][a-z0-9._-]*\z' -and
      (!$ver -or $ver -cmatch '^[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?\z')) {
    if (!$ver) { $ver = 'latest' }
    $npmSpecs += "$name@$ver"
  } elseif ($item.kind -ceq 'python' -and $name -cmatch '^[a-z0-9][a-z0-9-]*\z' -and
            (!$ver -or $ver -cmatch '^[0-9][0-9A-Za-z.+-]*\z')) {
    if ($ver) { $pySpecs += "$name==$ver" } else { $pySpecs += $name }
  } else {
    throw 'Unsupported request. Only package names and exact versions are accepted.'
  }
}
if (!$OutputDirectory) { $OutputDirectory = Join-Path (Split-Path -Parent $RequestFile) 'dist' }
$null = New-Item -ItemType Directory -Force -Path $OutputDirectory
$outFile = Join-Path (Resolve-Path -LiteralPath $OutputDirectory).Path "idrl-deps-$($body.batch).tar.gz"
$work = Join-Path ([IO.Path]::GetTempPath()) ("idrl-deps-" + [guid]::NewGuid().ToString('N'))
$stage = Join-Path $work 'payload'
$null = New-Item -ItemType Directory -Path $stage -Force
try {
  Copy-Item -LiteralPath $RequestFile -Destination (Join-Path $stage 'requests.json')
  $entries = @('requests.json')
  if ($npmSpecs.Count) {
    $list = Join-Path $work 'npm.txt'
    Set-Content -LiteralPath $list -Encoding Ascii -Value $npmSpecs
    & (Join-Path $PSScriptRoot 'sync-npm-delta.ps1') -RequestWorkspace $stage -PackagesFile $list
    $entries += 'npm'
  }
  if ($pySpecs.Count) {
    $list = Join-Path $work 'python.txt'
    Set-Content -LiteralPath $list -Encoding Ascii -Value $pySpecs
    & (Join-Path $PSScriptRoot 'sync-pypi-delta.ps1') -RequestWorkspace $stage -PackagesFile $list
    $entries += 'python'
  }
  $packed = Join-Path $work 'bundle.tar.gz'
  & tar -czf $packed --exclude='npm/.verdaccio*' --exclude='npm/htpasswd' -C $stage @entries
  if ($LASTEXITCODE -ne 0) { throw 'Failed to package dependency files.' }
  $sum = (Get-FileHash -LiteralPath $packed -Algorithm SHA256).Hash.ToLowerInvariant()
  Copy-Item -LiteralPath $packed -Destination $outFile
  [IO.File]::WriteAllText("$outFile.sha256", "$sum  $(Split-Path -Leaf $outFile)" + [Environment]::NewLine, [Text.Encoding]::ASCII)
  Write-Host "Ready. Transfer both files to the intranet:"
  Write-Host $outFile
  Write-Host "$outFile.sha256"
} finally {
  if ((Split-Path -Parent $work).TrimEnd('\') -eq ([IO.Path]::GetTempPath()).TrimEnd('\') -and
      (Split-Path -Leaf $work) -match '^idrl-deps-[a-f0-9]{32}$') {
    Remove-Item -LiteralPath $work -Recurse -Force
  }
}
