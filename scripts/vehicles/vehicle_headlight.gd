extends RefCounted
## A vehicle's head lights on the road at night: one unshadowed SpotLight3D between the headlight bones, as the game
## fakes a car's two lamps with one (visualsettings.dat car.headlights.global.OnlyOneLightMod 1 / Fake2Lights*). Used
## for the player's vehicle (VehicleDriver) and the nearest traffic (TrafficCoronas, TRAFFIC_HEADLIGHTS). Each takes one
## of the map lights' real spot slots while it is on (QuestLights.reserved_spots): the real light count, and so the
## GPU's per-pixel light work, stays what it was.
##
## Night lights round 1 (user 10-23: "headlights look like bulbs, not beams"): everything from the game's own data.
## * The lamp: the model's carcols vehicleLightSettings headLight (gamedata/env/vehicle_lights.json, converter
##   environment.py --stage vehlights): intensity, falloffMax, falloffExponent, inner / outer cone, colour, and its
##   projector texture (graphics.ytd vehiclelight_*: the beam pattern), taken as the spot cone's level, edge and
##   shape (the converter's fit of its luminance by angle: the texture itself is not bound, Godot's projector lit
##   nothing on the Mobile renderer here).
## * visualsettings.dat car.headlights.*: global HeadlightIntensityMult 5 / HeadlightDistMult 1 / ConeInner/OuterAngleMod
##   1; player intensitymult 1.2, distmult 1.5, exponentmult 3 (INFERRED: x the falloff exponent); angle -0.7 (deg of
##   dip, INFERRED unit).
## * The falloff: CodeWalker's public light attenuation saturate((1 - x) / (1 + k x^2)), x = d / falloffMax, k the
##   falloff exponent, on the map light volumes' scale (QuestLights ENERGY_SCALE x VOL_K x the pre-exposure: the scale
##   the night references fitted for the map's own lights). Godot's spot light falls as window(x) / d^decay: decay and
##   energy are least-squares fitted to that curve over the road ahead (3 m to 0.85 x the range), per lamp.
## Night lights round 2 (user 10-24 headset: "I don't see the area in front of me illuminated"): the fast / low presets
## light the map per vertex, so this spot lit only the corners of the road's quads (tens of metres across). The lamp
## now lights the map per pixel through VehicleLightField (the game's curve itself, not the fitted Godot one), and the
## spot lights the vehicles and peds only (its cull mask off the map's layers). The tail / brake and reversing lamps
## (carcols tailLight / reversingLight) light the road behind the same way.
## Before (round 16) the strength was fitted by eye (8 x 5 x 1.2, inverse square, a 40 deg cone, no texture): 3-4x
## dimmer than the data's at 10-20 m, a round blob with no beam shape.

const INTENSITY_MULT := 5.0      ## car.headlights.global.HeadlightIntensityMult
const DIST_MULT := 1.0           ## car.headlights.global.HeadlightDistMult
const CONE_INNER_MOD := 1.0      ## car.headlights.global.ConeInnerAngleMod
const CONE_OUTER_MOD := 1.0      ## car.headlights.global.ConeOuterAngleMod
const PLAYER_INTENSITY := 1.2    ## car.headlights.player.intensitymult
const PLAYER_DIST := 1.5         ## car.headlights.player.distmult
const PLAYER_EXP := 3.0          ## car.headlights.player.exponentmult
## round 1 took exponentmult as x the falloff exponent (INFERRED); round 2: off the falloff (QC_HEADLIGHT_EXP=1: on)
static func _exp_on() -> bool:
	return OS.get_environment("QC_HEADLIGHT_EXP") == "1"
const DIP_DEG := 0.7             ## car.headlights.angle (-0.7)
## carcols "default" (lightSettings 0) headLight: the fallback when the json is not there
const DEFAULT_HEAD := {"intensity": 1.0, "falloffMax": 35.0, "falloffExponent": 16.0, "innerConeAngle": 0.0,
	"outerConeAngle": 60.2, "color": [1.0, 1.0, 0.8], "textureName": "vehiclelight_car_oldsquare"}
const LIGHTS_JSON := "res://gamedata/env/vehicle_lights.json"
## the beam without the json (the median of the car textures' fits: INFERRED)
## (lobe: the median of the car textures' beam_lobe fits, 8.5-9; INFERRED)
const BEAM_DEFAULT := {"level": 0.3, "outer": 53.0, "p": 3.0, "lobe": 9.0}
var _lobe := 0.0

