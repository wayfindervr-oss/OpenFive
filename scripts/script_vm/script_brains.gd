extends RefCounted
## The script brains: scripts the game starts by itself when the player comes near a world point or an object.
##
## * World points (REGISTER_WORLD_POINT_SCRIPT_BRAIN(script, activation range, brain set), 99 registered by
##   standard_global_init): the map's points are the type-13 2d effects of the ambient IPLs (converter:
##   python -m gta5.worldpoints -> gamedata/script_brains/world_points.json; savegame_bed's six beds, the random
##   events, the launchers...). A point of a registered script starts it once the player is within the activation
##   range, with the point as its arguments (23 slots: f_1 an array of up to 5 points [1, x, y, z, ...], f_17 an
##   array of up to 5 ints [1, the IPL row's last field, ...]; savegame_bed reads f_1[0], re_atmrobbery f_17[0]); the script polls IS_WORLD_POINT_WITHIN_BRAIN_ACTIVATION_RANGE and ends
##   itself once it reads false. A point fires again only after the player has left its range (INFERRED).
## * Object brains (REGISTER_OBJECT_SCRIPT_BRAIN(script, model, percentage, range, -1, brain set): ATMs, vending
##   machines, TVs...): a map-placed object of the model (MapObjects) within range starts the script with the
##   object's handle as its one argument, at most one thread per object; IS_OBJECT_WITHIN_BRAIN_ACTIVATION_RANGE.
## Brain sets are bit groups (1 story, 8 multiplayer, 9 both: INFERRED from which scripts carry them): story mode
## runs set bit 1 only, so no MP brain (AM_MP_*, ob_mp_*) ever starts.

const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")
const WORLD_POINTS := "res://gamedata/script_brains/world_points.json"
const SP_SET := 1
const SCAN_FRAMES := 10  ## how often (frames) the points near the player are checked
const ARG_SLOTS := 23

var host
var world_brains := {}  ## script (lower) -> {name, range, set}
var object_brains := []  ## [{name, model, percent, range, set}]
var enabled_sets := SP_SET
var _points: Array = []  ## [{script (lower), pos: Vector3 (GTA)}]
var _points_loaded := false
var _point_threads := {}  ## point index -> tid
var _point_armed := {}  ## point index -> false once fired, until the player leaves its range
var _thread_point := {}  ## tid -> point index
var _object_threads := {}  ## "model@x,y,z" -> tid
var _thread_object := {}  ## tid -> {handle, pos, range}
var _object_spent := {}  ## "model@x,y,z" -> {key, pos, range}: its script ended in range; waits for the player to leave
var launched: Array = []  ## [frame, script, pos] (diagnostics, the chain harness's log)

func _init(h) -> void:
	host = h

static func _tid(t) -> int:
	return t if t is int else int(t.tid)

func install(vm) -> void:
	vm.register("REGISTER_WORLD_POINT_SCRIPT_BRAIN", func(v, t, a: Array) -> Variant:
		var nm := str(v.read_string(t, a[0]))
		world_brains[nm.to_lower()] = {"name": nm, "range": v.as_float(a[1]), "set": v.as_int(a[2])}
		return null)
	vm.register("REGISTER_OBJECT_SCRIPT_BRAIN", func(v, t, a: Array) -> Variant:
		var nm := str(v.read_string(t, a[0]))
		object_brains.push_back({"name": nm, "model": v.as_int(a[1]) & 0xFFFFFFFF, "percent": v.as_int(a[2]),
			"range": v.as_float(a[3]), "set": v.as_int(a[5]) if a.size() > 5 else SP_SET})
		return null)
	vm.register("IS_WORLD_POINT_WITHIN_BRAIN_ACTIVATION_RANGE", func(_v, t, _a: Array) -> Variant:
		return 1 if point_in_range(_tid(t)) else 0)
	vm.register("IS_OBJECT_WITHIN_BRAIN_ACTIVATION_RANGE", func(v, t, a: Array) -> Variant:
		return 1 if object_in_range(_tid(t), v.as_int(a[0]) if a.size() > 0 else 0) else 0)
	# (script name): the named script's world points that fired and wait for the player to leave fire again (main
	# 0xC0978..0xC09D2: launcher_golf / launcher_Hunting_Ambient, when no thread runs the script and the player is
	# within 209 m of its point). REACTIVATE_NAMED_WORLD_BRAINS_WAITING_TILL_OUT_OF_RANGE (by hash 0x8C0CA18CAAE89A2D,
	# natives_pins.INFERRED; money round 2)
	vm.register("REACTIVATE_NAMED_WORLD_BRAINS_WAITING_TILL_OUT_OF_RANGE", func(v, t, a: Array) -> Variant:
		reactivate(str(v.read_string(t, a[0])))
		return null)
	vm.register("ENABLE_SCRIPT_BRAIN_SET", func(v, _t, a: Array) -> Variant:
		enabled_sets |= v.as_int(a[0]) & SP_SET  # never the MP groups
		return null)
	vm.register("DISABLE_SCRIPT_BRAIN_SET", func(v, _t, a: Array) -> Variant:
		enabled_sets &= ~v.as_int(a[0])
		return null)

