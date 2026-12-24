class_name VehicleDamage
extends Node
## A vehicle's damage states beyond the dents (combat round 4: bullets, explosions), with the vehicle's own
## vfxvehicleinfo effects (gamedata/ptfx/vehicle_fx.json, PtfxVehicle.info_for):
##   collisions    GtaVehicle._impact (vehicle damage round): the body, the engine by its nearness, the petrol tank
##   stalls        below STALL_BELOW the running engine cuts out now and then (GtaVehicle.stalled) and restarts;
##                 below ENGINE_WEAK_BELOW (GtaVehicle) it loses power; at 0 and below it is dead and burns
##   engine smoke  engineDamagePtFxPanelShutName (veh_panel_shut_car) on the engine bone below SMOKE_BELOW engine
##                 health, its "damage" evolution 0 -> 1 from SMOKE_BELOW down to 0, "fire" 1 while the engine burns,
##                 "speed" from engineDamagePtFxSpeedEvoMin..Max
##   engine fire   at 0 and below (the public native docs of GET_VEHICLE_ENGINE_HEALTH: 1000 new, 300 smoking and
##                 losing power, 0 and below on fire "and health rapidly declines", -4000 destroyed): the health
##                 falls BURN_RATE per second (INFERRED) to ENGINE_DESTROYED, then the vehicle explodes
##   petrol tank   (vehicles with a petroltank bone) leakPtFxPetrolName below LEAK_BELOW, petrolTankFirePtFxName at
##                 0 and below, the explosion PETROL_FIRE_S later (INFERRED)
##   explosion     EXP_TAG_CAR / _BIKE / _TRUCK ... (explosion.ymt via CombatExplosion: the effects, the damage round
##                 it, the sound, nearby vehicles), the vehicle thrown up EXPLOSION_LIFT m/s with a tumble (INFERRED),
##                 wreckedFirePtFxName and wreckedFire2PtFxName for their durations (fading by their "fade"
##                 evolution over the last FIRE_FADE_S), every window out, the engine dead, burnt (the paint shader's
##                 burnt term: INFERRED colour)
##   tyres         wheelBurstPtFxName at the wheel; the tyre down on its rim (RIM_K of its radius: INFERRED, drawn
##                 squashed by the same) with BURST_GRIP of its grip (INFERRED)
## The node is made on the vehicle's first damage (VehicleDamage.of) and processes only while a state is live.

const SMOKE_BELOW := 400.0
const ENGINE_DESTROYED := -4000.0
const BURN_RATE := 330.0          ## engine health per second while burning: 0 -> -4000 in ~12 s (INFERRED)
const LEAK_BELOW := 700.0
const PETROL_FIRE_S := 4.0
const EXPLOSION_LIFT := 6.0
const RIM_K := 0.72
const BURST_GRIP := 0.45
const FIRE_FADE_S := 5.0
## stalls (vehicle damage round, INFERRED: GTA's engine sputters and cuts out when nearly dead): below STALL_BELOW,
## under throttle, STALL_RATE per second at 0 health (scaled by the damage), each STALL_MIN_S..STALL_MAX_S long
const STALL_BELOW := 200.0
const STALL_RATE := 0.5
const STALL_MIN_S := 0.6
const STALL_MAX_S := 1.6
const ENGINE_BONES := ["engine", "bonnet"]
const PETROL_BONES := ["petroltank", "petroltank_l", "petroltank_r"]

signal blew_up

var vehicle: GtaVehicle
var info: Dictionary = {}
var petrol_tank_health := 1000.0
var exploded := false
var burning := false
var _smoke := 0
var _leak := 0
var _tank_fire := 0
var _tank_t := 0.0
var _wreck: Array = []          ## [[handle, end time (s)]]
var _burst: Dictionary = {}     ## wheel index -> true
var _t := 0.0
var _stall_t := 0.0
var stalls := 0

static func of(v: GtaVehicle) -> VehicleDamage:
	var d := v.get_node_or_null("VehicleDamage") as VehicleDamage
	if d == null:
		d = VehicleDamage.new()
		d.name = "VehicleDamage"
		d.vehicle = v
		# its own clock whatever the car's: traffic turns processing off on driverless cars away from the player
		# (TrafficPopulation._car_cost), which froze a wreck's fires on (looped effects that never ended: a lasting
		# slowdown after a grenade, 10-18 playtest) and a burning car's countdown
		d.process_mode = Node.PROCESS_MODE_PAUSABLE
		var man: Dictionary = v.model.manifest if v.model != null else {}
		d.info = PtfxVehicle.info_for(str((man.get("vehicle", {}) as Dictionary).get("vfxInfoName", "VFXVEHICLEINFO_CAR_GENERIC")))
		v.add_child(d)
	return d

