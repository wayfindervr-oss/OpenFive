extends Node3D
## Rain and snow near the head (weather.xml WeatherGpuFx DROP systems).
## Each weather type names its drop system (DropSettingName: RAINSTORM_DROP,
## THUNDER_DROP, VFX_SNOW_LIGHT_DROP, VFX_SNOW_HEAVY_DROP, BLIZZARD_DROP);
## the system gives gravity, wind influence and its emitter / render settings
## files (box size, velocities, drop sizes, colour, near / far fade).
## Density = visualsettings rain.NumberParticles x the weather's Rain or Snow
## value, capped at MAX_QUADS for the Quest (one draw call per active system,
## two triangles per drop). During a weather transition the current and the
## next system are both drawn, weighted by the blend.
## Snow in a blizzard is driven sideways by the wind (weather.xml WindMin/Max x
## WIND_MAX_MS); its reduced visibility is the w_blizzard timecycle's fog.

const SHADER := preload("res://scripts/world/shaders/quest_precipitation.gdshader")
const MAX_QUADS := 8192
## step 2 round 16: the high (desktop) preset draws up to the data's full count (rain.NumberParticles 16384 x Rain: the
## critic env r17 saw sparse streaks where the game's rain is dense); the headset presets keep MAX_QUADS
const MAX_QUADS_HIGH := 16384
var max_quads := MAX_QUADS
## step 2 round 16: rain streaks' opacity x RAIN_ALPHA_K (the game's drops are mostly a refraction of the bright sky, read as
## light streaks over the dark walls; ours at the data's colour alpha 0.2 barely showed)
const RAIN_ALPHA_K := 1.6
## the game's maximum wind speed (m/s) for weather.xml Wind 1.0 (as build_scene.WIND_MAX_MS)
const WIND_MAX_MS := 12.0
## mean speed gained under gravity before a drop reaches eye level (s)
const FALL_TIME := 0.35
## snow flakes x this size (step 2 round 9: the critic r9 found ours oversized and sparse
## against the game's fine flakes; the Quest cap of MAX_QUADS keeps the count, so the
## flakes shrink instead; smaller quads also cost less fill)
## step 2 round 13: x1.0 (the data's size): the critic r14 saw tiny uniform dots where the game's flakes are larger,
## irregular and motion-smeared (the shader spreads each flake's size x0.6..1.6 and smears it along its fall)
const FLAKE_SIZE_K := 0.55   # step 2 round 14: 1.0 -> 0.55 (round 13 overshot: oversized star sprites, critic env r15)
## rain streaks x this width, and no streak nearer than RAIN_NEAR_FADE m (step 2 round 11: the critic
## r11 saw fat, sparse streaks where the game's are thin and dense. The game draws its drops mostly as
## a refraction of the background (rainstorm_render_drop particleColorPercentage 0.1,
## backgroundDistortionVisibilityPercentage 1), which the Quest budget leaves out; the fat streaks were
## the ones within a metre of the eye at the data's 1.5-3 cm width)
const RAIN_WIDTH_K := 0.5
const RAIN_NEAR_FADE := 1.5
## step 2 round 17: the snow systems' count x SNOW_COUNT_K (critic env r18: dense crisp flakes in
## the light snow where the game's are sparse: the snowlight reference shows ~5 flakes in a 700 x 300 px box, ours ~20). QC_TUNE key
var SNOW_COUNT_K := 0.4
## step 2 round 18: rain streaks' length x RAIN_LEN_K and the rain box x RAIN_BOX_K (the same drops in a smaller box: denser near
## the camera). Critic env r19 pair 15: sparse long streaks where the game's rain is many short ones (QC_TUNE keys)
var RAIN_LEN_K := 0.65   # step 2 round 22: 0.5 -> 0.65 with RAIN_BOX_K 0.7 -> 0.6 (critic env r21: sparse rain streaks; the reference's are long and faint)
var RAIN_BOX_K := 0.6