var spot: SpotLight3D
var vehicle: GtaVehicle
var player := true
var _lights: Node
var _reserved := false
var _fit := Vector2(0.0, 2.0)   # energy (x the map scale), decay
var _rng := 35.0
var _kexp := 16.0
var _cos_out := 0.5
var _rim_p := 3.0
var _tail := {}     # carcols tailLight (named fields)
var _rev := {}      # carcols reversingLight
var _tail_at := Vector3.ZERO
var _rev_at := Vector3.ZERO
## the map layers (1, streamer.ROOM_LAYER) off: the field lights the map (QuestLights.BAKED_LIGHT_MASK)
const OFF_MAP_MASK := 0xFFFFF & ~(1 | (1 << 16))
## Visibility + headlights round (11-06): while the player's head lamp is on, its own vehicle's meshes move from
## VehicleReflections.VEHICLE_LAYER to this layer, which the player's spot leaves out of its cull mask. Godot pairs a
## light with every instance whose AABB meets the light's box (a spot's box starts at its origin plane), and the
## merged car body, cockpit and glass reach past the lamp's origin at the bumper, so all of them ran the spot per
## pixel; from the driver's seat they cover most of the view. Every pixel of them outside the cone (scos <=
## cos(spot_angle): Godot's rim is then 1 and the spot term exactly 0) gets nothing from it anyway; what the cone
## reaches ahead of the lamp is the grille and bumper under the bonnet line. The masks that leave the vehicles out
## or pick them (the probes, the reflection map, the interiors' outside lights) name this layer too, so it stands
## for VEHICLE_LAYER everywhere else; traffic lamps keep lighting the player's car (their mask has it).
## QC_OLD_HL_SELF=1: before (the car stays on VEHICLE_LAYER and the spot pairs with it).
const OWN_VEHICLE_LAYER := 1 << 15
const VEHICLE_LAYER := 1 << 18
static var _own_skip: Variant = null
static func own_skip() -> bool:
	if _own_skip == null:
		_own_skip = OS.get_environment("QC_OLD_HL_SELF") != "1"
	return _own_skip
## Measurement only (the night breakdown): QC_HL_DIAG=nospot hides every head lamp's SpotLight3D (vehicles and peds
## unlit by it), =nofield keeps the head lamps off the map field (VehicleLightField). Both visible.
static var _diag: Variant = null
static func diag() -> String:
	if _diag == null:
		_diag = OS.get_environment("QC_HL_DIAG")
	return _diag
var _own_model: Node = null
var _own_frame := -1000

static var _db: Dictionary = {}
static var _db_loaded := false
static var _fits: Dictionary = {}

## The model's carcols headLight (named fields), "default" where unknown.
static func head_light(model_name: String) -> Dictionary:
	if not _db_loaded:
		_db_loaded = true
		var t0 := Time.get_ticks_usec()
		if FileAccess.file_exists(LIGHTS_JSON):
			var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(LIGHTS_JSON))
			if d is Dictionary:
				_db = d
		FrameProbe.add("hl.db", Time.get_ticks_usec() - t0)
	if _db.is_empty():
		return DEFAULT_HEAD
	var id := int((_db.get("models", {}) as Dictionary).get(model_name.to_lower(), 0))
	var s: Dictionary = (_db.get("settings", {}) as Dictionary).get(str(id), {})
	var h: Dictionary = s.get("headLight", {})
	return h if not h.is_empty() else DEFAULT_HEAD

## Any member of the model's carcols vehicleLightSettings (headLightCorona, tailLightCorona, ...), {} where unknown.
static func light_member(model_name: String, member: String) -> Dictionary:
	head_light("")
	if _db.is_empty():
		return {}
	var id := int((_db.get("models", {}) as Dictionary).get(model_name.to_lower(), 0))
	var s: Dictionary = (_db.get("settings", {}) as Dictionary).get(str(id), {})
	return s.get(member, {})

## The projector texture's beam fit ({level, outer, p}: converter environment.beam_fit), {} where unknown.
static func beam(name: String) -> Dictionary:
	head_light("")
	return (_db.get("beams", {}) as Dictionary).get(name, {})

