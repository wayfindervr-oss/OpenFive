# Builds a custom Godot 4.7.2 from the official 4.7.2-stable source (MIT) plus our patches (tools\godot_patches\*.patch).
# Nothing here touches _tools\godot (the stock engine): the source tree is _tools\godot_src\<Name>, the results go to
# _tools\godot_custom\<Name>. (From the shadow rounds' qc2 scripts, commit f967640; memory round 5 adds -Name / -Seed.)
#   powershell -File tools\godot_patches\build_godot.ps1 [-Name qc3] [-Patches 0003] [-Editor] [-Android] [-Jobs 12] [-AndroidJobs 4]
#     -Editor   Windows editor (x86_64) -> _tools\godot_custom\<Name>\Godot_v4.7.2-stable-<Name>_win64.exe (+ _console.exe)
#     -Android  Android arm64 template_debug + template_release, then the Gradle templates
#               -> _tools\godot_custom\<Name>\templates\android_source.zip, android_debug.apk, android_release.apk
#     (neither: both)
#   -Patches: which patches go in (name prefixes, comma separated). qc3 = "0003" (memory round 5: VMA blocks given back).
#     qc5 = "0003,0005" (11-04: 0005, the render thread's pump task runs no other pool tasks: the thread_model 2
#     loading-screen deadlock; repro scripts/tests/probe_render_pump_steal.gd).
#     qc15 = "0003,0005,0009,0012,0013,0014" (11-10: 0014, the XR render region for the GPU governor; qc14 = without it).
#     qc16 = "0003,0005,0009,0010,0011,0012,0013,0014" (11-10, GPU round 2: qc15 + 0010 mono far field + 0011 cluster index ranges).
#     qc16a2 = qc16 + "0015" (the mono split as a project setting for the GPU governor, a marker, the [eye] stats line;
#     named qc16a2 because qc17 is another builder's tree).
#     qc18 = "0003,0005,0009,0010,0011,0012,0013,0014,0015,0018,0019,0020,0021" (11-10, perf integration: qc16a2 +
#     0018 small physics steps inline, 0019 render-queue wake batching, 0020 unchanged skeleton binds skipped, 0021 a
#     wrapper's XR render region refusable at run time; seeded from qc16a2). 0017 is kept free (frame synthesis, qc17).
#     qc22 = qc18 + "0024" (11-11, the frame lock's latency estimate steered by where frames land; Android templates
#     only, the editor is qc18's, copied). qc20 and qc21 were 0024's two failed tries: do not reuse the names.
#     qc23 = qc22 + "0025" (11-11, stall frames: a spin lock's waiter sleeps instead of spinning, Android only;
#     Android templates only, seeded from qc22, the editor is qc18's, copied).
#     qc24 (built 11-12, Android templates only, seeded from qc23, the editor is qc18's, copied) = qc23 + "0026,0027" (11-11, memory in play, both in render_forward_mobile.cpp and stock unless
#     switched on: 0026 = 0004 made again against this tree, the single light / probe pipeline variants merged into
#     the multiple ones (project setting qc_merge_single_light_variants, or merge_lights=1 in user://qc_vma.cfg);
#     0027 = the multiview shadow pipelines no pass binds are not compiled ahead (project setting
#     qc_skip_multiview_shadow_pipelines, set in project.godot; skip_mv_shadow=0 in user://qc_vma.cfg for the A/B)).
#     qc26 = qc24 + "0032" (12-23, the 0.1 release: the saved pipeline cache has the length its header says; Android
#     templates only, seeded from qc24). qc25 is master's (qc24 + 0031, Jolt).
#     qc27 = qc26 + "0033" (12-23: the pipeline cache is measured and copied on a worker without the RenderingDevice's
#     lock, every 30 s at most; the 0.1 release).
#     qc28 = qc27 + "0034" (12-24: a freed mesh or material forgets the instances that hold it in release builds too:
#     the crash while closing; Android templates only, seeded from qc27).
#     qc29 = qc28 + "0035" (12-24: waiting for a shader's compilation runs it: a first start with no shader cache could
#     hang for good; the 0.1 release, Android templates only, seeded from qc28).
#     qc30 = qc29 + "0036" (12-25: the motion-vector pass of Application SpaceWarp in both eyes; Android templates only, seeded
#     from qc29).
#     qc31 = qc30 + "0037" (12-25: an instance's previous transform is where it was last drawn; Android templates only, seeded from
#     qc30; qc30 was never released).
#     qc32 = qc31 + "0038" (12-25: no reflection is read where it cannot reach the pixel; Android templates only). qc32e: the
#     Windows editor that exports it, qc24e + "0038" (0038 changes the scene shader, so the shaders baked by an editor
#     without it would never be found on the headset).
#     Check that a name is unused in _tools\godot_src AND _tools\godot_custom before preparing a tree.
#   -Seed <tree>: a first build copies that earlier build's tree (its compiled objects: an incremental build) and
#     restores every source file to the stock 4.7.2 source before the patches go in (checked: no source file may
#     differ from the release archive's). Default: _tools\godot_src\qc2 when it exists.
#   -AndroidJobs: parallel compiles for the Android templates (4: the 10-30 build with 12 crashed clang, memory).
# Needs: the Python venv with SCons (_tools\py), VS 2022 Build Tools (editor), JDK 17 and the Android SDK / NDK in
# _tools (Android). Each patch is applied once to the tree (a marker file records its hash). Run it in the background:
# a fresh editor build takes ~10-40 min, each Android template ~30-60 min at 4 jobs; incremental builds minutes.
param(
	[string]$Name = "qc3",
	[string]$Patches = "0003",
	[switch]$Editor,
	[switch]$Android,
	[int]$Jobs = 12,
	[int]$AndroidJobs = 4,
	[string]$Seed = "",
	[switch]$NoPatch,
	[switch]$PrepareOnly   # the tree back to stock + the patches, no compile
)
$ErrorActionPreference = "Stop"
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$repo = (Resolve-Path (Join-Path $here "..\..")).Path
if (-not $Editor -and -not $Android) { $Editor = $true; $Android = $true }