## Headset round 11-02: a car left on its roof. In the game a car lying upside down loses engine health until it
## smokes and catches fire, then burns down and explodes, the player's own included (seen in play; the user's ~15 s).
## The rule here (the timing INFERRED, no data or public number found): once the car has lain with its up axis below
## FLIP_UP_Y and moved slower than FLIP_SPEED for FLIP_SETTLE_S, its engine loses FLIP_DRAIN per second: from full
## health it smokes after ~1.8 s (SMOKE_BELOW), burns at ~3 s (0) and the burn (BURN_RATE, the engine's own rule)
## blows it up ~12 s later: ~16 s from landing. Righted before the fire (a push, a ramp), the drain stops and the damage
## stays; once burning it burns on, upright or not, as any engine fire. Cost: one dot product per car per step.
const FLIP_UP_Y := -0.3      ## the car's up axis . world up below this: on its roof (INFERRED: past ~107 deg of roll)
const FLIP_SPEED := 2.0      ## m/s: lying still, not tumbling
const FLIP_SETTLE_S := 1.0   ## s on its roof before the engine starts to go
const FLIP_DRAIN := 333.0    ## engine health per second on its roof: 1000 -> 0 in 3 s (INFERRED)

static func flipped_tick(v: GtaVehicle, dt: float) -> void:
	if v.engine_health <= 0.0 or not v.is_inside_tree():
		v.flipped_s = 0.0
		return
	if v.global_basis.y.y < FLIP_UP_Y and v.linear_velocity.length() < FLIP_SPEED:
		v.flipped_s += dt
		if v.flipped_s >= FLIP_SETTLE_S:
			VehicleDamage.of(v).damage_engine(FLIP_DRAIN * dt)
	else:
		v.flipped_s = 0.0

static func has_petrol_tank(v: GtaVehicle) -> bool:
	if _first_bone(v, PETROL_BONES) != "":
		return true
	# playtest 11-07 evening ("shot my car for minutes, it never blew up"): most cars have no petroltank bone (taxi,
	# tailgater, asea, police3), so their tank could never be hit, leak or burn. A car with fuel (handling
	# fPetrolTankVolume > 0) has its tank at petrol_point_of's fallback, low at the rear (INFERRED place).
	# QC_OLD_VEH_SHOT_DAMAGE=1: bones only, as before
	return not _old_shot_damage and v != null and v.hd != null and v.kind in ["car", "bike"] \
		and v.hd.f("fPetrolTankVolume", 0.0) > 0.0
static var _old_shot_damage := OS.get_environment("QC_OLD_VEH_SHOT_DAMAGE") == "1"

static func _first_bone(v: GtaVehicle, names: Array) -> String:
	for b in names:
		if v.model != null and v.model.bone_index(b) >= 0:
			return b
	return ""

## The engine's place (vehicle frame): its bone, else the bonnet's, else the front third's centre.
func engine_point() -> Vector3:
	return engine_point_of(vehicle)

static func engine_point_of(v: GtaVehicle) -> Vector3:
	var b := _first_bone(v, ENGINE_BONES)
	if b != "":
		return v.model.bone_position(b)
	return Vector3(0.0, (v.hull_min.y + v.hull_max.y) * 0.5, v.hull_min.z * 0.7)

static func petrol_point_of(v: GtaVehicle) -> Vector3:
	var b := _first_bone(v, PETROL_BONES)
	return v.model.bone_position(b) if b != "" else Vector3(0.0, v.hull_min.y + 0.3, v.hull_max.z * 0.6)

## Where the engine's smoke and flames come out: over the engine at the bonnet's height (the bonnet panel's gaps:
## the engine bone sits low in the bay, under the body, and its smoke stayed hidden under the car). INFERRED place.
func engine_fx_point() -> Vector3:
	var e := engine_point()
	if vehicle.model.bone_index("bonnet") >= 0:
		e.y = maxf(e.y, vehicle.model.bone_position("bonnet").y)
	else:
		e.y = maxf(e.y, lerpf(vehicle.hull_min.y, vehicle.hull_max.y, 0.6))
	return e

func petrol_point() -> Vector3:
	var b := _first_bone(vehicle, PETROL_BONES)
	return vehicle.model.bone_position(b) if b != "" else Vector3(0.0, vehicle.hull_min.y + 0.3, vehicle.hull_max.z * 0.6)

