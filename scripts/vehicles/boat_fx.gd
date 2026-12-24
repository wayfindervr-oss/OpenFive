extends Node
## Boats round 11-04 (headset 11-04, the user's video at 0:51: no wake at all behind the Seashark): a boat's water
## effects from its vfxvehicleinfo.ymt record (gamedata/ptfx/vehicle_fx.json; vehicles.meta vfxInfoName:
## VFXVEHICLEINFO_JETSKI_GENERIC, _BOAT_DINGHY, _BOAT_JETMAX, _BOAT_TROPIC, _BOAT_MARQUIS, _BOAT_GENERIC ...), played
## through the PtfxManager from the core list (water_boat_bow, water_jetski_bow1, water_boat_wash, water_boat_prop,
## water_jetski_prop, water_boat_rev, water_boat_entry2, water_boat_exit, water_boat_lod ...):
## * bow (boatBowPtFx*): looped at the bow on the waterline while the hull is in the water, within boatBowPtFxRange of
##   the camera; ForwardName under way, ReverseName going astern, ForwardMountedName (the effect drawn in the boat's
##   frame) on the boat the player drives; evolution "speed" over SpeedEvoMin..Max (m/s), "keel" 0 (KeelEvoMin / Max
##   20..200: no documented input; gap);
## * wash (boatWashPtFx*): looped at the hull's middle on the waterline (the Seashark's record has it off);
## * propeller (boatPropellerPtFx*): looped at the propeller bones (static_prop, static_prop2; the jet ski's impeller:
##   the stern's bottom) while they are under water, evolution "speed" over the wash's range;
## * entry / exit (boatEntryPtFx*, boatExitPtFx*): one shot at the hull's middle when it lands in the water after being
##   clear of it (a jump), "speed" from the fall speed, / when it leaves the water at speed;
## * low LOD wake (boatLowLodWakePtFx*): past RangeMin up to RangeMax from the camera the bow / wash / prop give way to
##   water_boat_lod at the stern.
## The records' field names that the vehicle fx export left unnamed (boatBowPtFxForwardName / ReverseName /
## ForwardMountedName / KeelEvoMin / Max, boatLowLodWakePtFx*) are added to converter gta5.ptfx_world; until the pack is
## re-exported their effect names come from BOW_NAMES (names only, the same values: converter run 11-04).
## Where the game places each effect on the hull is its code's: the points here are INFERRED from the effects' names
## (bow, wash, prop) and the hull's box. QC_BOAT_FX=0: none (as before).

const CHECK_S := 0.2
const BOW_NAMES := {
	"VFXVEHICLEINFO_JETSKI_GENERIC": ["water_jetski_bow1", "water_jetski_rev", "water_jetski_bow1_mounted"],
	"VFXVEHICLEINFO_BOAT_GENERIC": ["water_boat_bow", "water_boat_rev", "water_boat_dinghy_bow_mounted"],
	"VFXVEHICLEINFO_BOAT_DINGHY": ["water_boat_dinghy_bow", "water_boat_rev", "water_boat_dinghy_bow_mounted"],
	"VFXVEHICLEINFO_BOAT_JETMAX": ["water_boat_jetmax_bow", "water_boat_rev", "water_boat_dinghy_bow_mounted"],
	"VFXVEHICLEINFO_BOAT_TROPIC": ["water_boat_tropic_bow", "water_boat_rev", ""],
	"VFXVEHICLEINFO_BOAT_MARQUIS": ["water_boat_marques_bow", "water_boat_rev", ""],
}
const LOD_FALLBACK := {"boatLowLodWakePtFxEnabled": true, "boatLowLodWakePtFxRangeMin": 200.0, "boatLowLodWakePtFxRangeMax": 1500.0,
	"boatLowLodWakePtFxName": "water_boat_lod", "boatLowLodWakePtFxSpeedEvoMin": 0.0, "boatLowLodWakePtFxSpeedEvoMax": 10.0,
	"boatLowLodWakePtFxScale": 1.0}
const PROP_BONES := ["static_prop", "static_prop2", "prop_1", "prop_2"]
const MOVING := 0.5       ## m/s: under way (bow / wash on), INFERRED
const ENTRY_AIR_S := 0.3  ## s clear of the water before a landing splashes, INFERRED
const WET_MARGIN := 0.35   ## m: the hull bottom counts as in the water this far over it (a planing hull rides up), INFERRED

var vehicle: GtaVehicle
var info: Dictionary = {}
var info_name := ""
var mounted := false          ## the player drives it (VehicleDriver sets it): the bow's mounted variant
var _h := {}                  ## slot -> [handle, effect name]
var _check := 0.0
var _props: Array[Vector3] = []
var _air_t := 0.0
var _was_wet := true
var _vy := 0.0
var _prev_pos := Vector3(NAN, NAN, NAN)
var last := {}                ## for tests: slot -> effect playing

static func enabled() -> bool:
	return OS.get_environment("QC_BOAT_FX") != "0"

