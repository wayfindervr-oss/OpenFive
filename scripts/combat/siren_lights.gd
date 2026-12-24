class_name SirenLights
extends Node3D
## An emergency vehicle's sirens (combat round 2): the lights from its carcols siren settings and the sound from
## its car audio settings' siren sound set (converter/wanted_data.py -> wanted.json "sirens"; gta5/audio_weapons.py
## -> weapon_audio.json "sirens").
##
## Lights. Each of the settings' 20 siren items belongs to the vehicle bone siren<n> (n = item + 1; items whose
## bone the model lacks are skipped). An item flashes by its flashiness sequencer, a 32-bit pattern stepped at
## sequencerBpm x timeMultiplier beats a minute: bit (31 - beat mod 32) on = lit (INFERRED: most significant bit
## first), within a lit beat `multiples` flashes (INFERRED: on for the first half of each 1/multiples). The item's
## colour (ARGB) and corona (size, intensity) draw a camera-facing glow at the bone: one MultiMesh for all of a
## car's items (1 draw). Items with `light` set also feed one OmniLight3D per car (no shadow; range
## lightFalloffMax): its colour is the mean of the lit items' colours (VR / Quest budget: the game gives each
## item its own light).
## Vehicle effects round (11-05), from the same settings (FORMATS "Vehicle effects round (11-05)"):
## * Head / tail lamps (QC_OLD_SIREN_LAMPS=1: off): leftHeadLight / rightHeadLight / leftTailLight / rightTailLight
##   sequencers with their *Multiples, stepped as the items; a lit step shows the lamp at the brake lamp's strength
##   (tail) / the headlight's (head) of VehicleLamps, an unlit step leaves it dark (INFERRED), through
##   GtaVehicleModel.set_lamp_flash. Lamps with a 0 sequencer keep their own level.
## * Rotating items (rotate; QC_OLD_SIREN_ROTATE=1: drawn as flashers, as before): the beam turns about the car's up
##   axis from rotation.start (rad, 0 = ahead, + = to the left: INFERRED) at rotation.speed turns a beat (syncToBpm;
##   else turns a second), clockwise from above with direction set (INFERRED); on while the rotation sequencer's bit
##   is, and by the flash sequencer only when the item flashes (flash set); the corona shows by the beam's angle to
##   the camera, full inside lightInnerConeAngle, nothing past lightOuterConeAngle (half angles, INFERRED).
## * Spot light (QC_OLD_SIREN_SPOT=1: the omni light as before): when a lit light item is a spotLight item, the car's
##   one light is a SpotLight3D (no shadow; range lightFalloffMax, cone lightOuterConeAngle) along the first lit
##   such item's beam: a rotating item's turning beam, a flasher's flashiness.delta heading (INFERRED). Still one
##   unshadowed light per car: the spot and the omni are never on together.
## Sound: the set's "slow" loop (the wail) while `wailing`, "fast" (the yelp) with `fast` (INFERRED: which the
## game's AI picks when is code; units here wail on the way and yelp in the last FAST_M).

const DOC := "res://gamedata/weapons/wanted.json"
const VehicleLamps := preload("res://scripts/vehicles/vehicle_lamps.gd")
const CORONA_K := 0.35      ## FITTED placeholder: corona size (m) per the data's size; to fit on the police row
const GLOW_K := 0.04        ## FITTED placeholder: glow brightness per the data's corona intensity
const LIGHT_ENERGY := 2.0   ## FITTED placeholder

var settings: Dictionary = {}
var items: Array = []          ## [{seq, mult, color: Color, light: bool, pos: Vector3, size: float, glow: float,
							## rotate, rseq, rmult, rstart, rspeed, rdir, rsync, flash, spot, face: float}]
var wailing := false:
	set(v):
		if v != wailing:
			wailing = v
			_sound()
var fast := false:
	set(v):
		if v != fast:
			fast = v
			_sound()
var model_name := ""
var _t := 0.0
var _mm: MultiMesh
var _light: OmniLight3D
var _spot: SpotLight3D
var _voices: Array = []
var _car: Node3D
static var old_lamps := OS.get_environment("QC_OLD_SIREN_LAMPS") == "1"
static var old_rotate := OS.get_environment("QC_OLD_SIREN_ROTATE") == "1"
static var old_spot := OS.get_environment("QC_OLD_SIREN_SPOT") == "1"
## the head / tail lamp sequencers: [sequencer, multiples] for head left, head right, tail left, tail right
var lamp_seq: Array = []
var lamp_flash := Vector4.ZERO   ## the last levels pushed (tests, captures)
var glow_now := PackedFloat32Array()   ## each item's corona level this frame (tests, captures)