## Godot's spot falloff window(x) x E / d^decay fitted (log least squares over 3 m .. 0.85 range) to the game's
## (1 - x) / (1 + k x^2): returns (E, decay). Cached per (range, k).
static func falloff_fit(rng: float, k: float) -> Vector2:
	var key := "%.2f/%.2f" % [rng, k]
	if _fits.has(key):
		return _fits[key]
	var best := Vector2(1.0, 2.0)
	var best_err := INF
	var n := 32
	var d0 := 3.0
	var d1 := maxf(rng * 0.85, d0 + 1.0)
	for ai in 41:
		var a := ai * 0.05
		var s := 0.0
		var lgs: Array[float] = []
		for i in n:
			var d := lerpf(d0, d1, float(i) / float(n - 1))
			var x := d / rng
			var g := maxf((1.0 - x) / (1.0 + k * x * x), 1e-6)
			var w := maxf(pow(maxf(1.0 - pow(x, 4.0), 0.0), 2.0), 1e-6) * pow(d, -a)
			lgs.append(log(g) - log(w))
			s += log(g) - log(w)
		var lnE := s / n
		var err := 0.0
		for v in lgs:
			err += (v - lnE) * (v - lnE)
		if err < best_err:
			best_err = err
			best = Vector2(exp(lnE), a)
	_fits[key] = best
	return best

## Headlight slowdown (10-31): the perf log's `headlights` column and `[headlight]` lines. player_lit: the player's lamp
## on now; switches: its on / off changes so far; lamps_lit: the real head-lamp lights on now (player + traffic).
static var player_lit := false
static var switches := 0
static var lamps_lit := 0
var _lit := false

func _note_lit(on: bool) -> void:
	if on == _lit:
		return
	_lit = on
	lamps_lit = maxi(lamps_lit + (1 if on else -1), 0)
	if player:
		player_lit = on
		switches += 1

## Each frame for the vehicle (null: none).
static var _old_lamp_shots := OS.get_environment("QC_OLD_LAMP_SHOTS") == "1"
func update(v: GtaVehicle) -> void:
	if v != vehicle:
		_detach()
		vehicle = v
	var on := v != null and is_instance_valid(v) and v.lights and v.model != null and not v.wrecked() \
		and OS.get_environment("QC_HEADLIGHT") != "0"
	# playtest 11-07 evening (lamps shot out, VehicleHits): the beam with the intact head lamps, off with neither
	# (QC_OLD_LAMP_SHOTS=1: as before)
	var heads := 1.0
	if on and not _old_lamp_shots:
		heads = 0.5 * float(not v.model.is_broken("headlight_l")) + 0.5 * float(not v.model.is_broken("headlight_r"))
		on = heads > 0.0
	var lf: VehicleLightField = VehicleLightField.of(v) if v != null and is_instance_valid(v) and VehicleLightField.enabled else null
	if not on:
		if spot != null and is_instance_valid(spot):
			spot.visible = false
		_own_layers(null)
		_reserve(false)
		_note_lit(false)
		# (the brake / reversing lamps light by day and with the head lights off too)
		if lf != null and v.model != null and not v.wrecked() and spot != null and is_instance_valid(spot) and spot.get_parent() == v.model:
			_submit_rear(lf, v, false)
		elif _lf_id != 0 and VehicleLightField._inst != null and is_instance_valid(VehicleLightField._inst):
			for j in 3:
				VehicleLightField._inst.withdraw(_lf_id + j)
		return
	if spot == null or not is_instance_valid(spot) or spot.get_parent() != v.model:
		_build(v)
	if spot == null:
		return
	var pre := 1.0
	var scale := 0.028 * PI / 4.0 * 0.45 * 1.2
	if _lights != null and is_instance_valid(_lights):
		scale = float(_lights.get("ENERGY_SCALE")) * float(_lights.get("VOL_K"))
		var env: Variant = _lights.get("env")
		if env != null and is_instance_valid(env):
			pre = float((env as Object).get("pre_exposure"))
	if lf != null and diag() != "nofield":
		# the head lamp on the map (the game's curve: VehicleLightField), the rear lamps
		var e := _intensity * _level * scale * pre * _k * field_k(FIELD_ENERGY_K, "QC_HL_FIELD_E") * heads
		var c := spot.light_color.srgb_to_linear() if _lin else spot.light_color
		var gx := spot.global_transform
		lf.submit(_lf_key(), gx.origin, -gx.basis.z.normalized(), Color(c.r * e, c.g * e, c.b * e),
			_rng * field_k(FIELD_REACH_K, "QC_HL_FIELD_REACH"), _cos_out, 1.0, _rim_p, _kexp * field_k(FIELD_FALLOFF_K, "QC_HL_FIELD_FALLOFF"),
			tan(deg_to_rad(field_k(CUTOFF_DEG, "QC_HL_CUTOFF"))), _lobe)
		_submit_rear(lf, v, true)
	# (headlight slowdown 10-31: the mask and energy written only when they change; a cull mask write re-pairs the
	# light with every instance in its range on the render thread, each frame for the player's and 4 traffic lamps)
	var mask := OFF_MAP_MASK if lf != null else 0xFFFFF
	if player and own_skip():
		mask &= ~OWN_VEHICLE_LAYER
		_own_layers(v.model)
	if spot.light_cull_mask != mask:
		spot.light_cull_mask = mask
	if not _reserve(true):
		spot.visible = false
		_note_lit(false)
		return
	spot.visible = diag() != "nospot"
	_note_lit(true)
	var en := _fit.x * scale * pre * _k * heads
	if not is_equal_approx(spot.light_energy, en):
		spot.light_energy = en

