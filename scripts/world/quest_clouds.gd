extends Node3D
## The game's cloud hats (step 2 round 9; converter/gta5/clouds.py, environment.py
## --stage clouds -> gamedata/env/clouds/clouds.json + textures).
##
## clouds.xml lists cloud hat fragments (domes of 1-2 km radius built from the
## v_clouds.rpf drawables); cloudkeyframes.xml gives each weather's cloud setting
## (weather.xml CloudSettingsName: LIGHTclouds, HEAVYclouds ...) the fragments it may
## pick (mBits, mProbability weights) and the cloud shader's colours and terms by hour.
## Here: the setting of the current weather, one fragment picked by its weights
## (seeded per weather change, as the game picks at random; QC_CLOUDHAT=<name>|none
## forces one), its layers drawn as alpha-blended domes centred on the camera, lit by
## quest_clouds.gdshader from the keyframe colours at the hour.
##
## Quest budget: one fragment, the main density + normal textures (the game's detail
## layers are left out), no animation of the UVs beyond the drift; about 6 draws.

const JSON_PATH := "res://gamedata/env/clouds/clouds.json"
const TEX_DIR := "res://gamedata/env/clouds/"
const SHADER := preload("res://scripts/world/shaders/quest_clouds.gdshader")
## The domes are drawn at 0.6 x their clouds.xml size (radius ~5 km instead of ~8 km):
## at full size the map in front of them stopped occluding them (the plaza at 30 m
## hazed over above the horizon line; fine at 0.1, 0.45 and 0.6 of the size; cause not
## found). They follow the camera, so the clouds keep their angular size; only
## terrain between 5 and 8 km is now drawn behind them.
const DOME_SCALE := 0.6

var doc: Dictionary = {}
var frag_name := ""
## step 2 round 11: quest_clouds.gdshader k2 (base share, N.L power, density power), set by quest_environment
var k2 := Vector4(1.0, 1.0, 1.0, 0.0)
## step 2 round 30: the hats' sunlit (CloudLightColor) and base (CloudColor) colours x these (set by quest_environment CLOUD_*_TINT)
var light_tint := Vector3.ONE
var base_tint := Vector3.ONE
## step 2 round 17: light added to the hats (the city glow at night, quest_environment CLOUD_GLOW_K)
var glow := Vector3.ZERO
var setting := ""
var _mats: Array[ShaderMaterial] = []
var _tex := {}
var _rng := RandomNumberGenerator.new()
var _frag: Dictionary = {}

func load_data() -> bool:
	if not FileAccess.file_exists(JSON_PATH):
		return false
	var d = JSON.parse_string(FileAccess.get_file_as_string(JSON_PATH))
	if not d is Dictionary:
		return false
	doc = d
	return true

func _texture(n: String) -> Texture2D:
	if _tex.has(n):
		return _tex[n]
	var t: Texture2D = null
	var p := TEX_DIR + n + ".png"
	if FileAccess.file_exists(p):
		var img := Image.new()
		if img.load_png_from_buffer(FileAccess.get_file_as_bytes(p)) == OK:
			img.generate_mipmaps()
			t = ImageTexture.create_from_image(img)
	_tex[n] = t
	return t

## The fragment for a cloud setting: QC_CLOUDHAT, else a weighted random pick.
func pick(set_name: String, seed_value: int) -> String:
	var forced := OS.get_environment("QC_CLOUDHAT") if not OS.has_feature("template") else ""
	if forced == "none":
		return ""
	var frags: Array = doc.get("frags", [])
	if not forced.is_empty():
		return forced
	var st: Dictionary = _setting(set_name)
	var bits := int(st.get("bits", 0))
	var prob: Array = st.get("probability", [])
	var cands := []
	var total := 0.0
	for i in frags.size():
		if bits >> i & 1:
			var w := float(prob[i]) if i < prob.size() else 1.0
			if w > 0.0:
				cands.append([i, w])
				total += w
	if cands.is_empty():
		return ""
	_rng.seed = seed_value
	var r := _rng.randf() * total
	for c in cands:
		r -= float(c[1])
		if r <= 0.0:
			return str(frags[int(c[0])]["name"])
	return str(frags[int(cands[-1][0])]["name"])

