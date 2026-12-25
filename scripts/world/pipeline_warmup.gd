extends Node3D
## Pipeline warm-up behind the first loading screen (perf round 2). Godot compiles a material's pipeline
## variants (its surface format, the pass, shadows, lights) the first time something draws with it: on the
## first freeway drive of a session ~200 were compiled on the desktop proxy (render frames of 45-60 ms there;
## on the headset, after each new APK, far longer). Before the world fades in, this draws, once each for
## SHOW_FRAMES frames, tiny copies of a sample of the pack's units (PER_KIND of every unit kind / shadow flag,
## spread over the island), and the population's pooled cars and peds (built hidden under the loading
## screen), in front of the camera: the loading screen's void hides them. Then everything goes back.
##
## QuestWorld calls done() each frame once the spawn is resident and fades in when it returns true (or after
## TIMEOUT_S). QC_WARMUP=0 turns it off.

const PER_KIND := 6
const SHOW_FRAMES := 4
const TIMEOUT_S := 20.0
const AHEAD := 9.0          ## m in front of the camera
const PROXY_SCALE := 0.00002## the copies' scale: under a pixel at AHEAD (any size draws the same pipelines). 0.01 showed as black specks in VR (10-22)

var streamer: Node
var population: Node
var enabled := OS.get_environment("QC_WARMUP") != "0"
var _state := 0
var _t0 := 0
var _paths: Array = []        ## [path, unit]
var _meshes: Array = []       ## [Mesh, unit]
var _proxies: Array = []
var _shown: Array = []        ## [node, old transform] (pooled cars / peds made visible)
var _frames := 0
var stats := {}
const SETTLE_FRAMES := 8
const SETTLE_S := 6.0
var _pipes_last := -1
var _quiet_frames := 0

func done() -> bool:
	if not enabled or streamer == null:
		return true
	match _state:
		0:
			_t0 = Time.get_ticks_msec()
			MemStats.milestone("warm-up wait")   # (memory round 7: the load's steps, `[mem] load` lines)
			if population == null:
				population = get_node_or_null("../../Population")
			# (lead 11-03: breadcrumbs for the stall watchdog, FrameProbe.start_watchdog: the headset froze here)
			FrameProbe.at("warmup.pick_units")
			_pick_units()
			FrameProbe.at("warmup.pick_listed")
			_pick_listed()
			FrameProbe.at("warmup.pick_weapons")
			_pick_weapons()
			FrameProbe.at("warmup.pick_shaders")
			_pick_shaders()
			# headlight slowdown (10-31): the vehicles' carcols light settings (gamedata/env/vehicle_lights.json, 650 KB)
			# parsed here, behind the loading screen. The first lit vehicle parsed it before (the 20:00 traffic, the
			# player's switch): 17-18 ms of one main-thread frame on the desktop, in the frame the lamps came on
			FrameProbe.at("warmup.head_light")
			VehicleHeadlightScript.head_light("")
			FrameProbe.at("warmup.state0 done")
			print("[warmup] wait: %d units, %d shaders, %d weapon models requested" % [_paths.size(), _shader_paths.size(), _weapon_rels.size()])
			_state = 1
		1:
			var waited := Time.get_ticks_msec() - _t0
			# (lead 11-03: the load-screen deadlock: which check the main thread is in)
			FrameProbe.at("warmup.wait checks")
			if _loads_in() and _shaders_in() and _population_built() and HeldWeapon.models_ready(_weapon_rels) \
					or waited > TIMEOUT_S * 1000.0 and (not _firsts_pending() or waited > POOL_TIMEOUT_S * 1000.0):
				MemStats.milestone("warm-up show")
				FrameProbe.at("warmup.show")
				_show()
				FrameProbe.at("warmup.begin_pass")
				_begin_pass()
				FrameProbe.at("warmup.shown")
				_state = 2
			FrameProbe.at("warmup.wait checked")
		2:
			_frames += 1
			FrameProbe.at("warmup.frame %d" % _frames)
			if _frames == PROBE_AT_FRAME:
				FrameProbe.at("warmup.render_probe")
				_render_probe()
			# stability round 12: shown until the pipeline compilations they started have stopped (SETTLE_FRAMES
			# frames without a new one, at most SETTLE_S): what is still compiling when the world fades in compiles
			# in play
			var pipes := FrameProbe._pipelines()
			if pipes != _pipes_last:
				_pipes_last = pipes
				_quiet_frames = 0
			else:
				_quiet_frames += 1
			# frontload round: a new install's one-time pass (WarmPass) runs while the sample is shown
			var pass_done: bool = _pass == null or bool(_pass.step())
			pass_done = _step_cut_peds() and pass_done
			if pass_done and _frames >= SHOW_FRAMES and (_quiet_frames >= SETTLE_FRAMES or _frames > SETTLE_S * 72.0 or _pass != null):
				_restore()
				if _pass != null:
					_pass.queue_free()
					_pass = null
				_state = 3
				MemStats.milestone("warm-up end")
				print("[warmup] cutscene ped surfaces drawn: %d" % int(stats.get("cut_peds", 0)))
				print("[warmup] drew %d units (%d from the warm list of %d), %d shaders, %d cars, %d peds, %d weapons, %d effects for %d frames in %d ms (%d pipeline compilations so far)" % [
					stats.get("units", 0), stats.get("listed", 0), WarmList.size(), stats.get("shaders", 0), stats.get("cars", 0), stats.get("peds", 0),
					stats.get("weapons", 0), stats.get("fx", 0), _frames, Time.get_ticks_msec() - _t0, _pipes_last])
		3:
			return true
	return false

