# Saves and settings between the headset and the PC (docs/RELEASE_DESIGN.md section 8). Run through TRANSFER_SAVES.bat.
#   powershell -File release\transfer_saves.ps1 -Status
#   powershell -File release\transfer_saves.ps1 -ToPc
#   powershell -File release\transfer_saves.ps1 -ToHeadset [<backup .tar>]     (default: the newest backup)
# The saves live in the app's private folder (user://saves, user://questcity_prefs.cfg), reached with
# `adb shell run-as` (the APK is debuggable for this). Before anything is written to the headset, what is there is
# backed up to the PC first. The last 20 backups are kept in <work>\saves_backup.
param([switch]$Status, [switch]$ToPc, [switch]$ToHeadset, [string]$Backup = "", [string]$Work = "", [string]$Serial = "")
$ErrorActionPreference = "Stop"
$Pkg = "com.questcity.game"
$Here = Split-Path -Parent $MyInvocation.MyCommand.Path
if ($Work -eq "") { $loc = Join-Path $Here ".work_location"; if (Test-Path $loc) { $Work = (Get-Content $loc -Raw).Trim() } }
if ($Work -eq "") { Write-Host "pass -Work <work folder>"; exit 1 }
$adb = Join-Path $Work "tools\android-sdk\platform-tools\adb.exe"
$env:ANDROID_USER_HOME = Join-Path $Work "tmp\android-home"
$bk = Join-Path $Work "saves_backup"; New-Item -ItemType Directory -Force $bk | Out-Null
function A { $a = @(); if ($Serial) { $a += @("-s", $Serial) }; & $adb @a @args }
function Fail([string]$m) { Write-Host "STOPPED: $m" -ForegroundColor Red; exit 1 }

function Pull([string]$why) {
	$out = Join-Path $bk ("{0}_{1}.tar" -f (Get-Date -Format "yyyyMMdd-HHmmss"), $why)
	# exec-out keeps the bytes binary; tar runs as the app (run-as) inside its own files folder
	$p = Start-Process $adb -ArgumentList (@($(if ($Serial) { "-s", $Serial }) + @("exec-out", "run-as", $Pkg, "sh", "-c", "'cd files && tar -cf - saves questcity_prefs.cfg 2>/dev/null'"))) -RedirectStandardOutput $out -NoNewWindow -Wait -PassThru
	if ((Get-Item $out).Length -lt 512) { Remove-Item $out; Fail "nothing read from the headset (is OpenFive installed and the APK debuggable?)" }
	Get-ChildItem $bk -Filter "*.tar" | Sort-Object LastWriteTime -Descending | Select-Object -Skip 20 | Remove-Item
	Write-Host "Saved $out"
	return $out
}

if (-not (Test-Path $adb)) { Fail "adb not found: run BUILD_AND_INSTALL.bat first" }
if ((A shell pidof $Pkg) -and ($ToHeadset)) { Fail "close OpenFive on the headset first" }
if ($Status -or (-not $ToPc -and -not $ToHeadset)) {
	Write-Host "On the headset (user://saves):"
	A shell run-as $Pkg ls -l files/saves
	Write-Host "Backups on the PC ($bk):"
	Get-ChildItem $bk -Filter "*.tar" | Sort-Object LastWriteTime -Descending | Select-Object -First 5 | ForEach-Object { Write-Host "  $($_.Name)  $($_.Length) bytes" }
	exit 0
}
if ($ToPc) { Pull "headset" | Out-Null; exit 0 }
if ($ToHeadset) {
	if ($Backup -eq "") { $b = Get-ChildItem $bk -Filter "*.tar" | Sort-Object LastWriteTime -Descending | Select-Object -First 1; if (-not $b) { Fail "no backup in $bk" }; $Backup = $b.FullName }
	Pull "before_restore" | Out-Null
	$remote = "/data/local/tmp/questcity_saves.tar"
	A push $Backup $remote | Out-Null
	A shell "run-as $Pkg sh -c 'cd files && tar -xf $remote'"
	A shell rm -f $remote | Out-Null
	Write-Host "Restored $Backup to the headset."
}
