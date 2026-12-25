class_name GtaVehicleSfx
extends Node3D
## A vehicle's tyre, body and horn sounds from the game's data (child of a GtaVehicle, next to
## its EngineAudio). Reads the vehicle's state only (speed, wheels: contact, slip, travel
## speed; the `damaged` signal):
## * tyre roll: the surface under the wheels (GtaSurfaces) -> its CollisionMaterialSettings
##   fast tyre roll + detail tyre roll loops, level and pitch with the speed (INFERRED:
##   amplitude = speed / 25 m/s, capped 1; pitch 0.8 .. 1.2 over 0 .. 30 m/s);
## * skids: the surface's main skid loop with the wheels' longitudinal slip (GtaVehicle
##   wheel "slip", 0..1, driven wheels spinning or locked), side skid with the lateral slide
##   (the body's sideways speed over 2 .. 8 m/s; INFERRED);
## * suspension: CarAudioSettings suspension_up / suspension_down one-shots on wheel travel
##   speed above 0.6 m/s (INFERRED threshold), tyre bump of the surface on bigger hits;
## * impacts: GtaVehicle.damaged(point, speed): the body material's (CAR_METAL) hard impact at
##   the point, level with speed / 15 m/s (INFERRED);
## * horn: CarAudioSettings horn (the first of its SoundHashList), held while `horn` is true;
## * NPC road noise (traffic): CarAudioSettings npc_road_noise loop with the speed.
## Round 13 (the car's VehicleCollisionSettings, weapon_audio.json "vehicles": FORMATS "Audio round 13"):
## * crashes: the body material's (VehicleMaterialSettings) HardImpact at the impact speed over the
##   settings' CollisionMin..Max (0..25 m/s), the HighImpactSweetener above SweetenerImpactThreshold
##   (20 m/s), DeformationSound above DEFORM_MIN_V, SmallScrapeImpact for the light knocks
##   (1..IMPACT_LIGHT_V m/s); linear amplitude over the range (INFERRED: the curves are hashes we
##   have not decoded);
## * scrapes: SlowScrapeLoop with the body contacts' sliding speed (GtaVehicle.scrape_v) over
##   ScrapeMin..Max (1..20 m/s); a SmallScrapeImpact when a scrape starts;
## * glass: GLASS_SMASH when a window breaks (GtaVehicle.glass_broken);
## * the player car's road roar stays the recorded tyre roll layers: the roll's dat10 synth layers (road
##   noise, rendered at their defaults) were tried at -14 dB with the speed and put a +6..10 dB bump at
##   500 Hz and +10 dB at 50 Hz over the game in the drive rows (without them 400 Hz-12.5 kHz is within
##   +-3 dB at 20-31 m/s): left out, as in round 6;
## * wind: every CarAudioSettings wind_noise is the null sound (256 of 256 cars): the game has no
##   per-car wind. SPEED_WIND_MASTER (found by name: a twin loop of a resident/weather rumble at +1800
##   cents) is played for the player from WIND_FROM_MS, squared over to WIND_FULL_MS, at WIND_DB
##   (INFERRED use; a capture row is proposed).

const Voice := preload("res://scripts/audio/sound_voice.gd")
const Surfaces := preload("res://scripts/audio/surfaces.gd")
const MAT_TICK := 0.15
const IMPACT_LIGHT_V := 4.0     ## below: a knock (SmallScrapeImpact), above: the hard impact (INFERRED)
const DEFORM_MIN_V := 8.0       ## the body dents from here (GtaVehicle._impact's glass / lamp thresholds)
## FITTED (drive rows, 8-15 s at 20-31 m/s): the speed wind's level (0 dB: +15 dB at 125-500 Hz over
## the game; -16 dB: infernus 200 Hz -4 -> -1 dB, tailgater unchanged within 0.5 dB)
var WIND_DB := -16.0
const WIND_FROM_MS := 12.0
const WIND_FULL_MS := 45.0

