# The three configurable roots for the PowerShell side (docs/RELEASE_DESIGN.md section 4.4). Dot-source it:
#   . "$PSScriptRoot\paths.ps1"        (from tools\)       then use $QC.Repo, $QC.Tools, $QC.Py, $QC.Godot, ...
#
#   GQAV_REPO  the Godot project that holds gamedata\ and build\ (and exports the APK).
#              Unset: the main checkout of the git repository this script is in (a worktree's tools\ resolve to the
#              main checkout, as the scripts' old hard-coded <repo> did), else the folder above tools\.
#   GQAV_WORK  the release work folder: tools in <work>\tools, caches in <work>\cache, temp in <work>\tmp.
#              Unset: <repo>\_tools, <repo>\_tools\cache, <repo>\_tools\tmp (the lead's layout, unchanged).
#   GTA5_DIR   the GTA V install (read-only); only passed through to the converter.
# QC_GODOT overrides the editor binary, as for the converter.

function Get-QcMainCheckout([string]$from) {
	try {
		$common = (& git -C $from rev-parse --path-format=absolute --git-common-dir 2>$null)
		if ($LASTEXITCODE -eq 0 -and $common) { return (Split-Path -Parent ($common.Trim() -replace '/', '\')) }
	} catch {}
	return $null
}

$__here = Split-Path -Parent $MyInvocation.MyCommand.Path
$__repo = $env:GQAV_REPO
if (-not $__repo) { $__repo = Get-QcMainCheckout (Split-Path -Parent $__here) }
if (-not $__repo) { $__repo = (Resolve-Path (Join-Path $__here "..")).Path }
$__work = $env:GQAV_WORK
if ($__work) {
	$__tools = Join-Path $__work "tools"; $__cache = Join-Path $__work "cache"; $__tmp = Join-Path $__work "tmp"
} else {
	$__tools = Join-Path $__repo "_tools"; $__cache = Join-Path $__tools "cache"; $__tmp = Join-Path $__tools "tmp"
}
$__py = Join-Path $__tools "py\Scripts\python.exe"
if (-not (Test-Path $__py) -and (Test-Path (Join-Path $__tools "python\python.exe"))) { $__py = Join-Path $__tools "python\python.exe" }   # the release's embeddable Python
$__godot = $env:QC_GODOT
if (-not $__godot) { $__godot = Join-Path $__tools "godot\Godot_v4.7.2-stable_win64_console.exe" }
$__jdk = Get-ChildItem $__tools -Directory -Filter "jdk-17*" -ErrorAction SilentlyContinue | Select-Object -First 1

$QC = [ordered]@{
	Repo   = $__repo
	Work   = $__work
	Tools  = $__tools
	Cache  = $__cache
	Tmp    = $__tmp
	Build  = Join-Path $__repo "build"
	Py     = $__py
	Godot  = $__godot
	Sdk    = Join-Path $__tools "android-sdk"
	Jdk    = $(if ($__jdk) { $__jdk.FullName } else { "" })
	Gradle = Join-Path $__tools "gradle"
	GameDir = $env:GTA5_DIR
}
