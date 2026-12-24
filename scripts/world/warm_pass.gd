extends Node3D
## Frontload round: the one-time pipeline pass of a new install (converter/FORMATS.md "Frontload: main thread and
## ready-made assets"). The shader baker ships every run-time shader code as SPIR-V, but the GPU driver still turns
## each (shader variant, vertex format, render pass) into a pipeline (SPIR-V -> Adreno binary) the first time
## something draws with it; Godot keeps those in its pipeline cache (user://vulkan) from then on. The first session
## after an install compiled them in play (the 10-22 headset log: `pipelines +5..+24` in 1-2 s render frames).
##
## So once per (APK, packs) key, behind the first loading screen, PipelineWarmup runs this pass after its own sample:
## every material of the bake list (res://shader_bake/bake_materials.scn: one material per code the census saw, the
## same codes the run time builds) is drawn on the vertex formats of its family, a few frames each, in batches:
##   vehicle codes on the pooled cars' surface formats, ped codes on the pooled peds' (skinned, through their own
##   skeletons), weapon codes on the held weapons' formats, every other code on the static formats (a box and the
##   warm-up's map units);
## plus every effect of the warm list's effect set (the vehicles' fx, the explosions, the weapons'). The loading screen
## stays up meanwhile (the game's own); the pass ends after MAX_S whatever is left, and logs
##   [warm_pass] key <k>: <m> materials x formats = <n> draws in <b> batches, effects <e>; <p> pipelines compiled in <t> s
## The key (user://warm_pass.json) is the Godot version, the APK's bake list (its file's md5) and the mounted packs'
## names, sizes and dates; a later launch with the same key skips the pass ("[warm_pass] skipped: key unchanged").
## QC_WARM_PASS=1 forces it, =0 turns it off.

const KEY_PATH := "user://warm_pass.json"
const BAKE_SCENES := ["res://shader_bake/bake_materials.scn", "res://shader_bake/bake_materials.tscn"]
## The headset's packs (quest_world.gd mounts them from there); the desktop's are in build/ (QC_* overrides)
const DEVICE_PACKS := "/sdcard/Android/data/com.questcity.game/files"
const MAX_S := 60.0
const BATCH := 12            ## draws added at once (frontload: 48 until the 10-22 headset kill)
const BATCH_FRAMES := 3      ## frames a batch stays (the pipelines compile at its first draw)
const QUIET_FRAMES := 2      ## and until this many frames compiled nothing new
const BATCH_MAX_FRAMES := 90 ## (a batch never holds longer)
const FORMATS_PER_FAMILY := 6
const PROXY_SCALE := 0.01

var stats := {"materials": 0, "formats": 0, "draws": 0, "batches": 0, "effects": 0, "pipelines": 0}
var _todo: Array = []         ## [Material, sample] (sample: Mesh, or a MeshInstance3D to copy with its skin)
var _live: Array[Node] = []
var _fx: Array = []
var _t0 := 0
var _pipes0 := 0
var _frames := 0
var _quiet := 0
var _pipes_last := -1
var _origin := Vector3.ZERO
var _basis := Basis()
var _done := false
var _key := ""
var _held: Array = []         ## the bake scene's materials (kept until the pass ends)

## True when the pass should run this launch (QC_WARM_PASS=1 / =0 overrides).
static func due() -> bool:
	var env := OS.get_environment("QC_WARM_PASS")
	if env == "0":
		return false
	if env == "1":
		return true
	# headset: off (opt-in only with a `--warm-pass` command-line arg) until the pass is memory-safe. On 10-22 17:44 it
	# started after a 265 s load, built every material at once and the app was killed ~17 s later (memory).
	if OS.has_feature("android") and not "--warm-pass" in OS.get_cmdline_user_args() and not "--warm-pass" in OS.get_cmdline_args():
		return false
	return bake_scene() != "" and saved_key() != key()

static func bake_scene() -> String:
	for p in BAKE_SCENES:
		if ResourceLoader.exists(p):
			return p
	return ""

## Godot version + the bake list's md5 + every mounted pack's name, size and date.
static func key() -> String:
	var parts: Array = [Engine.get_version_info().get("string", "")]
	var bs := bake_scene()
	parts.append(FileAccess.get_md5(bs) if bs != "" else "-")
	parts.append(ProjectSettings.get_setting("application/config/version", ""))
	for p in pack_files():
		parts.append("%s:%d:%d" % [p.get_file(), FileAccess.get_size(p), FileAccess.get_modified_time(p)])
	return ";".join(parts).md5_text()