## PER_KIND units of each kind (streamer._kind: cell selves by level, HD cores, HD deltas by variant, water)
## and shadow flag, evenly spaced through the pack's unit list (which runs across the island).
func _pick_units() -> void:
	var groups := {}
	var n: int = streamer.u_id.size()
	for u in n:
		var k := "%s|%d" % [streamer._kind(u), int(streamer.u_shadow[u])]
		if not groups.has(k):
			groups[k] = []
		(groups[k] as Array).append(u)
	for k in groups:
		var g: Array = groups[k]
		var step := maxf(float(g.size()) / PER_KIND, 1.0)
		for i in mini(PER_KIND, g.size()):
			var u: int = g[int(i * step)]
			var path: String = streamer._res(u)
			if LoaderWatch.request(path, "", false, ResourceLoader.CACHE_MODE_REUSE) == OK:
				_paths.append([path, u])
	stats["groups"] = groups.size()

const WarmList := preload("res://scripts/world/pipeline_warm_list.gd")
const VehicleHeadlightScript := preload("res://scripts/vehicles/vehicle_headlight.gd")
const Streamer := preload("res://scripts/world/streamer.gd")
const VehicleMerge := preload("res://scripts/vehicles/vehicle_merge.gd")

## Stability round 15: the units the last sessions' play found with surface signatures the sample missed
## (pipeline_warm_list.gd), as [path, -1, shadow, lod] entries.
func _pick_listed() -> void:
	var have := {}
	for p in _paths:
		have[p[0]] = true
	for e in WarmList.units():
		if have.has(e[0]):
			continue
		if LoaderWatch.request(e[0], "", false, ResourceLoader.CACHE_MODE_REUSE) == OK:
			_paths.append([e[0], -1, e[1], e[2]])
			have[e[0]] = true

## Stability round 15: every world shader compiled behind the loading screen. Godot compiles a shader's variants on
## the pool when its code is set; a first draw before that compile ends waits for it in the render step
## (scripts/tests/probe_shader_compile.gd, desktop: 130-270 ms a world shader drawn at once, 5 ms drawn 90 frames
## later; with the pool's high-priority threads busy, 360-610 ms). On a cold shader cache (a new APK) the desktop
## drive compiled 15 shaders after the fade-in. Each one is held here (the resource cache keeps the instance the
## pack's materials get) and drawn once on a tiny box with the units, so the render waits for it here.
const SHADER_DIRS := ["res://scripts/world/shaders"]
static var _held_shaders: Array = []
var _warm_shaders: Array[Shader] = []

