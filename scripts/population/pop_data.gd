class_name PopData
extends RefCounted
## Population data of one area (converter/population.py export ->
## gamedata/population/areas/<area>.json + population.json), in Godot
## coordinates (GTA (x, y, z) -> (x, z, -y); GTA heading h -> Godot yaw h).
##
##   roads   vehicle path nodes + lanes: a lane is (from node, to node, lane
##           index); its centre line is the link offset sideways by the link's
##           lane offset and lane width (right-hand traffic)
##   lights  traffic-light junctions: stop nodes in two phases
##   walk    the ped network: navmesh footpath polygons + crossings
##   scenarios  scenario points we have clips for
##   schedule   the zone's popcycle slots (2-hour), ped / car groups

const ROOT := "res://gamedata/population"
## GTA lane width (m). Not in the data: CodeWalker draws 5.5 m (4 m narrow);
## the island's road meshes measure ~5.4 m per lane at Legion Square. FITTED.
const LANE_WIDTH := 5.4
const LANE_WIDTH_NARROW := 4.0
## node speed class (YND flags5 bits 1-2) -> cruise speed (m/s). The data only
## names the classes (slow, normal, fast, faster); values FITTED to the game's
## city traffic (~45 km/h on normal city streets).
const SPEEDS := [7.0, 12.5, 18.0, 25.0]

var area := ""
var center := Vector3.ZERO
var radius := 420.0
var schedule_name := ""
var pop: Dictionary = {}

# roads
var node_pos: PackedVector3Array = PackedVector3Array()
var node_speed: PackedByteArray = PackedByteArray()
var node_special: PackedByteArray = PackedByteArray()
var node_flags: PackedInt32Array = PackedInt32Array()
var node_density: PackedByteArray = PackedByteArray()
## lanes: arrays indexed by lane id
var lane_from: PackedInt32Array = PackedInt32Array()
var lane_to: PackedInt32Array = PackedInt32Array()
var lane_a: PackedVector3Array = PackedVector3Array()   ## start point (lane centre)
var lane_b: PackedVector3Array = PackedVector3Array()   ## end point
var lane_index: PackedByteArray = PackedByteArray()
## the lanes of the lane's link, both ways (YND lanes forward + backward). Traffic driving round: a one-lane link's
## nodes lie on its lane, a wider link's on its centre line (CodeWalker's link drawing: the lanes offset from the
## node line), so where the two meet the one lane continues from the wider link's lane (TrafficPopulation._extend)
var lane_count: PackedByteArray = PackedByteArray()
var lane_narrow: PackedByteArray = PackedByteArray()   ## 1: a narrow link's lane (LANE_WIDTH_NARROW; headset round 11-02)
var lanes_out: Array = []          ## node -> [lane ids starting at it]
var light_of_stop: Dictionary = {} ## stop node -> [light index, phase]
var lights: Array = []             ## {junction: node, stops: [], phase: [], props: []}
## Junction data (converter population.py junctions: junctions/<tile>.json beside the tiles, YND junction records and
## right-of-way node flags; absent: none). Bits in node_flags above the roads' own (0-5):
const NF_CANNOT_GO_LEFT := 1 << 8  ## YND flags0 128 on the approach node before a junction: no left turn there
const NF_NO_BIG := 2 << 8          ## flags0 32
const NF_SLIP := 4 << 8            ## flags1 1
const NF_KEEP_LEFT := 8 << 8       ## flags1 2
const NF_KEEP_RIGHT := 16 << 8     ## flags1 4
const NF_JREC := 32 << 8           ## a junction node with a junction record (junc_box)
## junction node -> Rect2 in plan (Godot x, z): its record's heightmap extent (the junction's box)
var junc_box: Dictionary = {}
## (traffic round 11-02 b) the game's traffic-light plans (junctions.xml, popexport.template_rows), by junction node:
## {"offset": s, "durs": PackedFloat32Array (one per phase), "ent": [[stop node or -1, Godot position, phase, stopping
## distance, bits, left filter phase], ...]}; and stop node -> [junction node, entrance index]
var junc_tpl: Dictionary = {}
var stop_tpl: Dictionary = {}
const JT_RIGHT_ON_RED := 1
const JT_LEFT_AHEAD_ONLY := 2
const JT_RIGHT_RIGHT_ONLY := 4
## QC_OLD_TEMPLATES=1: the templates are not read (the lights' two phases by approach axis, as before)
static var OLD_TEMPLATES := OS.get_environment("QC_OLD_TEMPLATES") == "1"

# walk network
var walk_pos: PackedVector3Array = PackedVector3Array()
var walk_ext: PackedFloat32Array = PackedFloat32Array()
## spawn weight per walk node: the polygon's ped density (1-7), 2 for a
## footpath polygon without one (FITTED), 0 for crossing nodes
var walk_weight: PackedFloat32Array = PackedFloat32Array()
var walk_adj: Array = []           ## node -> [neighbour nodes]
var crossing_of: Dictionary = {}   ## Vector2i(a, b) (a < b) -> {light: index or -1, nowait: bool}

# scenarios: [{type, pos, yaw, start, end, prob, model_set, source}]
var scenarios: Array = []

## car generators (YMAP CCarGen, the parked cars): [{pos, yaw, model (joaat
## or 0 = the zone's car groups), flags, group (car group joaat or 0)}]
var parked: Array = []

var _grid := {}                    ## walk spatial hash, 16 m cells
var _lane_grid := {}               ## lane spatial hash (by midpoint), 32 m cells

static func gta(x: float, y: float, z: float) -> Vector3:
	return Vector3(x, z, -y)

static var _doc_cache = null
static var _exists_cache := -1

