extends SceneTree
## Pause menu round (11-30): the pause menu (and the scripts' save menu) as a composition layer from a copy of its
## viewport (the help text's treatment), and its main-thread cost while open.
##  * synthetic (always): GameUi.configure_menu_panel's settings, QC_OLD_PAUSE_LAYER=1 putting them back;
##  * the player's game files (skips without gamedata/ui; needs a renderer, not --headless): GameUi built as on the
##    headset (GameUi.force_vr: the VR menu, its backdrop shell), the menu opened, the MAP tab left idle, two tabs to
##    the right, into the column and two rows down, once as before (QC_OLD_PAUSE_LAYER=1: the panel's own viewport in
##    the eye buffer) and once as now (the layer's copy, emulated); at fixed frames the image the headset shows must be
##    the same (worst channel difference <= TOLERANCE), and the open menu's main-thread time a frame over the closed
##    HUD (the MAP tab and a tab left idle) must stay under BUDGET_MS.
## Run (window parked off-screen; --fixed-fps keeps the movies' frames on the same display frames in both passes):
##   Godot --path . --position -30000,-30000 --xr-mode off --fixed-fps 72 --script res://scripts/ui/tests/test_pause_layer.gd

func _initialize() -> void:
	root.add_child.call_deferred((load("res://scripts/ui/tests/pause_layer_checks.gd") as GDScript).new())