static func pack_files() -> PackedStringArray:
	var out := PackedStringArray()
	var dir := DEVICE_PACKS if OS.has_feature("android") else ProjectSettings.globalize_path("res://build")
	if not OS.has_feature("android") and not DirAccess.dir_exists_absolute(dir):
		dir = ProjectSettings.globalize_path("res://build")
	var d := DirAccess.open(dir)
	if d == null:
		return out
	var names := Array(d.get_files()).filter(func(f: String) -> bool: return f.begins_with("questcity_") and f.ends_with(".pck"))
	names.sort()
	for f in names:
		out.append(dir.path_join(f))
	return out

static func saved_key() -> String:
	var f := FileAccess.open(KEY_PATH, FileAccess.READ)
	if f == null:
		return ""
	var d: Variant = JSON.parse_string(f.get_as_text())
	return str((d as Dictionary).get("key", "")) if d is Dictionary else ""

static func save_key(k: String, info: Dictionary) -> void:
	var f := FileAccess.open(KEY_PATH, FileAccess.WRITE)
	if f != null:
		var d := info.duplicate()
		d["key"] = k
		f.store_string(JSON.stringify(d, "\t"))

## Family of a bake material by its code's uniforms (the run-time builders' own names): vehicle (VehicleMaterials:
## dirt_tex; VehicleMerge: has_font_normal), weapon (WeaponMaterials: pal_tex), ped (PedMaterials: the single
## albedo_tex / normal_tex / spec_tex + bumpiness set, or PedMerge's albedo_tex_0 ...), else static.
static func family(m: Material) -> String:
	var sm := m as ShaderMaterial
	if sm == null or sm.shader == null:
		return "static"
	var code := sm.shader.code
	if code.contains("shader_type particles") or code.contains("shader_type canvas_item") or code.contains("shader_type sky") \
			or code.contains("shader_type fog"):
		return "none"
	if code.contains("dirt_tex") or code.contains("has_font_normal"):
		return "vehicle"
	if code.contains("pal_tex"):
		return "weapon"
	if code.contains("albedo_tex_0") or (code.contains("uniform sampler2D albedo_tex") and code.contains("bumpiness")):
		return "ped"
	return "static"

## the global uniforms that kept a code out (the log line names them)
static var missing := {}

## True when every `global uniform` the code (and its #includes) declares is registered in `have`.
static func globals_ok(code: String, have: Dictionary, depth := 0) -> bool:
	var re := RegEx.create_from_string("global\\s+uniform\\s+(?:highp\\s+|mediump\\s+|lowp\\s+)?\\w+\\s+(\\w+)")
	for m in re.search_all(code):
		var gn := m.get_string(1)
		# (`have`: known_globals(), the game's own registries; RenderingServer's global queries are editor-only)
		if not bool(have.get(gn, false)):
			missing[gn] = true
			return false
	if depth < 3:
		var inc := RegEx.create_from_string("#include\\s+\"([^\"]+)\"")
		for m in inc.search_all(code):
			var si := load(m.get_string(1)) as ShaderInclude if ResourceLoader.exists(m.get_string(1)) else null
			if si != null and not globals_ok(si.code, have, depth + 1):
				return false
	return true

## Memory-safe pass (after the 10-22 17:44 headset kill: begin() built every bake material and started 50 effects in
## one 20.8 s frame, then the app was killed ~17 s on). Now: the bake list is read on a worker (threaded load, not kept
## in the cache), only its codes are kept (strings) and the list itself is released; each batch builds its BATCH
## materials from their codes, draws them and frees them (materials and shaders) before the next one; at most
## FX_AT_ONCE effects live, each batch's freed with it; before every batch the memory budget is checked (MemBudget:
## pressure, or the total within MEM_HEADROOM of the soft line) and the pass stops there if it is tight.
const FX_AT_ONCE := 3
const MEM_HEADROOM := 0.97   ## stop above this share of MemBudget.soft_mb (stability round 19: 0.9 of the old 5.4 GB Android line; the line is 5.0 now)

var _bake_path := ""
var _loading := false
var _formats := {}
var _box: BoxMesh
var _fx_todo: Array = []
var _stopped := ""   ## why the pass ended early ("memory", "time")
var _last_code := ""
var _last_mat: Material = null

## The global uniforms registered so far, from the game's own registries (global_shader_parameter_get_list is
## editor-only: on the headset it fails "should never be used outside the editor").
static func known_globals() -> Dictionary:
	var have := {}
	var env: Script = load("res://scripts/world/gta_environment.gd")
	for k in (env.get("_globals_added") as Dictionary):
		have[String(k)] = true
	for k in PedMaterials._registered_globals:
		have[String(k)] = true
	var qw: Script = load("res://scripts/world/quest_world.gd")
	if bool(qw.get("_detail_global_added")):
		have["gta_tex_detail_array"] = true
	if bool(qw.get("_cover_global_added")):
		have["gta_cutout_cover"] = true
	return have