static func exists() -> bool:
	if _exists_cache < 0:
		_exists_cache = 1 if FileAccess.file_exists(ROOT.path_join("population.json")) else 0
	return _exists_cache == 1

## population.json, parsed once (Population checks the area every second).
static func population_doc() -> Dictionary:
	if _doc_cache == null:
		var pf := FileAccess.get_file_as_string(ROOT.path_join("population.json"))
		_doc_cache = JSON.parse_string(pf) if not pf.is_empty() else {}
		if not _doc_cache is Dictionary:
			_doc_cache = {}
		_resolve_car_groups(_doc_cache)
		_add_seat_clips(_doc_cache)
		_add_animals(_doc_cache)
	return _doc_cache

## Animals round 10-27: the animal models' outfits and their clips (gamedata/population/animals.json: converter/
## animals.py) join the document's peds and clips, so the preloader, AmbientPed's libraries and the outfit choice see
## them as any exported ped. Entries the population export already has (its dogs) are kept as they are.
static func _add_animals(doc: Dictionary) -> void:
	if not AnimalData.exists():
		return
	var a := AnimalData.meta()
	var peds: Dictionary = doc.get("peds", {})
	var ap: Dictionary = a.get("peds", {})
	for m in ap:
		if not peds.has(m):
			peds[m] = ap[m]
	doc["peds"] = peds
	var clips: Dictionary = doc.get("clips", {})
	var ac: Dictionary = a.get("clips", {})
	for d in ac:
		if not clips.has(d):
			clips[d] = ac[d]
		else:
			for cn in ac[d]:
				if not (clips[d] as Dictionary).has(cn):
					clips[d][cn] = ac[d][cn]
	doc["clips"] = clips

## The driver's seated clip of each popgroup model the export's driver_seats lacks (the traffic variety round's
## models): its layout's first seat in gamedata/ai/seat_clips.json (gta5/seatclips.py: vehicles.meta layout ->
## vehiclelayouts.meta, base and DLC packs -> clip set -> dictionary), the clip in gamedata/anims (a "res://" file).
static func _add_seat_clips(doc: Dictionary) -> void:
	var t := FileAccess.get_file_as_string("res://gamedata/ai/seat_clips.json")
	var sc = JSON.parse_string(t) if not t.is_empty() else null
	if not sc is Dictionary:
		return
	var seats: Dictionary = doc.get("driver_seats", {})
	var clips: Dictionary = doc.get("clips", {})
	var models_l: Dictionary = sc.get("models", {})
	var layouts: Dictionary = sc.get("layouts", {})
	for g in doc.get("car_groups", {}):
		for m in doc["car_groups"][g]:
			if seats.has(m) or not models_l.has(m):
				continue
			var lay := str(models_l[m])
			var l: Array = layouts.get(lay, [])
			if l.is_empty():
				continue
			var d := str((l[0] as Dictionary).get("dict", ""))
			var f := "res://gamedata/anims/%s/sit.tres" % d
			if not clips.has(d):
				if not ResourceLoader.exists(f):
					continue
				clips[d] = {"sit": {"file": f, "length": 0.0, "tracks": 0, "mover_speed": 0.0}}
			seats[m] = {"dict": d, "clip": "sit", "layout": lay}
	doc["driver_seats"] = seats
	doc["clips"] = clips

## popgroups' vehicle names the export could not resolve ("0x3DEE5EDA": the models of the platform:/dlcPacks/ packs,
## mpBusiness .. spUpgrade, missing from the converter's database before 10-26) are named by the exported models'
## joaat (gamedata/vehicles/index.json): blista2, jester, massacro, panto ... A name not exported stays as it was.
static func _resolve_car_groups(doc: Dictionary) -> void:
	var groups: Dictionary = doc.get("car_groups", {})
	var need := false
	for g in groups:
		for m in groups[g]:
			if str(m).begins_with("0x"):
				need = true
	if not need:
		return
	var t := FileAccess.get_file_as_string("res://gamedata/vehicles/index.json")
	var idx = JSON.parse_string(t) if not t.is_empty() else null
	if not idx is Dictionary:
		return
	var by_hash := {}
	for m in idx:
		by_hash[joaat(m)] = m
	for g in groups:
		var out := []
		for m in groups[g]:
			var n := str(m)
			if n.begins_with("0x"):
				n = str(by_hash.get(n.substr(2).hex_to_int(), n))
			out.append(n)
		groups[g] = out

func load_area(name: String) -> bool:
	var af := FileAccess.get_file_as_string(ROOT.path_join("areas/%s.json" % name))
	pop = population_doc()
	if pop.is_empty() or af.is_empty():
		push_error("PopData: no gamedata/population/%s (run converter/population.py export)" % name)
		return false
	var a: Dictionary = JSON.parse_string(af)
	area = name
	center = gta(float(a["center"][0]), float(a["center"][1]), 0.0)
	radius = float(a["radius"])
	schedule_name = str(a.get("schedule", ""))
	_load_roads(a["roads"])
	_load_lights(a.get("lights", []))
	_load_walk(a["walk"])
	for c in a.get("parked", []):
		parked.append({"pos": gta(c[0], c[1], c[2]), "yaw": float(c[3]), "model": int(c[4]), "flags": int(c[5]), "group": int(c[6])})
	for s in a.get("scenarios", []):
		scenarios.append({"type": s[0], "pos": gta(s[1], s[2], s[3]), "yaw": float(s[4]), "start": int(s[5]),
			"end": int(s[6]), "prob": int(s[7]), "model_set": s[8], "source": s[9], "ttl": int(s[10]) if s.size() > 10 else 0})
	return true

