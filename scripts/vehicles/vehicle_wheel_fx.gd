extends Node
## Vehicle effects round (11-05): skid marks and tyre smoke for every car and bike, from the game's own tables
## (gamedata/ptfx/wheel_fx.json, converter gta5/wheel_fx.py: wheelfx.dat, materials.dat, decals.dat, fxdecal.ytd) and
## the vehicle's vfxvehicleinfo record (gamedata/ptfx/vehicle_fx.json: wheelGenericPtFxSet / wheelGenericDecalSet,
## wheelSkidmarkRearOnly / SlipMult / PressureMult, wheelFrictionPtFxFricMult, wheelBurnoutPtFxFricMult / TempMult).
## FORMATS "Vehicle effects round (11-05)".
##
## One node under the root (like PtfxManager) runs every registered vehicle within reach; per frame its cost is
## bounded: MAX_CARS vehicles at most (nearest first), SKID_SEGMENTS pooled skid segments per decal texture in one
## MultiMesh each (2 draws at most), MAX_FRIC friction effects and MAX_BURN burnouts at once (PtfxManager, the game's
## own wheel_fric_* / wheel_burnout effects).
##
## Per wheel in contact (INFERRED quantities; the game's own are code):
## * slip (m/s): the contact patch's sideways speed, and along the wheel: a locked rear wheel's (handbrake) whole
##   speed, a spinning driven wheel's surface speed over the ground, the footbrake's BRAKE_LOCK_K share of the speed
##   past half pedal (our brakes have an ABS fit and never lock).
## * pressure: the wheel's load over its share of the weight (1 at rest).
## * skid mark: alpha = max((slip x SlipMult - SLIP min) / (max - min), (pressure x PressureMult - PRESSURE min) /
##   (max - min)), clamped 0..1 (wheelfx.dat SLIP / PRESSURE; -1 = none); the decal of the set (DECAL ID 1..3) on
##   the surface's VFX group (materials.dat FX GROUP of the collision row under the car, GtaSurfaces), its texture
##   cell and wrap length from decals.dat, tinted COL_TINT. Rear wheels only with wheelSkidmarkRearOnly.
## * friction smoke: friction = slip x FricMult; the set's FRICTION_FX while over FRIC_THRESH min, evolution
##   "friction" (friction - min) / (max - min); "speed" |v| / SPEED_EVO_MAX; "wet" the road's wetness; "spin" the
##   wheelspin share of the slip.
## * burnout: a driven wheel spinning: burn = spin slip x BurnoutFricMult in BURN_FRIC_EVO, with the tyre's
##   temperature (it rises by the slip a second over the skid threshold, cools by TEMP_COOL a second: INFERRED) x
##   BurnoutTempMult over BURN_TEMP_EVO min; evolutions "friction", "temp", "speed".
## Wet roads use the WET table (QuestWeather wetness over WET_MIN); burst tyres would use the BURST tables (no burst
## tyres in the engine yet). Switches: QC_OLD_SKIDMARKS=1 (no marks), QC_OLD_TYRE_SMOKE=1 (no smoke).
##
##   VehicleWheelFx.attach(vehicle)   # GtaVehicle, once spawned and in the tree (cars, bikes, quads)

const Surfaces := preload("res://scripts/audio/surfaces.gd")
const DOC := "res://gamedata/ptfx/wheel_fx.json"
## the delta pack (vehicle effects round 11-05): the json and the two tyre textures, until they are in the ptfx pack
const PACK_CANDIDATES := [
	"user://questcity_vfx1105.pck",
	"/sdcard/Android/data/com.questcity.game/files/questcity_vfx1105.pck",
]
const RANGE := 60.0            ## m from the camera: vehicles nearer get marks and smoke (INFERRED)
const SMOKE_RANGE := 45.0      ## m: wheel_fric_hard fades at 35 m (its fadeDist), wheel_burnout at 55
const MAX_CARS := 6            ## vehicles run a frame (the nearest)
const MAX_FRIC := 4            ## friction effects at once
const MAX_BURN := 2            ## burnouts at once
const SKID_SEGMENTS := 768     ## per decal texture (the pool: the oldest is reused)
const SEG_LEN := 0.35          ## m of track a segment (INFERRED)
const LIFT := 0.025            ## m above the road along its normal
const BRAKE_LOCK_K := 0.6      ## INFERRED: the footbrake's skid share of the speed at full pedal
const BURNOUT_SPIN := 12.0     ## INFERRED: m/s of tyre surface speed in a standing burnout at full throttle
const SPEED_EVO_MAX := 30.0    ## m/s: "speed" evolution 1 (INFERRED)
const TEMP_COOL := 0.35        ## a second (INFERRED)
const WET_MIN := 0.3
const MAT_TICK := 0.15
const SCAN_S := 0.2            ## s between choices of the nearest vehicles
const YAW_ARM := 2.5           ## m: the farthest wheel from the body's centre the cruise check allows for
const SMOKE_HOLD := 0.15       ## s an effect keeps running under its threshold (no flicker on the edge)

