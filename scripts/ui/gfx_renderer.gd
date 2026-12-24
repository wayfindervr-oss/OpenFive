class_name GfxRenderer
extends RefCounted
## Draws a GfxPlayer's display list with RenderingServer canvas items:
## geometry is transformed on the CPU (native PackedVector2Array * Transform2D)
## and batched into triangle arrays per texture; masks (clipDepth / setMask)
## use clip-only canvas groups; SWF blend modes map onto CanvasItemMaterial.
## Rendering happens only when the movie changed (GfxPlayer.dirty).

var parent_item: RID
var _items: Array[RID] = []
var _materials: Dictionary = {}
var _range := PackedInt32Array()
# current batch
var _seg: RID
var _container: RID
var _draw_index := 0
var _pts := PackedVector2Array()
var _cols := PackedColorArray()
var _uvs := PackedVector2Array()
var _tex: Texture2D = null
var _textured := false
var _blend := 0
var _repeat := false   # current segment samples its textures with wrap (SWF repeating bitmap fills)
var _add := Color(0, 0, 0, 0)
var _add_materials: Dictionary = {}
static var _add_shader: Shader
var stats := {"draws": 0, "tris": 0, "items": 0}
var view_rect := Rect2(0, 0, 4096, 4096)   # renderer-space area worth drawing (culling for custom draws)
var render_count := 0                        # bumps on every render (GfxPanel3D refreshes its viewport)
## active rectangular stencil (round 8): renderer-space rects, content is clipped to their union on
## the CPU (empty: no clip)
var _clip_rects: Array[Rect2] = []
var _clipping := false
## CPU round (10-26): the traversal, colour transforms, CPU clip and batching run in GfxRenderNative (the AVM1
## GDExtension, scripts/ui/as/native/src/gfx_render_native.cpp), bit-identical to the GDScript below; text fields and
## custom draws call back here. QC_NATIVE_GFX=0 (or no library for the platform) runs the GDScript renderer.
static var native_gfx := OS.get_environment("QC_NATIVE_GFX") != "0" and ClassDB.class_exists("GfxRenderNative")
var _nat: Object = null

func _init() -> void:
	if native_gfx:
		_nat = ClassDB.instantiate("GfxRenderNative")
		_nat.setup({"GfxSprite": GfxSprite, "GfxShapeInst": GfxShapeInst, "GfxTextField": GfxTextField})
		_nat.bind_owner(self)

func _nat_flags() -> int:
	return (1 if masks_enabled else 0) | (2 if cpu_clip else 0) | (4 if clip_fast else 0) | (8 if rect_snap else 0) \
		| (16 if image_snap else 0)

## QC_GFX_DUAL=1 (checks): every render() also runs the GDScript renderer first and compares its op stream (items,
## segments, groups, triangle batches) with the native one's; a difference prints `[gfx_dual] MISMATCH ...`.
static var dual := OS.get_environment("QC_GFX_DUAL") == "1"
static var dual_stats := {"renders": 0, "mismatches": 0}
var _rec: Array = []
var _recording := false
var _rec_index: Dictionary = {}

## (native callbacks) a GfxCxform for _draw_text / custom draws
func _mk_cx(mul: Color, add: Color) -> GfxCxform:
	var c := GfxCxform.new()
	c.mul = mul
	c.add = add
	return c

func attach(node: CanvasItem) -> void:
	parent_item = node.get_canvas_item()

func free_items() -> void:
	if _nat != null:
		_nat.free_items()
	for r in _items:
		RenderingServer.free_rid(r)
	_items.clear()
	_free_kept()

func _new_item(parent: RID) -> RID:
	var it := RenderingServer.canvas_item_create()
	RenderingServer.canvas_item_set_parent(it, parent)
	RenderingServer.canvas_item_set_draw_index(it, _draw_index)
	_draw_index += 1
	if _recording:
		_rec_index[it] = _items.size()
		_rec.append(["i", _rec_index.get(parent, -1), _draw_index - 1])
	_items.append(it)
	return it

func _flush() -> void:
	if _nat != null:
		_nat.flush()
		return
	var n := _pts.size()
	if n == 0:
		return
	if _range.size() < n:
		var old := _range.size()
		_range.resize(max(n, old * 2))
		for i in range(old, _range.size()):
			_range[i] = i
	var idx := _range.slice(0, n)
	RenderingServer.canvas_item_add_triangle_array(_seg, idx, _pts, _cols,
		_uvs if _textured else PackedVector2Array(), PackedInt32Array(), PackedFloat32Array(),
		_tex.get_rid() if _tex != null else RID())
	if _recording:
		_rec.append(["t", _rec_index.get(_seg, -1), _pts, _cols, _uvs if _textured else PackedVector2Array(),
			(_tex.get_rid() if _tex != null else RID()).get_id()])
	stats["draws"] += 1
	stats["tris"] += n / 3
	_pts = PackedVector2Array()
	_cols = PackedColorArray()
	_uvs = PackedVector2Array()

func _new_segment(blend: int, add := Color(0, 0, 0, 0)) -> void:
	_flush()
	_seg = _new_item(_container)
	_blend = blend
	_add = add
	var mat := _material(blend) if add == Color(0, 0, 0, 0) else _add_material(add)
	if mat.is_valid():
		RenderingServer.canvas_item_set_material(_seg, mat)
	if _repeat:
		RenderingServer.canvas_item_set_default_texture_repeat(_seg, RenderingServer.CANVAS_ITEM_TEXTURE_REPEAT_ENABLED)
	if _recording:
		_rec.append(["m", _items.size() - 1, blend, add, _repeat])

## Colour transforms with offsets on bitmaps (e.g. Colour.Colourise tinting a
## white header bitmap): out = tex * vertex colour (multipliers) + offset.
func _add_material(add: Color) -> RID:
	if not _add_materials.has(add):
		if _add_shader == null:
			_add_shader = Shader.new()
			# COLOR arrives as vertex colour (the multipliers) * texture
			_add_shader.code = "shader_type canvas_item;
uniform vec4 add_color;
" 				+ "void fragment() { COLOR = clamp(COLOR + vec4(add_color.rgb * step(0.0001, COLOR.a), add_color.a), 0.0, 1.0); }
"
		var m := ShaderMaterial.new()
		m.shader = _add_shader
		m.set_shader_parameter("add_color", add)
		_add_materials[add] = m
	return (_add_materials[add] as ShaderMaterial).get_rid()

func _material(blend: int) -> RID:
	var bm := -1
	match blend:
		3:
			bm = CanvasItemMaterial.BLEND_MODE_MUL
		4, 8:
			bm = CanvasItemMaterial.BLEND_MODE_ADD
		9:
			bm = CanvasItemMaterial.BLEND_MODE_SUB
	if bm < 0:
		return RID()
	if not _materials.has(bm):
		var m := CanvasItemMaterial.new()
		m.blend_mode = bm
		_materials[bm] = m
	return (_materials[bm] as CanvasItemMaterial).get_rid()

func _emit(verts: PackedVector2Array, col: Color, tex: Texture2D, uvs: PackedVector2Array, add := Color(0, 0, 0, 0), repeat := false) -> void:
	if _in_text:
		text_verts += verts.size()
	if _nat != null:
		_nat.emit(verts, col, tex, uvs, add, repeat)
		return
	if _clipping:
		var cl := _clip_tris(verts, uvs if tex != null and uvs.size() == verts.size() else PackedVector2Array())
		verts = cl[0]
		uvs = cl[1]
		if verts.is_empty():
			return
	var textured := tex != null
	if not textured:
		add = Color(0, 0, 0, 0)
		repeat = _repeat   # untextured geometry draws the same in either segment
	if add != _add or repeat != _repeat:
		_repeat = repeat
		_new_segment(_blend, add)
	if textured != _textured or tex != _tex:
		_flush()
		_textured = textured
		_tex = tex
	_pts.append_array(verts)
	var c := PackedColorArray()
	c.resize(verts.size())
	c.fill(col)
	_cols.append_array(c)
	if textured:
		if uvs.size() == verts.size():
			_uvs.append_array(uvs)
		else:
			var z := PackedVector2Array()
			z.resize(verts.size())
			_uvs.append_array(z)

