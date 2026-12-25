extends RefCounted
## Rayfire map objects (missions round 20): the map's scripted destructions (CMapTypes.compositeEntityTypes: the stilt
## house family3 pulls off its hillside, the meth trailer, the trailer park, the prologue's vault door, Michael's TV).
## GET_RAYFIRE_MAP_OBJECT(x, y, z, radius, name) finds a placed composite of that name (gamedata/map_objects.json
## "rayfire": `python -m gta5.mapobjects --rayfire`), DOES_RAYFIRE_MAP_OBJECT_EXIST, GET / SET_STATE_OF_RAYFIRE_MAP_OBJECT
## and GET_RAYFIRE_MAP_OBJECT_ANIM_PHASE drive its state. The scripts call the five by hash (unnamed in this build:
## natives_pins INFERRED, the evidence there and in ysc_pins).
##
## States as GET answers them (nativedb: "subtract 1 to get the real state", SET 2 = just spawned, 4 = beginning of
## the animation, 6 = start the animation, 9 = end of the animation; family3's pull (func 0x23BE0) reads each answer
## back): START 3 (placed, the start ymap), PRIMED 5 (SET 4), ANIMATING 7 (SET 6, or SET 13 resuming), PAUSED 12
## (SET 12), ENDED 10 (SET 9 / SET 10, or the animation reaching its end). Any other SET s reads back s + 1. INFERRED
## from those uses: the pause / resume pair (12 / 13) and SET 3 / SET 10 (the shared building-state library, 256
## scripts: SET 3 resets, SET 10 when not already 6-8).
##
## The animation phase runs 0..1 over the composite's clip length (gamedata/anims/<name>: des_stilthouse 19.27 s) at
## 1x while ANIMATING; at 1 the object ENDS (phase back to 0, nativedb). The collapse is not drawn yet: the world shows
## the start state's ymap (build_scene), the end ymap's swap and the animated pieces (des_stilthouse_root*, 520 object
## tracks) are a world / fidelity item. Each SET is logged on the host's UI call stream ("rayfire") for the world side.

const START := 3
const PRIMED := 5
const ANIMATING := 7
const ENDED := 10
const PAUSED := 12
const DEFAULT_LENGTH := 10.0  ## s, a composite with no exported clip (INFERRED)
const HANDLE_BASE := 0x52460000  ## rayfire handles: outside the host's entity handles

static var objects := {}  ## handle -> {name, at (GTA Vector3), state, phase, length}
static var _by_key := {}  ## "name@index" -> handle
static var _doc := {}
static var _loaded := false
static var _lengths := {}

static func reset() -> void:
	objects.clear()
	_by_key.clear()

## The two JSON lists (the clip index is 4 MB) are read on a worker as the scripts start: Prologue1's first
## GET_RAYFIRE_MAP_OBJECT parsed them in its own frame (12-24, headset: 681 ms). QC_OLD_RAYFIRE_SYNC=1: before.
static var OLD_SYNC := OS.get_environment("QC_OLD_RAYFIRE_SYNC") == "1"
static var _task := -1
static var _read := []   ## the worker's [doc, lengths]

static func _prefetch() -> void:
	if OLD_SYNC or _loaded or _task >= 0:
		return
	_task = LoaderWatch.add_task(func() -> void: _read = [_read_doc(), _read_lengths()], false, "rayfire lists")

static func _ensure() -> void:
	if _loaded:
		return
	_loaded = true
	if _task >= 0:
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1
		_doc = _read[0]
		_lengths = _read[1]
		_read = []
		return
	_doc = _read_doc()

static func _read_doc() -> Dictionary:
	var t := FileAccess.get_file_as_string("res://gamedata/map_objects.json")
	var d = JSON.parse_string(t) if not t.is_empty() else null
	return d.get("rayfire", {}) if d is Dictionary else {}

static func _read_lengths() -> Dictionary:
	var out := {"_": 0.0}
	var t := FileAccess.get_file_as_string("res://gamedata/anims/index.json")
	var d = JSON.parse_string(t) if not t.is_empty() else null
	if d is Dictionary:
		var dicts: Dictionary = d.get("dictionaries", {})
		for k in dicts:
			if not String(k).begins_with("des_"):
				continue
			var m := 0.0
			for c in (dicts[k] as Dictionary).get("clips", {}).values():
				m = maxf(m, float(c.get("length", 0.0)))
			out[String(k)] = m
	return out

