# Installs the APK and pushes the packs to a Quest 3 over USB (docs/RELEASE_DESIGN.md section 6).
#   powershell -File release\install.ps1 -Work <work> -Project <work>\project [-Serial <adb serial>] [-AnyDevice]
#       [-VerifyDevice] [-RemoveStale] [-DryRun]
# Only changed packs are pushed (size + the manifest's SHA-256 against the last install record). A pack goes up as
# <name>.part and is renamed when complete, so an interrupted push never leaves a truncated pack the game would mount.
# The manifest goes last. Packs on the headset that the manifest does not list are reported; removed only with
# -RemoveStale and your yes.
param(
	[Parameter(Mandatory)] [string]$Work,
	[Parameter(Mandatory)] [string]$Project,
	[string]$Serial = "",
	[switch]$AnyDevice,
	[switch]$VerifyDevice,
	[switch]$RemoveStale,
	[switch]$DryRun
)
$ErrorActionPreference = "Stop"
$Pkg = "com.questcity.game"
$Dir = "/sdcard/Android/data/$Pkg/files"
$adb = Join-Path $Work "tools\android-sdk\platform-tools\adb.exe"
$env:ANDROID_USER_HOME = Join-Path $Work "tmp\android-home"   # adb's keys under the work folder, not C:\Users
New-Item -ItemType Directory -Force $env:ANDROID_USER_HOME | Out-Null
function Fail([string]$m) { Write-Host "STOPPED: $m" -ForegroundColor Red; exit 1 }
function A { $a = @(); if ($Serial) { $a += @("-s", $Serial) }; & $adb @a @args }

if (-not (Test-Path $adb)) { Fail "adb not found ($adb): run the wizard's tools step" }
$build = Join-Path $Project "build"
$manPath = Join-Path $build "questcity_manifest.json"
if (-not (Test-Path $manPath)) { Fail "no pack manifest ($manPath): the conversion has not finished" }
$man = Get-Content $manPath -Raw | ConvertFrom-Json
$apk = Get-ChildItem $build -Filter "QuestCity_*_release.apk" | Sort-Object LastWriteTime -Descending | Select-Object -First 1
if (-not $apk) { Fail "no APK in ${build}: run the wizard's apk step" }

# --- the device -------------------------------------------------------------------------------------------------
$devs = @(& $adb devices | Select-Object -Skip 1 | Where-Object { $_ -match "\S" } | ForEach-Object { $p = $_ -split "\s+"; [pscustomobject]@{ serial = $p[0]; state = $p[1] } })
if ($Serial) { $devs = @($devs | Where-Object { $_.serial -eq $Serial }) }
if ($devs.Count -eq 0) { Fail "no headset found: connect it by USB, put it on and allow USB debugging" }
if ($devs.Count -gt 1) { Fail ("several devices: pass -Serial (" + (($devs | ForEach-Object { $_.serial }) -join ", ") + ")") }
if ($devs[0].state -eq "unauthorized") { Fail "put the headset on and accept 'Allow USB debugging' (tick 'Always allow from this computer')" }
if ($devs[0].state -ne "device") { Fail "the headset is $($devs[0].state)" }
$Serial = $devs[0].serial
$model = (A shell getprop ro.product.model).Trim(); $device = (A shell getprop ro.product.device).Trim()
Write-Host "Headset: $model ($device), serial $Serial"
if ($device -ne "eureka" -and -not $AnyDevice) { Fail "this is not a Quest 3 (eureka); other headsets are untested (-AnyDevice to try anyway)" }