## Traffic-light junctions only (lamps.json, `population.py lamps`: every junction
## of the island), within `r` m of the Godot position `p`, for the world's lamps
## outside the population areas. Junction and stop nodes become nodes; each stop
## gets as many lanes ending at it as the area data would (TrafficLights' short
## green); a light's "id" keeps its phase offset whichever subset is loaded.
static var _lamps_doc = null

static func lamps_exist() -> bool:
	return FileAccess.file_exists(ROOT.path_join("lamps.json"))

func load_lamps(p: Vector3, r: float) -> bool:
	if _lamps_doc == null:
		var t := FileAccess.get_file_as_string(ROOT.path_join("lamps.json"))
		_lamps_doc = JSON.parse_string(t) if not t.is_empty() else {}
		if not _lamps_doc is Dictionary:
			_lamps_doc = {}
	area = "lamps"
	center = p
	radius = r
	var ls: Array = []
	var tpl_rows := {} if OLD_TEMPLATES else _templates_by_id(p, r)
	for J in _lamps_doc.get("junctions", []):
		var jp: Array = J["pos"]
		var g := gta(float(jp[0]), float(jp[1]), float(jp[2]))
		if Vector2(g.x - p.x, g.z - p.z).length() > r:
			continue
		var j := node_pos.size()
		node_pos.append(g)
		var stops: Array = []
		var phase: Array = []
		for s in J["stops"]:
			var k := node_pos.size()
			node_pos.append(gta(float(s[0]), float(s[1]), float(s[2])))
			stops.append(k)
			phase.append(int(s[3]))
			for _i in int(s[4]):
				lane_to.append(k)
		ls.append({"junction": j, "id": int(J["id"]), "stops": stops, "phase": phase, "lamps": J["lamps"]})
		# (traffic round 11-02 b) the junction's junctions.xml template (the junctions sidecar, by the light's id: YND
		# area << 16 | node), its entrances matched to these stop nodes by position: the lamps show the same phases
		# as the population's cars
		if not OLD_TEMPLATES:
			var tr: Variant = tpl_rows.get(int(J["id"]))
			if tr != null:
				var ents: Array = []
				for e in tr[4]:
					var pos := gta(float(e[2]), float(e[3]), g.y)
					var s := -1
					var bd := 1.0
					for k in stops:
						var dd := Vector2(node_pos[k].x - pos.x, node_pos[k].z - pos.z).length()
						if dd <= bd:
							bd = dd
							s = k
					ents.append([s, pos, int(e[4]), float(e[5]), int(e[6]), int(e[7])])
					if s >= 0:
						stop_tpl[s] = [j, ents.size() - 1]
				var durs := PackedFloat32Array()
				for dd in tr[3]:
					durs.append(float(dd))
				junc_tpl[j] = {"offset": float(tr[2]), "durs": durs, "ent": ents}
	_load_lights(ls)
	return not ls.is_empty()

## (traffic round 11-02 b) The junctions sidecar's template rows of the tiles within r m of p, by light id (YND area
## << 16 | junction node id). The tiles' files are read once each.
static var _tpl_tiles := {}
static var _tpl_mutex := Mutex.new()
static func _templates_by_id(p: Vector3, r: float) -> Dictionary:
	var out := {}
	if not tiles_exist():
		return out
	if _tpl_mutex == null:
		_tpl_mutex = Mutex.new()   # (a headless --script run may skip the static initialisers)
	for n in tiles_near(p, r):
		_tpl_mutex.lock()
		var rows: Variant = _tpl_tiles.get(n)
		_tpl_mutex.unlock()
		if rows == null:
			rows = []
			var jf := ROOT.path_join("junctions/%s.json" % n)
			if FileAccess.file_exists(jf):
				var jd = JSON.parse_string(FileAccess.get_file_as_string(jf))
				if jd is Dictionary:
					rows = jd.get("templates", [])
			_tpl_mutex.lock()
			_tpl_tiles[n] = rows
			_tpl_mutex.unlock()
		for t in rows:
			out[(int(t[0]) << 16) | int(t[1])] = t
	return out

## Area names whose centre is nearest to a Godot position (within its radius).
static func area_for(p: Vector3) -> String:
	var doc := population_doc()
	if doc.is_empty():
		return ""
	var best := ""
	var bd := INF
	for n in doc.get("areas", {}):
		var c: Array = doc["areas"][n]["center"]
		var d := Vector2(p.x - float(c[0]), -p.z - float(c[1])).length()
		if d < bd:
			bd = d
			best = n
	return best if bd < 420.0 else ""

