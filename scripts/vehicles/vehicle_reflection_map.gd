extends Node3D
## (no class_name: loaded by path, preload("res://scripts/vehicles/vehicle_reflection_map.gd"),
## so no class cache update is needed)
## The vehicles' reflection map, camera-centred like the game's (vehicles round
## 25; the round-22 proposal): six small cube faces rendered around the active
## camera into SubViewports and read by the vehicle shader (globals
## veh_rmap_0..5, veh_rmap_par), which builds the paint / glass / chrome / mirror
## reflections from it with its own Fresnel and grading. Godot's ReflectionProbe
## cannot be graded per pixel (its sunlit street turned black paint brown,
## rounds 21-22); this map can: the scenery is graded towards the game's
## low-detail, neutral reflection while the sky keeps its colour and its sharp
## line across the shoulders.
##
## Content: everything but the vehicles (VEHICLE_LAYER) and peds (PED_LAYER),
## beyond NEAR metres (the player's own body and the nearest kerb never fill it),
## with the world's environment (sky, fog). No shadows: the cameras do not see
## the directional light's layer (QC_RMAP_SUN=1 keeps it).
##
## Quest budget: FACE_PX square faces, one face rendered per frame while a
## refresh runs (after the camera moved MOVE_M metres, at most every
## MIN_INTERVAL seconds), so one small extra scene pass on those frames only.

const VEHICLE_LAYER := 1 << 18
const PED_LAYER := 1 << 19
## the sun's own layer while the map exists (the main camera and every other
## cull mask include it; the map's cameras leave it out)
const SUN_LAYER := 1 << 17
## the map's own World3D (QC_RMAP_LOD, default on): copies of the streamer's
## resident LOD / SLOD cell meshes (and water) are the only geometry its cameras
## draw, with the main world's environment (sky, fog, ambient). The game's
## reflection map holds low-detail scenery; the full scene cost 436-660 draws
## and 2.3-2.8 M primitives per face on the desktop proxy (round 25).
const RMAP_LAYER := 1
## lowest streamer cell level copied beyond NEAR_LOD (1: LOD, 2+: SLOD; 3: same
## paint numbers as 1 at 136 instead of 1251 units, 65-89 instead of 277-539
## draws per side face); QC_RMAP_LEVEL
const MIN_LEVEL := 3
## the level-1 LOD cell meshes within this distance are loaded for the map
## although the streamer shows HD there (its open cells drop them): the near
## street's facades, which the game's low-LOD map holds (black doors read 18-27
## in the references where ours stayed at the paint's 11 without them); QC_RMAP_NEAR_LOD
const NEAR_LOD := 250.0
## scenery copied only within this distance of the map's centre (its box); QC_RMAP_REACH
const REACH := 3000.0
const FACE_PX := 64
const NEAR := 2.0
const FAR := 3000.0
const MOVE_M := 3.0
const MIN_INTERVAL := 0.5
## (face forward, face up): +X, -X, +Y, -Y, +Z, -Z (the shader's rmap() uses the same)
const FACES := [[Vector3.RIGHT, Vector3.UP], [Vector3.LEFT, Vector3.UP], [Vector3.UP, Vector3.BACK],
	[Vector3.DOWN, Vector3.FORWARD], [Vector3.BACK, Vector3.UP], [Vector3.FORWARD, Vector3.UP]]

static var _instance: Node3D
## captures: centre the map here (+ 1.2 m) instead of the camera
static var anchor: Node3D = null

var _vps: Array[SubViewport] = []
var _cams: Array[Camera3D] = []
var _at := Vector3.INF
var _since := 99.0
var _next_face := -1      ## the face to render next frame (-1: idle)
var _frames := 0
var faces_rendered := 0
var _near_units := PackedInt32Array()   ## level-1 cell units within 2 x NEAR_LOD of _near_at
var _near_at := Vector3.INF
var _pending := 0.0      ## > 0: near LOD loads requested, re-sync and refresh when in (s left)
var _scenery := {}        ## streamer unit -> [instance RID, Mesh] (RMAP_LAYER copies)
var _lod_only := OS.get_environment("QC_RMAP_LOD") != "0"
var _world: World3D = null
## the main sun copied into the map's world (direction, colour, energy; no shadows):
## the game's map scenery is sunlit (QC_RMAP_LIT=0: ambient only)
var _sun: DirectionalLight3D = null
var _stats_face := -1     ## QC_RMAP_STATS=1: the face rendered last frame (cost print)

## QC_RMAP_DUMP=<dir>: the six faces as PNGs (fitting)
var _dumps := 0
func _dump_faces() -> void:
	var d := OS.get_environment("QC_RMAP_DUMP")
	if d.is_empty():
		return
	for i in 6:
		_vps[i].get_texture().get_image().save_png(d.path_join("rmap_%02d_face%d.png" % [_dumps, i]))
	_dumps += 1