function Find-Tools {
	$c = @(); if ($env:GQAV_WORK) { $c += (Join-Path $env:GQAV_WORK "tools") }; $c += (Join-Path $repo "_tools")
	try {
		$common = (& git -C $repo rev-parse --path-format=absolute --git-common-dir 2>$null)
		if ($common) { $c += (Join-Path (Split-Path -Parent $common) "_tools") }
	} catch {}
	foreach ($p in $c) { if (Test-Path (Join-Path $p "py\Scripts\python.exe")) { return (Resolve-Path $p).Path } }
	throw "_tools not found"
}
$tools = Find-Tools
$py = Join-Path $tools "py\Scripts\python.exe"
$srcRoot = Join-Path $tools "godot_src"
$treeRoot = Join-Path $srcRoot $Name
$src = Join-Path $treeRoot "godot-4.7.2-stable"
$out = Join-Path $tools "godot_custom\$Name"
New-Item -ItemType Directory -Force $srcRoot, $treeRoot, $out | Out-Null

# 1. The official source, checked against the release's SHA-512 list; extracted once as the stock reference.
$tar = Join-Path $srcRoot "godot-4.7.2-stable.tar.xz"
$sha512 = "15e23f8423003f5d32da07c34a8651e43af23b050cc0dea2d4fba6944ca445d079edb52b66fdf82b6d5739bba1fe707b9e27b8836b19f09f64f313966160f8fc"
if (-not (Test-Path $tar)) {
	Invoke-WebRequest "https://github.com/godotengine/godot/releases/download/4.7.2-stable/godot-4.7.2-stable.tar.xz" -OutFile $tar
}
if ((Get-FileHash $tar -Algorithm SHA512).Hash.ToLower() -ne $sha512) { throw "source archive SHA-512 mismatch: $tar" }
$stockRoot = Join-Path $srcRoot "stock"
$stock = Join-Path $stockRoot "godot-4.7.2-stable"
if (-not (Test-Path (Join-Path $stock "SConstruct"))) {
	New-Item -ItemType Directory -Force $stockRoot | Out-Null
	tar -xf $tar -C $stockRoot
	if ($LASTEXITCODE -ne 0) { throw "extract failed" }
}

if (-not (Test-Path (Join-Path $src "SConstruct"))) {
	if ($Seed -eq "" -and (Test-Path (Join-Path $srcRoot "qc2\godot-4.7.2-stable\SConstruct"))) { $Seed = Join-Path $srcRoot "qc2" }
	if ($Seed -ne "") {
		Write-Host "seeding $src from $Seed (compiled objects kept)"
		robocopy (Join-Path $Seed "godot-4.7.2-stable") $src /E /NFL /NDL /NJH /NJS /NP /MT:8 | Out-Null
		if ($LASTEXITCODE -ge 8) { throw "seed copy failed" }
		Get-ChildItem $src -Filter ".qc_applied_*" -Force | Remove-Item -Force
	} else {
		tar -xf $tar -C $treeRoot
		if ($LASTEXITCODE -ne 0) { throw "extract failed" }
	}
}