## tests: a VFX group instead of the surface grid's, a texture instead of the exported one
static var force_group := ""
static var texture_override: Texture2D
static var old_skids := OS.get_environment("QC_OLD_SKIDMARKS") == "1"
static var old_smoke := OS.get_environment("QC_OLD_TYRE_SMOKE") == "1"
static var _doc: Dictionary = {}
static var _doc_loaded := false
static var _instance: Node

var cars: Array = []                 ## [{car: WeakRef, ...state}]
var _layers: Dictionary = {}         ## texture name -> {mm: MultiMesh, mi: MultiMeshInstance3D, next: int, used: int}
var _fric_n := 0
var _burn_n := 0
var last_emit := {}                  ## the last segment written (tests: the headless MultiMesh reads back nothing)
var stats := {"segments": 0, "fric_started": 0, "burn_started": 0, "refused": 0, "us": 0, "us_max": 0, "cars": 0}

static func data() -> Dictionary:
	if not _doc_loaded:
		_doc_loaded = true
		if not FileAccess.file_exists(DOC):
			for p in PACK_CANDIDATES:
				if FileAccess.file_exists(p):
					print("[wheel_fx] mounted %s: %s" % [p, ProjectSettings.load_resource_pack(p, true)])
					break
		if FileAccess.file_exists(DOC):
			var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(DOC))
			if d is Dictionary:
				_doc = d
				if not old_skids:
					_warm_textures()
	return _doc
## (The tyre smoke's first start is warmed by pipeline_warmup.gd, behind the loading screen, on the main thread. The
## extra PtfxLibrary.warm queue this script added at the first vehicle's attach loaded effect textures on a worker
## mid-traffic-spawn; it is gone.)

static func of(n: Node) -> Node:
	if _instance != null and is_instance_valid(_instance):
		return _instance
	var tree: SceneTree = n.get_tree() if n != null and n.is_inside_tree() else Engine.get_main_loop() as SceneTree
	var root: Window = tree.root if tree != null else null
	var m: Node = root.get_node_or_null("VehicleWheelFx") if root != null else null
	if m == null:
		m = (load("res://scripts/vehicles/vehicle_wheel_fx.gd") as GDScript).new()
		m.name = "VehicleWheelFx"
		if root != null:
			root.add_child.call_deferred(m)
	_instance = m
	return m

## Registers a vehicle (cars, bikes, quads with wheels); false when there is nothing to do for it.
static func attach(v: Node3D) -> bool:
	if (old_skids and old_smoke) or v == null or data().is_empty():
		return false
	var wheels: Array = v.get("wheels") if v.get("wheels") is Array else []
	if wheels.is_empty():
		return false
	var model: Variant = v.get("model")
	if model == null:
		return false
	var man: Dictionary = model.get("manifest") if model.get("manifest") is Dictionary else {}
	var vi := String((man.get("vehicle", {}) as Dictionary).get("vfxInfoName", "VFXVEHICLEINFO_CAR_GENERIC"))
	var info := PtfxVehicle.info_for(vi)
	if info.is_empty():
		info = PtfxVehicle.info_for("VFXVEHICLEINFO_CAR_GENERIC")
	var m := of(v)
	m.call("_add", v, info, man)
	return true

func _add(v: Node3D, info: Dictionary, man: Dictionary) -> void:
	var ws: Array = []
	var wm: Dictionary = man.get("wheel_mesh", {})
	for w in (v.get("wheels") as Array):
		var width := 0.25
		for mw in man.get("wheels", []):
			if str(mw.get("bone", "")) == str(w["bone"]):
				width = float((wm.get(str(mw.get("mesh", "")), {}) as Dictionary).get("width", width))
		ws.append({"width": width, "trail": false, "last": Vector3.ZERO, "vlen": 0.0, "temp": 0.0, "fric_h": 0,
			"burn_h": 0, "fric_hold": 0.0, "burn_hold": 0.0, "alpha": 0.0, "sl": Vector2.ZERO, "driven": false,
			"quiet": true})
	var hd: Variant = v.get("hd")
	cars.append({"car": weakref(v), "info": info, "w": ws, "group": "", "mat_t": 0.0,
		"drive_front": float(hd.get("drive_front")) if hd != null else 0.0,
		"fx_set": clampi(int(info.get("wheelGenericPtFxSet", 1)), 1, 3) - 1,
		"decal_set": clampi(int(info.get("wheelGenericDecalSet", 1)), 1, 3) - 1})