func _pick_shaders() -> void:
	if OS.get_environment("QC_WARMUP_SHADERS") == "0":
		return
	for dir in SHADER_DIRS:
		for f in ResourceLoader.list_directory(dir):
			# quest_*: the Quest world's (gta_*: the desktop-only GTA world path). Threaded requests: a main-thread
			# load() of a shader a pack material's threaded load holds can wait on that load
			if f.begins_with("quest_") and f.ends_with(".gdshader"):
				var path: String = dir.path_join(f)
				if LoaderWatch.request(path, "", false, ResourceLoader.CACHE_MODE_REUSE) == OK:
					_shader_paths.append(path)

var _shader_paths: Array[String] = []

func _shaders_in() -> bool:
	for p in _shader_paths:
		if ResourceLoader.load_threaded_get_status(p) == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
			return false
	return true

func _collect_shaders() -> void:
	var list: Array[Shader] = []
	for p in _shader_paths:
		if ResourceLoader.load_threaded_get_status(p) != ResourceLoader.THREAD_LOAD_LOADED:
			continue
		var sh := ResourceLoader.load_threaded_get(p) as Shader
		if sh != null:
			list.append(sh)
	_shader_paths.clear()
	# made at run time by their users (each keeps one instance)
	for sh in list.duplicate():
		if sh.resource_path.ends_with("quest_water.gdshader") or sh.resource_path.ends_with("quest_water_fountain.gdshader"):
			var nd: Shader = Streamer._nodepth_shader(sh)
			if nd != null:
				list.append(nd)
	if not list.is_empty():
		for add in [true, false]:
			list.append(PtfxShader.shader(add))
	for sh in list:
		_held_shaders.append(sh)
		if sh.get_mode() == Shader.MODE_SPATIAL:
			_warm_shaders.append(sh)

func _show_shaders(origin: Vector3, basis: Basis) -> void:
	_collect_shaders()
	var box := BoxMesh.new()
	var i := 0
	for sh in _warm_shaders:
		var mat := ShaderMaterial.new()
		mat.shader = sh
		var mi := MeshInstance3D.new()
		mi.mesh = box
		mi.material_override = mat
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		mi.custom_aabb = AABB(Vector3(-1e4, -1e4, -1e4), Vector3(2e4, 2e4, 2e4))
		mi.layers = VehicleReflections.VEHICLE_LAYER   # (never in the reflection probe: see _render_probe)
		add_child(mi)
		mi.global_transform = Transform3D(basis.scaled(Vector3.ONE * PROXY_SCALE), origin + basis.x * (float(i % 8) - 3.5) * 0.4
			+ basis.y * 3.0)
		_proxies.append(mi)
		i += 1
	stats["shaders"] = i

## Stability round 15: the vehicles' reflection probe (VehicleReflections) renders the street into its own target
## (another framebuffer format: its own pipelines for every material it draws). It first rendered after the fade-in:
## desktop drive, every pipeline compiled after the fade-in by source: spawn 18 surface, the drive 104 specialisations
## with the probe, 0 / 56 with `--reflections=0`. Rendered here once over the shown copies and cars (the pooled cars
## by the camera are the vehicle it needs near), behind the loading screen. Not before PROBE_AT_FRAME: a probe pass
## that draws a shader whose compile is still running never finished (desktop, a cold shader cache: the warm-up's
## shader boxes in the probe hung the session; the main pass waits for the compile and goes on). The shader boxes
## are kept out of the probe as well (VEHICLE_LAYER, which its cull mask leaves out).
const PROBE_AT_FRAME := 3

func _render_probe() -> void:
	if VehicleReflections.level() <= 0 or OS.get_environment("QC_WARMUP_PROBE") == "0":
		return
	VehicleReflections.ensure(get_tree())
	# from here on the probe may render behind loading screens too (the world's shaders have been drawn in the main
	# view: compiled): the spawn area's own units go into it before the fade-in, as later fast travels' do
	VehicleReflections.warm_ok = true
	VehicleReflections.refresh.call_deferred()
	stats["probe"] = 1