# 2. The source back to stock (a seeded tree carries the earlier build's edits), then the patches (in name order),
#    each applied once.
$applied = @(Get-ChildItem $src -Filter ".qc_applied_*" -Force)
if ($applied.Count -eq 0 -and -not $NoPatch) {
	& $py -I (Join-Path $here "sync_stock.py") $stock $src
	if ($LASTEXITCODE -ne 0) { throw "could not bring $src back to the stock source" }
}
$want = $Patches.Split(",") | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne "" }
$list = Get-ChildItem $here -Filter "*.patch" | Sort-Object Name | Where-Object { $n = $_.Name; ($want | Where-Object { $n.StartsWith($_) }).Count -gt 0 }
if ($NoPatch) { $list = @() }
foreach ($p in $list) {
	$mark = Join-Path $src (".qc_applied_" + $p.BaseName)
	$hash = (Get-FileHash $p.FullName -Algorithm SHA256).Hash
	if ((Test-Path $mark) -and ((Get-Content $mark -Raw).Trim() -eq $hash)) { continue }
	if (Test-Path $mark) { throw "$($p.Name) changed since it was applied: start from a fresh source tree (delete $src)" }
	Push-Location $src
	# The tree lives under _tools in the main checkout, a git repository: from a subdirectory of a repository
	# `git apply` takes the paths as relative to the repository's top and silently skips them (exit 0, nothing
	# changed; memory round 5's first qc3 build). The ceiling keeps git from finding that repository.
	$oldCeil = $env:GIT_CEILING_DIRECTORIES
	$env:GIT_CEILING_DIRECTORIES = (Split-Path -Parent $src)
	try {
		& git apply -p1 --whitespace=nowarn $p.FullName
		if ($LASTEXITCODE -ne 0) { throw "patch failed: $($p.Name)" }
		& git apply -p1 -R --check $p.FullName
		if ($LASTEXITCODE -ne 0) { throw "patch did not land: $($p.Name)" }
	} finally { Pop-Location; $env:GIT_CEILING_DIRECTORIES = $oldCeil }
	Set-Content $mark $hash
	Write-Host "applied $($p.Name)"
}

if ($PrepareOnly) { Write-Host "prepared $src"; exit 0 }

$vc = "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat"; if (-not (Test-Path $vc)) { $vsw = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"; if (Test-Path $vsw) { $vi = & $vsw -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath; if ($vi) { $vc = Join-Path $vi "VC\Auxiliary\Build\vcvars64.bat" } } }   # any VS 2022 edition (release round 1)

# 3. The Windows editor (also what runs the desktop proxy, captures and tests).
if ($Editor) {
	$cmd = "`"$vc`" >nul && cd /d `"$src`" && `"$py`" -m SCons platform=windows target=editor arch=x86_64 d3d12=no accesskit=no -j$Jobs"
	cmd /c $cmd
	if ($LASTEXITCODE -ne 0) { throw "editor build failed" }
	Copy-Item (Join-Path $src "bin\godot.windows.editor.x86_64.exe") (Join-Path $out "Godot_v4.7.2-stable-${Name}_win64.exe") -Force
	Copy-Item (Join-Path $src "bin\godot.windows.editor.x86_64.console.exe") (Join-Path $out "Godot_v4.7.2-stable-${Name}_win64_console.exe") -Force
	# self-contained like _tools\godot: its own editor_data (settings, keystore, SDK paths, export templates) beside it
	$ed = Join-Path $out "editor_data"
	if (-not (Test-Path $ed)) {
		New-Item -ItemType Directory -Force $ed | Out-Null
		foreach ($f in @("editor_settings-4.7.tres", "debug.keystore")) {
			$s = Join-Path $tools "godot\editor_data\$f"
			if (Test-Path $s) { Copy-Item $s $ed }
		}
		$st = Join-Path $tools "godot\editor_data\export_templates"
		if (Test-Path $st) { Copy-Item $st (Join-Path $ed "export_templates") -Recurse }
	}
	if (-not (Test-Path (Join-Path $out "_sc_"))) { New-Item -ItemType File (Join-Path $out "_sc_") | Out-Null }
	Write-Host "editor -> $out"
}

# 4. Android arm64 templates and the Gradle template set (android_source.zip carries the patched godot-lib).
if ($Android) {
	$env:ANDROID_HOME = Join-Path $tools "android-sdk"
	$env:ANDROID_SDK_ROOT = $env:ANDROID_HOME
	$ndk = Get-ChildItem (Join-Path $env:ANDROID_HOME "ndk") | Select-Object -Last 1
	$env:ANDROID_NDK_ROOT = $ndk.FullName
	$jdk = Get-ChildItem $tools -Directory -Filter "jdk-17*" | Select-Object -First 1
	$env:JAVA_HOME = $jdk.FullName
	# (Gradle's lib project looks for the scons command: the venv's)
	$env:Path = (Join-Path $jdk.FullName "bin") + ";" + (Join-Path $tools "py\Scripts") + ";" + $env:Path
	foreach ($t in @("template_debug", "template_release")) {
		& $py -m SCons -C $src platform=android target=$t arch=arm64 "-j$AndroidJobs"
		if ($LASTEXITCODE -ne 0) { throw "android $t build failed" }
	}
	Push-Location (Join-Path $src "platform\android\java")
	try {
		& .\gradlew.bat generateGodotTemplates --no-daemon
		if ($LASTEXITCODE -ne 0) { throw "gradle generateGodotTemplates failed" }
	} finally { Pop-Location }
	$tpl = Join-Path $out "templates"
	New-Item -ItemType Directory -Force $tpl | Out-Null
	foreach ($f in @("android_source.zip", "android_debug.apk", "android_release.apk")) {
		$s = Join-Path $src "bin\$f"
		if (Test-Path $s) { Copy-Item $s $tpl -Force }
	}
	Set-Content (Join-Path $tpl "version.txt") "4.7.2.stable"
	Write-Host "android templates -> $tpl"
}
exit 0