## Composites what is drawn inside as one layer at `alpha` (the radar map: the game draws it
## opaque, then blends the result), unlike Flash's per-shape alpha.
func group(alpha: float, body: Callable) -> void:
	if _nat != null:
		_nat.begin_group(alpha)
		body.call()
		_nat.end_group()
		return
	_flush()
	var outer := _container
	var outer_blend := _blend
	var g := _new_item(outer)
	RenderingServer.canvas_item_set_canvas_group_mode(g, RenderingServer.CANVAS_GROUP_MODE_TRANSPARENT)
	RenderingServer.canvas_item_set_modulate(g, Color(1, 1, 1, alpha))
	if _recording:
		_rec.append(["g", _rec_index.get(g, -1), 1, Color(1, 1, 1, alpha).a])
	_container = g
	_new_segment(outer_blend)
	body.call()
	_flush()
	_container = outer
	_new_segment(outer_blend)

## Geometry with per-vertex colours (the vector map), already in renderer space.
func emit_vertex_colored(verts: PackedVector2Array, cols: PackedColorArray) -> void:
	if _nat != null:
		_nat.emit_vertex_colored(verts, cols)
		return
	if verts.is_empty():
		return
	if _add != Color(0, 0, 0, 0):
		_new_segment(_blend)
	if _textured:
		_flush()
		_textured = false
		_tex = null
	_pts.append_array(verts)
	_cols.append_array(cols)

## Engine-side drawing through the same batching (the pause map): body(renderer).
func render_custom(body: Callable) -> void:
	render_count += 1
	if _nat != null:
		_detach_kept()
		_nat.begin(parent_item, pixel_xform, _nat_flags())
		body.call(self)
		_nat.end()
		stats = _nat.get_stats()
		_sweep_kept()
		return
	free_items()
	stats = {"draws": 0, "tris": 0, "items": 0}
	_draw_index = 0
	_container = parent_item
	_tex = null
	_textured = false
	_repeat = false
	_new_segment(0)
	body.call(self)
	_flush()
	stats["items"] = _items.size()

## (measurement, 11-30) the main-thread time of every render and of the text fields drawn in them, all renderers
static var render_us := 0
static var text_us := 0
static var text_n := 0

func render(p: GfxPlayer) -> void:
	render_count += 1
	if _nat != null:
		var t0 := Time.get_ticks_usec()
		if dual:
			_render_dual(p)
		else:
			_render_native(p)
		render_us += Time.get_ticks_usec() - t0
		return
	free_items()
	stats = {"draws": 0, "tris": 0, "items": 0}
	_draw_index = 0
	_container = parent_item
	_tex = null
	_textured = false
	_repeat = false
	_new_segment(0)
	# Scaleform clips a movie to its stage (the movie's viewport)
	if p.clip_to_stage and p.movie_def != null:
		var st := Vector2(p.movie_def.width, p.movie_def.height)
		if p.view_size != Vector2.ZERO:
			st = p.view_size
		RenderingServer.canvas_item_set_custom_rect(parent_item, true, Rect2(Vector2.ZERO, st))
		RenderingServer.canvas_item_set_clip(parent_item, true)
	var base := Transform2D.IDENTITY
	if p.view_size != Vector2.ZERO and p.movie_def != null and p.movie_def.width > 0:
		base = Transform2D.IDENTITY.scaled(Vector2(p.view_size.x / p.movie_def.width, p.view_size.y / p.movie_def.height))
	var keys := p.levels.keys()
	keys.sort()
	for k in keys:
		_draw_sprite(p, p.levels[k], base, GfxCxform.new())
	_flush()
	stats["items"] = _items.size()

func _render_dual(p: GfxPlayer) -> void:
	var nat := _nat
	_nat = null
	_recording = true
	_rec = []
	_rec_index = {}
	render(p)
	render_count -= 1
	_recording = false
	var want := _rec
	_rec = []
	free_items()
	_nat = nat
	_nat.set_record(true)
	var mc := map_cull
	map_cull = false   # (the reference draws every triangle of the visible tiles)
	_render_native(p)
	map_cull = mc
	var got: Array = _nat.take_record()
	_nat.set_record(false)
	dual_check(str(p.name), want, got)

## Compares two op streams (QC_GFX_DUAL); counts and prints the first difference.
static func dual_check(label: String, want: Array, got: Array) -> void:
	dual_stats["renders"] += 1
	if dual_stats["renders"] % 50 == 1:
		print("[gfx_dual] %d renders, %d mismatches" % [dual_stats["renders"], dual_stats["mismatches"]])
	var bad := -1
	if want.size() != got.size():
		bad = mini(want.size(), got.size())
	for i in mini(want.size(), got.size()):
		if want[i] != got[i]:
			bad = i
			break
	if bad >= 0:
		dual_stats["mismatches"] += 1
		if dual_stats["mismatches"] <= 20:
			print("[gfx_dual] MISMATCH %s at op %d of %d / %d: gd %s | native %s" % [label, bad, want.size(), got.size(),
				_rec_str(want[bad] if bad < want.size() else []), _rec_str(got[bad] if bad < got.size() else [])])

static func _rec_str(e: Array) -> String:
	if e.is_empty():
		return "(end)"
	if str(e[0]) != "t":
		return str(e)
	var a: PackedVector2Array = e[2]
	var c: PackedColorArray = e[3]
	return "t item %s verts %d cols %d uvs %d tex %s first %s %s" % [e[1], a.size(), c.size(), (e[4] as PackedVector2Array).size(),
		e[5], a[0] if a.size() > 0 else "-", c[0] if c.size() > 0 else "-"]

## The movie's stage clip of the render in progress (renderer space; empty: the movie draws unclipped, or a custom
## render): the map's triangles wholly outside it grown by MAP_CULL_MARGIN are left out (GfxRenderNative.emit_map_runs).
## QC_MAP_CULL=0: all of every visible tile.
var _stage_clip := Rect2()
const MAP_CULL_MARGIN := 2.0
static var map_cull := OS.get_environment("QC_MAP_CULL") != "0"

func map_cull_rect() -> Rect2:
	return _stage_clip.grow(MAP_CULL_MARGIN) if map_cull and _stage_clip.has_area() else Rect2()

func _render_native(p: GfxPlayer) -> void:
	_detach_kept()
	_nat.begin(parent_item, pixel_xform, _nat_flags())
	_stage_clip = Rect2()
	if p.clip_to_stage and p.movie_def != null:
		var st := Vector2(p.movie_def.width, p.movie_def.height)
		if p.view_size != Vector2.ZERO:
			st = p.view_size
		RenderingServer.canvas_item_set_custom_rect(parent_item, true, Rect2(Vector2.ZERO, st))
		RenderingServer.canvas_item_set_clip(parent_item, true)
		_stage_clip = Rect2(Vector2.ZERO, st)
	var base := Transform2D.IDENTITY
	if p.view_size != Vector2.ZERO and p.movie_def != null and p.movie_def.width > 0:
		base = Transform2D.IDENTITY.scaled(Vector2(p.view_size.x / p.movie_def.width, p.view_size.y / p.movie_def.height))
	var keys := p.levels.keys()
	keys.sort()
	var roots: Array = []
	for k in keys:
		roots.append(p.levels[k])
	_nat.draw_levels(p, roots, base)
	_nat.end()
	_stage_clip = Rect2()
	stats = _nat.get_stats()
	_sweep_kept()