## Main-thread round (11-10): the skid marks' shader and its first material were made at the first mark (the real
## drive's veh.wheel_fx frame of 59-93 ms on the desktop, 56 ms in the 11-09 play log: the shader's compile, which the
## material's uniform query waits for). They are made when this node enters the tree: at the first vehicle's attach,
## which is the traffic pool's first car, behind the loading screen. The marks' layers (a MultiMesh per decal texture)
## still come at their first mark, now without a compile. QC_OLD_SKID_WARM=1: at the first mark, as before.
static var OLD_SKID_WARM := OS.get_environment("QC_OLD_SKID_WARM") == "1"
static var _warm_mat: ShaderMaterial
static var warm_us := 0   ## (checks) the warm-up's main-thread time

func _ready() -> void:
	if OLD_SKID_WARM or old_skids or _shader != null:
		return
	var t0 := Time.get_ticks_usec()
	_shader = Shader.new()
	_shader.code = SHADER
	_warm_mat = ShaderMaterial.new()
	_warm_mat.shader = _shader
	_warm_mat.get_shader_parameter("tex")   # (the uniform query: the compile is paid here)
	warm_us = Time.get_ticks_usec() - t0
	FrameProbe.add("veh.wheel_fx.warm", warm_us)

var _near: Array = []     ## [[distance, state, car]] the nearest MAX_CARS, chosen every SCAN_S
var _scan_t := 0.0
var _wet := 0.0

func _process(delta: float) -> void:
	var t0 := Time.get_ticks_usec()
	var cam := get_viewport().get_camera_3d()
	if cam == null or cars.is_empty():
		return
	_scan_t -= delta
	if _scan_t <= 0.0:
		_scan_t = SCAN_S
		_scan(cam.global_position)
		_wet = _wetness()
	stats["us_scan"] = Time.get_ticks_usec() - t0
	for e in _near:
		var car: Node3D = (e[1]["car"] as WeakRef).get_ref()
		if car == null or not is_instance_valid(car) or not car.is_inside_tree() or bool(car.get("freeze")):
			_idle(e[1])
			continue
		_run(e[1], car, delta, float(e[0]), _wet)
	stats["cars"] = _near.size()
	var us := Time.get_ticks_usec() - t0
	stats["us"] = us
	stats["us_max"] = maxi(int(stats["us_max"]), us)
	FrameProbe.add("veh.wheel_fx", us)

## The nearest MAX_CARS within RANGE (the rest let their effects go); the dead dropped.
func _scan(cp: Vector3) -> void:
	var near: Array = []
	var i := 0
	while i < cars.size():
		var st: Dictionary = cars[i]
		var car: Node3D = (st["car"] as WeakRef).get_ref()
		if car == null or not is_instance_valid(car) or not car.is_inside_tree():
			_drop(st)
			cars.remove_at(i)
			continue
		i += 1
		var d := car.global_position.distance_to(cp)
		if d <= RANGE and car.is_visible_in_tree() and not bool(car.get("freeze")) and car.get("model") != null:
			near.append([d, st])
		else:
			_idle(st)
	near.sort_custom(func(a, b): return float(a[0]) < float(b[0]))
	for k in range(MAX_CARS, near.size()):
		_idle(near[k][1])
	near.resize(mini(near.size(), MAX_CARS))
	_near = near

func _wetness() -> float:
	var m := PtfxManager.of(self)
	var w: Variant = m.weather.get("wetness") if m != null and m.weather != null else null
	return float(w) if w != null else 0.0

static func _ramp(x: float, r: Array) -> float:
	var lo := float(r[0])
	var hi := float(r[1])
	if lo < 0.0 or hi <= lo:
		return 0.0
	return clampf((x - lo) / (hi - lo), 0.0, 1.0)

## The wheelfx row of a VFX group for the tyre's state ({} for none).
static func row(group: String, wet: bool, burst := false) -> Dictionary:
	var t: Dictionary = data().get("tables", {})
	var key := ("burst_wet" if wet else "burst") if burst else ("wet" if wet else "dry")
	var tb: Dictionary = t.get(key, {})
	return tb.get(group, tb.get("GENERIC", {}))

## The VFX group of a materials.dat row.
static func group_of(mat_row: int) -> String:
	var g: Array = data().get("material_groups", [])
	return str(g[mat_row]) if mat_row >= 0 and mat_row < g.size() else "GENERIC"

