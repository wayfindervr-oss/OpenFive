# Builds the script VM GDExtension (scripts/script_vm/native -> scripts/script_vm/bin of the
# checkout this script is in; works from the main checkout or any worktree).
#   powershell -File scripts/script_vm/native/build.ps1 [-Platform windows|android] [-Target template_debug|template_release]
#   -All builds the four variants (windows/android x debug/release).
# Needs (shared, in the main checkout's _tools): godot-cpp (<repo>\_tools\godot-cpp, bindings for
# api_version 4.7), the Python venv with scons, the Android NDK (android); VS 2022 Build Tools (windows).
# godot-cpp's compiled libraries are shared between checkouts: don't build two checkouts at once.
param(
	[string]$Platform = "windows",
	[string]$Target = "template_debug",
	[switch]$All,
	[int]$Jobs = 12
)
$ErrorActionPreference = "Stop"
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$repo = (Resolve-Path (Join-Path $here "..\..\..")).Path

# The shared _tools: this checkout's own, else the main checkout's (a worktree's git common dir is
# <main>\.git), else the default location.
function Find-Tools {
	$candidates = @(); if ($env:GQAV_WORK) { $candidates += (Join-Path $env:GQAV_WORK "tools") }; $candidates += (Join-Path $repo "_tools")
	try {
		$common = (& git -C $repo rev-parse --path-format=absolute --git-common-dir 2>$null)
		if ($common) { $candidates += (Join-Path (Split-Path -Parent $common) "_tools") }
	} catch {}
	foreach ($c in $candidates) {
		if (Test-Path (Join-Path $c "godot-cpp\SConstruct")) { return $c }
	}
	throw "godot-cpp not found (looked in: $($candidates -join ', '))"
}
$tools = Find-Tools
$py = Join-Path $tools "py\Scripts\python.exe"
$cpp = Join-Path $tools "godot-cpp"
Write-Host "godot-cpp: $cpp"

function Build([string]$plat, [string]$tgt) {
	$sconsArgs = @("-C", $here, "platform=$plat", "target=$tgt", "godot_cpp=$cpp", "api_version=4.7", "-j$Jobs")
	if ($plat -eq "windows") {
		$vc = "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat"; if (-not (Test-Path $vc)) { $vsw = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"; if (Test-Path $vsw) { $vi = & $vsw -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath; if ($vi) { $vc = Join-Path $vi "VC\Auxiliary\Build\vcvars64.bat" } } }   # any VS 2022 edition (release round 1)
		$cmd = "`"$vc`" >nul && `"$py`" -m SCons " + ($sconsArgs -join " ")
		cmd /c $cmd
	} else {
		$sdk = Join-Path $tools "android-sdk"
		$env:ANDROID_HOME = $sdk
		$ndk = Get-ChildItem (Join-Path $sdk "ndk") | Select-Object -Last 1
		$env:ANDROID_NDK_ROOT = $ndk.FullName
		& $py -m SCons @sconsArgs "arch=arm64" "ndk_version=$($ndk.Name)"
	}
	if ($LASTEXITCODE -ne 0) { throw "build failed: $plat $tgt" }
}

if ($All) {
	foreach ($p in @("windows", "android")) {
		foreach ($t in @("template_debug", "template_release")) { Build $p $t }
	}
} else {
	Build $Platform $Target
}
exit 0
