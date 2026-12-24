# Memory round 5 (11-01): keeps the release APK debuggable, so `adb shell run-as com.questcity.game` still reaches the
# app's private files (user://questcity_args.txt, prefs, saves, user://qc_vma.cfg) as it did with the debug export.
# The release export (template_release: no 16-byte header on every Godot allocation, no debug-only engine data) uses
# Gradle's `release` build type, which is not debuggable; this adds `debuggable true` to that build type in the
# Android build template (android/build/build.gradle: installed by Godot, gitignored, so patched here rather than
# committed; also android/build_<engine>/build/build.gradle for a custom engine, see godot_patches). It only sets the
# manifest flag (run-as; a Java debugger may attach); the native code is the release template either way.
# Idempotent; re-run after reinstalling the build template (tools\build_apk.ps1 runs it before each export).
#   powershell -File tools\android_release_debuggable.ps1 [-Checkout <repo> | -Gradle <build.gradle>] [-Off]
param([string]$Checkout = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path, [string]$Gradle = "", [switch]$Off)
$ErrorActionPreference = "Stop"
$files = if ($Gradle -ne "") { @($Gradle) } else {
	@(Join-Path $Checkout "android\build\build.gradle") + @(Get-ChildItem (Join-Path $Checkout "android") -Directory -Filter "build_*" -ErrorAction SilentlyContinue | ForEach-Object { Join-Path $_.FullName "build\build.gradle" })
}
$mark = "debuggable true // questcity: release APK kept debuggable (tools/android_release_debuggable.ps1)"
$bad = 0
$found = 0
$missingStock = ""
foreach ($g in $files) {
	if (-not (Test-Path $g)) {
		if ($Gradle -ne "") { Write-Host "[debuggable] no Android build template: $g"; $bad++ }
		elseif ($g -like "*android\build\build.gradle") { $missingStock = $g }   # fine when a custom engine's template is there (a fresh project has only that one)
		continue
	}
	$found++
	$text = [IO.File]::ReadAllText($g)
	$has = $text.Contains($mark)
	if ($Off) {
		if ($has) { $text = [regex]::Replace($text, "[ \t]*" + [regex]::Escape($mark) + "\r?\n", ""); [IO.File]::WriteAllText($g, $text) }
		Write-Host "[debuggable] release build type: not debuggable ($g)"; continue
	}
	if ($has) { Write-Host "[debuggable] release build type already debuggable ($g)"; continue }
	$nl = if ($text.Contains("`r`n")) { "`r`n" } else { "`n" }
	$m = [regex]::Match($text, "buildTypes\s*\{[\s\S]*?\r?\n(\s*)release\s*\{\r?\n")
	if (-not $m.Success) { Write-Host "[debuggable] no release build type found in $g"; $bad++; continue }
	$text = $text.Insert($m.Index + $m.Length, "            $mark$nl")
	[IO.File]::WriteAllText($g, $text)
	Write-Host "[debuggable] release build type now debuggable ($g)"
}
if ($found -eq 0 -and $missingStock -ne "") { Write-Host "[debuggable] no Android build template: $missingStock"; $bad++ }
exit $(if ($bad -gt 0) { 1 } else { 0 })