## Per-wheel slip (m/s) and its wheelspin part: [slip, spin].
static func wheel_slip(car: Node3D, w: Dictionary, driven: bool) -> Vector2:
	var rb := car as RigidBody3D
	return slip_of(rb.linear_velocity, rb.angular_velocity, car.global_position, car.global_basis, w, driven,
		bool(car.get("handbrake")), float(car.get("brake")), float(car.get("throttle")), float(car.get("speed")))

static func slip_of(lv: Vector3, av: Vector3, origin: Vector3, b: Basis, w: Dictionary, driven: bool, hb: bool, br: float,
		thr: float, spd: float) -> Vector2:
	var p: Vector3 = w["point"]
	var n: Vector3 = w["normal"]
	var wf := (-b.z).rotated(b.y, -float(w["steer"]))
	wf = (wf - n * wf.dot(n)).normalized()
	var wr := wf.cross(n).normalized()
	var vc: Vector3 = lv + av.cross(p - origin)
	var v_long := vc.dot(wf)
	var lat := absf(vc.dot(wr))
	var lon := 0.0
	var spin := 0.0
	if hb and not bool(w["front"]):
		lon = absf(v_long)
	else:
		if driven:
			spin = maxf(0.0, absf(float(w["omega"]) * float(w["radius"])) - absf(v_long))
			if thr >= 0.5 and br >= 0.5 and absf(spd) < 2.0:
				# a standing burnout (throttle and brake together, the game's controls): our brakes hold the wheels
				# still, so the spin is BURNOUT_SPIN x the throttle (INFERRED)
				spin = maxf(spin, BURNOUT_SPIN * thr)
			lon = spin
		if br > 0.5 and spd > 1.0:
			lon = maxf(lon, absf(v_long) * BRAKE_LOCK_K * clampf((br - 0.5) / 0.5, 0.0, 1.0))
	return Vector2(sqrt(lat * lat + lon * lon), spin)

## The car's row and what follows from it, again only when the surface or the wetness changes.
func _row_state(st: Dictionary, wet: bool) -> void:
	var key := str(st["group"]) + ("|w" if wet else "|d")
	if str(st.get("row_key", "")) == key:
		return
	st["row_key"] = key
	var info: Dictionary = st["info"]
	var r := row(str(st["group"]), wet)
	st["r"] = r
	if r.is_empty():
		return
	var decal_id := int((r.get("decal", [0, 0, 0]) as Array)[int(st["decal_set"])])
	st["dec"] = (data().get("decals", {}) as Dictionary).get(str(decal_id), {})
	var tint_a: Array = r.get("tint", [255, 255, 255])
	st["tint"] = Color8(int(tint_a[0]), int(tint_a[1]), int(tint_a[2]))
	# the least slip anything starts at (a wheel under it with nothing running is skipped: the cruise)
	var quiet := 1e9
	var sr: Array = r.get("slip", [-1, -1])
	var frt: Array = r.get("fric_thresh", [-1, -1])
	var slip_mult := float(info.get("wheelSkidmarkSlipMult", 1.0))
	var fric_mult := float(info.get("wheelFrictionPtFxFricMult", 1.0))
	if float(sr[0]) >= 0.0 and slip_mult > 0.0:
		quiet = minf(quiet, float(sr[0]) / slip_mult)
	if float(frt[0]) >= 0.0 and fric_mult > 0.0:
		quiet = minf(quiet, float(frt[0]) / fric_mult)
	st["quiet"] = quiet
	st["pressure_on"] = float((r.get("pressure", [-1, -1]) as Array)[0]) >= 0.0
	st["temp_lo"] = float((r.get("burn_temp_evo", [-1, -1]) as Array)[0])