var vehicle: Node3D = null
var model := ""
var npc := false
var horn := false
## (12-24) out of earshot (GtaEngineAudio.arbitrate): no loops, no work
var far := false
var _sounds: Dictionary = {}
var _veh: Dictionary = {}           ## world_audio.json vehicles[model]
var _car_sounds: Dictionary = {}    ## engines.json [model] sounds (suspension ...)
var _vs: Dictionary = {}            ## vehicle_sounds.json
var _mat: Dictionary = {}
var _mat_row := -1
var _mat_t := 0.0
var _loops: Dictionary = {}         ## role -> {hash, players}
var _horn: Array = []
var _rng := RandomNumberGenerator.new()
var _bump_t := 0.0
var _prev := Vector3.ZERO
var _have_prev := false
var _kin_speed := 0.0
var _col: Dictionary = {}           ## weapon_audio.json vehicles[model]: doors, collisions
var _scraping := false

func setup(v: Node3D, p_model: String, p_npc: bool) -> void:
	vehicle = v
	model = p_model
	npc = p_npc
	_sounds = Voice.table("world_sounds.json")
	_vs = Voice.table("vehicle_sounds.json")
	_veh = Voice.table("world_audio.json").get("vehicles", {}).get(p_model, {})
	_car_sounds = Voice.table("engines.json").get(p_model, {}).get("sounds", {})
	_rng.randomize()
	WeaponAudio.load_async()   # the collision / wind tables (weapon_audio.json) parse on a worker thread
	if not p_npc:
		# the player's tyres / roar / wind on the driver's seat line, as the engine (engine_granular seat_x)
		position.x = preload("res://scripts/audio/engine_granular.gd").seat_x(v)
	if v.has_signal("damaged") and not v.is_connected("damaged", _on_damaged):
		v.connect("damaged", _on_damaged)
	if v.has_signal("glass_broken") and not v.is_connected("glass_broken", _on_glass):
		v.connect("glass_broken", _on_glass)
	if OS.has_environment("QC_WIND_DB"):
		WIND_DB = float(OS.get_environment("QC_WIND_DB"))

static func godot_to_gta(p: Vector3) -> Vector3:
	return Vector3(p.x, -p.z, p.y)

func _loop(role: String, h: String, gain: float, pitch: float, table: Dictionary) -> void:
	var l: Dictionary = _loops.get(role, {})
	if gain <= 0.002 or h.is_empty():
		if not l.is_empty():
			Voice.stop(l["players"])
			_loops.erase(role)
		return
	if l.is_empty() or l["hash"] != h:
		if not l.is_empty():
			Voice.stop(l["players"])
		var ps: Array = Voice.play(table, h, self, self, true, -80.0, 3.0, _rng)
		# the tyre / road synth layers (dat10 ModularSynthSounds) read the wheel speed and load
		# through game variables we do not drive: rendered at their defaults they play flat out
		# (+12 LUFS on the drive rows), so the vehicle loops keep their recorded layers only
		# (NPC road noise is synths only - CarAudioSettings npc_road_noise: kept, its level the speed's)
		for p in ps.duplicate():
			if p.get_meta("synth", false) and role != "road":
				ps.erase(p)
				p.queue_free()
		if npc:
			for p in ps:
				(p as AudioStreamPlayer3D).unit_size = 15.0   # as the NPC engine (engine_granular NPC_UNIT)
		l = {"hash": h, "players": ps}
		_loops[role] = l
		if OS.has_environment("QC_DBG_SFX"):
			for p in l["players"]:
				print("sfx loop ", role, " ", h, " base ", p.get_meta("base_db", 0.0), " twin ", p.has_meta("twin"))
	Voice.drive(l["players"], gain, pitch)