## Traffic sirens round (11-30): every SirenLights in the tree (the player's car, the dispatch's units, any vehicle a
## siren was fitted to), so the traffic can find the emergency vehicles whose siren is on without a tree search:
## TrafficPopulation._read_world reads the ones that are on (siren_on) once a frame on the main thread, before the
## traffic's step. Main thread only.
static var live: Array[SirenLights] = []

## The siren is on: its lights shown and its sound wailing (PlayerSiren.is_on's test), in the tree.
func siren_on() -> bool:
	return visible and wailing and is_inside_tree()

func _enter_tree() -> void:
	if not live.has(self):
		live.append(self)

static func settings_for(model: String) -> Dictionary:
	var d: Dictionary = Wanted.data().get("sirens", {}) if Wanted.exists() else {}
	return d.get(model.to_lower(), {})

## Sirens for a spawned GtaVehicle (child of it), or null when the model has no siren settings or bones.
static func fit(car: Node3D, model: String) -> SirenLights:
	var s := settings_for(model)
	var vm: Variant = car.get("model")
	if s.is_empty() or vm == null or vm.get("skeleton") == null:
		return null
	var sl := SirenLights.new()
	sl.name = "Sirens"
	sl.model_name = model.to_lower()
	sl.settings = s
	car.add_child(sl)
	sl._build(vm.get("skeleton") as Skeleton3D, car)
	return sl if not sl.items.is_empty() else null

static func _argb(v: Variant) -> Color:
	var c := int(v)
	return Color8((c >> 16) & 255, (c >> 8) & 255, c & 255, 255)

func _build(sk: Skeleton3D, car: Node3D) -> void:
	var list: Array = settings.get("sirens", [])
	var inv := car.global_transform.affine_inverse()
	for i in list.size():
		var it: Dictionary = list[i]
		var b := sk.find_bone("siren%d" % (i + 1))
		if b < 0:
			continue
		var fl: Dictionary = it.get("flashiness", {})
		var co: Dictionary = it.get("corona", {})
		var ro: Dictionary = it.get("rotation", {})
		items.append({"seq": int(fl.get("sequencer", 0)), "mult": maxi(1, int(fl.get("multiples", 1))),
			"color": _argb(it.get("color", 0xFFFFFFFF)), "light": bool(it.get("light", false)),
			"pos": inv * (sk.global_transform * sk.get_bone_global_pose(b).origin),
			"size": float(co.get("size", 1.0)) * CORONA_K, "glow": float(co.get("intensity", 1.0)) * GLOW_K,
			"rotate": bool(it.get("rotate", false)) and not old_rotate, "rseq": int(ro.get("sequencer", 0)),
			"rstart": float(ro.get("start", 0.0)), "rspeed": float(ro.get("speed", 0.0)),
			"rdir": bool(ro.get("direction", false)), "rsync": bool(ro.get("syncToBpm", true)),
			"flash": bool(it.get("flash", true)), "spot": bool(it.get("spotLight", false)),
			"face": float(fl.get("delta", 0.0))})
	_car = car
	if not old_lamps:
		for k in ["leftHeadLight", "rightHeadLight", "leftTailLight", "rightTailLight"]:
			var sq := int((settings.get(k, {}) as Dictionary).get("sequencer", 0))
			lamp_seq.append([sq, maxi(1, int(settings.get(k + "Multiples", 1)))])
	if items.is_empty():
		return
	_mm = MultiMesh.new()
	_mm.transform_format = MultiMesh.TRANSFORM_3D
	_mm.use_colors = true
	_mm.use_custom_data = true
	var q := QuadMesh.new()
	q.size = Vector2.ONE
	_mm.mesh = q
	_mm.instance_count = items.size()
	glow_now.resize(items.size())
	for i in items.size():
		_mm.set_instance_transform(i, Transform3D(Basis.from_scale(Vector3.ONE * float(items[i]["size"])), items[i]["pos"]))
		_mm.set_instance_color(i, items[i]["color"])
		_mm.set_instance_custom_data(i, Color(0, 0, 0, 0))
	var mi := MultiMeshInstance3D.new()
	mi.multimesh = _mm
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.material_override = _glow_material()
	mi.top_level = false
	add_child(mi)
	var any_light := false
	var any_spot := false
	for it in items:
		any_light = any_light or bool(it["light"])
		any_spot = any_spot or (bool(it["light"]) and bool(it["spot"]))
	if any_light:
		_light = OmniLight3D.new()
		_light.shadow_enabled = false
		_light.omni_range = float(settings.get("lightFalloffMax", 10.0))
		_light.light_energy = 0.0
		var c := Vector3.ZERO
		for it in items:
			c += it["pos"]
		_light.position = c / items.size()
		add_child(_light)
		if any_spot and not old_spot:
			_spot = SpotLight3D.new()
			_spot.shadow_enabled = false
			_spot.spot_range = float(settings.get("lightFalloffMax", 10.0))
			_spot.spot_angle = clampf(float(settings.get("lightOuterConeAngle", 70.0)), 1.0, 89.0)
			_spot.light_energy = 0.0
			_spot.position = _light.position
			_spot.visible = false
			add_child(_spot)