func _load_roads(r: Dictionary) -> void:
	var nodes: Array = r["nodes"]
	node_pos.resize(nodes.size())
	node_speed.resize(nodes.size())
	node_special.resize(nodes.size())
	node_flags.resize(nodes.size())
	node_density.resize(nodes.size())
	lanes_out.resize(nodes.size())
	for i in nodes.size():
		var n: Array = nodes[i]
		node_pos[i] = gta(n[0], n[1], n[2])
		node_speed[i] = int(n[3])
		node_special[i] = int(n[4])
		node_flags[i] = int(n[5])
		node_density[i] = int(n[6])
		lanes_out[i] = []
	for l in r["links"]:
		var a := int(l[0])
		var b := int(l[1])
		var fwd := int(l[2])
		var back := int(l[3])
		var off := float(l[4])
		var narrow := (int(l[5]) & 1) != 0
		# link flags: 1 narrow, 2 "don't use for navigation" (CodeWalker's name; on this
		# install it marks the links through junctions, which traffic does use), 4 shortcut
		var shortcut := (int(l[5]) & 4) != 0
		if fwd == 0 or shortcut:
			continue
		# vehicle nodes only (bit 5); switched-off nodes (bit 1) carry no ambient traffic
		if (node_flags[a] & 32) == 0 or (node_flags[b] & 32) == 0 or (node_flags[a] & 2) or (node_flags[b] & 2):
			continue
		var w := LANE_WIDTH_NARROW if narrow else LANE_WIDTH
		var pa := node_pos[a]
		var pb := node_pos[b]
		var dir := pb - pa
		dir.y = 0.0
		if dir.length() < 0.1:
			continue
		dir = dir.normalized()
		var right := dir.cross(Vector3.UP)   # GTA cross(dir, z): right of travel
		var half := (fwd + back) * w * 0.5
		var inner := off * w
		if back == 0:
			inner -= half
		for k in fwd:
			var o := inner + (k + 0.5) * w
			lane_from.append(a)
			lane_to.append(b)
			lane_a.append(pa + right * o)
			lane_b.append(pb + right * o)
			lane_index.append(k)
			lane_count.append(fwd + back)
			lane_narrow.append(1 if narrow else 0)
			var id := lane_from.size() - 1
			lanes_out[a].append(id)
			var gk := _gk((pa + pb) * 0.5, 32.0)
			if not _lane_grid.has(gk):
				_lane_grid[gk] = []
			_lane_grid[gk].append(id)

func _load_lights(ls: Array) -> void:
	lights = ls
	for li in ls.size():
		var L: Dictionary = ls[li]
		var stops: Array = L["stops"]
		for k in stops.size():
			light_of_stop[int(stops[k])] = [li, int(L["phase"][k])]

func _load_walk(w: Dictionary) -> void:
	var nodes: Array = w["nodes"]
	walk_pos.resize(nodes.size())
	walk_ext.resize(nodes.size())
	walk_weight.resize(nodes.size())
	walk_adj.resize(nodes.size())
	var blocked := {}
	for i in nodes.size():
		var n: Array = nodes[i]
		walk_pos[i] = gta(n[0], n[1], n[2])
		walk_ext[i] = float(n[3])
		var dens := int(n[4]) if n.size() > 4 else 0
		var foot := int(n[5]) if n.size() > 5 else 1
		walk_weight[i] = float(dens) if dens > 0 else (2.0 if foot else 0.0)
		if walk_blocked(walk_pos[i], foot, dens):
			walk_weight[i] = 0.0
			blocked[i] = true
		walk_adj[i] = []
		var gk := _gk(walk_pos[i], 16.0)
		if not _grid.has(gk):
			_grid[gk] = []
		_grid[gk].append(i)
	for e in w["edges"]:
		if blocked.has(int(e[0])) or blocked.has(int(e[1])):
			continue
		walk_adj[int(e[0])].append(int(e[1]))
		walk_adj[int(e[1])].append(int(e[0]))
	for c in w.get("crossings", []):
		var a := int(c[0])
		var b := int(c[1])
		var key := Vector2i(mini(a, b), maxi(a, b))
		crossing_of[key] = {"light": _nearest_light(walk_pos[a].lerp(walk_pos[b], 0.5)), "nowait": int(c[2]) == 1,
			"axis": (walk_pos[b] - walk_pos[a]).normalized()}

func _nearest_light(p: Vector3) -> int:
	var best := -1
	var bd := 30.0
	for li in lights.size():
		var d := node_pos[int(lights[li]["junction"])].distance_to(p)
		if d < bd:
			bd = d
			best = li
	return best

## Stability round 14 (the 10-21 playtest: "peds spawn walking on the freeway"). The walk network's kerb polygons
## (foot 2: popexport.kerb_polygons, a FITTED rule for pavements without the footpath flag or a ped density) also
## took the strips beside the freeways, which carry neither (3,185 walk nodes within 6 m of a highway lane on the
## drive out of the city). The game's peds keep off highways (YND node flags2 & 64) and off the vehicle lanes: a
## kerb node within KERB_HIGHWAY_M of a highway lane, or one inside a lane, is not walked (no weight, no edges).
## Footpath-flagged nodes (foot 1: the navmesh's own pavements, and the YND crossing nodes on the road) stay.
const KERB_HIGHWAY_M := 8.0
const IN_LANE_M := 1.6     ## half a lane (LANE_WIDTH 5.4 m / 2, less the kerb's own width: INFERRED)
var walk_blocked_count := 0

static var KERB_CULL := OS.get_environment("QC_WALK_KERB_CULL") != "0"   ## (0: every kerb node walked, as before)

func walk_blocked(p: Vector3, foot: int, dens: int) -> bool:
	if foot != 2 or dens > 0 or not KERB_CULL:
		return false
	var g := _gk(p, 32.0)
	for dx in range(-2, 3):
		for dz in range(-2, 3):
			for li in _lane_grid.get(Vector2i(g.x + dx, g.y + dz), []):
				var a: Vector3 = lane_a[li]
				var b: Vector3 = lane_b[li]
				if p.x < minf(a.x, b.x) - KERB_HIGHWAY_M or p.x > maxf(a.x, b.x) + KERB_HIGHWAY_M \
						or p.z < minf(a.z, b.z) - KERB_HIGHWAY_M or p.z > maxf(a.z, b.z) + KERB_HIGHWAY_M:
					continue
				var q := Geometry3D.get_closest_point_to_segment(p, a, b)
				if absf(q.y - p.y) > 3.0:
					continue
				var d := Vector2(q.x - p.x, q.z - p.z).length()
				var hw := (node_flags[lane_from[li]] & 4) != 0 or (node_flags[lane_to[li]] & 4) != 0
				if d < IN_LANE_M or (hw and d < KERB_HIGHWAY_M):
					walk_blocked_count += 1
					return true
	return false