func _draw_obj(p: GfxPlayer, o: GfxDisplayObject, parent_m: Transform2D, parent_cx: GfxCxform) -> void:
	if not o.visible or o.removed:
		return
	if o.is_mask_of != null:
		return  # drawn only as a mask
	var m := parent_m * o.matrix
	var cx := parent_cx if o.cxform.is_identity() else GfxCxform.concat(parent_cx, o.cxform)
	if cx.mul.a <= 0.0 and cx.add.a <= 0.0:
		return
	var blend_changed := o.blend_mode > 1 and o.blend_mode != _blend
	var saved_blend := _blend
	if blend_changed:
		_new_segment(o.blend_mode)
	if o.mask_clip != null and not o.mask_clip.removed:
		_masked(p, o.mask_clip, func() -> void: _draw_content(p, o, m, cx))
	else:
		_draw_content(p, o, m, cx)
	if blend_changed:
		_new_segment(saved_blend)

func _draw_content(p: GfxPlayer, o: GfxDisplayObject, m: Transform2D, cx: GfxCxform) -> void:
	if o is GfxSprite:
		_draw_sprite(p, o, m, cx, true)
	elif o is GfxShapeInst:
		_draw_shape(p, o, m, cx)
	elif o is GfxTextField:
		_draw_text(p, o, m, cx)

func _draw_sprite(p: GfxPlayer, s: GfxSprite, m: Transform2D, cx: GfxCxform, already := false) -> void:
	if not already:
		if not s.visible:
			return
		m = m * s.matrix if not s.is_level_root() else m * s.matrix
		if not s.cxform.is_identity():
			cx = GfxCxform.concat(cx, s.cxform)
	if s.custom_draw.is_valid():
		s.custom_draw.call(self, m, cx)
	if s.graphics != null:
		for d in s.graphics.draws:
			_draw_draw(p, s.def, d, m, cx)
	if s.scale9 != null:
		_draw_sprite_scale9(p, s, m, cx)
		return
	var ch := s.children
	var i := 0
	while i < ch.size():
		var c: GfxDisplayObject = ch[i]
		if c.clip_depth > 0 and c.visible:
			# timeline mask: siblings in (depth, clip_depth]
			var j := i + 1
			var masked: Array = []
			while j < ch.size() and (ch[j] as GfxDisplayObject).depth <= c.clip_depth:
				masked.append(ch[j])
				j += 1
			var mask_obj := c
			_masked_with(p, mask_obj, m, cx, func() -> void:
				for mo in masked:
					_draw_obj(p, mo, m, cx))
			i = j
			continue
		elif c.clip_depth > 0:
			i += 1
			continue
		_draw_obj(p, c, m, cx)
		i += 1

## A dynamic mask (setMask): the mask clip's world transform comes from its own parent chain.
func _masked(p: GfxPlayer, mask: GfxDisplayObject, body: Callable) -> void:
	var mm := mask.parent.world_matrix() if mask.parent != null else Transform2D.IDENTITY
	_masked_with(p, mask, mm, GfxCxform.new(), body)

static var masks_enabled := not OS.has_environment("QC_UI_NOMASK")

func _masked_with(p: GfxPlayer, mask: GfxDisplayObject, parent_m: Transform2D, _cx: GfxCxform, body: Callable) -> void:
	if not masks_enabled:
		body.call()
		return
	# Round 8: a rectilinear mask is a stencil of whole-pixel rectangles; the content under it keeps
	# its own edge antialiasing (the game's STATS bars: the fill's left edge at 1250.25 px leaves
	# column 1250 at 0.77 of the fill colour inside the mask, ui_pause_tabs_02). Godot's clip-only
	# canvas group resolves its children without that coverage, so these masks clip the content's
	# triangles on the CPU instead; other masks keep the canvas group.
	var rects := _mask_rects(mask, parent_m * mask.matrix) if cpu_clip else []
	if not rects.is_empty():
		var outer_rects := _clip_rects
		var outer_clipping := _clipping
		if _clipping:
			var both: Array[Rect2] = []
			for a in outer_rects:
				for b in rects:
					var r: Rect2 = (a as Rect2).intersection(b)
					if r.has_area():
						both.append(r)
			_clip_rects = both
		else:
			var rr: Array[Rect2] = []
			rr.assign(rects)
			_clip_rects = rr
		_clipping = true
		body.call()
		_clip_rects = outer_rects
		_clipping = outer_clipping
		return
	_flush()
	var outer := _container
	var outer_blend := _blend
	var mitem := _new_item(outer)
	RenderingServer.canvas_item_set_canvas_group_mode(mitem, RenderingServer.CANVAS_GROUP_MODE_CLIP_ONLY)
	if _recording:
		_rec.append(["g", _rec_index.get(mitem, -1), 2, 1.0])
	# the mask's own geometry (opaque) goes on the group item itself
	_seg = mitem
	_tex = null
	_textured = false
	var white := GfxCxform.new()
	white.mul = Color(0, 0, 0, 1)
	white.add = Color(1, 1, 1, 0)
	_draw_mask_geometry(p, mask, parent_m * mask.matrix, white)
	_flush()
	_container = mitem
	_new_segment(outer_blend)
	body.call()
	_flush()
	_container = outer
	_new_segment(outer_blend)

func _draw_mask_geometry(p: GfxPlayer, o: GfxDisplayObject, m: Transform2D, cx: GfxCxform) -> void:
	if o is GfxSprite:
		var s: GfxSprite = o
		if s.graphics != null:
			for d in s.graphics.draws:
				_emit(_snap_rect(m * (d as GfxDraw).verts), Color.WHITE, null, PackedVector2Array())
		for c in s.children:
			var co: GfxDisplayObject = c
			if co.clip_depth > 0:
				continue
			_draw_mask_geometry(p, co, m * co.matrix, cx)
	elif o is GfxShapeInst:
		for d in (o as GfxShapeInst).draws:
			_emit(_snap_rect(m * (d as GfxDraw).verts), Color.WHITE, null, PackedVector2Array())
	elif o is GfxTextField:
		var r := (o as GfxTextField).rect
		_emit(_snap_rect(m * PackedVector2Array([r.position, Vector2(r.end.x, r.position.y), r.end, r.position, r.end, Vector2(r.position.x, r.end.y)])), Color.WHITE, null, PackedVector2Array())

static var cpu_clip := OS.get_environment("QC_UI_CPU_CLIP") != "0"

## The mask's geometry as whole-pixel rectangles (renderer space), or [] when it is not a union of
## axis-aligned rectangles (each rectangle tessellated as two right triangles sharing a bounding box).
func _mask_rects(o: GfxDisplayObject, m: Transform2D) -> Array:
	var tris := PackedVector2Array()
	if not _collect_mask_tris(o, m, tris) or tris.is_empty():
		return []
	if absf(pixel_xform.x.y) > 0.0001 or absf(pixel_xform.y.x) > 0.0001:
		return []
	var snapped := _snap_rect(tris)
	if snapped == tris and rect_snap:
		return []   # not rectilinear (the snap left it alone)
	var boxes := {}
	for t in range(0, snapped.size(), 3):
		var r := Rect2(snapped[t], Vector2.ZERO).expand(snapped[t + 1]).expand(snapped[t + 2])
		var k := "%.3f,%.3f,%.3f,%.3f" % [r.position.x, r.position.y, r.size.x, r.size.y]
		boxes[k] = [r, int(boxes.get(k, [r, 0])[1]) + 1]
	var out: Array = []
	for k in boxes:
		if int(boxes[k][1]) % 2 != 0:
			return []   # a lone triangle: not a rectangle
		out.append(boxes[k][0])
	return out

func _collect_mask_tris(o: GfxDisplayObject, m: Transform2D, out: PackedVector2Array) -> bool:
	if o is GfxSprite:
		var s: GfxSprite = o
		if s.graphics != null:
			for d in s.graphics.draws:
				out.append_array(m * (d as GfxDraw).verts)
		for c in s.children:
			var co: GfxDisplayObject = c
			if co.clip_depth > 0:
				continue
			if not _collect_mask_tris(co, m * co.matrix, out):
				return false
		return true
	elif o is GfxShapeInst:
		for d in (o as GfxShapeInst).draws:
			out.append_array(m * (d as GfxDraw).verts)
		return true
	return false   # text field masks keep the canvas group