func _process(delta: float) -> void:
	if vehicle == null or not is_instance_valid(vehicle):
		return
	if (far or bool(vehicle.get("resting"))) and not horn:
		# nothing rolls, slides or is heard: the loops go, and the material / wheel reads with them
		if not _loops.is_empty():
			for l in _loops.values():
				Voice.stop(l["players"])
			_loops.clear()
		if not _horn.is_empty():
			Voice.stop(_horn)
		_have_prev = false
		return
	var spd := absf(float(vehicle.get("speed")))
	var wheels: Array = vehicle.get("wheels") if "wheels" in vehicle else []
	var contact := false
	var slip := 0.0
	var tv := 0.0
	for w in wheels:
		if bool(w.get("contact", false)):
			contact = true
			slip = maxf(slip, float(w.get("slip", 0.0)))
			tv = maxf(tv, absf(float(w.get("travel_v", 0.0))))
	if bool(vehicle.get("freeze")):
		contact = true   # kinematic traffic on its rails: speed from the motion
		var p := vehicle.global_position
		if _have_prev and delta > 0.0:
			_kin_speed = lerpf(_kin_speed, p.distance_to(_prev) / delta, clampf(delta * 4.0, 0.0, 1.0))
		_prev = p
		_have_prev = true
		spd = _kin_speed
	_mat_t -= delta
	if _mat_t <= 0.0:
		_mat_t = MAT_TICK
		var row := Surfaces.row_at(godot_to_gta(vehicle.global_position))
		if row != _mat_row:
			_mat_row = row
			_mat = Surfaces.material(row)
	var on := contact and spd > 0.3
	var sp01 := clampf(spd / 25.0, 0.0, 1.0)
	var pitch := lerpf(0.8, 1.2, clampf(spd / 30.0, 0.0, 1.0))
	if npc:
		_loop("road", str(_veh.get("road_noise", "")), sp01 if on else 0.0, pitch, _sounds)
	else:
		_loop("roll_fast", str(_mat.get("tyre_roll_fast", "")), sp01 if on else 0.0, pitch, _sounds)
		_loop("roll_detail", str(_mat.get("tyre_roll_detail", "")), clampf(spd / 10.0, 0.0, 1.0) if on else 0.0, pitch, _sounds)
		var tables := WeaponAudio.is_ready()
		if tables and _col.is_empty():
			_col = WeaponAudio.vehicle(model)
			var roots: Array = (_col.get("collisions", {}) as Dictionary).values().filter(func(x: Variant) -> bool: return x is String)
			roots.append_array(((_col.get("collisions", {}) as Dictionary).get("material_sounds", {}) as Dictionary).values())
			roots.append_array([WeaponAudio.named("glass_smash"), WeaponAudio.named("speed_wind_master")])
			WeaponAudio.warm_sounds(roots)   # the crash / scrape / glass waves of the player's car, prefetched
		var wind := clampf((spd - WIND_FROM_MS) / (WIND_FULL_MS - WIND_FROM_MS), 0.0, 1.0) if tables else 0.0
		_loop("wind", WeaponAudio.named("speed_wind_master") if tables else "", wind * wind * db_to_linear(WIND_DB), lerpf(0.8, 1.2, wind),
			WeaponAudio.sounds() if tables else {})
		var body := vehicle as RigidBody3D
		var side := 0.0
		if body != null and not body.freeze:
			side = absf(body.linear_velocity.dot(body.global_basis.x))
		_loop("skid", str(_mat.get("skid", "")), clampf(slip, 0.0, 1.0) if contact else 0.0, 1.0, _sounds)
		if OS.has_environment("QC_DBG_SFX") and Engine.get_process_frames() % 60 == 0:
			print("sfx spd %.1f slip %.2f side %.2f" % [spd, slip, side])
		_loop("side_skid", str(_mat.get("side_skid", "")), clampf((side - 2.0) / 6.0, 0.0, 1.0) if contact else 0.0, 1.0, _sounds)
		_scrape_update()
		_bump_t -= delta
		if tv > 0.6 and _bump_t <= 0.0 and contact:
			_bump_t = 0.25
			Voice.play(_vs, str(_car_sounds.get("suspension_up" if _rng.randf() < 0.5 else "suspension_down", "")), self, self,
				false, linear_to_db(clampf(tv / 2.0, 0.1, 1.0)), 3.0, _rng)
			if tv > 1.5:
				Voice.play(_sounds, str(_mat.get("tyre_bump", "")), self, self, false, 0.0, 3.0, _rng)
	if horn and _horn.is_empty():
		_horn = Voice.play(_sounds, str(_veh.get("horn", "")), self, self, true, 0.0, 6.0, _rng)
	elif not horn and not _horn.is_empty():
		Voice.stop(_horn)

## A crash at the point (vehicle frame), by the impact speed: play_crash_at.
func _on_damaged(point: Vector3, speed: float) -> void:
	play_crash_at(self, model, (vehicle as Node3D).global_transform * point, speed)

func _on_glass(point: Vector3) -> void:
	WeaponAudio.play(self, WeaponAudio.named("glass_smash"), (vehicle as Node3D).global_transform * point, 0.0, 4.0, 120.0)

