extends Node
## Boats round 2 (11-05, the user's 11-04 video at 0:51: spray but no foam trail on the water): the white wake a
## moving boat leaves on the water surface, as GTA V draws one behind its boats.
##
## There is no public source for how the game draws it (a foam map / render target in its water code). Built from
## observation (INFERRED, to be checked against real-game captures of a boat under way): a ribbon on the surface
## laid along the stern's track, as wide as the hull at the stern and spreading as it ages, fading out over LIFE_S, its
## strength from the boat's speed; the foam itself is the game's water foam map (graphics.ytd waterfoam, exported by
## converter environment.py's textures stage to gamedata/env/tex/waterfoam.png). Without that texture: no wake.
## Budget: one ribbon (one draw call, at most 2 x MAX_SAMPLES + 2 vertices) per boat moving within RANGE of the camera;
## its mesh (an ImmediateMesh strip) rebuilt each frame, the head on the stern. QC_BOAT_WAKE=0: off.

const SAMPLE_S := 0.2       ## s between samples (INFERRED)
const LIFE_S := 6.0         ## s a sample lasts (INFERRED)
const MAX_SAMPLES := 31     ## LIFE_S / SAMPLE_S + 1
const SPREAD := 0.3         ## m/s each side the trail widens (INFERRED)
const START_SPEED := 1.5    ## m/s: slower, no new foam (INFERRED)
const FULL_SPEED := 12.0    ## m/s: full strength (INFERRED)
const RANGE := 180.0        ## m from the camera (the low-LOD wake effect, water_boat_lod, starts at 200 m)
const LIFT := 0.035         ## m over the water quad (no fight with the water's own surface)
const TEX := "res://gamedata/env/tex/waterfoam.png"
const WET_MARGIN := 0.4     ## m: the stern's bottom counts as in the water this far over it (planing)

static var _tex: Texture2D = null
static var _tex_task := -1
static var _tex_img: Image = null
static var _mat: ShaderMaterial = null

var vehicle: GtaVehicle
var _mesh: ImmediateMesh
var _mi: MeshInstance3D
var _samples: Array = []    ## [pos (world, on the water), right (unit), half width, strength, time]
var _t := 0.0
var _since := 0.0
var _prev := Vector3(NAN, NAN, NAN)
var _speed := 0.0
var _visible := false
var last_samples := 0       ## (tests)

static func enabled() -> bool:
	return OS.get_environment("QC_BOAT_WAKE") != "0"

static func attach(v: GtaVehicle) -> Node:
	if v == null or v.model == null or v.kind != "boat" or not enabled() or not FileAccess.file_exists(TEX):
		return null
	if v.get_node_or_null("BoatWake") != null:
		return v.get_node("BoatWake")
	var n: Node = load("res://scripts/vehicles/boat_wake.gd").new()
	n.name = "BoatWake"
	n.set("vehicle", v)
	v.add_child(n)
	return n

## Stall frames (11-11): the wake's material (its shader's load) and the foam map's decode were started by the first
## boat's attach, in play: `veh.fx_attach.boat_wake` 55 ms of a 77 ms frame on the desktop's jet leg, 28-32 ms of the
## headset's 95-112 ms `veh.fx_attach` frames. warm() makes them when an area's traffic is set up
## (TrafficPopulation.preload_pool: the first time behind the loading screen); the first boat then finds them made.
## QC_OLD_WAKE_WARM=1: made at the first boat, as before.
static var OLD_WAKE_WARM := OS.get_environment("QC_OLD_WAKE_WARM") == "1"
static var warmed := false

static func warm() -> bool:
	if warmed or OLD_WAKE_WARM or not enabled() or not FileAccess.file_exists(TEX):
		return false
	warmed = true
	material()
	texture()   # (starts the decode on a worker; taken by the first wake that draws)
	return true

## The foam map, decoded on a worker the first time a wake needs it (its single channel as L8, mipmapped).
static func texture() -> Texture2D:
	if _tex != null:
		return _tex
	if _tex_task < 0:
		_tex_task = WorkerThreadPool.add_task(func():
			var img := Image.new()
			if img.load_png_from_buffer(FileAccess.get_file_as_bytes(TEX)) == OK:
				# (green holds the foam; the others are empty: one channel, 512 x 512 on the headset's budget)
				img.convert(Image.FORMAT_RGBA8)
				if img.get_width() > 512:
					img.resize(512, 512, Image.INTERPOLATE_BILINEAR)
				var data := img.get_data()
				var out := PackedByteArray()
				out.resize(img.get_width() * img.get_height())
				for i in out.size():
					out[i] = data[i * 4 + 1]
				var g := Image.create_from_data(img.get_width(), img.get_height(), false, Image.FORMAT_L8, out)
				g.generate_mipmaps()
				_tex_img = g, false, "boat wake foam")
		return null
	if not WorkerThreadPool.is_task_completed(_tex_task):
		return null
	WorkerThreadPool.wait_for_task_completion(_tex_task)
	if _tex_img != null:
		_tex = ImageTexture.create_from_image(_tex_img)
		_tex_img = null
	return _tex

