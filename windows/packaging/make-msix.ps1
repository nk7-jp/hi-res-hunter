# Microsoft Store 用の MSIX を作る。署名はしない（ストアが署名する）。
# 使い方: make-msix.ps1 -Publish <ストア版を publish したフォルダ> -Version 0.2.5 -Out HiResHunter.msix
param(
  [Parameter(Mandatory)] [string] $Publish,
  [Parameter(Mandatory)] [string] $Version,
  [Parameter(Mandatory)] [string] $Out,
  # Partner Center の「製品 ID」に出る値。未設定なら仮の値（ストアには出せない、作れるかの確認用）
  [string] $IdentityName = $(if ($env:MSIX_IDENTITY_NAME) { $env:MSIX_IDENTITY_NAME } else { "NK7.HiResHunter" }),
  [string] $Publisher = $(if ($env:MSIX_PUBLISHER) { $env:MSIX_PUBLISHER } else { "CN=NK7" }),
  [string] $PublisherDisplayName = $(if ($env:MSIX_PUBLISHER_DISPLAY_NAME) { $env:MSIX_PUBLISHER_DISPLAY_NAME } else { "NK7" })
)
$ErrorActionPreference = "Stop"
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$stage = Join-Path ([IO.Path]::GetTempPath()) ("msix-" + [Guid]::NewGuid())
New-Item -ItemType Directory $stage | Out-Null
Copy-Item -Recurse "$Publish\*" $stage
Copy-Item -Recurse "$here\msix\Assets" $stage
# ストアの版は 4 つの数字で、最後は 0
$v = ($Version.Split('.') + @('0', '0', '0'))[0..2] -join '.'
(Get-Content -Raw -Encoding UTF8 "$here\msix\AppxManifest.xml").
  Replace('{{IDENTITY_NAME}}', $IdentityName).Replace('{{PUBLISHER}}', $Publisher).
  Replace('{{PUBLISHER_DISPLAY_NAME}}', $PublisherDisplayName).Replace('{{VERSION}}', "$v.0") |
  Set-Content -Encoding UTF8 "$stage\AppxManifest.xml"
$makeappx = Get-ChildItem "${env:ProgramFiles(x86)}\Windows Kits\10\bin\*\x64\makeappx.exe" | Sort-Object FullName -Descending | Select-Object -First 1
if (-not $makeappx) { throw "makeappx.exe が見つからない" }
& $makeappx.FullName pack /o /d $stage /p $Out
if ($LASTEXITCODE -ne 0) { throw "makeappx が失敗した ($LASTEXITCODE)" }
Write-Host "作成: $Out ($IdentityName / $Publisher / $v.0)"