static func attach(v: GtaVehicle) -> Node:
	if v == null or v.model == null or v.kind != "boat" or not enabled():
		return null
	var man: Dictionary = v.model.manifest
	var vi := str((man.get("vehicle", {}) as Dictionary).get("vfxInfoName", "VFXVEHICLEINFO_BOAT_GENERIC"))
	var inf := PtfxVehicle.info_for(vi)
	if inf.is_empty():
		return null
	var n: Node = load("res://scripts/vehicles/boat_fx.gd").new()
	n.name = "BoatFx"
	n.vehicle = v
	n.info_name = vi
	n.info = record(vi, inf)
	v.add_child(n)
	return n

## The record with the bow / low-LOD names filled in where the export left them unnamed.
static func record(vi: String, inf: Dictionary) -> Dictionary:
	var r := inf.duplicate()
	var bow: Array = BOW_NAMES.get(vi, BOW_NAMES["VFXVEHICLEINFO_BOAT_GENERIC"])
	if not r.has("boatBowPtFxForwardName"):
		r["boatBowPtFxForwardName"] = bow[0]
		r["boatBowPtFxReverseName"] = bow[1]
		r["boatBowPtFxForwardMountedName"] = bow[2]
	for k in LOD_FALLBACK:
		if not r.has(k):
			r[k] = LOD_FALLBACK[k]
	for k in r:
		if str(k).ends_with("Name") and r[k] is String:
			r[k] = (r[k] as String).to_lower()
			if (r[k] as String).begins_with("0x0000000"):
				r[k] = ""
	return r

func _ready() -> void:
	for b in PROP_BONES:
		if vehicle.model.bone_index(b) >= 0:
			_props.append(vehicle.model.bone_position(b))
	if _props.is_empty():
		_props.append(Vector3(0.0, vehicle.hull_min.y, vehicle.hull_max.z))   # (the jet ski's impeller: the stern's bottom)

func _exit_tree() -> void:
	_stop_all()

func _notification(what: int) -> void:
	if what == NOTIFICATION_DISABLED:
		_stop_all()

func _stop_all() -> void:
	if _h.is_empty():
		return
	var m := PtfxManager.of(self)
	for k in _h:
		m.stop(int(_h[k][0]))
	_h.clear()
	last.clear()

func _stop(slot: String) -> void:
	if _h.has(slot):
		PtfxManager.of(self).stop(int(_h[slot][0]))
		_h.erase(slot)
		last.erase(slot)

## Looped effect `fx` in `slot` at `xf` (world; following the model with `local` when `follow`), scale `s`.
func _want(slot: String, fx: String, xf: Transform3D, s: float, follow: bool, local: Transform3D) -> int:
	if fx == "":
		_stop(slot)
		return 0
	if _h.has(slot) and str(_h[slot][1]) != fx:
		_stop(slot)
	var m := PtfxManager.of(self)
	if not _h.has(slot):
		var h := m.start("core", fx, xf, s, true, vehicle.model if follow else null, local)
		if h == 0:
			return 0
		_h[slot] = [h, fx]
		last[slot] = fx
	var hh := int(_h[slot][0])
	if not follow:
		m.set_fx_offset(hh, xf)
	return hh

func _evo(key: String, sp: float) -> float:
	var lo := float(info.get(key + "SpeedEvoMin", 0.0))
	var hi := float(info.get(key + "SpeedEvoMax", 20.0))
	return clampf((sp - lo) / maxf(hi - lo, 0.001), 0.0, 1.0)

## The hull's level frame on the water at the model point `p` (world): yaw only, on the surface.
func _on_water(p_model: Vector3, wh: float) -> Transform3D:
	var w := vehicle.model.global_transform * p_model
	var f := -vehicle.global_basis.z
	f.y = 0.0
	var yaw := atan2(-f.x, -f.z) if f.length_squared() > 1e-6 else 0.0
	return Transform3D(Basis(Vector3.UP, yaw), Vector3(w.x, wh, w.z))

