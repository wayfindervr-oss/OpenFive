extends RefCounted
## Stability round 15: the map's pipeline variants learned across sessions. Godot compiles a pipeline per
## (material shader, vertex format, primitive, pass ...) the first time something draws with it; the loading screen's
## warm-up (pipeline_warmup.gd) draws a sample of the pack's units, and everything the sample missed compiled in
## play (the 10-21 headset session: 1.1-2.2 s render frames while driving into new areas, "pipelines +10..+14";
## the desktop drive ~110-150 compilations after the fade-in). Each unit the streamer shows is reduced to its
## surfaces' signatures (shader, vertex format, primitive, shadow casting); a signature not drawn before this session
## records that unit as its representative in user://pipeline_warm_units.json, and the next session's warm-up draws
## those units too, behind its loading screen. The list keeps working across APK updates (it names units, not
## compiled code): a new APK's shaders then compile for them under the loading screen, not in play.
## QC_WARM_LIST=0 turns it off (neither read nor written).

static var path := "user://pipeline_warm_units.json"   ## (tests point it elsewhere)
const VERSION := 1
## at most this many units are drawn from the list (the oldest signatures first): its loads lengthen the loading
## screen (the sample's 96 units: 4.7 s of the 10-21 session's warm-up)
const MAX_UNITS := 160
const SAVE_EVERY_S := 20.0

static var enabled := OS.get_environment("QC_WARM_LIST") != "0"
static var _known := {}        ## signature -> true (drawn this session or listed)
static var _units: Array = []  ## [{path, shadow, lod, sigs}] in the order they were found
static var _loaded := false
static var _dirty := false
static var _last_save := 0
static var _save_task := -1
static var new_this_session := 0

static func _load() -> void:
	if _loaded:
		return
	_loaded = true
	if not enabled or not FileAccess.file_exists(path):
		return
	var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	if not d is Dictionary or int(d.get("version", 0)) != VERSION:
		return
	for e in d.get("units", []):
		if e is Dictionary and e.has("path"):
			_units.append(e)
			for s in e.get("sigs", []):
				_known[str(s)] = true

## The listed units the warm-up should draw: [[path, shadow, lod], ...] (those still in the mounted pack).
static func units() -> Array:
	_load()
	var out: Array = []
	for e in _units:
		if out.size() >= MAX_UNITS:
			break
		var p := str(e["path"])
		if ResourceLoader.exists(p):
			out.append([p, bool(e.get("shadow", true)), bool(e.get("lod", false))])
	return out

## The signatures of a mesh's surfaces as a unit draws them.
static func signatures(mesh: Mesh, shadow: bool) -> PackedStringArray:
	var out := PackedStringArray()
	if mesh == null:
		return out
	var am := mesh as ArrayMesh
	for s in mesh.get_surface_count():
		var mat := mesh.surface_get_material(s)
		var fmt := am.surface_get_format(s) if am != null else 0
		var prim := am.surface_get_primitive_type(s) if am != null else 3
		out.append("%s|%d|%d|%d" % [_mat_key(mat), fmt, prim, 1 if shadow else 0])
	# frame-rate round 2: a unit cut into pieces (UnitPieces) draws their surfaces too
	if mesh.has_meta(&"qc_pieces"):
		for p in mesh.get_meta(&"qc_pieces"):
			out.append_array(signatures(p as Mesh, shadow))
	return out

static func _mat_key(m: Material) -> String:
	if m == null:
		return "-"
	var k := ""
	if m is ShaderMaterial:
		var sh := (m as ShaderMaterial).shader
		k = (sh.resource_path if sh != null and not sh.resource_path.is_empty() else "rt%d" % (sh.get_instance_id() if sh != null else 0))
	else:
		k = m.get_class()
	if m.next_pass != null:
		k += "+" + _mat_key(m.next_pass)
	return k

## A unit drawn by the warm-up: its signatures count as covered this session.
static func covered(mesh: Mesh, shadow: bool) -> void:
	if not enabled:
		return
	_load()
	for s in signatures(mesh, shadow):
		_known[s] = true

## A unit the streamer shows in play: a signature not covered yet makes it a representative for the next session.
static func note(unit_path: String, mesh: Mesh, shadow: bool, lod: bool) -> void:
	if not enabled:
		return
	_load()
	var fresh := PackedStringArray()
	for s in signatures(mesh, shadow):
		if not _known.has(s):
			_known[s] = true
			fresh.append(s)
	if fresh.is_empty():
		return
	_units.append({"path": unit_path, "shadow": shadow, "lod": lod, "sigs": Array(fresh)})
	new_this_session += fresh.size()
	_dirty = true
	var now := Time.get_ticks_msec()
	if now - _last_save > SAVE_EVERY_S * 1000.0:
		save()

## Written on a worker (a small JSON).
static func save() -> void:
	if not _dirty or not enabled:
		return
	if _save_task != -1 and not WorkerThreadPool.is_task_completed(_save_task):
		return
	if _save_task != -1:
		WorkerThreadPool.wait_for_task_completion(_save_task)
	_dirty = false
	_last_save = Time.get_ticks_msec()
	var text := JSON.stringify({"version": VERSION, "units": _units.duplicate(true)})
	var file := path
	_save_task = LoaderWatch.add_task(func() -> void:
		var f := FileAccess.open(file, FileAccess.WRITE)
		if f != null:
			f.store_string(text), false, "pipeline warm list save")

## Waits for a save in flight (tests, the session's end).
static func flush() -> void:
	if _save_task != -1:
		WorkerThreadPool.wait_for_task_completion(_save_task)
		_save_task = -1

## Forgets this session's state (tests).
static func reset() -> void:
	flush()
	_known = {}
	_units = []
	_loaded = false
	_dirty = false
	_last_save = 0
	new_this_session = 0

static func size() -> int:
	_load()
	return _units.size()
