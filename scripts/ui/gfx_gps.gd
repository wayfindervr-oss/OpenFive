class_name GfxGps
extends RefCounted
## The GPS route a blip with SET_BLIP_ROUTE draws on the radar: the shortest drive over the game's
## own road graph (the paths' vehicle nodes and links, gta5/population.py -> PopData lanes, directed
## so one-way streets are kept), from the road nearest the player to the road nearest the blip.
## The game's route finder is native code; INFERRED: shortest by lane length, no junction or
## speed costs. Runs off the main thread (the road tiles between the two ends load for it).
##
##   var pts := GfxGps.route(Vector2(gx, gy), Vector2(bx, by))   # GTA world x / y; [] without road data

const MARGIN := 300.0       # road tiles loaded around the two ends' box (m)
const MAX_TILES := 64
const NEAR := [60.0, 200.0, 500.0]

static func route(from: Vector2, to: Vector2) -> PackedVector2Array:
	var names := road_sets(from, to)
	if names.is_empty():
		return PackedVector2Array()
	var d := PopData.new().with_tiles(names)
	var a := _nearest_lane(d, Vector3(from.x, 0.0, -from.y))
	var b := _nearest_lane(d, Vector3(to.x, 0.0, -to.y))
	if a < 0 or b < 0:
		return PackedVector2Array()
	var lanes := _shortest(d, a, b)
	var out := PackedVector2Array()
	for l in lanes:
		var p: Vector3 = d.lane_a[l]
		out.append(Vector2(p.x, -p.z))
	if not lanes.is_empty():
		var e: Vector3 = d.lane_b[lanes[lanes.size() - 1]]
		out.append(Vector2(e.x, -e.z))
	return out

## The road data sets (gamedata/population/areas/<name>.json) the route needs: the island's 500 m tiles
## over the two ends' box when exported, else the named areas whose centre lies within AREA_REACH of an end.
const AREA_REACH := 1800.0

static func road_sets(from: Vector2, to: Vector2) -> Array:
	if not PopData.exists():
		return []
	var names: Array = []
	if PopData.tiles_exist():
		var s := PopData.tile_size()
		var lo := Vector2(minf(from.x, to.x), minf(from.y, to.y)) - Vector2(MARGIN, MARGIN)
		var hi := Vector2(maxf(from.x, to.x), maxf(from.y, to.y)) + Vector2(MARGIN, MARGIN)
		var have: Dictionary = PopData.population_doc().get("tiles", {}).get("tiles", {})
		for i in range(int(floor(lo.x / s)), int(floor(hi.x / s)) + 1):
			for j in range(int(floor(lo.y / s)), int(floor(hi.y / s)) + 1):
				var n := "t%d_%d" % [i, j]
				if have.has(n):
					names.append(n)
		return names if names.size() <= MAX_TILES else []
	var areas: Dictionary = PopData.population_doc().get("areas", {})
	for n in areas:
		var c: Array = areas[n].get("center", [])
		if c.size() >= 2:
			var cv := Vector2(float(c[0]), float(c[1]))
			if cv.distance_to(from) < AREA_REACH or cv.distance_to(to) < AREA_REACH:
				names.append(n)
	return names

## The lane nearest a Godot position (height ignored).
static func _nearest_lane(d: PopData, p: Vector3) -> int:
	# PopData's lane hash (32 m cells by midpoint), searched on the ground plane: the end's height is unknown
	for r: float in NEAR:
		var best := -1
		var bd: float = r * r
		var c := int(ceil(r / 32.0))
		var g := Vector2i(int(floor(p.x / 32.0)), int(floor(p.z / 32.0)))
		for dx in range(-c, c + 1):
			for dz in range(-c, c + 1):
				for l in d._lane_grid.get(Vector2i(g.x + dx, g.y + dz), []):
					var m: Vector3 = (d.lane_a[l] + d.lane_b[l]) * 0.5
					var dd := Vector2(m.x - p.x, m.z - p.z).length_squared()
					if dd < bd:
						bd = dd
						best = l
		if best >= 0:
			return best
	return -1

## Dijkstra over lanes (a lane's end node leads to the lanes out of it), binary heap.
static func _shortest(d: PopData, a: int, b: int) -> Array:
	var dist := {a: 0.0}
	var prev := {}
	var heap: Array = [[0.0, a]]
	var done := {}
	while not heap.is_empty():
		var top: Array = _pop(heap)
		var l: int = top[1]
		if done.has(l):
			continue
		done[l] = true
		if l == b:
			var path := [b]
			while prev.has(path[0]):
				path.push_front(prev[path[0]])
			return path
		var to := d.lane_to[l]
		if to < 0 or to >= d.lanes_out.size():
			continue
		for n in d.lanes_out[to]:
			var nd := float(dist[l]) + d.lane_length(int(n))
			if not dist.has(n) or nd < float(dist[n]):
				dist[n] = nd
				prev[n] = l
				_push(heap, [nd, int(n)])
	return []

static func _push(h: Array, e: Array) -> void:
	h.append(e)
	var i := h.size() - 1
	while i > 0:
		var p := (i - 1) / 2
		if float(h[p][0]) <= float(h[i][0]):
			break
		var t: Variant = h[p]
		h[p] = h[i]
		h[i] = t
		i = p

static func _pop(h: Array) -> Array:
	var top: Array = h[0]
	var last: Array = h.pop_back()
	if not h.is_empty():
		h[0] = last
		var i := 0
		while true:
			var l := 2 * i + 1
			var r := l + 1
			var m := i
			if l < h.size() and float(h[l][0]) < float(h[m][0]):
				m = l
			if r < h.size() and float(h[r][0]) < float(h[m][0]):
				m = r
			if m == i:
				break
			var t: Variant = h[m]
			h[m] = h[i]
			h[i] = t
			i = m
	return top
