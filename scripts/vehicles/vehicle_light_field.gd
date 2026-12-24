class_name VehicleLightField
extends Node
## Night lights round 2 (user 10-24 headset: head lamps, brake lamps light nothing on the road). The vehicles' lamps
## on the map, per pixel (gta_vehlights.gdshaderinc). The fast / low presets light the map per vertex: a road quad is
## tens of metres across, so the head light's SpotLight3D lit its corners and the beam vanished (the desktop's
## per-pixel presets showed it). Each frame the lamps submitted (VehicleHeadlight: head lamps, the player's tail /
## brake and reversing lamps) are ranked by what they light near the camera and the MAX_LAMPS strongest written to
## the gta_vl* globals; their SpotLight3D keep lighting the vehicles and peds only (VehicleHeadlight: cull mask off
## the map's layers). QC_VEH_LIGHT_FIELD=0: off (the spot lights the map again, per vertex on fast / low).
## Lives under the scene's root (`of`), one per tree; flushes after every other _process (process_priority).

const MAX_LAMPS := 6
## INFERRED (no night-drive reference in bar/ yet): the lamps' light on the map x this over the data's scale (the map
## light volumes' ENERGY_SCALE x VOL_K, which the bake and round 1 used). At x1 the player's beam lifted the road +16 / +7
## / +1 sRGB at 5 / 10 / 20 m (Legion 22:00, fast) where the game's lights 20-35 m of it: the low lamp's grazing N.L
## (~0.05 at 15 m) leaves the data's curve near nothing past 10 m. QC_VEH_LAMP_K overrides.
const LAMP_K := 4.0
static var _lamp_k := -1.0
static func lamp_k() -> float:
	if _lamp_k < 0.0:
		_lamp_k = float(OS.get_environment("QC_VEH_LAMP_K")) if OS.has_environment("QC_VEH_LAMP_K") else LAMP_K
	return _lamp_k
## (null until the first read: a static initializer does not run when the class first failed to compile headless)
static var _enabled: Variant = null
static var enabled: bool:
	get:
		if _enabled == null:
			_enabled = OS.get_environment("QC_VEH_LIGHT_FIELD") != "0"
		return _enabled
	set(v):
		_enabled = v
static var _inst: VehicleLightField

const GtaEnv := preload("res://scripts/world/gta_environment.gd")
## a lamp not submitted again for this long is dropped (s: its vehicle's update stopped)
const KEEP_S := 0.15
## id -> [msec, score, Projection] (kept across frames: the submitters run in physics steps or frames)
var _lamps := {}
var drawn := 0
var _was := -1

static func of(n: Node) -> VehicleLightField:
	if _inst != null and is_instance_valid(_inst):
		return _inst
	if n == null or not n.is_inside_tree():
		return null
	_inst = VehicleLightField.new()
	_inst.name = "VehicleLightField"
	_inst.process_priority = 1000
	n.get_tree().root.add_child.call_deferred(_inst)
	return _inst

## A lamp (id: the submitter's own key, e.g. its instance id x 4 + the lamp) this frame: position, unit direction, linear colour x energy, range, cone (outer cos, inner cos), beam rim
## exponent (0: smoothstep cone), falloff exponent.
## cutoff: the beam's top edge as a slope over the lamp's height (the low beam; NAN: none). lobe: the projector's fall
## below the beam axis, cos^lobe of the angle under it (0: none; VehicleHeadlight, the converter's beam_lobe).
func submit(id: int, pos: Vector3, dir: Vector3, col: Color, rng: float, cos_outer: float, cos_inner: float, rim_p: float, k: float,
		cutoff := NAN, lobe := 0.0) -> void:
	col = Color(col.r * lamp_k(), col.g * lamp_k(), col.b * lamp_k())
	var lum := col.r * 0.3 + col.g * 0.6 + col.b * 0.1
	if lum <= 1e-6 or rng <= 0.0:
		_lamps.erase(id)
		return
	var cam := get_viewport().get_camera_3d() if is_inside_tree() else null
	var d := cam.global_position.distance_to(pos) if cam != null else 0.0
	var score := lum * rng * rng / (d * d + rng * rng * 0.25)
	var m := Projection(Vector4(pos.x, pos.y, pos.z, rng), Vector4(dir.x, dir.y, dir.z, cos_outer),
		Vector4(col.r, col.g, col.b, 0.0 if is_nan(cutoff) else 1.0 + cutoff), Vector4(rim_p, k, cos_inner, lobe))
	_lamps[id] = [Time.get_ticks_msec(), score, m]