## Cost of one face (QC_RMAP_STATS=1; desktop proxy): GPU / CPU ms of the
## face's last render, its draw calls and primitives.
func _print_stats(i: int) -> void:
	var rid := _vps[i].get_viewport_rid()
	var draws := RenderingServer.viewport_get_render_info(rid, RenderingServer.VIEWPORT_RENDER_INFO_TYPE_VISIBLE, RenderingServer.VIEWPORT_RENDER_INFO_DRAW_CALLS_IN_FRAME)
	var prims := RenderingServer.viewport_get_render_info(rid, RenderingServer.VIEWPORT_RENDER_INFO_TYPE_VISIBLE, RenderingServer.VIEWPORT_RENDER_INFO_PRIMITIVES_IN_FRAME)
	print("[rmap] face %d scenery %d gpu %.3f ms cpu %.3f ms draws %d prims %d" % [i, _scenery.size(),
		RenderingServer.viewport_get_measured_render_time_gpu(rid),
		RenderingServer.viewport_get_measured_render_time_cpu(rid), draws, prims])

## Off by default. Round 25 (FORMATS, vehicles round 25): on the 7 street rows the
## body-band error (converter/_fit_paint.py) stays above the probe's (12.5 vs
## 10.8: black doors now neutral with the street in them, but chrome and hoods too
## bright), and one face costs 57-110 draws (Quest gate: 200 per frame in all).
## QC_RMAP=1 (headset: --veh-env=QC_RMAP=1)
static func enabled() -> bool:
	return OS.get_environment("QC_RMAP") == "1"

static func ensure(tree: SceneTree) -> Node3D:
	if _instance != null and is_instance_valid(_instance):
		return _instance
	_instance = load("res://scripts/vehicles/vehicle_reflection_map.gd").new()
	tree.root.add_child.call_deferred(_instance)
	return _instance

## Re-render all faces now (captures, teleports).
static func refresh() -> void:
	if _instance != null and is_instance_valid(_instance):
		_instance.call("_start")

static func _envf(k: String, d: float) -> float:
	return float(OS.get_environment(k)) if OS.has_environment(k) else d

func _ready() -> void:
	name = "VehicleReflectionMap"
	top_level = true
	var px := int(_envf("QC_RMAP_PX", FACE_PX))
	var near := _envf("QC_RMAP_NEAR", NEAR)
	var mask := 0xFFFFF & ~VEHICLE_LAYER & ~PED_LAYER & ~(1 << 15)   # (1 << 15: the player's lit vehicle, VehicleHeadlight)
	if OS.get_environment("QC_RMAP_SUN") != "1":
		mask &= ~SUN_LAYER
	if _lod_only:
		mask = 0xFFFFF
		_world = World3D.new()
		var mw := get_viewport().world_3d
		_world.environment = mw.environment if mw.environment != null else mw.fallback_environment
	for i in 6:
		var vp := SubViewport.new()
		vp.size = Vector2i(px, px)
		vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
		vp.positional_shadow_atlas_size = 0
		vp.msaa_3d = Viewport.MSAA_DISABLED
		vp.screen_space_aa = Viewport.SCREEN_SPACE_AA_DISABLED
		vp.use_taa = false
		vp.mesh_lod_threshold = 8.0   # coarse meshes: the game's map holds low-detail scenery
		vp.audio_listener_enable_3d = false
		if _world != null:
			vp.world_3d = _world
			# alpha = scenery coverage: where the streamer holds no LOD mesh (the open
			# cells around the camera: the near street and the ground under it) the
			# shader falls back to its sky gradient / neutral ground
			vp.transparent_bg = true
		var cam := Camera3D.new()
		cam.fov = 90.0
		cam.keep_aspect = Camera3D.KEEP_HEIGHT
		cam.near = near
		cam.far = FAR
		cam.cull_mask = mask
		cam.current = true
		vp.add_child(cam)
		add_child(vp)
		_vps.append(vp)
		_cams.append(cam)
	if OS.get_environment("QC_RMAP_STATS") == "1":
		for vp in _vps:
			RenderingServer.viewport_set_measure_render_time(vp.get_viewport_rid(), true)
	_hide_sun_from_map()
	VehicleMaterials.ensure_globals()
	for i in 6:
		RenderingServer.global_shader_parameter_set("veh_rmap_%d" % i, _vps[i].get_texture())
	_start()