## Headset round 11-02 (a taxi left in the right-hand driving lane at Legion Square): a car generator flagged Align
## Left / Right (CCarGen flags 128 / 256) whose point lies on a road puts its car against that side of the road. The
## generator at (236.1, -973.0) sits between the two lanes of a one-way road (lane centres 3.6 m left and 1.8 m right of
## it) with Align Right; the game parks its car at the kerb. Returns the lateral move (m, along the car's right; +
## right) that puts the car's side `half_w` + KERB_GAP inside the road's edge on that side, or 0: the point not on a
## road (beyond every parallel lane's outer edge), no lane within reach, or already that close to the edge (never a
## move away from the kerb). The lanes: PopData's lane centres parallel to the car (either direction) within
## ALIGN_REACH, their widths LANE_WIDTH / _NARROW. INFERRED: the flags' meaning (CodeWalker's names), the gap.
const ALIGN_REACH := 14.0
const KERB_GAP := 0.25

func kerb_offset(p: Vector3, fwd: Vector3, right_side: bool, half_w: float) -> float:
	fwd.y = 0.0
	if fwd.length() < 0.01:
		return 0.0
	fwd = fwd.normalized()
	var right := fwd.cross(Vector3.UP)
	var lo := INF
	var hi := -INF
	var g := _gk(p, 32.0)
	for dx in range(-1, 2):
		for dz in range(-1, 2):
			for li in _lane_grid.get(Vector2i(g.x + dx, g.y + dz), []):
				var a: Vector3 = lane_a[li]
				var b: Vector3 = lane_b[li]
				var d := b - a
				d.y = 0.0
				if d.length() < 0.1 or absf(d.normalized().dot(fwd)) < 0.9:
					continue
				var q := Geometry3D.get_closest_point_to_segment(p, a, b)
				if absf(q.y - p.y) > 3.0 or Vector2(q.x - p.x, q.z - p.z).length() > ALIGN_REACH:
					continue
				var w := LANE_WIDTH_NARROW if li < lane_narrow.size() and lane_narrow[li] == 1 else LANE_WIDTH
				var lat := (q - p).dot(right)
				lo = minf(lo, lat - w * 0.5)
				hi = maxf(hi, lat + w * 0.5)
	if lo > 0.0 or hi < 0.0:
		return 0.0   # no lane, or the point is not between the road's edges
	if right_side:
		return maxf(hi - half_w - KERB_GAP, 0.0)
	return minf(lo + half_w + KERB_GAP, 0.0)

static func _gk(p: Vector3, s: float) -> Vector2i:
	return Vector2i(int(floor(p.x / s)), int(floor(p.z / s)))

## Walk nodes within r of p.
func walk_near(p: Vector3, r: float) -> PackedInt32Array:
	var out := PackedInt32Array()
	var c := int(ceil(r / 16.0))
	var g := _gk(p, 16.0)
	for dx in range(-c, c + 1):
		for dz in range(-c, c + 1):
			for i in _grid.get(Vector2i(g.x + dx, g.y + dz), []):
				if walk_pos[i].distance_to(p) <= r:
					out.append(i)
	return out

## Lanes whose midpoint is within r of p.
func lanes_near(p: Vector3, r: float) -> PackedInt32Array:
	var out := PackedInt32Array()
	var c := int(ceil(r / 32.0))
	var g := _gk(p, 32.0)
	for dx in range(-c, c + 1):
		for dz in range(-c, c + 1):
			for i in _lane_grid.get(Vector2i(g.x + dx, g.y + dz), []):
				if lane_a[i].lerp(lane_b[i], 0.5).distance_to(p) <= r:
					out.append(i)
	return out

func lane_length(l: int) -> float:
	return lane_a[l].distance_to(lane_b[l])

func lane_speed(l: int) -> float:
	return SPEEDS[mini(int(node_speed[lane_from[l]]), 3)]

## The schedule slot at a game hour: {max_peds, max_scenario_peds, max_cars, peds: [[group, %]], cars: ...}
func slot(hour: float) -> Dictionary:
	var s: Array = pop.get("schedules", {}).get(schedule_name, [])
	if s.is_empty():
		return {}
	return s[int(floor(hour / 2.0)) % s.size()]

## Weighted ped model choice for a slot: group % x the group's exported models.
func ped_choices(sl: Dictionary) -> Array:
	var out := []   # [model, weight]
	var exported: Dictionary = pop.get("peds", {})
	for g in sl.get("peds", []):
		var models: Array = pop.get("ped_groups", {}).get(g[0], [])
		var have := models.filter(func(m): return exported.has(m))
		if have.is_empty() or float(g[1]) <= 0.0:
			continue
		for m in have:
			out.append([m, float(g[1]) / have.size()])
	return out

func car_choices(sl: Dictionary, available: Array) -> Array:
	var out := []
	for g in sl.get("cars", []):
		var models: Array = pop.get("car_groups", {}).get(g[0], [])
		var have := models.filter(func(m): return m in available)
		if have.is_empty() or float(g[1]) <= 0.0:
			continue
		for m in have:
			out.append([m, float(g[1]) / have.size()])
	return out

## Scenario time window (start == end: always), as gta5/population.hours_active.
static func hours_active(start: int, end: int, hour: float) -> bool:
	if start == end:
		return true
	var h := int(floor(hour)) % 24
	return (h >= start and h < end) if start < end else (h >= start or h < end)

## Jenkins one-at-a-time hash of a lower-case name (GTA's joaat).
static func joaat(s: String) -> int:
	var h := 0
	for c in s.to_lower().to_utf8_buffer():
		h = (h + c) & 0xFFFFFFFF
		h = (h + (h << 10)) & 0xFFFFFFFF
		h ^= h >> 6
	h = (h + (h << 3)) & 0xFFFFFFFF
	h ^= h >> 11
	h = (h + (h << 15)) & 0xFFFFFFFF
	return h