func withdraw(id: int) -> void:
	_lamps.erase(id)

func _process(_dt: float) -> void:
	if not GtaEnv._globals_added.has("gta_vl_n"):
		return   # (no QuestEnvironment: the map shaders are not the Quest world's)
	var now := Time.get_ticks_msec()
	var live: Array = []
	for id in _lamps.keys():
		var e: Array = _lamps[id]
		if now - int(e[0]) > int(KEEP_S * 1000.0):
			_lamps.erase(id)
		else:
			live.append(e)
	live.sort_custom(func(a, b): return a[1] > b[1])
	var n := mini(live.size(), MAX_LAMPS) if enabled else 0
	for i in n:
		RenderingServer.global_shader_parameter_set("gta_vl%d" % i, live[i][2])
	if n != _was:
		RenderingServer.global_shader_parameter_set("gta_vl_n", float(n))
		_was = n
	drawn = n

## The light one lamp (submit's Projection) puts on a surface at wpos with normal wnrm: gta_vehlights.gdshaderinc's
## gta_vl_one, line for line (headless tests of the beam on the road: test_vehicle_headlight_field.gd).
static func lamp_light(L: Projection, wpos: Vector3, wnrm: Vector3) -> Vector3:
	var lp := Vector3(L.x.x, L.x.y, L.x.z)
	var lv := lp - wpos
	var d := lv.length()
	var x := d / maxf(L.x.w, 0.01)
	if x >= 1.0:
		return Vector3.ZERO
	var l := lv / maxf(d, 1e-4)
	var ndl := maxf(wnrm.dot(l), 0.0)
	var dir := Vector3(L.y.x, L.y.y, L.y.z)
	var cs := (-l).dot(dir)
	var cone: float
	if L.w.x > 0.0:
		var rim := clampf((1.0 - cs) / maxf(1.0 - L.y.w, 1e-4), 0.0, 1.0)
		cone = 1.0 - pow(rim, L.w.x)
	else:
		cone = smoothstep(L.y.w, maxf(L.w.z, L.y.w + 1e-3), cs)
	if L.w.w > 0.0:
		var sa := l.y
		var sb := -dir.y
		if sa > sb:
			var cev := sqrt(maxf(1.0 - sa * sa, 0.0)) * sqrt(maxf(1.0 - sb * sb, 0.0)) + sa * sb
			cone *= pow(maxf(cev, 0.0), L.w.w)
	if L.z.w > 0.0:
		var e := -lv.y / maxf(Vector2(lv.x, lv.z).length(), 0.5)
		cone *= 1.0 - smoothstep(L.z.w - 1.0, L.z.w - 1.0 + 0.035, e)
	var att := clampf((1.0 - x) / (1.0 + L.w.y * x * x), 0.0, 1.0)
	return Vector3(L.z.x, L.z.y, L.z.z) * (att * cone * ndl)

## The Projection submit() builds (tests).
static func lamp_projection(pos: Vector3, dir: Vector3, col: Color, rng: float, cos_outer: float, cos_inner: float, rim_p: float,
		k: float, cutoff := NAN, lobe := 0.0) -> Projection:
	return Projection(Vector4(pos.x, pos.y, pos.z, rng), Vector4(dir.x, dir.y, dir.z, cos_outer),
		Vector4(col.r, col.g, col.b, 0.0 if is_nan(cutoff) else 1.0 + cutoff), Vector4(rim_p, k, cos_inner, lobe))