var weather: Node
var timecycle
var _mesh: ArrayMesh
var _layers: Array[MeshInstance3D] = []
var _mats: Array[ShaderMaterial] = []
var _systems := ["", ""]
var _t := 0.0
var wind_heading := 180.0   # compass heading the wind blows towards (runtime weather state)
var drops_drawn := 0
var _flake: Texture2D
## step 2 round 19: the weather particles' own textures (gamedata/env/tex: fxweather.ytd snow / rain), by gpufx diffuseName
var _drop_tex := {}
## the frame's alpha x this: snow (the atlas' flakes peak at 0.86 alpha), rain. QC_TUNE keys
var SNOW_TEX_K := 1.2
var RAIN_TEX_K := 1.0
## step 2 round 21: flakes near the lens (within SNOW_BOKEH_M m) grow up to 1 + SNOW_BOKEH_K times as soft discs at
## SNOW_BOKEH_ALPHA (critic env r20: small crisp dots where the game's snow rows show large blurred flakes near the camera;
## round 14 faded the near flakes out over 2.4 m instead). QC_TUNE keys
var SNOW_BOKEH_K := 0.0   # step 2 round 23: 3 -> 0 (critic env r22, rows 04 / 13 / 16: big soft round blobs near the camera where the game's near flakes are small dendrites)
var SNOW_BOKEH_M := 3.0
var SNOW_BOKEH_ALPHA := 0.5
## the Quest world (set by quest_world.gd): its interior index and environment
var world: Node
## 0..1: 0 while the camera is sheltered (inside an MLO of the interior index,
## or under a ceiling: see _sheltered), eased over SHELTER_FADE s
var shelter := 1.0
const SHELTER_FADE := 0.4
## ceiling test: rays straight up from the head and from four points
## SHELTER_SPREAD m around it; all of them hitting the collision within
## SHELTER_HEIGHT m means a roof overhead (an awning or a tree leaves some
## rays free, so rain still falls under them)
const SHELTER_HEIGHT := 40.0
const SHELTER_SPREAD := 3.0
var _shelter_t := 0.0
var _sheltered_now := false

func _load_flake() -> void:
	var path := "res://gamedata/env/tex/ptfx_snow_flake.png"
	if FileAccess.file_exists(path):
		var img := Image.new()
		if img.load_png_from_buffer(FileAccess.get_file_as_bytes(path)) == OK:
			img.generate_mipmaps()
			_flake = ImageTexture.create_from_image(img)

func _drop_texture(name: String) -> Texture2D:
	if name == "" or OS.get_environment("QC_DROP_TEX") == "0":
		return null
	if not _drop_tex.has(name):
		var t: Texture2D = null
		var path := "res://gamedata/env/tex/%s.png" % name
		if FileAccess.file_exists(path):
			var img := Image.new()
			if img.load_png_from_buffer(FileAccess.get_file_as_bytes(path)) == OK:
				img.generate_mipmaps()
				t = ImageTexture.create_from_image(img)
		_drop_tex[name] = t
	return _drop_tex[name]

func _ready() -> void:
	_load_flake()
	var tune = JSON.parse_string(OS.get_environment("QC_TUNE")) if not OS.get_environment("QC_TUNE").is_empty() else null
	if tune is Dictionary:
		for k in ["SNOW_COUNT_K", "RAIN_LEN_K", "RAIN_BOX_K", "SNOW_TEX_K", "RAIN_TEX_K", "SNOW_BOKEH_K", "SNOW_BOKEH_M", "SNOW_BOKEH_ALPHA"]:
			if tune.has(k):
				set(k, float(tune[k]))
	if str(Engine.get_meta("quality", "ultra")) == "ultra":
		max_quads = MAX_QUADS_HIGH
	_mesh = _build_mesh(max_quads)
	for i in 2:
		var m := ShaderMaterial.new()
		m.shader = SHADER
		var mi := MeshInstance3D.new()
		mi.mesh = _mesh
		mi.material_override = m
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		mi.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
		mi.extra_cull_margin = 16384.0
		mi.visible = false
		mi.name = "Drops%d" % i
		add_child(mi)
		_layers.append(mi)
		_mats.append(m)

static func _build_mesh(n: int) -> ArrayMesh:
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	var pos := PackedVector3Array()
	var uv := PackedVector2Array()
	var cust := PackedFloat32Array()
	var idx := PackedInt32Array()
	pos.resize(n * 4)
	uv.resize(n * 4)
	cust.resize(n * 16)
	idx.resize(n * 6)
	var corners := [Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1)]
	for q in n:
		var p := Vector3(rng.randf(), rng.randf(), rng.randf())
		var r := [rng.randf(), rng.randf(), rng.randf(), float(q) / float(n)]   # w: fill order for density
		for k in 4:
			pos[q * 4 + k] = p
			uv[q * 4 + k] = corners[k]
			for c in 4:
				cust[(q * 4 + k) * 4 + c] = r[c]
		var b := q * 4
		var o := q * 6
		idx[o] = b
		idx[o + 1] = b + 1
		idx[o + 2] = b + 2
		idx[o + 3] = b
		idx[o + 4] = b + 2
		idx[o + 5] = b + 3
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = pos
	arr[Mesh.ARRAY_TEX_UV] = uv
	arr[Mesh.ARRAY_CUSTOM0] = cust
	arr[Mesh.ARRAY_INDEX] = idx
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr, [], {}, Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT)
	m.custom_aabb = AABB(Vector3(-1e5, -1e4, -1e5), Vector3(2e5, 2e4, 2e5))
	return m

