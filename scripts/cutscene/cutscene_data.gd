class_name CutsceneData
extends RefCounted
## One exported cutscene (converter/gta5/cutexport.py -> res://gamedata/cutscenes/<name>/):
## scene.json (scene frame, objects, events, subtitles, audio, sections) and the section clips
## (sections/<n>.qcs: QCS1, u32 raw size, zlib stream of u32 JSON length + JSON + float32 blob).
##
## Section clips become, per object: a Godot Animation of its bone tracks (peds: "Skeleton3D:<bone>",
## faces baked into FACIAL_ / FB_ tracks of the same animation), and its mover / camera keys for
## direct sampling. The keys arrive in Animation's own `tracks/N/keys` layouts, so building a
## section is native slicing, no per-key GDScript work. Sections are loaded on demand (the next
## one on a worker thread) and only a few are kept, like the game streams cutscene sections.
##
## Times: the cutscene clock t (0 .. duration) is clip time t + clip_start (iRangeStart / 30 fps);
## sections are consecutive in clip time.

const ROOT := "res://gamedata/cutscenes"
const KEEP_SECTIONS := 3

var name := ""
var scene: Dictionary = {}
var dir := ""
var objects := {}  # id (int) -> object Dictionary from scene.json
var duration := 0.0
var clip_start := 0.0
var _starts := PackedFloat32Array()
var _cache := {}  # section n -> Dictionary
var _order: Array = []  # LRU of cached sections
var _pending := {}  # n -> [WorkerThreadPool task id, job {"taken": whether someone has begun to load it}]
var _results := {}  # n -> Dictionary (filled by worker tasks)
var _lock := Mutex.new()
static var _left: Array[int] = []     ## tasks nobody waits for (their job was taken here): collected once they have run
static var caller_loads := 0          ## (tests) sections read by the caller of section(), not on a worker

static func exists(cut_name: String) -> bool:
	return FileAccess.file_exists(ROOT.path_join(cut_name.to_lower()).path_join("scene.json"))

static func open(cut_name: String) -> CutsceneData:
	var d := CutsceneData.new()
	d.name = cut_name.to_lower()
	d.dir = ROOT.path_join(d.name)
	var t := FileAccess.get_file_as_string(d.dir.path_join("scene.json"))
	var doc = JSON.parse_string(t) if not t.is_empty() else null
	if not doc is Dictionary:
		return null
	d.scene = doc
	d.duration = float(doc.get("duration", 0.0))
	d.clip_start = float(doc.get("clip_start", 0.0))
	for o in doc.get("objects", []):
		d.objects[int(o["id"])] = o
	for s in doc.get("sections", []):
		d._starts.push_back(float(s["start"]))
	return d

func section_count() -> int:
	return _starts.size()

## Section holding clip time `ct` (clip time = cutscene time + clip_start).
func section_at(ct: float) -> int:
	if _starts.is_empty():
		return -1
	return clampi(_starts.bsearch(ct, false) - 1, 0, _starts.size() - 1) if ct >= _starts[0] else 0

func section_start(n: int) -> float:
	return _starts[n] if n >= 0 and n < _starts.size() else 0.0

## Camera cut times (cutscene clock), sorted.
func camera_cuts() -> PackedFloat32Array:
	var out := PackedFloat32Array()
	for c in scene.get("camera_cuts", []):
		out.push_back(float(c))
	out.sort()
	return out

## The section's clips, loading it now if needed (waits for a prefetch that has begun; one still in the pool's queue is
## read here instead: 12-24, that queue can be seconds long on the headset while the world streams).
func section(n: int) -> Dictionary:
	if n < 0 or n >= _starts.size():
		return {}
	if _cache.has(n):
		_order.erase(n)
		_order.push_back(n)
		return _cache[n]
	var p: Array = _pending.get(n, [])
	var sec: Dictionary
	_pending.erase(n)
	if not p.is_empty() and not _take(p[1]):
		FrameProbe.wait_task(p[0], "cutscene_data")
		_lock.lock()
		sec = _results.get(n, {})
		_results.erase(n)
		_lock.unlock()
	else:
		if not p.is_empty():
			_left.append(p[0])
		caller_loads += 1
		sec = load_section(n)
	_cache[n] = sec
	_order.push_back(n)
	while _order.size() > KEEP_SECTIONS:
		_cache.erase(_order.pop_front())
	return sec