## Stability round 14 (the 10-21 headset session: 2,003 and 2,251 ms render frames, "pipelines +14 / +10", the first
## time the player drew a weapon, weapons.setup.fx_warm / .model in the frame): the player's weapons (their models
## with the default components) and their muzzle effects drawn behind the loading screen too. Their models are
## parsed on HeldWeapon's worker meanwhile (preload_models).
var _weapon_rels: Array = []
var _weapon_fx: Array = []

func _pick_weapons() -> void:
	var pw: Node = get_tree().get_first_node_in_group("qc_player_weapons") if is_inside_tree() else null
	var ws: Variant = pw.get("weapons") if pw != null else null
	if not ws is Array:
		return
	for w in ws:
		if str(w) == WeaponData.UNARMED or not WeaponData.exists(str(w)):
			continue
		for r in HeldWeapon.models_of(str(w)):
			if not _weapon_rels.has(r):
				_weapon_rels.append(r)
		var fx: Dictionary = WeaponData.get_info(str(w)).get("fx", {})
		for k in ["FlashFx", "FlashFxFP", "MuzzleSmokeFx"]:
			var n := str(fx.get(k, ""))
			if n != "" and not _weapon_fx.has(n):
				_weapon_fx.append(n)
	HeldWeapon.preload_models(_weapon_rels)

func _show_weapons(origin: Vector3, basis: Basis) -> void:
	var i := 0
	for r in _weapon_rels:
		if not HeldWeapon.models_ready([r]):
			continue
		var m := HeldWeapon.load_glb(str(r))
		if m == null:
			continue
		add_child(m)
		m.set_meta("qc_warm_family", "weapon")   # (the warm pass draws the weapon codes on these formats)
		for mi in m.find_children("*", "GeometryInstance3D", true, false):
			(mi as GeometryInstance3D).custom_aabb = AABB(Vector3(-1e4, -1e4, -1e4), Vector3(2e4, 2e4, 2e4))
		m.global_transform = Transform3D(basis.scaled(Vector3.ONE * PROXY_SCALE), origin + basis.x * (float(i % 8) - 3.5) * 0.4
			- basis.y * 2.6)
		_proxies.append(m)
		i += 1
	stats["weapons"] = i
	if PtfxLibrary.exists() and OS.get_environment("QC_WARMUP_FX") != "0":
		var mgr := PtfxManager.of(self)
		for n in _weapon_fx:
			var h := mgr.start("core", str(n), Transform3D(Basis(), origin - basis.z * 5.0 - basis.y * 1.5), 1.0)
			if h != 0:
				_fx.append(h)
	stats["fx"] = _fx.size()

func _loads_in() -> bool:
	for p in _paths:
		if ResourceLoader.load_threaded_get_status(p[0]) == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
			return false
	return true

## perf round 6: past TIMEOUT_S the loading screen still waits (up to POOL_TIMEOUT_S) for every traffic model's first
## car: on the headset a model's first car cost 35-350 ms of main thread, and the 21:28 / 21:39 sessions built them
## in play after the 20 s timeout (population.physics rows of 299 / 350 ms while the traffic filled up)
const POOL_TIMEOUT_S := 60.0

func _firsts_pending() -> bool:
	var tr: Node = population.get("traffic") if population != null else null
	return tr != null and tr.has_method("firsts_pending") and bool(tr.firsts_pending())

func _population_built() -> bool:
	if population == null:
		return true
	var tr: Node = population.get("traffic")
	if tr != null and not (tr.get("_pool_queue") as Array).is_empty():
		return false
	return true