## Gameplay fixes 10-25, the head lamp's light on the map (VehicleLightField) fitted to the real game's night drives
## (bar/reference night_drive_legion_2200 / night_drive_route68_2200, scripts/capture/night_lamps_probe.gd
## QC_NL_POSE=refs): with the data's curve (falloffMax 35 x distmult 1.5, falloffExponent 16) the beam's lift fell 50x
## from 7.5 to 35 m where the game's falls ~5x. FITTED (log least squares of the road's linear lift over our lamps-off
## frame, 7.5-35 m, Legion): the range x FIELD_REACH_K, the falloff exponent x FIELD_FALLOFF_K, the energy x
## FIELD_ENERGY_K. Head lamps only (the rear lamps keep the data's curve); the SpotLight3D (vehicles, peds) unchanged.
const FIELD_REACH_K := 4.0 / 3.0
const FIELD_FALLOFF_K := 1.0 / 16.0
const FIELD_ENERGY_K := 1.65
## the low beam's top cutoff (deg over the lamp's height), INFERRED: the projector textures (vehiclelight_car_*) are
## low-beam patterns with a flat top edge, which the converter's radial fit (level / outer / p) does not keep; without
## it the reach lit the Harmony motel's walls white where the game's beam stays on the lot
const CUTOFF_DEG := 1.0
## (the overrides read once: update() asked the OS environment four times a frame per lamp)
static var _env_k := {}
static func field_k(dflt: float, env: String) -> float:
	if not _env_k.has(env):
		_env_k[env] = float(OS.get_environment(env)) if OS.has_environment(env) else NAN
	var v: float = _env_k[env]
	return dflt if is_nan(v) else v

var _lf_id := 0
var _lin := true
func _lf_key() -> int:
	if _lf_id == 0:
		_lf_id = get_instance_id() * 4
	return _lf_id