static var _mat: ShaderMaterial

static func _glow_material() -> ShaderMaterial:
	if _mat == null:
		var sh := Shader.new()
		sh.code = """shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, shadows_disabled;
varying vec4 v_col;
varying float v_on;
void vertex() {
	// camera-facing quad at the instance's position, scaled by the instance's basis
	float s = length(MODEL_MATRIX[0].xyz);
	vec3 centre = (MODEL_MATRIX * vec4(0.0, 0.0, 0.0, 1.0)).xyz;
	vec3 right = INV_VIEW_MATRIX[0].xyz;
	vec3 up = INV_VIEW_MATRIX[1].xyz;
	vec3 world = centre + (right * VERTEX.x + up * VERTEX.y) * s;
	POSITION = PROJECTION_MATRIX * VIEW_MATRIX * vec4(world, 1.0);
	v_col = COLOR;
	v_on = INSTANCE_CUSTOM.a;
}
void fragment() {
	vec2 d = UV * 2.0 - 1.0;
	float r = clamp(1.0 - dot(d, d), 0.0, 1.0);
	ALBEDO = v_col.rgb * r * r * v_on;
	ALPHA = 1.0;
}
"""
		_mat = ShaderMaterial.new()
		_mat.shader = sh
	return _mat

func _beats(t: float) -> float:
	var bpm := float(settings.get("sequencerBpm", 200)) * float(settings.get("timeMultiplier", 1.0))
	return t * bpm / 60.0

## A 32-bit sequencer at beat `beat`: bit (31 - beat mod 32) on, `mult` flashes within a lit beat.
static func seq_on(seq: int, mult: int, beat: float) -> bool:
	var b := int(floor(beat)) % 32
	if ((seq >> (31 - b)) & 1) == 0:
		return false
	return fposmod(beat * mult, 1.0) < 0.5

## Lit or not for an item at time t (seconds).
func lit(i: int, t: float) -> bool:
	var beat := _beats(t)
	var it: Dictionary = items[i]
	if bool(it.get("rotate", false)):
		# a rotating item: on by its rotation sequencer (whole beats); by its flash sequencer only when it flashes
		if ((int(it["rseq"]) >> (31 - int(floor(beat)) % 32)) & 1) == 0:
			return false
		return not bool(it["flash"]) or seq_on(int(it["seq"]), int(it["mult"]), beat)
	return seq_on(int(it["seq"]), int(it["mult"]), beat)

## An item's beam heading at time t (rad about the car's up axis: 0 ahead, + to the left): a rotating item's turning
## beam, else its flashiness.delta.
func beam_angle(i: int, t: float) -> float:
	var it: Dictionary = items[i]
	if not bool(it.get("rotate", false)):
		return float(it.get("face", 0.0))
	var turns := float(it["rspeed"]) * (_beats(t) if bool(it["rsync"]) else t)
	return float(it["rstart"]) + (-1.0 if bool(it["rdir"]) else 1.0) * TAU * turns

## A heading's direction in the car's frame (Godot: -Z ahead, +X right, +Y up).
static func beam_dir(angle: float) -> Vector3:
	return Vector3(-sin(angle), 0.0, -cos(angle))

## How much of a beam's corona shows towards a direction (car frame, flattened): full inside the inner cone, none
## past the outer (half angles, degrees).
static func beam_factor(beam: Vector3, to_cam: Vector3, inner_deg: float, outer_deg: float) -> float:
	var f := Vector3(to_cam.x, 0.0, to_cam.z)
	if f.length_squared() < 1e-6:
		return 1.0
	var d := beam.dot(f.normalized())
	var ci := cos(deg_to_rad(clampf(inner_deg, 0.0, 179.0)))
	var co := cos(deg_to_rad(clampf(outer_deg, inner_deg + 0.5, 179.5)))
	return clampf((d - co) / maxf(ci - co, 1e-4), 0.0, 1.0)

