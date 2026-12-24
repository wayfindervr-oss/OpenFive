# Maintainers: packs the engine release asset (no game data: Godot 4.7.2 + our patches, and our GDExtensions) and
# writes its hashes into release\toolchain.json's engine_assets. Run after build_godot.ps1 -Name qc27 -Android and the
# native builds (scripts\*\native\build.ps1 -Platform android -Target template_release / -Platform windows -Target
# template_debug) of the release commit.
#   powershell -File release\make_engine_assets.ps1 [-Engine qc27] [-Out <folder>]
param([string]$Engine = "qc27", [string]$Out = "")
$ErrorActionPreference = "Stop"
$Here = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $Here "..\tools\paths.ps1")
$tc = Get-Content (Join-Path $Here "toolchain.json") -Raw | ConvertFrom-Json
$tpl = Join-Path $QC.Tools "godot_custom\$Engine\templates"
if ($Out -eq "") { $Out = Join-Path $QC.Build "engine_assets" }
$stage = Join-Path $Out "stage_$Engine"
if (Test-Path $stage) { throw "remove $stage first" }
New-Item -ItemType Directory -Force (Join-Path $stage "templates") | Out-Null
foreach ($f in @("android_source.zip", "android_release.apk", "android_debug.apk", "version.txt")) { Copy-Item (Join-Path $tpl $f) (Join-Path $stage "templates\$f") }
$contents = [ordered]@{}
foreach ($f in Get-ChildItem (Join-Path $stage "templates") -File) { $contents["templates/$($f.Name)"] = [ordered]@{ size = $f.Length; sha256 = (Get-FileHash $f.FullName).Hash.ToLower() } }
$native = [ordered]@{ "_doc" = "built from this release's scripts/*/native sources" }
foreach ($p in $tc.engine_assets.native.PSObject.Properties) {
	if ($p.Name -like "_*") { continue }
	$from = Join-Path $QC.Repo ($p.Name -replace '/', '\')
	$to = Join-Path $stage ($p.Name -replace '/', '\')
	New-Item -ItemType Directory -Force (Split-Path -Parent $to) | Out-Null
	Copy-Item $from $to
	$native[$p.Name] = [ordered]@{ size = (Get-Item $to).Length; sha256 = (Get-FileHash $to).Hash.ToLower() }
}
$zip = Join-Path $Out $tc.engine_assets.asset
if (Test-Path $zip) { Remove-Item $zip }
Compress-Archive -Path (Join-Path $stage "*") -DestinationPath $zip
$tc.engine_assets.contents = $contents
$tc.engine_assets.native = $native
$tc.engine_assets.sha256 = (Get-FileHash $zip).Hash.ToLower()
$tc | ConvertTo-Json -Depth 8 | Set-Content (Join-Path $Here "toolchain.json") -Encoding utf8
Write-Host "engine asset $zip ($((Get-Item $zip).Length) bytes) sha256 $($tc.engine_assets.sha256); toolchain.json updated (set url when published)"
