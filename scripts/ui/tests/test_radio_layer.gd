extends SceneTree
## Text layers round (12-01): the radio wheel's panel as a composition layer from a copy of its viewport (the help text's
## and the pause menu's treatment), and the open wheel's main-thread cost.
##  * synthetic (always): GtaAudio.make_wheel_panel's settings (an overlay at the top priority, a layer from a copy,
##    SubViewports out of the per-frame walk), QC_OLD_TEXT_LAYERS=1 putting them back, the phone's and the script
##    screens' copies, the desktop layer emulation drawing the copy and putting it to sleep while the wheel is hidden,
##    the screen fades (GfxPanel3D.set_fade: death, cutscene, loading ...) putting every layered panel back in the eye
##    buffer under the fade and QC_OLD_FADE_LAYERS=1 leaving them up;
##  * the player's game files (skips without gamedata/ui's hud movie or the radio stations; needs a renderer, not
##    --headless): hud.gfx's HUD_RADIO_STATIONS_WHEEL with the game's stations on the VR panel, opened and taken round
##    the stations as the held stick does, then a quick select (the next / previous display), once as before
##    (QC_OLD_TEXT_LAYERS=1: the panel's own viewport in the eye buffer) and once as now (the layer's copy, emulated);
##    at fixed frames the image the headset shows (the panel's viewport / the layer's copy) at rest must be the same,
##    the copy the same as the panel's own image, and the wheel's main-thread time a frame over the closed wheel is
##    reported before and after (and must stay under BUDGET_MS).
## Run (window parked off-screen):
##   Godot --path . --position -30000,-30000 --xr-mode off --fixed-fps 72 --script res://scripts/ui/tests/test_radio_layer.gd

func _initialize() -> void:
	root.add_child.call_deferred((load("res://scripts/ui/tests/radio_layer_checks.gd") as GDScript).new())