func _show() -> void:
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return
	var basis := cam.global_basis
	var origin := cam.global_position - basis.z * AHEAD
	var i := 0
	for p in _paths:
		if ResourceLoader.load_threaded_get_status(p[0]) != ResourceLoader.THREAD_LOAD_LOADED:
			continue
		var mesh := ResourceLoader.load_threaded_get(p[0]) as Mesh
		if mesh == null:
			continue
		var u: int = p[1]
		var shadow := false
		var lod := false
		if u < 0:
			shadow = bool(p[2])   # (a warm-list unit: its flags from the list)
			lod = bool(p[3])
			stats["listed"] = int(stats.get("listed", 0)) + 1
		elif u >= streamer.u_shadow.size() or u >= streamer.u_id.size():
			continue  # picked in the region the streamer has left since (a script's fast travel to North Yankton)
		else:
			shadow = streamer.u_shadow[u] != 0
			lod = str(streamer.u_id[u]).begins_with("c")
		WarmList.covered(mesh, shadow)
		var mi := MeshInstance3D.new()
		mi.mesh = mesh
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if shadow else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		mi.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
		if lod:
			mi.set_instance_shader_parameter("gta_lod_unit", 1.0)
		# a box that is always in view: the tiny copy is never culled
		mi.custom_aabb = AABB(Vector3(-1e4, -1e4, -1e4), Vector3(2e4, 2e4, 2e4))
		# frame-rate round 2: a unit's pieces (UnitPieces) drawn with it
		if mesh.has_meta(&"qc_pieces"):
			for piece in mesh.get_meta(&"qc_pieces"):
				var pmi := MeshInstance3D.new()
				pmi.mesh = piece
				pmi.cast_shadow = mi.cast_shadow
				pmi.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
				if lod:
					pmi.set_instance_shader_parameter("gta_lod_unit", 1.0)
				pmi.custom_aabb = mi.custom_aabb
				mi.add_child(pmi)
		add_child(mi)
		mi.global_transform = Transform3D(basis.scaled(Vector3.ONE * PROXY_SCALE), origin + basis.x * (float(i % 8) - 3.5) * 0.4
			+ basis.y * (float(i / 8 % 6) - 2.5) * 0.4)
		_proxies.append(mi)
		i += 1
	stats["units"] = _proxies.size()
	# stability round 12: a car explosion's particles (the additive fireball, the blended smoke and debris: the
	# particle draw and process pipelines a crash or a fight first needs) drawn behind the loading screen as well
	if PtfxLibrary.exists() and OS.get_environment("QC_WARMUP_FX") != "0":
		var mgr := PtfxManager.of(self)
		var vfx: Dictionary = WeaponData.explosion("EXP_TAG_CAR").get("vfx", {})
		for n in (vfx.get("fx", []) as Array).slice(0, 4):
			var h := mgr.start("core", str(n), Transform3D(Basis(), origin - basis.z * 6.0), 1.0)
			if h != 0:
				_fx.append(h)
		# (vehicle effects round 11-05) the road's tyre smoke and burnout (TARMAC's car-set effects), friction 1: their
		# first start cost a 10-35 ms frame mid-drive
		var wfx: GDScript = load("res://scripts/vehicles/vehicle_wheel_fx.gd")
		if not wfx.old_smoke:
			var r: Dictionary = ((wfx.data().get("tables", {}) as Dictionary).get("dry", {}) as Dictionary).get("TARMAC", {})
			for k in ["fric_fx", "burnout_fx"]:
				var a: Array = r.get(k, [])
				if a.is_empty() or str(a[0]) == "":
					continue
				var h := mgr.start("", str(a[0]), Transform3D(Basis(), origin - basis.z * 6.0 + basis.x * 1.5), 1.0)
				if h != 0:
					mgr.set_evolution(h, "friction", 1.0)
					_fx.append(h)
		stats["fx"] = _fx.size()
	FrameProbe.at("warmup.show_weapons")
	_show_weapons(origin, basis)
	FrameProbe.at("warmup.show_shaders")
	# behind the head (10-24): screen-sized shaders (the light sprites since the night-lights round) ignore PROXY_SCALE and
	# showed as black dots in one eye; behind the camera the draw is still submitted (pipelines compile) but clipped
	_show_shaders(cam.global_position + basis.z * AHEAD, basis)
	# the pooled cars and peds (hidden since they were built): drawn where the camera looks
	FrameProbe.at("warmup.show_pool")
	var k := 0
	if population != null:
		for mgr_name in ["traffic", "peds"]:
			var mgr: Node = population.get(mgr_name)
			if mgr == null:
				continue
			for c in mgr.get_children():
				if not (c is Node3D) or (c as Node3D).visible or not (c is GtaVehicle or c is AmbientPed):
					continue
				var n3 := c as Node3D
				_shown.append([n3, n3.global_transform])
				n3.global_position = origin + basis.x * (float(k % 6) - 2.5) * 3.0 - basis.z * 4.0 + basis.y * (float(k / 6 % 4) - 1.5) * 2.0
				n3.visible = true
				k += 1
				stats["cars" if c is GtaVehicle else "peds"] = int(stats.get("cars" if c is GtaVehicle else "peds", 0)) + 1