## Clips triangles (and their uvs) to the union of _clip_rects (disjoint): [verts, uvs].
func _clip_tris(verts: PackedVector2Array, uvs: PackedVector2Array) -> Array:
	var ov := PackedVector2Array()
	var ou := PackedVector2Array()
	var has_uv := uvs.size() == verts.size()
	# frontload round (the radar: 1.9 of its 3.4 ms a frame on the desktop were this loop): a batch whose bounds lie
	# inside one stencil rectangle, clear of every rectangle's top / bottom row edge by more than the snap distance,
	# comes out unchanged (each triangle enclosed, none snapped); one outside every rectangle comes out empty
	var fast := _clip_fast(verts) if clip_fast else -1
	if fast == 1:
		return [verts, uvs if has_uv else PackedVector2Array()]
	if fast == 0:
		return [ov, ou]
	for t in range(0, verts.size() - 2, 3):
		var a := verts[t]
		var b := verts[t + 1]
		var c := verts[t + 2]
		var bb := Rect2(a, Vector2.ZERO).expand(b).expand(c)
		# a rectangle's top / bottom edge within half a pixel of the stencil's row edge goes to that
		# edge: the game's STATS fill (232.375..240.625 px, the mask's own extent) fills rows 232 and
		# 240 completely, while its left edge (1250.25) keeps its coverage (column 1250 at 0.77)
		var rl := (absf(a.x - b.x) < 0.001 or absf(b.x - c.x) < 0.001 or absf(a.x - c.x) < 0.001) \
			and (absf(a.y - b.y) < 0.001 or absf(b.y - c.y) < 0.001 or absf(a.y - c.y) < 0.001)
		for r: Rect2 in _clip_rects:
			if not rl:
				continue
			var hp := 0.5 / maxf(absf(pixel_xform.y.y), 1e-6)
			var vs := [a, b, c]
			for i in 3:
				var v: Vector2 = vs[i]
				if absf(v.y - r.position.y) <= hp:
					v.y = r.position.y
				elif absf(v.y - r.end.y) <= hp:
					v.y = r.end.y
				vs[i] = v
			a = vs[0]; b = vs[1]; c = vs[2]
		bb = Rect2(a, Vector2.ZERO).expand(b).expand(c)
		for r: Rect2 in _clip_rects:
			if not bb.intersects(r):
				continue
			if r.encloses(bb):
				ov.append_array([a, b, c])
				if has_uv:
					ou.append_array([uvs[t], uvs[t + 1], uvs[t + 2]])
				continue
			# Sutherland-Hodgman against the rectangle's four edges
			var poly := [[a, uvs[t] if has_uv else Vector2.ZERO], [b, uvs[t + 1] if has_uv else Vector2.ZERO],
				[c, uvs[t + 2] if has_uv else Vector2.ZERO]]
			for e in 4:
				if poly.size() < 3:
					break
				var res := []
				for i in poly.size():
					var p0: Array = poly[i]
					var p1: Array = poly[(i + 1) % poly.size()]
					var d0 := _edge_dist(e, p0[0], r)
					var d1 := _edge_dist(e, p1[0], r)
					if d0 >= 0.0:
						res.append(p0)
					if (d0 >= 0.0) != (d1 >= 0.0):
						var f := d0 / (d0 - d1)
						res.append([(p0[0] as Vector2).lerp(p1[0], f), (p0[1] as Vector2).lerp(p1[1], f)])
				poly = res
			if poly.size() < 3:
				continue
			for i in range(1, poly.size() - 1):
				ov.append_array([poly[0][0], poly[i][0], poly[i + 1][0]])
				if has_uv:
					ou.append_array([poly[0][1], poly[i][1], poly[i + 1][1]])
	return [ov, ou]

## QC_UI_CLIP_FAST=0: every batch clipped triangle by triangle (before the frontload round)
static var clip_fast := OS.get_environment("QC_UI_CLIP_FAST") != "0" and FrameProbe.frontload

## 1: every triangle of `verts` is kept as it is; 0: none is; -1: clip them one by one.
func _clip_fast(verts: PackedVector2Array) -> int:
	if verts.size() < 3 or verts.size() % 3 != 0:
		return -1
	var lo := verts[0]
	var hi := verts[0]
	for v in verts:
		lo = lo.min(v)
		hi = hi.max(v)
	var bb := Rect2(lo, hi - lo)
	var hp := 0.5 / maxf(absf(pixel_xform.y.y), 1e-6)
	var inside := false
	var touches := 0
	for r: Rect2 in _clip_rects:
		# (a row edge within the snap distance of the bounds' rows: a vertex may snap)
		if (r.position.y >= lo.y - hp - 0.001 and r.position.y <= hi.y + hp + 0.001) 				or (r.end.y >= lo.y - hp - 0.001 and r.end.y <= hi.y + hp + 0.001):
			return -1
		if r.encloses(bb):
			inside = true
		if bb.intersects(r) or r.grow(0.001).intersects(bb, true):
			touches += 1
	if inside and touches == 1:
		return 1   # (one rectangle only: a triangle the slow path keeps once)
	if touches == 0:
		return 0
	return -1

static func _edge_dist(e: int, p: Vector2, r: Rect2) -> float:
	match e:
		0: return p.x - r.position.x
		1: return r.end.x - p.x
		2: return p.y - r.position.y
		_: return r.end.y - p.y

## Masks are stencils (round 7): GFx clips with the stencil buffer, which has no antialiasing: a
## pixel is inside when its centre is. The STATS bar segments are a fill under a five-rectangle mask
## and show hard edges on the references (rows 232..240 full, gaps exactly 3 px), while plain shapes
## keep their edge antialiasing (the selected row on ui_pause_audio_19: rows 331 and 365 partly
## covered, as our MSAA draws them). Rectilinear mask geometry (unions of axis-aligned rectangles)
## gets its edges on the pixel-centre rule; QC_RECT_SNAP=0 turns it off.
static var rect_snap := OS.get_environment("QC_RECT_SNAP") != "0"

func _snap_rect(v: PackedVector2Array) -> PackedVector2Array:
	if not rect_snap or v.size() < 3 or v.size() % 3 != 0 or v.size() > 600:
		return v
	if absf(pixel_xform.x.y) > 0.0001 or absf(pixel_xform.y.x) > 0.0001:
		return v
	var px := pixel_xform * v
	# rectilinear only: every triangle is a right triangle with axis-aligned legs (a tessellated
	# rectangle or union of rectangles); curves and slants stay antialiased
	for t in range(0, px.size(), 3):
		var a := px[t]
		var b := px[t + 1]
		var c := px[t + 2]
		var sx := absf(a.x - b.x) < 0.001 or absf(b.x - c.x) < 0.001 or absf(a.x - c.x) < 0.001
		var sy := absf(a.y - b.y) < 0.001 or absf(b.y - c.y) < 0.001 or absf(a.y - c.y) < 0.001
		if not (sx and sy):
			return v
		# a sliver thinner than a pixel would round away
		var w := maxf(maxf(a.x, b.x), c.x) - minf(minf(a.x, b.x), c.x)
		var h := maxf(maxf(a.y, b.y), c.y) - minf(minf(a.y, b.y), c.y)
		if w < 1.0 or h < 1.0:
			return v
	# filled by pixel centre (top-left rule): an edge at x covers from ceil(x - 0.5). Fitted on the
	# STATS bars of ui_pause_tabs_02 (content at whole pixels): rows 232..240, 307..314, 381..388 and
	# segment columns 1250..1290, 1294..1334 from 232.375..240.625 (and so on) and 1250.25..1291.5
	for i in px.size():
		px[i] = Vector2(ceilf(px[i].x - 0.5), ceilf(px[i].y - 0.5))
	return pixel_xform.affine_inverse() * px

