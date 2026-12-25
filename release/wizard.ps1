# OpenFive build-and-install wizard (docs/RELEASE_DESIGN.md). Run through BUILD_AND_INSTALL.bat.
#
#   powershell -ExecutionPolicy Bypass -File release\wizard.ps1 [-Work D:\OpenFiveWork] [-GameDir <GTA V folder>]
#       [-Step all|tools|project|game|keys|nativedb|convert|apk|install] [-Optional] [-Yes] [-DryRun]
#       [-AllowUnpinned] [-EngineFrom <engine zip>] [-FromSource] [-DevDebugKey] [-AnyDevice]
#
#   -Step       run one step (default: all, in order; every step can be re-run and skips what is done)
#   -Optional   also build the optional-mode packs (online map extras; off by default, user-approved modes)
#   -DryRun     show what would be done; downloads, conversion, signing and installs are skipped
#   -AllowUnpinned  developers: accept downloads that release\toolchain.json does not pin yet (hashes recorded)
#   -EngineFrom a local copy of the engine release asset (until release assets are published)
#   -FromSource not working yet: the patches and the build script are in tools/godot_patches
#   -DevDebugKey sign with the public debug key instead of a personal key (developers only)
#
# Rules it keeps: nothing on C: unless you choose it; the GTA V folder is only read; keys never leave the work
# folder; nothing touches GTA Online, BattlEye or Rockstar's services.
param(
	[string]$Work = "",
	[string]$GameDir = "",
	[ValidateSet("all", "tools", "project", "game", "keys", "nativedb", "convert", "apk", "install")] [string]$Step = "all",
	[switch]$Optional,
	[switch]$Yes,
	[switch]$DryRun,
	[switch]$AllowUnpinned,
	[string]$EngineFrom = "",
	[switch]$FromSource,
	[switch]$DevDebugKey,
	[switch]$AnyDevice
)
$ErrorActionPreference = "Stop"
$Here = Split-Path -Parent $MyInvocation.MyCommand.Path
$Src = (Resolve-Path (Join-Path $Here "..")).Path          # the checkout the player downloaded
$LocFile = Join-Path $Here ".work_location"                # remembers the work folder (gitignored; never on C: by default)

function Say([string]$m) { Write-Host $m }
function Head([string]$m) { Write-Host ""; Write-Host "=== $m ===" -ForegroundColor Cyan }
function Fail([string]$m) { Write-Host "STOPPED: $m" -ForegroundColor Red; exit 1 }
function Ask([string]$q) {
	if ($Yes) { Say "$q [yes: -Yes]"; return $true }
	$a = Read-Host "$q (y/n)"
	return $a -match '^(y|yes)$'
}

# --- 0. licence, ownership, disclaimer ----------------------------------------------------------------------------
function Show-Terms {
	$mark = Join-Path $Here ".terms_accepted"
	if (Test-Path $mark) { return }
	Head "OpenFive: an unofficial, free proof-of-concept"
	Say "OpenFive is not affiliated with or endorsed by Rockstar Games or Take-Two Interactive."
	Say "This repository contains no game data and no keys. The wizard converts YOUR OWN installed copy of"
	Say "Grand Theft Auto V (PC, Legacy edition, Steam) on this PC and installs the result on YOUR OWN Quest 3."
	Say "Do not share the converted packs, an APK that contains them, or the key files. Story mode only:"
	Say "nothing here connects to or may be used with GTA Online."
	Say "Our code: MIT licence (LICENSE). Third-party licences: THIRD_PARTY_LICENSES and NOTICE.md."
	if (-not (Ask "Do you own a legitimate PC copy of GTA V and agree to these terms?")) { Fail "terms not accepted" }
	if (-not $DryRun) { Set-Content $mark (Get-Date -Format s) -Encoding ascii }
}

# --- 1. the work folder -----------------------------------------------------------------------------------------
function Get-ReparsePoints([string]$root) {
	# the reparse points (junctions, symlinks) under a folder, without following them
	$out = @()
	$stack = New-Object System.Collections.Stack
	$stack.Push((Get-Item -LiteralPath $root -Force))
	while ($stack.Count -gt 0) {
		$d = $stack.Pop()
		foreach ($c in (Get-ChildItem -LiteralPath $d.FullName -Force -Directory -ErrorAction SilentlyContinue)) {
			if ($c.Attributes -band [IO.FileAttributes]::ReparsePoint) { $out += $c.FullName } else { $stack.Push($c) }
		}
	}
	return $out
}