## 12-24: the cutscenes' ped surfaces (PedMaterials.CUT_SURFACES: their shader variant with the GTA ambient, their vertex
## formats, skinned) drawn here as one-triangle proxies, one more each frame, then under one and two spot lights (what
## 99.9 % of the cutscenes' lights are). The first cutscene compiled them in play: a 4.4 s frame. The meshes have no
## textures; kept out of the reflection probe as the shader boxes are (VEHICLE_LAYER), and high above the other copies:
## the lights reach only these.
const CUT_LIGHT_FRAMES := 3
var _cut_i := 0
var _cut_root: Skeleton3D = null

## One frame of it; true when all have been drawn.
func _step_cut_peds() -> bool:
	var n := PedMaterials.CUT_SURFACES.size()
	if _cut_i >= n + 3 * CUT_LIGHT_FRAMES:
		return true
	if _cut_root == null:
		var cam := get_viewport().get_camera_3d()
		if cam == null or not PedMaterials.cut_warm():
			_cut_i = n + 3 * CUT_LIGHT_FRAMES
			return true
		PedMaterials.prepare_globals()
		_cut_root = Skeleton3D.new()
		_cut_root.add_bone("b")
		add_child(_cut_root)
		var b := cam.global_basis
		_cut_root.global_transform = Transform3D(b, cam.global_position - b.z * AHEAD + b.y * 2.6)
		_proxies.append(_cut_root)
	if _cut_i < n:
		var s: Array = PedMaterials.CUT_SURFACES[_cut_i]
		var m := ShaderMaterial.new()
		m.shader = PedMaterials.shader_for(s[0], s[1], s[2], false, true)
		var mi := MeshInstance3D.new()
		mi.mesh = cut_mesh(s[3], s[4])
		mi.skin = Skin.new()
		mi.skin.add_bind(0, Transform3D())
		mi.set_surface_override_material(0, m)
		mi.layers = VehicleReflections.VEHICLE_LAYER | PedLight.PED_LAYER
		mi.custom_aabb = AABB(Vector3(-1e4, -1e4, -1e4), Vector3(2e4, 2e4, 2e4))
		mi.scale = Vector3.ONE * PROXY_SCALE
		mi.position.x = (_cut_i - (n - 1) * 0.5) * 0.1
		_cut_root.add_child(mi)
		mi.skeleton = mi.get_path_to(_cut_root)
		stats["cut_peds"] = _cut_i + 1
	elif _cut_i == n + CUT_LIGHT_FRAMES or _cut_i == n + 2 * CUT_LIGHT_FRAMES:
		var l := SpotLight3D.new()   # (as CutsceneRuntime._light_on: no shadow)
		l.shadow_enabled = false
		l.spot_range = 0.8
		l.spot_angle = 60.0
		l.light_energy = 0.001
		l.light_cull_mask = PedLight.PED_LAYER
		_cut_root.add_child(l)
		l.transform = Transform3D(Basis(Vector3.RIGHT, -PI / 2.0), Vector3(0.0, 0.4, 0.0))   # (looking down on them)
	_cut_i += 1
	return false