## `samples`: the nodes the warm-up shows (pooled cars, peds, the weapons, the map units); origin / basis: in front
## of the camera, where the warm-up draws.
func begin(samples: Array, origin: Vector3, basis: Basis) -> void:
	_t0 = Time.get_ticks_msec()
	_pipes0 = FrameProbe._pipelines()
	_origin = origin
	_basis = basis
	_key = key()
	_formats = {"vehicle": {}, "ped": {}, "weapon": {}, "static": {}}
	_box = BoxMesh.new()
	_formats["static"]["box"] = _box
	for s in samples:
		if not s is Node:
			continue
		var fam := "static"
		if s is GtaVehicle:
			fam = "vehicle"
		elif s is AmbientPed:
			fam = "ped"
		elif (s as Node).get_meta("qc_warm_family", "") != "":
			fam = str((s as Node).get_meta("qc_warm_family"))
		var nodes: Array = (s as Node).find_children("*", "MeshInstance3D", true, false)
		if s is MeshInstance3D:
			nodes.append(s)
		for n in nodes:
			var mi := n as MeshInstance3D
			if mi.mesh == null or mi.mesh.get_surface_count() == 0:
				continue
			var fk := "%d|%s" % [(mi.mesh as ArrayMesh).surface_get_format(0) if mi.mesh is ArrayMesh else 0, mi.skin != null]
			if not _formats[fam].has(fk) and (_formats[fam] as Dictionary).size() < FORMATS_PER_FAMILY:
				_formats[fam][fk] = mi
	var n_formats := 0
	for fam in _formats:
		n_formats += (_formats[fam] as Dictionary).size()
	stats["formats"] = n_formats
	_bake_path = bake_scene()
	if _bake_path != "" and LoaderWatch.request(_bake_path, "", false, ResourceLoader.CACHE_MODE_IGNORE) == OK:
		_loading = true
	if PtfxLibrary.exists() and OS.get_environment("QC_WARMUP_FX") != "0":
		_fx_todo = PtfxLibrary.warm_names()

## The bake list in: its codes (and built-in materials) by family, the list released.
func _take_list() -> void:
	_loading = false
	var ps := ResourceLoader.load_threaded_get(_bake_path) as PackedScene
	var entries: Array = []   ## [code String or built-in Material, family]
	if ps != null:
		var inst: Node = ps.instantiate()
		if inst != null:
			for c in inst.get_children():
				var g := c as GeometryInstance3D
				if g == null or g.material_override == null:
					continue
				var m := g.material_override
				var sm := m as ShaderMaterial
				entries.append([sm.shader.code if sm != null and sm.shader != null else m, family(m)])
			inst.free()
	ps = null
	stats["materials"] = entries.size()
	var have := known_globals()
	var skipped := 0
	for e in entries:
		var fam: String = e[1]
		if fam == "none":
			continue
		# a code whose global uniforms are not registered yet would not compile (its system registers them when it
		# starts; the bake list has every code of the census, a session may not start them all)
		if e[0] is String and not globals_ok(str(e[0]), have):
			skipped += 1
			continue
		var fs: Dictionary = _formats.get(fam, {})
		if fs.is_empty():
			fs = _formats["static"]
		for fk in fs:
			_todo.append([e[0], fs[fk]])
		if fam != "static":
			_todo.append([e[0], _box])   # (a family code on a static mesh too: the props they dress)
	stats["draws"] = _todo.size()
	stats["skipped"] = skipped

func _mem_tight() -> bool:
	return MemBudget.pressure > 0 or MemStats.total_mb() > MemBudget.soft_mb * MEM_HEADROOM

## One frame; true when the pass is over (everything drawn, memory tight, or MAX_S).
func step() -> bool:
	if _done:
		return true
	if _loading:
		var st := ResourceLoader.load_threaded_get_status(_bake_path)
		if st == ResourceLoader.THREAD_LOAD_IN_PROGRESS and Time.get_ticks_msec() - _t0 < MAX_S * 1000.0:
			return false
		if st == ResourceLoader.THREAD_LOAD_LOADED:
			_take_list()
		else:
			_loading = false
		return false
	var pipes := FrameProbe._pipelines()
	if pipes != _pipes_last:
		_pipes_last = pipes
		_quiet = 0
	else:
		_quiet += 1
	_frames += 1
	var timed_out := Time.get_ticks_msec() - _t0 > MAX_S * 1000.0
	if not _live.is_empty() and not timed_out and (_frames < BATCH_FRAMES or _quiet < QUIET_FRAMES) and _frames < BATCH_MAX_FRAMES:
		return false
	_clear_live()
	if timed_out:
		_stopped = "time"
	elif (not _todo.is_empty() or not _fx_todo.is_empty()) and _mem_tight():
		_stopped = "memory"
	if (_todo.is_empty() and _fx_todo.is_empty()) or _stopped != "":
		_finish(_stopped != "")
		return true
	_frames = 0
	_quiet = 0
	stats["batches"] = int(stats["batches"]) + 1
	var n := 0
	# one material per code in the batch (a code's formats are consecutive in _todo); the last code's is kept into the
	# next batch when it continues there, so each code is built about once
	var mats := {}
	if _last_code != "":
		mats[_last_code] = _last_mat
	while n < BATCH and not _todo.is_empty():
		var e: Array = _todo.pop_back()
		var k: Variant = e[0]
		if not mats.has(k):
			mats[k] = _material(k)
		_live.append(_draw(mats[k], e[1], n))
		_last_code = str(k) if k is String else ""
		_last_mat = mats[k] if k is String else null
		n += 1
	_start_fx()
	return false