func _load_points() -> void:
	_points_loaded = true
	var t := FileAccess.get_file_as_string(WORLD_POINTS)
	var d = JSON.parse_string(t) if not t.is_empty() else null
	if not d is Dictionary:
		if host.story_log:
			host.slog("[scripts] no world points (%s): world-point brains stay off" % WORLD_POINTS)
		return
	for p in d.get("points", []):
		var pos: Array = p.get("pos", [])
		if pos.size() >= 3:
			_points.push_back({"script": str(p.get("script", "")).to_lower(), "pos": Vector3(pos[0], pos[1], pos[2]), "flags": int(p.get("flags", 0))})

## Re-arms the fired world points of a script (no thread of theirs running) so they start again in range.
func reactivate(script_name: String) -> void:
	if not _points_loaded:
		_load_points()
	var nm := script_name.to_lower()
	for i in _points.size():
		if _points[i].script == nm and not _point_threads.has(i):
			_point_armed[i] = true

func _player_gta() -> Vector3:
	var pl = host.player
	if pl == null or not is_instance_valid(pl):
		return Vector3.INF
	var g: Array = NativesWorld.to_gta(NativesWorld.gpos(pl))
	return Vector3(g[0], g[1], g[2])

func point_in_range(tid: int) -> bool:
	if not _thread_point.has(tid):
		return false
	var i: int = _thread_point[tid]
	var br: Dictionary = world_brains.get(_points[i].script, {})
	return not br.is_empty() and _player_gta().distance_to(_points[i].pos) <= float(br.range)

func object_in_range(tid: int, handle := 0) -> bool:
	var o: Dictionary = _thread_object.get(tid, {})
	if o.is_empty() and handle != 0:
		for k in _thread_object:
			if int(_thread_object[k].handle) == handle:
				o = _thread_object[k]
	return not o.is_empty() and _player_gta().distance_to(o.pos) <= float(o.range)

func tick() -> void:
	if world_brains.is_empty() and object_brains.is_empty():
		return
	if host.vm.frame % SCAN_FRAMES != 0:
		return
	if not _points_loaded:
		_load_points()
	var me := _player_gta()
	if me == Vector3.INF:
		return
	var tb := Time.get_ticks_usec()
	for tid in _thread_point.keys():
		if not host.thread_exists(tid):
			_point_threads.erase(_thread_point[tid])
			_thread_point.erase(tid)
	# (main-thread round 7: the points in range, in index order, found by _inside_points; the others re-armed there)
	var kept := not OLD_POINTS
	var order := _inside_points(me) if kept else PackedInt32Array()
	for j in (order.size() if kept else _points.size()):
		var i: int = order[j] if kept else j
		var p: Dictionary = _points[i]
		var br: Dictionary = world_brains.get(p.script, {})
		if br.is_empty() or (int(br.set) & enabled_sets) == 0:
			continue
		var inside: bool = me.distance_to(p.pos) <= float(br.range)
		if not inside:
			_point_armed[i] = true
			continue
		if _point_threads.has(i) or not _point_armed.get(i, true):
			continue
		_point_armed[i] = false
		var args := [0, 1, p.pos.x, p.pos.y, p.pos.z]
		args.resize(ARG_SLOTS)
		for k in range(5, ARG_SLOTS):
			args[k] = 0
		# f_17: the second array (size, then ints): the point's own value (the IPL row's last field, INFERRED;
		# re_atmrobbery 0xC0 reads f_17[0] at its start)
		args[17] = 1
		args[18] = int(p.get("flags", 0))
		var tid: int = host.vm.start_thread(br.name, args)
		if tid > 0:
			_point_threads[i] = tid
			_thread_point[tid] = i
			launched.push_back([host.vm.frame, br.name, p.pos])
			if host.story_log:
				host.slog("[scripts] brain %s started at the world point %s (%.0f m)" % [br.name, str(p.pos), me.distance_to(p.pos)])
	var to := Time.get_ticks_usec()
	FrameProbe.add("brains.points", to - tb)   # (main-thread round 7: the scan's parts)
	_tick_objects(me)
	FrameProbe.add("brains.objects", Time.get_ticks_usec() - to)