func _run(st: Dictionary, car: Node3D, delta: float, dist: float, wetness: float) -> void:
	var info: Dictionary = st["info"]
	st["mat_t"] = float(st["mat_t"]) - delta
	if float(st["mat_t"]) <= 0.0 or str(st["group"]).is_empty():
		st["mat_t"] = MAT_TICK
		var p := car.global_position
		st["group"] = force_group if not force_group.is_empty() else group_of(Surfaces.row_near(Vector3(p.x, -p.z, p.y)))
	_row_state(st, wetness > WET_MIN)
	var r: Dictionary = st["r"]
	if r.is_empty():
		_idle(st)
		return
	var wheels: Array = car.get("wheels")
	var rb := car as RigidBody3D
	var lv := rb.linear_velocity
	var av := rb.angular_velocity
	var origin := car.global_position
	var basis := car.global_basis
	var hb := bool(car.get("handbrake"))
	var br := float(car.get("brake"))
	var thr := float(car.get("throttle"))
	var spd := float(car.get("speed"))
	# the wheels' travel (the spray's frame, fx_basis): ahead or astern by the car's speed, by its gear when standing
	var gear_dir := -1.0 if int(car.get("gear")) < 0 else 1.0
	var travel := signf(spd) if absf(spd) > 0.5 else gear_dir
	var quiet := float(st["quiet"])
	var pressure_on := bool(st["pressure_on"])
	var burn_temp_mult := float(info.get("wheelBurnoutPtFxTempMult", 1.0))
	var temp_lo := float(st["temp_lo"])
	var ws: Array = st["w"]
	if not bool(st.get("active", true)) and not hb and br <= 0.5 and not pressure_on:
		# the car-level cruise check (last frame every wheel was quiet): the body's sideways speed, its yaw over
		# YAW_ARM, the steered wheels' angle off the road, no tyre over its grip in the physics
		var est := absf(lv.dot(basis.x)) + absf(av.y) * YAW_ARM
		var sat := false
		for w in wheels:
			est = maxf(est, absf(float(w["steer"])) * absf(spd) + absf(lv.dot(basis.x)) + absf(av.y) * YAW_ARM)
			sat = sat or float(w["slip"]) > 0.0
		if est < quiet * 0.7 and not sat:
			return
	# (the cruise: every wheel in contact under the least slip that starts anything, nothing running)
	var any := false
	for wi in mini(wheels.size(), ws.size()):
		var w: Dictionary = wheels[wi]
		var s: Dictionary = ws[wi]
		if not bool(w["contact"]):
			s["trail"] = false
			if int(s["fric_h"]) != 0 or int(s["burn_h"]) != 0:
				_fx_off(s, delta, true)
			continue
		var front := bool(w["front"])
		var driven := (float(st["drive_front"]) > 0.0) if front else (float(st["drive_front"]) < 1.0)
		var sl := slip_of(lv, av, origin, basis, w, driven, hb, br, thr, spd)
		s["sl"] = sl
		s["driven"] = driven
		if sl.x < quiet and not pressure_on and not bool(s["trail"]) and int(s["fric_h"]) == 0 and int(s["burn_h"]) == 0:
			s["temp"] = maxf(0.0, float(s["temp"]) * (1.0 - TEMP_COOL * delta))
			s["quiet"] = float(s["temp"]) * burn_temp_mult <= temp_lo
		else:
			s["quiet"] = false
		any = any or not bool(s["quiet"])
	st["active"] = any
	if not any:
		return
	var static_load := float(rb.mass) * 9.81 / maxf(float(wheels.size()), 1.0)
	var rear_only := bool(info.get("wheelSkidmarkRearOnly", false))
	var slip_mult := float(info.get("wheelSkidmarkSlipMult", 1.0))
	var pres_mult := float(info.get("wheelSkidmarkPressureMult", 1.0))
	var fric_mult := float(info.get("wheelFrictionPtFxFricMult", 1.0))
	var burn_fric_mult := float(info.get("wheelBurnoutPtFxFricMult", 1.0))
	var speed := absf(spd)
	var dec: Dictionary = st["dec"]
	var tint: Color = st["tint"]
	for wi in mini(wheels.size(), ws.size()):
		var w: Dictionary = wheels[wi]
		var s: Dictionary = ws[wi]
		if not bool(w["contact"]) or bool(s.get("quiet", false)):
			continue
		var front := bool(w["front"])
		var driven := bool(s["driven"])
		var sl: Vector2 = s["sl"]
		var slip := sl.x
		# a spinning driven tyre throws against the drive (its gear), whatever the body creeps; else the car's travel
		var wtravel := gear_dir if sl.y > 0.5 else travel
		# skid marks
		var a := 0.0
		if not old_skids and not dec.is_empty() and not (rear_only and front):
			a = maxf(_ramp(slip * slip_mult, r.get("slip", [-1, -1])),
				_ramp(float(w["load"]) / maxf(static_load, 1.0) * pres_mult, r.get("pressure", [-1, -1])))
		_skid(s, w, a, dec, tint, car)
		# tyre temperature (INFERRED): heats by the slip past the skid threshold
		var slip_lo := float((r.get("slip", [3.0, 7.0]) as Array)[0])
		s["temp"] = maxf(0.0, float(s["temp"]) + maxf(slip - maxf(slip_lo, 0.0), 0.0) * delta - float(s["temp"]) * TEMP_COOL * delta)
		if old_smoke or dist > SMOKE_RANGE:
			_fx_off(s, delta, true)
			continue
		# friction smoke
		var fric := slip * fric_mult
		var fr: Array = r.get("fric_thresh", [-1, -1])
		var fx_names: Array = r.get("fric_fx", ["", "", ""])
		var fx := str(fx_names[int(st["fx_set"])])
		var want_fric := not fx.is_empty() and float(fr[0]) >= 0.0 and fric > float(fr[0])
		var evo := {"friction": _ramp(fric, fr), "speed": clampf(speed / SPEED_EVO_MAX, 0.0, 1.0), "wet": wetness,
			"spin": clampf(sl.y / maxf(slip, 0.01), 0.0, 1.0)}
		s["fric_h"] = _keep(s, "fric_h", "fric_hold", want_fric, fx, car, w, evo, delta, true, wtravel)
		# burnout
		var bn: Array = r.get("burnout_fx", ["", "", ""])
		var bfx := str(bn[int(st["fx_set"])])
		var burn := sl.y * burn_fric_mult
		var temp := float(s["temp"]) * burn_temp_mult
		var bf: Array = r.get("burn_fric_evo", [-1, -1])
		var bt: Array = r.get("burn_temp_evo", [-1, -1])
		var want_burn := driven and not bfx.is_empty() and float(bf[0]) >= 0.0 and burn > float(bf[0]) \
			and float(bt[0]) >= 0.0 and temp > float(bt[0])
		var bevo := {"friction": _ramp(burn, bf), "temp": _ramp(temp, bt), "speed": clampf(speed / SPEED_EVO_MAX, 0.0, 1.0),
			"bike": 1.0 if int(st["fx_set"]) == 1 else 0.0}
		s["burn_h"] = _keep(s, "burn_h", "burn_hold", want_burn, bfx, car, w, bevo, delta, false, wtravel)

