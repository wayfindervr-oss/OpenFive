class_name PtfxWeather
extends Node3D
## The weather's GPU ground systems (weather.xml WeatherGpuFx SYSTEM_TYPE_GROUND, one per weather type:
## RAINSTORM_GROUND / THUNDER_GROUND rain splashes, VFX_SNOW_HEAVY_GROUND / BLIZZARD_GROUND blowing
## snow): their emitter settings (box around the camera, offset ahead of it; life; velocity; clamp to
## the ground) and render settings (texture sheet frames, size, colour, fade in / out over the life,
## near / far fade) from gamedata/ptfx/weather_ground.json (converter gta5/ptfx_world.py), the texture
## from fxweather.ytd (rain_anim: 5 x 5 splash frames; mist).
##
## Placement: the particles stand on the first surface a vertical ray from the sky meets (a height grid
## of GRID x GRID cells of CELL m around the camera, re-cast as the camera moves, RAYS_PER_FRAME rays a
## frame), so splashes land on roofs and awnings and never under them. Inside an interior (env.inside)
## nothing is drawn. Density: the weather's Rain (or Snow) value, cur / nxt by the blend, x MAX_QUADS
## (Quest budget: the game's own particle count is not in the data; FORMATS.md).
## One draw call per active system (cur, nxt); two triangles a particle.
##
## Wiring (proposals/weather_ground.patch): quest_world creates it next to quest_precipitation and sets
## `weather`, `timecycle` and `world` the same way.

const SHADER := preload("res://scripts/fx/ptfx_weather.gdshader")
const MAX_QUADS := 2048
const GRID := 32
const CELL := 2.0
const RAYS_PER_FRAME := 96
const SKY := 60.0                   ## rays start this far above the camera
const NO_GROUND := -1.0e4

var weather: Node
var timecycle
var world: Node
var drawn := 0

var _settings: Dictionary = {}
var _mesh: ArrayMesh
var _layers: Array[MeshInstance3D] = []
var _mats: Array[ShaderMaterial] = []
var _sys := ["", ""]
var _tex := {}
var _t := 0.0
var _img: Image
var _htex: ImageTexture
var _cells := PackedInt64Array()    ## per texel: the world cell it holds (packed), -1 = none
var _dirty := false

func _ready() -> void:
	var p := "res://gamedata/ptfx/weather_ground.json"
	if FileAccess.file_exists(p):
		var d = JSON.parse_string(FileAccess.get_file_as_string(p))
		if d is Dictionary:
			_settings = d
	_mesh = _build_mesh(MAX_QUADS)
	_img = Image.create_empty(GRID, GRID, false, Image.FORMAT_RF)
	_img.fill(Color(NO_GROUND, 0, 0))
	_htex = ImageTexture.create_from_image(_img)
	_cells.resize(GRID * GRID)
	_cells.fill(-1)
	for i in 2:
		var m := ShaderMaterial.new()
		m.shader = SHADER
		m.set_shader_parameter("heights", _htex)
		m.set_shader_parameter("grid", float(GRID))
		m.set_shader_parameter("cell", CELL)
		var mi := MeshInstance3D.new()
		mi.mesh = _mesh
		mi.material_override = m
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		mi.extra_cull_margin = 16384.0
		mi.visible = false
		mi.name = "Ground%d" % i
		add_child(mi)
		_layers.append(mi)
		_mats.append(m)

static func _build_mesh(n: int) -> ArrayMesh:
	var rng := RandomNumberGenerator.new()
	rng.seed = 11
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
		var r := [rng.randf(), rng.randf(), rng.randf(), float(q) / float(n)]  # w: fill order (density)
		for k in 4:
			pos[q * 4 + k] = Vector3.ZERO
			uv[q * 4 + k] = corners[k]
			for c in 4:
				cust[(q * 4 + k) * 4 + c] = r[c]
		idx[q * 6] = q * 4
		idx[q * 6 + 1] = q * 4 + 1
		idx[q * 6 + 2] = q * 4 + 2
		idx[q * 6 + 3] = q * 4
		idx[q * 6 + 4] = q * 4 + 2
		idx[q * 6 + 5] = q * 4 + 3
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

## A weather type's ground system: {name, amount, em, rd, tex, gravity, wind} or {}.
func system_for(w: String) -> Dictionary:
	if timecycle == null:
		return {}
	var t: Dictionary = timecycle.types.get(w, {})
	var g: String = t.get("ground", "-")
	var prm: Dictionary = t.get("params", {})
	var amount := maxf(float(prm.get("Rain", 0.0)), float(prm.get("Snow", 0.0)))
	if g == "-" or g == "" or amount <= 0.0:
		return {}
	var fx: Dictionary = timecycle.doc.get("gpufx", {}).get(g, {})
	var em: Dictionary = _settings.get(str(fx.get("emitterSettingsName", "")).get_file(), {})
	var rd: Dictionary = _settings.get(str(fx.get("renderSettingsName", "")).get_file(), {})
	if em.is_empty() or rd.is_empty():
		return {}
	return {"name": g, "amount": amount, "em": em, "rd": rd, "tex": str(fx.get("diffuseName", "rain_anim")),
		"wind": float(fx.get("windInfluence", 0.0)) * 12.0 * (float(prm.get("WindMin", 0.0)) + float(prm.get("WindMax", 0.0))) * 0.5}

func _texture(n: String) -> Texture2D:
	if not _tex.has(n):
		_tex[n] = PtfxLibrary.texture(n)
	return _tex[n]

func _v(a, i: int, d := 0.0) -> float:
	return float(a[i]) if a is Array and (a as Array).size() > i else d