## A batch's own material: built from the code now, freed with the batch.
func _material(src: Variant) -> Material:
	if src is Material:
		return src
	var sh := Shader.new()
	sh.code = str(src)
	var m := ShaderMaterial.new()
	m.shader = sh
	return m

func _start_fx() -> void:
	var mgr := PtfxManager.of(self)
	var i := 0
	while i < FX_AT_ONCE and not _fx_todo.is_empty():
		var nm := str(_fx_todo.pop_back())
		var lst := PtfxLibrary.find_list(nm, "core")
		if lst == "":
			continue
		var h := mgr.start(lst, nm, Transform3D(Basis(), _origin - _basis.z * 6.0 + _basis.x * (float(i) - 1.0)), 1.0)
		if h != 0:
			_fx.append(h)
			stats["effects"] = int(stats["effects"]) + 1
		i += 1

func _draw(m: Material, sample: Variant, i: int) -> Node:
	var mi := MeshInstance3D.new()
	if sample is MeshInstance3D:
		var src := sample as MeshInstance3D
		mi.mesh = src.mesh
		mi.skin = src.skin
	else:
		mi.mesh = sample as Mesh
	mi.material_override = m
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	mi.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
	mi.custom_aabb = AABB(Vector3(-1e4, -1e4, -1e4), Vector3(2e4, 2e4, 2e4))
	mi.layers = VehicleReflections.VEHICLE_LAYER   # (never in the reflection probe: pipeline_warmup _render_probe)
	add_child(mi)
	if sample is MeshInstance3D and (sample as MeshInstance3D).skin != null:
		# through the sample's own skeleton (the skinned format: Godot skins it on the GPU first)
		var src2 := sample as MeshInstance3D
		var sk := src2.get_node_or_null(src2.skeleton)
		if sk != null:
			mi.skeleton = mi.get_path_to(sk)
	mi.global_transform = Transform3D(_basis.scaled(Vector3.ONE * PROXY_SCALE), _origin + _basis.x * (float(i % 8) - 3.5) * 0.4
		+ _basis.y * (float(i / 8 % 6) - 2.5) * 0.4 - _basis.z * 1.0)
	return mi

func _clear_live() -> void:
	for n in _live:
		if is_instance_valid(n):
			n.queue_free()
	_live.clear()
	if not _fx.is_empty():
		var mgr := PtfxManager.of(self)
		for h in _fx:
			mgr.remove(int(h))
		_fx.clear()

func _finish(timed_out: bool) -> void:
	_done = true
	_clear_live()
	if not _fx.is_empty():
		var mgr := PtfxManager.of(self)
		for h in _fx:
			mgr.remove(int(h))
		_fx.clear()
	_held.clear()
	var secs := (Time.get_ticks_msec() - _t0) / 1000.0
	stats["pipelines"] = FrameProbe._pipelines() - _pipes0
	stats["seconds"] = snappedf(secs, 0.1)
	stats["left"] = _todo.size()
	if not missing.is_empty():
		print("[warm_pass] globals not registered at the pass: %s" % ", ".join(missing.keys()))
	print("[warm_pass] key %s: %d materials (%d left for later: globals not registered yet) x formats (%d formats) = %d draws in %d batches, %d effects; %d pipelines compiled in %.1f s%s" % [
		_key.substr(0, 8), stats["materials"], stats.get("skipped", 0), stats["formats"], stats["draws"], stats["batches"], stats["effects"], stats["pipelines"], secs,
		(" (stopped, %s: %d draws, %d effects left)" % [_stopped, _todo.size(), _fx_todo.size()]) if timed_out else ""])
	_todo.clear()
	# (a pass cut short by the limit is still recorded: the next launch would hit the same limit; the rest compiles in
	# play as before)
	save_key(_key, stats)