# --- what is on it, what changes --------------------------------------------------------------------------------
A shell mkdir -p $Dir | Out-Null
$onDev = @{}
foreach ($l in (A shell "ls -l $Dir/ 2>/dev/null")) {
	if ($l -match "^\S+\s+\S+\s+\S+\s+\S+\s+(\d+)\s+\S+\s+\S+\s+(\S+)$") { $onDev[$Matches[2]] = [int64]$Matches[1] }
}
$recPath = Join-Path $Work "install_state.json"
$rec = @{}
if (Test-Path $recPath) { (Get-Content $recPath -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $rec[$_.Name] = $_.Value } }
$todo = @()
foreach ($p in $man.packs) {
	$same = $onDev.ContainsKey($p.name) -and $onDev[$p.name] -eq [int64]$p.size -and $rec[$p.name] -eq $p.sha256
	if ($same -and $VerifyDevice) {
		$h = ((A shell "sha256sum $Dir/$($p.name)") -split "\s+")[0]
		$same = $h -eq $p.sha256
	}
	if (-not $same) { $todo += $p }
}
$need = 0; foreach ($p in $todo) { $need += [int64]$p.size - $(if ($onDev.ContainsKey($p.name)) { $onDev[$p.name] } else { 0 }) }
$df = (A shell "df -k /sdcard" | Select-Object -Last 1) -split "\s+"
$freeKb = [int64]$df[3]
$needGb = [math]::Max([int64]0, [int64]$need) / 1e9 + 5
Write-Host ("Packs to push: {0} of {1} ({2:N1} GB); headset free {3:N1} GB, needed {4:N1} GB (5 GB margin)" -f $todo.Count, $man.packs.Count, (($todo | Measure-Object size -Sum).Sum / 1e9), ($freeKb * 1024 / 1e9), $needGb)
if ($freeKb * 1024 / 1e9 -lt $needGb) { Fail "not enough space on the headset" }
$listed = @($man.packs | ForEach-Object { $_.name }) + @("questcity_manifest.json")
$stale = @($onDev.Keys | Where-Object { $_ -like "questcity_*" -and -not ($listed -contains $_) })
if ($stale.Count -gt 0) {
	Write-Host "On the headset but not in this build (old development packs?):"
	$stale | ForEach-Object { Write-Host ("  {0}  {1:N2} GB" -f $_, ($onDev[$_] / 1e9)) }
}
if ($DryRun) { Write-Host "(dry run) would install $($apk.Name) and push: $(($todo | ForEach-Object { $_.name }) -join ', ')"; exit 0 }

# --- install -----------------------------------------------------------------------------------------------------
Write-Host "Installing $($apk.Name) ..."
$out = A install -r $apk.FullName 2>&1 | ForEach-Object { "$_" }
$out | ForEach-Object { Write-Host "  $_" }
if ($out -match "INSTALL_FAILED_UPDATE_INCOMPATIBLE") {
	Fail ("the app on the headset was signed with a different key. Installing needs an uninstall, which DELETES your saves. " +
		"Run TRANSFER_SAVES.bat -ToPc first, then uninstall (adb uninstall $Pkg) and run the install again.")
}
if (-not ($out -match "Success")) { Fail "adb install failed" }
foreach ($p in $todo) {
	Write-Host ("Pushing {0} ({1:N2} GB) ..." -f $p.name, ($p.size / 1e9))
	A push (Join-Path $build $p.name) "$Dir/$($p.name).part"
	if ($LASTEXITCODE -ne 0) { Fail "push failed: $($p.name)" }
	$sz = (A shell "stat -c %s $Dir/$($p.name).part").Trim()
	if ([int64]$sz -ne [int64]$p.size) { Fail "$($p.name): $sz bytes on the headset, expected $($p.size)" }
	A shell mv -f "$Dir/$($p.name).part" "$Dir/$($p.name)" | Out-Null
	$rec[$p.name] = $p.sha256
	$rec | ConvertTo-Json | Set-Content $recPath -Encoding utf8
}
A push $manPath "$Dir/questcity_manifest.json" | Out-Null
if ($RemoveStale -and $stale.Count -gt 0) {
	$a = Read-Host "Delete the $($stale.Count) packs listed above from the headset? (y/n)"
	if ($a -match '^(y|yes)$') { foreach ($s in $stale) { A shell rm -f "$Dir/$s" | Out-Null; Write-Host "  removed $s" } }
}
Write-Host "Installed. Start it from the headset: Library -> Unknown sources -> OpenFive."