func _process(delta: float) -> void:
	if vehicle == null or not is_instance_valid(vehicle) or vehicle.model == null or not vehicle.is_visible_in_tree():
		_stop_all()
		return
	var t0 := Time.get_ticks_usec()
	var mid := vehicle.global_transform * Vector3(0.0, vehicle.hull_min.y, 0.0)
	var wh := VehicleDynamics.water_height(vehicle, mid)
	var wet := mid.y < wh + WET_MARGIN
	var vel := vehicle.linear_velocity
	# (an ambient boat on rails is a frozen kinematic body: its speed from its motion, AmbientAirSea)
	if vehicle.freeze and delta > 0.0 and not is_nan(_prev_pos.x):
		vel = (vehicle.global_position - _prev_pos) / delta
	_prev_pos = vehicle.global_position
	var sp := vel.dot(-vehicle.global_basis.z)
	var cam := get_viewport().get_camera_3d() if is_inside_tree() else null
	var dist := cam.global_position.distance_to(vehicle.global_position) if cam != null else 0.0
	# entry / exit splashes (one shot)
	if wet and not _was_wet and _air_t >= ENTRY_AIR_S and bool(info.get("boatEntryPtFxEnabled", false)) and dist <= float(info.get("boatEntryPtFxRange", 150.0)):
		_shot("entry", str(info.get("boatEntryPtFxName", "")), _on_water(Vector3(0, 0, 0), wh), float(info.get("boatEntryPtFxScale", 1.0)), _evo("boatEntryPtFx", absf(_vy)))
	elif not wet and _was_wet and absf(sp) > MOVING * 4.0 and bool(info.get("boatExitPtFxEnabled", false)) and dist <= float(info.get("boatExitPtFxRange", 40.0)):
		_shot("exit", str(info.get("boatExitPtFxName", "")), _on_water(Vector3(0, 0, 0), wh), float(info.get("boatExitPtFxScale", 1.0)), _evo("boatExitPtFx", absf(sp)))
	_air_t = 0.0 if wet else _air_t + delta
	_was_wet = wet
	_vy = vel.y
	_check -= delta
	if _check <= 0.0:
		_check = CHECK_S
		_update_loops(wet, wh, sp, dist)
	# evolutions every frame
	var m := PtfxManager.of(self)
	for slot in _h:
		var k := "boatBowPtFx" if slot == "bow" else ("boatWashPtFx" if slot == "wash" else ("boatLowLodWakePtFx" if slot == "lod" else "boatWashPtFx"))
		m.set_evolution(int(_h[slot][0]), "speed", _evo(k, absf(sp)))
		if slot == "bow":
			m.set_evolution(int(_h[slot][0]), "keel", 0.0)
	if not mounted:
		# world-placed loops ride the water at the hull's points
		if _h.has("bow"):
			m.set_fx_offset(int(_h["bow"][0]), _on_water(_bow_point(), wh))
		if _h.has("wash"):
			m.set_fx_offset(int(_h["wash"][0]), _on_water(Vector3.ZERO, wh))
	if _h.has("lod"):
		m.set_fx_offset(int(_h["lod"][0]), _on_water(Vector3(0, 0, vehicle.hull_max.z), wh))
	FrameProbe.add("veh.boatfx", Time.get_ticks_usec() - t0)

func _bow_point() -> Vector3:
	return Vector3(0.0, 0.0, vehicle.hull_min.z * 0.85)

func _shot(slot: String, fx: String, xf: Transform3D, s: float, evo: float) -> void:
	if fx == "":
		return
	var m := PtfxManager.of(self)
	var h := m.start("core", fx.to_lower(), xf, s, false)
	if h != 0:
		m.set_evolution(h, "speed", evo)
		last[slot] = fx

func _update_loops(wet: bool, wh: float, sp: float, dist: float) -> void:
	var lod_on := bool(info.get("boatLowLodWakePtFxEnabled", false)) and dist > float(info.get("boatLowLodWakePtFxRangeMin", 200.0)) \
		and dist <= float(info.get("boatLowLodWakePtFxRangeMax", 1500.0))
	var moving := absf(sp) > MOVING
	# low LOD wake far off
	if lod_on and wet and moving:
		_want("lod", str(info.get("boatLowLodWakePtFxName", "")), _on_water(Vector3(0, 0, vehicle.hull_max.z), wh),
			float(info.get("boatLowLodWakePtFxScale", 1.0)), false, Transform3D())
	else:
		_stop("lod")
	# bow spray
	if wet and moving and not lod_on and bool(info.get("boatBowPtFxEnabled", false)) and dist <= float(info.get("boatBowPtFxRange", 300.0)):
		var name := str(info.get("boatBowPtFxReverseName", "")) if sp < 0.0 else str(info.get("boatBowPtFxForwardName", ""))
		var mnt := str(info.get("boatBowPtFxForwardMountedName", ""))
		var use_mounted := mounted and sp >= 0.0 and mnt != ""
		if use_mounted:
			name = mnt
		var local := Transform3D(Basis(), _bow_point() + Vector3(0, vehicle.hull_min.y * 0.0, 0))
		_want("bow", name, _on_water(_bow_point(), wh), float(info.get("boatBowPtFxScale", 1.0)), use_mounted, local)
	else:
		_stop("bow")
	# wash along the hull
	if wet and moving and not lod_on and bool(info.get("boatWashPtFxEnabled", false)) and dist <= float(info.get("boatWashPtFxRange", 150.0)):
		_want("wash", str(info.get("boatWashPtFxName", "")), _on_water(Vector3.ZERO, wh), float(info.get("boatWashPtFxScale", 1.0)), false, Transform3D())
	else:
		_stop("wash")
	# the propellers while under water and turning (the engine on)
	var prop_on := not lod_on and bool(info.get("boatPropellerPtFxEnabled", false)) and dist <= float(info.get("boatPropellerPtFxRange", 300.0)) \
		and vehicle.engine_running() and (absf(vehicle.throttle) > 0.05 or moving)
	for i in _props.size():
		var slot := "prop%d" % i
		var pw := vehicle.model.global_transform * _props[i]
		if prop_on and pw.y < wh:
			_want(slot, str(info.get("boatPropellerPtFxName", "")), Transform3D(vehicle.model.global_basis, pw),
				float(info.get("boatPropellerPtFxScale", 1.0)), true, Transform3D(Basis(), _props[i]))
		else:
			_stop(slot)
