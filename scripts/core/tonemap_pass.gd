## (no class_name: preloaded by its users, so worktree runs need no global class cache rebuild)
extends CompositorEffect
## Perf round (11-05): the tonemap as a pass of its own instead of the eye pass's last subpass, so the eye pass's
## bins hold one colour buffer less (FORMATS "Perf round (11-05)").
##
## Godot 4.7's Mobile renderer draws the eye frame as one render pass whose last subpass tonemaps the 3D colour
## buffer into the swapchain image (render_forward_mobile.cpp `using_subpass_post_process`). Both colour images then
## sit in the tiled GPU's GMEM next to the depth buffer: 4 + 4 + 4 bytes a pixel, both views, which on the Quest 3 is
## 15 bins of 288 x 448 (ovrgpuprofiler traces; frames with a depth reader, which split the pass, run 10 bins of
## 288 x 640). Every draw is set up and its vertices shaded again in every bin it touches (GPU vertex round 11-04), so
## fewer bins is less per-bin work; the price is the colour buffer stored and read back by a separate tonemap pass.
##
## Mobile keeps the subpass unless a compositor effect has a POST_TRANSPARENT callback (`ce_has_post_transparent`):
## this effect is that callback and does nothing. The tonemap is the same shader (tonemap_mobile.glsl) either way.
## On by default on the headset's Normal and High presets since GPU round 3 (11-06; pixel-identical,
## test_perf1105_tonemap; Normal Grove -2.0 ms GPU / +6.4 fps ABBA; soaks: Normal 12 / High 12 cold starts, 0 freezes):
## DEFAULT_ON. `--no-tonemap-pass` (args file too) or QC_TONEMAP_PASS=0 turns it off; `--tonemap-pass` /
## QC_TONEMAP_PASS=1 on for any preset.

func _init() -> void:
	effect_callback_type = CompositorEffect.EFFECT_CALLBACK_TYPE_POST_TRANSPARENT
	access_resolved_color = false
	access_resolved_depth = false
	needs_motion_vectors = false
	needs_normal_roughness = false

## `args`: the command line and the arguments file (quest_environment passes them)
## `preset`: the launch's Quality preset ("" = none known: off unless asked for)
const DEFAULT_ON := ["normal", "high"]

static func wanted(args: PackedStringArray, preset := "") -> bool:
	if OS.has_environment("QC_TONEMAP_PASS"):
		return OS.get_environment("QC_TONEMAP_PASS") == "1"
	if "--no-tonemap-pass" in args:
		return false
	return "--tonemap-pass" in args or preset in DEFAULT_ON

## frames the callback ran (it runs only on the separate post-process path: tests, the proof the pass split)
var calls := 0

func _render_callback(_type: int, _render_data: RenderData) -> void:
	calls += 1