## Damage to the engine (health points; the callers apply the handling's multipliers).
func damage_engine(amount: float) -> void:
	if exploded:
		return
	vehicle.engine_health = maxf(vehicle.engine_health - amount, ENGINE_DESTROYED)
	set_process(true)

func damage_petrol_tank(amount: float) -> void:
	if exploded or not has_petrol_tank(vehicle):
		return
	petrol_tank_health = maxf(petrol_tank_health - amount, -1000.0)
	set_process(true)

## An explosion's damage (CombatExplosion: its damage at this distance); `close` (within half its radius): the
## vehicle goes up too (the game's chain of exploding cars; INFERRED threshold).
func explosion_hit(dmg: float, close: bool) -> void:
	if exploded or not is_instance_valid(vehicle) or vehicle.is_queued_for_deletion():
		return
	if close:
		explode.call_deferred()
		return
	var m := vehicle.hd.f("fWeaponDamageMult", 1.0)
	vehicle.body_health = maxf(vehicle.body_health - dmg * m, 0.0)
	damage_engine(dmg * m * vehicle.hd.f("fEngineDamageMult", 1.0))
	damage_petrol_tank(dmg * m)

## A tyre down to its rim (false: already burst / no such wheel).
func burst_tyre(i: int) -> bool:
	if _burst.has(i) or i < 0 or i >= vehicle.wheels.size():
		return false
	if vehicle.hd != null and vehicle.hd.has_mf(VehicleHandling.MF_NO_WHEEL_BURST):
		return false   # (strModelFlags NO_WHEEL_BURST: run-flat tyres)
	_burst[i] = true
	var w: Dictionary = vehicle.wheels[i]
	w["radius"] = float(w["radius"]) * RIM_K
	w["grip"] = float(w["grip"]) * BURST_GRIP
	vehicle.model.set_wheel_flat(i, RIM_K)
	var fx := str(info.get("wheelBurstPtFxName", ""))
	if fx != "" and vehicle.model.wheel_nodes.size() > i:
		var wn := vehicle.model.wheel_nodes[i]
		PtfxManager.of(vehicle).start("core", fx, wn.global_transform, 1.0, false, wn, Transform3D.IDENTITY)
	return true

func is_burst(i: int) -> bool:
	return _burst.has(i)

func _ready() -> void:
	set_process(true)

func _process(delta: float) -> void:
	_t += delta
	if not is_instance_valid(vehicle) or vehicle.is_queued_for_deletion() or vehicle.model == null:
		set_process(false)   # (combat round 6: a car freed / pooled mid-fire; nothing of it is touched again)
		return
	if exploded:
		_update_wreck()
		return
	var mgr := PtfxManager.of(vehicle)
	if not vehicle.is_visible_in_tree():
		# pooled / hidden by its owner: no smoke or fire left running on it
		for h in [_smoke, _leak, _tank_fire]:
			if h != 0:
				mgr.remove(h)
		_smoke = 0
		_leak = 0
		_tank_fire = 0
		set_process(false)
		return
	var eh := vehicle.engine_health
	# the engine: smoke below SMOKE_BELOW, on fire at 0 and below, burning down to destroyed
	if eh < SMOKE_BELOW and bool(info.get("engineDamagePtFxEnabled", true)):
		if _smoke == 0 or not mgr.exists(_smoke):
			var fx := str(info.get("engineDamagePtFxPanelShutName" if bool(info.get("engineDamagePtFxHasPanel", true)) else "engineDamagePtFxNoPanelName", ""))
			if fx != "" and not fx.begins_with("0x"):
				var o := Transform3D(Basis(), engine_fx_point())
				_smoke = mgr.start("core", fx, vehicle.model.global_transform * o, 1.0, true, vehicle.model, o)
		if _smoke != 0:
			var lo := float(info.get("engineDamagePtFxSpeedEvoMin", 0.0))
			var hi := float(info.get("engineDamagePtFxSpeedEvoMax", 10.0))
			mgr.set_evolution(_smoke, "damage", clampf(1.0 - eh / SMOKE_BELOW, 0.0, 1.0))
			mgr.set_evolution(_smoke, "fire", 1.0 if eh <= 0.0 else 0.0)
			mgr.set_evolution(_smoke, "speed", clampf((absf(vehicle.speed) - lo) / maxf(hi - lo, 0.01), 0.0, 1.0))
	# the stalls: a badly damaged engine cuts out under throttle and restarts (INFERRED rate and length)
	if eh > 0.0 and eh < STALL_BELOW:
		if vehicle.stalled:
			_stall_t -= delta
			if _stall_t <= 0.0:
				vehicle.stalled = false
		elif vehicle.engine_running() and vehicle.throttle > 0.1 and randf() < STALL_RATE * (1.0 - eh / STALL_BELOW) * delta:
			vehicle.stalled = true
			_stall_t = randf_range(STALL_MIN_S, STALL_MAX_S)
			stalls += 1
	else:
		vehicle.stalled = false
	if eh <= 0.0:
		burning = true
		vehicle.engine_health = eh - BURN_RATE * delta
		if vehicle.engine_health <= ENGINE_DESTROYED:
			explode()
			return
	# the petrol tank: a leak, then a fire, then the explosion
	if petrol_tank_health < LEAK_BELOW and _leak == 0 and bool(info.get("leakPtFxEnabled", true)):
		var o2 := Transform3D(Basis(), petrol_point())
		_leak = mgr.start("core", str(info.get("leakPtFxPetrolName", "veh_petrol_leak")), vehicle.model.global_transform * o2, 1.0, true, vehicle.model, o2)
	if petrol_tank_health <= 0.0:
		if _tank_fire == 0:
			var o3 := Transform3D(Basis(), petrol_point())
			_tank_fire = mgr.start("core", str(info.get("petrolTankFirePtFxName", "fire_petroltank_car")), vehicle.model.global_transform * o3, 1.0, true, vehicle.model, o3)
			_tank_t = 0.0
		_tank_t += delta
		if _tank_t >= PETROL_FIRE_S:
			explode()
			return
	if eh >= SMOKE_BELOW and petrol_tank_health >= LEAK_BELOW:
		vehicle.stalled = false
		set_process(false)