## Main-thread round 7 (11-16): every 10 frames the scan above looked up each of the 452 world points' brain by its
## script's name, built an empty dictionary for the points of unregistered scripts, and wrote "armed" for every point out
## of range. Now the points are grouped by script once (made again when the list is another or grows); per scan each
## script's brain is looked up once, its points' distances are tested on packed positions, a fired point out of range is
## re-armed (a point never fired reads armed by default: the same answer), and the points in range come back in index
## order, so the threads start in the same order with the same arguments. The scan's own tests then run on them as
## before. QC_OLD_BRAIN_POINTS=1: every point, as before.
static var OLD_POINTS := OS.get_environment("QC_OLD_BRAIN_POINTS") == "1"
var _grp_src: Array = []
var _grp_n := -1
var _grp_names := PackedStringArray()
var _grp_idx: Array = []       ## [PackedInt32Array] per script, ascending
var _grp_pos: Array = []       ## [PackedVector3Array] per script, in the same order
var grp_rebuilds := 0          ## (tests, measurement)

func _group_points() -> void:
	if is_same(_grp_src, _points) and _grp_n == _points.size():
		return
	_grp_src = _points
	_grp_n = _points.size()
	grp_rebuilds += 1
	var at := {}
	_grp_names = PackedStringArray()
	_grp_idx = []
	_grp_pos = []
	for i in _points.size():
		var s: String = _points[i].script
		var g: Variant = at.get(s)
		if g == null:
			g = _grp_names.size()
			at[s] = g
			_grp_names.append(s)
			_grp_idx.append(PackedInt32Array())
			_grp_pos.append(PackedVector3Array())
		var ia: PackedInt32Array = _grp_idx[g]
		ia.append(i)
		_grp_idx[g] = ia
		var pa: PackedVector3Array = _grp_pos[g]
		pa.append(_points[i].pos)
		_grp_pos[g] = pa

## The points within their brain's range (registered, its set on), ascending; fired points out of range re-armed.
func _inside_points(me: Vector3) -> PackedInt32Array:
	_group_points()
	var out := PackedInt32Array()
	for g in _grp_names.size():
		var br: Dictionary = world_brains.get(_grp_names[g], {})
		if br.is_empty() or (int(br.set) & enabled_sets) == 0:
			continue
		var r := float(br.range)
		var ia: PackedInt32Array = _grp_idx[g]
		var pa: PackedVector3Array = _grp_pos[g]
		for k in ia.size():
			if me.distance_to(pa[k]) <= r:
				out.append(ia[k])
			elif not _point_armed.get(ia[k], true):
				_point_armed[ia[k]] = true
	out.sort()
	return out

static var OLD_OBJECTS := OS.get_environment("QC_OLD_BRAIN_OBJECTS") == "1"
const OBJECT_OUT_M := 50.0   ## INFERRED (a prop's streaming range beyond its brain's)

func _tick_objects(me: Vector3) -> void:
	for tid in _thread_object.keys():
		if not host.thread_exists(tid):
			var o: Dictionary = _thread_object[tid]
			_object_threads.erase(o.key)
			_thread_object.erase(tid)
			# a script that ended itself while the player is still in range is not started again until the player has
			# left the range, the world points' rule (round 12: ob_tv ended on its first frames by the showroom TV and
			# was restarted every 10 frames for the whole of armenian2; INFERRED)
			if me.distance_to(o.pos) <= float(o.range):
				_object_spent[o.key] = o
	# (long sessions, 12-24) the object goes once the player is well out of its range, as the game's streaming removes it:
	# laptop_trigger never asks its brain's range from outside, it ends when its laptop is gone. Ours were there for good:
	# 10 of them (office laptops a drive passed) ran for 14 min of the user's session, scripts.vm 2.4 -> 7 ms, until his
	# death ended them. A script that ends on the range has ended before this. QC_OLD_BRAIN_OBJECTS=1: they stay
	if not OLD_OBJECTS:
		for tid in _thread_object:
			var o: Dictionary = _thread_object[tid]
			if not o.has("out") and me.distance_to(o.pos) > float(o.range) + OBJECT_OUT_M:
				o["out"] = true
				host.delete_entity(int(o.handle))
	for key in _object_spent.keys():
		var sp: Dictionary = _object_spent[key]
		if me.distance_to(sp.pos) > float(sp.range):
			_object_spent.erase(key)
	if object_brains.is_empty() or not MapObjects.available():
		return
	for b in object_brains:
		if (int(b.set) & enabled_sets) == 0:
			continue
		for pl in MapObjects.all_near(int(b.model), me, float(b.range)):
			var key := "%08x@%.1f,%.1f,%.1f" % [int(b.model), pl[0], pl[1], pl[2]]
			if _object_threads.has(key) or _object_spent.has(key):
				continue
			var h: int = host.map_object(int(b.model), Vector3(pl[0], pl[1], pl[2]), 0.5)
			if h == 0:
				continue
			var tid: int = host.vm.start_thread(b.name, [h])
			if tid > 0:
				_object_threads[key] = tid
				_thread_object[tid] = {"key": key, "handle": h, "pos": Vector3(pl[0], pl[1], pl[2]), "range": float(b.range)}
				launched.push_back([host.vm.frame, b.name, Vector3(pl[0], pl[1], pl[2])])
				if host.story_log:
					host.slog("[scripts] brain %s started for the object %s" % [b.name, key])
