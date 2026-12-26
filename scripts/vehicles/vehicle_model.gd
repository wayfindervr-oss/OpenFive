class_name GtaVehicleModel
extends Node3D
## The visual vehicle from converter/gta5/vehexport.py (gamedata/vehicles/<model>/):
## the skinned body on the vehicle skeleton (one mesh per LOD: hd from the
## _hi model, med / low / vlow), the wheel meshes drawn at every wheel bone,
## materials with the default carvariations paint, and the moving parts:
##   set_door(bone, 0..1)        doors / bonnet / boot about their bone (hinge)
##   set_wheel(i, steer, spin, travel)   wheel i: steer (rad), spin angle (rad),
##                                suspension travel (m, + = up) along the body's up
##   set_steering_wheel(rad)     the steering wheel about its column
##   set_lights(on)              emissive lights / dials
##   set_extra(name, on)         vehicle extras (extra_N parts)
##   set_plate_set(name)         licence plate style (carcols plate table)
## The node's origin is the vehicle's chassis bone (GTA vehicle origin); the
## vehicle faces -Z (GTA +Y).

const VehicleLamps := preload("res://scripts/vehicles/vehicle_lamps.gd")
const VEH_DIR := "res://gamedata/vehicles"
const WheelNode := preload("res://scripts/vehicles/wheel_node.gd")
const VehicleMerge := preload("res://scripts/vehicles/vehicle_merge.gd")
const VehicleDoorsScript := preload("res://scripts/vehicles/vehicle_doors.gd")
const LODS := ["hd", "med", "low", "vlow"]
## PC-like LOD distance scale over vehicles.meta lodDistances (as the map's x2)
const LOD_SCALE := 2.0
const DOOR_OPEN_DEG := 65.0       # fallbacks when a part has no joint limit in the fragment
const BONNET_OPEN_DEG := 50.0
const BOOT_OPEN_DEG := 60.0

var model_name := ""
var manifest: Dictionary = {}
var scene_root: Node3D
var skeleton: Skeleton3D
var body: Dictionary = {}            ## lod -> MeshInstance3D
var wheel_nodes: Array[Node3D] = []  ## one per manifest wheel (pivot at the wheel bone)
var wheel_meshes: Array = []         ## per wheel: {lod: MeshInstance3D}
var wheel_spin: Array[Node3D] = []   ## per wheel: the node that spins about X
var materials: Dictionary = {}
var colours: Dictionary = {}
var lod := "hd"
var lod_override := ""
var _bone_rest: Dictionary = {}      ## bone index -> rest Transform3D
var _lights_on := false

static func exists(model: String) -> bool:
	return FileAccess.file_exists(VEH_DIR.path_join(model).path_join("vehicle.json"))

var _env: Node = null

## The QuestEnvironment of a running Quest world (timecycle ambient), or null.
func _find_env() -> Node:
	var qw := get_tree().root.find_child("QuestWorld", true, false) if is_inside_tree() else null
	return qw.get("env") if qw != null else null

## model -> {manifest (shared, read-only), scene (pristine glTF scene, never in the tree)}
static var _templates := {}
## Template preparation without stalling the main thread (traffic, trains):
## the glTF parse and scene generation run on a WorkerThreadPool task (no
## ResourceLoader there), the textures load as polled threaded requests;
## template_ready() commits the result on the main thread.
static var _tpl_tasks := {}     ## model -> task id
static var _tpl_done := {}      ## model -> {"manifest", "scene"} (worker result)
static var _tpl_tex := {}       ## model -> [texture paths requested]
static var _tpl_mutex := Mutex.new()

static func _parse_template(model: String) -> void:
	var dir := VEH_DIR.path_join(model)
	var mf := FileAccess.get_file_as_string(dir.path_join("vehicle.json"))
	var out := {}
	if mf != "":
		var doc := GLTFDocument.new()
		var state := GLTFState.new()
		if doc.append_from_file(ProjectSettings.globalize_path(dir.path_join("%s.glb" % model)), state) == OK:
			var man = JSON.parse_string(mf)
			var orig := merge_gltf(state, man)
			out = {"manifest": man, "scene": doc.generate_scene(state)}
			_finish_template(out, state, orig)
			# stability round 7: the texture requests made here, on the worker (on the main thread at the commit,
			# ResourceLoader.exists + load_threaded_request for the model's ~30 textures were 30-60 ms on the desktop
			# proxy: the long drive's top pool.tpl frames)
			out["tex_paths"] = _request_textures(model, man)
	_tpl_mutex.lock()
	_tpl_done[model] = out
	_tpl_mutex.unlock()

## Perf round 9: a vehicle's GPU cost goes with its surfaces (draw calls), not its vertices or pixels (QC_DIAG=
## vehgrid: ~2 us of proxy GPU per surface at any distance). The game's geometries split one material over several
## pieces (tailgater _hi: 25 surfaces for 19 materials, the vehicle_mesh one in five pieces of 3,852 vertices, the
## bone-palette limit of its renderer); one mesh surface per material instead. Opaque / cut-out pieces merge whatever
## their order (depth-tested); alpha-blended ones only when next to each other (their draw order kept). Identical
## pixels: same vertices, indices, material. Then VehicleMerge merges the body's materials of one render mode.
## Both on the glTF's ImporterMeshes before the scene is made (CPU arrays: an ArrayMesh's arrays are read back from
## the rendering server, which waits on the main thread and hung the template worker). QC_VEH_MERGE=0: off.
static var surfaces_merged := 0   ## surfaces removed by the merge (all templates; diagnostics)

## Merges the glTF state's meshes in place; returns {node name: the unmerged ImporterMesh} of the merged bodies.
static func merge_gltf(state: GLTFState, manifest: Dictionary) -> Dictionary:
	var orig := {}
	if OS.get_environment("QC_VEH_MERGE") == "0":
		return orig
	var meshes := state.get_meshes()
	for nd in state.get_nodes():
		if nd.mesh < 0 or nd.mesh >= meshes.size():
			continue
		var gm: GLTFMesh = meshes[nd.mesh]
		var im := gm.mesh
		if im == null:
			continue
		var m1 := merge_same_material(im, manifest)
		var cur := m1 if m1 != null else im
		var nm := str(nd.original_name if nd.original_name != "" else nd.resource_name)
		if nm.begins_with("body_") and VehicleMerge.enabled():
			var m2 = VehicleMerge.merge_mesh(cur, manifest)
			if m2 != null:
				cur = m2
		if cur != im:
			gm.mesh = cur
			orig[nm] = im
	return orig

## Memory round 7 (11-02): every template kept the unmerged ImporterMesh of each merged mesh as a "unmerged" meta (CPU
## vertex arrays: ~12 MB the hd body, ~3.5 MB the other LODs and wheels; ~15.6 of a template's ~20 MB of Godot static,
## probe_mem7_vehicles: 10 city models 205 MB, 156 of it these). Only the hd body's was read, by three once-per-model
## measures: glass_boxes, steering_rim (now measured here, on the template's worker, into the template) and the parts'
## cut (prewarm_parts: its task reads the glb again, on the worker). QC_VEH_UNMERGED=1: the metas kept, as before.
static var keep_unmerged := OS.get_environment("QC_VEH_UNMERGED") == "1"

## The template's finishing step (worker or main thread): the measures from the hd body's unmerged mesh, then the
## metas only when kept. `state` is the parsed glTF (after merge_gltf), `orig` merge_gltf's result.
static func _finish_template(tpl: Dictionary, state: GLTFState, orig: Dictionary) -> void:
	var scene: Node = tpl.get("scene")
	if scene == null:
		return
	var src := _hd_source(state, orig)
	var mi := scene.find_child("body_hd", true, false) as MeshInstance3D
	var sks := scene.find_children("*", "Skeleton3D", true, false)
	if src != null and mi != null and not sks.is_empty():
		var sk := sks[0] as Skeleton3D
		var man: Dictionary = tpl["manifest"] if tpl.get("manifest") is Dictionary else {}
		tpl["glass"] = _glass_of(mi, src, sk, man.get("materials", {}))
		tpl["rim"] = _rim_of(mi, src, sk)
	if keep_unmerged:
		_keep_unmerged(scene, orig)

## The hd body's mesh as the glb has it (before the merges): merge_gltf's original when it merged it, else the state's.
static func _hd_source(state: GLTFState, orig: Dictionary) -> ImporterMesh:
	if orig.get("body_hd") is ImporterMesh:
		return orig["body_hd"]
	if state == null:
		return null
	var meshes := state.get_meshes()
	for nd in state.get_nodes():
		var nm := str(nd.original_name if nd.original_name != "" else nd.resource_name)
		if nm == "body_hd" and nd.mesh >= 0 and nd.mesh < meshes.size():
			return (meshes[nd.mesh] as GLTFMesh).mesh
	return null

## Worker side: the model's glb parsed again for its hd body (the parts' cut), merged as the template was: the merges
## write into the original mesh's arrays (merge_same_material appends a material's later surfaces to its first
## surface's arrays, the glTF's own Array; VehicleMerge renames shared materials), so the "unmerged" body the cut always
## read is the glb's after the merges, not the file's. Kept exactly (test_memory_round7: identical cut); the file's own
## mesh would cut the parts differently (FORMATS, memory round 7: for the lead).
static func _hd_source_from_glb(glb: String, manifest: Dictionary) -> ImporterMesh:
	var doc := GLTFDocument.new()
	var state := GLTFState.new()
	if doc.append_from_file(glb, state) != OK:
		return null
	return _hd_source(state, merge_gltf(state, manifest))

static var unmerged_kept := 0   ## metas set (QC_VEH_UNMERGED=1 only; the [mem] growth line)

static func _keep_unmerged(scene: Node, orig: Dictionary) -> void:
	if scene == null:
		return
	for nm in orig:
		var mi := scene.find_child(nm, true, false) as MeshInstance3D
		if mi != null:
			mi.set_meta("unmerged", orig[nm])
			unmerged_kept += 1

## One surface per material (see above); null when nothing merges.
static func merge_same_material(im: ImporterMesh, manifest: Dictionary) -> ImporterMesh:
	if OS.get_environment("QC_VEH_MERGE") == "0" or im == null or im.get_surface_count() < 2 or im.get_blend_shape_count() > 0:
		return null
	var mats: Dictionary = manifest.get("materials", {})
	var runs: Array = []   # [key, mode, [surface indices], format]
	var any := false
	for s in im.get_surface_count():
		var src := im.get_surface_material(s)
		var key := src.resource_name if src else ""
		var mode := str((mats.get(key, {}) as Dictionary).get("mode", "opaque")) if mats.get(key) is Dictionary else "?"
		var fmt := array_sig(im, s)
		var hit: Array = []
		if key != "" and mode != "?" and im.get_surface_primitive_type(s) == Mesh.PRIMITIVE_TRIANGLES and im.get_surface_lod_count(s) == 0:
			if mode == "blend":
				if not runs.is_empty() and runs[-1][0] == key and runs[-1][3] == fmt:
					hit = runs[-1]
			else:
				for r in runs:
					if r[0] == key and r[1] != "blend" and r[3] == fmt:
						hit = r
						break
		if hit.is_empty():
			runs.append([key if mode != "?" else "", mode, [s], fmt])
		else:
			(hit[2] as Array).append(s)
			any = true
	if not any:
		return null
	var out := ImporterMesh.new()
	out.resource_name = im.resource_name
	for r in runs:
		var idx: Array = r[2]
		var s0: int = idx[0]
		if idx.size() == 1:
			copy_surface(out, im, s0)
			continue
		var arrays := im.get_surface_arrays(s0)
		for j in range(1, idx.size()):
			append_arrays(arrays, im.get_surface_arrays(idx[j]))
			surfaces_merged += 1
		out.add_surface(Mesh.PRIMITIVE_TRIANGLES, arrays, [], {}, im.get_surface_material(s0), im.get_surface_name(s0), surface_flags(im.get_surface_format(s0), arrays))
	return out

static func copy_surface(out: ImporterMesh, im: ImporterMesh, s: int) -> void:
	var lods := {}
	for l in im.get_surface_lod_count(s):
		lods[im.get_surface_lod_size(s, l)] = im.get_surface_lod_indices(s, l)
	var arrays := im.get_surface_arrays(s)
	out.add_surface(im.get_surface_primitive_type(s), arrays, [], lods, im.get_surface_material(s),
		im.get_surface_name(s), surface_flags(im.get_surface_format(s), arrays))