## A wheel's effect handle kept, started (within the caps) or stopped.
## 11-07 playtest (dirt thrown ahead of the car, over the bonnet): the wheel effects throw along their own +Y (GTA
## effect space: wheel_fric_* / wheel_spin_* target domains move +Y by "speed" and "spin", 4-10 m/s), which is the
## Godot basis' -Z (PtfxInstance.GODOT). The effect had the car's basis, whose -Z is ahead: the spray went forward.
## Its +Y now points against the wheel's travel (`travel` +1 ahead, -1 astern; the steered wheel's heading), up along
## the road's normal: the spray goes out behind the tyre, as a tyre throws it. QC_OLD_WHEEL_FX_FRAME=1: the car's.
static var old_fx_frame := OS.get_environment("QC_OLD_WHEEL_FX_FRAME") == "1"
static func fx_basis(car_basis: Basis, w: Dictionary, travel: float) -> Basis:
	if old_fx_frame:
		return car_basis
	var up: Vector3 = (w.get("normal", car_basis.y) as Vector3).normalized()
	var wf := (-car_basis.z).rotated(car_basis.y, -float(w.get("steer", 0.0)))
	wf = (wf - up * wf.dot(up)).normalized()
	var z := wf * (1.0 if travel >= 0.0 else -1.0)   # -Z (the effect's +Y) = against the travel
	var x := up.cross(z).normalized()
	return Basis(x, up, x.cross(up).normalized())

func _keep(s: Dictionary, hk: String, holdk: String, want: bool, fx: String, car: Node3D, w: Dictionary, evo: Dictionary,
		delta: float, is_fric: bool, travel := 1.0) -> int:
	var h := int(s[hk])
	var m := PtfxManager.of(self)
	if h != 0 and not m.exists(h):
		h = 0
		_count(is_fric, -1)
	if want:
		s[holdk] = SMOKE_HOLD
	else:
		s[holdk] = float(s[holdk]) - delta
	if h == 0 and not want:
		return 0
	var model: Node3D = car.get("model")
	var off := model.global_transform.affine_inverse() * Transform3D(fx_basis(car.global_basis.orthonormalized(), w, travel), w["point"])
	if h == 0 and want:
		if (is_fric and _fric_n >= MAX_FRIC) or (not is_fric and _burn_n >= MAX_BURN):
			stats["refused"] += 1
			return 0
		var ts := Time.get_ticks_usec()
		h = m.start("", fx, model.global_transform * off, 1.0, true, model, off)
		FrameProbe.add("veh.wheel_fx.start", Time.get_ticks_usec() - ts)
		if h != 0:
			_count(is_fric, 1)
			stats["fric_started" if is_fric else "burn_started"] += 1
	if h == 0:
		return 0
	if float(s[holdk]) <= 0.0:
		m.stop(h)
		_count(is_fric, -1)
		return 0
	m.set_fx_offset(h, off)
	for k in evo:
		m.set_evolution(h, k, evo[k])
	return h