static func available() -> bool:
	_ensure()
	return not _doc.is_empty()

static func install(vm, host) -> void:
	reset()
	_prefetch()
	# (x, y, z, radius, name) -> object (0: none near)
	vm.register("GET_RAYFIRE_MAP_OBJECT", func(v, t, a: Array) -> Variant:
		return find(v.read_string(t, a[4]), Vector3(v.as_float(a[0]), v.as_float(a[1]), v.as_float(a[2])), v.as_float(a[3])))
	vm.register("DOES_RAYFIRE_MAP_OBJECT_EXIST", func(v, _t, a: Array) -> Variant:
		return 1 if objects.has(v.as_int(a[0])) else 0)
	vm.register("GET_STATE_OF_RAYFIRE_MAP_OBJECT", func(v, _t, a: Array) -> Variant:
		return int(objects.get(v.as_int(a[0]), {}).get("state", 0)))
	vm.register("SET_STATE_OF_RAYFIRE_MAP_OBJECT", func(v, _t, a: Array) -> Variant:
		var h: int = v.as_int(a[0])
		if objects.has(h):
			set_state(h, v.as_int(a[1]))
			var o: Dictionary = objects[h]
			host.ui_called.emit("rayfire", {"call": "SET_STATE_OF_RAYFIRE_MAP_OBJECT", "name": o.name,
				"pos": [o.at.x, o.at.y, o.at.z], "set": v.as_int(a[1]), "state": o.state})
		return null)
	vm.register("GET_RAYFIRE_MAP_OBJECT_ANIM_PHASE", func(v, _t, a: Array) -> Variant:
		return v.f32(float(objects.get(v.as_int(a[0]), {}).get("phase", 0.0))))

## The handle of the placed composite `name` nearest `at` (GTA) within radius; 0 when none.
static func find(name: String, at: Vector3, radius: float) -> int:
	_ensure()
	var nm := name.to_lower()
	var e: Dictionary = _doc.get("%08x" % (YscVm.joaat(nm) & 0xFFFFFFFF), {})
	var best := -1
	var bd := radius * radius
	var places: Array = e.get("at", [])
	for i in places.size():
		var p: Array = places[i]
		var d := Vector3(p[0], p[1], p[2]).distance_squared_to(at)
		if d <= bd:
			bd = d
			best = i
	if best < 0:
		return 0
	var key := "%s@%d" % [nm, best]
	if _by_key.has(key):
		return int(_by_key[key])
	var h := HANDLE_BASE + _by_key.size() + 1
	_by_key[key] = h
	var p: Array = places[best]
	objects[h] = {"name": nm, "at": Vector3(p[0], p[1], p[2]), "state": START, "phase": 0.0, "length": clip_length(nm)}
	return h

static func set_state(h: int, s: int) -> void:
	var o: Dictionary = objects[h]
	match s:
		2, 3:
			o.state = START
			o.phase = 0.0
		4:
			o.state = PRIMED
			o.phase = 0.0
		6, 13:
			o.state = ANIMATING
		9, 10:
			o.state = ENDED
			o.phase = 0.0
		12:
			o.state = PAUSED
		_:
			o.state = s + 1

## Each frame: animating objects advance their phase; at the clip's end they end.
static func tick(delta: float) -> void:
	if _task >= 0 and WorkerThreadPool.is_task_completed(_task):
		_ensure()
	for h in objects:
		var o: Dictionary = objects[h]
		if int(o.state) != ANIMATING:
			continue
		o.phase = float(o.phase) + delta / maxf(float(o.length), 0.1)
		if float(o.phase) >= 1.0:
			o.state = ENDED
			o.phase = 0.0

## The composite's clip length: the longest clip of its exported dictionary (gamedata/anims/<name>).
static func clip_length(name: String) -> float:
	_ensure()
	if _lengths.is_empty():
		_lengths = _read_lengths()
	var l := float(_lengths.get(name, 0.0))
	return l if l > 0.0 else DEFAULT_LENGTH
