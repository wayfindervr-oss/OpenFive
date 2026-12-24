class_name GfxMapData
extends RefCounted
## The game's vector radar map (converter/gta5/gfx_map.py -> gamedata/ui/map/
## minimap_vector.bin): 65 tiles of vertex-coloured triangles in world metres,
## grouped by draw layer (z: -12 sea bands, 0 land, 6/8/9/12 detail and roads).
## Drawn into a movie clip by GfxRenderer through GfxSprite.custom_draw.

static var _loaded: GfxMapData = null

var tiles: Array = []      # [{rect: Rect2 (world), groups: [[z, PackedVector2Array, PackedColorArray]]}]
var layers: Array = []     # sorted z values
var info: Dictionary = {}

static func get_map() -> GfxMapData:
	if _loaded == null:
		_loaded = GfxMapData.new()
		_loaded._load(GfxLibrary.root + "/map/minimap_vector.bin")
	return _loaded

func _load(path: String) -> void:
	if not FileAccess.file_exists(path):
		push_warning("gfx map: not exported: " + path)
		return
	var jp := path.get_base_dir() + "/map.json"
	if FileAccess.file_exists(jp):
		var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(jp))
		info = d if d is Dictionary else {}
	var f := FileAccess.open(path, FileAccess.READ)
	if f.get_buffer(4).get_string_from_ascii() != "QMAP":
		return
	f.get_32()
	var nt := f.get_32()
	var zs := {}
	for i in nt:
		var x0 := f.get_float()
		var y0 := f.get_float()
		var x1 := f.get_float()
		var y1 := f.get_float()
		var ng := f.get_32()
		var groups: Array = []
		for j in ng:
			var z := f.get_float()
			var nv := f.get_32()
			var xy := f.get_buffer(nv * 8).to_float32_array()
			var rgba := f.get_buffer(nv * 4)
			var pts := PackedVector2Array()
			pts.resize(nv)
			var cols := PackedColorArray()
			cols.resize(nv)
			for k in nv:
				pts[k] = Vector2(xy[k * 2], xy[k * 2 + 1])
				cols[k] = Color8(rgba[k * 4], rgba[k * 4 + 1], rgba[k * 4 + 2], rgba[k * 4 + 3])
			groups.append([z, pts, cols])
			zs[z] = true
		tiles.append({"rect": Rect2(x0, y0, x1 - x0, y1 - y0), "groups": groups})
	layers = zs.keys()
	layers.sort()

## Draws the map with `world_to_target` (world metres -> renderer space),
## culled to `view` (renderer space), layer by layer bottom-up.
func draw(r: Object, world_to_target: Transform2D, view: Rect2, alpha := 1.0, min_z := -INF) -> void:
	if tiles.is_empty():
		return
	var inv := world_to_target.affine_inverse()
	# view rect back in world space
	var a := inv * view.position
	var b := inv * Vector2(view.end.x, view.position.y)
	var c := inv * view.end
	var d := inv * Vector2(view.position.x, view.end.y)
	var wv := Rect2(a, Vector2.ZERO).expand(b).expand(c).expand(d)
	if not FrameProbe.frontload:
		draw_reference(r, world_to_target, view, alpha, min_z)
		return
	# frontload round (the headset's HudRadar subtree, 7.8 ms a frame; desktop gfx.render.minimap_main_map 3.3 ms): the
	# same triangles in the same order, from runs made once per layer (each tile's groups of that layer joined), so a
	# frame transforms one array per visible tile and layer instead of walking every layer x tile x group
	if _runs.is_empty() and not tiles.is_empty():
		_build_runs()
	# CPU round (10-26): with the native renderer one call per layer (the same runs, culling and colours)
	var nat: Object = (r as GfxRenderer)._nat if r is GfxRenderer else null
	var cull: Rect2 = (r as GfxRenderer).map_cull_rect() if nat != null else Rect2()
	for li in layers.size():
		if float(layers[li]) < min_z:
			continue
		if nat != null:
			nat.emit_map_runs(_runs[li], world_to_target, wv, alpha, cull)
			continue
		for run in _runs[li]:
			if not (run[0] as Rect2).intersects(wv):
				continue
			var cols: PackedColorArray = run[2]
			if alpha < 1.0:
				cols = cols.duplicate()
				for i in cols.size():
					cols[i].a *= alpha
			r.emit_vertex_colored(world_to_target * (run[1] as PackedVector2Array), cols)

## Per layer (in `layers` order): [[tile rect, the tile's groups of that layer joined (points), (colours)], ...] in
## tile order: what draw() emits, layer by layer, tile by tile, group by group.
var _runs: Array = []

func _build_runs() -> void:
	_runs = []
	for z in layers:
		var per: Array = []
		for t in tiles:
			var pts := PackedVector2Array()
			var cols := PackedColorArray()
			for g in t["groups"]:
				if g[0] == z:
					pts.append_array(g[1] as PackedVector2Array)
					cols.append_array(g[2] as PackedColorArray)
			if not pts.is_empty():
				per.append([t["rect"], pts, cols])
		_runs.append(per)

## The draw before the frontload round (tests: the runs give the same vertices in the same order).
func draw_reference(r: Object, world_to_target: Transform2D, view: Rect2, alpha := 1.0, min_z := -INF) -> void:
	if tiles.is_empty():
		return
	var inv := world_to_target.affine_inverse()
	var a := inv * view.position
	var b := inv * Vector2(view.end.x, view.position.y)
	var c := inv * view.end
	var d := inv * Vector2(view.position.x, view.end.y)
	var wv := Rect2(a, Vector2.ZERO).expand(b).expand(c).expand(d)
	for z in layers:
		if z < min_z:
			continue
		for t in tiles:
			if not (t["rect"] as Rect2).intersects(wv):
				continue
			for g in t["groups"]:
				if g[0] != z:
					continue
				var cols: PackedColorArray = g[2]
				if alpha < 1.0:
					cols = cols.duplicate()
					for i in cols.size():
						cols[i].a *= alpha
				r.emit_vertex_colored(world_to_target * (g[1] as PackedVector2Array), cols)