func _draw_draw(p: GfxPlayer, def: GfxMovieDef, d: GfxDraw, m: Transform2D, cx: GfxCxform) -> void:
	if d.kind == GfxDraw.Kind.SOLID:
		var col := cx.apply(d.color)
		if col.a <= 0.0:
			return
		_emit(m * d.verts, col, null, PackedVector2Array())
	else:
		var tex := p.resolve_draw_texture(def, d) if def != null else d.texture
		var col2 := Color(cx.mul.r, cx.mul.g, cx.mul.b, cx.mul.a)
		if tex == null:
			return
		var v := m * d.verts
		if d.snap:
			v = _snap_image(v)
		_emit(v, col2, tex, d.uvs, cx.add, d.repeat)

## A loaded image scaled to a fractional size lands on whole pixels, corner and size rounded (round 9).
## The header picture (63.26 x 62.89 px at 1415.50, 88.16 in our layout) is the black square
## 1416..1478 x 88..150 on every reference, with no partly covered edge column or row; ours left a
## faint lighter line along its top row and right column (the critic's "1 px light border").
static var image_snap := OS.get_environment("QC_IMAGE_SNAP") != "0"

func _snap_image(v: PackedVector2Array) -> PackedVector2Array:
	if not image_snap or v.size() != 6:
		return v
	if absf(pixel_xform.x.y) > 0.0001 or absf(pixel_xform.y.x) > 0.0001:
		return v
	var px := pixel_xform * v
	var r := Rect2(px[0], Vector2.ZERO)
	for q in px:
		r = r.expand(q)
	if absf(m_rot(v)) > 0.0001 or r.size.x < 1.0 or r.size.y < 1.0:
		return v
	# a picture already drawn at whole-pixel size stays where it is: the Gamepad page's controller
	# (352 x 352 px at 906.5, 193.9) matches ui_pause_settings_04 unsnapped (crop MAE 3.7, moved to
	# 907, 194: 7.7)
	if absf(r.size.x - roundf(r.size.x)) < 0.01 and absf(r.size.y - roundf(r.size.y)) < 0.01:
		return v
	# half up (1415.495 is 1415.5 in single precision)
	var o := Vector2(floorf(r.position.x + 0.51), floorf(r.position.y + 0.51))
	var s := Vector2(roundf(r.size.x), roundf(r.size.y))
	for i in px.size():
		px[i] = o + (px[i] - r.position) / r.size * s
	return pixel_xform.affine_inverse() * px

## Non-zero when the quad is not axis-aligned (its first edge is slanted).
static func m_rot(v: PackedVector2Array) -> float:
	var e := v[1] - v[0]
	return minf(absf(e.x), absf(e.y))

func _draw_shape(p: GfxPlayer, s: GfxShapeInst, m: Transform2D, cx: GfxCxform) -> void:
	var draws := s.draws
	if s.kind == "morph" and s.ratio > 32767 and not s.draws_end.is_empty():
		draws = s.draws_end
	if s.scale9 != null and s.kind == "shape":
		_draw_scale9(p, s, m, cx)
		return
	for d in draws:
		_draw_draw(p, s.def, d, m, cx)
	if not s.glyphs.is_empty():
		for g in s.glyphs:
			var font: GfxFont = g[0]
			if font == null:
				continue
			var gl: Variant = font.glyphs.get(int(g[4]))
			if gl == null:
				continue
			var sc: float = float(g[1]) / font.em
			var tm: Transform2D = g[5]
			var gx := Transform2D(Vector2(sc, 0), Vector2(0, sc), Vector2.ZERO)
			var pos: Vector2 = g[3]
			var full := m * Transform2D(tm.x, tm.y, pos) * gx
			_emit(full * (gl[1] as PackedVector2Array), cx.apply(g[2]), null, PackedVector2Array())

## 9-slice: the grid rect stays unscaled at the corners (DefineScalingGrid).
func _draw_scale9(p: GfxPlayer, s: GfxShapeInst, m: Transform2D, cx: GfxCxform) -> void:
	_scale9_draws(p, s.def, s.draws, Transform2D.IDENTITY, s.scale9, s.rect, m, cx)

## A scaling grid on a sprite slices its child shapes in the sprite's own space.
func _draw_sprite_scale9(p: GfxPlayer, s: GfxSprite, m: Transform2D, cx: GfxCxform) -> void:
	var b := Rect2()
	var first := true
	for c in s.children:
		var o: GfxDisplayObject = c
		if o is GfxShapeInst and o.visible:
			var r: Rect2 = o.matrix * (o as GfxShapeInst).rect
			b = r if first else b.merge(r)
			first = false
	for c in s.children:
		var o: GfxDisplayObject = c
		if not o.visible:
			continue
		if o is GfxShapeInst and (o as GfxShapeInst).kind == "shape":
			var ocx := cx if o.cxform.is_identity() else GfxCxform.concat(cx, o.cxform)
			_scale9_draws(p, o.def, (o as GfxShapeInst).draws, o.matrix, s.scale9, b, m, ocx)
		else:
			_draw_obj(p, o, m, cx)

func _scale9_draws(p: GfxPlayer, def: GfxMovieDef, draws: Array, local: Transform2D, g: Rect2, b: Rect2, m: Transform2D, cx: GfxCxform) -> void:
	var sx := Vector2(m.x.x, m.x.y).length()
	var sy := Vector2(m.y.x, m.y.y).length()
	if sx <= 0.0 or sy <= 0.0:
		return
	# map local x: [b.x, g.x] keeps 1/sx scale, [g.end, b.end] too, middle stretches
	var lx0 := g.position.x - b.position.x
	var lx1 := b.end.x - g.end.x
	var ly0 := g.position.y - b.position.y
	var ly1 := b.end.y - g.end.y
	var tw := b.size.x * sx
	var th := b.size.y * sy
	var mid_w := maxf(tw - lx0 - lx1, 0.0)
	var mid_h := maxf(th - ly0 - ly1, 0.0)
	var unscaled := Transform2D(m.x / sx, m.y / sy, m.origin)
	for d in draws:
		var dd: GfxDraw = d
		var v := local * dd.verts
		for i in v.size():
			var q := v[i]
			var x := q.x - b.position.x
			var y := q.y - b.position.y
			if x <= lx0:
				pass
			elif x >= b.size.x - lx1:
				x = lx0 + mid_w + (x - (b.size.x - lx1))
			else:
				x = lx0 + (x - lx0) * (mid_w / maxf(b.size.x - lx0 - lx1, 0.001))
			if y <= ly0:
				pass
			elif y >= b.size.y - ly1:
				y = ly0 + mid_h + (y - (b.size.y - ly1))
			else:
				y = ly0 + (y - ly0) * (mid_h / maxf(b.size.y - ly0 - ly1, 0.001))
			v[i] = Vector2(x + b.position.x * sx, y + b.position.y * sy)
		if dd.kind == GfxDraw.Kind.SOLID:
			_emit(unscaled * v, cx.apply(dd.color), null, PackedVector2Array())
		else:
			var tex := p.resolve_draw_texture(def, dd)
			if tex != null:
				_emit(unscaled * v, Color(cx.mul.r, cx.mul.g, cx.mul.b, cx.mul.a), tex, dd.uvs, cx.add, dd.repeat)