## Starts loading section n on a worker thread (no-op when cached or pending).
func prefetch(n: int) -> void:
	if n < 0 or n >= _starts.size() or _cache.has(n) or _pending.has(n):
		return
	_reap()
	var job := {"taken": false}
	_pending[n] = [LoaderWatch.add_task(func() -> void:
		if not _take(job):
			return
		var s := load_section(n)
		_lock.lock()
		_results[n] = s
		_lock.unlock()), job]

## True for the first to ask: that one loads the section.
func _take(job: Dictionary) -> bool:
	_lock.lock()
	var mine := not bool(job["taken"])
	job["taken"] = true
	_lock.unlock()
	return mine

static func _reap() -> void:
	for i in range(_left.size() - 1, -1, -1):
		if WorkerThreadPool.is_task_completed(_left[i]):
			WorkerThreadPool.wait_for_task_completion(_left[i])
			_left.remove_at(i)

## Waits for the section loads still running on worker threads (before the data is dropped); the queued ones are let go.
func wait_all() -> void:
	for n in _pending.keys():
		var p: Array = _pending[n]
		if _take(p[1]):
			_left.append(p[0])
		else:
			FrameProbe.wait_task(p[0], "cutscene_data")
	_pending.clear()
	_reap()

## Reads and builds one section: {"length", "clips": {id: {"anim": Animation (bone tracks) or null,
## "mover": [times, PackedVector3Array, rot keys], "cam": {...}, "floats": {track: [times, values]}}}}.
func load_section(n: int) -> Dictionary:
	var path := dir.path_join("sections/%d.qcs" % n)
	var raw := FileAccess.get_file_as_bytes(path)
	if raw.size() < 8 or raw.slice(0, 4).get_string_from_ascii() != "QCS1":
		return {}
	var body := raw.slice(8).decompress(raw.decode_u32(4), FileAccess.COMPRESSION_DEFLATE)
	var hl := body.decode_u32(0)
	var header = JSON.parse_string(body.slice(4, 4 + hl).get_string_from_utf8())
	if not header is Dictionary:
		return {}
	var blob := body.slice(4 + hl).to_float32_array()
	var out := {"length": float(header.get("length", 0.0)), "start": float(header.get("start", 0.0)), "clips": {}}
	for id in header["clips"]:
		var c: Dictionary = header["clips"][id]
		out["clips"][int(id)] = _build_clip(c, blob)
	return out

static func _build_clip(c: Dictionary, blob: PackedFloat32Array) -> Dictionary:
	var a: Animation = null
	var res := {"length": float(c.get("length", 0.0)), "clip": c.get("clip", "")}
	for tr in c["tracks"]:
		var kind: String = tr[0]
		var bone: String = tr[1]
		var keys := blob.slice(int(tr[2]), int(tr[2]) + int(tr[3]))
		match kind:
			"rot", "pos", "scale":
				if bone.begins_with("#"):
					res.get_or_add("bones", {})[bone + ":" + kind] = keys  # props / vehicles: by bone tag
					continue
				if a == null:
					a = Animation.new()
					a.length = maxf(float(c.get("length", 0.0)), 1e-3)
				var ty := Animation.TYPE_ROTATION_3D if kind == "rot" else (Animation.TYPE_POSITION_3D if kind == "pos" else Animation.TYPE_SCALE_3D)
				var i := a.add_track(ty)
				a.track_set_path(i, NodePath("Skeleton3D:" + bone))
				a.set("tracks/%d/keys" % i, keys)
			"mover_pos", "mover_rot", "cam_pos", "cam_rot":
				res[kind] = keys
			"float":
				res.get_or_add("floats", {})[bone] = keys
	res["anim"] = a
	return res

