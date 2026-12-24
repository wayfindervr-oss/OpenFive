extends RefCounted
## VM perf round (11-09): the interior queries' candidates by grid cell. GET_INTERIOR_FROM_ENTITY (shop_controller and
## main, ~2.5 a frame), GET_INTERIOR_AT_COORDS* and GET_ROOM_KEY_FROM_ENTITY (shop_controller, every frame) each walked
## every interior entry (the world's index + the 452 streamed interiors + the story pack's) with dictionary reads and
## string lowering: ~4.5 of the ~6 ms of scripts.vm a frame on the desktop in free roam. Here each entry is put in the
## 64 m cells its reach overlaps (an entry's rooms' extent: centre distance < radius - 25, Godot axes; a room key's
## entry: its aabb with the 1 m slack, GTA axes; each widened 1 m), and a query gets the entries of the point's cell,
## in the original order, with the same filters (the story layers' owned / IPL-gated entries) applied to those only.
## The callers then run their own exact tests on them, so the answers are the same; only entries that cannot pass are
## left out. QC_OLD_INTERIOR_SCAN=1: the full lists as before.

const CELL := 64.0
static var OLD := OS.get_environment("QC_OLD_INTERIOR_SCAN") == "1"

static var _e_key: Array = []
static var _e_grid := {}
static var _r_list = null
static var _r_grid := {}
static var _r_size := -1

static func _cell(a: float, b: float) -> int:
	return int(floor(a / CELL)) * 65536 + int(floor(b / CELL))

static func _add(grid: Dictionary, x0: float, y0: float, x1: float, y1: float, i: int) -> void:
	for cx in range(int(floor(x0 / CELL)), int(floor(x1 / CELL)) + 1):
		for cy in range(int(floor(y0 / CELL)), int(floor(y1 / CELL)) + 1):
			var k := cx * 65536 + cy
			if not grid.has(k):
				grid[k] = PackedInt32Array()
			grid[k].append(i)

## What StoryLayers.interior_candidates(base_entries + ScriptHost.streamed_interiors(), host) returns, less the entries
## whose rooms' extent cannot hold the Godot point `g` (ScriptHost._interior_entry's test).
static func entry_candidates(base_entries: Array, g: Vector3, host: Object) -> Array:
	var streamed: Array = ScriptHost.streamed_interiors()
	if OLD:
		return StoryLayers.interior_candidates(base_entries + streamed, host)
	var si: Array = StoryLayers.script_index()
	var ents: Array = si[0]
	var owned: Dictionary = si[1]
	if not ents.is_empty():
		MapState._ensure()   # (interior_candidates' first ipl_active_for does it)
	var nb0 := base_entries.size()
	var nb := nb0 + streamed.size()
	var key := [base_entries, nb0, streamed, streamed.size(), ents, ents.size()]
	if _e_key.size() != key.size() or not is_same(_e_key[0], base_entries) or _e_key[1] != nb0 \
			or not is_same(_e_key[2], streamed) or _e_key[3] != streamed.size() or not is_same(_e_key[4], ents) or _e_key[5] != ents.size():
		_e_key = key
		_e_grid = {}
		for i in nb + ents.size():
			var e = base_entries[i] if i < nb0 else (streamed[i - nb0] if i < nb else ents[i - nb])
			if not e is Dictionary:
				continue
			var c: Array = e.get("centre", [0, 0, 0])
			var r: float = float(e.get("radius", 60.0)) - 25.0
			if r <= 0.0 or c.size() < 3:
				continue
			_add(_e_grid, float(c[0]) - r - 1.0, float(c[2]) - r - 1.0, float(c[0]) + r + 1.0, float(c[2]) + r + 1.0, i)
	var out := []
	var cell = _e_grid.get(_cell(g.x, g.z), null)
	if cell == null:
		return out
	for i in cell:
		if i < nb:
			var e = base_entries[i] if i < nb0 else streamed[i - nb0]
			if ents.is_empty() or not owned.has(String(e.get("ymap", "")).to_lower()):
				out.append(e)
		else:
			var e = ents[i - nb]
			if MapState.ipl_active_for(host, String(e.get("ymap", ""))):
				out.append(e)
	return out

## ScriptHost.streamed_interiors() less the entries whose aabb (with natives_shops.room_key_at's 1 m slack) cannot
## hold the GTA point `p`, in order.
static func room_candidates(p: Vector3) -> Array:
	var all: Array = ScriptHost.streamed_interiors()
	if OLD:
		return all
	if not is_same(_r_list, all) or _r_size != all.size():
		_r_list = all
		_r_size = all.size()
		_r_grid = {}
		for i in all.size():
			var e = all[i]
			if not e is Dictionary:
				continue
			var ab: Array = e.get("aabb", [])
			if ab.size() != 2:
				continue
			_add(_r_grid, float(ab[0][0]) - 2.0, float(ab[0][1]) - 2.0, float(ab[1][0]) + 2.0, float(ab[1][1]) + 2.0, i)
	var out := []
	var cell = _r_grid.get(_cell(p.x, p.y), null)
	if cell == null:
		return out
	for i in cell:
		out.append(all[i])
	return out