func _count(is_fric: bool, d: int) -> void:
	if is_fric:
		_fric_n = maxi(0, _fric_n + d)
	else:
		_burn_n = maxi(0, _burn_n + d)

func _fx_off(s: Dictionary, _delta: float, now: bool) -> void:
	if int(s["fric_h"]) == 0 and int(s["burn_h"]) == 0:
		return
	var m := PtfxManager.of(self)
	for pair in [["fric_h", true], ["burn_h", false]]:
		var h := int(s[pair[0]])
		if h != 0:
			if m.exists(h) and now:
				m.stop(h)
			_count(bool(pair[1]), -1)
			s[pair[0]] = 0

func _idle(st: Dictionary) -> void:
	for s in st["w"]:
		s["trail"] = false
		_fx_off(s, 0.0, true)

func _drop(st: Dictionary) -> void:
	_idle(st)

## One wheel's track: a segment from its last point once it has gone SEG_LEN with the mark on.
func _skid(s: Dictionary, w: Dictionary, a: float, dec: Dictionary, tint: Color, car: Node3D) -> void:
	if a <= 0.0:
		s["trail"] = false
		return
	var n: Vector3 = w["normal"]
	var p: Vector3 = (w["point"] as Vector3) + n * LIFT
	if not bool(s["trail"]):
		s["trail"] = true
		s["last"] = p
		s["alpha"] = a
		return
	var last: Vector3 = s["last"]
	var seg := p - last
	var l := seg.length()
	if l < SEG_LEN:
		return
	if l > SEG_LEN * 6.0:
		# (a jump: the car teleported or flew) a new track
		s["last"] = p
		return
	var side := seg.cross(n).normalized() * float(s["width"])
	var wrap := maxf(float(dec.get("wrap_length", 1.0)), 0.05)
	var col := Color(tint.r, tint.g, tint.b, (a + float(s["alpha"])) * 0.5)
	_emit(str(dec.get("diffuse", "")), int(dec.get("cols", 1)), int((dec.get("cell", [0, 0]) as Array)[0]),
		Transform3D(Basis(side, n, seg), last), col, float(s["vlen"]) / wrap, l / wrap)
	s["vlen"] = fposmod(float(s["vlen"]) + l, wrap * 64.0)
	s["last"] = p
	s["alpha"] = a

func _emit(tex: String, cols: int, cell: int, xf: Transform3D, col: Color, v0: float, dv: float) -> void:
	var lay := _layer(tex)
	if lay.is_empty():
		return
	var mm: MultiMesh = lay["mm"]
	var i := int(lay["next"])
	var cd := Color(v0, dv, float(cell), float(cols))
	mm.set_instance_transform(i, xf)
	mm.set_instance_color(i, col)
	mm.set_instance_custom_data(i, cd)
	last_emit = {"xf": xf, "col": col, "cd": cd, "tex": tex}
	lay["next"] = (i + 1) % SKID_SEGMENTS
	lay["used"] = mini(int(lay["used"]) + 1, SKID_SEGMENTS)
	mm.visible_instance_count = int(lay["used"])
	(lay["mi"] as Node3D).visible = true
	stats["segments"] += 1

static var _shader: Shader

func _layer(tex: String) -> Dictionary:
	if _layers.has(tex):
		return _layers[tex]
	var tl := Time.get_ticks_usec()
	var t := _texture(tex)
	FrameProbe.add("veh.wheel_fx.tex", Time.get_ticks_usec() - tl)
	if t == null:
		if not _tex_pending(tex):
			_layers[tex] = {}   # (no such texture: no marks of it; while it decodes on the worker, asked again)
		return {}
	if _shader == null:
		_shader = Shader.new()
		_shader.code = SHADER
	var mat := ShaderMaterial.new()
	mat.shader = _shader
	mat.set_shader_parameter("tex", t)
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.use_custom_data = true
	mm.mesh = _quad()
	mm.instance_count = SKID_SEGMENTS
	mm.visible_instance_count = 0
	mm.custom_aabb = AABB(Vector3(-1e5, -1e4, -1e5), Vector3(2e5, 2e4, 2e5))
	var mi := MultiMeshInstance3D.new()
	mi.name = "skid_" + tex
	mi.multimesh = mm
	mi.material_override = mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.visible = false
	add_child(mi)
	var lay := {"mm": mm, "mi": mi, "next": 0, "used": 0}
	_layers[tex] = lay
	FrameProbe.add("veh.wheel_fx.layer", Time.get_ticks_usec() - tl)
	return lay