## The scrape loop with the body's sliding speed (GtaVehicle.scrape_v) over ScrapeMin..Max.
func _scrape_update() -> void:
	if _col.is_empty():
		return   # the tables are still loading (or the model has no collision settings)
	var c: Dictionary = _col.get("collisions", {})
	var sv := float(vehicle.get("scrape_v")) if "scrape_v" in vehicle else 0.0
	var r: Array = c.get("scrape", [1.0, 20.0])
	var g := clampf((sv - float(r[0])) / maxf(float(r[1]) - float(r[0]), 0.1), 0.0, 1.0)
	if g > 0.0 and not _scraping:
		WeaponAudio.play(self, str(c.get("small_scrape_impact", "")), self, linear_to_db(maxf(g, 0.3)), 4.0, 120.0)
	_scraping = g > 0.0
	_loop("scrape", str(c.get("slow_scrape_loop", "")), g, lerpf(0.9, 1.15, g), WeaponAudio.sounds())

## A vehicle's crash sounds (its VehicleCollisionSettings) at `at` for an impact of `v` m/s.
static func play_crash_at(parent: Node, p_model: String, at: Vector3, v: float, _unused := 0.0) -> void:
	var c: Dictionary = WeaponAudio.vehicle(p_model).get("collisions", {})
	if c.is_empty():
		# no settings exported for this model: the CAR_METAL material's hard impact (round 6)
		var body := Surfaces.material_named("CAR_METAL")
		Voice.play(Voice.table("world_sounds.json"), str(body.get("impact_hard", "")), parent, at, false,
			linear_to_db(clampf(v / 15.0, 0.2, 1.0)), 4.0)
		return
	var r: Array = c.get("collision", [0.0, 25.0])
	var amp := clampf((v - float(r[0])) / maxf(float(r[1]) - float(r[0]), 0.1), 0.05, 1.0)
	var ms: Dictionary = c.get("material_sounds", {})
	if v < IMPACT_LIGHT_V:
		WeaponAudio.play(parent, str(c.get("small_scrape_impact", "")), at, linear_to_db(maxf(amp, 0.2)), 4.0, 120.0)
	else:
		WeaponAudio.play(parent, str(ms.get("hard", "")), at, linear_to_db(amp), 4.0, 150.0)
	var thr := float(c.get("sweetener_threshold", 20.0))
	if v > thr:
		WeaponAudio.play(parent, str(c.get("sweetener", "")), at, linear_to_db(clampf((v - thr) / thr + 0.5, 0.5, 1.0)), 6.0, 200.0)
	if v > DEFORM_MIN_V:
		WeaponAudio.play(parent, str(c.get("deformation", "")), at, linear_to_db(clampf((v - DEFORM_MIN_V) / 17.0, 0.2, 1.0)), 4.0, 150.0)

## CarAudioSettings doors / boot / handbrake / jump land by role (tools: audio_render --sfx=door).
static func play_car_sound_at(parent: Node, p_model: String, role: String, at: Vector3) -> void:
	WeaponAudio.play(parent, str(WeaponAudio.vehicle(p_model).get(role, "")), at, 0.0, 3.0, 60.0)

## The scrape loop at `at` held for `seconds` at a sliding speed (tools: audio_render --sfx=scrape).
static func play_scrape_test(parent: Node, p_model: String, speed: float, seconds: float, at: Vector3) -> void:
	var c: Dictionary = WeaponAudio.vehicle(p_model).get("collisions", {})
	var r: Array = c.get("scrape", [1.0, 20.0])
	var g := clampf((speed - float(r[0])) / maxf(float(r[1]) - float(r[0]), 0.1), 0.0, 1.0)
	WeaponAudio.play(parent, str(c.get("small_scrape_impact", "")), at, linear_to_db(maxf(g, 0.3)), 4.0, 120.0)
	var ps := Voice.play(WeaponAudio.sounds(), str(c.get("slow_scrape_loop", "")), parent, at, true, -80.0, 4.0)
	Voice.drive(ps, g, lerpf(0.9, 1.15, g))
	parent.get_tree().create_timer(seconds).timeout.connect(func() -> void: Voice.stop(ps))