## The head / tail lamp levels at time t (head left, head right, tail left, tail right): a lit step at the headlight's
## / the brake lamp's VehicleLamps strength for the time of day (night: the car's lights on), an unlit step -1 (the
## lamp dark, INFERRED: the sequencer runs the lamp alone), 0 for a lamp without a sequencer (its own level).
func lamp_levels(t: float, night: bool) -> Vector4:
	if lamp_seq.size() < 4:
		return Vector4.ZERO
	var beat := _beats(t)
	var n := 1 if night else 0
	var head: float = VehicleLamps.HEAD[n] / VehicleLamps.UNIT
	var tail: float = VehicleLamps.BRAKE[n] / VehicleLamps.UNIT
	var v := Vector4.ZERO
	for k in 4:
		var sq: Array = lamp_seq[k]
		if int(sq[0]) != 0:
			v[k] = (head if k < 2 else tail) if seq_on(int(sq[0]), int(sq[1]), beat) else -1.0
	return v

func _process(delta: float) -> void:
	if _mm == null:
		return
	_t += delta
	var col := Vector3.ZERO
	var n := 0
	var cam := get_viewport().get_camera_3d() if is_inside_tree() else null
	var to_cam_base := Vector3.ZERO
	var car_basis := Basis.IDENTITY
	if cam != null and _car != null:
		car_basis = _car.global_basis.orthonormalized()
		to_cam_base = cam.global_position - _car.global_position
	var inner := float(settings.get("lightInnerConeAngle", 10.0))
	var outer := float(settings.get("lightOuterConeAngle", 70.0))
	var spot_on := false
	var spot_dir := Vector3.ZERO
	for i in items.size():
		var it: Dictionary = items[i]
		var on := lit(i, _t)
		var g := float(it["glow"]) if on else 0.0
		if on and bool(it.get("rotate", false)) and cam != null:
			var to_cam: Vector3 = car_basis.inverse() * (to_cam_base - car_basis * (it["pos"] as Vector3))
			g *= beam_factor(beam_dir(beam_angle(i, _t)), to_cam, inner, outer)
		_mm.set_instance_custom_data(i, Color(0, 0, 0, g))
		glow_now[i] = g
		if on and bool(it["light"]):
			var c: Color = it["color"]
			col += Vector3(c.r, c.g, c.b)
			n += 1
			if _spot != null and bool(it["spot"]) and not spot_on:
				spot_on = true
				spot_dir = beam_dir(beam_angle(i, _t))
	if _light != null:
		var use_spot := spot_on and _spot != null
		_light.light_energy = LIGHT_ENERGY if n > 0 and not use_spot else 0.0
		_light.visible = not use_spot
		if _spot != null:
			_spot.visible = use_spot
			_spot.light_energy = LIGHT_ENERGY if use_spot else 0.0
			if use_spot:
				_spot.basis = Basis.looking_at(spot_dir, Vector3.UP)
		if n > 0:
			col /= n
			_light.light_color = Color(col.x, col.y, col.z)
			if _spot != null:
				_spot.light_color = _light.light_color
	if not lamp_seq.is_empty() and _car != null:
		var vm: Variant = _car.get("model")
		if vm != null and is_instance_valid(vm) and vm.has_method("set_lamp_flash"):
			lamp_flash = lamp_levels(_t, bool(_car.get("lights")))
			vm.set_lamp_flash(lamp_flash)

## Lights off (a wreck: VehicleDamage.wreck_off stops the processing; the car gone): the lamps back to their own levels.
func _notification(what: int) -> void:
	if what == NOTIFICATION_DISABLED or what == NOTIFICATION_EXIT_TREE:
		_clear_lamps()

func _clear_lamps() -> void:
	lamp_flash = Vector4.ZERO
	if _car != null and is_instance_valid(_car):
		var vm: Variant = _car.get("model")
		if vm != null and is_instance_valid(vm) and vm.has_method("set_lamp_flash"):
			vm.set_lamp_flash(Vector4.ZERO)

func _sound() -> void:
	GtaSoundVoice.stop(_voices)
	if not wailing or not is_inside_tree():
		return
	_voices = WeaponAudio.play_siren(self, model_name, "fast" if fast else "slow")

func _exit_tree() -> void:
	live.erase(self)
	GtaSoundVoice.stop(_voices)
