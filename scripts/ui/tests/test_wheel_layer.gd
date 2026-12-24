extends SceneTree
## Weapon wheel round (11-30): the weapon HUD's panel as a composition layer from a copy of its viewport (the help text's
## treatment), and the wheel's main-thread cost.
##  * synthetic (always): WeaponHud.configure_panel's settings, QC_OLD_WHEEL=1 putting them back, the desktop layer
##    emulation drawing the copy and hiding the eye quad;
##  * the player's game files (skips without gamedata/ui + gamedata/weapons; needs a renderer, not --headless): the
##    player's weapons with the VR panel (Game.is_xr forced), the wheel opened the way the right grip opens it and the
##    stick taken round the segments with pages, once as before (QC_OLD_WHEEL=1: the panel's own viewport in the eye
##    buffer) and once as now (the layer's copy, emulated); at fixed frames the image the headset shows (the panel's
##    viewport / the layer's copy) must be the same (worst channel difference <= TOLERANCE, the help text check's
##    byte-identical copy), and the wheel's main-thread time a frame over the closed HUD must stay under BUDGET_MS.
## Run (window parked off-screen; --fixed-fps keeps the movie's frames on the same display frames in both passes):
##   Godot --path . --position -30000,-30000 --xr-mode off --fixed-fps 72 --script res://scripts/ui/tests/test_wheel_layer.gd

func _initialize() -> void:
	root.add_child.call_deferred((load("res://scripts/ui/tests/wheel_layer_checks.gd") as GDScript).new())
