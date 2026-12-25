# Memory round 5 (11-01): the APK is a release export (template_release, our libraries' release builds), signed with the
# same debug key as before (install -r keeps the app's data) and kept debuggable (run-as). -CustomEngine: the APK's
# engine is a custom build (tools\godot_patches). Default engine qc14 since release round 1 (11-08): patches 0003 + 0005
# + 0009 + 0012 + 0013 (`build_godot.ps1 -Name qc14 -Patches "0003,0005,0009,0012,0013"`); before it the default was qc5.
# Perf integration (11-10, this branch only until the lead merges it): default engine qc18 = qc14's patches + 0010,
# 0011, 0014, 0015, 0018, 0019, 0020, 0021 (converter/FORMATS.md "Perf integration (11-10)"). Export with the qc18
# editor too ($env:QC_GODOT = _tools\godot_custom\qc18\Godot_v4.7.2-stable-qc18_win64_console.exe): the shader baker
# hashes the exporting editor's shader sources, and 0009 / 0010 / 0015 change the Mobile scene shader.
#
# Paths come from tools\paths.ps1 (GQAV_REPO / GQAV_WORK; unset = the main checkout and its _tools, as before).
#
# The lead's flow (unchanged):   powershell -File tools\build_apk.ps1 -Commit <c> [-CustomEngine] [-SkipExport]
#   re-runs the weapons converter chain, builds build\questcity_weapons.pck in the _tools\cache\weaponspack worktree,
#   exports from the _tools\cache\apkbuild worktree at <c>, smoke-runs it, signs with the debug key.
#
# The release flow (release\wizard.ps1):
#   powershell -File tools\build_apk.ps1 -Commit <tag> -ApkProject <work>\apkproject -CustomEngine -SkipExport
#       -NoWeaponsPack -SkipSmoke -PrebuiltNative -Keystore <work>\keys\gqav-release.keystore -KeyAlias gqav
#       -CertSha256 <hex>      (key password in $env:GQAV_KEY_PASSWORD; never on the command line or in a file)
#   -ApkProject: an already-populated copy of the project (no git, no worktrees); -PrebuiltNative: the ysc / avm1
#   libraries are already in scripts\*\bin (the release's prebuilt assets) and are not compiled here.
param(
	[string]$Commit,
	[switch]$SkipExport,
	[switch]$CustomEngine,
	[string]$EngineName = "qc24",   # 11-12: qc23 + patches 0026 (merge single-light variants, off unless merge_lights=1) and 0027 (skip multiview shadow pipelines); its editor is qc18's, copied
	[string]$ApkProject = "",
	[switch]$NoWeaponsPack,
	[switch]$SkipSmoke,
	[switch]$PrebuiltNative,
	[string]$Keystore = "",
	[string]$KeyAlias = "androiddebugkey",
	[string]$CertSha256 = ""
)
. (Join-Path $PSScriptRoot "paths.ps1")
# (11-07: nothing on C:, user's rule) temporary files and the Gradle cache beside the tools
$env:TEMP = $QC.Tmp; $env:TMP = $env:TEMP; $env:GRADLE_USER_HOME = $QC.Gradle
New-Item -ItemType Directory -Force $env:TEMP, $env:GRADLE_USER_HOME | Out-Null
$ErrorActionPreference = "Continue"
$R = $QC.Repo; $Py = $QC.Py; $G = $QC.Godot; $B = $QC.Build
$Release = $ApkProject -ne ""
$W = if ($Release) { (Resolve-Path $ApkProject).Path } else { Join-Path $QC.Cache "apkbuild" }
if (-not $Commit) { if ($Release) { $Commit = "local" } else { Write-Host "say -Commit <c>"; exit 1 } }
New-Item -ItemType Directory -Force $B | Out-Null
function Step($m) { "[$(Get-Date -Format HH:mm:ss)] $m" }
# (11-10, after the PC's lock-up: lead's rule) every Godot process: its PID written down at launch
# ($B\apk_<commit>_pids.txt) and a hard time limit that kills that PID's tree (the console exe starts the real one)
function Kill-Tree([int]$id) { & taskkill /PID $id /T /F 2>&1 | Out-Null }
function Run-Godot([string]$what, [string[]]$a, [string]$out, [string]$err, [int]$timeoutS) {
	$gp = Start-Process $G -ArgumentList $a -RedirectStandardOutput $out -RedirectStandardError $err -PassThru -WindowStyle Hidden
	$null = $gp.Handle
	Add-Content "$B\apk_${Commit}_pids.txt" "$(Get-Date -Format HH:mm:ss) $what pid $($gp.Id)"
	if (-not $gp.WaitForExit($timeoutS * 1000)) { Kill-Tree $gp.Id; Write-Host "[$(Get-Date -Format HH:mm:ss)] ${what}: NO EXIT within $timeoutS s, pid $($gp.Id) killed"; return $false }
	return $true
}
function RunPy([string]$name, [string[]]$a, [switch]$Tail) {
	& $Py @a *> "$B\$name.log"
	if ($Tail) { Get-Content "$B\$name.log" -Tail 1 }
}
Set-Location $R
if (-not $SkipExport) {
	Step "weapons export"
	RunPy weapons_listing @("converter\weapons_listing.py")
	RunPy weapons_export @("converter\weapons.py", "export")
	RunPy weapons_meta @("converter\weapons.py", "meta") -Tail
	RunPy weapons_vehicles @("converter\weapons.py", "vehicles") -Tail
	RunPy weapons_audio @("converter\gta5\audio_weapons.py")
	foreach ($s in @("ped_reactions", "weapon_shop", "wanted_data", "police_peds", "melee_data", "respawn_data", "ped_combat", "weapon_shells", "weapon_impacts")) {
		RunPy $s @("converter\$s.py") -Tail
	}
	RunPy weapons_audio2 @("converter\gta5\audio_weapons.py")
	Get-Content "$B\weapons_export.log" -Tail 1
}
if (-not $NoWeaponsPack) {
	$WP = Join-Path $QC.Cache "weaponspack"
	if (-not (Test-Path $WP)) { git -C $R worktree add --detach $WP $Commit | Out-Null } else { git -C $WP checkout -q -f --detach $Commit }
	Step "weaponspack: link gamedata/weapons"; if (Test-Path "$WP\gamedata\weapons") { Remove-Item -Recurse -Force "$WP\gamedata\weapons" }
	New-Item -ItemType Directory -Force "$WP\gamedata\weapons" | Out-Null; robocopy "$R\gamedata\weapons" "$WP\gamedata\weapons" /E /XJ /NFL /NDL /NJH /NJS /NP | Out-Null
	Step "weaponspack import"; Start-Process $G -ArgumentList '--headless','--path',$WP,'--import' -RedirectStandardOutput "$B\weaponspack_import.log" -RedirectStandardError "$B\weaponspack_import.err" -Wait -WindowStyle Hidden
	Step "weapons pack"; Start-Process $G -ArgumentList '--headless','--path',$WP,'--script','converter/godot/pack_dir.gd','--','--dir=res://gamedata/weapons',"--pack=$B\questcity_weapons.pck" -RedirectStandardOutput "$B\weapons_pack.log" -RedirectStandardError "$B\weapons_pack.err" -Wait -WindowStyle Hidden; Select-String "$B\weapons_pack.log" -Pattern "pack_dir"
}
if (-not $Release) { Step "apkbuild checkout"; git -C $W checkout -q -f --detach $Commit }
if ($CustomEngine) {
	Step "custom engine ($EngineName): Quest 3 preset -> android\build_$EngineName"
	& powershell -NoProfile -ExecutionPolicy Bypass -File "$W\tools\godot_patches\use_custom_engine.ps1" -On -Name $EngineName -Repo $W *> "$B\apk_${Commit}_engine.log"
	if ($LASTEXITCODE -ne 0) { Step "CUSTOM ENGINE SETUP FAILED (see $B\apk_${Commit}_engine.log)"; exit 1 }
}
# The script VM and AVM1 GDExtensions (scripts/script_vm/native -> scripts/script_vm/bin, scripts/ui/as/native ->
# scripts/ui/as/bin, not committed): android arm64 release for the APK, windows debug for the smoke run (scons is
# incremental). -PrebuiltNative: the release's prebuilt libraries are already in place.
foreach ($lib in @(@("ysc", "scripts\script_vm"), @("avm1", "scripts\ui\as"))) {
	$name = $lib[0]; $dir = "$W\$($lib[1])"
	if ($PrebuiltNative) {
		$so = "$dir\bin\lib$name.android.template_release.arm64.so"
		if (-not (Test-Path $so)) { Step "PREBUILT $name MISSING: $so"; exit 1 }
		continue
	}
	if (Test-Path "$dir\native\build.ps1") {
		Step "$name native (android release, windows debug)"
		& powershell -NoProfile -File "$dir\native\build.ps1" -Platform android -Target template_release *> "$B\apk_${Commit}_$name.log"
		$ok = $LASTEXITCODE -eq 0
		& powershell -NoProfile -File "$dir\native\build.ps1" -Platform windows -Target template_debug *>> "$B\apk_${Commit}_$name.log"
		if (-not $ok -or $LASTEXITCODE -ne 0) { Step "$($name.ToUpper()) NATIVE BUILD FAILED (see $B\apk_${Commit}_$name.log)"; exit 1 }
	}
}
Step "apkbuild import"; if (-not (Run-Godot "import" @('--headless','--path',$W,'--import') "$B\apk_${Commit}_import.log" "$B\apk_${Commit}_import.err" 900)) { exit 1 }
if (-not $Release) {
	$check = @($W); if (-not $NoWeaponsPack) { $check += (Join-Path $QC.Cache "weaponspack") }
	foreach ($wt in $check) { $h = (git -C $wt rev-parse --short HEAD); if (-not $Commit.StartsWith($h) -and -not $h.StartsWith($Commit)) { Step "WRONG COMMIT in ${wt}: $h (wanted $Commit)"; exit 1 } }
}
$smokeLogs = @("$B\apk_${Commit}_import.log")
if (-not $SkipSmoke) {
	Step "smoke"; if (-not (Run-Godot "smoke" @('--headless','--path',$W,'--quit-after','600','--','--world=quest','--quality=normal', '--preset-names=2') "$B\apk_${Commit}_smoke.log" "$B\apk_${Commit}_smoke.err" 600)) { exit 1 }
	$smokeLogs += @("$B\apk_${Commit}_smoke.log", "$B\apk_${Commit}_smoke.err")
}
$bad = Select-String $smokeLogs -Pattern "Parse Error|Cannot infer|Compile Error|not declared|Could not find type"
if ($bad) { Step "SMOKE FAILED"; $bad | select -First 10; exit 1 }
# Shader baker (converter/FORMATS.md "Shader baker"): the bake list from the census of our run-time shader codes
# ($B\shader_census.json, scripts/core/shader_census.gd), a clean baker output (its file_cache re-adds every shader of
# earlier exports), and an export with a renderer: the baker needs RenderingDevice, so not --headless (window hidden)
Step "shader bake list"; $census = "$B\shader_census.json"; if (-not (Test-Path $census)) { $census = "$W\release\shader_census.json" }
if (-not (Test-Path $census)) { Step "no shader census: the bake list has the .gdshader files only" }
if (-not (Run-Godot "bake list" @('--headless','--path',$W,'--script','res://converter/godot/gen_bake_scene.gd','--',"--census=$census") "$B\apk_${Commit}_bake.log" "$B\apk_${Commit}_bake.err" 600)) { exit 1 }
Select-String "$B\apk_${Commit}_bake.log" -Pattern "\[bake\]" | % { $_.Line }
Get-ChildItem "$W\.godot\exported" -Directory -ErrorAction SilentlyContinue | % { if (Test-Path "$($_.FullName)\shader_baker") { Remove-Item -Recurse -Force "$($_.FullName)\shader_baker" } }
# the release build type kept debuggable (run-as: the lead's args / prefs / qc_vma.cfg edits, TRANSFER_SAVES), in every Gradle template
& powershell -NoProfile -ExecutionPolicy Bypass -File "$W\tools\android_release_debuggable.ps1" -Checkout $W *> "$B\apk_${Commit}_debuggable.log"
if ($LASTEXITCODE -ne 0) { Step "DEBUGGABLE PATCH FAILED (see $B\apk_${Commit}_debuggable.log)"; exit 1 }
# Signing. Lead: the debug keystore, the same certificate as every APK before, so `adb install -r` keeps the data.
# Release: the player's own keystore (-Keystore), password from $env:GQAV_KEY_PASSWORD.
if ($Keystore -ne "") {
	if (-not $env:GQAV_KEY_PASSWORD) { Step "NO KEY PASSWORD (set GQAV_KEY_PASSWORD)"; exit 1 }
	$env:GODOT_ANDROID_KEYSTORE_RELEASE_PATH = (Resolve-Path $Keystore).Path; $env:GODOT_ANDROID_KEYSTORE_RELEASE_USER = $KeyAlias; $env:GODOT_ANDROID_KEYSTORE_RELEASE_PASSWORD = $env:GQAV_KEY_PASSWORD
} else {
	$dks = Join-Path $QC.Tools "godot\editor_data\debug.keystore"
	if (-not (Test-Path $dks)) { $dks = Join-Path $QC.Tools "godot\editor_data\keystores\debug.keystore" }   # where a fresh Godot creates it (the release wizard's -DevDebugKey)
	if (-not (Test-Path $dks)) { Step "NO DEBUG KEYSTORE ($dks)"; exit 1 }
	$env:GODOT_ANDROID_KEYSTORE_RELEASE_PATH = $dks; $env:GODOT_ANDROID_KEYSTORE_RELEASE_USER = "androiddebugkey"; $env:GODOT_ANDROID_KEYSTORE_RELEASE_PASSWORD = "android"
}
Step "export"
$apk = "$B\QuestCity_${Commit}_release.apk"
# a Gradle download hiccup (12-20 clean-machine run: "Plugin com.android.application 8.6.1 was not found", the same
# resolve passing minutes later) gets one more try; any other export failure stops at once
for ($try = 1; $try -le 2; $try++) {
	$p = Start-Process $G -ArgumentList '--position','-30000,-30000','--path',$W,'--export-release','"Quest 3"',$apk -RedirectStandardOutput "$B\apk_${Commit}_export.log" -RedirectStandardError "$B\apk_${Commit}_export.err" -PassThru -WindowStyle Hidden
	$null = $p.Handle; Add-Content "$B\apk_${Commit}_pids.txt" "$(Get-Date -Format HH:mm:ss) export pid $($p.Id)"
	for ($i=0; $i -lt 120; $i++) { if (Select-String "$B\apk_${Commit}_export.log" -Pattern "\[ DONE \].*export" -Quiet) { break }; if ($p.HasExited) { break }; Start-Sleep 10 }
	if (-not $p.HasExited) { Start-Sleep 5; if (-not $p.HasExited) { Kill-Tree $p.Id } }   # (the tree: the console exe's child is the editor)
	if (Test-Path $apk) { break }
	$net = Select-String "$B\apk_${Commit}_export.err" -Pattern "could not resolve|Could not GET|Could not HEAD|was not found in any of the following sources|Connection reset|timed out|UnknownHost" -Quiet
	if ($try -ge 2 -or -not $net) { break }
	Copy-Item "$B\apk_${Commit}_export.err" "$B\apk_${Commit}_export_try1.err" -Force
	Step "export: Gradle could not download a dependency; trying once more in 30 s"
	Start-Sleep 30
}
Remove-Item Env:GODOT_ANDROID_KEYSTORE_RELEASE_PASSWORD -ErrorAction SilentlyContinue
if (-not (Test-Path $apk)) { Step "EXPORT FAILED"; exit 1 }
Step "APK $apk $((Get-Item $apk).Length)"
$bk = Select-String "$B\apk_${Commit}_export.log" -Pattern "Started Baking shaders \((\d+)" | Select -First 1
if ($bk) { Step "shader baker: $($bk.Matches[0].Groups[1].Value) variant compiles baked" } else { Step "SHADER BAKER DID NOT RUN (export without a renderer?)" }
# (12-24) the baked scene shaders must be the ones the engine in the APK looks for: a stock editor's have other groups
# and the headset then compiled every shader itself, in play (0.1's first rifle: 2 s)
if ($CustomEngine) {
	$tcf = Join-Path $PSScriptRoot "..\release\toolchain.json"
	$groups = if (Test-Path $tcf) { @((Get-Content $tcf -Raw | ConvertFrom-Json).engine_assets.shader_groups | Where-Object { $_ }) } else { @() }
	Add-Type -AssemblyName System.IO.Compression.FileSystem
	$z = [IO.Compression.ZipFile]::OpenRead($apk)
	try { $names = @($z.Entries | Where-Object { $_.FullName -match "SceneForwardMobileShaderRD/([0-9a-f]{8})" } | ForEach-Object { $_.FullName }) } finally { $z.Dispose() }
	foreach ($g in $groups) {
		$n = @($names | Where-Object { $_ -match "SceneForwardMobileShaderRD/$g" }).Count
		Step "baked scene shaders in the headset's group ${g}: $n"
		if ($n -eq 0) { Step "WRONG EXPORT EDITOR ($G): its baked shaders are not the engine's (QC_GODOT)"; exit 1 }
	}
}
# memory round 5: what install -r needs, read from the file (no device): the certificate, debuggable, release libraries;
# release round 1: no game data in the APK (the allowlist check against this project's files)
$ck = @("-Apk", $apk, "-Project", $W)
if ($CertSha256 -ne "") { $ck += @("-Cert", $CertSha256) }
& powershell -NoProfile -ExecutionPolicy Bypass -File "$PSScriptRoot\check_apk.ps1" @ck
exit $LASTEXITCODE
