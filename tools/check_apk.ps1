# Memory round 5 (11-01): checks an APK file before it goes on the headset (no device needed):
#   * the signing certificate (apksigner verify --print-certs) is the expected one: -Cert <sha256> (the player's own
#     key, release\wizard.ps1), else the -Reference APK's, else the debug keystore's (CN=Android Debug, SHA-256 below,
#     every lead APK so far). Otherwise `adb install -r` fails and the only way on is an uninstall, which wipes the
#     app's data (saves, prefs, args);
#   * android:debuggable is set (run-as reaches user://: the lead's args / prefs / qc_vma.cfg edits, TRANSFER_SAVES);
#   * our GDExtensions are the release builds (a release export packs android.release.arm64) and no debug ones;
#   * release round 1 (11-08): NO GAME DATA. Every entry of the APK must match the allowlist below: Android / Gradle
#     plumbing, our libraries by name, and under assets/ only Godot's export forms (.gdc / .remap / shader sources /
#     caches) of files that exist in this project outside gamedata/ (-Project, default this checkout). Any gamedata/,
#     converter/, build/ ... path, any GTA V file extension, any entry this project cannot account for, and any asset
#     entry over 16 MB fail the check.
#   powershell -File tools\check_apk.ps1 -Apk build\QuestCity.apk [-Reference build\QuestCity_old.apk | -Cert <sha256>] [-Project <dir>]
param([Parameter(Mandatory)] [string]$Apk, [string]$Reference = "", [string]$Cert = "", [string]$Project = "")
$ErrorActionPreference = "Continue"
. (Join-Path $PSScriptRoot "paths.ps1")
if ($Project -eq "") { $Project = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path }
$tools = $QC.Tools
$env:JAVA_HOME = $QC.Jdk
$env:Path = "$env:JAVA_HOME\bin;$env:Path"
$bt = (Get-ChildItem "$($QC.Sdk)\build-tools" -Directory | Sort-Object Name | Select-Object -Last 1).FullName
# the debug keystore's certificate (_tools\godot\editor_data\debug.keystore): every QuestCity APK before 11-01
$KNOWN = "82d68c655872b35a1c06bd594468c18d6fb06b86c3a2d1a8119f7afd9c77b94c"
function CertOf([string]$a) {
	$o = & "$bt\apksigner.bat" verify --print-certs $a 2>&1 | ForEach-Object { "$_" }
	$m = $o | Select-String "Signer #1 certificate SHA-256 digest: ([0-9a-f]+)"
	if ($m) { return $m.Matches[0].Groups[1].Value } else { return "" }
}
$fail = 0
$c = CertOf $Apk
$want = if ($Cert -ne "") { $Cert.Trim().ToLower() } elseif ($Reference -ne "") { CertOf $Reference } else { $KNOWN }
if ($c -eq "") { Write-Host "[check_apk] FAIL: not signed / apksigner could not verify $Apk"; $fail++ }
elseif ($c -ne $want) { Write-Host "[check_apk] FAIL: certificate $c, the headset's APK has $want (install -r would fail)"; $fail++ }
else { Write-Host "[check_apk] ok: certificate SHA-256 $c (same key: install -r keeps the data)" }
$dbg = & "$bt\aapt.exe" dump xmltree $Apk AndroidManifest.xml 2>$null | Select-String "android:debuggable\(0x0101000f\)=\(type 0x12\)0xffffffff"
if ($dbg) { Write-Host "[check_apk] ok: debuggable (run-as works)" } else { Write-Host "[check_apk] FAIL: not debuggable (run-as fails; tools\android_release_debuggable.ps1)"; $fail++ }
$libs = & "$bt\aapt.exe" list $Apk 2>$null | Where-Object { $_ -like "lib/arm64-v8a/*.so" }
$libs | ForEach-Object { Write-Host "[check_apk]   $_" }
$ours = @($libs | Where-Object { $_ -match "lib(ysc|avm1)\.android\.template_" })
if (@($ours | Where-Object { $_ -match "template_debug" }).Count -gt 0) { Write-Host "[check_apk] FAIL: debug GDExtension libraries packed (a debug export?)"; $fail++ }
elseif (@($ours | Where-Object { $_ -match "template_release" }).Count -lt 2) { Write-Host "[check_apk] FAIL: libysc / libavm1 release builds missing (scripts\*\native\build.ps1 -Platform android -Target template_release)"; $fail++ }
else { Write-Host "[check_apk] ok: libysc and libavm1 release builds" }

# --- no game data: the allowlist ---------------------------------------------------------------------------------
$py = $QC.Py
if (-not (Test-Path $py)) { $py = "python" }
& $py -I (Join-Path $PSScriptRoot "apk_allowlist.py") --apk $Apk --project $Project
if ($LASTEXITCODE -ne 0) { Write-Host "[check_apk] FAIL: entries outside the allowlist (see above): possible game data in the APK"; $fail++ }
else { Write-Host "[check_apk] ok: no game data (every entry on the allowlist)" }

Write-Host "[check_apk] $(if ($fail -eq 0) { 'PASS' } else { "FAIL ($fail)" }): $Apk ($([math]::Round((Get-Item $Apk).Length / 1MB)) MB)"
exit $fail