## Surface arrays `add` appended to `arrays` (indices offset).
static func append_arrays(arrays: Array, add: Array) -> void:
	var base: int = (arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
	for t in Mesh.ARRAY_MAX:
		if arrays[t] == null or add[t] == null:
			continue
		if t == Mesh.ARRAY_INDEX:
			var ia: PackedInt32Array = add[t]
			for k in ia.size():
				ia[k] += base
			arrays[t] = (arrays[t] as PackedInt32Array) + ia
		else:
			arrays[t] = arrays[t] + add[t]

## Which arrays a surface carries (and its bone weights per vertex): surfaces merge only with the same layout
## (ImporterMesh's own surface format does not tell the arrays apart).
static func array_sig(im: ImporterMesh, s: int) -> String:
	var arrays := im.get_surface_arrays(s)
	var sig := PackedStringArray()
	for t in Mesh.ARRAY_MAX:
		sig.append("1" if arrays[t] != null and arrays[t].size() > 0 else "0")
	var nv: int = (arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
	var nb: int = arrays[Mesh.ARRAY_BONES].size() if arrays[Mesh.ARRAY_BONES] != null else 0
	return "%s/%d/%d" % ["".join(sig), nb / maxi(nv, 1), im.get_surface_format(s) & Mesh.ARRAY_FLAG_USE_8_BONE_WEIGHTS]

## The add_surface flags a surface format carries (8 bone weights, custom channel formats).
static func surface_flags(fmt: int, arrays: Array) -> int:
	var flags := 0
	var nv: int = (arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
	if arrays[Mesh.ARRAY_BONES] != null and nv > 0 and arrays[Mesh.ARRAY_BONES].size() == nv * 8:
		flags |= Mesh.ARRAY_FLAG_USE_8_BONE_WEIGHTS
	for c in 4:
		flags |= fmt & (Mesh.ARRAY_FORMAT_CUSTOM_MASK << (Mesh.ARRAY_FORMAT_CUSTOM_BASE + c * Mesh.ARRAY_FORMAT_CUSTOM_BITS))
	return flags

## Compiles the vehicle shader variants once, while the loading screen is up
## (the first car of a session paid ~370 ms for them on the desktop).
static var _warm := false
static func warm_shaders() -> void:
	if _warm:
		return
	_warm = true
	VehicleMaterials.apply_arg_env()
	var tree := Engine.get_main_loop() as SceneTree
	var env_found: bool = tree != null and tree.root.find_child("QuestWorld", true, false) != null
	if env_found and OS.get_environment("QC_VEH_GODOT_AMBIENT") != "1":
		VehicleMaterials.use_gta_ambient = true
	if env_found:
		# (load_vehicle's flag, set here first: prepare() below caches per flags, and a later key read the getters again)
		VehicleMaterials.use_rmap = preload("res://scripts/vehicles/vehicle_reflection_map.gd").enabled()
	for mode in ["opaque", "cutout", "blend"]:
		for em in [false, true]:
			uniform_names(VehicleMaterials.shader_for(mode, em))   # (perf round 72 on High (5): copy_material's names)
	VehicleMaterials.tuning()
	if VehicleMerge.enabled():
		# perf round 9: the merged shaders and the defaults they read. Stability round 14: these are rendering server
		# getters, each a round trip to the render thread; called from the area's traffic preload they waited behind the
		# loading screen's pipeline warm-up (the 10-21 headset session's 2,900 ms pop.use_area.traffic.preload frame,
		# right after a 1,579 ms render frame). QuestWorld now calls warm_shaders() from its _ready, before that.
		VehicleMerge.prepare()
		for mode in ["opaque", "cutout", "blend"]:   # (copy_material's names for the merged ones: seat_glass, a first dent)
			uniform_names(VehicleMerge.shader_for(mode, VehicleMaterials.use_gta_ambient, VehicleMaterials.use_rmap))
	# perf round 2: the dashboard movies parsed here too (a dashboardType's first car paid 23-63 ms for it)
	if OS.get_environment("QC_DIALS") != "0":
		for mv in ["dashboard", "aircraft_dials"]:
			GfxLibrary.movie(mv)

## Stability round 7 (memory): drops a model's template, its cached textures and its engine banks (the
## traffic trimmed its pool: TrafficPopulation.trim_models). Vehicles still built from it keep their own
## copies and references; a later request_template prepares it again. Not while a worker job of it runs.
static var evicted := 0

const RenderFree := preload("res://scripts/core/render_free.gd")

static func evict(model: String) -> bool:
	if _tpl_tasks.has(model) or _tpl_tex.has(model) or _parts_tasks.has(model) or not _templates.has(model):
		return false
	var tpl: Dictionary = _templates[model]
	_templates.erase(model)
	if tpl.get("scene") is Node:
		if EVICT_PIECEWISE:
			_queue_scene_free(tpl["scene"])
		else:
			RenderFree.free_node(tpl["scene"])   # stability round 21: scripts/core/render_free.gd
	VehicleMaterials.evict_dir(VEH_DIR.path_join(model) + "/")
	GtaEngineAudio.evict_model(model)
	# memory round 7: the parts' cut (CPU arrays of the doors, bonnet, boot, bumpers: MBs a model) and their meshes went
	# with nothing: every model damaged once kept them for the session. Cut again (from the glb) if the model returns.
	if not keep_unmerged:
		_part_data.erase(model)
		for ck: String in _part_cache.keys():
			if ck.begins_with(model + "/"):
				_part_cache.erase(ck)
	evicted += 1
	return true

## Perf round 72 on High (9): an evicted template's scene (out of the tree, nothing reads it: _templates no longer
## holds it) is freed a node at a time, deepest last child first, each through RenderFree, under EVICT_FREE_US of main
## thread a frame (SceneTree.process_frame), instead of the whole car's scene in one call (the 10-29 drive's
## traffic.trim 60-150 ms frames). The same nodes go, a few frames later. QC_VEH_EVICT_WHOLE=1: at once, as before.
static var EVICT_PIECEWISE := OS.get_environment("QC_VEH_EVICT_WHOLE") != "1"
const EVICT_FREE_US := 1000
static var _evict_free: Array = []
static var _evict_hooked := false
## nodes freed by the piecewise step so far (tests / stats)
static var evict_nodes_freed := 0

static func _queue_scene_free(n: Node) -> void:
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null or n.is_inside_tree():
		RenderFree.free_node(n)
		return
	_evict_free.append(n)
	if not _evict_hooked:
		_evict_hooked = true
		tree.process_frame.connect(evict_free_step)

## Frees queued template nodes for up to `budget_us` (one node at least); returns true when the queue is empty.
static func evict_free_step(budget_us: int = EVICT_FREE_US) -> bool:
	var t0 := Time.get_ticks_usec()
	var first := true
	while not _evict_free.is_empty():
		var n: Node = _evict_free.back()
		if not is_instance_valid(n):
			_evict_free.pop_back()
			continue
		if not first and Time.get_ticks_usec() - t0 >= budget_us:
			return false
		var leaf := n
		while leaf.get_child_count(true) > 0:
			leaf = leaf.get_child(leaf.get_child_count(true) - 1, true)
		RenderFree.free_node(leaf, first)
		evict_nodes_freed += 1
		first = false
		if leaf == n:
			_evict_free.pop_back()
	return true

## Memory round 10-31: only the traffic ever evicted a template (its own pool's models). Every other model met on a
## drive (parked cars, the air / sea traffic, trains, emergency vehicles, script vehicles) kept its template, textures
## and engine banks for the session: the island loop's veh_tpl 21 -> 41, veh_tex 240 -> 388 (the 10-29 headset drive:
## 21 -> 34, 240 -> 334). trim_idle (MemBudget, every check): a model with no vehicle of it in the tree for idle_ms,
## not in `keep` (the traffic's pool: the traffic trims those itself), goes as evict() does. Returns the count.
static var _tpl_seen := {}   ## model -> msec a vehicle of it was last in the tree

static func trim_idle(tree: SceneTree, idle_ms: int, keep: Dictionary) -> int:
	if tree == null:
		return 0
	var now := Time.get_ticks_msec()
	_finish_abandoned(now)
	_reap_part_tasks()
	if _templates.is_empty():
		return 0
	for v in tree.get_nodes_in_group(GtaVehicle.GROUP):
		var m: Variant = v.get("model_name")
		if m is String and (m as String) != "":
			_tpl_seen[m] = now
	var n := 0
	for m: String in _templates.keys():
		if keep.has(m):
			_tpl_seen[m] = now
			continue
		if not _tpl_seen.has(m):
			_tpl_seen[m] = now   # (first seen unused now)
			continue
		if now - int(_tpl_seen[m]) >= idle_ms and evict(m):
			_tpl_seen.erase(m)
			n += 1
	return n

## Memory round (11-02): a template is committed and its texture requests taken only while a caller polls
## template_ready(). A caller that stops asking (the traffic picked another model, a dispatch or train gave up) left the
## model's texture requests finished and never taken: each one a texture the engine holds for the session (its load
## token keeps it), and the model, still in _tpl_tex, never evictable (the 12 min island soak: 27-28 untaken, all
## vehicle textures, e.g. burrito3 / towtruck). A preparation nobody polled for ABANDONED_MS is advanced here (from
## trim_idle, every MemBudget check) until its textures are in VehicleMaterials' cache; then it is an ordinary unused
## template and trim_idle evicts it after idle_ms like any other. QC_VEH_ABANDON=0: as before.
const ABANDONED_MS := 5000
static var _tpl_polled := {}   ## model -> msec a caller last asked template_ready
static var _abandon_on := OS.get_environment("QC_VEH_ABANDON") != "0"
static var abandoned_finished := 0

## (12-24) A finished set of worker-made parts nobody took for PARTS_KEEP_MS (a script that created its vehicle without
## waiting): the set is freed, or the model could never leave the cache.
const PARTS_KEEP_MS := 60000
static var _parts_done := {}   ## model -> [the job's task id, msec it was first seen finished]

static func _free_unclaimed_parts(now: int) -> void:
	for m: String in _parts_done.keys():
		if _parts_tasks.get(m, -1) != _parts_done[m][0]:
			_parts_done.erase(m)   # (taken; a later job of the model starts its own count)
	for m: String in _parts_tasks.keys():
		if not WorkerThreadPool.is_task_completed(_parts_tasks[m]):
			continue
		if not _parts_done.has(m):
			_parts_done[m] = [_parts_tasks[m], now]
		elif now - int(_parts_done[m][1]) >= PARTS_KEEP_MS:
			_parts_done.erase(m)
			var out := take_parts(m)
			if out.get("root") is Node:
				RenderFree.free_node(out["root"])

static func _finish_abandoned(now: int) -> void:
	_free_unclaimed_parts(now)
	if not _abandon_on:
		return
	for m: String in _tpl_tex.keys() + _tpl_tasks.keys():
		if now - int(_tpl_polled.get(m, 0)) < ABANDONED_MS:
			continue
		var polled: int = _tpl_polled.get(m, 0)
		if template_ready(m):
			abandoned_finished += 1
		_tpl_polled[m] = polled   # (this is not a caller's ask)
	for m: String in _tpl_polled.keys():
		if not _tpl_tex.has(m) and not _tpl_tasks.has(m):
			_tpl_polled.erase(m)

## Threaded requests for a model's textures (any thread); the paths requested.
static func _request_textures(model: String, man: Variant) -> Array:
	var paths: Array = []
	if not man is Dictionary:
		return paths
	var tex_dir := VEH_DIR.path_join(model).path_join("tex")
	for key in (man as Dictionary).get("materials", {}):
		var desc = man["materials"][key]
		if not desc is Dictionary:
			continue
		for k in desc:
			var v = desc[k]
			if v is String and (v as String).ends_with(".png"):
				var p := tex_dir.path_join(v)
				if not paths.has(p) and not VehicleMaterials.has_shared(p) and ResourceLoader.exists(p):
					LoaderWatch.request(p)
					paths.append(p)
	# frontload round: the plate styles' textures too (set_plate_set loaded them on the main thread at the car's build:
	# veh.plates.set 26 ms on the desktop proxy, the bulk of veh.plates)
	if FrameProbe.frontload:
		for pe in (man as Dictionary).get("plates", []):
			if not pe is Dictionary:
				continue
			for k in ["diffuse", "normal"]:
				if (pe as Dictionary).has(k):
					var p2 := tex_dir.path_join(str(pe[k]))
					if not paths.has(p2) and not VehicleMaterials.has_shared(p2) and ResourceLoader.exists(p2):
						LoaderWatch.request(p2)
						paths.append(p2)
	return paths

## Starts preparing a model's template (idempotent).
static func request_template(model: String) -> void:
	if _templates.has(model) or _tpl_tasks.has(model) or _tpl_tex.has(model):
		return
	_tpl_tasks[model] = LoaderWatch.add_task(_parse_template.bind(model), false, "vehicle template " + model)

## The model's template and textures are in (asks nothing, commits nothing).
static func has_template(model: String) -> bool:
	return _templates.has(model) and not _tpl_tex.has(model)

## True once the model's template and textures are in (call each frame from
## the main thread; commits a finished parse and polls the texture requests).
static func template_ready(model: String) -> bool:
	# (12-24: a worker's parse that came in after the main thread had parsed the model itself is collected below too:
	# it stayed in _tpl_tasks for good, and the model could never be evicted)
	if has_template(model) and not (_tpl_tasks.has(model) and WorkerThreadPool.is_task_completed(_tpl_tasks[model])):
		return true
	_tpl_polled[model] = Time.get_ticks_msec()
	if _tpl_tasks.has(model):
		if not WorkerThreadPool.is_task_completed(_tpl_tasks[model]):
			return false
		var tc := Time.get_ticks_usec()
		FrameProbe.wait_task(_tpl_tasks[model], "vehicle_model")
		_tpl_tasks.erase(model)
		FrameProbe.add("tpl.wait", Time.get_ticks_usec() - tc)
		_tpl_mutex.lock()
		var tpl: Dictionary = _tpl_done.get(model, {})
		_tpl_done.erase(model)
		_tpl_mutex.unlock()
		var late: bool = not (_templates.get(model, {}) as Dictionary).is_empty()
		if tpl.is_empty():
			if not late:
				_templates[model] = {}
			return true   # spawn() reports the error
		var paths: Array = tpl["tex_paths"] if tpl.has("tex_paths") else _request_textures(model, tpl["manifest"])
		tpl.erase("tex_paths")
		if late:
			_queue_scene_free(tpl["scene"])   # (the one in use stays)
		else:
			_templates[model] = tpl
		_tpl_tex[model] = paths
		FrameProbe.add("tpl.requests", Time.get_ticks_usec() - tc)
	var left: Array = []
	var t0 := Time.get_ticks_usec()
	for p in _tpl_tex.get(model, []):
		# stability round 7: at most ~2 ms of texture hand-overs per call (the desktop soak's 30-80 ms pool.tpl frames)
		if Time.get_ticks_usec() - t0 > 2000:
			left.append(p)
			continue
		var st := LoaderWatch.poll(p)
		if st == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
			left.append(p)
		elif st == ResourceLoader.THREAD_LOAD_LOADED:
			# into the material texture cache (a discarded result is freed, and
			# load() would then decode it again on the main thread)
			var tg := Time.get_ticks_usec()
			VehicleMaterials.cache_texture(p, LoaderWatch.got(p) as Texture2D)
			FrameProbe.add("tpl.tex_get", Time.get_ticks_usec() - tg)
	if left.is_empty():
		_tpl_tex.erase(model)
		return true
	_tpl_tex[model] = left
	return false

## Perf round 2: a vehicle's scene copy (the template duplicated) and its materials (VehicleMaterials.build)
## made on a worker, one job per model at a time: on the main thread they were 30-45 ms of each traffic car's
## build on the desktop proxy. Call request_parts once the template is ready, then take_parts each frame:
## {} while the job runs; {"root", "materials"} once done; {"failed": true} when a texture was not cached
## (load_vehicle then does it on the main thread as before).
static var _parts_tasks := {}   ## model -> task id
static var _parts_out := {}     ## model -> result
static var _parts_mutex := Mutex.new()

static var _flags_ready := false   ## a vehicle was built in the world: VehicleMaterials' flags are this world's

static func request_parts(model: String) -> void:
	if not _flags_ready or _parts_tasks.has(model) or not _templates.has(model) or _tpl_tex.has(model):
		return
	var tpl: Dictionary = _templates[model]
	if tpl.is_empty():
		return
	VehicleMaterials.apply_arg_env()
	VehicleMaterials.tuning()   # its cache is filled here, on the main thread
	if VehicleMerge.enabled():
		VehicleMerge.prepare()   # the rendering server's getters, on the main thread
	var tex_dir := VEH_DIR.path_join(model).path_join("tex")
	var colours: Dictionary = (tpl["manifest"] as Dictionary).get("colours", {})
	_parts_tasks[model] = LoaderWatch.add_task(func() -> void:
		var root := (tpl["scene"] as Node3D).duplicate() as Node3D
		var mats := {}
		var missing: Array = []
		var descs: Dictionary = (tpl["manifest"] as Dictionary).get("materials", {})
		for key in descs:
			var d = descs[key]
			if d is Dictionary and not int(d.get("bucket", 0)) in [4, 5]:
				mats[key] = VehicleMaterials.build(d, tex_dir, colours, missing)
		if missing.is_empty():
			# perf round 9: the merged surfaces' materials here too (VehicleMerge)
			for n in root.find_children("body_*", "MeshInstance3D", true, false):
				var bm := (n as MeshInstance3D).mesh as ArrayMesh
				for s in (bm.get_surface_count() if bm else 0):
					var src := bm.surface_get_material(s)
					if src != null and src.resource_name.begins_with("merge:"):
						var no_tan := (bm.surface_get_format(s) & Mesh.ARRAY_FORMAT_TANGENT) == 0
						var mk := src.resource_name + ("|nt" if no_tan else "")
						if not mats.has(mk):
							var mm := VehicleMerge.build(src.resource_name, mats, no_tan)
							if mm != null:
								mats[mk] = mm
		var out := {"root": root, "materials": mats} if missing.is_empty() else {"failed": true, "root_free": root}
		_parts_mutex.lock()
		_parts_out[model] = out
		_parts_mutex.unlock(), false, "vehicle parts " + model)

static func take_parts(model: String) -> Dictionary:
	if not _parts_tasks.has(model):
		return {"failed": true}   # no job (the first vehicle of the world, no template): built on the main thread
	if not WorkerThreadPool.is_task_completed(_parts_tasks[model]):
		return {}
	FrameProbe.wait_task(_parts_tasks[model], "vehicle_model")
	_parts_tasks.erase(model)
	_parts_mutex.lock()
	var out: Dictionary = _parts_out.get(model, {"failed": true})
	_parts_out.erase(model)
	_parts_mutex.unlock()
	if out.has("root_free"):
		(out["root_free"] as Node).free()
		out.erase("root_free")
	return out

func load_vehicle(model: String, parts: Dictionary = {}) -> bool:
	for st in load_steps(model, parts):
		if not (st as Callable).call():
			return false
	return true

## Vehicle build round (10-26): load_vehicle's work as steps, run in order (each returns false when the vehicle
## cannot be built). load_vehicle runs them all at once; the traffic (GtaVehicle.spawn_step) runs them over several
## frames so no frame carries a whole car (5.9-13.6 ms of main thread a car on the desktop proxy, in one frame).
## The steps and their order are load_vehicle's: the result is the same vehicle.
##   prep:      the template (parsed here when not cached) and the scene copy (the worker's, or duplicated here)
##   add:       the scene copy into the tree (its skeleton, meshes and their render instances)
##   materials: the materials on the meshes (1 / MAT_SPLIT of them per step)
##   wheels:    the wheel pivots, their meshes and MultiMeshes; the body's cull box
##   plates:    extras, plate style and text, dirt, LOD
##   dials:     the dashboard's dials
var _ld := {}   ## the build's state between the steps (dir, meshes, wheel sources)
const MAT_SPLIT := 2

func load_steps(model: String, parts: Dictionary = {}) -> Array[Callable]:
	_ld = {"model": model, "parts": parts}
	var out: Array[Callable] = [_ld_prep, _ld_add]
	for i in MAT_SPLIT:
		out.append(_ld_materials.bind(i))
	out.append_array([_ld_wheels, _ld_plates, _ld_dials])
	return out

func _ld_prep() -> bool:
	var model: String = _ld["model"]
	var parts: Dictionary = _ld["parts"]
	VehicleMaterials.apply_arg_env()
	model_name = model
	_env = _find_env()
	if _env != null and OS.get_environment("QC_VEH_GODOT_AMBIENT") != "1":
		VehicleMaterials.use_gta_ambient = true
	# vehicles round 25: the camera-centred reflection map (VehicleReflectionMap) replaces
	# Godot's probe (QC_RMAP=0: the probe as before)
	VehicleMaterials.use_rmap = _env != null and preload("res://scripts/vehicles/vehicle_reflection_map.gd").enabled()
	VehicleMaterials.use_probe = _env != null and OS.get_environment("QC_VEH_PROBE") != "0" and not VehicleMaterials.use_rmap 		and VehicleReflections.level() > 0
	_flags_ready = _env != null
	var dir := VEH_DIR.path_join(model)
	_ld["dir"] = dir
	var mf := FileAccess.open(dir.path_join("vehicle.json"), FileAccess.READ)
	if mf == null:
		push_error("GtaVehicleModel: %s not exported (run converter/vehicles.py export)" % dir)
		return false
	# the parsed glTF scene and manifest are cached per model: a vehicle is a
	# duplicate of the pristine scene (materials, wheels, plates are per instance
	# below); parsing the glb took 100-250 ms per car (ambient traffic spawns many)
	if not _templates.has(model) and _tpl_tasks.has(model) and WorkerThreadPool.is_task_completed(_tpl_tasks[model]):
		template_ready(model)   # (12-24: the worker's parse is done, only nobody polled it yet)
	var tpl: Dictionary = _templates.get(model, {})
	if tpl.is_empty() and _templates.has(model):
		push_error("GtaVehicleModel: cannot read %s.glb" % model)
		return false
	if tpl.is_empty():
		var doc := GLTFDocument.new()
		var state := GLTFState.new()
		var err := doc.append_from_file(ProjectSettings.globalize_path(dir.path_join("%s.glb" % model)), state)
		if err != OK:
			push_error("GtaVehicleModel: cannot read %s.glb (%d)" % [model, err])
			return false
		var man = JSON.parse_string(mf.get_as_text())
		var orig := merge_gltf(state, man)
		tpl = {"manifest": man, "scene": doc.generate_scene(state)}
		_finish_template(tpl, state, orig)
		_templates[model] = tpl
	manifest = tpl["manifest"]
	colours = manifest.get("colours", {})
	var tdup := Time.get_ticks_usec()
	if parts.has("root"):
		# made on a worker (request_parts): the scene copy and the materials
		scene_root = parts["root"]
		materials = (parts["materials"] as Dictionary).duplicate()
		# frontload round: these materials were built for this car alone (request_parts): its plates are its own, so
		# set_plate_text sets the glyphs on them directly (no copy of each plate material and no walk of the car's
		# meshes to swap it in: veh.plates, 14-17 ms of a traffic car's ~20 ms build on the 10-22 headset)
		if FrameProbe.frontload:
			for k in materials:
				_own_plate[k] = true
	else:
		scene_root = (tpl["scene"] as Node3D).duplicate() as Node3D
	FrameProbe.add("veh.dup", Time.get_ticks_usec() - tdup)
	scene_root.name = "Model"
	return true

func _ld_add() -> bool:
	var tadd := Time.get_ticks_usec()
	add_child(scene_root)
	FrameProbe.add("veh.add", Time.get_ticks_usec() - tadd)
	var skels := scene_root.find_children("*", "Skeleton3D", true, false)
	if skels.is_empty():
		push_error("GtaVehicleModel: no skeleton in %s.glb" % model_name)
		return false
	skeleton = skels[0]
	for i in skeleton.get_bone_count():
		_bone_rest[i] = skeleton.get_bone_rest(i)
	_ld["meshes"] = scene_root.find_children("*", "MeshInstance3D", true, false)
	_ld["wheel_src"] = {}   # "<bone>" -> {lod: MeshInstance3D}
	return true

func _ld_materials(part: int) -> bool:
	var meshes: Array = _ld["meshes"]
	var wheel_src: Dictionary = _ld["wheel_src"]
	var dir: String = _ld["dir"]
	for j in range(meshes.size() * part / MAT_SPLIT, meshes.size() * (part + 1) / MAT_SPLIT):
		var mi := meshes[j] as MeshInstance3D
		var n := String(mi.name)
		if n.begins_with("body_"):
			body[n.trim_prefix("body_")] = mi
		elif n.begins_with("wheel_"):
			var rest := n.trim_prefix("wheel_")   # wheel_lf_hd
			var k := rest.rfind("_")
			var bone := rest.substr(0, k)
			if not wheel_src.has(bone):
				wheel_src[bone] = {}
			wheel_src[bone][rest.substr(k + 1)] = mi
		var tam := Time.get_ticks_usec()
		_apply_materials(mi, dir.path_join("tex"))
		FrameProbe.add("veh.materials", Time.get_ticks_usec() - tam)
	return true

func _ld_wheels() -> bool:
	var twh := Time.get_ticks_usec()
	_build_wheels(_ld["wheel_src"])
	FrameProbe.add("veh.wheels", Time.get_ticks_usec() - twh)
	# skinned meshes are culled by their AABB; give the body the vehicle's box
	# (+1.5 m for opened doors / bonnet) so it is never culled while the camera
	# is in or next to it (the driver's view lost most of the cabin)
	var bb: Array = manifest.get("bbox", [])
	if bb.size() == 2:
		var mn := Vector3(bb[0][0], bb[0][1], bb[0][2])
		var mx := Vector3(bb[1][0], bb[1][1], bb[1][2])
		var box := AABB(mn.min(mx), (mx - mn).abs()).grow(1.5)
		for k in body:
			(body[k] as MeshInstance3D).custom_aabb = box
	return true

func _ld_plates() -> bool:
	# extras: on (the script-spawned reference vehicles show every extra:
	# the Infernus wing, the cups / phone mount / mascot of the interior extras);
	# QC_EXTRAS=0 hides them
	var tpl0 := Time.get_ticks_usec()
	for e in manifest.get("extras", []):
		set_extra(str(e), OS.get_environment("QC_EXTRAS") != "0")
	plate_set = pick_plate_set()
	var tp1 := Time.get_ticks_usec()
	FrameProbe.add("veh.plates.extras", tp1 - tpl0)
	if plate_set != "":
		set_plate_set(plate_set)
	var tp2 := Time.get_ticks_usec()
	FrameProbe.add("veh.plates.set", tp2 - tp1)
	# the plate text: random in the game's format, as an ambient / spawned car
	# (scripts set one with set_plate_text; the reference rows QUESTCTY)
	set_plate_text(VehicleMaterials.random_plate(_plate_rng))
	var tp3 := Time.get_ticks_usec()
	FrameProbe.add("veh.plates.text", tp3 - tp2)
	# dirt: a spawned vehicle's dirt level is drawn in vehicles.meta
	# [dirtLevelMin, dirtLevelMax] (bodhi2 0 - 0.7: the reference shows it dusty)
	set_dirt(dirt_draw(_plate_rng.randf()))
	var tp4 := Time.get_ticks_usec()
	FrameProbe.add("veh.plates.dirt", tp4 - tp3)
	set_lod("hd")
	FrameProbe.add("veh.plates.lod", Time.get_ticks_usec() - tp4)
	FrameProbe.add("veh.plates", Time.get_ticks_usec() - tpl0)
	return true

func _ld_dials() -> bool:
	# the dashboard render target: the shared at-rest dials of the dashboardType
	var tdl := Time.get_ticks_usec()
	if OS.get_environment("QC_DIALS") != "0":
		VehicleDials.attach(self, false)
	FrameProbe.add("veh.dials", Time.get_ticks_usec() - tdl)
	_ld = {}
	return true

## Swaps a material on every surface that shows it (per-instance copies of the
## template's shared materials, e.g. the live dials).
func replace_material(old: Material, new: Material) -> void:
	for mi in find_children("*", "MeshInstance3D", true, false):
		var m := mi as MeshInstance3D
		for s in m.get_surface_override_material_count():
			if m.get_surface_override_material(s) == old:
				m.set_surface_override_material(s, new)
	for k in wheel_mm:
		for e in wheel_mm[k]:
			if (e[0] as MultiMeshInstance3D).material_override == old:
				(e[0] as MultiMeshInstance3D).material_override = new
	for k in materials:
		if materials[k] == old:
			materials[k] = new

func _apply_materials(mi: MeshInstance3D, tex_dir: String) -> void:
	var mats: Dictionary = manifest.get("materials", {})
	for s in mi.mesh.get_surface_count():
		var src := mi.mesh.surface_get_material(s)
		var key := src.resource_name if src else ""
		if key.begins_with("merge:"):
			# perf round 9 (VehicleMerge): one surface for several materials, its material from theirs
			var fmt0: int = (mi.mesh as ArrayMesh).surface_get_format(s)
			var no_tan := (fmt0 & Mesh.ARRAY_FORMAT_TANGENT) == 0
			var mkey := key + ("|nt" if no_tan else "")
			if not materials.has(mkey):
				for k in VehicleMerge.slot_keys(key):
					if not materials.has(k) and mats.has(k):
						materials[k] = VehicleMaterials.build(mats[k], tex_dir, colours)
				var mm := VehicleMerge.build(key, materials, no_tan)
				if mm == null:
					continue
				materials[mkey] = mm
			mi.set_surface_override_material(s, materials[mkey])
			continue
		if not mats.has(key):
			continue
		# render buckets 4 / 5 (no-splash / no-water: the boats' masks that keep
		# the sea out of the hull) are never drawn as surfaces (the dinghy's
		# white "deck")
		if int(mats[key].get("bucket", 0)) in [4, 5]:
			mi.set_surface_override_material(s, VehicleModelDebug.hidden())
			continue
		if not materials.has(key):
			materials[key] = VehicleMaterials.build(mats[key], tex_dir, colours)
			# normal maps need tangents: off for surfaces exported without them
		var mat: ShaderMaterial = materials[key]
		var am := mi.mesh as ArrayMesh
		var fmt: int = am.surface_get_format(s) if am else 0
		if (fmt & Mesh.ARRAY_FORMAT_TANGENT) == 0 and mat.get_shader_parameter("has_normal"):
			mat = mat.duplicate()
			mat.set_shader_parameter("has_normal", false)
		mi.set_surface_override_material(s, mat)

## Wheel pivots at the wheel bones; meshes from the wheel's own geometry or the
## left-front wheel's (turned 180 degrees on the right side, rear scaled by
## wheelScaleRear / wheelScale).
func _build_wheels(src: Dictionary) -> void:
	var ws: float = float(manifest.get("wheel_scale", 0.0))
	var wsr: float = float(manifest.get("wheel_scale_rear", 0.0))
	for w in manifest.get("wheels", []):
		var pivot := WheelNode.new()
		pivot.name = "Wheel_" + str(w["bone"])
		var p: Array = w["pos"]
		pivot.position = Vector3(p[0], p[1], p[2])
		add_child(pivot)
		var spin := WheelNode.new()
		spin.name = "Spin"
		pivot.add_child(spin)
		var per_lod := {}
		var mb := str(w.get("mesh", "wheel_lf"))
		if src.has(mb):
			for l in src[mb]:
				var mi: MeshInstance3D = src[mb][l]
				var copy := MeshInstance3D.new()
				copy.mesh = mi.mesh
				for s in mi.mesh.get_surface_count():
					copy.set_surface_override_material(s, mi.get_surface_override_material(s))
				copy.name = "Mesh_" + l
				var xf := Transform3D()
				if bool(w.get("turn", false)):
					xf.basis = Basis(Vector3.UP, PI)
				# (cars and bikes only: the Cuban 800's wheelScaleRear 0.1176 shrank its
				# main gear to 59 % where the reference shows full-size wheels)
				if bool(w.get("rear", false)) and mb != str(w["bone"]) and ws > 0.0 and wsr > 0.0 						and str(manifest.get("type", "")) in ["VEHICLE_TYPE_CAR", "VEHICLE_TYPE_BIKE", "VEHICLE_TYPE_QUADBIKE"]:
					xf.basis = xf.basis.scaled(Vector3.ONE * (wsr / ws))
				copy.transform = xf
				copy.set_instance_shader_parameter("deform_on", 0.0)   # wheels do not take body dents
				if OS.has_environment("QC_WHEEL_HIDE_SURF"):   # debugging: hide one wheel surface
					var hs := int(OS.get_environment("QC_WHEEL_HIDE_SURF"))
					if hs < copy.mesh.get_surface_count():
						copy.set_surface_override_material(hs, VehicleModelDebug.hidden())
				spin.add_child(copy)
				per_lod[l] = copy
		wheel_nodes.append(pivot)
		wheel_spin.append(spin)
		wheel_meshes.append(per_lod)
	# the source wheel meshes stay in the glTF scene only as templates
	for b in src:
		for l in src[b]:
			src[b][l].visible = false
	_instance_wheels()

## Perf round 9: the wheels of one mesh and LOD drawn as one MultiMeshInstance3D (one draw call per surface for the
## four, not four): each wheel's transform (pivot x spin x the mesh's turn / rear scale) is an instance of it,
## written whenever a wheel node moves (WheelNode notifies, whoever moves it: set_wheel, the traffic's on-rails
## placement, the police, cutscenes). The per-wheel MeshInstance3Ds stay as hidden placeholders (the transforms,
## and the fallback for a wheel mesh of more than one material). QC_WHEEL_MM=0: off.
var wheel_mm: Dictionary = {}    ## lod -> Array of [MultiMeshInstance3D, Array of [wheel index, MeshInstance3D]]
var _wheel_in_mm: Dictionary = {}   ## MeshInstance3D (placeholder) -> true

func _instance_wheels() -> void:
	if OS.get_environment("QC_WHEEL_MM") == "0" or OS.has_environment("QC_WHEEL_HIDE_SURF"):
		return
	var groups := {}   # "<lod>|<mesh id>|<material id>" -> [lod, mesh, material, [[wheel, copy]]]
	for wi in wheel_meshes.size():
		for l in wheel_meshes[wi]:
			var copy: MeshInstance3D = wheel_meshes[wi][l]
			if copy.mesh == null or copy.mesh.get_surface_count() != 1:
				continue
			var mat := copy.get_surface_override_material(0)
			if mat == null:
				mat = copy.mesh.surface_get_material(0)
			var gk := "%s|%d|%d" % [l, copy.mesh.get_instance_id(), mat.get_instance_id() if mat else 0]
			if not groups.has(gk):
				groups[gk] = [l, copy.mesh, mat, []]
			(groups[gk][3] as Array).append([wi, copy])
	for gk in groups:
		var g: Array = groups[gk]
		var members: Array = g[3]
		if members.size() < 2:
			continue
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.mesh = g[1]
		mm.instance_count = members.size()
		var mmi := MultiMeshInstance3D.new()
		mmi.name = "Wheels_" + str(g[0])
		mmi.multimesh = mm
		mmi.material_override = g[2]
		mmi.set_instance_shader_parameter("deform_on", 0.0)   # wheels do not take body dents
		add_child(mmi)
		if not wheel_mm.has(g[0]):
			wheel_mm[g[0]] = []
		(wheel_mm[g[0]] as Array).append([mmi, members])
		for m in members:
			_wheel_in_mm[m[1]] = true
	if wheel_mm.is_empty():
		return
	for wi in wheel_nodes.size():
		for nd in [wheel_nodes[wi], wheel_spin[wi]]:
			(nd as WheelNode).model = self
			(nd as WheelNode).set_notify_local_transform(true)
	_sync_wheels()

## The visible LOD's wheel instances from the wheel nodes (WheelNode calls it when one moves).
## The whole instance buffer goes in one call (MultiMesh.buffer, 12 floats a wheel: the 3x4 matrix row by row): one
## RenderingServer call per wheel mesh instead of one per wheel, and the transforms stay readable on every renderer
## (the headless dummy keeps a set buffer, not per-instance writes: combat_r4_check's burst-tyre check read every
## wheel unflattened through it).
static var wheel_syncs := 0   ## (perf round 72 on High (6): syncs made, for the tests)
func _sync_wheels() -> void:
	_wheel_queued = false
	wheel_syncs += 1
	for e in wheel_mm.get(lod, []):
		var mmi: MultiMeshInstance3D = e[0]
		var members: Array = e[1]
		var buf := PackedFloat32Array()
		buf.resize(members.size() * 12)
		for i in members.size():
			var wi: int = members[i][0]
			var copy: MeshInstance3D = members[i][1]
			var t := wheel_nodes[wi].transform * wheel_spin[wi].transform * copy.transform
			var o := i * 12
			buf[o] = t.basis.x.x
			buf[o + 1] = t.basis.y.x
			buf[o + 2] = t.basis.z.x
			buf[o + 3] = t.origin.x
			buf[o + 4] = t.basis.x.y
			buf[o + 5] = t.basis.y.y
			buf[o + 6] = t.basis.z.y
			buf[o + 7] = t.origin.y
			buf[o + 8] = t.basis.x.z
			buf[o + 9] = t.basis.y.z
			buf[o + 10] = t.basis.z.z
			buf[o + 11] = t.origin.z
		mmi.multimesh.buffer = buf

var _wheel_queued := false
## Perf round 72 on High (6): a wheel moved in a physics tick (the traffic's on-rails placement, GtaVehicle's physics)
## is synced once per frame, when the frame's ticks are done (SceneTree.process_frame: after the last tick, before any
## _process), not after every tick (a deferred call is flushed at the end of each tick: with 2 ticks a frame, the first
## buffer was overwritten before any render saw it). The buffer at the render is built from the same node transforms
## (the last tick's), so the image is the same. Moves in _process (or later) keep the deferred sync, which runs before
## the render. QC_WHEEL_SYNC_TICK=1: after every tick, as before.
static var WHEEL_SYNC_FRAME := OS.get_environment("QC_WHEEL_SYNC_TICK") != "1"
static var _wheel_pending: Array = []
static var _wheel_hooked: SceneTree = null

func wheel_moved() -> void:
	# the nodes notify on each change (pivot and spin): one sync for all the changes before the next flush
	if _wheel_queued:
		return
	_wheel_queued = true
	if WHEEL_SYNC_FRAME and Engine.is_in_physics_frame() and is_inside_tree():
		var tree := get_tree()
		if _wheel_hooked != tree:
			_wheel_hooked = tree
			tree.process_frame.connect(GtaVehicleModel._flush_wheels_pending)   # (the class's, not this model's)
		_wheel_pending.append(self)
		return
	_sync_wheels.call_deferred()

static func _flush_wheels_pending() -> void:
	if _wheel_pending.is_empty():
		return
	var list := _wheel_pending
	_wheel_pending = []
	for m in list:
		if is_instance_valid(m) and m._wheel_queued:
			m._sync_wheels()

var extras_on: Dictionary = {}

## Show or hide one extra (its bone scaled to zero when off).
func set_extra(name_: String, on: bool) -> void:
	var i := skeleton.find_bone(name_)
	if i < 0:
		return
	extras_on[name_] = on
	skeleton.set_bone_pose_scale(i, Vector3.ONE if on else Vector3.ONE * 0.0001)

## The licence plate style in use (manifest "plates" set name).
var plate_set := ""
static var _plate_rng_v: RandomNumberGenerator = null
## (made on first use: a static initialiser is skipped when the class first failed to compile, e.g. a headless
## --script test compiling it before the Game autoload exists; the test sweep then had no generator)
static var _plate_rng: RandomNumberGenerator:
	get:
		if _plate_rng_v == null:
			_plate_rng_v = RandomNumberGenerator.new()
		return _plate_rng_v

## A plate style drawn by the model's plateProbabilities weights.
func pick_plate_set() -> String:
	var plates: Array = manifest.get("plates", [])
	var total := 0.0
	for p in plates:
		total += float(p["weight"])
	if plates.is_empty() or total <= 0.0:
		return ""
	var r := _plate_rng.randf() * total
	for p in plates:
		r -= float(p["weight"])
		if r <= 0.0:
			return str(p["set"])
	return str(plates[-1]["set"])

## The most likely plate style (the reference frames' draw for most models).
func likely_plate_set() -> String:
	var best := ""
	var bw := -1.0
	for p in manifest.get("plates", []):
		if float(p["weight"]) > bw:
			bw = float(p["weight"])
			best = str(p["set"])
	return best

## Plate background / normal, text box and font colour of a plate style.
## One of the model's carvariations colour combinations (index into
## colour_combinations, through the exported carcols palette): every material
## is rebuilt with those colours and its parameters copied over (the
## surfaces keep their material objects).
func set_colour_combination(i: int) -> void:
	var combos: Array = manifest.get("colour_combinations", [])
	var pal: Dictionary = manifest.get("palette", {})
	if i < 0 or i >= combos.size() or pal.is_empty():
		return
	var c = combos[i]
	var idx: Array = c["value"] if c is Dictionary else c
	var slots := ["primary", "secondary", "pearl", "wheel", "interior", "dashboard"]
	var cols := {}
	for k in mini(idx.size(), slots.size()):
		var key := str(int(idx[k]))
		if pal.has(key):
			cols[slots[k]] = pal[key]
	colours = cols
	var tex_dir := VEH_DIR.path_join(model_name).path_join("tex")
	var mats: Dictionary = manifest.get("materials", {})
	for key in materials:
		if not mats.has(key):
			continue
		var fresh := VehicleMaterials.build(mats[key], tex_dir, colours)
		var m: ShaderMaterial = materials[key]
		for u in fresh.shader.get_shader_uniform_list():
			m.set_shader_parameter(u["name"], fresh.get_shader_parameter(u["name"]))
	refresh_merged()

## The merged surfaces' materials (VehicleMerge) re-read from the per-material ones: after any change of a slot
## material's parameters (a colour combination, the traffic's paint)
func refresh_merged(colour_param := "") -> void:
	for k in materials:
		if str(k).begins_with("merge:"):
			if colour_param != "":
				VehicleMerge.pack_colour(materials[k], materials, colour_param)
			else:
				VehicleMerge.pack(materials[k], materials)
	if _seat_glass and colour_param == "":
		for e: Array in _glass_surfaces():
			_glass_reflects(e, false)   # (the pack above read the slots' own values)

func set_plate_set(name_: String) -> void:
	var ent: Dictionary = {}
	for p in manifest.get("plates", []):
		if str(p["set"]) == name_:
			ent = p
	if ent.is_empty():
		return
	plate_set = name_
	var tex_dir := VEH_DIR.path_join(model_name).path_join("tex")
	for k in materials:
		var m: ShaderMaterial = materials[k]
		if not m.get_shader_parameter("is_plate"):
			continue
		if ent.has("diffuse"):
			m.set_shader_parameter("albedo_tex", VehicleMaterials.load_texture(tex_dir.path_join(ent["diffuse"])))
			m.set_shader_parameter("has_albedo", true)
		if ent.has("normal"):
			m.set_shader_parameter("normal_tex", VehicleMaterials.load_texture(tex_dir.path_join(ent["normal"])))
		var b: Array = ent["text_box"]
		m.set_shader_parameter("plate_box", Vector4(b[0], b[1], b[2], b[3]))
		var c: Array = ent["font_rgb"]
		m.set_shader_parameter("plate_text_color", Color8(int(c[0]), int(c[1]), int(c[2])))

## measurement only (perf round 9): QC_VEH_FORCE_LOD=hd|med|low|vlow draws every vehicle at that LOD
static var _force_lod := OS.get_environment("QC_VEH_FORCE_LOD")
## perf round 72 on High (10): HD cars cast from their med body (set_lod); QC_VEH_SHADOW_HD=1 off
static var SHADOW_FROM_MED := OS.get_environment("QC_VEH_SHADOW_HD") != "1"
## the body that casts the sun shadow ("med" while "hd" is shown, else the shown LOD)
var shadow_body := ""

func set_lod(l: String) -> void:
	if _force_lod != "":
		l = _force_lod
	if not body.has(l):
		for k in LODS:
			if body.has(k):
				l = k
				break
	lod = l
	# perf round 72 on High (10), approved 10-30: a car drawn at HD casts its sun shadow from its med body (drawn
	# shadows-only; the HD body casts none). Near cars cost twice their HD primitives in the shadow pass (both splits);
	# the med silhouette is coarser. Other LODs cast from themselves, as before. QC_VEH_SHADOW_HD=1: HD casts, as before.
	var proxy := "med" if SHADOW_FROM_MED and l == "hd" and body.has("med") else ""
	shadow_body = proxy if proxy != "" else l
	for k in body:
		var mi := body[k] as MeshInstance3D
		mi.visible = k == l or k == proxy
		# main-thread round 4 (11-10): a body LOD that is not drawn leaves the skeleton. Every pose change sends every
		# bind of every skin bound to the skeleton to the renderer (one command a bone), drawn or not: a car's five
		# body LODs are five skins, and the real drive sent 23,000 of its 37,000 vehicle bone commands a second for
		# bodies nobody saw. Bound again when its LOD is shown (the skeleton then sends it the current pose in the
		# same frame). As AmbientPed.set_lod does for the peds' LOD meshes. QC_OLD_VEH_SKIN_BIND=1: all bound.
		if not OLD_SKIN_BIND:
			if not mi.has_meta("qc_skel"):
				mi.set_meta("qc_skel", mi.skeleton)
			var want: NodePath = mi.get_meta("qc_skel") if mi.visible else NodePath()
			if mi.skeleton != want:
				mi.skeleton = want
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY if k == proxy \
			else (GeometryInstance3D.SHADOW_CASTING_SETTING_OFF if proxy != "" else GeometryInstance3D.SHADOW_CASTING_SETTING_ON)
	for per in wheel_meshes:
		var shown := false
		for k in per:
			per[k].visible = k == l
			shown = shown or k == l
		if not shown:  # this LOD has no wheel mesh (e.g. vlow has the wheels in the body)
			for k in per:
				per[k].visible = false
		for k in per:
			if _wheel_in_mm.has(per[k]):
				per[k].visible = false   # drawn by the LOD's MultiMesh
	for k in wheel_mm:
		for e in wheel_mm[k]:
			(e[0] as MultiMeshInstance3D).visible = k == l
	if wheel_mm.has(l):
		_sync_wheels()
	if _lamp_key > 0 or _lamp_flash != Vector4.ZERO:
		_push_lamps()   # (a body loaded since has none of this vehicle's lamp levels)

func _process(_dt: float) -> void:
	if VehicleMaterials.use_gta_ambient and _env != null:
		VehicleMaterials.update_ambient(_env)

## LOD from the camera distance and vehicles.meta lodDistances (x LOD_SCALE).
func update_lod(cam_pos: Vector3) -> void:
	_cam_dist = cam_pos.distance_to(global_position)
	if lod_override != "":
		if lod != lod_override:
			set_lod(lod_override)
		return
	var d := cam_pos.distance_to(global_position)
	var dists: Array = manifest.get("lod_distances", [15, 30, 60, 120])
	var want := "vlow"
	for i in 3:
		if d < float(dists[i]) * LOD_SCALE:
			want = LODS[i]
			break
	if want != lod:
		set_lod(want)

func bone_index(n: String) -> int:
	return skeleton.find_bone(n) if skeleton else -1

## Rest (bind) position of a bone in the model's frame.
func bone_position(n: String) -> Vector3:
	var i := bone_index(n)
	return skeleton.get_bone_global_rest(i).origin if i >= 0 else Vector3.ZERO

## Door / bonnet / boot opening: 0 closed .. 1 fully open, about the bone's
## own axes (its hinge) to the fragment's joint rotation limit (manifest
## "joint_limits", GTA axes: x -> Godot x, y -> Godot -z, z -> Godot y; 72 deg
## for most doors). Parts without limits use the fallbacks below.
## Doors round (11-30): whoever sets a door (the entry / exit clips, the police's exits, a script) also tells the
## vehicle's door physics (VehicleDoors.driven): a side door left open swings with the car, latches shut, is pushed
## by what it meets and can break off. VehicleDoors poses through pose_door. QC_OLD_DOORS=1: posed only, as before.
func set_door(n: String, amount: float) -> void:
	pose_door(n, amount)
	var v := get_parent()
	if v is GtaVehicle and VehicleDoorsScript.enabled:
		VehicleDoorsScript.driven(v as GtaVehicle, n, amount)

## The opening alone (no physics told); `amount` past 1 is a door bent past its stop (VehicleDoors).
func pose_door(n: String, amount: float) -> void:
	var i := bone_index(n)
	if i < 0:
		return
	var rest: Transform3D = _bone_rest[i]
	var j := door_joint(n)
	var q := Quaternion(j[0] as Vector3, float(j[1]) * amount)
	skeleton.set_bone_pose_rotation(i, rest.basis.get_rotation_quaternion() * q)

## A door's (bonnet's, boot's) hinge: [axis in the bone's frame, the signed angle (rad) of its full opening], from
## the fragment's joint limit (see set_door), else the fallbacks. Cached per bone.
var _joints: Dictionary = {}
func door_joint(n: String) -> Array:
	if _joints.has(n):
		return _joints[n]
	var out: Array = [Vector3.UP, 0.0]
	var lim: Dictionary = manifest.get("joint_limits", {}).get(n, {})
	if not lim.is_empty():
		var mn: Array = lim["min"]
		var mx: Array = lim["max"]
		var axes := [Vector3.RIGHT, Vector3.FORWARD, Vector3.UP]   # GTA x, y, z in Godot
		var best := 0
		var ang := 0.0
		for k in 3:
			for v in [float(mn[k]), float(mx[k])]:
				if absf(v) > absf(ang) and absf(v) < PI - 0.01:
					ang = v
					best = k
		out = [axes[best], ang]
	elif n.begins_with("door_dside"):
		out = [Vector3.UP, -deg_to_rad(DOOR_OPEN_DEG)]
	elif n.begins_with("door_pside"):
		out = [Vector3.UP, deg_to_rad(DOOR_OPEN_DEG)]
	elif n == "bonnet":
		out = [Vector3.RIGHT, deg_to_rad(BONNET_OPEN_DEG)]
	elif n == "boot":
		out = [Vector3.RIGHT, -deg_to_rad(BOOT_OPEN_DEG)]
	_joints[n] = out
	return out

## The part's box in its bone's frame (the cut's geometry: prewarm_parts), or an empty AABB while the cut is not in
## (never waits, never starts the cut).
func part_box(bone: String) -> AABB:
	var d: Dictionary = (_part_data.get(model_name, {}) as Dictionary).get(bone, {})
	return d.get("aabb", AABB()) as AABB

## A bone turned about one of its local axes (Godot axes of the bone's rest frame).
func set_bone_turn(n: String, axis: Vector3, angle: float) -> void:
	var i := bone_index(n)
	if i < 0:
		return
	var rest: Transform3D = _bone_rest[i]
	_pose_rot(i, rest.basis.get_rotation_quaternion() * Quaternion(axis, angle))

## Bone shown / hidden (scaled to zero), e.g. a rotor's slow / fast blur meshes.
func set_bone_shown(n: String, shown: bool) -> void:
	var i := bone_index(n)
	if i >= 0:
		_pose_scale(i, Vector3.ONE if shown else Vector3.ONE * 0.0001)

## Rotors and propellers. The game's models carry three bones per rotor: <bone>
## (the pivot: no vertex is skinned to it), <bone>_slow (the solid blades and hub,
## vehicle_mesh / paint shaders) and <bone>_fast (the hub and the
## vehicle_blurredrotor disc). Checked on maverick, frogger and cuban800 (FORMATS
## "Vehicles: rotors at rest"): at rest and at low spin the _slow blades show,
## from FAST_SPIN on the _fast disc. Before this the still state showed
## the empty pivot and hid both: no rotor at rest. All of them turn by `angle`.
## Main rotor about its up axis, tail rotor about its side axis, propellers about
## their forward axis.
const FAST_SPIN := 0.7
func set_rotors(angle: float, spin: float) -> void:
	for base in ["rotor_main", "rotor_main_2", "rotor_rear", "rotor_rear_2", "prop_1", "prop_2", "prop_3", "prop_4", "static_prop", "static_prop2"]:
		if bone_index(base) < 0:
			continue
		var axis := Vector3.UP if base.begins_with("rotor_main") else (Vector3.RIGHT if base.begins_with("rotor_rear") else Vector3.FORWARD)
		var has_blur := bone_index(base + "_fast") >= 0
		for suffix in ["", "_slow", "_fast"]:
			if bone_index(base + suffix) >= 0:
				set_bone_turn(base + suffix, axis, angle)
		if has_blur:
			# the pivot stays shown (the _slow / _fast bones are its children)
			set_bone_shown(base, true)
			var fast := spin >= FAST_SPIN
			set_bone_shown(base + "_slow", not fast)
			set_bone_shown(base + "_fast", fast)

## Aircraft control surfaces (rad): elevators by pitch, ailerons by roll (opposite
## sides), rudder(s) by yaw. Boats: the rudder by steer.
func set_controls(pitch: float, roll: float, yaw: float) -> void:
	for n in ["elevator_l", "elevator_r"]:
		set_bone_turn(n, Vector3.RIGHT, pitch)
	set_bone_turn("aileron_l", Vector3.RIGHT, roll)
	set_bone_turn("aileron_r", Vector3.RIGHT, -roll)
	for n in ["rudder", "rudder_2", "rudder2"]:
		set_bone_turn(n, Vector3.UP, -yaw)

## Steering wheel turned by `angle` (rad, + = clockwise as the driver sees it,
## i.e. steering right) about its column (the bone's local GTA +Y = Godot -Z).
func set_steering_wheel(angle: float) -> void:
	var i := bone_index("steeringwheel")
	if i < 0:
		i = bone_index("steering_wheel")
	if i < 0:
		return
	var rest: Transform3D = _bone_rest[i]
	_pose_rot(i, rest.basis.get_rotation_quaternion() * Quaternion(Vector3.FORWARD, angle))

## Bikes, quads, the jet ski: the handlebars (and a bike's upper forks, which carry the front wheel's mudguard and
## the headlight) turned by `angle` (rad, + = steering right) about the bone's local up (GTA +Z: the steering
## head's axis as the bone's rest frame has it). INFERRED: the game turns these bones with the steering; the axis is
## the bone's own up (hubs turn the same way, set_wheel). The handlebars' children (hbgrip_l / hbgrip_r, the riders'
## hand points) turn with them.
func set_handlebars(angle: float) -> void:
	for n in ["handlebars", "forks_u"]:
		set_bone_turn(n, Vector3.UP, -angle)

## Wheel i: steer (rad, + = right), spin (rad, + = rolling forward), travel
## (m, + = compressed / up). The matching hub bone (brake disc, caliper)
## follows the steer and travel; the suspension bone follows the travel.
func set_wheel(idx: int, steer: float, spin: float, travel: float) -> void:
	if idx >= wheel_nodes.size():
		return
	var w: Dictionary = manifest["wheels"][idx]
	var p: Array = w["pos"]
	var pivot := wheel_nodes[idx]
	# perf round 72 on High (5): each value is written only when it differs from what the node / bone holds (the same
	# values computed the same way: the result is identical). A write is never free in Godot 4.7: Node3D's setters
	# propagate the transform to every child and notify (WheelNode -> the wheel MultiMesh's whole buffer again), the
	# skeleton's re-poses every bone and re-skins the body. A parked car (the free-roam `--vehicles` row, a stopped
	# car) wrote all of it every frame.
	var pos := Vector3(p[0], p[1] + travel, p[2])
	var bas := Basis(Vector3.UP, -steer)
	if idx < wheel_flat.size() and wheel_flat[idx] < 1.0:
		# a burst tyre (VehicleDamage.burst_tyre): squashed down to its rim
		bas = bas * Basis.from_scale(Vector3(1.0, wheel_flat[idx], 1.0))
	if not SKIP_SAME or pivot.transform != Transform3D(bas, pos):
		pivot.transform = Transform3D(bas, pos)
	# rolling forward (towards -Z) turns the wheel about -X... right-hand: about +X negative
	var sb := Basis(Vector3.RIGHT, -spin)
	if not SKIP_SAME or wheel_spin[idx].basis != sb:
		wheel_spin[idx].basis = sb
	var suffix := str(w["bone"]).trim_prefix("wheel_")
	for bn in ["hub_" + suffix]:
		var i := bone_index(bn)
		if i >= 0:
			var rest: Transform3D = _bone_rest[i]
			_pose_pos(i, rest.origin + Vector3(0, travel, 0))
			_pose_rot(i, rest.basis.get_rotation_quaternion() * Quaternion(Vector3.UP, -steer))
	var si := bone_index("suspension_" + suffix)
	if si >= 0:
		var r2: Transform3D = _bone_rest[si]
		_pose_pos(si, r2.origin + Vector3(0, travel, 0))

## perf round 72 on High (5): skip a node / bone write whose value is already there (QC_VEH_SKIP_SAME=0: write always)
static var SKIP_SAME := OS.get_environment("QC_VEH_SKIP_SAME") != "0"

## Main-thread round 4 (11-10): a bone write that cannot be seen is not made. A moving car's hub and suspension
## bones (the brake discs and struts: they follow the wheels' travel and steer) and its steering wheel change by a
## fraction of a millimetre or of a degree every frame, and each write re-sends the car's whole skeleton (~85 binds of
## the drawn body). A write is skipped while the new value is within POSE_EPS_RAD (0.02 deg, under half a pixel of the
## headset's ~20 pixels a degree) of the value the bone holds, as seen from the camera: a position within
## distance x POSE_EPS_RAD metres, a rotation within that length swept over the vehicle's own size (so no point of the
## vehicle is off by more). The comparison is with the value held, so the error never adds up; the bone is written as
## soon as the difference could be seen, and always within POSE_EXACT_M of the camera (the player's own car and the
## cars beside it: exact, as before). QC_OLD_VEH_POSE_EPS=1: every change written.
static var OLD_POSE_EPS := OS.get_environment("QC_OLD_VEH_POSE_EPS") == "1"
static var OLD_SKIN_BIND := OS.get_environment("QC_OLD_VEH_SKIN_BIND") == "1"
const POSE_EPS_RAD := 0.00035
const POSE_EXACT_M := 5.0
var _cam_dist := 0.0     ## the camera's distance at the last update_lod (0 until then: exact)
var _reach := -1.0       ## the vehicle's size (its box's diagonal, m): the lever of a bone's rotation
static var pose_writes := 0
static var pose_skips := 0

func _pose_eps() -> float:
	if OLD_POSE_EPS or _cam_dist <= POSE_EXACT_M:
		return 0.0
	return _cam_dist * POSE_EPS_RAD

func _pose_pos(i: int, v: Vector3) -> void:
	var cur := skeleton.get_bone_pose_position(i)
	if SKIP_SAME and cur == v:
		return
	var eps := _pose_eps()
	if eps > 0.0 and cur.distance_squared_to(v) < eps * eps:
		pose_skips += 1
		return
	pose_writes += 1
	skeleton.set_bone_pose_position(i, v)

func _pose_rot(i: int, q: Quaternion) -> void:
	var cur := skeleton.get_bone_pose_rotation(i)
	if SKIP_SAME and cur == q:
		return
	var eps := _pose_eps()
	if eps > 0.0:
		if _reach < 0.0:
			var bb: Array = manifest.get("bbox", [])
			_reach = Vector3(bb[1][0] - bb[0][0], bb[1][1] - bb[0][1], bb[1][2] - bb[0][2]).length() if bb.size() == 2 else 25.0
		# the angle between the two rotations (small: 2 x the quaternions' distance, either sign)
		var dm := Vector4(q.x - cur.x, q.y - cur.y, q.z - cur.z, q.w - cur.w).length_squared()
		var dp := Vector4(q.x + cur.x, q.y + cur.y, q.z + cur.z, q.w + cur.w).length_squared()
		var ang := 2.0 * sqrt(minf(dm, dp))
		if ang * maxf(_reach, 1.0) < eps:
			pose_skips += 1
			return
	pose_writes += 1
	skeleton.set_bone_pose_rotation(i, q)

func _pose_scale(i: int, v: Vector3) -> void:
	if not SKIP_SAME or skeleton.get_bone_pose_scale(i) != v:
		skeleton.set_bone_pose_scale(i, v)

const MAX_DENTS := 12
var _dent_pos := PackedVector4Array()
var _dent_dir := PackedVector4Array()

## Adds an impact dent (vehicle frame, Godot axes): centre, radius (m), push
## direction (into the body) and depth (m). Dents add up (the deepest 12 kept:
## a new dent near an old one merges into it).
func add_dent(pos: Vector3, radius: float, dir: Vector3, depth: float) -> void:
	for i in _dent_pos.size():
		var p := Vector3(_dent_pos[i].x, _dent_pos[i].y, _dent_pos[i].z)
		if p.distance_to(pos) < radius * 0.5:
			var dd := Vector3(_dent_dir[i].x, _dent_dir[i].y, _dent_dir[i].z)
			var nd := (dd * _dent_dir[i].w + dir * depth)
			var nlen := nd.length()
			var cap: float = maxf(_dent_dir[i].w, depth) * 1.6
			_dent_dir[i] = Vector4(nd.x / maxf(nlen, 1e-6), nd.y / maxf(nlen, 1e-6), nd.z / maxf(nlen, 1e-6), minf(nlen, cap))
			_dent_pos[i].w = maxf(_dent_pos[i].w, radius)
			_push_dents()
			return
	if _dent_pos.size() >= MAX_DENTS:
		var k := 0
		for i in _dent_dir.size():
			if _dent_dir[i].w < _dent_dir[k].w:
				k = i
		_dent_pos.remove_at(k)
		_dent_dir.remove_at(k)
	_dent_pos.append(Vector4(pos.x, pos.y, pos.z, radius))
	_dent_dir.append(Vector4(dir.x, dir.y, dir.z, depth))
	_push_dents()

func dent_count() -> int:
	return _dent_pos.size()

func clear_damage() -> void:
	_dent_pos.clear()
	_dent_dir.clear()
	_push_dents()
	for i in _bone_rest:
		skeleton.set_bone_pose_scale(i, Vector3.ONE)
	for b in ["bumper_f", "bumper_r"]:
		var bi := bone_index(b)
		if bi >= 0:
			skeleton.set_bone_pose_rotation(bi, (_bone_rest[bi] as Transform3D).basis.get_rotation_quaternion())
			skeleton.set_bone_pose_position(bi, (_bone_rest[bi] as Transform3D).origin)
	_broken.clear()
	_detached.clear()   # (a repaired car has its parts back; the pieces that fell off stay where they lie)

## The first dent gives this vehicle its own copies of its materials: the
## template's are shared by every vehicle of the model (until the feel round a
## dent on one tailgater dented every tailgater in the world the same way).
var _own_dents := false

## GPU round 4 (11-06): this vehicle's glass back to double-sided (its own copies of the one-sided glass materials,
## with the double-sided twin shader: VehicleMaterials.shader_for sets the "two_sided" meta on a one-sided shader).
## Called when a window cracks (VehicleHits): the crack decal needs both glass layers to read as before. No-op
## without one-sided glass.
var _glass_two_sided := false

func glass_two_sided() -> void:
	if _glass_two_sided or not VehicleMaterials.GLASS_CULL:
		return
	_glass_two_sided = true
	for k in materials.keys():
		var mat: ShaderMaterial = materials[k]
		if mat == null or mat.shader == null or not mat.shader.has_meta("two_sided"):
			continue
		var copy := copy_material(mat)
		copy.shader = mat.shader.get_meta("two_sided") as Shader
		replace_material(mat, copy)
		if OS.get_environment("QC_VEH_GLASS_DBG") == "1":
			print("[veh] %s: glass material %s two-sided" % [model_name, k])

## Cheaper reflections (12-25, user OK; a VR budget difference): the windows of the vehicle the player sits in show no
## reflection of the street from inside. From the driver's seat they are a blended layer over most of both eyes, and
## with engine patch 0038 a pixel that reflects nothing reads no reflection. This vehicle's own copies of the glass
## materials (a merged surface: only its glass slots); the sun's glint on the glass stays, and so does everything else that
## reflects: the paint, the chrome, the mirrors, every other vehicle's glass. Off again when the player gets out.
## QC_OLD_SEAT_GLASS=1: before.
const SEAT_GLASS_PARAMS := ["spec_refl", "reflective_k"]
var _seat_glass := false
var _seat_own := {}   ## the glass materials that are this vehicle's own copies: material -> true
var _seat_was := {}   ## surface key -> {parameter: its value with the reflection} (a merged surface: its slots' own materials)

func seat_glass(on: bool) -> void:
	if on == _seat_glass or (on and OS.get_environment("QC_OLD_SEAT_GLASS") == "1"):
		return
	_seat_glass = on
	for e: Array in _glass_surfaces():
		var mat: ShaderMaterial = e[0]
		if on and not _seat_own.has(mat) and not (_own_dents and materials.values().has(mat)):
			var own := copy_material(mat)
			for m in mat.get_meta_list():
				own.set_meta(m, mat.get_meta(m))
			replace_material(mat, own)
			_seat_own[own] = true
			e[0] = own
		_glass_reflects(e, not on)

## the shown surfaces with window glass: [material, surface key, its glass slots (a merged surface; else empty)]
func _glass_surfaces() -> Array:
	var out := []
	var seen := {}
	var mats: Dictionary = manifest.get("materials", {})
	for mi: MeshInstance3D in find_children("*", "MeshInstance3D", true, false):
		if mi.mesh == null:
			continue
		for s in mini(mi.mesh.get_surface_count(), mi.get_surface_override_material_count()):
			var src := mi.mesh.surface_get_material(s)
			var mat := mi.get_surface_override_material(s) as ShaderMaterial
			if src == null or mat == null or seen.has(mat):
				continue
			var key := src.resource_name
			var merged := key.begins_with("merge:")
			var keys: Array = Array(VehicleMerge.slot_keys(key)) if merged else [key]
			var slots := []
			for i in keys.size():
				var d = mats.get(keys[i], null)
				if d is Dictionary and str(d.get("mode", "")) == "blend" and str(d.get("shader", "")).contains("glass"):
					slots.append(i)
			if not slots.is_empty():
				seen[mat] = true
				out.append([mat, key, slots if merged else []])
	return out

func _glass_reflects(e: Array, yes: bool) -> void:
	var mat: ShaderMaterial = e[0]
	var key: String = e[1]
	if key.begins_with("merge:"):
		var data = mat.get_shader_parameter("slot_data")
		if data == null:
			return
		var keys := VehicleMerge.slot_keys(key)
		for i: int in e[2]:
			for n: String in SEAT_GLASS_PARAMS:
				# (a glass that also stands alone in another LOD's body has its own material at 0 while seated: its value then)
				var sm: ShaderMaterial = materials.get(keys[i])
				var v = 0.0
				if yes and _seat_was.has(keys[i]):
					v = _seat_was[keys[i]][n]
				elif yes and sm != null:
					v = sm.get_shader_parameter(n)
				data = VehicleMerge.with_slot(data, i, n, float(v) if v != null else 0.0)
		mat.set_shader_parameter("slot_data", data)
		return
	if not _seat_was.has(key):
		_seat_was[key] = {}
		for n: String in SEAT_GLASS_PARAMS:
			_seat_was[key][n] = mat.get_shader_parameter(n)
	for n: String in SEAT_GLASS_PARAMS:
		mat.set_shader_parameter(n, _seat_was[key][n] if yes else 0.0)

func _own_materials() -> void:
	if _own_dents:
		return
	_own_dents = true
	for k in materials.keys():
		var mat: ShaderMaterial = materials[k]
		var copy := copy_material(mat) if COPY_NO_SYNC else mat.duplicate() as ShaderMaterial
		replace_material(mat, copy)
		if _own_plate.has(k):
			_own_plate[k] = true

## Perf round 72 on High (5): a vehicle material's own copy without Resource.duplicate(). duplicate() lists the
## material's properties, and ShaderMaterial answers that with two rendering-server getters per shader parameter
## (shader_get_parameter_default) besides the shader's list: ~200 getters per material, ~8,000 for a car's first dent.
## A getter waits for the render thread (or, with one thread, flushes the loader threads' queued commands): with a
## render thread the desktop drive's first dents of traffic cars took 1-2 s each inside the physics step. The copy
## is the same material: the same shader, render priority and next pass, and every parameter this material has set
## (a parameter it never set reads the shader's default in both). The uniform names come from the shader once
## (Shader.get_shader_uniform_list, one getter per shader, warmed with the vehicle shaders: warm_shaders).
## QC_VEH_COPY_SYNC=1: duplicate() as before.
static var COPY_NO_SYNC := OS.get_environment("QC_VEH_COPY_SYNC") != "1"
static var _uniform_names := {}   ## Shader instance id -> PackedStringArray
static var _uniform_lock := Mutex.new()

static func uniform_names(sh: Shader) -> PackedStringArray:
	if sh == null:
		return PackedStringArray()
	var id := sh.get_instance_id()
	_uniform_lock.lock()
	var have: bool = _uniform_names.has(id)
	var names: PackedStringArray = _uniform_names.get(id, PackedStringArray())
	_uniform_lock.unlock()
	if have:
		return names
	for u in sh.get_shader_uniform_list(false):
		names.append(String(u["name"]))
	_uniform_lock.lock()
	_uniform_names[id] = names
	_uniform_lock.unlock()
	return names

static func copy_material(mat: ShaderMaterial) -> ShaderMaterial:
	var copy := ShaderMaterial.new()
	copy.resource_name = mat.resource_name
	copy.resource_local_to_scene = mat.resource_local_to_scene
	copy.shader = mat.shader
	copy.render_priority = mat.render_priority
	copy.next_pass = mat.next_pass
	for n in uniform_names(mat.shader):
		var v: Variant = mat.get_shader_parameter(n)
		if v != null:
			copy.set_shader_parameter(n, v)
	return copy

func _push_dents() -> void:
	if not _dent_pos.is_empty():
		_own_materials()
	var pos := PackedVector4Array(_dent_pos)
	var dir := PackedVector4Array(_dent_dir)
	pos.resize(MAX_DENTS)
	dir.resize(MAX_DENTS)
	for k in materials:
		var m: ShaderMaterial = materials[k]
		m.set_shader_parameter("dent_pos", pos)
		m.set_shader_parameter("dent_dir", dir)
		m.set_shader_parameter("dent_count", _dent_pos.size())
	for mi in find_children("*", "MeshInstance3D", true, false):
		for s in (mi as MeshInstance3D).get_surface_override_material_count():
			var om := (mi as MeshInstance3D).get_surface_override_material(s) as ShaderMaterial
			if om and not materials.values().has(om):   # per-surface copies (no tangents)
				om.set_shader_parameter("dent_pos", pos)
				om.set_shader_parameter("dent_dir", dir)
				om.set_shader_parameter("dent_count", _dent_pos.size())

var _broken := {}

## A window / windscreen shatters: its glass (skinned to the window bone
## alone) is collapsed onto the bone. Returns false if already broken / absent.
func break_glass(bone: String) -> bool:
	var i := bone_index(bone)
	if i < 0 or _broken.has(bone):
		return false
	_broken[bone] = true
	skeleton.set_bone_pose_scale(i, Vector3.ONE * 0.0001)
	return true

## A part hanging off its mounts after a crash (bumpers): amount 0..1 drops it up
## to 8 cm and tilts it up to 14 deg about its width, rolled towards the side that
## was hit (side_x: the impact's x in the vehicle frame). FITTED (feel round).
func hang_part(bone: String, amount: float, side_x: float) -> void:
	var i := bone_index(bone)
	if i < 0:
		return
	var rest: Transform3D = _bone_rest[i]
	var q := Quaternion(Vector3.RIGHT, deg_to_rad(14.0) * amount * (1.0 if bone.ends_with("_f") else -1.0)) 		* Quaternion(Vector3.FORWARD, deg_to_rad(6.0) * amount * signf(side_x + 0.001))
	skeleton.set_bone_pose_rotation(i, rest.basis.get_rotation_quaternion() * q)
	skeleton.set_bone_pose_position(i, rest.origin + Vector3(0.0, -0.08 * amount, 0.0))   # the parent (chassis) is level in the vehicle frame

## A fragment part breaking off (vehicles round 10-26, user: "a damaged hood must fly off as in the game"; doors,
## bumpers ...). The part's geometry is the hd body's triangles whose three vertices are skinned mostly to the part's
## bone or a bone under it (a door's window, a bonnet's mod_col pieces; broken glass left out), in the bone's own
## frame, unskinned: one ArrayMesh per model and bone (static cache, built from the unmerged ImporterMesh's CPU arrays
## as glass_boxes). On the car the bone is collapsed (as break_glass: its skin and its children's vanish); the piece
## becomes its own RigidBody3D at the bone's current pose (an ajar door's swing included), with the fragment child's
## mass (manifest frag_children), a box collider from its bounds, the car's materials (copies with no dents: their
## dent centres are in the car's frame). Returns the body (null: no such bone / no geometry / already off).
static var _part_cache: Dictionary = {}
var _detached: Dictionary = {}

func is_detached(bone: String) -> bool:
	return _detached.has(bone)

## The bone and every bone under it (indices).
func _bone_subtree(i: int) -> Dictionary:
	var out := {i: true}
	var stack: Array[int] = [i]
	while not stack.is_empty():
		var b: int = stack.pop_back()
		for c in skeleton.get_bone_children(b):
			if not out.has(c):
				out[c] = true
				stack.append(c)
	return out

## The parts' geometry is cut once per model for every part bone (PARTS) in one pass over the hd body: on a
## WorkerThreadPool task (prewarm_parts: the car's first hit starts it; a tailgater's body is ~33k vertices, 40 ms of
## GDScript, too long for the main thread in VR), from plain data the main thread gathers first (the unmerged
## ImporterMesh, the skin's bind -> bone map, each part's bone subtree and rest frame). The task returns arrays only;
## the ArrayMesh is made on the main thread (part_mesh). A triangle whose indices fall outside its surface's vertex
## array is skipped (some imported surfaces carry them).
const PARTS := ["bonnet", "boot", "door_dside_f", "door_pside_f", "door_dside_r", "door_pside_r", "bumper_f", "bumper_r"]
static var _part_tasks: Dictionary = {}    ## model -> [task id, result holder]
static var _part_data: Dictionary = {}     ## model -> {bone: {"surfaces": [[arrays, key]], "aabb": AABB}}
## (12-24) Leaving the tree waited for the car's cut, and the player taking a traffic car reparents it (tree_exiting)
## in the frame the cut was started: 264-394 ms at each entry without a fade on the headset. A cut still running then
## stays in _part_tasks, for whoever asks for the parts next, trim_idle or the quit. QC_OLD_PART_COLLECT=1: as before.
static var OLD_PART_COLLECT := OS.get_environment("QC_OLD_PART_COLLECT") == "1"
static var part_collect_waits := 0   ## cuts waited for as their car left the tree (tests)

## Starts the model's part cut on a worker (once per model).
func prewarm_parts() -> void:
	if _part_data.has(model_name) or _part_tasks.has(model_name) or skeleton == null:
		return
	var mi: MeshInstance3D = body.get("hd", body.values()[0] if not body.is_empty() else null)
	var gm = mi.get_meta("unmerged", mi.mesh) if mi != null else null
	if gm == null:
		_part_data[model_name] = {}
		return
	var bind := PackedInt32Array()
	if mi.skin != null:
		for k in mi.skin.get_bind_count():
			var bb := mi.skin.get_bind_bone(k)
			if bb < 0:
				bb = skeleton.find_bone(mi.skin.get_bind_name(k))
			bind.append(bb)
	var parts := {}
	for p in PARTS:
		var bi := bone_index(p)
		if bi < 0:
			continue
		var sub := _bone_subtree(bi)
		for g in _broken:
			sub.erase(bone_index(g))
		parts[p] = {"sub": sub, "inv": skeleton.get_bone_global_rest(bi).affine_inverse()}
	var holder := {}
	# memory round 7: the template no longer keeps the unmerged body (gm is then the merged ArrayMesh, whose arrays
	# are read back from the renderer: never on a worker); the task reads the model's glb again and cuts its hd body
	var glb := "" if gm is ImporterMesh else ProjectSettings.globalize_path(VEH_DIR.path_join(model_name).path_join("%s.glb" % model_name))
	_part_tasks[model_name] = [_start_cut(gm, glb, manifest, bind, parts, holder), holder]
	# every WorkerThreadPool task must be waited for (a task never collected crashed the headless jack test at exit):
	# the model that started it collects it when it leaves the tree, if nothing did before
	if not tree_exiting.is_connected(_collect_part_task):
		tree_exiting.connect(_collect_part_task)
	var tree := Engine.get_main_loop() as SceneTree
	if tree != null and not tree.root.tree_exiting.is_connected(_finish_part_tasks):
		tree.root.tree_exiting.connect(_finish_part_tasks)

## (static: the task holds nothing of the car, which may be freed before it runs)
static func _start_cut(gm: Resource, glb: String, man: Dictionary, bind: PackedInt32Array, parts: Dictionary, holder: Dictionary) -> int:
	return LoaderWatch.add_task(func() -> void:
		var src: Variant = gm if glb == "" else _hd_source_from_glb(glb, man)
		holder["out"] = _cut_parts(src, bind, parts) if src != null else {}, false, "vehicle parts")

func _collect_part_task() -> void:
	if not _part_tasks.has(model_name):
		return
	if not WorkerThreadPool.is_task_completed(int(_part_tasks[model_name][0])):
		if not OLD_PART_COLLECT:
			return
		part_collect_waits += 1
	_parts_ready(true)

## Collects the finished cuts nobody asked for; a model whose template went meanwhile keeps none (evict).
static func _reap_part_tasks(wait := false) -> void:
	for m: String in _part_tasks.keys():
		var e: Array = _part_tasks[m]
		if not wait and not WorkerThreadPool.is_task_completed(int(e[0])):
			continue
		WorkerThreadPool.wait_for_task_completion(int(e[0]))
		_part_tasks.erase(m)
		if _templates.has(m):
			_part_data[m] = (e[1] as Dictionary).get("out", {})

## The quit (the root leaves the tree): the cuts still running are waited for.
static func _finish_part_tasks() -> void:
	_reap_part_tasks(true)

## The cut (worker side: no node is touched).
static func _cut_parts(gm: Resource, bind: PackedInt32Array, parts: Dictionary) -> Dictionary:
	var out := {}
	var imp := gm is ImporterMesh
	var n_surf: int = (gm as ImporterMesh).get_surface_count() if imp else (gm as Mesh).get_surface_count()
	var bone_part := {}
	for p in parts:
		for b in parts[p]["sub"]:
			bone_part[b] = p
	for s in n_surf:
		var src: Material = (gm as ImporterMesh).get_surface_material(s) if imp else (gm as Mesh).surface_get_material(s)
		var arr: Array = (gm as ImporterMesh).get_surface_arrays(s) if imp else (gm as Mesh).surface_get_arrays(s)
		var verts: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
		var bones: Variant = arr[Mesh.ARRAY_BONES]
		var wts: Variant = arr[Mesh.ARRAY_WEIGHTS]
		if not (bones is PackedInt32Array) or not (wts is PackedFloat32Array) or verts.is_empty():
			continue
		var bw: PackedInt32Array = bones
		var ww: PackedFloat32Array = wts
		var per := bw.size() / verts.size()
		var nv := verts.size()
		var owner := PackedStringArray()
		owner.resize(nv)
		var any := false
		for vi in nv:
			var best := 0
			for j in range(1, per):
				if ww[vi * per + j] > ww[vi * per + best]:
					best = j
			var sk_b: int = bw[vi * per + best]
			if sk_b < bind.size():
				sk_b = bind[sk_b]
			var p: String = bone_part.get(sk_b, "")
			owner[vi] = p
			any = any or p != ""
		if not any:
			continue
		var idx: PackedInt32Array = arr[Mesh.ARRAY_INDEX] if arr[Mesh.ARRAY_INDEX] is PackedInt32Array else PackedInt32Array(range(nv))
		var norms: Variant = arr[Mesh.ARRAY_NORMAL]
		var tans: Variant = arr[Mesh.ARRAY_TANGENT]
		var uvs: Variant = arr[Mesh.ARRAY_TEX_UV]
		var uv2s: Variant = arr[Mesh.ARRAY_TEX_UV2]
		var cols: Variant = arr[Mesh.ARRAY_COLOR]
		var acc := {}   # part -> {remap, v, n, t, uv, uv2, col, i}
		for t in range(0, idx.size() - 2, 3):
			var a: int = idx[t]
			var b2: int = idx[t + 1]
			var c: int = idx[t + 2]
			if a >= nv or b2 >= nv or c >= nv:
				continue
			var p: String = owner[a]
			if p == "" or owner[b2] != p or owner[c] != p:
				continue
			if not acc.has(p):
				# (plain Arrays while filling: a packed array read out of a Dictionary is a copy)
				acc[p] = {"remap": {}, "v": [], "n": [], "t": [], "uv": [], "uv2": [], "col": [], "i": []}
			var d: Dictionary = acc[p]
			var inv: Transform3D = parts[p]["inv"]
			for o in [a, b2, c]:
				var rm: Dictionary = d["remap"]
				if not rm.has(o):
					rm[o] = (d["v"] as Array).size()
					(d["v"] as Array).append(inv * verts[o])
					if norms is PackedVector3Array:
						(d["n"] as Array).append((inv.basis * (norms as PackedVector3Array)[o]).normalized())
					if tans is PackedFloat32Array:
						var tf: PackedFloat32Array = tans
						var tv := inv.basis * Vector3(tf[o * 4], tf[o * 4 + 1], tf[o * 4 + 2])
						(d["t"] as Array).append_array([tv.x, tv.y, tv.z, tf[o * 4 + 3]])
					if uvs is PackedVector2Array:
						(d["uv"] as Array).append((uvs as PackedVector2Array)[o])
					if uv2s is PackedVector2Array:
						(d["uv2"] as Array).append((uv2s as PackedVector2Array)[o])
					if cols is PackedColorArray:
						(d["col"] as Array).append((cols as PackedColorArray)[o])
				(d["i"] as Array).append(rm[o])
		for p in acc:
			var d: Dictionary = acc[p]
			var v := PackedVector3Array(d["v"])
			var na := []
			na.resize(Mesh.ARRAY_MAX)
			na[Mesh.ARRAY_VERTEX] = v
			na[Mesh.ARRAY_INDEX] = PackedInt32Array(d["i"])
			if (d["n"] as Array).size() == v.size():
				na[Mesh.ARRAY_NORMAL] = PackedVector3Array(d["n"])
			if (d["t"] as Array).size() == v.size() * 4:
				na[Mesh.ARRAY_TANGENT] = PackedFloat32Array(d["t"])
			if (d["uv"] as Array).size() == v.size():
				na[Mesh.ARRAY_TEX_UV] = PackedVector2Array(d["uv"])
			if (d["uv2"] as Array).size() == v.size():
				na[Mesh.ARRAY_TEX_UV2] = PackedVector2Array(d["uv2"])
			if (d["col"] as Array).size() == v.size():
				na[Mesh.ARRAY_COLOR] = PackedColorArray(d["col"])
			var box := AABB(v[0], Vector3.ZERO)
			for q in v:
				box = box.expand(q)
			if not out.has(p):
				out[p] = {"surfaces": [], "aabb": box}
			(out[p]["surfaces"] as Array).append([na, src.resource_name if src else ""])
			out[p]["aabb"] = (out[p]["aabb"] as AABB).merge(box)
	return out

## The model's cut, waiting for its task when it is still running (started here if it was not).
func _parts_ready(wait: bool) -> bool:
	if _part_data.has(model_name):
		return true
	prewarm_parts()
	if not _part_tasks.has(model_name):
		return _part_data.has(model_name)
	var e: Array = _part_tasks[model_name]
	if not wait and not WorkerThreadPool.is_task_completed(int(e[0])):
		return false
	WorkerThreadPool.wait_for_task_completion(int(e[0]))
	_part_data[model_name] = (e[1] as Dictionary).get("out", {})
	_part_tasks.erase(model_name)
	return true

## Main-thread round (11-10): true when the model's cut is in (never waits; starts the cut's task if nothing has).
func parts_ready_now() -> bool:
	return _parts_ready(false)

## {"mesh": ArrayMesh (bone frame), "aabb": AABB, "keys": [material key per surface]} or {} (main thread).
func part_mesh(bone: String) -> Dictionary:
	var ck := model_name + "/" + bone
	if _part_cache.has(ck):
		return _part_cache[ck]
	_parts_ready(true)
	var d: Dictionary = (_part_data.get(model_name, {}) as Dictionary).get(bone, {})
	var out := {}
	if not d.is_empty():
		var am := ArrayMesh.new()
		var keys: Array[String] = []
		for sa in d["surfaces"]:
			am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, sa[0])
			keys.append(str(sa[1]))
		out = {"mesh": am, "aabb": d["aabb"], "keys": keys}
	_part_cache[ck] = out
	return out

## The part's fragment mass (manifest frag_children), else DEFAULT_PART_MASS.
const DEFAULT_PART_MASS := 15.0
func part_mass(bone: String) -> float:
	for c in manifest.get("frag_children", []):
		if str(c.get("bone", "")) == bone and float(c.get("mass", 0.0)) > 0.0:
			return float(c["mass"])
	return DEFAULT_PART_MASS

## Breaks `bone` off (see part_mesh): the free body, added to `world` (the car's parent), or null.
func detach_part(bone: String, world: Node) -> RigidBody3D:
	if _detached.has(bone) or world == null:
		return null
	var bi := bone_index(bone)
	if bi < 0:
		return null
	var pm := part_mesh(bone)
	if pm.is_empty():
		return null
	var xf := skeleton.global_transform * skeleton.get_bone_global_pose(bi)
	_detached[bone] = true
	skeleton.set_bone_pose_scale(bi, Vector3.ONE * 0.0001)
	var rb := RigidBody3D.new()
	rb.name = "Part_" + bone
	rb.mass = part_mass(bone)
	var pmat := PhysicsMaterial.new()
	pmat.friction = 0.4    # materials.dat CAR_METAL (GtaVehicle.CAR_METAL_FRICTION / ELASTICITY)
	pmat.bounce = 0.1
	rb.physics_material_override = pmat
	var cs := CollisionShape3D.new()
	var bx := BoxShape3D.new()
	var aabb: AABB = pm["aabb"]
	bx.size = aabb.size.max(Vector3.ONE * 0.04)
	cs.shape = bx
	cs.position = aabb.get_center()
	rb.add_child(cs)
	var mesh_i := MeshInstance3D.new()
	mesh_i.mesh = pm["mesh"]
	var keys: Array = pm["keys"]
	for s in keys.size():
		var m: Material = materials.get(keys[s], null)
		if m is ShaderMaterial:
			var c := (m as ShaderMaterial).duplicate() as ShaderMaterial
			c.set_shader_parameter("dent_count", 0)
			if _seat_glass and _seat_was.has(keys[s]):   # (a door off the seated car: its window lies outside, reflecting)
				for n: String in SEAT_GLASS_PARAMS:
					c.set_shader_parameter(n, _seat_was[keys[s]][n])
			mesh_i.set_surface_override_material(s, c)
		elif m != null:
			mesh_i.set_surface_override_material(s, m)
	rb.add_child(mesh_i)
	world.add_child(rb)
	rb.global_transform = Transform3D(xf.basis.orthonormalized(), xf.origin)
	return rb

## The windows' boxes in the model's frame (combat round 4: where a bullet meets glass): window / windscreen bone
## -> AABB of the glass vertices skinned to it (the manifest's *glass* shader surfaces of the hd body). Measured once
## per model (static cache).
static var _glass_cache: Dictionary = {}
func glass_boxes() -> Dictionary:
	if _glass_cache.has(model_name):
		return _glass_cache[model_name]
	# memory round 7: measured with the template (_finish_template), from the hd body before the merges
	var tg: Variant = (_templates.get(model_name, {}) as Dictionary).get("glass")
	if tg is Dictionary:
		_glass_cache[model_name] = tg
		return tg
	var mi: MeshInstance3D = body.get("hd", body.values()[0] if not body.is_empty() else null)
	# the pieces as the game's materials split them (before VehicleMerge)
	var gm = mi.get_meta("unmerged", mi.mesh) if mi != null else null
	var out := _glass_of(mi, gm, skeleton, manifest.get("materials", {}))
	_glass_cache[model_name] = out
	return out

## glass_boxes' measure on a body mesh (`gm`: an ImporterMesh, or a Mesh read back from the renderer: main thread).
static func _glass_of(mi: MeshInstance3D, gm: Variant, skeleton: Skeleton3D, mats: Dictionary) -> Dictionary:
	var out := {}
	var imp := gm is ImporterMesh
	if mi != null and gm != null and skeleton != null:
		var names := {}
		for s in gm.get_surface_count():
			var src: Material = gm.get_surface_material(s) if imp else gm.surface_get_material(s)
			var key := src.resource_name if src else ""
			if not str((mats.get(key, {}) as Dictionary).get("shader", "")).contains("glass"):
				continue
			var arr: Array = gm.get_surface_arrays(s) if imp else gm.surface_get_arrays(s)
			var verts: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
			var bones: Variant = arr[Mesh.ARRAY_BONES]
			var wts: Variant = arr[Mesh.ARRAY_WEIGHTS]
			if not (bones is PackedInt32Array) or not (wts is PackedFloat32Array) or verts.is_empty():
				continue
			var per := (bones as PackedInt32Array).size() / verts.size()
			for vi in verts.size():
				var best := 0
				for j in range(1, per):
					if (wts as PackedFloat32Array)[vi * per + j] > (wts as PackedFloat32Array)[vi * per + best]:
						best = j
				var bi: int = (bones as PackedInt32Array)[vi * per + best]
				if not names.has(bi):
					var bn := ""
					if mi.skin != null and bi < mi.skin.get_bind_count():
						bn = str(mi.skin.get_bind_name(bi))
						if bn == "" and mi.skin.get_bind_bone(bi) >= 0:
							bn = skeleton.get_bone_name(mi.skin.get_bind_bone(bi))
					elif bi < skeleton.get_bone_count():
						bn = skeleton.get_bone_name(bi)
					names[bi] = bn if bn.begins_with("window") or bn.begins_with("windscreen") else ""
				var b: String = names[bi]
				if b == "":
					continue
				if out.has(b):
					out[b] = (out[b] as AABB).expand(verts[vi])
				else:
					out[b] = AABB(verts[vi], Vector3.ZERO)
	return out

## Burst tyres (VehicleDamage): wheel index -> the share of its height left (1 = whole).
var wheel_flat := PackedFloat32Array()

## The steering wheel's rim (VR hands on the wheel, VrWheelGrip): {"radius": the rim's centreline radius (m),
## "outer": its outer radius, "tube": the rim's thickness, "verts": vertices measured} from the hd body's vertices
## mostly skinned to the steeringwheel bone, in that bone's rest frame (its local z the column): the outer radius is
## the farthest from the column, the thickness the rim ring's extent along the column (a round section: as thick as
## it is deep), the centreline half a thickness in from the outside. {} when the body has no steering wheel skin.
## Measured once per model (static cache; the unmerged ImporterMesh's CPU arrays, as glass_boxes).
static var _rim_cache: Dictionary = {}
func steering_rim() -> Dictionary:
	if _rim_cache.has(model_name):
		return _rim_cache[model_name]
	# memory round 7: measured with the template (_finish_template)
	var tr: Variant = (_templates.get(model_name, {}) as Dictionary).get("rim")
	if tr is Dictionary:
		_rim_cache[model_name] = tr
		return tr
	var mi: MeshInstance3D = body.get("hd", body.values()[0] if not body.is_empty() else null)
	var gm = mi.get_meta("unmerged", mi.mesh) if mi != null else null
	var out := _rim_of(mi, gm, skeleton)
	_rim_cache[model_name] = out
	return out

## steering_rim's measure on a body mesh (see _glass_of).
static func _rim_of(mi: MeshInstance3D, gm: Variant, skeleton: Skeleton3D) -> Dictionary:
	var out := {}
	var wb := skeleton.find_bone("steeringwheel") if skeleton != null else -1
	if mi != null and wb >= 0 and gm != null and skeleton != null:
		var imp := gm is ImporterMesh
		var inv := skeleton.get_bone_global_rest(wb).affine_inverse()
		# the skin's bind indices that are the steering wheel bone
		var binds := {}
		if mi.skin != null:
			for b in mi.skin.get_bind_count():
				var bn := str(mi.skin.get_bind_name(b))
				var sb := skeleton.find_bone(bn) if bn != "" else mi.skin.get_bind_bone(b)
				if sb == wb:
					binds[b] = true
		else:
			binds[wb] = true
		var pts := PackedVector3Array()
		for s in gm.get_surface_count():
			var arr: Array = gm.get_surface_arrays(s) if imp else gm.surface_get_arrays(s)
			var verts: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
			var bones: Variant = arr[Mesh.ARRAY_BONES]
			var wts: Variant = arr[Mesh.ARRAY_WEIGHTS]
			if not (bones is PackedInt32Array) or not (wts is PackedFloat32Array) or verts.is_empty():
				continue
			var bb: PackedInt32Array = bones
			var ww: PackedFloat32Array = wts
			var per := bb.size() / verts.size()
			for vi in verts.size():
				var w := 0.0
				for j in per:
					if binds.has(bb[vi * per + j]):
						w += ww[vi * per + j]
				if w >= 0.5:
					pts.append(inv * verts[vi])
		var outer := 0.0
		for p in pts:
			outer = maxf(outer, Vector2(p.x, p.y).length())
		if outer > 0.05:
			var zmin := INF
			var zmax := -INF
			for p in pts:
				if Vector2(p.x, p.y).length() > outer - 0.025:
					zmin = minf(zmin, p.z)
					zmax = maxf(zmax, p.z)
			var tube := clampf(zmax - zmin, 0.01, 0.06)
			out = {"radius": outer - tube * 0.5, "outer": outer, "tube": tube, "verts": pts.size()}
	return out

func set_wheel_flat(idx: int, k: float) -> void:
	if wheel_flat.size() < wheel_nodes.size():
		var n := wheel_flat.size()
		wheel_flat.resize(wheel_nodes.size())
		for i in range(n, wheel_flat.size()):
			wheel_flat[i] = 1.0
	if idx >= 0 and idx < wheel_flat.size():
		wheel_flat[idx] = k

## A blown-up vehicle's charring (the paint shader's burnt term, 0..1; this vehicle's own materials).
## The game's burnt-out look (vehshare.ytd vehicle_generic_burnt_out / _int, converter/vehicles.py shared ->
## gamedata/vehicles/_shared): the crackle texture goes into every material's dirt slot (so the merged surfaces,
## VehicleMerge, read it through their own dirt samplers), the dirt cover off, the charred grey as burnt_color, and
## every lamp off (set_lights).
const SHARED_DIR := "res://gamedata/vehicles/_shared"
static var _burnt_col := Color(-1, 0, 0)

static func burnt_colour() -> Color:
	if _burnt_col.r < 0.0:
		_burnt_col = Color(0.0144, 0.0144, 0.0144)
		var tex := VehicleMaterials.load_texture(SHARED_DIR.path_join("vehicle_generic_burnt_int.png"))
		var img: Image = tex.get_image() if tex != null else null
		if img != null and not img.is_empty():
			if img.is_compressed():
				img.decompress()
			img.resize(16, 16, Image.INTERPOLATE_LANCZOS)
			var acc := Color(0, 0, 0)
			for y in 16:
				for x in 16:
					acc += img.get_pixel(x, y).srgb_to_linear()   # (the mean texel, linear for the shader's vec3)
			_burnt_col = acc / 256.0
	return _burnt_col

func set_burnt(k: float) -> void:
	_own_materials()
	var crackle := VehicleMaterials.load_texture(SHARED_DIR.path_join("vehicle_generic_burnt_out.png")) if k > 0.0 else null
	var bc := burnt_colour()
	var all: Array = []
	for m in materials.values():
		all.append(m)
	for mi in find_children("*", "MeshInstance3D", true, false):
		for s in (mi as MeshInstance3D).get_surface_override_material_count():
			var om := (mi as MeshInstance3D).get_surface_override_material(s) as ShaderMaterial
			if om != null and not all.has(om):
				all.append(om)
	for m in all:
		var sm := m as ShaderMaterial
		sm.set_shader_parameter("burnt", k)
		sm.set_shader_parameter("burnt_color", Vector3(bc.r, bc.g, bc.b))
		if crackle != null:
			sm.set_shader_parameter("dirt_level", 0.0)
			if not sm.has_meta("merge_keys"):
				sm.set_shader_parameter("dirt_tex", crackle)
				sm.set_shader_parameter("has_dirt", true)
	if crackle != null:
		refresh_merged()   # the merged surfaces' slots re-read (has_dirt, the dirt texture index)
	set_lights(false)

func is_broken(bone: String) -> bool:
	return _broken.has(bone)

## Licence plate text (up to 8 of 0-9 A-Z), as SET_VEHICLE_NUMBER_PLATE_TEXT.
## The plate material becomes this instance's own on the first call (the
## template's materials are shared by every vehicle of the model).
func set_plate_text(text: String) -> void:
	plate_text = text
	var g := VehicleMaterials.plate_glyphs(text)
	for k in materials.keys():
		var mat: ShaderMaterial = materials[k]
		if mat.get_shader_parameter("is_plate"):
			if not _own_plate.has(k):
				var copy := mat.duplicate() as ShaderMaterial
				replace_material(mat, copy)
				_own_plate[k] = true
				mat = copy
			mat.set_shader_parameter("plate_glyphs", g)

var plate_text := VehicleMaterials.DEFAULT_PLATE
var _own_plate := {}

func set_lights(on: bool) -> void:
	var t0 := Time.get_ticks_usec()
	_lights_on = on
	for k in materials:
		var m: ShaderMaterial = materials[k]
		m.set_shader_parameter("lights_on", 1.0 if on else 0.0)
	set_lamps(on, _lamp_brake, _lamp_rev)
	FrameProbe.add("veh.lights", Time.get_ticks_usec() - t0)

## The lamps one by one (VehicleLamps): head and tail lamps with the lights, the brake and reversing lamps by the
## driving; written to the materials only when a lamp changes.
var _lamp_brake := false
var _lamp_rev := false
var _lamp_key := -1
var _has_brake_lamps := -1
func set_lamps(lights: bool, braking: bool, reversing: bool) -> void:
	_lamp_brake = braking
	_lamp_rev = reversing
	var key := (1 if lights else 0) | (2 if braking else 0) | (4 if reversing else 0)
	if key == _lamp_key:
		return
	_lamp_key = key
	if _has_brake_lamps < 0:
		_has_brake_lamps = 1 if (bone_index("brakelight_l") >= 0 or bone_index("brakelight_m") >= 0) else 0
	var lv: Array = VehicleLamps.levels(lights, braking, reversing, _has_brake_lamps == 1)
	_lamp_lv = lv
	_push_lamps()

var _lamp_lv: Array = [Vector4.ZERO, Vector2.ZERO]
var _lamp_meshes: Array = []   ## (the body's meshes found by the last _push_lamps: set_lamp_flash writes only these)
## (instance uniforms: on every mesh of the body, LODs included; again after a LOD swap builds new ones: set_lod)
func _push_lamps() -> void:
	_lamp_meshes = find_children("*", "MeshInstance3D", true, false)
	for mi in _lamp_meshes:
		var g := mi as GeometryInstance3D
		g.set_instance_shader_parameter(&"lamp_main", _lamp_lv[0])
		g.set_instance_shader_parameter(&"lamp_ind", _lamp_lv[1])
		g.set_instance_shader_parameter(&"lamp_flash", _lamp_flash)

## Vehicle effects round (11-05): the siren settings' head- and tail-light sequencers (SirenLights). Per lamp
## (head left, head right, tail left, tail right) a level: > 0 the lamp at that level, < 0 dark, 0 = the lamp as
## set_lamps has it.
var _lamp_flash := Vector4.ZERO
func set_lamp_flash(v: Vector4) -> void:
	if v == _lamp_flash:
		return
	_lamp_flash = v
	if _lamp_meshes.is_empty():
		_lamp_meshes = find_children("*", "MeshInstance3D", true, false)
	for mi in _lamp_meshes:
		if is_instance_valid(mi):
			(mi as GeometryInstance3D).set_instance_shader_parameter(&"lamp_flash", v)

## Dirt level at fraction t of the model's [dirtLevelMin, dirtLevelMax].
func dirt_draw(t: float) -> float:
	var v: Dictionary = manifest.get("vehicle", {})
	var lo := float(v.get("dirtLevelMin", 0.0))
	var hi := float(v.get("dirtLevelMax", lo))
	return lerpf(lo, hi, clampf(t, 0.0, 1.0))

func set_dirt(level: float) -> void:
	for k in materials:
		(materials[k] as ShaderMaterial).set_shader_parameter("dirt_level", level)

## World transform of a bone at rest (seats, doors, the driver's head).
func bone_global(n: String) -> Transform3D:
	var i := bone_index(n)
	return skeleton.global_transform * skeleton.get_bone_global_rest(i) if i >= 0 else global_transform

func wheel_radius(idx: int) -> float:
	return float(manifest["wheels"][idx].get("radius", 0.35))

func set_cast_shadows(on: bool) -> void:
	for mi in find_children("*", "GeometryInstance3D", true, false):
		(mi as GeometryInstance3D).cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if on \
			else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