## The tyre textures (raw PNGs in the ptfx folder / the delta pack) decode and get their mipmaps on a worker when the
## table loads (a 1024 x 256 decode + mipmaps is ~5-10 ms: a spike at the first mark otherwise); the main thread only
## uploads the image (ImageTexture), once.
static var _tex_lock := Mutex.new()
static var _tex_img: Dictionary = {}      ## name -> Image (worker results)
static var _tex_done: Dictionary = {}     ## name -> Texture2D
static var _tex_task := -1

static func _warm_textures() -> void:
	var names: Array = (_doc.get("textures", {}) as Dictionary).keys()
	if names.is_empty() or _tex_task >= 0:
		return
	# main-thread round 11-10: the imported ones (a load() of 6-7 ms at the first mark) are asked for on the loader's
	# threads now and taken when in (_texture). QC_OLD_SKID_WARM=1: loaded at the first mark, as before.
	if not OLD_SKID_WARM:
		for n in names:
			var ip := "res://gamedata/ptfx/tex/%s.png" % n
			if ResourceLoader.exists(ip) and not ResourceLoader.has_cached(ip):
				if LoaderWatch.request(ip) == OK:
					_tex_req[n] = true
	_tex_task = WorkerThreadPool.add_task(func():
		for n in names:
			var p := "res://gamedata/ptfx/tex/%s.png" % n
			if ResourceLoader.exists(p) or not FileAccess.file_exists(p):
				continue
			var img := Image.load_from_file(p)
			if img != null and not img.is_empty():
				img.generate_mipmaps()
				_tex_lock.lock()
				_tex_img[n] = img
				_tex_lock.unlock(), false, "wheel fx textures")

static var _tex_req: Dictionary = {}      ## name -> true: a threaded load asked for, not yet taken

static func _tex_pending(tex: String) -> bool:
	if _tex_req.has(tex):
		return true
	return _tex_task >= 0 and not WorkerThreadPool.is_task_completed(_tex_task) and texture_override == null \
		and ResourceLoader.exists("res://gamedata/ptfx/tex/%s.png" % tex) == false

static func _texture(tex: String) -> Texture2D:
	if texture_override != null:
		return texture_override
	if _tex_done.has(tex):
		return _tex_done[tex]
	var p := "res://gamedata/ptfx/tex/%s.png" % tex
	var t: Texture2D = null
	if _tex_req.has(tex):
		# (asked for at the table's load: still loading -> no mark this frame, asked again at the next)
		if LoaderWatch.poll(p) == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
			return null
		_tex_req.erase(tex)
		var rr := LoaderWatch.got(p)
		if rr is Texture2D:
			t = rr
	elif ResourceLoader.exists(p):
		var r := load(p)
		if r is Texture2D:
			t = r
	else:
		_tex_lock.lock()
		var img: Image = _tex_img.get(tex)
		_tex_lock.unlock()
		if img == null and (_tex_task < 0 or WorkerThreadPool.is_task_completed(_tex_task)) and FileAccess.file_exists(p):
			# (no worker result: the table came without the textures listed) decoded here
			img = Image.load_from_file(p)
			if img != null and not img.is_empty():
				img.generate_mipmaps()
		if img == null or img.is_empty():
			return null
		t = ImageTexture.create_from_image(img)
	if t != null:
		_tex_done[tex] = t
	return t

## A unit strip: x across (-0.5..0.5 of the instance's x column), z along (0..1 of its z column), facing +y.
static func _quad() -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var pts := [Vector3(-0.5, 0, 0), Vector3(0.5, 0, 0), Vector3(0.5, 0, 1), Vector3(-0.5, 0, 1)]
	var uvs := [Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1)]
	for k in [0, 2, 1, 0, 3, 2]:
		st.set_normal(Vector3.UP)
		st.set_uv(uvs[k])
		st.add_vertex(pts[k])
	return st.commit()

const SHADER := """shader_type spatial;
render_mode blend_mix, depth_draw_never, cull_disabled, specular_disabled, shadows_disabled;
// vehicle effects round (11-05): a skid segment (VehicleWheelFx): the decal's atlas cell across, its strip repeated
// along the track every wrap length; colour = the texture x the surface's COL_TINT, alpha = texture x the mark's
uniform sampler2D tex : source_color, filter_linear_mipmap, repeat_enable;
varying vec4 v_cd;
void vertex() {
	v_cd = INSTANCE_CUSTOM;
}
void fragment() {
	float u = (v_cd.z + clamp(UV.x, 0.02, 0.98)) / max(v_cd.w, 1.0);
	float v = v_cd.x + UV.y * v_cd.y;
	vec4 t = texture(tex, vec2(u, v));
	ALBEDO = t.rgb * COLOR.rgb;
	ALPHA = t.a * COLOR.a;
	ROUGHNESS = 0.9;
}
"""