## The tail / brake lamps (lit with the head lights, and when braking: INFERRED x2 then) and the reversing lamps (in
## reverse) on the road behind: carcols tailLight / reversingLight (falloffMax 4 m, cone 45 / 90 deg, intensity 0.25 /
## 0.5 on "default"), on the head lamps' scale (no visualsettings multipliers for them).
func _submit_rear(lf: VehicleLightField, v: GtaVehicle, lights: bool) -> void:
	var scale := 0.028 * PI / 4.0 * 0.45 * 1.2
	var pre := 1.0
	if _lights != null and is_instance_valid(_lights):
		scale = float(_lights.get("ENERGY_SCALE")) * float(_lights.get("VOL_K"))
		var env: Variant = _lights.get("env")
		if env != null and is_instance_valid(env):
			pre = float((env as Object).get("pre_exposure"))
	# (the model's lamp state: GtaVehicle._process sets it for driven cars, the traffic's rails for theirs)
	var braking := bool(v.model.get("_lamp_brake"))
	var reversing := bool(v.model.get("_lamp_rev"))
	var mx := v.model.global_transform
	var back := mx.basis.z.normalized()
	var rows := [[_tail, _tail_at, (1.0 if lights else 0.0) + (1.0 if braking else 0.0)], [_rev, _rev_at, 1.0 if reversing else 0.0]]
	for j in 2:
		var d: Dictionary = rows[j][0]
		var on: float = rows[j][2]
		if d.is_empty() or on <= 0.0:
			lf.withdraw(_lf_key() + 1 + j)
			continue
		var c: Array = d.get("color", [1.0, 0.0, 0.0])
		var e := float(d.get("intensity", 0.25)) * on * scale * pre
		var lc := Color(float(c[0]), float(c[1]), float(c[2]))
		lf.submit(_lf_key() + 1 + j, mx * (rows[j][1] as Vector3), back, Color(lc.r * e, lc.g * e, lc.b * e),
			float(d.get("falloffMax", 4.0)), cos(deg_to_rad(clampf(float(d.get("outerConeAngle", 90.0)), 1.0, 90.0))),
			cos(deg_to_rad(clampf(float(d.get("innerConeAngle", 45.0)), 0.0, 89.0))), 0.0, float(d.get("falloffExponent", 16.0)))

var _k := float(OS.get_environment("QC_HEADLIGHT_K")) if OS.has_environment("QC_HEADLIGHT_K") else 1.0
var _intensity := 1.0
var _level := 1.0

func _build(v: GtaVehicle) -> void:
	var t0 := Time.get_ticks_usec()
	_build_body(v)
	FrameProbe.add("hl.build", Time.get_ticks_usec() - t0)

func _build_body(v: GtaVehicle) -> void:
	var m := v.model
	var p := Vector3.ZERO
	var n := 0
	for b in ["headlight_l", "headlight_r"]:
		if m.bone_index(b) >= 0:
			p += m.bone_position(b)
			n += 1
	if n == 0:
		spot = null
		return
	p /= float(n)
	var h := head_light(v.model_name)
	var rng := float(h.get("falloffMax", 35.0)) * DIST_MULT * (PLAYER_DIST if player else 1.0)
	# (night lights round 2: exponentmult off the falloff: x3 left the player's beam 8 % of its light at 20 m, where the
	# game's lights the road to 20-35 m; INFERRED until a night-drive reference)
	var k := float(h.get("falloffExponent", 16.0)) * (PLAYER_EXP if player and _exp_on() else 1.0)
	_intensity = float(h.get("intensity", 1.0)) * INTENSITY_MULT * (PLAYER_INTENSITY if player else 1.0)
	var f := falloff_fit(rng, k)
	_fit = Vector2(f.x * _intensity, f.y)
	var outer := clampf(float(h.get("outerConeAngle", 60.0)) * CONE_OUTER_MOD, 1.0, 89.0)
	# (innerConeAngle is 0 on the cars: the cone shape comes from the texture fit below; ConeInnerAngleMod 1)
	spot = SpotLight3D.new()
	spot.name = "Headlight"
	spot.shadow_enabled = false
	var c: Array = h.get("color", [1.0, 1.0, 0.8])
	_lights = v.get_tree().get_first_node_in_group(&"quest_lights") if v.is_inside_tree() else null
	var lc := Color(float(c[0]), float(c[1]), float(c[2]))
	# (the colour taken as linear as the map's lights: QuestLights.LIGHT_COL_LINEAR)
	var lin := true
	if _lights != null and "LIGHT_COL_LINEAR" in _lights:
		lin = bool(_lights.get("LIGHT_COL_LINEAR"))
	_lin = lin
	spot.light_color = lc.linear_to_srgb() if lin else lc
	spot.light_specular = 0.5
	spot.spot_range = rng
	spot.spot_attenuation = _fit.y
	# the projector texture's beam as the spot's own cone (vehicle_lights.json beams: its level, edge and shape fitted
	# by the converter): Godot's light_projector gave no light at all on the Mobile renderer here (a plain white
	# projector too), so the texture is not bound
	var bm: Dictionary = beam(str(h.get("textureName", "")))
	_level = float(bm.get("level", BEAM_DEFAULT.level))
	_fit.x *= _level
	spot.spot_angle = clampf(float(bm.get("outer", BEAM_DEFAULT.outer)) * outer / 60.0, 1.0, 89.0)
	spot.spot_angle_attenuation = float(bm.get("p", BEAM_DEFAULT.p))
	# the projector's fall below the axis (vehicles round 10-26, the converter's beam_lobe: the road right ahead of the
	# bumper was the beam's brightest, "like it was coming from the ground"); QC_HL_LOBE overrides, 0 = off
	_lobe = field_k(float(bm.get("lobe", BEAM_DEFAULT.lobe)), "QC_HL_LOBE")
	_rng = rng
	_kexp = k
	_cos_out = cos(deg_to_rad(spot.spot_angle))
	_rim_p = maxf(spot.spot_angle_attenuation, 0.05)
	_tail = light_member(v.model_name, "tailLight")
	_rev = light_member(v.model_name, "reversingLight")
	_tail_at = _bones_mid(m, ["taillight_l", "taillight_r"], ["brakelight_l", "brakelight_r"])
	_rev_at = _bones_mid(m, ["reversinglight_l", "reversinglight_r"], ["taillight_l", "taillight_r"])
	if _tail_at == Vector3.INF:
		_tail = {}
	if _rev_at == Vector3.INF:
		_rev = {}
	m.add_child(spot)
	# (a SpotLight3D shines down its -Z: the vehicle's forward), dipped by car.headlights.angle
	spot.transform = Transform3D(Basis(Vector3.RIGHT, -deg_to_rad(DIP_DEG)), p + Vector3(0, 0, -0.1))