## Renderer space -> screen pixels (the owner's canvas transform, set on render): text snaps to it.
var pixel_xform := Transform2D.IDENTITY
## Text baseline placement on the pixel grid. GFx draws unrotated text from its glyph cache at
## whole-pixel positions; measured on the pause menu (round 5: the SETTINGS tab label on
## ui_pause_settings_03, the selected "Audio" row on ui_pause_settings_07), our unsnapped glyphs sat
## 1.06 / 1.43 px higher than the game's, with the baseline rounded up to the next pixel both
## were 0.72 px high: the game's baseline is ceil(y) + 0.72 px (its hinted glyphs then end on
## whole pixels; ours keep their outline's fractional cap height). Mode "round", "floor", "ceil"
## or "none" (QC_TEXT_SNAP) and the extra offset in px (QC_TEXT_SNAP_DY) for measurements.
## Round 7 (unsharpened references, every text line of 9 states measured: 60 settings / audio /
## graphics rows, tab labels, Gamepad callouts, header details, title, instructional labels): with
## the vertical centring fixed (GfxTextField: without the last line's leading) and the content movie
## on whole pixels (GfxPauseMenu) the game's baseline is floor(y + 0.45) on every field: the rows'
## eleven baseline fractions pin the bias to 0.37..0.49, the header / title / instructional labels to
## 0.30..0.62. "floor" mode adds the bias before flooring.
static var text_snap := OS.get_environment("QC_TEXT_SNAP") if OS.has_environment("QC_TEXT_SNAP") else "floor"
## round 8 whole-pixel alignment width (QC_TEXT_ALIGN_FLOOR=0 off)
static var text_align_floor := OS.get_environment("QC_TEXT_ALIGN_FLOOR") != "0"
static var text_snap_dy := float(OS.get_environment("QC_TEXT_SNAP_DY")) if OS.has_environment("QC_TEXT_SNAP_DY") else 0.45

func _snap_text(t: GfxTextField, m: Transform2D) -> Transform2D:
	if text_snap == "none" and text_snap_dy == 0.0:
		return m
	var full := pixel_xform * m
	# axis-aligned only (no rotation / skew)
	if absf(full.x.y) > 0.001 or absf(full.y.x) > 0.001:
		return m
	var s := full * t.first_baseline
	# Round 8: GFx aligns a line with its width in whole pixels (floored): right-aligned lines
	# start frac(width) px further right. Measured on ui_pause_settings_04: "On Foot (Third Person)"
	# (186.71 px) and "On" (23.95) were 1 px left of the game, "Free Aim" (73.46) and "Off" (24.58)
	# on it; centred lines (below) carry a small constant instead.
	var adj := 0.0
	if text_align_floor and not t.lines.is_empty():
		var ln: Dictionary = t.lines[0]
		var w_px: float = (float(ln["w"]) + float(ln["lm"]) + float(ln["rm"]) + float(ln["ind"])) * t.font_scale * absf(full.x.x)
		match str(ln["align"]):
			"right":
				adj = w_px - floorf(w_px)
			"center":
				# not half that: MAP (364.31 px), STATS (755.38) and ON FOOT (1041.25) stay on round(x),
				# ONLINE (1347.40) goes up, GAME (1154.92) and BRIEF (557.57) as round(x): the six
				# centred labels of ui_pause_settings_04 pin a constant 0.097..0.117 px
				adj = 0.11
	s.x += adj
	if hint_dump:
		print("SNAPX|%s|%.3f|%.3f|%s|%.3f" % [t.get_text().substr(0, 40).replace("\n", " "), s.x, s.y,
			t.lines[0]["align"] if not t.lines.is_empty() else "", t.text_width])
	var d := Vector2.ZERO
	match text_snap:
		"round":
			d = Vector2(roundf(s.x), roundf(s.y)) - s
			d.y += text_snap_dy
		"floor":
			# the bias goes in before flooring: the baseline lands on a pixel edge
			d = Vector2(roundf(s.x), floorf(s.y + text_snap_dy)) - s
		"ceil":
			d = Vector2(roundf(s.x), ceilf(s.y)) - s
			d.y += text_snap_dy
		_:
			d.y += text_snap_dy
	d.x += adj
	# back into renderer space (m.origin lives there)
	m.origin += pixel_xform.affine_inverse().basis_xform(d)
	return m

## Vertical hinting (round 6, unsharpened references): GFx rasterises glyphs into its cache at the
## pixel size with the outlines' horizontal edges on the pixel grid: the game's "Browse" 'B' covers
## rows 952..963 of ui_pause_settings_03 at full intensity (cap 12 px, crisp top and bottom), ours
## spread a fractional 11.7 px cap over two partial rows. Per line, the glyphs are scaled about the
## baseline so that their ink height above it is a whole number of pixels, and the baseline itself
## goes to the nearest pixel edge (with the snap above: ceil(y) + 1). QC_TEXT_HINT=0 turns it off.
static var text_hint := OS.get_environment("QC_TEXT_HINT") != "0"
## debug: print every hinted line on the next render (capture scripts, QC_HINT_DEBUG)
static var hint_dump := false

func _hinted_batches(t: GfxTextField, m: Transform2D) -> Dictionary:
	if not text_hint or t.line_baselines.is_empty() or t.glyph_batches.is_empty():
		return t.glyph_batches
	var full := pixel_xform * m
	if absf(full.x.y) > 0.001 or absf(full.y.x) > 0.001 or full.y.y <= 0.0:
		return t.glyph_batches
	var sy := full.y.y
	var oy := full.origin.y
	var key := [t.layout_serial, snappedf(sy, 0.0001), snappedf(fposmod(oy, 1.0), 0.001)]
	if t.has_meta("_hint") and not hint_dump:
		var cached: Array = t.get_meta("_hint")
		if cached[0] == key:
			return cached[1]
	var bl := t.line_baselines
	var n := bl.size()
	# line of a vertex: the first whose baseline is below it, allowing a descender zone of 0.3 of
	# the line pitch
	var zone := PackedFloat32Array()
	zone.resize(n)
	for i in n:
		zone[i] = bl[i] + (0.3 * (bl[i + 1] - bl[i]) if i + 1 < n else 1e9)
	var h := PackedFloat32Array()
	h.resize(n)
	for col in t.glyph_batches:
		for v in (t.glyph_batches[col] as PackedVector2Array):
			var i := 0
			while i < n - 1 and v.y > zone[i]:
				i += 1
			h[i] = maxf(h[i], bl[i] - v.y)
	# Round 7: the glyph cache rasterises at a whole-pixel font size (header 18 units = 24.6 px -> 25:
	# "TREVOR" 16.25 px caps show 17 rows; tab labels 17.8 -> 18: 12.4 -> 13 rows; the Gamepad
	# callouts 17.4 -> 17: 12.4 -> 12 rows; rows 17.9 -> 18 and the title 49.2 -> 49 unchanged).
	# An exact half (the instructional labels, 12 units = 16.5 px) keeps its size: "Browse" 11.5 and
	# "Back" 12.3 px both show 12 rows there.
	var font_px := t.first_fmt().size * t.font_scale * sy
	var size_snap := 1.0
	if font_px > 1.0 and absf(fposmod(font_px, 1.0) - 0.5) > 0.02:
		size_snap = roundf(font_px) / font_px
	var bint := PackedFloat32Array()
	var fac := PackedFloat32Array()
	bint.resize(n)
	fac.resize(n)
	for i in n:
		var b_px := oy + sy * bl[i]
		# every line on the snap's rule (line 0 is already on a pixel edge)
		bint[i] = floorf(b_px + text_snap_dy) if text_snap == "floor" else roundf(b_px)
		var h_px := h[i] * sy
		fac[i] = maxf(roundf(h_px * size_snap), 1.0) / h_px if h_px > 0.5 else 1.0
		if hint_dump:
			var xa := INF
			var xb := -INF
			var cols := []
			for col in t.glyph_batches:
				cols.append((col as Color).to_html(false))
				for v: Vector2 in (t.glyph_batches[col] as PackedVector2Array):
					var i2 := 0
					while i2 < n - 1 and v.y > zone[i2]:
						i2 += 1
					if i2 == i:
						var px: Vector2 = full * v
						xa = minf(xa, px.x)
						xb = maxf(xb, px.x)
			var asc_px: float = float(t.lines[i]["asc"]) * t.font_scale * sy if i < t.lines.size() else 0.0
			print("HINT|%s|%d|%.3f|%.3f|%.2f|%.2f|%.4f|%s|%.3f|%.3f|%s|%.2f" % [t.get_text().substr(0, 40).replace("\n", " "), i, b_px, h_px, xa, xb, sy, ",".join(cols),
				asc_px, oy + sy * t.rect.position.y, t.vertical_align, t.first_fmt().size * t.font_scale])
			if i < t.lines.size():
				print("HINTX|%s|rect_h %.3f|asc %.3f|desc %.3f|lead %.3f|text_h %.3f|auto %s|k %.3f|tas %s|ww %s|ml %s|html %s|al %s|rect %.2f,%.2f %.2fx%.2f|tw %.3f|var %s|sel %s|bd %s" % [t.get_text().substr(0, 20), t.rect.size.y, float(t.lines[i]["asc"]), float(t.lines[i]["desc"]), float(t.lines[i]["lead"]), t.text_height, t.auto_size, t.font_scale,
					t.text_auto_size, t.word_wrap, t.multiline, t.html, t.lines[i]["align"], t.rect.position.x, t.rect.position.y, t.rect.size.x, t.rect.size.y, t.text_width, t.variable, t.selectable, t.border])
	var out := {}
	for col in t.glyph_batches:
		var src: PackedVector2Array = t.glyph_batches[col]
		var dst := PackedVector2Array()
		dst.resize(src.size())
		for k in src.size():
			var v := src[k]
			var i := 0
			while i < n - 1 and v.y > zone[i]:
				i += 1
			var b_px := oy + sy * bl[i]
			var py := bint[i] - (b_px - (oy + sy * v.y)) * fac[i]
			dst[k] = Vector2(v.x, (py - oy) / sy)
		out[col] = dst
	t.set_meta("_hint", [key, out])
	return out