## The vehicle blows up (its explosion tag by type), once.
func explode() -> void:
	var t0 := Time.get_ticks_usec()
	_explode()
	FrameProbe.add("veh.explode", Time.get_ticks_usec() - t0)   # (perf round 11: named in the device's spike lines)

func _explode() -> void:
	if exploded or not is_instance_valid(vehicle) or vehicle.is_queued_for_deletion() or not vehicle.is_inside_tree() or vehicle.model == null:
		return
	exploded = true
	burning = false
	vehicle.engine_health = ENGINE_DESTROYED
	vehicle.body_health = 0.0
	var mgr := PtfxManager.of(vehicle)
	for h in [_smoke, _leak, _tank_fire]:
		if h != 0:
			mgr.stop(h)
	_smoke = 0
	_leak = 0
	_tank_fire = 0
	var tag := {"bike": "EXP_TAG_BIKE", "quadbike": "EXP_TAG_BIKE", "bicycle": "EXP_TAG_BIKE", "boat": "EXP_TAG_BOAT",
		"plane": "EXP_TAG_PLANE", "heli": "EXP_TAG_HELI"}.get(vehicle.kind, "EXP_TAG_CAR") as String
	if WeaponData.explosion(tag).is_empty():
		tag = "EXP_TAG_CAR"
	var at := vehicle.global_transform * ((vehicle.hull_min + vehicle.hull_max) * 0.5)
	var tp := Time.get_ticks_usec()
	CombatExplosion.explode(vehicle, tag, at, false, [vehicle.get_rid()])
	tp = Population._probe("veh.explode.blast", tp)   # (stability round 12: the parts of a car's explosion named)
	# thrown up and over (INFERRED); the body stays a physics body
	if not vehicle.freeze:
		vehicle.apply_central_impulse(Vector3.UP * EXPLOSION_LIFT * vehicle.mass)
		vehicle.apply_torque_impulse(vehicle.global_basis.x * vehicle.mass * 1.2)
	for b in ["windscreen", "windscreen_r", "window_lf", "window_rf", "window_lr", "window_rr", "window_lm", "window_rm"]:
		if vehicle.model.bone_index(b) >= 0 and vehicle.model.break_glass(b):
			vehicle.glass_broken.emit(vehicle.model.bone_position(b))
	tp = Population._probe("veh.explode.glass", tp)
	vehicle.model.set_burnt(1.0)
	tp = Population._probe("veh.explode.burnt", tp)
	vehicle.throttle = 0.0
	wreck_off(vehicle)
	tp = Population._probe("veh.explode.wreck_off", tp)
	killed = kill_occupants(vehicle)
	tp = Population._probe("veh.explode.occupants", tp)
	# the wrecked fires (their durations from the data)
	for k in [["wreckedFirePtFxEnabled", "wreckedFirePtFxName", "wreckedFirePtFxDurationMin", "wreckedFirePtFxDurationMax"],
			["wreckedFire2PtFxEnabled", "wreckedFire2PtFxName", "wreckedFire2PtFxDurationMin", "wreckedFire2PtFxDurationMax"],
			["wreckedFire3PtFxEnabled", "wreckedFire3PtFxName", "wreckedFire3PtFxDurationMin", "wreckedFire3PtFxDurationMax"]]:
		if not bool(info.get(k[0], false)):
			continue
		var o := Transform3D(Basis(), (vehicle.hull_min + vehicle.hull_max) * 0.5 if k[1] == "wreckedFirePtFxName" else engine_fx_point())
		var h2 := mgr.start("core", str(info.get(k[1], "")), vehicle.model.global_transform * o, 1.0, true, vehicle.model, o)
		if h2 != 0:
			_wreck.append([h2, _t + randf_range(float(info.get(k[2], 20.0)), float(info.get(k[3], 30.0)))])
	tp = Population._probe("veh.explode.fires", tp)
	blew_up.emit()
	Population._probe("veh.explode.signal", tp)
	set_process(true)