## Settings of a weather type's drop system (or {} when it has none / no amount).
func system_for(w: String) -> Dictionary:
	var t: Dictionary = timecycle.types.get(w, {})
	var drop: String = t.get("drop", "-")
	var amount := maxf(float(t.get("params", {}).get("Rain", 0.0)), float(t.get("params", {}).get("Snow", 0.0)))
	if drop == "-" or drop == "" or amount <= 0.0:
		return {}
	var fx: Dictionary = timecycle.doc.get("gpufx", {}).get(drop, {})
	var em_name := str(fx.get("emitterSettingsName", "")).get_file()
	var rd_name := str(fx.get("renderSettingsName", "")).get_file()
	var parts: Dictionary = timecycle.doc.get("particles", {})
	var em: Dictionary = parts.get(em_name, {})
	var rd: Dictionary = parts.get(rd_name, {})
	var snow := float(t.get("params", {}).get("Snow", 0.0)) > 0.0
	var vel_z := -float(em.get("velocityMin", [0, 0, -5])[2]) if em.has("velocityMin") else 5.0
	var g := absf(float(fx.get("gravity", -12.0)))
	var size: Array = rd.get("sizeMinMax", [0.015, 0.4, 0.03, 0.6])
	var box: Array = em.get("boxSize", [45.0, 35.0, 18.0])
	var wmin := float(t.get("params", {}).get("WindMin", 0.0))
	var wmax := float(t.get("params", {}).get("WindMax", 0.0))
	return {
		"name": drop, "snow": snow, "amount": amount,
		"count": timecycle.vs("rain.NumberParticles", 16384.0) * amount,
		"box": Vector3(float(box[0]), float(box[2]), float(box[1])) * (1.0 if snow else RAIN_BOX_K),
		"fall": (vel_z + g * FALL_TIME) if not snow else maxf(g * 1.2, 0.6),
		"wind": WIND_MAX_MS * (wmin + wmax) * 0.5 * float(fx.get("windInfluence", 0.5)),
		"width": Vector2(float(size[0]), float(size[2])) * (FLAKE_SIZE_K if snow else RAIN_WIDTH_K),
		"len": Vector2(float(size[1]), float(size[3])) * (1.0 if snow else RAIN_LEN_K),
		"colour": rd.get("colour", [0.4, 0.4, 0.4, 0.2]),
		"fade": rd.get("fadeNearFar", [0.1, 100.0]),
		"tex": str(fx.get("diffuseName", "")),
		"atlas": rd.get("textureRowsColsStartEnd", [1.0, 1.0, 0.0, 0.0]),
	}

func _apply(i: int, sys: Dictionary, weight: float) -> void:
	var mi := _layers[i]
	if sys.is_empty() or weight <= 0.001:
		mi.visible = false
		return
	var m := _mats[i]
	if _systems[i] != sys["name"]:
		_systems[i] = sys["name"]
		m.set_shader_parameter("box_size", sys["box"])
		m.set_shader_parameter("fall_speed", sys["fall"])
		m.set_shader_parameter("width", sys["width"])
		m.set_shader_parameter("streak_len", sys["len"])
		var c: Array = sys["colour"]
		m.set_shader_parameter("colour", Color(c[0], c[1], c[2], c[3] * (1.0 if sys["snow"] else RAIN_ALPHA_K)))
		m.set_shader_parameter("streak", not sys["snow"])
		# snow: the game's flake texture, stretched a little along the fall
		# (more for the faster, wind-driven systems)
		m.set_shader_parameter("flake_stretch", 1.6 + 1.0 * clampf(float(sys["wind"]) / 3.0, 0.0, 1.5) if sys["snow"] else 1.0)
		if sys["snow"] and _flake:
			m.set_shader_parameter("flake_tex", _flake)
			m.set_shader_parameter("has_flake", true)
		var dt := _drop_texture(str(sys.get("tex", "")))
		m.set_shader_parameter("has_drop_tex", dt != null)
		if dt:
			var at: Array = sys["atlas"]
			m.set_shader_parameter("drop_tex", dt)
			m.set_shader_parameter("atlas", Vector4(float(at[0]), float(at[1]), float(at[2]), float(at[3])))
			m.set_shader_parameter("drop_tex_k", SNOW_TEX_K if sys["snow"] else RAIN_TEX_K)
		m.set_shader_parameter("bokeh", Vector3(SNOW_BOKEH_K, SNOW_BOKEH_M, SNOW_BOKEH_ALPHA) if sys["snow"] else Vector3(0.0, 1.0, 1.0))
		var fd: Array = sys["fade"]
		m.set_shader_parameter("near_fade", maxf(float(fd[0]), 1.0 if sys["snow"] else RAIN_NEAR_FADE))
		m.set_shader_parameter("far_fade", minf(float(fd[1]), maxf(sys["box"].x, sys["box"].z) * 0.5))
	if weather and "wind_heading" in weather:
		wind_heading = float(weather.wind_heading)   # step 1 round 29: the weather's drifting heading
	var h := deg_to_rad(wind_heading)
	m.set_shader_parameter("wind", Vector3(sin(h), 0.0, -cos(h)) * float(sys["wind"]))
	var n := minf(float(sys["count"]) * (SNOW_COUNT_K if sys["snow"] else 1.0), float(max_quads)) * weight
	m.set_shader_parameter("density", n / float(max_quads))
	m.set_shader_parameter("sim_time", _t)
	mi.visible = true
	drops_drawn += int(n)