static var text_verts := 0   ## (measurement) vertices the text fields emitted
var _in_text := false

func _draw_text(p: GfxPlayer, t: GfxTextField, m: Transform2D, cx: GfxCxform) -> void:
	var t0 := Time.get_ticks_usec()
	_in_text = true
	_draw_text_body(p, t, m, cx)
	_in_text = false
	text_us += Time.get_ticks_usec() - t0
	text_n += 1

## Weapon wheel / pause menu round (11-30): a filtered text field's draw (the hud's glowing labels and digits: 8 or 16
## copies of every glyph) is kept and drawn again as it was while nothing it is drawn from changed: its layout (serial),
## its transform after the pixel snap, the colour transform, the pixel transform, its box, background, border, filters
## and images. The filter's copies go out as one emit per filter (one colour: the same vertices one after another, in
## the order they went out before), so the batch receives the same triangles in the same order and colours.
## QC_OLD_TEXT_EMIT=1 (and either round's own switch, QC_OLD_WHEEL=1 / QC_OLD_PAUSE_LAYER=1): every field built again on
## every render, one emit per copy and glyph colour (before).
static var text_cache := OS.get_environment("QC_OLD_TEXT_EMIT") != "1" and OS.get_environment("QC_OLD_WHEEL") != "1" \
	and OS.get_environment("QC_OLD_PAUSE_LAYER") != "1"
static var text_cache_hits := 0      ## (checks) fields drawn from their kept emits
static var text_cache_builds := 0    ## (checks) fields built and kept

func _draw_text_body(p: GfxPlayer, t: GfxTextField, m: Transform2D, cx: GfxCxform) -> void:
	t._layout()
	if text_cache and not t.filters.is_empty() and not hint_dump and t.images.is_empty() and _can_keep():
		var slot: RID = _nat.retain_slot()
		if slot.is_valid():
			_keep_draw(t, m, cx, slot)
			return
	m = _snap_text(t, m)
	if not text_cache or t.filters.is_empty() or hint_dump:
		_draw_text_ops(t, m, cx, null)
		return
	var key := [t.layout_serial, m, cx.mul, cx.add, pixel_xform, t.rect, t.background, t.background_color, t.border,
		t.border_color, t.filters, t.images]
	if t.has_meta(&"_qc_emit"):
		var kept: Array = t.get_meta(&"_qc_emit")
		if kept[0] == key:
			text_cache_hits += 1
			for op in kept[1]:
				_emit(op[0], op[1], op[2], op[3], op[4])
			return
	var ops: Array = []
	_draw_text_ops(t, m, cx, ops)
	t.set_meta(&"_qc_emit", [key, ops])
	text_cache_builds += 1
	for op in ops:
		_emit(op[0], op[1], op[2], op[3], op[4])

## Weapon wheel / pause menu round (11-30): kept text fields. With the native renderer's retain_slot (a place in the
## draw order between two batches, GfxRenderNative), a filtered field with no images is drawn by a canvas item of its own
## that is kept across renders: built from the same emits (the same triangles in the same order, per-vertex colours in
## one triangle array) and rebuilt only when its key changes, then put in its slot under the render's empty slot item
## on every render. A render now re-sends only the movie's other geometry; the kept glyphs (the hud's 8- and 16-copy
## glows: most of its triangles) stay in the rendering server. Where the slot is refused (a rectilinear mask's CPU clip,
## a blend mode) or the library has no retain_slot (an older build), the field is emitted into the batch as before.
## QC_OLD_TEXT_KEEP=1 (or QC_OLD_TEXT_EMIT=1, QC_OLD_WHEEL=1, QC_OLD_PAUSE_LAYER=1): every field into the batch.
static var text_keep := text_cache and OS.get_environment("QC_OLD_TEXT_KEEP") != "1"
static var text_kept_hits := 0     ## (checks) kept fields put in their slot unchanged
static var text_kept_builds := 0   ## (checks) kept fields built or rebuilt
const KEEP_UNUSED_RENDERS := 120    ## a kept field not drawn in this many renders gives its item back
var _keep_ok := -1
var _kept: Dictionary = {}          ## text field instance id -> its kept item and what it was drawn from (_keep_same)
var _kept_serial := 0
var _kept_attached: Array = []      ## items parented in the last render

func _can_keep() -> bool:
	if _keep_ok < 0:
		_keep_ok = 1 if text_keep and _nat != null and not dual and _nat.has_method(&"retain_slot") else 0
	return _keep_ok == 1

## A kept field: [item, last render serial, WeakRef, vertex count, layout serial, the transform it was drawn at (before
## the pixel snap, which follows from it, the layout and the pixel transform), pixel transform, colour multiply, colour
## add, box, background, background colour, border, border colour, filters]. Compared field by field: no key is built
## on a field that has not changed.
func _keep_same(k: Array, t: GfxTextField, m: Transform2D, cx: GfxCxform) -> bool:
	return int(k[4]) == t.layout_serial and k[5] == m and k[6] == pixel_xform and k[7] == cx.mul and k[8] == cx.add \
		and k[9] == t.rect and k[10] == t.background and k[12] == t.border and k[11] == t.background_color \
		and k[13] == t.border_color and (is_same(k[14], t.filters) or k[14] == t.filters)

func _keep_draw(t: GfxTextField, m: Transform2D, cx: GfxCxform, slot: RID) -> void:
	var id := t.get_instance_id()
	var k: Array = _kept.get(id, [])
	var rs := RenderingServer
	if k.is_empty() or not _keep_same(k, t, m, cx):
		var item: RID = k[0] if not k.is_empty() else rs.canvas_item_create()
		rs.canvas_item_clear(item)
		var ops: Array = []
		_draw_text_ops(t, _snap_text(t, m), cx, ops)
		var pts := PackedVector2Array()
		var cols := PackedColorArray()
		for op in ops:
			var v: PackedVector2Array = op[0]
			var c := PackedColorArray()
			c.resize(v.size())
			c.fill(op[1])
			pts.append_array(v)
			cols.append_array(c)
		if not pts.is_empty():
			if _range.size() < pts.size():
				var old := _range.size()
				_range.resize(maxi(pts.size(), old * 2))
				for i in range(old, _range.size()):
					_range[i] = i
			rs.canvas_item_add_triangle_array(item, _range.slice(0, pts.size()), pts, cols)
		k = [item, _kept_serial, weakref(t), pts.size(), t.layout_serial, m, pixel_xform, cx.mul, cx.add, t.rect,
			t.background, t.background_color, t.border, t.border_color, t.filters]
		_kept[id] = k
		text_kept_builds += 1
	else:
		text_kept_hits += 1
		k[1] = _kept_serial
	text_verts += int(k[3])
	# consecutive kept fields with nothing drawn between them share a slot (the native renderer hands the same one
	# back): their order among its children is their draw index
	if slot == _slot_last:
		_slot_child += 1
	else:
		_slot_last = slot
		_slot_child = 0
	rs.canvas_item_set_parent(k[0], slot)
	rs.canvas_item_set_draw_index(k[0], _slot_child)
	_kept_attached.append(k[0])