static func material() -> ShaderMaterial:
	if _mat == null:
		_ensure_globals()
		_mat = ShaderMaterial.new()
		_mat.shader = load("res://scripts/vehicles/shaders/boat_wake.gdshader")
		_mat.render_priority = 1   # (after the water's surface)
	return _mat

## The lighting globals the shader reads, when no environment has declared them (tests, a bare scene).
static func _ensure_globals() -> void:
	var have := {}
	for x in RenderingServer.global_shader_parameter_get_list():
		have[str(x)] = true
	for n in [["gta_light_dir", Vector3(0, 1, 0)], ["gta_light_col", Vector3(0.6, 0.6, 0.6)], ["gta_amb_down", Vector3(0.4, 0.4, 0.4)]]:
		if not have.has(str(n[0])):
			RenderingServer.global_shader_parameter_add(n[0], RenderingServer.GLOBAL_VAR_TYPE_VEC3, n[1])

func _ready() -> void:
	_mesh = ImmediateMesh.new()
	_mi = MeshInstance3D.new()
	_mi.name = "WakeRibbon"
	_mi.mesh = _mesh
	_mi.top_level = true
	_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_mi.material_override = material()
	_mi.visible = false
	add_child(_mi)
	_mi.global_transform = Transform3D.IDENTITY

func _exit_tree() -> void:
	_samples.clear()

## The stern's centre on the water (world) and its right vector, the hull's half width there.
func _stern() -> Array:
	var b := vehicle.global_transform
	var p := b * Vector3(0.0, vehicle.hull_min.y, vehicle.hull_max.z * 0.92)
	var r := b.basis.x
	r.y = 0.0
	r = r.normalized() if r.length_squared() > 1e-6 else Vector3.RIGHT
	return [p, r, maxf((vehicle.hull_max.x - vehicle.hull_min.x) * 0.5 * 0.8, 0.3)]

func _process(dt: float) -> void:
	if vehicle == null or not is_instance_valid(vehicle) or not vehicle.is_visible_in_tree():
		_hide()
		return
	_t += dt
	_since += dt
	# speed from the motion (the ambient boats move on rails: their velocity is not the body's)
	var gp := vehicle.global_position
	if not is_nan(_prev.x) and dt > 0.0:
		var v := Vector2(gp.x - _prev.x, gp.z - _prev.z).length() / dt
		_speed = lerpf(_speed, v, clampf(dt * 6.0, 0.0, 1.0))
	_prev = gp
	var cam := get_viewport().get_camera_3d()
	var near := cam != null and cam.global_position.distance_to(gp) < RANGE
	while not _samples.is_empty() and _t - float(_samples[0][4]) > LIFE_S:
		_samples.pop_front()
	if not near and _samples.is_empty():
		_hide()
		return
	var st := _stern()
	var sp: Vector3 = st[0]
	var wh := VehicleDynamics.water_quad_height(vehicle, sp)
	var wet := not is_nan(wh) and sp.y < wh + WET_MARGIN
	var strength := clampf((_speed - START_SPEED) / (FULL_SPEED - START_SPEED), 0.0, 1.0) if wet else 0.0
	if _since >= SAMPLE_S and near:
		_since = 0.0
		if strength > 0.02 or (not _samples.is_empty() and float(_samples[_samples.size() - 1][3]) > 0.02):
			_samples.append([Vector3(sp.x, wh + LIFT if not is_nan(wh) else sp.y, sp.z), st[1], float(st[2]), strength, _t])
			while _samples.size() > MAX_SAMPLES:
				_samples.pop_front()
	last_samples = _samples.size()
	if _samples.size() < 2 or texture() == null:
		_hide()
		return
	if _mat.get_shader_parameter("foam_tex") != _tex:
		_mat.set_shader_parameter("foam_tex", _tex)
	_build(Vector3(sp.x, (wh if not is_nan(wh) else sp.y) + LIFT, sp.z), st[1], float(st[2]), strength)

func _hide() -> void:
	if _mi != null and _mi.visible:
		_mi.visible = false
		_mesh.clear_surfaces()

## The ribbon: the stern now, then the samples newest to oldest; each a pair across its (spreading) width, the
## strength fading with age (COLOR.a), UV.x -1 / 1 across.
func _build(head: Vector3, head_r: Vector3, head_w: float, head_s: float) -> void:
	_mesh.clear_surfaces()
	_mesh.surface_begin(Mesh.PRIMITIVE_TRIANGLE_STRIP)
	_pair(head, head_r, head_w, head_s)
	for i in range(_samples.size() - 1, -1, -1):
		var s: Array = _samples[i]
		var age := _t - float(s[4])
		var k := clampf(1.0 - age / LIFE_S, 0.0, 1.0)
		_pair(s[0], s[1], float(s[2]) + SPREAD * age, float(s[3]) * k * k)
	_mesh.surface_end()
	_mi.visible = true

func _pair(p: Vector3, r: Vector3, w: float, a: float) -> void:
	_mesh.surface_set_color(Color(1, 1, 1, a))
	_mesh.surface_set_uv(Vector2(-1.0, 0.0))
	_mesh.surface_add_vertex(p - r * w)
	_mesh.surface_set_color(Color(1, 1, 1, a))
	_mesh.surface_set_uv(Vector2(1.0, 0.0))
	_mesh.surface_add_vertex(p + r * w)
