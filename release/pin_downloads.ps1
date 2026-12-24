# Maintainers: pin a download in release\toolchain.json (URL, size, SHA-256). It downloads the file once, so run it
# only with the go-ahead to download (it states the URL first).
#   powershell -File release\pin_downloads.ps1 -Id pip -Url <url>      (or -Id <id> for an entry that has its url)
#   powershell -File release\pin_downloads.ps1 -Id pip -Url <url> -Expect <sha256 published by the vendor>
param([Parameter(Mandatory)] [string]$Id, [string]$Url = "", [string]$Expect = "", [string]$Dir = "")
$ErrorActionPreference = "Stop"
$Here = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $Here "..\tools\paths.ps1")
$path = Join-Path $Here "toolchain.json"
$tc = Get-Content $path -Raw | ConvertFrom-Json
$item = $tc.downloads | Where-Object { $_.id -eq $Id }
if (-not $item) { throw "no download '$Id' in toolchain.json" }
if ($Url) { $item.url = $Url }
if (-not $item.url) { throw "pass -Url" }
if ($Dir -eq "") { $Dir = Join-Path $QC.Tmp "pin" }
New-Item -ItemType Directory -Force $Dir | Out-Null
$file = Join-Path $Dir ([IO.Path]::GetFileName(([Uri]$item.url).AbsolutePath))
Write-Host "downloading $($item.url) -> $file"
Invoke-WebRequest $item.url -OutFile $file -UseBasicParsing
$h = (Get-FileHash $file).Hash.ToLower()
if ($Expect -and $h -ne $Expect.ToLower()) { throw "sha256 $h differs from the published $Expect" }
$item.size = (Get-Item $file).Length; $item.sha256 = $h
$item.verified = "pinned by release/pin_downloads.ps1 on $(Get-Date -Format yyyy-MM-dd)" + $(if ($Expect) { " (matches the vendor's published hash)" } else { "" })
$tc | ConvertTo-Json -Depth 8 | Set-Content $path -Encoding utf8
Write-Host "pinned $Id : $($item.size) bytes, sha256 $h"