## One skinned triangle in the vertex format GLTFDocument gives a ped part.
static func cut_mesh(tangents: bool, uv2: bool) -> ArrayMesh:
	var a := []
	a.resize(Mesh.ARRAY_MAX)
	a[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3.ZERO, Vector3.RIGHT, Vector3.UP])
	a[Mesh.ARRAY_NORMAL] = PackedVector3Array([Vector3.BACK, Vector3.BACK, Vector3.BACK])
	if tangents:
		a[Mesh.ARRAY_TANGENT] = PackedFloat32Array([1, 0, 0, 1, 1, 0, 0, 1, 1, 0, 0, 1])
	a[Mesh.ARRAY_COLOR] = PackedColorArray([Color.WHITE, Color.WHITE, Color.WHITE])
	a[Mesh.ARRAY_TEX_UV] = PackedVector2Array([Vector2.ZERO, Vector2.RIGHT, Vector2.DOWN])
	if uv2:
		a[Mesh.ARRAY_TEX_UV2] = a[Mesh.ARRAY_TEX_UV]
	a[Mesh.ARRAY_BONES] = PackedInt32Array([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
	a[Mesh.ARRAY_WEIGHTS] = PackedFloat32Array([1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0])
	a[Mesh.ARRAY_INDEX] = PackedInt32Array([0, 1, 2])
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, a)
	return m

var _fx: Array = []   ## warm-up effect handles

## Frontload round: the one-time pass (scripts/world/warm_pass.gd) when the install's key changed.
const WarmPass := preload("res://scripts/world/warm_pass.gd")
var _pass: Node3D = null

func _begin_pass() -> void:
	if not WarmPass.due():
		if OS.get_environment("QC_WARM_PASS") != "0" and WarmPass.bake_scene() != "":
			print("[warm_pass] skipped: key unchanged (%s)" % WarmPass.saved_key().substr(0, 8))
		return
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return
	_pass = WarmPass.new()
	_pass.name = "WarmPass"
	add_child(_pass)
	var samples: Array = []
	for s in _shown:
		samples.append(s[0])
	for p in _proxies:
		samples.append(p)
	var basis := cam.global_basis
	_pass.begin(samples, cam.global_position - basis.z * AHEAD, basis)

func _restore() -> void:
	if not _fx.is_empty():
		var mgr := PtfxManager.of(self)
		for h in _fx:
			mgr.remove(int(h))
		_fx.clear()
	for p in _proxies:
		(p as Node).queue_free()
	_proxies.clear()
	for s in _shown:
		if is_instance_valid(s[0]):
			var n3 := s[0] as Node3D
			n3.visible = false
			n3.global_transform = s[1]
	_shown.clear()
	_paths.clear()

## Stability round 15: the warm list saved every SAVE_S in play, and one log line when it grew
const SAVE_S := 15.0
var _save_t := 0.0
var _logged_new := 0

func _process(delta: float) -> void:
	if _state != 3:
		return
	if _counts0.is_empty():
		_counts0 = _runtime_shader_counts()
	_save_t += delta
	if _save_t < SAVE_S:
		return
	_save_t = 0.0
	WarmList.save()
	if WarmList.new_this_session != _logged_new:
		_logged_new = WarmList.new_this_session
		print("[warm_list] %d new surface signatures in play this session; %d units listed for the next warm-up" % [
			_logged_new, WarmList.size()])
	# the characters', vehicles' and weapons' shaders are made per material variant when first needed (a new code:
	# compiled then, on a cold shader cache); the ones made after the fade-in
	var counts := _runtime_shader_counts()
	if _counts0.is_empty():
		_counts0 = counts
	elif counts != _counts_logged:
		_counts_logged = counts
		var parts: Array = []
		for k in counts:
			parts.append("%s +%d" % [k, int(counts[k]) - int(_counts0.get(k, 0))])
		print("[warmup] shader variants made since the fade-in: %s" % ", ".join(parts))

var _counts0 := {}
var _counts_logged := {}

static func _runtime_shader_counts() -> Dictionary:
	return {"peds": PedMaterials._shaders.size(), "vehicles": VehicleMaterials._shaders.size(),
		"vehicle_merge": VehicleMerge._shaders.size(), "weapons": WeaponMaterials._shaders.size()}