func set_fragment(name: String) -> void:
	if name == frag_name:
		return
	frag_name = name
	for c in get_children():
		c.queue_free()
	_mats.clear()
	_frag = {}
	for f in doc.get("frags", []):
		if str(f["name"]) == name:
			_frag = f
	if _frag.is_empty():
		return
	var sc: Array = _frag.get("scale", [1, 1, 1])
	var meshes: Dictionary = doc.get("meshes", {})
	for la in _frag.get("layers", []):
		var parts: Array = meshes.get(str(la["filename"]).to_lower(), [])
		for p in parts:
			var mi := _build(p)
			if mi == null:
				continue
			# GTA (x, y, z) -> Godot (x, z, -y), the fragment's scale on the GTA axes
			mi.scale = Vector3(float(sc[0]), float(sc[2]), float(sc[1])) * (float(OS.get_environment("QC_CLOUD_SCALE")) if OS.has_environment("QC_CLOUD_SCALE") else DOME_SCALE)
			mi.position = Vector3(0.0, float(_frag["position"][2]), 0.0)
			mi.rotation.y = deg_to_rad(float(_frag["rotation"][2]))
			add_child(mi)
	print("[clouds] %s: fragment %s, %d layers" % [setting, name, get_child_count()])

func _build(p: Dictionary) -> MeshInstance3D:
	var pos: Array = p.get("position", [])
	var n := pos.size() / 3
	if n == 0:
		return null
	var v := PackedVector3Array()
	var nr := PackedVector3Array()
	var tg := PackedFloat32Array()
	var uv := PackedVector2Array()
	var col := PackedColorArray()
	v.resize(n)
	nr.resize(n)
	uv.resize(n)
	col.resize(n)
	var pn: Array = p.get("normal", [])
	var pt: Array = p.get("tangent", [])
	var pu: Array = p.get("uv", [])
	var pc: Array = p.get("colour", [])
	for i in n:
		v[i] = Vector3(pos[i * 3], pos[i * 3 + 2], -pos[i * 3 + 1])
		nr[i] = Vector3(pn[i * 3], pn[i * 3 + 2], -pn[i * 3 + 1]) if pn.size() >= n * 3 else Vector3.UP
		uv[i] = Vector2(pu[i * 2], pu[i * 2 + 1]) if pu.size() >= n * 2 else Vector2.ZERO
		col[i] = Color(pc[i * 4], pc[i * 4 + 1], pc[i * 4 + 2], pc[i * 4 + 3]) if pc.size() >= n * 4 else Color.WHITE
		if pt.size() >= n * 4:
			tg.append_array([pt[i * 4], pt[i * 4 + 2], -pt[i * 4 + 1], pt[i * 4 + 3]])
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = v
	arr[Mesh.ARRAY_NORMAL] = nr
	if tg.size() == n * 4:
		arr[Mesh.ARRAY_TANGENT] = tg
	arr[Mesh.ARRAY_TEX_UV] = uv
	arr[Mesh.ARRAY_COLOR] = col
	arr[Mesh.ARRAY_INDEX] = PackedInt32Array(p.get("indices", []))
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	var mat := ShaderMaterial.new()
	mat.shader = SHADER
	# step 2 round 11: drawn first in the transparent pass. The domes are centred on the
	# camera, so by distance they sorted last and drew over every blended map surface that
	# writes no depth (Legion 19:30: a hard-edged pink band over the upper facades of the
	# tall buildings, whose window layers are blended; critic r11)
	mat.render_priority = Material.RENDER_PRIORITY_MIN
	var tex: Dictionary = p.get("textures", {})
	var dt := _texture(str(tex.get("density", "")))
	var nt := _texture(str(tex.get("NormalSampler", "")))
	if dt == null:
		return null
	mat.set_shader_parameter("density_tex", dt)
	if nt:
		mat.set_shader_parameter("normal_tex", nt)
		mat.set_shader_parameter("has_normal", true)
	# clouds_soft / clouds_animsoft: the soft (horizon) kind
	mat.set_shader_parameter("soft", str(p.get("shader", "")).contains("soft"))
	m.surface_set_material(0, mat)
	_mats.append(mat)
	var mi := MeshInstance3D.new()
	mi.mesh = m
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.extra_cull_margin = 16384.0
	mi.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
	return mi

