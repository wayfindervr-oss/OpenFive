# Installs a custom engine's Gradle template (_tools\godot_custom\<Name>\templates\android_source.zip, built by
# build_godot.ps1 -Android) into the project's separate Gradle directory android\build_<Name>, as Godot's "Install Android
# Build Template" does for an export preset with gradle_build/android_source_template set, so the "Quest 3" preset (after
# use_custom_engine.ps1 -On) builds its APK with the patched engine library while android\build keeps the stock
# template. The same stock Godot 4.7.2 editor (_tools\godot) exports either. The release build type is kept debuggable
# (tools\android_release_debuggable.ps1: run-as).
#   powershell -File tools\godot_patches\install_android_template.ps1 [-Name qc3] [-Repo <checkout>]
param(
	[string]$Name = "qc3",
	[string]$Zip = "",   # default: <tools>\godot_custom\<Name>\templates\android_source.zip
	[string]$Repo = ""   # the checkout that exports (default: this one)
)
$ErrorActionPreference = "Stop"
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$repo = if ($Repo -ne "") { $Repo } else { (Resolve-Path (Join-Path $here "..\..")).Path }
if ($Zip -eq "") {
	$tools = if ($env:GQAV_WORK) { Join-Path $env:GQAV_WORK "tools" } else { Join-Path $repo "_tools" }
	$Zip = Join-Path $tools "godot_custom\$Name\templates\android_source.zip"
}
if (-not (Test-Path $Zip)) { throw "no template: $Zip (build it: tools\godot_patches\build_godot.ps1 -Name $Name -Android)" }
# The preset's option must name the zip exactly as here; Godot keys the installed template by "<path> [<md5>]".
$zipPath = (Resolve-Path $Zip).Path.Replace("\", "/")
$md5 = (Get-FileHash $Zip -Algorithm MD5).Hash.ToLower()
$parent = Join-Path $repo "android\build_$Name"
$build = Join-Path $parent "build"
# rd with the \\?\ prefix: Gradle intermediates (shader cache paths) pass the 260-character limit Remove-Item stops at
if (Test-Path $build) { cmd /c "rd /s /q `"\\?\$build`"" }
New-Item -ItemType Directory -Force $build | Out-Null
Set-Content (Join-Path $parent ".build_version") "$zipPath [$md5]" -Encoding ascii
Set-Content (Join-Path $build ".gdignore") "" -Encoding ascii
Expand-Archive -Path $Zip -DestinationPath $build -Force
& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $here "..\android_release_debuggable.ps1") -Gradle (Join-Path $build "build.gradle")
Write-Host "installed $zipPath -> $build"
Write-Host "export preset options: gradle_build/android_source_template=`"$zipPath`", gradle_build/gradle_build_directory=`"res://android/build_$Name`""