## The directional light onto SUN_LAYER (so the map's cameras can leave it out:
## no shadow pass for the map, and the scenery reads as the game's evenly lit
## low-detail map). Every other cull mask keeps it (0xFFFFF).
func _hide_sun_from_map() -> void:
	if OS.get_environment("QC_RMAP_SUN") == "1":
		return
	for n in get_tree().root.find_children("*", "DirectionalLight3D", true, false):
		var l := n as DirectionalLight3D
		if l.layers == 1:
			l.layers = SUN_LAYER

func _centre() -> Vector3:
	if anchor != null and is_instance_valid(anchor):
		return anchor.global_position + Vector3.UP * 1.2
	var cam := get_viewport().get_camera_3d()
	return cam.global_position if cam else global_position

## The streamer's resident LOD / SLOD cell meshes (ids "c...", level >=
## MIN_LEVEL) and water units ("w...") as RenderingServer instances on
## RMAP_LAYER only (the main camera never sees them), synced on each refresh.
func _sync_scenery() -> void:
	var qw := get_tree().root.find_child("QuestWorld", true, false)
	var sm: Node = qw.get("streamer") if qw != null else null
	if sm == null:
		return
	var lvl := int(_envf("QC_RMAP_LEVEL", MIN_LEVEL))
	var st: Dictionary = sm.get("_st")
	var ids: PackedStringArray = sm.get("u_id")
	var levels: PackedByteArray = sm.get("u_level")
	var c := _centre()
	var near_r := _envf("QC_RMAP_NEAR_LOD", NEAR_LOD)
	var near := {}
	if near_r > 0.0:
		var aabb: PackedFloat32Array = sm.get("u_aabb")
		if _near_at.distance_to(c) > near_r:
			# candidates: a scan of all units, only after moving NEAR_LOD metres
			_near_at = c
			_near_units.clear()
			for u in ids.size():
				if int(levels[u]) == 1 and ids[u].begins_with("c") and sm._dist(c, aabb, u) < near_r * 2.0:
					_near_units.append(u)
		var now: float = sm.get("_now")
		var asked := 0
		for u in _near_units:
			if sm._dist(c, aabb, u) >= near_r:
				continue
			near[u] = true
			var e = st.get(u)
			if e == null:
				sm._request(u)   # loaded hidden (the streamer shows the HD there)
				asked += 1
			else:
				e["used"] = now   # kept while the map wants it (unload_after)
		if asked > 0:
			_pending = 3.0
	var reach := _envf("QC_RMAP_REACH", REACH)
	var keep := {}
	var scen := _world.scenario
	for u in st:
		var e: Dictionary = st[u]
		var node = e.get("node")
		if node == null or not is_instance_valid(node):
			continue
		var uid := ids[u]
		if not ((uid.begins_with("c") and int(levels[u]) >= lvl) or uid.begins_with("w") or near.has(u)):
			continue
		var mi := node as MeshInstance3D
		if mi.mesh == null:
			continue
		var bb := mi.global_transform * mi.get_aabb()
		var q := c.clamp(bb.position, bb.end)
		if q.distance_to(c) > reach:
			continue
		keep[u] = true
		if _scenery.has(u):
			continue
		var rid := RenderingServer.instance_create2(mi.mesh.get_rid(), scen)
		RenderingServer.instance_set_layer_mask(rid, RMAP_LAYER)
		RenderingServer.instance_set_transform(rid, mi.global_transform)
		RenderingServer.instance_geometry_set_cast_shadows_setting(rid, RenderingServer.SHADOW_CASTING_SETTING_OFF)
		if uid.begins_with("c"):
			RenderingServer.instance_geometry_set_shader_parameter(rid, "gta_lod_unit", 1.0)
		_scenery[u] = [rid, mi.mesh]
	for u in _scenery.keys():
		if not keep.has(u):
			RenderingServer.free_rid(_scenery[u][0])
			_scenery.erase(u)

func _copy_sun() -> void:
	if OS.get_environment("QC_RMAP_LIT") == "0":
		return
	var src: DirectionalLight3D = null
	for n in get_tree().root.find_children("*", "DirectionalLight3D", true, false):
		var l := n as DirectionalLight3D
		if l != _sun and l.visible and l.light_energy > 0.0 and l.get_viewport() == get_viewport():
			src = l
			break
	if src == null:
		return
	if _sun == null:
		_sun = DirectionalLight3D.new()
		_sun.shadow_enabled = false
		_vps[0].add_child(_sun)
	_sun.global_transform = src.global_transform
	_sun.light_color = src.light_color
	_sun.light_energy = src.light_energy * _envf("QC_RMAP_SUN_K", 1.0)
	_sun.light_indirect_energy = src.light_indirect_energy
	_sun.light_specular = src.light_specular
	_sun.sky_mode = src.sky_mode