var _slot_last := RID()
var _slot_child := 0

## Before a render frees its items (the slots among them): every kept item out of its slot.
func _detach_kept() -> void:
	_kept_serial += 1
	_slot_last = RID()
	for item in _kept_attached:
		RenderingServer.canvas_item_set_parent(item, RID())
	_kept_attached.clear()

## After a render: the kept items of fields gone, or not drawn for KEEP_UNUSED_RENDERS renders, are freed.
func _sweep_kept() -> void:
	if _kept.is_empty() or _kept_serial % 30 != 0:
		return
	for id in _kept.keys():
		var k: Array = _kept[id]
		if (k[2] as WeakRef).get_ref() == null or _kept_serial - int(k[1]) > KEEP_UNUSED_RENDERS:
			_kept_attached.erase(k[0])
			RenderingServer.free_rid(k[0])
			_kept.erase(id)

func _free_kept() -> void:
	for k in _kept.values():
		RenderingServer.free_rid((k as Array)[0])
	_kept.clear()
	_kept_attached.clear()

## The text field's emits: straight out (`ops` null: as before 11-30), or into `ops` ([verts, colour, texture, uvs, add]
## each) with a filter's copies joined into one.
func _op(ops: Variant, verts: PackedVector2Array, col: Color, tex: Texture2D, uvs: PackedVector2Array, add := Color(0, 0, 0, 0)) -> void:
	if ops == null:
		_emit(verts, col, tex, uvs, add)
	else:
		(ops as Array).append([verts, col, tex, uvs, add])

func _draw_text_ops(t: GfxTextField, m: Transform2D, cx: GfxCxform, ops: Variant) -> void:
	var r := t.rect
	if t.background:
		_op(ops, m * PackedVector2Array([r.position, Vector2(r.end.x, r.position.y), r.end, r.position, r.end, Vector2(r.position.x, r.end.y)]),
			cx.apply(t.background_color), null, PackedVector2Array())
	if t.border:
		var bc := cx.apply(t.border_color)
		for e in [[r.position, Vector2(r.end.x, r.position.y)], [Vector2(r.end.x, r.position.y), r.end],
				[r.end, Vector2(r.position.x, r.end.y)], [Vector2(r.position.x, r.end.y), r.position]]:
			_op(ops, m * GfxTess.stroke(PackedVector2Array([e[0], e[1]]), 1.0, false), bc, null, PackedVector2Array())
	var batches := _hinted_batches(t, m)
	_draw_text_filters(t, m, cx, batches, ops)
	for col in batches.keys():
		var c := cx.apply(col)
		if c.a <= 0.0:
			continue
		_op(ops, m * (batches[col] as PackedVector2Array), c, null, PackedVector2Array())
	for im in t.images:
		var tex: Texture2D = im[0]
		if tex == null:
			continue
		var rr: Rect2 = im[1]
		var quad := PackedVector2Array([rr.position, Vector2(rr.end.x, rr.position.y), rr.end, rr.position, rr.end, Vector2(rr.position.x, rr.end.y)])
		var uv := PackedVector2Array([Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 0), Vector2(1, 1), Vector2(0, 1)])
		_op(ops, m * quad, Color(cx.mul.r, cx.mul.g, cx.mul.b, cx.mul.a), tex, uv, cx.add)

## Drop shadow / glow filters on text: the glyphs in the filter colour, offset (shadow) or
## 8-way (glow). A drop shadow with a blur is a grid of copies spread over its box (below).
## Glow stays unblurred (an 8-way copy, documented gap).
func _draw_text_filters(t: GfxTextField, m: Transform2D, cx: GfxCxform, batches: Dictionary, ops: Variant = null) -> void:
	# renderer units of one screen pixel
	var px_r := pixel_xform.affine_inverse().basis_xform(Vector2.ONE).abs()
	for f in t.filters:
		var fd: Dictionary = f
		var fc: Array = fd.get("color", [0, 0, 0, 255])
		var col := cx.apply(Color8(int(fc[0]), int(fc[1]), int(fc[2]), int(fc[3])))
		col.a *= clampf(float(fd.get("strength", 1.0)), 0.0, 1.0)
		var offs: Array = []   # renderer units
		match fd.get("type", ""):
			"dropshadow":
				var ang := float(fd.get("angle", 0.785))
				var dist := float(fd.get("distance", 4.0))
				# the offset is in the field's units, scaled with the movie (2 units -> 1.94 px per
				# axis on the 1760-wide references); the blur is a box of 2 * blur * scale - 1 px.
				# Fitted on ui_pause_settings_03: right of "TREVOR" the shadow falls 0.79, 0.54,
				# 0.34, 0.17, 0.05 over five pixels, a 4.5 px box centred on the 1.94 px offset (a
				# single hard copy read as an outline to the critic).
				var base := m.basis_xform(Vector2(cos(ang), sin(ang)) * dist)
				var sc := (pixel_xform * m).x.length()   # px per field unit
				var wx := maxf(2.0 * float(fd.get("blur_x", 0.0)) * sc - 1.0, 0.0)
				var wy := maxf(2.0 * float(fd.get("blur_y", 0.0)) * sc - 1.0, 0.0)
				if wx > 1.0 or wy > 1.0:
					# 4 x 4 copies over the box, each at the alpha that makes half of them 0.65: an
					# over-composited stack is exponential, not the box's linear ramp; this matches
					# the reference's near side (0.79 one pixel out) and the full stack reaches 0.88
					var n := 4
					for j in n:
						for i in n:
							offs.append(base + Vector2((-0.5 + (i + 0.5) / n) * wx * px_r.x, (-0.5 + (j + 0.5) / n) * wy * px_r.y))
					col.a *= 1.0 - pow(0.35, 2.0 / float(n * n))
				else:
					offs = [base]
			"glow":
				var r := clampf(float(fd.get("blur_x", 2.0)) * 0.25, 0.5, 2.0)
				var rings := [1.0]
				if float(fd.get("strength", 1.0)) >= 2.0:
					# a strong glow saturates over its whole blur: a solid outline about the blur wide, in
					# the movie's units (combat round 2: hud.gfx's numTFStroke, glow blur 1.5 strength 10,
					# reads as a 2-3 px black stroke round the ammo digits on the 1760-wide bar frames,
					# where 0.5 px left them bare)
					var sc := (pixel_xform * m).x.length()
					r = clampf(float(fd.get("blur_x", 2.0)) * sc, 0.5, 4.0)
					rings = [1.0, 0.5]
				for ring in rings:
					for k in 8:
						offs.append(Vector2(cos(TAU * k / 8.0), sin(TAU * k / 8.0)) * r * float(ring) * px_r)
		if ops != null:
			# (one colour for every copy: joined, in the order they went out one by one)
			var joined := PackedVector2Array()
			for o in offs:
				var mo := m
				mo.origin += o
				for c2 in batches.keys():
					joined.append_array(mo * (batches[c2] as PackedVector2Array))
			if not joined.is_empty():
				(ops as Array).append([joined, col, null, PackedVector2Array(), Color(0, 0, 0, 0)])
			continue
		for o in offs:
			var mo := m
			mo.origin += o
			for c2 in batches.keys():
				_emit(mo * (batches[c2] as PackedVector2Array), col, null, PackedVector2Array())
