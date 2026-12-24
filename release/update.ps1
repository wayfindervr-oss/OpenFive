# UPDATE: get the latest OpenFive and rebuild only what changed (docs/RELEASE_DESIGN.md section 7). Run through UPDATE.bat.
#   powershell -File release\update.ps1 [-Branch main] [-NoInstall]
# Keeps the work folder: tools, keys, your signing key, caches, the converted data. The pipeline's fingerprints decide
# what re-runs: a code-only update rebuilds the APK (minutes); a converter change re-runs the affected steps and
# pushes only the packs that changed; a GTA V update re-runs everything (and stops if the new build is unsupported,
# leaving your headset install as it is).
param([string]$Branch = "", [switch]$NoInstall)
$ErrorActionPreference = "Stop"
$Here = Split-Path -Parent $MyInvocation.MyCommand.Path
$Src = (Resolve-Path (Join-Path $Here "..")).Path
$git = (Get-Command git -ErrorAction SilentlyContinue).Source
$loc = Join-Path $Here ".work_location"
if (-not $git -and (Test-Path $loc)) {
	$g = Join-Path (Get-Content $loc -Raw).Trim() "tools\git\cmd\git.exe"
	if (Test-Path $g) { $git = $g }
}
if (-not $git) { Write-Host "Git is needed for UPDATE (install Git for Windows, or download the new release zip and run BUILD_AND_INSTALL.bat)."; exit 1 }
if (-not (Test-Path (Join-Path $Src ".git"))) { Write-Host "This copy was not cloned with git: download the new release zip instead."; exit 1 }
$dirty = & $git -C $Src status --porcelain --untracked-files=no
if ($dirty) { Write-Host "You changed these tracked files; UPDATE will not overwrite them:"; $dirty | ForEach-Object { Write-Host "  $_" }; exit 1 }
& $git -C $Src fetch --tags origin
if ($LASTEXITCODE -ne 0) { exit 1 }
if ($Branch) { & $git -C $Src merge --ff-only "origin/$Branch" }
else {
	$tag = (& $git -C $Src tag --list "v*" --sort=-v:refname | Select-Object -First 1)
	if (-not $tag) { Write-Host "no release tag found"; exit 1 }
	Write-Host "Latest release: $tag"
	& $git -C $Src -c advice.detachedHead=false checkout -q $tag
}
if ($LASTEXITCODE -ne 0) { Write-Host "update failed (local commits? use -Branch)"; exit 1 }
$a = @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", (Join-Path $Here "wizard.ps1"))
& powershell @a -Step project
foreach ($s in @("tools", "game", "convert", "apk") + $(if ($NoInstall) { @() } else { @("install") })) {
	& powershell @a -Step $s
	if ($LASTEXITCODE -ne 0) { exit 1 }
}
