## (no class_name: preloaded by its users, so worktree runs need no global class cache rebuild)
extends CompositorEffect
## Perf round 72 on High (4), track A (no image change): the eye buffers' own colour and depth are not written back
## to memory after the frame.
##
## Godot 4.7's Mobile renderer draws the 3D frame in one render pass (opaque + sky + transparent, then the tonemap
## as a subpass that writes the swapchain image; FORMATS "Perf round 7"). Its intermediate colour buffer and depth
## buffer (RenderSceneBuffersRD "render_buffers" / "color", "depth", and the "color_subsampled" / "depth_subsampled"
## pair Meta's foveation uses) are made without RD's `is_discardable` when MSAA is off (render_scene_buffers_rd.cpp
## configure(): "TODO: Detect when it is safe to use TRANSIENT ..."; only the MSAA buffers are discardable), so every
## render pass ends with STORE_OP_STORE on both: on the Quest's tiled GPU every bin's colour and depth (4 + 4 bytes a
## pixel, both eyes) are copied from tile memory to DRAM although nothing reads them after the tonemap subpass.
##
## A discardable texture gets STORE_OP_DONT_CARE (rendering_device_graph.cpp add_draw_list_end), and the graph turns
## it back into STORE whenever a later command of the frame reads it (_add_store_requirement...: a frame whose depth
## or screen readers split the pass copies the depth after the opaque pass, so the store comes back for that frame
## only). Loads are unaffected: the pass clears both every frame.
##
## This effect runs at PRE_OPAQUE (outside the render pass; Mobile's subpass merging only checks POST_OPAQUE /
## PRE_TRANSPARENT / POST_TRANSPARENT callbacks, so the one-pass frame stays one pass), finds those textures and marks
## them discardable once per texture (they are remade on a resize: the RIDs are tracked). Off: QC_EYE_DISCARD=0 or
## `--no-eye-discard`.

const NAMES: Array[StringName] = [&"color", &"depth", &"color_subsampled", &"depth_subsampled"]
var _done := {}   ## texture RID -> true
var marked := 0   ## textures marked so far (tests, the log line)

func _init() -> void:
	effect_callback_type = CompositorEffect.EFFECT_CALLBACK_TYPE_PRE_OPAQUE
	access_resolved_color = false
	access_resolved_depth = false
	needs_motion_vectors = false
	needs_normal_roughness = false

## `args`: the command line and the arguments file (quest_environment passes them)
static func wanted(args: PackedStringArray) -> bool:
	return OS.get_environment("QC_EYE_DISCARD") != "0" and not "--no-eye-discard" in args

## A Compositor holding one EyeBufferDiscard (for WorldEnvironment.compositor).
static func make_compositor() -> Compositor:
	var c := Compositor.new()
	c.compositor_effects = [(load("res://scripts/core/eye_buffer_discard.gd") as GDScript).new()]
	return c

func _render_callback(_type: int, render_data: RenderData) -> void:
	var rb := render_data.get_render_scene_buffers() as RenderSceneBuffersRD
	if rb == null:
		return
	var rd := RenderingServer.get_rendering_device()
	if rd == null:
		return
	for n in NAMES:
		if not rb.has_texture(&"render_buffers", n):
			continue
		var t := rb.get_texture(&"render_buffers", n)
		if t.is_valid() and not _done.has(t):
			_done[t] = true
			rd.texture_set_discardable(t, true)
			marked += 1
	if _done.size() > 64:
		_done.clear()   # (resizes leave freed RIDs behind; marking again is harmless)
