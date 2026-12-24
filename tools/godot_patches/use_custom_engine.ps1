# The switch between the stock Godot 4.7.2 engine and a custom build (default qc3: patch 0003, VMA blocks given back,
# memory round 5) for the "Quest 3" export preset (export_presets.cfg). The editor that exports stays the same
# (_tools\godot); only the APK's engine library changes, through the preset's Gradle template options:
#   powershell -File tools\godot_patches\use_custom_engine.ps1 -On  [-Name qc3] [-Repo <checkout>]  # android\build_qc3
#   powershell -File tools\godot_patches\use_custom_engine.ps1 -Off [-Repo <checkout>]              # stock template
# then export as usual (tools\build_apk.ps1 -CustomEngine runs -On in its apkbuild checkout). Patch 0003 reads
# project.godot's rendering/rendering_device/vulkan/qc_vma_block_size_mb / qc_vma_free_empty_blocks; on the headset
# user://qc_vma.cfg ("block_mb=256", "free_empty=0": the stock behaviour) overrides them without a new APK.
param(
	[switch]$On,
	[switch]$Off,
	[string]$Name = "qc3",
	[string]$Repo = ""
)
$ErrorActionPreference = "Stop"
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
if ($Repo -eq "") { $Repo = (Resolve-Path (Join-Path $here "..\..")).Path }
if ($On -eq $Off) { throw "say -On or -Off" }
$cfg = Join-Path $Repo "export_presets.cfg"
$text = Get-Content $cfg -Raw
$zip = ""
$dir = ""
if ($On) {
	$tools = if ($env:GQAV_WORK) { Join-Path $env:GQAV_WORK "tools" } else { Join-Path $Repo "_tools" }
	$zipFile = Join-Path $tools "godot_custom\$Name\templates\android_source.zip"
	& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $here "install_android_template.ps1") -Name $Name -Zip $zipFile -Repo $Repo
	if ($LASTEXITCODE -ne 0) { throw "template install failed" }
	$zip = (Resolve-Path $zipFile).Path.Replace("\", "/")
	$dir = "res://android/build_$Name"
}
# the Quest 3 preset's options section is [preset.0.options]
foreach ($kv in @(@("gradle_build/android_source_template", $zip), @("gradle_build/gradle_build_directory", $dir))) {
	$k = [regex]::Escape($kv[0])
	$line = "$($kv[0])=`"$($kv[1])`""
	if ($text -match "(?m)^$k=.*$") {
		$text = [regex]::Replace($text, "(?m)^$k=.*$", $line.Replace('$', '$$'))
	} else {
		$text = $text.Replace("[preset.0.options]`r`n", "[preset.0.options]`r`n$line`r`n").Replace("[preset.0.options]`n", "[preset.0.options]`n$line`n")
	}
}
[IO.File]::WriteAllText($cfg, $text, (New-Object System.Text.UTF8Encoding($false)))   # (no BOM)
Write-Host ("Quest 3 preset in ${Repo}: " + $(if ($On) { "custom engine ($Name), template $zip" } else { "stock engine" }))