# -- island tiles (converter/population.py tiles) --------------------------------------
## The whole island's population data as square tiles (areas/t<i>_<j>.json, population.json "tiles"),
## streamed around the camera (Population): each tile's roads, walk network, lights, scenario points and
## car generators are appended to one growing PopData. Indices never change once given (peds and cars
## hold node / lane / point indices), so a tile is added to a copy made on a worker thread
## (with_tiles: the arrays are shared copy-on-write, inner arrays copied where they grow) and the
## population swaps to the copy. The tiles overlap by their margin: what two tiles both carry is added
## once (road nodes by their YND key, walk nodes / points / generators by position, lights by id).

var tiles_loaded := {}            ## tile name -> true
var zones: Array = []             ## popzone boxes: {id, min: Vector2, max: Vector2 (GTA x, y), size, schedule}
var _zone_ids := {}
var _node_key := {}               ## "area:node" -> road node index
var _link_key := {}               ## Vector2i(from, to) -> true (lanes built)
var _walk_key := {}               ## Vector3i (dm) -> walk node index
var _scen_key := {}
var _parked_key := {}
var _light_ids := {}

static func tiles_exist() -> bool:
	return population_doc().has("tiles")

static func tile_size() -> float:
	return float(population_doc().get("tiles", {}).get("size", 500.0))

## Tile names (that exist) whose square lies within r m of the Godot position p.
static func tiles_near(p: Vector3, r: float) -> Array:
	var t: Dictionary = population_doc().get("tiles", {})
	var have: Dictionary = t.get("tiles", {})
	var s := float(t.get("size", 500.0))
	var gx := p.x
	var gy := -p.z
	var out := []
	for i in range(int(floor((gx - r) / s)), int(floor((gx + r) / s)) + 1):
		for j in range(int(floor((gy - r) / s)), int(floor((gy + r) / s)) + 1):
			var n := "t%d_%d" % [i, j]
			if not have.has(n):
				continue
			var dx := maxf(maxf(i * s - gx, gx - (i + 1) * s), 0.0)
			var dy := maxf(maxf(j * s - gy, gy - (j + 1) * s), 0.0)
			if dx * dx + dy * dy <= r * r:
				out.append(n)
	return out

## The story schedule of the smallest popzone box over the Godot position p (gta5/population.zone_at),
## "" when no loaded box covers it.
func schedule_at(p: Vector3) -> String:
	var best := ""
	var ba := INF
	var x := p.x
	var y := -p.z
	for z in zones:
		var mn: Vector2 = z["min"]
		var mx: Vector2 = z["max"]
		if x >= mn.x and x <= mx.x and y >= mn.y and y <= mx.y and float(z["size"]) < ba and str(z["schedule"]) != "":
			ba = float(z["size"])
			best = str(z["schedule"])
	return best

## Every schedule of the loaded zones (the traffic's pool covers their car groups).
func schedule_names() -> Array:
	var out := [schedule_name] if not schedule_name.is_empty() else []
	for z in zones:
		var s := str(z["schedule"])
		if not s.is_empty() and not out.has(s) and pop.get("schedules", {}).has(s):
			out.append(s)
	return out

## A copy of this data with the named tiles added (run on a worker thread; reads the tile files).
## The arrays are shared copy-on-write with this instance, which the main thread keeps reading.
func with_tiles(names: Array) -> PopData:
	var d := PopData.new()
	d.area = "tiles"
	d.pop = population_doc()
	d.schedule_name = schedule_name
	d.radius = radius
	d.center = center
	d.node_pos = node_pos; d.node_speed = node_speed; d.node_special = node_special; d.node_flags = node_flags
	d.node_density = node_density
	d.lane_from = lane_from; d.lane_to = lane_to; d.lane_a = lane_a; d.lane_b = lane_b; d.lane_index = lane_index
	d.lane_count = lane_count
	d.lane_narrow = lane_narrow
	d.lanes_out = lanes_out.duplicate()
	d.light_of_stop = light_of_stop.duplicate()
	d.lights = lights.duplicate()
	d.junc_box = junc_box.duplicate()
	d.junc_tpl = junc_tpl.duplicate()
	d.stop_tpl = stop_tpl.duplicate()
	d.walk_pos = walk_pos; d.walk_ext = walk_ext; d.walk_weight = walk_weight
	d.walk_adj = walk_adj.duplicate()
	d.crossing_of = crossing_of.duplicate()
	d.scenarios = scenarios.duplicate()
	d.parked = parked.duplicate()
	d._grid = _grid.duplicate()
	d._lane_grid = _lane_grid.duplicate()
	d.tiles_loaded = tiles_loaded.duplicate()
	d.zones = zones.duplicate()
	d._zone_ids = _zone_ids.duplicate()
	d._node_key = _node_key.duplicate()
	d._link_key = _link_key.duplicate()
	d._walk_key = _walk_key.duplicate()
	d._scen_key = _scen_key.duplicate()
	d._parked_key = _parked_key.duplicate()
	d._light_ids = _light_ids.duplicate()
	for n in names:
		if d.tiles_loaded.has(n):
			continue
		var af := FileAccess.get_file_as_string(ROOT.path_join("areas/%s.json" % n))
		var a = JSON.parse_string(af) if not af.is_empty() else null
		if a is Dictionary:
			d._merge_tile(a)
			var jf := ROOT.path_join("junctions/%s.json" % n)
			if FileAccess.file_exists(jf):
				var jd = JSON.parse_string(FileAccess.get_file_as_string(jf))
				if jd is Dictionary:
					d._merge_junctions(jd)
		d.tiles_loaded[n] = true
	if d.center == Vector3.ZERO and not names.is_empty():
		d.center = d.node_pos[0] if not d.node_pos.is_empty() else (d.walk_pos[0] if not d.walk_pos.is_empty() else Vector3.ZERO)
	return d