## The mean of the bones that exist (model space), the fallback set if none; INF: neither.
static func _bones_mid(m: GtaVehicleModel, names: Array, alt: Array) -> Vector3:
	for set in [names, alt]:
		var p := Vector3.ZERO
		var n := 0
		for b in set:
			if m.bone_index(b) >= 0:
				p += m.bone_position(b)
				n += 1
		if n > 0:
			return p / float(n)
	return Vector3.INF

## Takes (or gives back) a real spot slot; false when none is free.
func _reserve(on: bool) -> bool:
	if on == _reserved:
		return true
	if _lights == null or not is_instance_valid(_lights) or not ("reserved_spots" in _lights):
		_reserved = false
		return on   # (no map lights: nothing to share)
	if on:
		var cap := int(_lights.get("MAX_HEADLIGHT_SPOTS")) if "MAX_HEADLIGHT_SPOTS" in _lights else 1
		if not player and int(_lights.get("reserved_spots")) >= cap:
			return false
	_reserved = on
	_lights.set("reserved_spots", maxi(int(_lights.get("reserved_spots")) + (1 if on else -1), 0))
	if player and "player_headlight" in _lights:
		_lights.set("player_headlight", on)
	return true

## (own_skip) the player's lit vehicle on OWN_VEHICLE_LAYER: its meshes on VEHICLE_LAYER move over (checked again
## every 30 frames: a damage swap or a new part comes in on VEHICLE_LAYER), the previous vehicle's go back; null: none.
func _own_layers(m: Node) -> void:
	if m != null and not is_instance_valid(m):
		m = null
	if m != _own_model:
		if _own_model != null and is_instance_valid(_own_model):
			for gi in _own_model.find_children("*", "GeometryInstance3D", true, false):
				if (gi as GeometryInstance3D).layers == OWN_VEHICLE_LAYER:
					(gi as GeometryInstance3D).layers = VEHICLE_LAYER
		_own_model = m
		_own_frame = -1000
	if m == null:
		return
	var f := Engine.get_process_frames()
	if f - _own_frame < 30:
		return
	_own_frame = f
	for gi in m.find_children("*", "GeometryInstance3D", true, false):
		if (gi as GeometryInstance3D).layers == VEHICLE_LAYER:
			(gi as GeometryInstance3D).layers = OWN_VEHICLE_LAYER

func _detach() -> void:
	_own_layers(null)
	_reserve(false)
	_note_lit(false)
	if _lf_id != 0 and VehicleLightField._inst != null and is_instance_valid(VehicleLightField._inst):
		for j in 3:
			VehicleLightField._inst.withdraw(_lf_id + j)
	if spot != null and is_instance_valid(spot):
		spot.queue_free()
	spot = null
	vehicle = null