## Everyone inside dies with the vehicle (vehicles round 10-26, user: "a destroyed vehicle must kill everyone inside,
## the player included"; the game: an exploding vehicle kills its occupants, the player WASTED). The player at its
## controls (the scene's VehicleDriver seated in it): PlayerHealth takes the whole health and armour (WASTED through
## DeathFlow, which gets the player out first; the scripts' SET_ENTITY_INVINCIBLE still holds); its peds (an
## AmbientPed seated under the vehicle: a traffic driver, passengers) die as an explosion's victims (CombatDeath).
## Returns how many died. The blast itself (CombatExplosion) leaves the vehicle's own occupants out: they are inside it.
var killed := 0
## PlayerHealth.GROUP by value (see VehicleDriver.PLAYER_HEALTH_GROUP)
const PLAYER_HEALTH_GROUP := &"qc_player_health"

static func kill_occupants(v: GtaVehicle) -> int:
	var n := 0
	if v == null or not is_instance_valid(v) or not v.is_inside_tree():
		return 0
	var drv := v.get_tree().root.find_child("VehicleDriver", true, false)
	if drv != null and drv.get("current") == v:
		var ph := v.get_tree().get_first_node_in_group(PLAYER_HEALTH_GROUP)
		if ph != null and ph.has_method("damage"):
			ph.call("damage", float(ph.get("health")) + float(ph.get("armour")) + 200.0)
		n += 1
	for p in v.find_children("*", "AmbientPed", true, false):
		if not is_instance_valid(p) or (p as Node).get_meta("qc_dead", false):
			continue
		CombatDeath.kill(p as Node3D, Vector3.UP, "", "", true)
		n += 1
	if n > 0:
		print("[vehicle] %s destroyed: %d occupant(s) killed" % [v.model_name, n])
	return n

## A wreck is dark and silent (10-20 headset, 18:00: blown-up police cars kept their lamps and flashing sirens):
## every lamp off (GtaVehicle.lights refuses a wreck from now on, the traffic's dusk switch included), the sirens'
## lights hidden and their sound stopped (SirenLights, a "Sirens" child: scripts/combat), the controls released.
## The engine sound stops by itself (GtaVehicle.engine_running: the engine is dead).
static func wreck_off(v: GtaVehicle) -> void:
	v.lights = false
	if v.model != null:
		v.model.set_lights(false)
	v.throttle = 0.0
	v.steer = 0.0
	for c in v.get_children():
		if c is SirenLights:
			c.set("wailing", false)
			c.set("fast", false)
			c.set_process(false)
			(c as Node3D).visible = false

func _update_wreck() -> void:
	if _wreck.is_empty():
		set_process(false)
		return
	var mgr := PtfxManager.of(vehicle)
	var gone := not is_instance_valid(vehicle) or not vehicle.is_visible_in_tree()
	var i := 0
	while i < _wreck.size():
		var h := int(_wreck[i][0])
		var left := float(_wreck[i][1]) - _t
		if gone:
			mgr.remove(h)   # the wreck pooled / hidden: its fires go with it
			_wreck.remove_at(i)
			continue
		if left <= 0.0 or not mgr.exists(h):
			mgr.stop(h)
			_wreck.remove_at(i)
			continue
		mgr.set_evolution(h, "fade", clampf(1.0 - left / FIRE_FADE_S, 0.0, 1.0))
		i += 1