## Appends to a cell list of a spatial hash, copying the list first (it may be shared with the
## instance this one was copied from).
static func _grid_add(g: Dictionary, k: Vector2i, i: int, fresh: Dictionary) -> void:
	if not g.has(k):
		g[k] = [i]
		fresh[k] = true
	else:
		if not fresh.has(k):
			g[k] = (g[k] as Array).duplicate()
			fresh[k] = true
		(g[k] as Array).append(i)

func _merge_tile(a: Dictionary) -> void:
	for z in a.get("zones", []):
		if _zone_ids.has(z["id"]):
			continue
		_zone_ids[z["id"]] = true
		var mn := Vector2(minf(z["min"][0], z["max"][0]), minf(z["min"][1], z["max"][1]))
		var mx := Vector2(maxf(z["min"][0], z["max"][0]), maxf(z["min"][1], z["max"][1]))
		zones.append({"id": z["id"], "min": mn, "max": mx, "size": (mx.x - mn.x) * (mx.y - mn.y),
			"schedule": str(z["schedule"]) if z["schedule"] != null else ""})
	if schedule_name.is_empty():
		schedule_name = str(a.get("schedule", "")) if a.get("schedule") != null else ""
	# roads: nodes by YND key, lanes by (from, to)
	var r: Dictionary = a["roads"]
	var keys: Array = r.get("node_keys", [])
	var nodes: Array = r["nodes"]
	var gi := PackedInt32Array()
	gi.resize(nodes.size())
	var touched_out := {}
	for i in nodes.size():
		var k := "%d:%d" % [int(keys[i][0]), int(keys[i][1])] if i < keys.size() else ""
		if not k.is_empty() and _node_key.has(k):
			gi[i] = int(_node_key[k])
			continue
		var n: Array = nodes[i]
		var id := node_pos.size()
		node_pos.append(gta(n[0], n[1], n[2]))
		node_speed.append(int(n[3]))
		node_special.append(int(n[4]))
		node_flags.append(int(n[5]))
		node_density.append(int(n[6]))
		lanes_out.append([])
		touched_out[id] = true
		gi[i] = id
		if not k.is_empty():
			_node_key[k] = id
	var fresh_lane := {}
	for l in r["links"]:
		var na := gi[int(l[0])]
		var nb := gi[int(l[1])]
		var lk := Vector2i(na, nb)
		if _link_key.has(lk):
			continue
		_link_key[lk] = true
		var fwd := int(l[2])
		var back := int(l[3])
		var off := float(l[4])
		var narrow := (int(l[5]) & 1) != 0
		var shortcut := (int(l[5]) & 4) != 0
		if fwd == 0 or shortcut:
			continue
		if (node_flags[na] & 32) == 0 or (node_flags[nb] & 32) == 0 or (node_flags[na] & 2) or (node_flags[nb] & 2):
			continue
		var w := LANE_WIDTH_NARROW if narrow else LANE_WIDTH
		var pa := node_pos[na]
		var pb := node_pos[nb]
		var dir := pb - pa
		dir.y = 0.0
		if dir.length() < 0.1:
			continue
		dir = dir.normalized()
		var right := dir.cross(Vector3.UP)
		var half := (fwd + back) * w * 0.5
		var inner := off * w
		if back == 0:
			inner -= half
		if not touched_out.has(na):
			lanes_out[na] = (lanes_out[na] as Array).duplicate()
			touched_out[na] = true
		for k2 in fwd:
			var o := inner + (k2 + 0.5) * w
			lane_from.append(na)
			lane_to.append(nb)
			lane_a.append(pa + right * o)
			lane_b.append(pb + right * o)
			lane_index.append(k2)
			lane_count.append(fwd + back)
			lane_narrow.append(1 if narrow else 0)
			var id2 := lane_from.size() - 1
			(lanes_out[na] as Array).append(id2)
			_grid_add(_lane_grid, _gk((pa + pb) * 0.5, 32.0), id2, fresh_lane)
	# traffic lights by their stable id (YND key)
	for L in a.get("lights", []):
		var lid := int(L.get("id", -1))
		if lid >= 0 and _light_ids.has(lid):
			continue
		if lid >= 0:
			_light_ids[lid] = true
		var stops: Array = []
		for s in L["stops"]:
			stops.append(gi[int(s)])
		var nl := {"junction": gi[int(L["junction"])], "stops": stops, "phase": L["phase"], "props": L.get("props", []),
			"lamps": L.get("lamps", []), "id": lid if lid >= 0 else gi[int(L["junction"])]}
		lights.append(nl)
		var li := lights.size() - 1
		for k3 in stops.size():
			light_of_stop[int(stops[k3])] = [li, int(L["phase"][k3])]
	# walk network: nodes by position (the same navmesh polygon in two tiles' margins)
	var w2: Dictionary = a["walk"]
	var wn: Array = w2["nodes"]
	var wi := PackedInt32Array()
	wi.resize(wn.size())
	var touched_adj := {}
	var fresh_walk := {}
	for i in wn.size():
		var n: Array = wn[i]
		var kk := Vector3i(roundi(float(n[0]) * 10.0), roundi(float(n[1]) * 10.0), roundi(float(n[2]) * 10.0))
		if _walk_key.has(kk):
			wi[i] = int(_walk_key[kk])
			continue
		var id := walk_pos.size()
		var p := gta(n[0], n[1], n[2])
		walk_pos.append(p)
		walk_ext.append(float(n[3]))
		var dens := int(n[4]) if n.size() > 4 else 0
		var foot := int(n[5]) if n.size() > 5 else 1
		var blocked := walk_blocked(p, foot, dens)
		walk_weight.append(0.0 if blocked else (float(dens) if dens > 0 else (2.0 if foot else 0.0)))
		walk_adj.append([])
		touched_adj[id] = true
		_walk_key[kk] = id
		wi[i] = id
		_grid_add(_grid, _gk(p, 16.0), id, fresh_walk)
	for e in w2["edges"]:
		var ea := wi[int(e[0])]
		var eb := wi[int(e[1])]
		# (weight 0: a node walk_blocked took out; the export's nodes all weigh 1-7 otherwise)
		if ea == eb or (walk_adj[ea] as Array).has(eb) or walk_weight[ea] == 0.0 or walk_weight[eb] == 0.0:
			continue
		for x in [ea, eb]:
			if not touched_adj.has(x):
				walk_adj[x] = (walk_adj[x] as Array).duplicate()
				touched_adj[x] = true
		(walk_adj[ea] as Array).append(eb)
		(walk_adj[eb] as Array).append(ea)
	for c in w2.get("crossings", []):
		var ca := wi[int(c[0])]
		var cb := wi[int(c[1])]
		var key := Vector2i(mini(ca, cb), maxi(ca, cb))
		if crossing_of.has(key):
			continue
		crossing_of[key] = {"light": _nearest_light(walk_pos[ca].lerp(walk_pos[cb], 0.5)), "nowait": int(c[2]) == 1,
			"axis": (walk_pos[cb] - walk_pos[ca]).normalized()}
	for c in a.get("parked", []):
		var pk := Vector3i(roundi(float(c[0]) * 10.0), roundi(float(c[1]) * 10.0), roundi(float(c[2]) * 10.0))
		if _parked_key.has(pk):
			continue
		_parked_key[pk] = true
		parked.append({"pos": gta(c[0], c[1], c[2]), "yaw": float(c[3]), "model": int(c[4]), "flags": int(c[5]), "group": int(c[6])})
	for s in a.get("scenarios", []):
		var sk := "%s@%d,%d,%d" % [s[0], roundi(float(s[1]) * 10.0), roundi(float(s[2]) * 10.0), roundi(float(s[3]) * 10.0)]
		if _scen_key.has(sk):
			continue
		_scen_key[sk] = true
		scenarios.append({"type": s[0], "pos": gta(s[1], s[2], s[3]), "yaw": float(s[4]), "start": int(s[5]),
			"end": int(s[6]), "prob": int(s[7]), "model_set": s[8], "source": s[9], "ttl": int(s[10]) if s.size() > 10 else 0})