## Per frame change: the keyframe colours of the setting at the hour, the light
## direction and the sky scale (the sky's pre-exposure).
func apply(set_name: String, hour: float, light_dir: Vector3, sky_scale: float, uv_drift: Vector2, k: Vector4) -> void:
	setting = set_name
	var st: Dictionary = _setting(set_name)
	var keys: Dictionary = st.get("keys", {})
	var vals := {}
	for kname in keys:
		vals[kname] = _key_at(keys[kname], hour)
	for m in _mats:
		m.set_shader_parameter("c_base", _v3(vals.get("CloudColor")) * base_tint)
		m.set_shader_parameter("c_light", _v3(vals.get("CloudLightColor")) * light_tint)
		m.set_shader_parameter("c_amb", _v3(vals.get("CloudAmbientColor")))
		m.set_shader_parameter("c_sky", _v3(vals.get("CloudSkyColor")))
		m.set_shader_parameter("c_bounce", _v3(vals.get("CloudBounceColor")))
		m.set_shader_parameter("c_east", _v3(vals.get("CloudEastColor")))
		m.set_shader_parameter("c_west", _v3(vals.get("CloudWestColor")))
		m.set_shader_parameter("fill_scales", _v4(vals.get("CloudScaleFillColors")))
		m.set_shader_parameter("dens", _v4(vals.get("CloudDensityShift_Scale_ScatteringConst_Scale")))
		m.set_shader_parameter("pierce", _v4(vals.get("CloudPiercingLightPower_Strength_NormalStrength_Thickness")))
		m.set_shader_parameter("sdfa", _v4(vals.get("CloudScaleDiffuseFillAmbient_WrapAmount")))
		m.set_shader_parameter("light_dir", light_dir)
		m.set_shader_parameter("hdr", sky_scale)
		m.set_shader_parameter("uv_off", uv_drift)
		m.set_shader_parameter("k", k)
		m.set_shader_parameter("k2", k2)
		m.set_shader_parameter("glow", glow)

func _process(_delta: float) -> void:
	var cam := get_viewport().get_camera_3d()
	if cam == null or _frag.is_empty():
		return
	# the domes follow the camera (clouds.xml mCamPositionScaler: x, y fully, the
	# height in part)
	var cs: Array = doc.get("cam_position_scaler", [1, 1, 1])
	var c := cam.global_position
	global_position = Vector3(c.x * float(cs[0]), c.y * float(cs[2]), c.z * float(cs[1]))

static func _key_at(rows: Array, hour: float) -> Array:
	if rows.is_empty():
		return [0.0, 0.0, 0.0, 0.0]
	var h := fposmod(hour, 24.0)
	for i in rows.size() - 1:
		var a: Array = rows[i]
		var b: Array = rows[i + 1]
		if float(a[0]) <= h and h <= float(b[0]):
			var f := 0.0 if float(b[0]) <= float(a[0]) else (h - float(a[0])) / (float(b[0]) - float(a[0]))
			return [lerpf(a[1], b[1], f), lerpf(a[2], b[2], f), lerpf(a[3], b[3], f), lerpf(a[4], b[4], f)]
	var l: Array = rows[-1]
	return [l[1], l[2], l[3], l[4]]

static func _v3(a) -> Vector3:
	return Vector3(a[0], a[1], a[2]) if a is Array and a.size() >= 3 else Vector3.ZERO

static func _v4(a) -> Vector4:
	return Vector4(a[0], a[1], a[2], a[3]) if a is Array and a.size() >= 4 else Vector4.ZERO

## A cloud setting by name (weather.xml names SNOWLIGHT's "Default"; cloudkeyframes.xml has "default").
func _setting(n: String) -> Dictionary:
	var s: Dictionary = doc.get("keyframes", {}).get("settings", {})
	for k in s:
		if str(k).to_lower() == n.to_lower():
			return s[k]
	return {}