func _exit_tree() -> void:
	for u in _scenery:
		RenderingServer.free_rid(_scenery[u][0])
	_scenery.clear()

func _start() -> void:
	if _world != null:
		var mw := get_viewport().world_3d
		var env := mw.environment if mw.environment != null else mw.fallback_environment
		if _world.environment != env:
			_world.environment = env
		_copy_sun()
		_sync_scenery()
	_at = _centre()
	global_position = _at
	for i in 6:
		_cams[i].global_transform = Transform3D(Basis.looking_at(FACES[i][0], FACES[i][1]), _at)
	_next_face = 0
	_since = 0.0
	RenderingServer.global_shader_parameter_set("veh_rmap_par", Vector4(1.0, 0.0, 0.0, 0.0))

## QC_RMAP_BENCH=1 (desktop proxy cost): after the first refresh, BENCH_N frames
## with the map idle, then BENCH_N frames rendering one face every frame; prints
## the mean frame time and the root viewport's measured GPU time of each phase.
const BENCH_N := 240
var _bench := -1 if OS.get_environment("QC_RMAP_BENCH") != "1" else 0
var _bench_acc := [0.0, 0.0, 0.0, 0.0]   ## idle dt, idle gpu, busy dt, busy gpu

func _bench_step(dt: float) -> void:
	var root := get_tree().root.get_viewport_rid()
	if _bench == 0:
		RenderingServer.viewport_set_measure_render_time(root, true)
	_bench += 1
	if _bench < 30:
		return   # settle
	var gpu := RenderingServer.viewport_get_measured_render_time_gpu(root)
	var busy := _bench >= 30 + BENCH_N
	_bench_acc[2 if busy else 0] += dt
	_bench_acc[3 if busy else 1] += gpu
	if busy:
		var f := (_bench - 30 - BENCH_N) % 6
		for i in 6:
			_vps[i].render_target_update_mode = SubViewport.UPDATE_ONCE if i == f else SubViewport.UPDATE_DISABLED
	if _bench == 30 + 2 * BENCH_N:
		print("[rmap] bench idle: frame %.3f ms, root gpu %.3f ms | one face per frame: frame %.3f ms, root gpu %.3f ms (scenery %d)" % [
			_bench_acc[0] * 1000.0 / BENCH_N, _bench_acc[1] / BENCH_N, _bench_acc[2] * 1000.0 / BENCH_N, _bench_acc[3] / BENCH_N, _scenery.size()])
		_bench = -1

## a refresh is under way or waits for the near LOD meshes (captures wait for it)
static func busy() -> bool:
	return _instance != null and is_instance_valid(_instance) and (_instance._next_face >= 0 or _instance._pending > 0.0)

func _process(dt: float) -> void:
	_since += dt
	if _pending > 0.0 and _next_face < 0:
		var sm: Node = get_tree().root.find_child("QuestWorld", true, false).get("streamer")
		var waiting := false
		if sm != null:
			var st: Dictionary = sm.get("_st")
			for u in _near_units:
				var e = st.get(u)
				if e != null and int(e["state"]) < 2:   # LOADING (streamer READY 2, FAILED 3)
					waiting = true
					break
		_pending -= dt
		if not waiting or _pending <= 0.0:
			_pending = 0.0
			_start()
			_pending = 0.0   # (one round of requests per refresh)
	if _bench >= 0 and _next_face < 0:
		_bench_step(dt)
		return
	if _stats_face >= 0:
		# the GPU timings arrive a few frames late: all six faces, 6 frames after a refresh
		_stats_face += 1
		if _stats_face >= 12:
			_stats_face = -1
			for i in 6:
				_print_stats(i)
			_dump_faces()
	if _next_face >= 0:
		if _next_face == 0 and OS.get_environment("QC_RMAP_STATS") == "1":
			_stats_face = 0
		# one face per frame (the previous one has rendered by now)
		for i in 6:
			_vps[i].render_target_update_mode = SubViewport.UPDATE_ONCE if i == _next_face else SubViewport.UPDATE_DISABLED
		faces_rendered += 1
		_next_face += 1
		if _next_face >= 6:
			_next_face = -1
		return
	# perf round 8: as the probe (VehicleReflections), no refresh while no vehicle is near the map's centre
	if _since >= MIN_INTERVAL and _centre().distance_to(_at) > MOVE_M:
		if _vehicle_near():
			_start()
		else:
			_since = 0.0

func _vehicle_near() -> bool:
	var c := _centre()
	for v in get_tree().get_nodes_in_group(GtaVehicle.GROUP):
		var n := v as Node3D
		if n != null and n.is_visible_in_tree() and n.global_position.distance_squared_to(c) < VehicleReflections.NEAR_VEH * VehicleReflections.NEAR_VEH:
			return true
	return false