# -- sampling ([t, 1, x, y, z(, w)] keys) ---------------------------------------------------------
static func _find(keys: PackedFloat32Array, stride: int, t: float) -> Vector2i:
	var n := keys.size() / stride
	if n <= 1:
		return Vector2i(0, 0)
	# keys are evenly spaced except for constant tracks (one key): a direct guess, then a short walk
	var t0 := keys[0]
	var t1 := keys[(n - 1) * stride]
	var i := clampi(int((t - t0) / maxf(t1 - t0, 1e-6) * (n - 1)), 0, n - 2)
	while i > 0 and keys[i * stride] > t:
		i -= 1
	while i < n - 2 and keys[(i + 1) * stride] <= t:
		i += 1
	return Vector2i(i, i + 1)

static func sample_pos(keys: PackedFloat32Array, t: float) -> Vector3:
	if keys.size() < 5:
		return Vector3.ZERO
	var ij := _find(keys, 5, t)
	var a := Vector3(keys[ij.x * 5 + 2], keys[ij.x * 5 + 3], keys[ij.x * 5 + 4])
	if ij.x == ij.y:
		return a
	var b := Vector3(keys[ij.y * 5 + 2], keys[ij.y * 5 + 3], keys[ij.y * 5 + 4])
	var ta := keys[ij.x * 5]
	var tb := keys[ij.y * 5]
	return a.lerp(b, clampf((t - ta) / maxf(tb - ta, 1e-6), 0.0, 1.0))

static func sample_rot(keys: PackedFloat32Array, t: float) -> Quaternion:
	if keys.size() < 6:
		return Quaternion.IDENTITY
	var ij := _find(keys, 6, t)
	var a := Quaternion(keys[ij.x * 6 + 2], keys[ij.x * 6 + 3], keys[ij.x * 6 + 4], keys[ij.x * 6 + 5]).normalized()
	if ij.x == ij.y:
		return a
	var b := Quaternion(keys[ij.y * 6 + 2], keys[ij.y * 6 + 3], keys[ij.y * 6 + 4], keys[ij.y * 6 + 5]).normalized()
	var ta := keys[ij.x * 6]
	var tb := keys[ij.y * 6]
	return a.slerp(b, clampf((t - ta) / maxf(tb - ta, 1e-6), 0.0, 1.0))

static func sample_float(keys: PackedFloat32Array, t: float, def := 0.0) -> float:
	if keys.size() < 2:
		return def
	var ij := _find(keys, 2, t)
	if ij.x == ij.y:
		return keys[1]
	var ta := keys[ij.x * 2]
	var tb := keys[ij.y * 2]
	return lerpf(keys[ij.x * 2 + 1], keys[ij.y * 2 + 1], clampf((t - ta) / maxf(tb - ta, 1e-6), 0.0, 1.0))

## The clip's root relative to the scene frame at section-local time t (identity without a mover).
static func mover(clip: Dictionary, t: float) -> Transform3D:
	var p: PackedFloat32Array = clip.get("mover_pos", PackedFloat32Array())
	var r: PackedFloat32Array = clip.get("mover_rot", PackedFloat32Array())
	return Transform3D(Basis(sample_rot(r, t)), sample_pos(p, t))

## The camera in the scene frame (basis: Godot camera axes, looking along -Z) at section-local t.
static func camera(clip: Dictionary, t: float) -> Transform3D:
	var p: PackedFloat32Array = clip.get("cam_pos", PackedFloat32Array())
	var r: PackedFloat32Array = clip.get("cam_rot", PackedFloat32Array())
	return Transform3D(Basis(sample_rot(r, t)), sample_pos(p, t))

## Vertical field of view (degrees, camera track 27) at section-local t.
static func camera_fov(clip: Dictionary, t: float) -> float:
	var f: Dictionary = clip.get("floats", {})
	return sample_float(f.get("27", PackedFloat32Array()), t, 50.0)