function Select-Work {
	if ($Work -ne "") { $w = $Work }
	elseif (Test-Path $LocFile) { $w = (Get-Content $LocFile -Raw).Trim() }
	else {
		$drives = Get-CimInstance Win32_LogicalDisk -Filter "DriveType=3" | Where-Object { $_.FileSystem -eq "NTFS" } | Sort-Object FreeSpace -Descending
		$pick = $drives | Where-Object { $_.DeviceID -ne "C:" } | Select-Object -First 1
		if (-not $pick) { $pick = $drives | Select-Object -First 1 }
		Say "Fixed NTFS drives (free):"; $drives | ForEach-Object { Say ("  {0}  {1:N0} GB free" -f $_.DeviceID, ($_.FreeSpace / 1GB)) }
		$w = Join-Path ($pick.DeviceID + "\") "OpenFiveWork"
		$typed = if ($Yes) { "" } else { Read-Host "Work folder (Enter for $w)" }
		if ($typed) { $w = $typed }
	}
	$w = [IO.Path]::GetFullPath($w)
	if ($w.StartsWith("C:", [StringComparison]::OrdinalIgnoreCase) -and -not (Ask "The work folder is on C:. Use C: anyway?")) { Fail "choose another drive with -Work" }
	if ($w.StartsWith($Src, [StringComparison]::OrdinalIgnoreCase)) { Fail "the work folder must not be inside the repository ($Src)" }
	New-Item -ItemType Directory -Force $w | Out-Null
	$rp = Get-ReparsePoints $w
	if ($rp.Count -gt 0) { Fail ("the work folder holds junctions / links (refusing): " + ($rp -join ", ")) }
	$free = (Get-PSDrive ($w.Substring(0, 1))).Free / 1GB
	Say ("Work folder: {0} ({1:N0} GB free; a full build needs about 550 GB)" -f $w, $free)
	if ($free -lt 550 -and -not (Ask "Less than 550 GB free. Continue (the pipeline stops cleanly if it runs out)?")) { Fail "not enough space" }
	Set-Content $LocFile $w -Encoding ascii
	return $w
}

# --- 2. tools ---------------------------------------------------------------------------------------------------
function Get-Download($item, [string]$dl) {
	$name = [IO.Path]::GetFileName(([Uri]$item.url).AbsolutePath)
	$file = Join-Path $dl $name
	foreach ($try in 1..2) {
		if (-not (Test-Path $file)) {
			if ($DryRun) { Say "  (dry run) would download $($item.url)"; return $null }
			Say "  downloading $name ..."
			$ProgressPreference = "SilentlyContinue"
			Invoke-WebRequest $item.url -OutFile "$file.part" -UseBasicParsing
			Move-Item -Force "$file.part" $file
		}
		$h = (Get-FileHash $file -Algorithm SHA256).Hash.ToLower()
		$size = (Get-Item $file).Length
		$okSize = ($null -eq $item.size) -or ($size -eq [int64]$item.size)
		if ($null -eq $item.sha256) {
			if (-not $AllowUnpinned) { Fail "$($item.id) is not pinned in release\toolchain.json (developers: -AllowUnpinned)" }
			Say "  WARNING: $($item.id) unpinned; seen sha256 $h ($size bytes), recorded in lock.json"
			return @{ file = $file; sha256 = $h; size = $size }
		}
		if ($h -eq $item.sha256 -and $okSize) { Say "  ok $name (sha256 verified)"; return @{ file = $file; sha256 = $h; size = $size } }
		Say "  hash mismatch for $name (got $h); deleting and retrying"
		Remove-Item -LiteralPath $file -Force
	}
	Fail "$($item.id): the download does not match its pinned hash"
}

function Expand-Selected([string]$zip, [string]$dest, [string]$strip, $only) {
	Add-Type -AssemblyName System.IO.Compression.FileSystem
	$z = [IO.Compression.ZipFile]::OpenRead($zip)
	try {
		foreach ($e in $z.Entries) {
			$n = $e.FullName.Replace([char]92, [char]47)   # Windows PowerShell's Compress-Archive writes backslash entry names
			if ($only -and -not ($only -contains $n)) { continue }
			if ($strip) { if (-not $n.StartsWith("$strip/")) { continue }; $n = $n.Substring($strip.Length + 1) }
			if ($n -eq "" -or $n.EndsWith("/")) { continue }
			$out = Join-Path $dest ($n -replace '/', '\')
			if (-not ([IO.Path]::GetFullPath($out)).StartsWith([IO.Path]::GetFullPath($dest))) { Fail "unsafe path in $zip : $n" }
			New-Item -ItemType Directory -Force (Split-Path -Parent $out) | Out-Null
			[IO.Compression.ZipFileExtensions]::ExtractToFile($e, $out, $true)
		}
	} finally { $z.Dispose() }
}

function Install-Tools([string]$w) {
	Head "Tools (downloaded once, each checked against its pinned SHA-256)"
	$tc = Get-Content (Join-Path $Src "release\toolchain.json") -Raw | ConvertFrom-Json
	$tools = Join-Path $w "tools"; $dl = Join-Path $tools "dl"
	New-Item -ItemType Directory -Force $tools, $dl | Out-Null
	$lockPath = Join-Path $tools "lock.json"
	$lock = @{}
	if (Test-Path $lockPath) { (Get-Content $lockPath -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $lock[$_.Name] = $_.Value } }
	foreach ($item in $tc.downloads) {
		if ($null -eq $item.url) { Say "  skip $($item.id): no pinned URL yet ($($item.verified))"; continue }
		if ($item.id -eq "openxr-vendors" -and (Test-Path (Join-Path $Src "addons\godotopenxrvendors\plugin.gdextension"))) { Say "  ok openxr-vendors (in the checkout)"; continue }
		$mark = Join-Path $tools ".done_$($item.id)"
		if ((Test-Path $mark) -and ((Get-Content $mark -Raw).Trim() -eq "$($item.sha256)")) { Say "  ok $($item.id) (installed)"; continue }
		$d = Get-Download $item $dl
		if ($null -eq $d) { continue }
		$dest = if ($item.extract -eq ".") { $tools } else { Join-Path $tools ($item.extract -replace '/', '\') }
		if ($item.extract) {
			Say "  extracting $($item.id) -> $dest"
			Expand-Selected $d.file $dest $item.strip $item.only
		}
		switch ($item.post) {
			"enable_site" {
				$pth = Get-ChildItem $dest -Filter "python*._pth" | Select-Object -First 1
				if ($pth) { (Get-Content $pth.FullName) -replace '^#\s*import site', 'import site' | Set-Content $pth.FullName -Encoding ascii }
			}
			"godot_self_contained" { New-Item -ItemType File -Force (Join-Path $dest "_sc_") | Out-Null }
			"pip_bootstrap" {
				$py = Join-Path $tools "python\python.exe"
				# pip 26 refuses to modify itself when run as <wheel>/pip on Windows ("please run python -m pip"); the
				# embeddable Python's ._pth ignores PYTHONPATH, so run the wheel's pip as a module from sys.path
				& $py -c "import sys,runpy; sys.path.insert(0, sys.argv[1]); del sys.argv[1]; runpy.run_module('pip', run_name='__main__', alter_sys=True)" $d.file install --no-index --no-warn-script-location $d.file
				if ($LASTEXITCODE -ne 0) { Fail "pip bootstrap failed" }
			}
		}
		$lock[$item.id] = @{ sha256 = $d.sha256; size = $d.size; url = $item.url }
		Set-Content $mark "$($item.sha256)" -Encoding ascii
	}
	if (-not $DryRun) { $lock | ConvertTo-Json -Depth 4 | Set-Content $lockPath -Encoding utf8 }
	# Android SDK packages: the player accepts Google's licence here
	$sdk = Join-Path $tools "android-sdk"; $sdkm = Join-Path $sdk "cmdline-tools\latest\bin\sdkmanager.bat"
	$env:JAVA_HOME = (Get-ChildItem $tools -Directory -Filter "jdk-17*" | Select-Object -First 1).FullName
	$env:ANDROID_USER_HOME = Join-Path $w "tmp\android-home"; New-Item -ItemType Directory -Force $env:ANDROID_USER_HOME | Out-Null
	if (-not (Test-Path (Join-Path $sdk "platform-tools\adb.exe")) -and -not $DryRun) {
		if (-not (Test-Path $sdkm)) { Fail "Android command-line tools missing ($sdkm)" }
		Say "  The Android SDK licence follows. Read it, then answer y to accept (required to build an APK)."
		& $sdkm "--sdk_root=$sdk" --licenses
		$pk = @($tc.sdkmanager.packages); if ($FromSource) { $pk += @($tc.sdkmanager.from_source_only) }
		& $sdkm "--sdk_root=$sdk" @pk
		if ($LASTEXITCODE -ne 0) { Fail "sdkmanager failed" }
	}
	# Python packages (binary wheels only)
	$py = Join-Path $tools "python\python.exe"
	if ((Test-Path $py) -and -not (Test-Path (Join-Path $tools ".done_wheels")) -and -not $DryRun) {
		& $py -m pip install --only-binary=:all: --no-warn-script-location -r (Join-Path $Src "release\requirements.lock")
		if ($LASTEXITCODE -ne 0) { Fail "pip install failed" }
		New-Item -ItemType File (Join-Path $tools ".done_wheels") | Out-Null
	}
	Install-Engine $w $tc
}

function Install-Engine([string]$w, $tc) {
	$ea = $tc.engine_assets
	$dest = Join-Path $w "tools\godot_custom\$($ea.engine)"
	if ((Test-Path (Join-Path $dest "templates\android_source.zip")) -and (-not $ea.editor -or (Test-Path (Join-Path $dest ($ea.editor -replace '/', '\'))))) { Say "  ok engine $($ea.engine) (installed)"; return }
	if ($FromSource) { Fail "-FromSource does not build the engine yet: use the download, or -EngineFrom <questcity-engine-$($ea.engine)-4.7.2.zip>" }
	$zip = $EngineFrom
	if ($zip -eq "") {
		if ($null -eq $ea.url -and $DryRun) { Say "  (dry run) the engine asset is not published yet (real runs need -EngineFrom)"; return }
		if ($null -eq $ea.url) { Fail "the engine release asset is not published yet: pass -EngineFrom <questcity-engine-$($ea.engine)-4.7.2.zip>" }
		$d = Get-Download ([pscustomobject]@{ id = "engine"; url = $ea.url; size = $null; sha256 = $ea.sha256 }) (Join-Path $w "tools\dl")
		$zip = $d.file
	}
	if ($DryRun) { Say "  (dry run) would unpack $zip"; return }
	if ($ea.sha256 -and (Get-FileHash $zip).Hash.ToLower() -ne $ea.sha256) { Fail "engine asset hash mismatch: $zip" }
	Expand-Selected $zip $dest "" $null
	foreach ($p in $ea.contents.PSObject.Properties) {
		$f = Join-Path $dest ($p.Name -replace '/', '\')
		if (-not (Test-Path $f)) { Fail "engine asset lacks $($p.Name)" }
		if ($p.Value.sha256 -and (Get-FileHash $f).Hash.ToLower() -ne $p.Value.sha256) { Say "  note: $($p.Name) differs from the hash recorded in toolchain.json (a newer engine build?)" }
	}
	Say "  ok engine $($ea.engine) -> $dest"
}

# --- 3. the project copy (where the converter writes and Godot imports) ----------------------------------------------
function Sync-Project([string]$w, [string]$name, [string[]]$extraExclude) {
	$dst = Join-Path $w $name
	$rp = Get-ReparsePoints $Src | Where-Object { $_ -notmatch '\\(\.git|_tools|build|gamedata|\.godot)(\\|$)' }
	if ($rp.Count -gt 0) { Fail ("the checkout holds junctions / links (refusing to copy): " + ($rp -join ", ")) }
	$xd = @(".git", "_tools", "build", "gamedata", ".godot", "captures", "bar", "progress", ".scratch", "android") + $extraExclude
	if ($DryRun) { Say "  (dry run) would mirror $Src -> $dst (code only)"; return $dst }
	New-Item -ItemType Directory -Force $dst | Out-Null
	# /E without /MIR: never deletes in the destination (gamedata, build, .godot live there); /XJ: never follows junctions
	$xdFull = $xd | ForEach-Object { Join-Path $Src $_ }
	robocopy $Src $dst /E /XJ /XD @xdFull /XF ".work_location" /NFL /NDL /NJH /NJS /NP | Out-Null
	if ($LASTEXITCODE -ge 8) { Fail "copying the project failed (robocopy $LASTEXITCODE)" }
	# the public repo does not commit godot_openxr_vendors (section 4.2): the verified download goes into the copy
	if (-not (Test-Path (Join-Path $Src "addons\godotopenxrvendors\plugin.gdextension"))) {
		$xr = Join-Path $w "tools\addons_src\godotopenxrvendors\addons\godotopenxrvendors"
		if (-not (Test-Path (Join-Path $xr "plugin.gdextension"))) { Fail "godot_openxr_vendors is missing ($xr): run the tools step first" }
		robocopy $xr (Join-Path $dst "addons\godotopenxrvendors") /E /XJ /NFL /NDL /NJH /NJS /NP | Out-Null
		if ($LASTEXITCODE -ge 8) { Fail "copying godot_openxr_vendors failed (robocopy $LASTEXITCODE)" }
	}
	Say "  project code -> $dst"
	return $dst
}

# --- 4. the game ----------------------------------------------------------------------------------------------------
function Test-Game([string]$w, [string]$py) {
	Head "Your GTA V install (read only)"
	$g = $GameDir
	if ($g -eq "") {
		$found = & $py -I (Join-Path $Src "release\game_check.py") detect | ConvertFrom-Json
		$legacy = @($found | Where-Object { $_.legacy })
		if ($legacy.Count -ge 1) { $g = $legacy[0].dir; Say "  found ($($legacy[0].store)): $g" }
		if ($legacy.Count -eq 0 -or -not (Ask "Use this folder?")) { $g = Read-Host "GTA V folder (the one with GTA5.exe)" }
	}
	$out = Join-Path $w "game.json"
	& $py -I (Join-Path $Src "release\game_check.py") verify --game-dir $g --json $out
	switch ($LASTEXITCODE) {
		0 { }
		3 { Fail "this GTA V build is not supported yet. Supported: release\game_builds.json. Run UPDATE.bat later." }
		4 { Fail "some game archives differ from the supported build: verify the game files in your launcher (see the list above)" }
		5 { Fail "not a GTA V Legacy install" }
		default { Fail "game check failed" }
	}
	$j = Get-Content $out -Raw | ConvertFrom-Json
	$j | Add-Member -NotePropertyName dir -NotePropertyValue $g -Force
	$j | ConvertTo-Json -Depth 5 | Set-Content $out -Encoding utf8
	Say "  supported build: $($j.build)"
	return $g
}

# --- 5. keys ----------------------------------------------------------------------------------------------------------
function Get-Keys([string]$w, [string]$py, [string]$proj) {
	Head "Keys from your own running game"
	$kd = Join-Path $w "cache\gta5_keys"
	if ((Test-Path "$kd\ng_keys.bin") -and (Test-Path "$kd\awc_key.bin")) { Say "  ok: keys already cached in $kd"; return }
	Say "  1. Rockstar Games Launcher -> Settings -> Grand Theft Auto V: turn BattlEye OFF (story mode setting)."
	Say "  2. Start GTA V and choose Story Mode. Do not go online."
	Say "  3. When the title / loading screen shows, come back here and press Enter."
	Say "  The tool reads your game's memory, looks for the keys by their public SHA-1 fingerprints, and saves them"
	Say "  in $kd only. It refuses to run while any BattlEye process is running. Quit the game afterwards."
	if ($DryRun) { Say "  (dry run) would run converter\dump_keys_from_game.py --awc --wait 900"; return }
	if (-not $Yes) { Read-Host "Press Enter when the game shows its title screen" | Out-Null }
	Push-Location $proj
	try { & $py -I converter\dump_keys_from_game.py --awc --wait 900 } finally { Pop-Location }
	if ($LASTEXITCODE -ne 0) { Fail "the key scan did not finish (see the message above)" }
}

# --- 6. convert ------------------------------------------------------------------------------------------------------
# Our GDExtensions (the script VM, AVM1) into the project before the conversion: its Godot steps load them (flow_table
# needs the native script VM). The 12-07 clean rebuild only got them from the APK step, after the conversion, and its
# flow_table ran without them (an empty mission table). Prebuilt: the engine asset's; -FromSource: built here (Windows
# debug; the Android ones are built by the APK step).
function Install-Native([string]$w, [string]$proj) {
	$tc = Get-Content (Join-Path $Src "release\toolchain.json") -Raw | ConvertFrom-Json
	if ($FromSource) {
		foreach ($d in @("scripts\script_vm", "scripts\ui\as")) {
			$b = Join-Path $proj "$d\native\build.ps1"
			if ($DryRun) { Say "  (dry run) would build $d's library (windows template_debug)"; continue }
			& powershell -NoProfile -ExecutionPolicy Bypass -File $b -Platform windows -Target template_debug
			if ($LASTEXITCODE -ne 0) { Fail "building $d's library failed" }
		}
		return
	}
	$engine = Join-Path $w "tools\godot_custom\$($tc.engine_assets.engine)"
	foreach ($p in $tc.engine_assets.native.PSObject.Properties) {
		if ($p.Name -like "_*") { continue }
		$from = Join-Path $engine ($p.Name -replace '/', '\')
		$to = Join-Path $proj ($p.Name -replace '/', '\')
		if ($DryRun) { Say "  (dry run) would copy $($p.Name) into the project"; continue }
		if (-not (Test-Path $from)) { Fail "the engine asset lacks $($p.Name) (run -Step tools)" }
		New-Item -ItemType Directory -Force (Split-Path -Parent $to) | Out-Null
		Copy-Item $from $to -Force
	}
	Say "  our libraries (script VM, AVM1) -> the project"
}

function Invoke-Convert([string]$w, [string]$py, [string]$proj) {
	Head "Conversion (long: many hours; resumable, run again to continue)"
	Install-Native $w $proj
	$a =@("-I", (Join-Path $proj "release\pipeline.py"), "run")
	if ($Optional) { $a += "--optional" }
	if ($DryRun) { $a += "--dry-run" }
	& $py @a
	if ($LASTEXITCODE -ne 0) { Fail "the conversion stopped (see the step's log in the work folder's logs\)" }
}

# --- 7. APK ----------------------------------------------------------------------------------------------------------
function New-Keystore([string]$w) {
	$kd = Join-Path $w "keys"; $ks = Join-Path $kd "questcity-release.keystore"
	New-Item -ItemType Directory -Force $kd | Out-Null
	$kt = Join-Path ((Get-ChildItem (Join-Path $w "tools") -Directory -Filter "jdk-17*" | Select-Object -First 1).FullName) "bin\keytool.exe"
	if (-not (Test-Path $ks)) {
		Say "  Creating your personal signing key. Choose a password (6+ characters) and keep it."
		$pw = Read-Host "Key password" -AsSecureString
		$env:GQAV_KEY_PASSWORD = [Runtime.InteropServices.Marshal]::PtrToStringAuto([Runtime.InteropServices.Marshal]::SecureStringToBSTR($pw))
		# the password goes to keytool through the environment, never on its command line
		& $kt -genkeypair -keystore $ks -alias questcity -keyalg RSA -keysize 4096 -validity 36500 -storepass:env GQAV_KEY_PASSWORD -keypass:env GQAV_KEY_PASSWORD -dname "CN=OpenFive local build"
		if ($LASTEXITCODE -ne 0) { Fail "keytool failed" }
		Say ""
		Say "  KEEP $ks SAFE. Every future update must be signed with it. If you lose it, the only way to install"
		Say "  a new build is to uninstall the app, which deletes your saves (TRANSFER_SAVES.bat first)."
		$bk = if ($Yes) { "" } else { Read-Host "Backup folder for the key (USB stick / cloud folder; Enter to skip)" }
		if ($bk) { Copy-Item $ks $bk; Say "  copied to $bk" }
	}
	return $ks
}

# Godot's export reads the Android SDK and the JDK from its editor settings, not from the environment; a fresh
# self-contained Godot writes its own defaults there (a C: SDK, no JDK), so point them at the work folder's tools.
function Set-GodotAndroidPaths([string]$w) {
	$ed = Join-Path $w "tools\godot\editor_data"; New-Item -ItemType Directory -Force $ed | Out-Null
	$f = Join-Path $ed "editor_settings-4.7.tres"
	$jdk = (Get-ChildItem (Join-Path $w "tools") -Directory -Filter "jdk-17*" | Select-Object -First 1).FullName
	$want = [ordered]@{
		"export/android/android_sdk_path" = (Join-Path $w "tools\android-sdk")
		"export/android/java_sdk_path" = $jdk
	}
	# a List built outright: an if-expression's output is unrolled back into a fixed-size array (12-20 Sandbox run:
	# "Collection was of a fixed size" on a fresh machine, where the keys are not there yet and get appended)
	$lines = New-Object 'Collections.Generic.List[string]'
	if (Test-Path $f) { $lines.AddRange([string[]]@(Get-Content $f -Encoding utf8)) } else { $lines.AddRange([string[]]@('[gd_resource type="EditorSettings" format=3]', '', '[resource]')) }
	foreach ($k in $want.Keys) {
		$v = ($want[$k] -replace '\\', '/'); $line = "$k = `"$v`""
		$i = -1; for ($j = 0; $j -lt $lines.Count; $j++) { if ($lines[$j].StartsWith("$k = ")) { $i = $j; break } }
		if ($i -ge 0) { $lines[$i] = $line } else { $lines.Add($line) }
	}
	[IO.File]::WriteAllLines($f, $lines, (New-Object Text.UTF8Encoding $false))
	Say "  Godot: Android SDK and JDK from the work folder"
	# -DevDebugKey: the public Android debug key (alias androiddebugkey, password android), made here when missing
	$dks = Join-Path $ed "debug.keystore"
	if ($DevDebugKey -and -not (Test-Path $dks) -and -not (Test-Path (Join-Path $ed "keystores\debug.keystore"))) {
		$eap = $ErrorActionPreference; $ErrorActionPreference = "Continue"   # keytool reports on stderr (PowerShell 5.1 would stop on it)
		& (Join-Path $jdk "bin\keytool.exe") -genkeypair -keystore $dks -alias androiddebugkey -keyalg RSA -keysize 2048 -validity 10000 -storepass android -keypass android -dname "CN=Android Debug,O=Android,C=US" 2>&1 | Out-Null
		$rc = $LASTEXITCODE; $ErrorActionPreference = $eap
		if ($rc -ne 0) { Fail "keytool could not make the debug key" }
		Say "  made the developer debug key ($dks)"
	}
}

function Build-Apk([string]$w, [string]$proj) {
	Head "APK (signed with your key)"
	if (-not $DryRun) { Set-GodotAndroidPaths $w }
	$apkProj = Sync-Project $w "apkproject" @()
	$tc = Get-Content (Join-Path $Src "release\toolchain.json") -Raw | ConvertFrom-Json
	$engine = Join-Path $w "tools\godot_custom\$($tc.engine_assets.engine)"
	foreach ($p in $tc.engine_assets.native.PSObject.Properties) {
		if ($p.Name -like "_*") { continue }
		$from = Join-Path $engine ($p.Name -replace '/', '\')
		if (-not $FromSource -and -not $DryRun) {
			if (-not (Test-Path $from)) { Fail "the engine asset lacks $($p.Name)" }
			$to = Join-Path $apkProj ($p.Name -replace '/', '\'); New-Item -ItemType Directory -Force (Split-Path -Parent $to) | Out-Null
			Copy-Item $from $to -Force
			$to2 = Join-Path $proj ($p.Name -replace '/', '\'); New-Item -ItemType Directory -Force (Split-Path -Parent $to2) | Out-Null
			Copy-Item $from $to2 -Force
		}
	}
	# the APK is exported by the editor with our shader patches (the shaders it bakes are the ones the headset looks for;
	# a stock editor's are not, and every shader then compiled in play). Beside the stock editor: same editor_data.
	if ($tc.engine_assets.editor -and -not $FromSource -and -not $DryRun) {
		foreach ($f in Get-ChildItem (Split-Path -Parent (Join-Path $engine ($tc.engine_assets.editor -replace '/', '\'))) -Filter "*.exe") { Copy-Item $f.FullName (Join-Path $w "tools\godot\$($f.Name)") -Force }
		$env:QC_GODOT = Join-Path $w "tools\godot\$(Split-Path -Leaf $tc.engine_assets.editor)"
	}
	$tag = (Get-Content (Join-Path $Src "release\VERSION") -Raw).Trim()
	$a = @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", (Join-Path $proj "tools\build_apk.ps1"), "-Commit", $tag,
		"-ApkProject", $apkProj, "-CustomEngine", "-EngineName", $tc.engine_assets.engine, "-SkipExport", "-NoWeaponsPack", "-SkipSmoke")
	if (-not $FromSource) { $a += "-PrebuiltNative" }
	if ($DryRun) { Say "  (dry run) personal key in $w\keys, then: powershell $($a -join ' ') -Keystore ... -CertSha256 ..."; return }
	if (-not $DevDebugKey) {
		$ks = New-Keystore $w
		if (-not $env:GQAV_KEY_PASSWORD) {
			$pw = Read-Host "Key password" -AsSecureString
			$env:GQAV_KEY_PASSWORD = [Runtime.InteropServices.Marshal]::PtrToStringAuto([Runtime.InteropServices.Marshal]::SecureStringToBSTR($pw))
		}
		$kt = Join-Path ((Get-ChildItem (Join-Path $w "tools") -Directory -Filter "jdk-17*" | Select-Object -First 1).FullName) "bin\keytool.exe"
		$line = & $kt -list -v -keystore $ks -alias questcity -storepass:env GQAV_KEY_PASSWORD 2>$null | Select-String "SHA256: ([0-9A-F:]+)"
		if (-not $line) { Fail "could not read the key (wrong password?)" }
		$cert = ($line.Matches[0].Groups[1].Value -replace ':', '').ToLower()
		Set-Content (Join-Path $w "keys\cert.sha256") $cert -Encoding ascii
		$a += @("-Keystore", $ks, "-KeyAlias", "questcity", "-CertSha256", $cert)
	} else {
		# the developer debug key: check_apk compares the APK with this key's certificate (not the lead headset's)
		$ed = Join-Path $w "tools\godot\editor_data"; $dks = Join-Path $ed "debug.keystore"
		if (-not (Test-Path $dks)) { $dks = Join-Path $ed "keystores\debug.keystore" }
		$kt = Join-Path ((Get-ChildItem (Join-Path $w "tools") -Directory -Filter "jdk-17*" | Select-Object -First 1).FullName) "bin\keytool.exe"
		$line = & $kt -list -v -keystore $dks -alias androiddebugkey -storepass android 2>$null | Select-String "SHA256: ([0-9A-F:]+)"
		if (-not $line) { Fail "could not read the debug key ($dks)" }
		$a += @("-CertSha256", ($line.Matches[0].Groups[1].Value -replace ':', '').ToLower())
	}
	if ($DryRun) { Say "  (dry run) powershell $($a -join ' ')"; return }
	& powershell @a
	$rc = $LASTEXITCODE
	Remove-Item Env:QC_GODOT -ErrorAction SilentlyContinue
	if ($rc -ne 0) { Fail "the APK build or its checks failed (logs in $proj\build)" }
}

# --- main --------------------------------------------------------------------------------------------------------------
Show-Terms
$w = Select-Work
$env:GQAV_WORK = $w
$env:TEMP = Join-Path $w "tmp"; $env:TMP = $env:TEMP; New-Item -ItemType Directory -Force $env:TEMP | Out-Null
$env:GRADLE_USER_HOME = Join-Path $w "tools\gradle"; $env:PIP_CACHE_DIR = Join-Path $w "tmp\pip"
$env:NUMBA_CACHE_DIR = Join-Path $w "tmp\numba"; $env:ANDROID_USER_HOME = Join-Path $w "tmp\android-home"
$py = Join-Path $w "tools\python\python.exe"
$all = $Step -eq "all"
if ($all -or $Step -eq "tools") { Install-Tools $w }
if (-not (Test-Path $py) -and -not $DryRun) { Fail "Python is not installed in the work folder (run -Step tools)" }
if ($DryRun -and -not (Test-Path $py)) { $py = "python" }
$proj = Join-Path $w "project"
if ($all -or $Step -in @("project", "apk") -or -not (Test-Path (Join-Path $proj "project.godot"))) { Head "Project"; $proj = Sync-Project $w "project" @() }
if ($DryRun -and -not (Test-Path (Join-Path $proj "project.godot"))) { $proj = $Src; Say "  (dry run) using the checkout itself as the project" }
$env:GQAV_REPO = $proj
if ($all -or $Step -eq "game") { $env:GTA5_DIR = Test-Game $w $py }
elseif (Test-Path (Join-Path $w "game.json")) { $env:GTA5_DIR = (Get-Content (Join-Path $w "game.json") -Raw | ConvertFrom-Json).dir }
if ($env:GTA5_DIR -and (Test-Path (Join-Path $w "game.json"))) { $env:GQAV_BUILD_ID = (Get-Content (Join-Path $w "game.json") -Raw | ConvertFrom-Json).build }
if ($all -or $Step -eq "keys") { Get-Keys $w $py $proj }
if ($all -or $Step -eq "nativedb") {
	Head "Native names (alloc8or's natives.json, downloaded at convert time)"
	$nd = Join-Path $w "cache\nativedb\natives.json"
	$np = (Get-Content (Join-Path $Src "release\toolchain.json") -Raw | ConvertFrom-Json).nativedb
	if ((Test-Path $nd) -and (Get-FileHash $nd -Algorithm SHA256).Hash.ToLower() -eq $np.sha256) { Say "  ok: $nd" }
	else {
		$ndl = Join-Path $w "tools\dl"
		if (-not $DryRun) { New-Item -ItemType Directory -Force $ndl, (Split-Path -Parent $nd) | Out-Null }
		$d = Get-Download $np $ndl
		if ($null -ne $d) { Copy-Item -Force $d.file $nd; Say "  ok: $nd" }
	}
}
if ($all -or $Step -eq "convert") { Invoke-Convert $w $py $proj }
if ($all -or $Step -eq "apk") { Build-Apk $w $proj }
if (($all -or $Step -eq "install") -and $DryRun -and -not (Test-Path (Join-Path $w "tools\android-sdk\platform-tools\adb.exe"))) {
	Head "Install"; Say "  (dry run) adb is not installed yet: would run release\install.ps1 -Work $w -Project $proj"
} elseif ($all -or $Step -eq "install") {
	$a =@("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", (Join-Path $Here "install.ps1"), "-Work", $w, "-Project", $proj)
	if ($AnyDevice) { $a += "-AnyDevice" }
	if ($DryRun) { $a += "-DryRun" }
	& powershell @a
	if ($LASTEXITCODE -ne 0) { Fail "install failed" }
}
Head "Done"
Say "Start OpenFive on the headset: Library -> Unknown sources. Run UPDATE.bat for new versions."