## Interior occlusion (round 6; the prologue cash-depot stills had snow
## falling indoors). The game draws no precipitation inside interior rooms
## and occludes it under cover; here: inside any MLO of the interior index
## (centre / rooms extent, as GET_INTERIOR_AT_COORDS) or with collision overhead
## in every direction tested.
func _sheltered(cam: Camera3D) -> bool:
	var env = world.get("env") if world else null
	if env and "inside" in env and env.inside:
		return true
	if _in_interior(cam.global_position):
		return true
	var space := get_world_3d().direct_space_state if is_inside_tree() else null
	if space == null:
		return false
	var p := cam.global_position
	for o in [Vector3.ZERO, Vector3(SHELTER_SPREAD, 0, 0), Vector3(-SHELTER_SPREAD, 0, 0), Vector3(0, 0, SHELTER_SPREAD), Vector3(0, 0, -SHELTER_SPREAD)]:
		var q := PhysicsRayQueryParameters3D.create(p + o + Vector3(0, 0.3, 0), p + o + Vector3(0, SHELTER_HEIGHT, 0))
		q.hit_back_faces = true
		if space.intersect_ray(q).is_empty():
			return false
	return true

## Inside an MLO of the world's interior index, the one GET_INTERIOR_AT_COORDS
## uses: the streamer's interior_entry_at(Godot position) for interiors built
## into the pack (a room box contains p), and the interiors node's entry_at for
## the glb interiors of gamedata/env/interiors.
func _in_interior(p: Vector3) -> bool:
	var st = world.get("streamer") if world else null
	if st and st.has_method("interior_entry_at") and not (st.interior_entry_at(p) as Dictionary).is_empty():
		return true
	var idx = world.get("interiors") if world else null
	if idx == null:
		return false
	if idx.has_method("entry_at"):
		return not (idx.entry_at(p) as Dictionary).is_empty()
	if "entries" in idx:
		for e in idx.entries:
			var c: Array = e.get("centre", [0, 0, 0])
			if p.distance_to(Vector3(c[0], c[1], c[2])) < float(e.get("radius", 60.0)) - 25.0:
				return true
	return false

func _process(delta: float) -> void:
	var t0 := Time.get_ticks_usec()
	_process_body(delta)
	FrameProbe.add("quest_precipitation", Time.get_ticks_usec() - t0)

func _process_body(delta: float) -> void:
	if weather == null or timecycle == null:
		return
	_t = fmod(_t + delta, 3600.0)
	_shelter_t += delta
	var cam := get_viewport().get_camera_3d()
	if cam and _shelter_t > 0.25:
		_shelter_t = 0.0
		_sheltered_now = _sheltered(cam)
	shelter = move_toward(shelter, 0.0 if _sheltered_now else 1.0, delta / SHELTER_FADE)
	drops_drawn = 0
	var a := system_for(weather.cur)
	var b := system_for(weather.nxt) if weather.nxt != weather.cur else {}
	_apply(0, a, (1.0 - weather.blend if not b.is_empty() or weather.nxt != weather.cur else 1.0) * shelter)
	_apply(1, b, weather.blend * shelter)