## A tile's junction rows ([area, id, bits] or [area, id, bits, x0, y0, x1, y1, min z, max z], GTA coordinates) onto the
## road nodes loaded with that key (popexport.junction_row). Idempotent (rows repeat in the tiles' margins).
func _merge_junctions(jd: Dictionary) -> int:
	var n := 0
	for r in jd.get("nodes", []):
		var k := "%d:%d" % [int(r[0]), int(r[1])]
		if not _node_key.has(k):
			continue
		var i := int(_node_key[k])
		node_flags[i] = node_flags[i] | ((int(r[2]) & 63) << 8)
		if (r as Array).size() >= 7:
			# (GTA y -> Godot -z: the box's z range is -y1 .. -y0)
			junc_box[i] = Rect2(float(r[3]), -float(r[6]), float(r[5]) - float(r[3]), float(r[6]) - float(r[4]))
		n += 1
	if not OLD_TEMPLATES:
		for t in jd.get("templates", []):
			var k := "%d:%d" % [int(t[0]), int(t[1])]
			if _node_key.has(k):
				_add_template(int(_node_key[k]), t)
	return n

## A junctions.xml template row ([jarea, jid, offset, [durations], [[area, id, x, y, phase, stop, bits, left filter]]])
## onto junction node j: each entrance's stop node by its YND key, else the vehicle node nearest its position (1 m).
func _add_template(j: int, t: Array) -> void:
	var ents: Array = []
	for e in t[4]:
		var s := -1
		var ek := "%d:%d" % [int(e[0]), int(e[1])]
		if _node_key.has(ek):
			s = int(_node_key[ek])
		var pos := gta(float(e[2]), float(e[3]), node_pos[j].y)
		if s < 0:
			s = _node_near(pos, 1.0)
		ents.append([s, pos, int(e[4]), float(e[5]), int(e[6]), int(e[7])])
		if s >= 0:
			stop_tpl[s] = [j, ents.size() - 1]
	var durs := PackedFloat32Array()
	for dd in t[3]:
		durs.append(float(dd))
	junc_tpl[j] = {"offset": float(t[2]), "durs": durs, "ent": ents}

## The road node within r m of p in plan (-1 none).
func _node_near(p: Vector3, r: float) -> int:
	var best := -1
	var bd := r
	for i in node_pos.size():
		var d := Vector2(node_pos[i].x - p.x, node_pos[i].z - p.z).length()
		if d <= bd and absf(node_pos[i].y - p.y) < 4.0:
			bd = d
			best = i
	return best

static func pick(choices: Array, rng: RandomNumberGenerator) -> String:
	var tot := 0.0
	for c in choices:
		tot += float(c[1])
	if tot <= 0.0:
		return ""
	var r := rng.randf() * tot
	for c in choices:
		r -= float(c[1])
		if r <= 0.0:
			return c[0]
	return choices[-1][0]