func _apply(i: int, s: Dictionary, weight: float, cam: Camera3D) -> void:
	var mi := _layers[i]
	if s.is_empty() or weight <= 0.001:
		mi.visible = false
		return
	var m := _mats[i]
	if _sys[i] != s["name"]:
		_sys[i] = s["name"]
		var em: Dictionary = s["em"]
		var rd: Dictionary = s["rd"]
		m.set_shader_parameter("tex", _texture(s["tex"]))
		var bo = em.get("boxCentreOffset", [0, 0, 0])
		var bs = em.get("boxSize", [40, 40, 100])
		m.set_shader_parameter("box_offset", _v(bo, 1))       # metres ahead of the camera (GTA y)
		m.set_shader_parameter("box_size", Vector2(_v(bs, 0, 40.0), _v(bs, 1, 40.0)))
		var lf = em.get("lifeMinMax", [0.25, 0.35])
		m.set_shader_parameter("life", Vector2(_v(lf, 0, 0.25), _v(lf, 1, 0.35)))
		var v0 = em.get("velocityMin", [0, 0, 0])
		var v1 = em.get("velocityMax", [0, 0, 0])
		m.set_shader_parameter("vel_min", Vector3(_v(v0, 0), _v(v0, 2), -_v(v0, 1)))
		m.set_shader_parameter("vel_max", Vector3(_v(v1, 0), _v(v1, 2), -_v(v1, 1)))
		var fr = rd.get("textureRowsColsStartEnd", [1, 1, 0, 0])
		var f2 = rd.get("textureAnimRateScaleOverLifeStart2End2", [1, 1, 0, 0])
		m.set_shader_parameter("sheet", Vector4(_v(fr, 0, 1), _v(fr, 1, 1), _v(fr, 2), _v(fr, 3)))
		m.set_shader_parameter("frames2", Vector2(_v(f2, 2), _v(f2, 3)))
		var sz = rd.get("sizeMinMax", [0.1, 0.1, 0.1, 0.1])
		m.set_shader_parameter("size", Vector4(_v(sz, 0), _v(sz, 1), _v(sz, 2), _v(sz, 3)))
		var c = rd.get("colour", [1, 1, 1, 1])
		m.set_shader_parameter("colour", Vector4(_v(c, 0), _v(c, 1), _v(c, 2), _v(c, 3)))
		var fio = rd.get("fadeInOut", [0, 0])
		m.set_shader_parameter("fade_inout", Vector2(_v(fio, 0), _v(fio, 1)))
		var fnf = rd.get("fadeNearFar", [0.5, 50])
		m.set_shader_parameter("fade_near_far", Vector2(_v(fnf, 0), _v(fnf, 1)))
	var f := -cam.global_transform.basis.z
	var fl := Vector2(f.x, f.z)
	m.set_shader_parameter("cam_fwd", fl.normalized() if fl.length() > 1e-3 else Vector2(0, -1))
	m.set_shader_parameter("wind", float(s["wind"]))
	var man := PtfxManager.of(self)
	m.set_shader_parameter("light", man._light + man._sun * 0.5)
	var n := float(MAX_QUADS) * clampf(float(s["amount"]) * weight, 0.0, 1.0)
	m.set_shader_parameter("density", n / float(MAX_QUADS))
	m.set_shader_parameter("sim_time", _t)
	mi.visible = true
	drawn += int(n)

## The height grid: cells of the GRID x GRID window around the camera whose texel holds another cell get
## a ray from SKY above the camera down (at most RAYS_PER_FRAME a frame).
func _update_heights(cam_p: Vector3) -> void:
	var space := get_world_3d().direct_space_state if is_inside_tree() else null
	if space == null:
		return
	var cx := int(floor(cam_p.x / CELL)) - GRID / 2
	var cz := int(floor(cam_p.z / CELL)) - GRID / 2
	var budget := RAYS_PER_FRAME
	for j in GRID:
		for i in GRID:
			var wx := cx + i
			var wz := cz + j
			var tx := posmod(wx, GRID)
			var tz := posmod(wz, GRID)
			var key := (wx + 1000000) * 2000003 + (wz + 1000000)
			var k := tz * GRID + tx
			if _cells[k] == key:
				continue
			if budget <= 0:
				return
			budget -= 1
			var x := (wx + 0.5) * CELL
			var z := (wz + 0.5) * CELL
			var q := PhysicsRayQueryParameters3D.create(Vector3(x, cam_p.y + SKY, z), Vector3(x, cam_p.y - SKY, z))
			var hit := space.intersect_ray(q)
			_img.set_pixel(tx, tz, Color(float((hit["position"] as Vector3).y) if not hit.is_empty() else NO_GROUND, 0, 0))
			_cells[k] = key
			_dirty = true

func _process(delta: float) -> void:
	var t0 := Time.get_ticks_usec()
	_process_body(delta)
	FrameProbe.add("ptfx_weather", Time.get_ticks_usec() - t0)

func _process_body(delta: float) -> void:
	drawn = 0
	if weather == null or timecycle == null or _settings.is_empty():
		return
	_t = fmod(_t + delta, 3600.0)
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return
	var env = world.get("env") if world else null
	var inside: bool = env != null and "inside" in env and bool(env.inside)
	var a := system_for(weather.cur) if not inside else {}
	var b := system_for(weather.nxt) if not inside and weather.nxt != weather.cur else {}
	if a.is_empty() and b.is_empty():
		for mi in _layers:
			mi.visible = false
		return
	_update_heights(cam.global_position)
	if _dirty:
		_dirty = false
		_htex.update(_img)
	var bl := float(weather.blend) if weather.nxt != weather.cur else 0.0
	_apply(0, a, 1.0 - bl, cam)
	_apply(1, b, bl, cam)
