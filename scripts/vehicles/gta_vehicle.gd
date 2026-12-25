class_name GtaVehicle
extends RigidBody3D
## A drivable GTA V vehicle: GtaVehicleModel (visuals from the player's files)
## on a rigid body with ray-cast suspension and tyre forces driven by the
## vehicle's handling.meta record (VehicleHandling; mappings and fitted
## constants in converter/FORMATS.md, "Vehicles: handling -> physics").
##
##   var car := GtaVehicle.new()
##   add_child(car)
##   car.spawn("tailgater")                 # gamedata/vehicles/tailgater
##   car.throttle = 1.0; car.steer = 0.3    # inputs: throttle, brake 0..1, steer -1..1 (+ right), handbrake
##
## Per wheel: a ray from the top of the suspension travel (bone + upper limit)
## down to the bottom (lower limit) + radius; spring from the lower limit,
## compression / rebound damping, anti-roll bars per axle, tyre forces at the
## contact (lateral at the roll-centre height), friction circle. Engine:
## automatic gearbox with the handling's gear count, clutch time from the
## clutch change rates, drive split by fDriveBiasFront. Bikes (CBikeHandlingData)
## are held up by a lean controller towards the lean of the turn (fMaxBankAngle).

signal gear_changed(gear: int)
## an impact damaged the vehicle (vehicle-frame point, impact speed m/s)
signal damaged(point: Vector3, speed: float)
## (audio hooks, GtaVehicleSfx) a window broke at this vehicle-frame point
signal glass_broken(point: Vector3)
## (audio hook) the fastest sliding speed (m/s) of the body's contacts this physics step: scrapes
var scrape_v := 0.0

var model: GtaVehicleModel
var hd: VehicleHandling
## (doors round 11-30) the open side doors' physics (a child node made when a door opens; QC_OLD_DOORS=1: none)
const VehicleDoorsScript := preload("res://scripts/vehicles/vehicle_doors.gd")
## whatever drives this vehicle (traffic, a script): VehicleDriver calls its
## player_took(vehicle) when the player gets in, so it lets go of the vehicle
var controller: Object = null
## every spawned vehicle is in this group (VehicleDriver finds them to get in)
const GROUP := "gta_vehicles"
var model_name := ""

# inputs
var throttle := 0.0
var brake := 0.0
var steer := 0.0
var handbrake := false
var lights := false:
	set(v):
		# a wreck's lamps stay off whoever asks (the traffic's dusk switch re-lit blown-up cars, 10-20 headset 18:00)
		lights = v and not wrecked()
		if model:
			model.set_lights(lights)

# state
var gear := 0                 ## -1 reverse, 0.. forward
var shift_t := 0.0
var steer_angle := 0.0        ## current front wheel angle (rad, + = right)
## the share of steer_angle the front tyres act on (cars: VehicleHandling.steer_tyre_k)
var steer_tyre_k := 1.0
var _r27_steer := _env_flag("QC_STEER_R27")
var _slip_vref := _env_f("QC_SLIP_VREF", VehicleHandling.SLIP_REF_SPEED)
var _roll_arm_k := _env_f("QC_ROLL_ARM_K", VehicleHandling.ROLL_ARM_K)
var _roll_rc_k := _env_f("QC_ROLL_RC_K", -1.0)
## see the rolling arm's cap in _physics_process (QC_OLD_ROLL=1: none, QC_ROLL_SAFETY overrides)
const ROLL_SAFETY := 1.25
var _old_roll := _env_flag("QC_OLD_ROLL")
var _roll_safety := _env_f("QC_ROLL_SAFETY", ROLL_SAFETY)
const FRONT_LIGHT := 0.25
var _old_launch := _env_flag("QC_OLD_LAUNCH")
## the footbrake's limit: this share of the tyre's peak grip (an implicit ABS: no wheel locks). Handling fit (10-20 drive
## logs: braking segments' drift 2.71 -> 2.31 m/s): 0.9 (0.8 until then). FITTED (braking
## round): 0.8 for cars (buffalo2 2.02 g straight, the game's 1.94-2.12; tailgater 2.07, infernus 1.83), 0.95 for
## bikes (as before). QC_BRAKE_GRIP overrides it.
const BRAKE_GRIP := 0.9
const BRAKE_GRIP_BIKE := 0.95
var _brake_grip := 0.95
## SET_VEHICLE_REDUCE_GRIP (the slidey-cars cheat): the tyres' grip share (natives_cheats.REDUCE_GRIP_SHARE); 1 normal
var grip_scale := 1.0
## Braking round (10-19 headset): the footbrake's longitudinal force pitches the body with BRAKE_PITCH_K of the
## physical arm (the centre of mass's height over the road). FITTED: the game's cars dive only -0.9 .. -1.6 deg at
## 1.8-2.1 g (bar/audio_ref/aud_veh_*_steer_hs_log.csv pitch on the brake rows); with the whole arm the tailgater
## (centre of mass 0.2 m forward) lifted its rear wheels at 1.9 g (-13 deg) and lost a third of its braking.
## QC_BRAKE_PITCH_K overrides it; QC_OLD_BRAKE=1 restores the whole arm.
## Vehicle weight round (11-07, playtest: "cars don't feel like they have weight"): 0.4 (0.2 before). The game's
## drive logs (bar/drive_logs, converter/vehicle_body_logs.py: 7 full-brake onsets, 1.1-2.5 g) settle at a median
## -0.76 deg of dive per g; at 0.2 ours dived -0.37 deg per g (tailgater: converter/vehicle_modes.py's pitch spring),
## half the game's. With 0.4 the tailgater's rear axle keeps ~60 % of its load at 1.9 g. QC_OLD_BRAKE_PITCH_R11=1: 0.2.
const BRAKE_PITCH_K := 0.4
const BRAKE_PITCH_K_R11 := 0.2
var _brake_pitch_k := _env_f("QC_BRAKE_PITCH_K", BRAKE_PITCH_K_R11 if _env_flag("QC_OLD_BRAKE_PITCH_R11") else BRAKE_PITCH_K)
## Vehicle weight round (11-07): the drive builds after the throttle goes down instead of in one tick. The game's
## drive logs (converter/vehicle_throttle_logs.py, full-throttle launches from rest: tornado3, sabregt, voltic) reach
## 63 % of their acceleration 0.10-0.39 s (median 0.23 s) and 90 % 0.55-0.61 s after the pedal, although the
## engine's logged throttle is instant; the brakes reach 63 % of their deceleration in 0.03 s (8 onsets: no lag, none
## added). The engine's throttle follows the pedal up with a time constant DRIVE_TAU / fDriveInertia (the GTAMods
## wiki: fDriveInertia "how fast an engine will rev"; the scale is INFERRED, 1.0 on most cars), and drops at once (lift
## off and shifts unchanged; after a shift the throttle is already open). Cars only. QC_OLD_DRIVE_LAG=1: instant;
## QC_DRIVE_TAU overrides the constant (FITTED to the three launches).
const DRIVE_TAU := 0.2
var _old_drive_lag := _env_flag("QC_OLD_DRIVE_LAG")
var _thr_eff := 0.0
## Vehicle weight round (11-07), an option (off: QC_LOAD_XFER=1, not measured yet): the brake's pitching arm
## (BRAKE_PITCH_K) and the lateral force's roll arm (fRollCentreHeight*, ROLL_ARM_K) are applied by raising the force's
## line of action, which takes part of the moment off the springs, and so off the tyres' loads: the weight transfer
## a real car's links carry (anti-dive, the roll centre's geometric transfer) never reached the tyre model. With the
## option the moment taken off each step goes to the tyres' loads in the next (front / rear for the longitudinal
## part, left / right per axle for the lateral), the body's motion unchanged. It changes the grip balance (the front
## gains under braking, the outer wheels in a turn), so it waits for the telemetry against the game's logs.
var _load_xfer := _env_flag("QC_LOAD_XFER")
var _xfer_front := 0.0   ## N to the front axle's tyres (from the rear's)
var _xfer_lat_f := 0.0   ## N to the front left tyre (from the right)
var _xfer_lat_r := 0.0

## (QC_LOAD_XFER) the share of the transferred loads one tyre takes (N).
static func xfer_share(front: bool, right: bool, to_front: float, to_left: float, n_front: int, n_rear: int) -> float:
	var s := to_front / float(maxi(n_front, 1)) if front else -to_front / float(maxi(n_rear, 1))
	var side := float(maxi((n_front if front else n_rear) / 2, 1))   # (wheels on one side of the axle group)
	return s + (-to_left if right else to_left) / side
var _old_brake := _env_flag("QC_OLD_BRAKE")
var _old_kerb := _env_flag("QC_OLD_KERB")
var _damp_vmax := _env_f("QC_DAMP_VMAX", 1.5)
const HULL_KERB_CLEAR := 0.22
var speed := 0.0              ## forward speed (m/s)
var rev_frac := 0.0
var wheels: Array[Dictionary] = []
var is_bike := false
## a struck traffic bike (TrafficKnock.knock_down): no balance controller, it falls over
var knocked_down := false
## car, bike, boat, sub, heli, plane, train (VehicleDynamics.kind_of)
var kind := "car"
const AIRCRAFT_STICK_TILT := 0.35   ## rad at full roll input (see _process)
var _has_bars := false        ## a handlebars bone (bikes, quads, the jet ski): turned with the steering
## aircraft / submarine inputs (-1..1): pitch (+ nose down), roll (+ right), dive (+ down)
var pitch_in := 0.0
var roll_in := 0.0
var dive_in := 0.0
## rotors / propellers: 0 (stopped) .. 1 (running); spins up with an occupant
var rotor_spin := 0.0
var rotor_angle := 0.0
var gear_down := true
## the class models' own state between steps (VehicleDynamics: a plane's angle of attack)
var air := {}
## the hull box (vehicle frame), for buoyancy sampling
var hull_min := Vector3.ZERO
var hull_max := Vector3.ZERO
## the buoyant hull's top for boats: the median height of the collision hull's
## points (the box top is the frame / radar arch: the dinghy floated 1.6 m
## too deep at fPercentSubmerged of the whole box)
var hull_buoy_top := NAN
## ... and its bottom: the 2nd percentile of the hull points' heights (FITTED: the 5th,
## the keel, sank the dinghy to its tubes; the minimum is the outboards' skegs or a
## sailboat's fin keel)
var hull_buoy_bottom := NAN
## someone is on / in the vehicle (VehicleDriver); a riderless bike at rest
## leans on its stand
var rider := false:
	set(v):
		if v == rider:
			return
		rider = v
		_apply_rider_mass()
## a seated bike rider: the rider's mass on the seat bone (ASSUMED 80 kg; the
## ped's own mass is not read) and, stopped, the lean onto the rider's put-down
## foot (degrees, towards the stand side; FITTED on veh_bagger_rider: fairing
## silhouette IoU 0.06 upright, 0.45 at -5, 0.48 at -7, 0.20 at -10; car-area
## error 39.6 -> 25.4). QC_RIDER_MASS / QC_RIDER_LEAN.
const RIDER_MASS := 80.0
const RIDER_LEAN := -7.0
var _n_front := 0
var _n_rear := 0
## front-to-rear axle distance (m), from the wheel bones
var wheelbase := 0.0
## QC_OLD_SUSP=1: the spring along the hit normal (before the headset feedback round)
var _old_susp := _env_flag("QC_OLD_SUSP")
var _old_bump := _env_flag("QC_OLD_BUMP")
## (handling round 7) the game's suspension on this vehicle (a car; VehicleHandling.susp7), and its force arms' scales
var _s7 := false
var _s7_lat := 1.0
var _s7_brk := 1.0
var _s7_drv := 1.0
var _s7_rc := 0.5
var _s7_xfer_drv := 0.0   ## (round 7) N to the front axle's tyres from the drive's links (last step's)
var _s7_xlat_f := 0.0   ## (round 7b) N to the left tyres from the side force's links (last step's), front / rear axle
var _s7_xlat_r := 0.0
var _s7b_lat := 0.0     ## (round 7b) the side force's roll lever scale (0: round 7's line)
var _s7c_dh := 0.0      ## (round 7c) the hull box centre's height over the centre of mass (m), for that lever
## QC_OLD_BIKE=1: the bike model before the feel round (lean, yaw, camber)
var _old_bike := _env_flag("QC_OLD_BIKE")
## the bump stop (FITTED, feel round): the last 2 cm of travel, 4 x the spring rate
const BUMP_ZONE := 0.02
const BUMP_K := 4.0
var _ready_physics := false
## streamed worlds: the vehicle is frozen until collision is under it, then set
## down on it (wheels at their rest travel)
var wait_for_ground := true
var _ray_exclude: Array[RID] = []

# damage (see _integrate_forces / _impact): GTA-style health from
# vehicles.meta defaultBodyHealth, fCollisionDamageMult, fEngineDamageMult,
# fDeformationDamageMult, damageMapScale / damageOffsetScale
var body_health := 1000.0
var engine_health := 1000.0
var flipped_s := 0.0   ## s the car has lain on its roof (VehicleDamage.flipped_tick)
## bullets (combat round 4, scripts/combat/vehicle_hits.gd; the fires, tyres and explosion: VehicleDamage): the last
## hit's time (msec, -1 none), and until when its driver flees (traffic: TrafficPopulation)
var last_shot_ms := -1
var flee_until_ms := 0
signal shot(point_local: Vector3)
## started (scripts / AI drivers); see engine_running()
var engine_on := false
## Realism: Fuel (optional mode, off by default: scripts/realism/realism_fuel.gd). The tank (litres; -1 = not
## tracked yet), what is in it, the fuel feed (1 = normal; 0 during a misfire near empty: no drive) and an empty
## tank (the engine stopped and cannot restart until refuelled). With the mode off these stay at -1 / 1 / false
## and change nothing.
var fuel_tank := -1.0
var fuel_litres := -1.0
var fuel_feed := 1.0
var fuel_empty := false
var impacts := 0
## FITTED: impacts below this normal speed (m/s) do nothing (kerbs, scrapes)
const IMPACT_MIN_SPEED := 3.0
## FITTED: dent radius (m) = DENT_RADIUS x (1 + speed / 20) / damageMapScale^0.5 (capped 1.2 m)
const DENT_RADIUS := 0.35
## FITTED: dent depth (m) = speed x DENT_DEPTH_K x fDeformationDamageMult,
## at most damageOffsetScale x DENT_DEPTH_MAX
const DENT_DEPTH_K := 0.018   # 0.012 until the feel round (with the crumple noise the mean push is 0.85 x this)
const DENT_DEPTH_MAX := 0.25
## INFERRED (vehicle damage round): body health lost = HEALTH_K x (dv - HIT_DEAD_DV)^2 x fCollisionDamageMult, dv
## this car's own velocity change (impact_dv); the engine x fEngineDamageMult x its nearness to the engine
## (ENGINE_FAR_SHARE away from it). One hit per touched body and side, its peak counted once (HIT_WINDOW_S).
const HEALTH_K := 0.45
const HIT_DEAD_DV := 3.0
const ENGINE_FAR_SHARE := 0.2
const HIT_WINDOW_S := 0.5
var _hits := {}   ## hit_key -> [last touch (s), peak dv counted]
## materials.dat (update.rpf common/data/materials/materials.dat) CAR_METAL row:
## RAGE_FRICTION, RAGE_ELASTICITY
const CAR_METAL_FRICTION := 0.4
const CAR_METAL_ELASTICITY := 0.1

## parts: the scene copy and materials made on a worker (GtaVehicleModel.request_parts / take_parts)
func spawn(model_id: String, parts: Dictionary = {}) -> bool:
	spawn_begin(model_id, parts)
	while true:
		var r := spawn_step()
		if r != STEP_MORE:
			return r == STEP_DONE
	return false

## Vehicle build round (10-26): spawn() as steps, for a caller that spreads a vehicle's build over frames (the traffic
## pool: TrafficPopulation._stage_step). spawn_begin(), then spawn_step() once or more a frame until it returns
## STEP_DONE (built: the same vehicle spawn() makes) or STEP_FAILED. The steps are spawn()'s work in spawn()'s order:
## the model node, GtaVehicleModel.load_steps (template / scene copy, the copy into the tree, the materials in
## MAT_SPLIT parts, wheels, plates, dials), then the handling and rigid body, then the wheels' suspension, the
## reflection layers, the dark patch underneath, the group and the exhaust effects; last the summary line (_sp_log,
## its own step). The caller keeps the vehicle
## hidden and out of play (TrafficPopulation._dormant) until STEP_DONE.
const STEP_MORE := 1
const STEP_DONE := 0
const STEP_FAILED := -1
var _steps: Array[Callable] = []

func spawn_begin(model_id: String, parts: Dictionary = {}) -> void:
	model_name = model_id
	model = GtaVehicleModel.new()
	model.name = "Model"
	_steps = [_sp_model_node]
	_steps.append_array(model.load_steps(model_id, parts))
	_steps.append_array([_sp_body, _sp_finish, _sp_log])

## Runs the next build step: STEP_MORE (steps left), STEP_DONE or STEP_FAILED.
func spawn_step() -> int:
	if _steps.is_empty():
		return STEP_FAILED if model == null or hd == null else STEP_DONE
	var st: Callable = _steps.pop_front()
	var t0 := Time.get_ticks_usec()
	var ok: bool = st.call()
	FrameProbe.add("veh.step", Time.get_ticks_usec() - t0)
	if not ok:
		_steps.clear()
		return STEP_FAILED
	return STEP_MORE if not _steps.is_empty() else STEP_DONE

## Steps left in the build (0 once spawned).
func spawn_steps_left() -> int:
	return _steps.size()

func _sp_model_node() -> bool:
	var tnw := Time.get_ticks_usec()
	add_child(model)
	FrameProbe.add("veh.sp.new", Time.get_ticks_usec() - tnw)
	return true

func _sp_body() -> bool:
	var trest := Time.get_ticks_usec()
	var h: Dictionary = model.manifest.get("handling", {})
	hd = VehicleHandling.new().setup(h if h else {})
	is_bike = str(model.manifest.get("type", "")) in ["VEHICLE_TYPE_BIKE", "VEHICLE_TYPE_BICYCLE"]
	kind = VehicleDynamics.kind_of(model.manifest)
	var tb := Time.get_ticks_usec()
	_setup_body()
	FrameProbe.add("veh.body", Time.get_ticks_usec() - tb)
	FrameProbe.add("veh.setup", Time.get_ticks_usec() - trest)
	return true

func _sp_finish() -> bool:
	var trest := Time.get_ticks_usec()
	_setup_wheels()
	var tb := Time.get_ticks_usec()
	if VehicleMaterials.use_probe or VehicleMaterials.use_rmap:
		_setup_probe()
	FrameProbe.add("veh.probe", Time.get_ticks_usec() - tb)
	tb = Time.get_ticks_usec()
	_setup_under_shadow()
	FrameProbe.add("veh.shadow", Time.get_ticks_usec() - tb)
	_has_bars = model.bone_index("handlebars") >= 0
	_ready_physics = true
	FrameProbe.add("veh.setup", Time.get_ticks_usec() - trest)
	var ttl := Time.get_ticks_usec()
	add_to_group(GROUP)
	# the vehicle's particle effects (FX builder's scripts/fx/ptfx_vehicle.gd: exhaust on
	# the exhaust bones with the speed / throttle / damage evolutions); loaded by path
	_warm_fx_scripts()
	var fx_script = load("res://scripts/fx/ptfx_vehicle.gd")
	if fx_script != null:
		# the exhaust follows the model's exhaust bones (needs the vehicle in the tree)
		(func():
			if is_inside_tree():
				var tfx := Time.get_ticks_usec()
				fx_script.attach(self)
				var tf1 := Time.get_ticks_usec()
				FrameProbe.add("veh.fx_attach.ptfx", tf1 - tfx)
				# vehicle effects round (11-05): skid marks and tyre smoke (vehicle_wheel_fx.gd; QC_OLD_SKIDMARKS /
				# QC_OLD_TYRE_SMOKE)
				if kind == "car" or is_bike:
					load("res://scripts/vehicles/vehicle_wheel_fx.gd").attach(self)
				# boats round 11-04: the boat's bow spray, wash, propeller wash and splashes (boat_fx.gd)
				if kind == "boat":
					load("res://scripts/vehicles/boat_fx.gd").attach(self)
					var tf2 := Time.get_ticks_usec()
					FrameProbe.add("veh.fx_attach.boat_fx", tf2 - tf1)
					# boats round 2 (11-05): the walkable deck from the boat's bound composite (boat_deck.gd)
					load("res://scripts/vehicles/boat_deck.gd").attach(self)
					var tf3 := Time.get_ticks_usec()
					FrameProbe.add("veh.fx_attach.boat_deck", tf3 - tf2)
					# boats round 2: the foam trail on the water (boat_wake.gd)
					load("res://scripts/vehicles/boat_wake.gd").attach(self)
					FrameProbe.add("veh.fx_attach.boat_wake", Time.get_ticks_usec() - tf3)
				FrameProbe.add("veh.fx_attach", Time.get_ticks_usec() - tfx)).call_deferred()
	FrameProbe.add("veh.sp.fx", Time.get_ticks_usec() - ttl)
	return true

## The vehicle's summary line on stdout. Vehicle build round: the costliest step of a traffic car on the desktop proxy
## (3.8 ms mean of the 6.3 ms build in the 15-min soak, up to 11 ms: a debug build flushes stdout and the log file on
## every print, ~1 ms a print even in an empty project). log_async (the traffic's staged builds): the same line printed
## by a WorkerThreadPool task, off the main thread (lines may come out of order by a few ms).
var log_async := false
static var _log_tasks: Array[int] = []

func _sp_log() -> bool:
	var ttl := Time.get_ticks_usec()
	var line := "[vehicle] %s (%s) %s" % [model_name, model.manifest.get("game_name", ""), hd.summary()]
	if log_async:
		# (finished print tasks waited for: every WorkerThreadPool task must be, to free it)
		for i in range(_log_tasks.size() - 1, -1, -1):
			if WorkerThreadPool.is_task_completed(_log_tasks[i]):
				WorkerThreadPool.wait_for_task_completion(_log_tasks[i])
				_log_tasks.remove_at(i)
		_log_tasks.append(WorkerThreadPool.add_task(func() -> void: print(line), false, "vehicle log"))
	else:
		print(line)
	FrameProbe.add("veh.sp.print", Time.get_ticks_usec() - ttl)
	return true

## Waits for the summary lines' print tasks (log_async). Whoever turns log_async on calls it before it goes (the
## traffic's _exit_tree): a task never waited for keeps its GDScript callable past the script's end (a crash at exit).
static func wait_log_tasks() -> void:
	for id in _log_tasks:
		WorkerThreadPool.wait_for_task_completion(id)
	_log_tasks.clear()

## Main-thread round (11-10): the vehicles' effect scripts are loaded by path where a vehicle first needs them (a
## boat's bow spray, deck and wake; the wheels' skid marks), and a script's first load() parses and compiles it on the
## main thread: the real drive's 164-176 ms veh.fx_attach frame when the first ambient boat finished its build (boat_fx
## 101 ms, boat_wake 72 ms on the desktop). They are asked for on the loader's threads at the first vehicle's spawn
## (the traffic pool's first car, behind the loading screen) and kept; the load() at the attach then finds them made.
## QC_OLD_FX_SCRIPT_LOAD=1: compiled at first use, as before.
const FX_SCRIPTS := ["res://scripts/vehicles/vehicle_wheel_fx.gd", "res://scripts/vehicles/boat_fx.gd",
	"res://scripts/vehicles/boat_deck.gd", "res://scripts/vehicles/boat_wake.gd"]
static var _fx_warm_left: Array = []
static var _fx_warm_started := false
static var _fx_script_refs: Array = []

static func _warm_fx_scripts() -> void:
	if not _fx_warm_started:
		_fx_warm_started = true
		if _env_flag("QC_OLD_FX_SCRIPT_LOAD"):
			return
		for p in FX_SCRIPTS:
			if not ResourceLoader.has_cached(p) and LoaderWatch.request(p) == OK:
				_fx_warm_left.append(p)
	for i in range(_fx_warm_left.size() - 1, -1, -1):
		var st := LoaderWatch.poll(_fx_warm_left[i])
		if st != ResourceLoader.THREAD_LOAD_IN_PROGRESS:
			if st == ResourceLoader.THREAD_LOAD_LOADED:
				_fx_script_refs.append(LoaderWatch.got(_fx_warm_left[i]))
			_fx_warm_left.remove_at(i)

static var _hull_cache: Dictionary = {}   ## model -> ConvexPolygonShape3D (shared, never changed)
static var hull_points: Dictionary = {}   ## (measurement) model -> points given to its hull shape

## The directions of hull_reduce: every (i, j, k) of -level..level, normalised, once each (26 at level 1, 98 at 2).
static func hull_dirs(level: int) -> PackedVector3Array:
	var out := PackedVector3Array()
	var seen := {}
	for i in range(-level, level + 1):
		for j in range(-level, level + 1):
			for k in range(-level, level + 1):
				if i == 0 and j == 0 and k == 0:
					continue
				var d := Vector3(i, j, k).normalized()
				var key := "%.4f,%.4f,%.4f" % [d.x, d.y, d.z]
				if not seen.has(key):
					seen[key] = true
					out.append(d)
	return out

## The points of `pts` furthest along each of hull_dirs(level) (each once): a hull inside the full one that touches it
## in those directions.
static func hull_reduce(pts: PackedVector3Array, level: int) -> PackedVector3Array:
	var keep := {}
	for d in hull_dirs(level):
		var best := -1
		var bv := -INF
		for i in pts.size():
			var v := pts[i].dot(d)
			if v > bv:
				bv = v
				best = i
		if best >= 0:
			keep[best] = true
	var out := PackedVector3Array()
	for i in pts.size():
		if keep.has(i):
			out.append(pts[i])
	return out

## How far (m) the full hull reaches beyond the reduced one, measured along 98 + the level's directions (an upper
## bound of what the reduced shape misses in those directions; 0 along the directions it was reduced by).
static func hull_reduce_error(pts: PackedVector3Array, red: PackedVector3Array, level: int) -> float:
	var worst := 0.0
	for d in hull_dirs(maxi(level + 1, 3)):
		var a := -INF
		var b := -INF
		for q in pts:
			a = maxf(a, q.dot(d))
		for q in red:
			b = maxf(b, q.dot(d))
		worst = maxf(worst, a - b)
	return worst

func _setup_body() -> void:
	mass = hd.mass
	_brake_grip = _env_f("QC_BRAKE_GRIP", BRAKE_GRIP_BIKE if is_bike else BRAKE_GRIP)
	can_sleep = false
	linear_damp_mode = RigidBody3D.DAMP_MODE_REPLACE
	linear_damp = 0.0
	angular_damp_mode = RigidBody3D.DAMP_MODE_REPLACE
	angular_damp = 0.05
	continuous_cd = true
	# the body's own contacts (walls, guardrails, other vehicles): materials.dat
	# CAR_METAL, RAGE_FRICTION 0.4 / RAGE_ELASTICITY 0.1 (the vehicle bounds'
	# material). Before the headset feedback round the body had Godot's default
	# friction 1: a car glancing a guardrail at 15 deg and 25 m/s stuck to it
	# (0.4-1.6 m/s a second later) instead of scraping along.
	if not _env_flag("QC_OLD_BODY_FRICTION"):
		var pm := PhysicsMaterial.new()
		pm.friction = CAR_METAL_FRICTION
		if is_bike and hd.bike.has("fBikeGroundSideFrictionMult"):
			# (vehicles round 10-26) a bike's body on the ground (down on its side): CBikeHandlingData x 1.4
			pm.friction *= float(hd.bike["fBikeGroundSideFrictionMult"])
		pm.bounce = CAR_METAL_ELASTICITY
		physics_material_override = pm
	var pts := PackedVector3Array()
	for p in model.manifest.get("hull", []):
		pts.append(Vector3(p[0], p[1], p[2]))
	# the body must not touch the road on its wheels: hull points below the
	# fully compressed tyre bottom are lifted to it (+2 cm)
	var floor_y := INF
	for w in model.manifest.get("wheels", []):
		floor_y = minf(floor_y, float(w["pos"][1]) + hd.upper - float(w.get("radius", 0.35)) + 0.02)
	var mn := Vector3.INF
	var mx := -Vector3.INF
	# kerb round (10-19 headset, 4:56: a kerb at ~20 m/s rolled the car over): the collision hull's underside stays
	# HULL_KERB_CLEAR above the road at rest (the tyres' bottom), so a kerb meets the wheels, which ride up it, and
	# not the body's sill, which tripped the car over its kerb-side wheels (scripts/tests/test_vehicle_curb.gd). The
	# box (centre of mass, inertia) is the hull's before this lift.
	var kerb_y := -INF
	if kind == "car" and not is_bike and not _old_kerb:
		var ground := INF
		for w in model.manifest.get("wheels", []):
			ground = minf(ground, float(w["pos"][1]) - float(w.get("radius", 0.35)))
		if is_finite(ground):
			kerb_y = ground + _env_f("QC_KERB_CLEAR", HULL_KERB_CLEAR)
	for i in pts.size():
		if is_finite(floor_y) and pts[i].y < floor_y:
			pts[i].y = floor_y
		mn = mn.min(pts[i])
		mx = mx.max(pts[i])
		if pts[i].y < kerb_y:
			pts[i].y = kerb_y
	var cs := CollisionShape3D.new()
	# one hull shape per model (perf round 2: the convex hull is computed when the points are set, 7-11 ms a
	# car on the desktop proxy; the points depend only on the model's hull and handling)
	var hkey := "%s|%.4f|%.3f" % [model_name, hd.upper, kerb_y]
	var shape: ConvexPolygonShape3D = _hull_cache.get(hkey)
	if shape == null:
		shape = ConvexPolygonShape3D.new()
		# main-thread round 11-10, a PROPOSAL (off): QC_HULL_DIRS=1 / 2 keeps only the hull's extreme points along 26 / 98
		# directions (hull_reduce): the physics step's cost per car is its hull's vertices x the collision triangles
		# around it. Changes the collision shape (by hull_reduce's reported error), so it is not on.
		var lvl := int(_env_f("QC_HULL_DIRS", 0.0))
		if lvl > 0:
			var red := hull_reduce(pts, lvl)
			print("[vehicle] hull %s: %d points -> %d (QC_HULL_DIRS=%d), the furthest dropped point %.3f m outside the reduced hull's planes" % [
				model_name, pts.size(), red.size(), lvl, hull_reduce_error(pts, red, lvl)])
			shape.points = red
		else:
			shape.points = pts
			# main-thread round 2 (11-10): the hull's points cut to those that keep it within 3 cm of this one
			# (VehicleHull: found beside the game, the shape's points swapped when done). QC_OLD_HULL_FULL=1: not
			VehicleHull.request(hkey, pts, shape)
		hull_points[model_name] = pts.size()
		_hull_cache[hkey] = shape
	cs.shape = shape
	cs.name = "Hull"
	add_child(cs)
	# centre of mass: the hull box centre + vecCentreOfMassOffset; inertia: the
	# hull box's x vecInertiaMultiplier
	var size := mx - mn
	hull_min = mn
	hull_max = mx
	var ys: Array = []
	for q in pts:
		ys.append(q.y)
	ys.sort()
	hull_buoy_top = float(ys[ys.size() / 2]) if not ys.is_empty() else NAN
	hull_buoy_bottom = float(ys[ys.size() / 50]) if not ys.is_empty() else NAN
	center_of_mass_mode = RigidBody3D.CENTER_OF_MASS_MODE_CUSTOM
	center_of_mass = Vector3(0.0, (mn.y + mx.y) * 0.5, (mn.z + mx.z) * 0.5) + hd.com_offset
	# the fragment's own centre of gravity when exported (vehexport.read_frag_cg; vehicle
	# exports from the headset feedback round on): 3-4 cm under the hull box centre
	var cg = model.manifest.get("cg", null)
	if cg is Array and cg.size() >= 3:
		var cg_z := float(cg[2])
		if kind == "car" and not is_bike and VehicleHandling.susp7b():
			# (round 7b) a fragment centre of gravity almost over an axle is not the game's (police3: at its front axle,
			# where the game's car stands level and dives like a saloon): the hull box's centre along the car then
			cg_z = VehicleHandling.com_z_guard(cg_z, (mn.z + mx.z) * 0.5, model.manifest.get("wheels", []))
		center_of_mass = Vector3(float(cg[0]), float(cg[1]), cg_z) + hd.com_offset
	var m := hd.mass / 12.0
	inertia = Vector3(m * (size.y * size.y + size.z * size.z), m * (size.x * size.x + size.z * size.z),
		m * (size.x * size.x + size.y * size.y)) * hd.inertia_mult
	_base_com = center_of_mass
	_rider_com_z = center_of_mass.z
	if kind == "car":
		inertia.y *= _env_f("QC_YAW_INERTIA_K", VehicleHandling.YAW_INERTIA_K)
		if VehicleHandling.susp7() and not is_bike:
			# (round 7) the pitch inertia: the box over-counts its empty corners as the yaw's does (the game's pitch mode)
			inertia.x *= VehicleHandling.s7("pitch_i")
	_base_inertia = inertia
	_ray_exclude = [get_rid()]
	contact_monitor = true
	max_contacts_reported = 8
	body_health = float(model.manifest.get("vehicle", {}).get("defaultBodyHealth", 1000.0))
	engine_health = 1000.0
	stalled = false
	_hits.clear()

## The street the paint and chrome reflect: the scene's one VehicleReflections
## probe (it follows the camera); the vehicle's own meshes go on VEHICLE_LAYER,
## which the probe leaves out.
const VEHICLE_LAYER := VehicleReflections.VEHICLE_LAYER

func _setup_probe() -> void:
	for mi in model.find_children("*", "GeometryInstance3D", true, false):
		(mi as GeometryInstance3D).layers = VEHICLE_LAYER
	if is_inside_tree():
		if VehicleMaterials.use_rmap:
			preload("res://scripts/vehicles/vehicle_reflection_map.gd").ensure(get_tree())
		else:
			VehicleReflections.ensure(get_tree())

## Re-render the reflections (a capture or a teleport calls it).
func refresh_probe() -> void:
	VehicleReflections.refresh()
	preload("res://scripts/vehicles/vehicle_reflection_map.gd").refresh()

## The dark ground under the vehicle (GTA darkens the road beneath a vehicle
## beyond its sun shadow: the references' cars sit on a soft dark patch; without
## it ours "floated", critic r4): a soft black alpha-blended box (not blend_mul: on the Mobile renderer an unshaded white does not multiply as 1.0, which left a hard rectangle, critic r5) the size of the wheel
## base, on the road under the wheels. Strength FITTED (VehicleMaterials
## tuning "under_ao").
var under_shadow: MeshInstance3D

func _setup_under_shadow() -> void:
	var mn := Vector3.INF
	var mx := -Vector3.INF
	for w in wheels:
		mn = mn.min(w["pos"])
		mx = mx.max(w["pos"])
	if not is_finite(mn.x):
		return
	# the dark patch stays under the body: the references' road is bright right at
	# the vehicle's edge (round 6 profiles: ours darkened 0.4 m of road beside it)
	var half_w := maxf((mx.x - mn.x) * 0.5 + 0.15, 0.3)
	var half_l := (mx.z - mn.z) * 0.5 + 0.45
	under_shadow = MeshInstance3D.new()
	under_shadow.name = "UnderShadow"
	var q := QuadMesh.new()
	q.size = Vector2(half_w * 2.0 + 1.0, half_l * 2.0 + 1.0)
	q.orientation = PlaneMesh.FACE_Y
	under_shadow.mesh = q
	var r: float = float(wheels[0]["radius"])
	under_shadow.position = Vector3((mn.x + mx.x) * 0.5, mn.y + float(wheels[0]["rest"]) - r + 0.015, (mn.z + mx.z) * 0.5)
	under_shadow.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var sm := ShaderMaterial.new()
	sm.shader = _under_shader()
	sm.set_shader_parameter("half_size", Vector2(half_w, half_l))
	sm.set_shader_parameter("quad_size", q.size)
	sm.set_shader_parameter("strength", float(VehicleMaterials.tuning()["under_ao"]))
	sm.render_priority = -1
	under_shadow.material_override = sm
	under_shadow.layers = VEHICLE_LAYER
	add_child(under_shadow)

## One shader for every vehicle's dark patch (perf round 2: a Shader per vehicle compiled its pipelines again
## for each car built, part of the 150-270 ms vehicle setup on the desktop proxy).
static var _under_sh: Shader
static func _under_shader() -> Shader:
	if _under_sh == null:
		_under_sh = Shader.new()
		_under_sh.code = """shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled, fog_disabled;
uniform vec2 half_size = vec2(1.0, 2.0);
uniform vec2 quad_size = vec2(3.0, 5.0);
uniform float strength = 0.55;
void fragment() {
	vec2 p = (UV - 0.5) * quad_size;
	vec2 d = abs(p) - half_size;
	float dist = length(max(d, 0.0)) + min(max(d.x, d.y), 0.0);
	float a = (1.0 - smoothstep(-0.3, 0.1, dist)) * strength;
	ALBEDO = vec3(0.0);
	ALPHA = a;
}
"""
	return _under_sh

func _setup_wheels() -> void:
	wheels.clear()
	_n_front = 0
	_n_rear = 0
	for w in model.manifest.get("wheels", []):
		var front := bool(w.get("front", false))
		if front:
			_n_front += 1
		else:
			_n_rear += 1
	var n := _n_front + _n_rear
	# (handling round 7) the game's suspension for cars (VehicleHandling.susp7; QC_OLD_SUSPENSION=1: before)
	_s7 = VehicleHandling.susp7() and kind == "car" and not is_bike
	var s7k := VehicleHandling.s7("k") if _s7 else 1.0
	var s7c := VehicleHandling.s7("damp") * sqrt(s7k) if _s7 else 1.0
	_s7_lat = VehicleHandling.s7("lat")
	_s7_brk = VehicleHandling.s7("brk")
	_s7_drv = VehicleHandling.s7("drv")
	_s7_rc = VehicleHandling.s7("rc")
	_s7b_lat = VehicleHandling.s7("lat7b") if _s7 and VehicleHandling.susp7b() and _s7_lat <= 0.0 else 0.0
	_s7c_dh = 0.0
	if _s7b_lat > 0.0 and VehicleHandling.susp7c():
		# (round 7c) the box centre's height over the centre of mass (the export's bbox, Godot axes)
		var bb = model.manifest.get("bbox", null)
		if bb is Array and bb.size() == 2:
			_s7c_dh = maxf(0.5 * (float(bb[0][1]) + float(bb[1][1])) + hd.com_offset.y - center_of_mass.y, 0.0)
		_s7b_lat = VehicleHandling.s7("lat7c")
	var zf := 0.0
	var zr := 0.0
	for w in model.manifest.get("wheels", []):
		if bool(w.get("front", false)):
			zf += float(w["pos"][2]) / float(_n_front)
		else:
			zr += float(w["pos"][2]) / float(maxi(_n_rear, 1))
	wheelbase = absf(zf - zr) if (_n_front > 0 and _n_rear > 0) else 0.0
	for w in model.manifest.get("wheels", []):
		var p: Array = w["pos"]
		var front := bool(w.get("front", false))
		wheels.append({
			"bone": w["bone"], "pos": Vector3(p[0], p[1] - hd.raise, p[2]), "radius": float(w.get("radius", 0.35)),
			"front": front, "right": bool(w.get("right", false)),
			"k": hd.spring_rate(front, _n_front, _n_rear) * s7k,
			"c_comp": hd.damping(front, true, n) * s7c, "c_reb": hd.damping(front, false, n) * s7c,
			"grip": hd.axle_grip(front) if (_n_front > 0 and _n_rear > 0) else 1.0,
			"rc": hd.roll_centre_front if front else hd.roll_centre_rear,
			"travel": hd.lower, "travel_v": 0.0, "contact": false, "load": 0.0, "alpha": 0.0,
			"spin": 0.0, "omega": 0.0, "steer": 0.0, "slip": 0.0, "point": Vector3.ZERO, "normal": Vector3.UP,
			"zero": hd.lower, "rest": hd.lower, "half_track": maxf(absf(float(p[0])), 0.3),
		})
	_setup_rest()

## The suspension's rest pose. Vehicles are modelled standing on their wheels:
## at rest the wheels sit at their bones on average (travel 0, after
## fSuspensionRaise), and each wheel's static compression follows the
## model's load split -- the axle loads from vecCentreOfMassOffset by the lever
## rule over the wheelbase, over the spring rates from fSuspensionForce and
## fSuspensionBiasFront -- so the body pitches as the data says. The spring's
## zero-force travel ("zero") is set to give that rest; the stiffness stays
## fSuspensionForce x m g per metre. (Round 3 used the wiki's 1 / (force x
## wheels) from the lower limit for the rest too: the reference vehicles stood
## 0.8 - 7.3 cm lower than ours; at the bones the differences are 0.6 - 2.4 cm.)
func _setup_rest() -> void:
	if wheels.is_empty():
		return
	var zf := 0.0
	var zr := 0.0
	for w in wheels:
		if w["front"]:
			zf += float(w["pos"].z) / float(maxi(_n_front, 1))
		else:
			zr += float(w["pos"].z) / float(maxi(_n_rear, 1))
	var mg := hd.mass * VehicleHandling.G
	var x_mean := 0.0
	for w in wheels:
		var load := mg / float(wheels.size())
		if _n_front > 0 and _n_rear > 0 and absf(zf - zr) > 0.1:
			# lever rule: the front axle carries (zc - zr) / (zf - zr) of the weight
			var f_front := clampf((center_of_mass.z - zr) / (zf - zr), 0.05, 0.95)
			load = mg * (f_front if w["front"] else 1.0 - f_front) / float(_n_front if w["front"] else _n_rear)
		w["static_load"] = load
		x_mean += load / float(w["k"]) / float(wheels.size())
	for w in wheels:
		var x: float = float(w["static_load"]) / float(w["k"])
		if _s7:
			# (round 7) every wheel at its bone under its own load: the body stands level (the game's cars do, whatever
			# their centre of mass)
			w["zero"] = -x
			w["rest"] = 0.0
		else:
			w["zero"] = -x_mean
			w["rest"] = x - x_mean

## (12-24) the step's cost as a section of its own, and how many vehicles stepped (ScriptHost's minute line)
static var stepped := 0

func _physics_process(dt: float) -> void:
	if not _ready_physics:
		return
	if kind == "train" and not wait_for_ground and not smooth_visual and not OLD_REST:
		return   # (carried along its track: 7-11 carriages, each a counted and timed step with nothing in it)
	if resting:
		if _still_resting():
			return
		wake()
	var t0 := Time.get_ticks_usec()
	stepped += 1
	steps += 1
	_physics_step(dt)
	if not OLD_REST:
		_rest_tick(dt)
	FrameProbe.add("veh.physics", Time.get_ticks_usec() - t0)

## Long sessions, round 2 (12-24): a vehicle nobody drives comes to rest. Every car the player had left (and every parked
## script car) went on with its whole step, wheel rays and tyre forces 72 times a second, for the rest of the session,
## 7 km away too, where the ground under it had streamed out and it fell without end: 33k steps a minute after 30 min.
## Standing still for REST_S with nobody at the controls it sleeps (the physics server's own sleep: a contact, an
## impulse or a new velocity wakes it) and its step is one comparison. Vehicles with a controller (traffic, police,
## air traffic) are left to it: they freeze their own. Where the ground is gone it goes back to where it last stood.
## QC_OLD_VEHICLE_REST=1: always stepping, as before.
static var OLD_REST := OS.get_environment("QC_OLD_VEHICLE_REST") == "1"
const REST_S := 2.0
const REST_V := 0.08          ## m/s
const REST_W := 0.08          ## rad/s
const HELD_K := 3.0
const LOST_FALL_V := 1.0      ## m/s downwards with no wheel on anything: is the ground still there?
## (p: Vector3) -> bool: the collision at p is streamed in (VehicleDriver sets it from the world's streamer)
static var ground_ready := Callable()
var resting := false
var steps := 0                ## this vehicle's physics steps (VehicleUpkeep's minute line)
## left with the handbrake on and (nearly) stopped: held on every wheel. The handbrake alone (the rear axle's share of
## fHandBrakeForce) let the heavy ones roll off on a street's slope (Pounder, Phantom at 6 deg; Mule, Rhino, Caddy at
## 12: probe_vehicle_rest), never at rest. INFERRED: the game's empty vehicles stand on a hill.
var _parked_hold := false
const PARK_V := 0.5           ## m/s
var _rest_t := 0.0
var _rest_xf := Transform3D()
var _calm_at := Vector3.INF
var _stood_xf := Transform3D()
var _stood := false

## Nobody drives it and nothing else moves it.
func unattended() -> bool:
	return not rider and controller == null and throttle <= 0.01 and brake <= 0.05 and not hold_still and absf(steer) < 0.01

func _still_resting() -> bool:
	return (sleeping or freeze) and unattended() and not wait_for_ground and global_transform.is_equal_approx(_rest_xf)

func wake() -> void:
	if not resting:
		return
	resting = false
	_parked_hold = false
	can_sleep = false
	if not freeze:
		sleeping = false
	_rest_t = 0.0
	_calm_at = Vector3.INF

func _go_rest() -> void:
	resting = true
	speed = 0.0
	rev_frac = 0.0
	if not freeze:
		linear_velocity = Vector3.ZERO
		angular_velocity = Vector3.ZERO
		can_sleep = true
		sleeping = true
	_rest_xf = global_transform

func _rest_tick(dt: float) -> void:
	_parked_hold = handbrake and not rider and controller == null and kind != "bike" and throttle <= 0.01 \
		and linear_velocity.length() < PARK_V and not is_bike
	if wait_for_ground or not unattended() or not (kind in ["car", "bike", "heli", "plane"]):
		_rest_t = 0.0
		return
	var on := 0
	for w in wheels:
		if w["contact"]:
			on += 1
	if on >= 3 or (on >= 2 and wheels.size() < 4):
		_stood = true
		_stood_xf = global_transform
	elif on == 0 and not freeze and linear_velocity.y < -LOST_FALL_V and ground_ready.is_valid() \
			and not bool(ground_ready.call(global_position)):
		if _stood:
			global_transform = _stood_xf
			force_update_transform()   # (to the server now: later it would wake the body again)
		_go_rest()
		return
	var p := global_position
	var lying := wrecked() or (is_bike and knocked_down)   # (a wreck, a bike on its side: as it lies)
	# (held on its brakes the lightest ones tremble at up to 0.1 m/s without going anywhere: the drift check is the test)
	var k := HELD_K if _parked_hold else 1.0
	var calm := linear_velocity.length() < REST_V * k and angular_velocity.length() < REST_W * k and p.distance_to(_calm_at) < REST_V * REST_S \
		and (lying or ((freeze or on >= 2) and global_basis.y.y > 0.7)) and (water_t <= 0.0 or drowned) and rotor_spin < 0.01
	if not calm:
		_rest_t = 0.0
		_calm_at = p
		return
	_rest_t += dt
	if _rest_t >= REST_S:
		_go_rest()

func _physics_step(dt: float) -> void:
	_xf_prev = global_transform
	# this step's starting velocities (whatever set them: a script, a teleport, the traffic's hand-over), for the
	# depenetration-kick guard in _integrate_forces
	_pre_v = linear_velocity
	_pre_w = angular_velocity
	if wait_for_ground:
		_settle_on_ground()
		return
	if kind == "train":
		return   # carried along its track (TrainSet)
	_special(dt)
	if kind in ["car", "bike"] and not amphibious():
		VehicleDynamics.swamped(self, dt)   # (water round 10-27: a car in the water floats, fills, sinks, drowns)
	if kind == "car":
		VehicleDamage.flipped_tick(self, dt)   # (headset round 11-02: a car left on its roof burns and blows up)
	if kind in ["boat", "sub"] and not amphibious():
		speed = linear_velocity.dot(-global_basis.z)
		_update_steer(dt, linear_velocity.length())
		return
	var xf := global_transform
	var up := xf.basis.y
	var fwd := -xf.basis.z
	var v := linear_velocity
	speed = v.dot(fwd)
	var vabs := v.length()
	_update_steer(dt, vabs)
	if throttle > 0.01:
		engine_on = true   # an AI driver (or anyone) pressing the throttle has started it
	# (steering and braking fit, round 2) the player's car: the handbrake, the launch, reverse (VehicleHandling)
	_p2 = _r2 and not _old_1111 and kind == "car" and not is_bike and (_fit_all or player_driven())
	_thr_eff = drive_throttle(_thr_eff, throttle, dt, _k("QC_DRIVE_TAU", DRIVE_TAU) / maxf(hd.drive_inertia, 0.2)) \
		if kind == "car" and not is_bike and not _old_drive_lag else throttle
	_rev_eff = drive_throttle(_rev_eff, brake if gear < 0 else 0.0, dt, _k("QC_DRIVE_TAU", DRIVE_TAU) / maxf(hd.drive_inertia, 0.2) * VehicleHandling.REV_TAU_K * clampf(hd.low_speed_loss, 0.0, 1.0))
	if brake > 0.05 and not _brake_was:
		_brake_low = gear <= 1
	_brake_was = brake > 0.05
	_update_gearbox(dt)
	var com := xf * center_of_mass
	var m_w := mass / float(maxi(wheels.size(), 1))
	var space := get_world_3d().direct_space_state
	# 1. suspension: ray per wheel
	# (vehicles round 10-26) a plane's retracted landing gear (gear_f / gear_rl bones: retractable) carries nothing
	var gear_up := kind == "plane" and not gear_down and retractable_gear()
	for w in wheels:
		if gear_up:
			w["contact"] = false
			w["travel"] = hd.lower
			w["load"] = 0.0
			w["travel_v"] = 0.0
			continue
		var mount: Vector3 = xf * (w["pos"] + Vector3(0, hd.upper, 0))
		var r: float = w["radius"]
		var reach := (hd.upper - hd.lower) + r
		var q := PhysicsRayQueryParameters3D.create(mount, mount - up * reach)
		q.exclude = _ray_exclude
		q.hit_back_faces = true
		q.collision_mask = WHEEL_RAY_MASK   # (world physics round: not the ragdolls' bodies)
		var hit := space.intersect_ray(q)
		var prev: float = w["travel"]
		if hit.is_empty():
			w["contact"] = false
			w["travel"] = hd.lower
			w["load"] = 0.0
		else:
			var h := mount.distance_to(hit["position"])
			var travel := minf(hd.upper - h + r, hd.upper)
			w["contact"] = true
			w["travel"] = travel
			w["point"] = hit["position"]
			w["normal"] = hit["normal"]
		w["travel_v"] = (float(w["travel"]) - prev) / dt
	# 2. spring + damper + anti-roll -> normal loads
	for w in wheels:
		if not w["contact"]:
			continue
		var x: float = w["travel"] - float(w["zero"])
		var tv: float = w["travel_v"]
		if not _old_kerb:
			tv = clampf(tv, -_damp_vmax, _damp_vmax)
		var c: float = w["c_comp"] if tv > 0.0 else w["c_reb"]
		w["load"] = maxf(0.0, float(w["k"]) * x + c * tv)
		# bump stop: the last BUMP_ZONE of the travel (fSuspensionUpperLimit) stiffens
		# progressively (x BUMP_K the spring, plus the compression damping again).
		# Until the feel round it was a step of half the vehicle's weight at the limit:
		# a bike with its rider hit it on 3 cm road seams and kicked the rider's view
		# (pitch rate RMS 34 deg/s at 20 m/s); QC_OLD_BUMP=1 restores it
		if _old_bump:
			if float(w["travel"]) >= hd.upper - 0.001:
				w["load"] += mass * VehicleHandling.G * 0.5
		else:
			var into := float(w["travel"]) - (hd.upper - BUMP_ZONE)
			if into > 0.0:
				w["load"] += float(w["k"]) * BUMP_K * into + float(w["c_comp"]) * maxf(tv, 0.0)
	_anti_roll()
	# 3. forces
	# aircraft and trains: no wheel drive (thrust / the track move them)
	var drive_total := 0.0 if kind in ["heli", "plane", "train"] else _drive_force()
	var driven_f := 0
	var driven_r := 0
	for w in wheels:
		if w["contact"]:
			if w["front"]:
				driven_f += 1
			else:
				driven_r += 1
	var roll := asin(clampf(xf.basis.x.dot(Vector3.UP), -1.0, 1.0))  # + = right side up
	var n0 := mass * VehicleHandling.G / float(maxi(wheels.size(), 1))
	# (vehicles round 10-26) which axles steer: strHandlingFlags (VehicleHandling.steer_axles)
	var axles := hd.steer_axles()
	# (steering and braking fit 11-11) the game's lateral tyre law: the slip angle with the whole wheel angle, a soft
	# steered axle, a stiff one behind that stiffens with the speed (VehicleHandling.lat_gain)
	var fit := fit_lat()
	if kind == "car" and not is_bike:
		# (with the 11-11 lateral law the yaw inertia is VehicleHandling.YAW_INERTIA_K_FIT of the hull box's)
		var yk := _yaw_fit_k if fit else 1.0
		if yk != _yaw_k_now:
			_yaw_k_now = yk
			inertia = Vector3(_base_inertia.x, _base_inertia.y * yk, _base_inertia.z)
	var ls_fit := _ls_fit and _p2
	var gain_steered := VehicleHandling.lat_gain(vabs, true) if fit else 1.0
	if fit and _r5 and _p2 and _lat_dip != 0.0:
		gain_steered *= 1.0 - _lat_dip * VehicleHandling.front_dip(vabs)
	var gain_fixed := VehicleHandling.lat_gain(vabs, false) if fit else 1.0
	# the front axle nearly unloaded under drive (below FRONT_LIGHT of its static load): see the drive's arm below
	var front_light := false
	if not is_bike and not _old_launch and _n_front > 0 and _n_rear > 0 and throttle > 0.05:
		var fl := 0.0
		var fs := 0.0
		for w in wheels:
			if w["front"]:
				fl += float(w["load"])
				fs += float(w.get("static_load", 0.0))
		front_light = fs > 0.0 and fl < fs * FRONT_LIGHT
	var xfer := _load_xfer and kind == "car" and not is_bike and wheelbase > 0.1 and _n_front > 0 and _n_rear > 0
	var xf_front := 0.0
	var xf_lat_f := 0.0
	var xf_lat_r := 0.0
	var xf_drv7 := 0.0   # (round 7) the drive's moment off the springs, N m
	var xf_lat7_f := 0.0   # (round 7b) N to the front left tyre from the side force's links (right: the same off)
	var xf_lat7_r := 0.0
	var brk_sum := 0.0   # (round 4) the footbrake's force at the tyres, along the wheels (- = slowing a car going forwards)
	for w in wheels:
		var r: float = w["radius"]
		var ax: float = axles.x if w["front"] else axles.y
		var steer_w: float = steer_angle * steer_tyre_k * ax
		w["steer"] = steer_angle * ax   # the visible wheel: the whole angle
		if not w["contact"]:
			# free wheel: spins down slowly, driven wheels rev up with the throttle
			w["omega"] = lerpf(float(w["omega"]), 0.0, dt * 0.5)
			w["spin"] = fposmod(float(w["spin"]) + float(w["omega"]) * dt, TAU)
			continue
		var n: Vector3 = w["normal"]
		# the road pushes along its normal only where the road faces the wheel: a
		# ray landing on a kerb's edge or a rock's flank (normal tilted > 45 deg from
		# the body's up) used to push the whole wheel load sideways and trip the car
		# over (headset feedback round: a car rolled on a mountain road at modest
		# speed); there the spring and the tyre's plane use the suspension axis
		if not _old_susp and n.dot(up) < 0.7:
			n = up
		var n_spring := n
		var p: Vector3 = w["point"]
		var load: float = w["load"]
		var load_s := load   # the spring's load: the road's push on the body
		if xfer:
			load = maxf(load + xfer_share(w["front"], w["right"], _xfer_front, _xfer_lat_f if w["front"] else _xfer_lat_r,
				_n_front, _n_rear), 0.0)
		elif _s7 and (_s7_xfer_drv != 0.0 or _s7_xlat_f != 0.0 or _s7_xlat_r != 0.0):
			# (round 7) the drive's moment the shorter arm takes off the springs reaches the tyres through the links (last
			# step's): their loads under drive are as before, only the body's squat is the game's; (round 7b) the same for
			# the side force's roll
			load = maxf(load + xfer_share(w["front"], w["right"], _s7_xfer_drv, _s7_xlat_f if w["front"] else _s7_xlat_r,
				_n_front, _n_rear), 0.0)
		var wf := fwd.rotated(up, -steer_w)
		wf = (wf - n * wf.dot(n)).normalized()
		var wr := wf.cross(n).normalized()
		var vc := v + angular_velocity.cross(p - com)
		var v_long := vc.dot(wf)
		var v_lat := vc.dot(wr)
		# slip angle with tyre relaxation over fTractionSpringDeltaMax
		# cars: the slip is lateral velocity over the forward speed capped at
		# VehicleHandling.SLIP_REF_SPEED (high-speed steering fit)
		var v_ref := absf(v_long) if is_bike or _r27_steer or fit else minf(absf(v_long), _slip_vref)
		var a_target := atan2(v_lat, maxf(v_ref, 0.5))
		var k_relax := clampf(vc.length() * dt / hd.relax_len, 0.0, 1.0)
		w["alpha"] = lerpf(float(w["alpha"]), a_target, k_relax)
		var a: float = w["alpha"]
		# tyre load sensitivity (FITTED, VehicleHandling.LOAD_SENS): grip per unit load
		# falls as the load rises, so load transfer (braking) does not make the car oversteer
		var grip: float = float(w["grip"]) * pow(maxf(load, 1.0) / n0, -VehicleHandling.LOAD_SENS) * grip_scale
		var rear: bool = not w["front"]
		var sliding_rear := handbrake and rear and not hd.has_hf(VehicleHandling.HF_NO_HANDBRAKE)
		var mu_lat := (_hb_lat(absf(a)) if sliding_rear else hd.lateral_mu(absf(a))) * grip
		if fit:
			mu_lat = hd.lateral_mu_fit(absf(a), (gain_steered * pow(maxf(cos(steer_w), 0.5), -_lat_cos_p) if _lat_cos else gain_steered) if ax != 0.0 else gain_fixed) * grip
		var wr_f := wr
		if fit and _r5_lat_dir and _p2 and ax != 0.0:
			# (round 5) while a steered tyre grips, its side force leans from across the wheel towards across its path
			# (VehicleHandling.LAT_DIR_K: the game's turns cost a half to a tenth of the speed ours did); sliding, across the wheel
			var kd := clampf(gain_steered / maxf(gain_fixed, 0.01), 0.0, 1.0)
			kd = lerpf(1.0, kd, _lat_dir_k * (smoothstep(_r6_dir_v0, _r6_dir_v1, vabs) if _r6_dir_v1 > _r6_dir_v0 else 1.0))
			if _r5_lat_clamp:
				# the slip left between the force's direction and the path: the fixed axle's for the same force, at most its peak's
				var left := minf(absf(a) * kd, hd.slip_peak / maxf(gain_fixed, 0.01))
				wr_f = wr.rotated(n, -signf(a) * (absf(a) - left))
				if absf(a) * gain_steered > hd.slip_peak and _lat_clamp_mu:
					mu_lat = hd.mu_max * grip
			else:
				kd = lerpf(kd, 1.0, smoothstep(_lat_dir_sat, _lat_dir_sat + 0.4, absf(a) * gain_steered / hd.slip_peak))
				wr_f = wr.rotated(n, -a * (1.0 - kd))
			if _lat_peak_k != 1.0:
				mu_lat = minf(mu_lat * _lat_peak_k, maxf(mu_lat, hd.mu_max * grip * _lat_peak_k))
		var f_lat := -signf(a) * mu_lat * load
		# low speed: lateral velocity is taken out directly (no slip-angle jitter)
		var ls := clampf(1.0 - vc.length() / 2.0, 0.0, 1.0)
		if ls > 0.0:
			f_lat = lerpf(f_lat, clampf(-v_lat * m_w / dt * 0.5, -mu_lat * load, mu_lat * load), ls)
		# camber thrust from body roll (fCamberStiffnesss)
		if is_bike and not _old_bike:
			# a leaning bike's tyres push towards the lean (camber thrust): load x
			# tan(lean) is the whole lateral force of the balanced turn, so a bike
			# holding its lean corners without sliding its tyres. Before the feel round
			# the cars' camber term (sin(roll), pushing away from the lean) applied:
			# at full input the bagger slid (body slip 18-27 deg, 24 -> 14 m/s in 4 s)
			f_lat += -load * tan(clampf(roll, -1.2, 1.2)) * smoothstep(BIKE_COORD_SPEED * 0.25, BIKE_COORD_SPEED * 0.75, vabs)
		else:
			f_lat += hd.camber_stiffness * load * sin(roll) * 0.5
		# longitudinal: drive, brakes, handbrake, rolling resistance
		var f_long := 0.0
		var f_brk := 0.0   # the footbrake's part of f_long (see BRAKE_PITCH_K)
		var axle_share := hd.drive_front if w["front"] else 1.0 - hd.drive_front
		var n_axle := driven_f if w["front"] else driven_r
		if n_axle > 0 and axle_share > 0.0:
			f_long += drive_total * axle_share / float(n_axle)
		var b := _brake_input()
		if b > 0.0:
			var share := hd.brake_front if w["front"] else 1.0 - hd.brake_front
			if _n_front == 0 or _n_rear == 0:
				share = 0.5
			var fb := hd.brake_accel * mass * share / float(maxi(_n_front if w["front"] else _n_rear, 1)) * b
			if _p2 and _r3:
				fb *= VehicleHandling.BRAKE_K_FIT / VehicleHandling.BRAKE_K   # (round 3: the pedal's own share, VehicleHandling)
			# the footbrake does not lock a wheel (no skid from braking in a straight line):
			# limited to 95 % of the tyre's grip (FITTED: an implicit ABS)
			var mu_b := hd.mu_max
			if _p2 and _r5_brake_cap:
				# (round 5) under about 5 m/s the game's full stops fall to fTractionCurveMin (comet2 0.78, dominator 0.77 of
				# fTractionCurveMax there: 0.94-0.96 of their fTractionCurveMin)
				mu_b = lerpf(mu_b, minf(mu_b, hd.mu_min * VehicleHandling.BRAKE_CAP_SLOW / _brake_grip), clampf((VehicleHandling.BRAKE_SLOW_V - absf(speed)) / 1.5, 0.0, 1.0))
			fb = minf(fb, mu_b * grip * load * _brake_grip)
			f_brk = -clampf(v_long * m_w / dt, -fb, fb)
			f_long += f_brk
		if sliding_rear:
			var fh := hd.handbrake * _k("QC_HB_K", HB_K_BIKE if is_bike else 1.0) * mass * 0.5 / float(maxi(_n_rear, 1))
			if _p2 and _hb_fit:
				# (round 2) the handbrake's stop is fTractionCurveMin x HB_SHARE x g whatever fHandBrakeForce is
				# (VehicleHandling.HB_SHARE), shared by the rear wheels; it pitches the body as the footbrake does
				fh = hd.mu_min * VehicleHandling.HB_SHARE * mass * VehicleHandling.G / float(maxi(_n_rear, 1))
				if _r3:
					# (round 3, nine cars) fTractionCurveMax x HB_SHARE_MAX holds closer than the share of fTractionCurveMin
					fh = hd.mu_max * VehicleHandling.HB_SHARE_MAX * mass * VehicleHandling.G / float(maxi(_n_rear, 1))
				f_brk -= clampf(v_long * m_w / dt, -fh, fh)
			f_long -= clampf(v_long * m_w / dt, -fh, fh)
		f_long -= clampf(v_long * 10.0, -1.0, 1.0) * VehicleHandling.ROLLING * m_w
		# friction circle (peak: fTractionCurveMax; beyond it the tyre slides at fTractionCurveMin)
		var mu_long := hd.mu_max * grip
		var spin_grip := 1.0
		var spun := 0.0
		var pedal := (brake if gear < 0 else throttle) if _p2 else throttle   # (round 2: reverse spins its wheels too)
		if axle_share > 0.0 and pedal > 0.0:
			# fLowSpeedTractionLossMult: driven wheels lose grip at low speed under throttle (FITTED shape)
			mu_long *= 1.0 - 0.4 * hd.low_speed_loss * clampf(1.0 - absf(v_long) / 8.0, 0.0, 1.0) * throttle
			if ls_fit:
				# (an option, QC_LS_FIT=1) the game's launch: VehicleHandling.launch_grip
				if _p2 and _r4_ls_over:
					spin_grip = VehicleHandling.launch_grip(absf(v_long), VehicleHandling.launch_mult5(hd.low_speed_loss) if _r5_ls_over else VehicleHandling.launch_mult(hd.low_speed_loss), pedal, 2.0)
				else:
					spin_grip = VehicleHandling.launch_grip(absf(v_long), hd.low_speed_loss, pedal)
				if _ls_circle:
					mu_long = hd.mu_max * grip * spin_grip
				else:
					# the spinning wheel's forward force alone is held to the launch's grip; its side force keeps the
					# tyre's whole circle (with both under the reduced circle the slow full-throttle turns of the
					# 10-20 logs lost 38 % of their lateral g)
					var cap := hd.mu_max * grip * spin_grip * load
					if _r5_ls_static and float(w.get("static_load", 0.0)) > load:
						# (round 5) ... of at least the wheel's standing load: the game's front-drive cars and its rear-drive cars
						# in reverse pull as if the drive took no load off their driven wheels
						cap = hd.mu_max * float(w["grip"]) * grip_scale * spin_grip * float(w["static_load"])
					if _r4_ls_awd and hd.drive_front > 0.0 and hd.drive_front < 1.0 and _n_front > 0 and _n_rear > 0:
						# (round 4) both axles driven: the launch's grip is the whole car's, shared as the drive is (the game's
						# bodhi2, sandking and picador do not spin an axle where each axle on its own load would)
						cap = hd.mu_max * spin_grip * mass * VehicleHandling.G * axle_share / float(maxi(n_axle, 1))
					if absf(f_long) > cap:
						spun = clampf(absf(f_long) / maxf(cap, 1.0) - 1.0, 0.0, 1.0)
						f_long = clampf(f_long, -cap, cap)
					spin_grip = 1.0
		if (_r6_pwr_k > 0.0 or _r6_pwr_k_awd > 0.0) and _p2 and axle_share > 0.0 and gear >= _r6_pwr_gear and throttle > 0.0 and not sliding_rear:
			# (round 6) a driven wheel under power gives up side grip faster than the tyre's circle asks (VehicleHandling.PWR_SLIDE_K)
			var f_drv := maxf(f_long - f_brk, 0.0)
			var use := (_r6_pwr_k_awd if hd.drive_front > 0.0 and hd.drive_front < 1.0 else _r6_pwr_k) * f_drv / maxf(hd.mu_max * grip * load, 1.0)
			var keep := sqrt(maxf(1.0 - use * use, _r6_pwr_floor * _r6_pwr_floor))
			f_lat *= lerpf(1.0, keep, smoothstep(_r6_pwr_v0, _r6_pwr_v0 + VehicleHandling.PWR_SLIDE_V1 - VehicleHandling.PWR_SLIDE_V0, absf(v_long)))
		if _r7_spin and _p2 and axle_share > 0.0 and gear >= 1 and throttle > 0.0 and b <= 0.0 and not sliding_rear:
			# (round 7) a driven wheel asked for more drive than its circle leaves beside its side force spins up and slides:
			# the force falls to fTractionCurveMin's and points along the slip, mostly forwards (the wheel over-runs the road
			# by PWR_SPIN_SLIP of the speed), so its side grip collapses: the rear-drive car's tail steps out under power, the
			# front-drive car runs wide (VehicleHandling.PWR_SPIN_*)
			var f_drv7s := f_long - f_brk
			var f_cap7 := mu_long * load
			var avail7 := sqrt(maxf(f_cap7 * f_cap7 - f_lat * f_lat, 0.0))
			if f_drv7s > avail7 * _r7_spin_k and f_drv7s > 0.0:
				var f_slide7 := hd.mu_min * grip * load
				var vs7 := VehicleHandling.PWR_SPIN_SLIP * maxf(absf(v_long), 1.0)
				var vn7 := sqrt(vs7 * vs7 + v_lat * v_lat)
				f_long = f_brk + minf(f_drv7s, f_slide7 * vs7 / vn7)
				f_lat = -signf(v_lat) * f_slide7 * absf(v_lat) / vn7
				spun = maxf(spun, 0.5)
		var f_max := mu_long * load
		var f_mag := sqrt(f_lat * f_lat + f_long * f_long)
		w["slip"] = spun
		if f_mag > f_max and f_mag > 0.0:
			var slide := hd.mu_min * grip * load * spin_grip
			var s := maxf(slide, minf(f_max, f_mag)) / f_mag if f_mag > f_max * 1.15 else f_max / f_mag
			if _r6_comb and _p2 and slide < f_max and not sliding_rear and (b > 0.0 or _r6_comb_drive):
				# (round 6) past the circle the tyre slides: from its peak to fTractionCurveMin over COMB_MIN_BAND of the peak
				s = lerpf(f_max, slide, smoothstep(1.0, 1.0 + _r6_comb_band, f_mag / f_max)) / f_mag
			w["slip"] = maxf(spun, clampf(f_mag / maxf(f_max, 1.0) - 1.0, 0.0, 1.0))
			f_lat *= s
			f_long *= s
			f_brk *= s
		if b > 0.0:
			brk_sum += f_brk * signf(speed + 0.001) * signf(v_long + 0.001)
		# lateral force at the roll-centre height above the road (fRollCentreHeight*)
		# bikes (since the steering fit): at the centre of mass's height, so the turn
		# itself does not roll the bike out of it; the lean is the lean controller's
		# (the game's bagger leans into the turn from the first frame, never out)
		var rc_h := (com - p).dot(n) if is_bike and not _bike_lean_led() and not _old_bike else float(w["rc"])
		if not is_bike and not _r27_steer:
			# cars (high-speed steering fit): the roll arm (centre of mass above the
			# roll centre) x VehicleHandling.ROLL_ARM_K
			var h_cg := (com - p).dot(n)
			if _s7 and _s7_lat > 0.0:
				# (round 7) the side force's arm over the centre of mass: VehicleHandling.susp7_arm
				rc_h = h_cg - VehicleHandling.susp7_arm(h_cg, rc_h, _s7_lat)
			elif _roll_rc_k >= 0.0:
				rc_h = h_cg - rc_h * _roll_rc_k
			else:
				rc_h = h_cg - (h_cg - rc_h) * _roll_arm_k
			if not _old_roll and kind in ["car", "bike", "boat"]:   # (not is_bike here: cars, quads, amphibians)
				# (vehicles round 10-26: 4x4s rolling over on a turn) the rolling arm stays under the one that would
				# tip the vehicle at its tyres' peak grip x ROLL_SAFETY: the game's vehicles do not roll on flat
				# ground from cornering alone (the 10-20 drive logs: sandking2 4.5 g, bjxl 3.4 g, tailgater 4.4 g
				# peaks, roll at most 8-11 deg). Low cars are unaffected (tailgater 0.195 m of arm, the cap 0.257);
				# the tall ones are held: rebel 0.55 -> 0.34 m, sandking 0.62 -> 0.44 m.
				var arm_max := float(w["half_track"]) / maxf(hd.mu_max * _roll_safety, 0.1)
				rc_h = maxf(rc_h, h_cg - arm_max)
		if _s7:
			# (round 7) every force of the tyre in one push at the contact and one torque: the side force at rc_h, the
			# brakes' and the drive's at their own arms over the centre of mass (VehicleHandling.susp7_arm)
			var f_side := wr_f * f_lat
			if _lat_body and fit and ax != 0.0:
				var bf7 := fwd - n * fwd.dot(n)
				f_side = bf7.normalized().cross(n).normalized() * f_lat
			var h7 := (com - p).dot(n)
			var lever7 := maxf(h7 - _s7_rc * float(w["rc"]), 0.0)   # (VehicleHandling.susp7_arm, inline)
			var hb7 := h7 - _s7_brk * lever7
			var hd7 := h7 - _s7_drv * lever7
			var f_drv7 := f_long - f_brk
			apply_force(f_side + wf * f_long + n_spring * load_s, p - global_position)
			var rc_h7 := rc_h
			if _s7b_lat > 0.0:
				# (round 7b) the side force rolls the body on its own lever, _s7b_lat x (h - SUSP7_RC x the roll centre)
				# (the game's roll per g on 11 cars: VehicleHandling.SUSP7B_LAT); the tyres' side load transfer stays
				# the one of the old line (rc_h, capped by ROLL_SAFETY) through the links: the difference goes to the next
				# step's loads, outer against inner on this axle
				var arm7b := _s7b_lat * lever7
				if _s7c_dh != 0.0:
					# (round 7c) ... measured from the hull box centre's height, not the fragment cg's (VehicleHandling.SUSP7C_LAT)
					arm7b = _s7b_lat * maxf(h7 + _s7c_dh - _s7_rc * float(w["rc"]), 0.0)
				if not _old_roll:
					# ... under the same rolling arm's cap as before (ROLL_SAFETY): uncapped, the tall cars rolled 20-32 % over the
					# game's (mule, sandking) where capped they are 0-21 %
					arm7b = minf(arm7b, float(w["half_track"]) / maxf(hd.mu_max * _roll_safety, 0.1))
				rc_h7 = h7 - arm7b
				var tw7b := 2.0 * float(w["half_track"])
				if w["front"]:
					xf_lat7_f += f_lat * (rc_h7 - rc_h) / tw7b
				else:
					xf_lat7_r += f_lat * (rc_h7 - rc_h) / tw7b
			var t_brk7 := f_brk * hb7
			apply_torque(n.cross(f_side) * rc_h7 + n.cross(wf) * (t_brk7 + f_drv7 * hd7))
			xf_drv7 -= f_drv7 * hd7
			if xfer:
				xf_front -= t_brk7 + f_drv7 * hd7
				var tw7 := 2.0 * float(w["half_track"])
				if w["front"]:
					xf_lat_f += f_lat * rc_h / tw7
				else:
					xf_lat_r += f_lat * rc_h / tw7
		elif _lat_body and fit and ax != 0.0:
			# (round 4) a steered wheel's side force pushes across the BODY, not across the wheel: none of it is lost to
			# the wheel's angle and none of it slows the car (VehicleHandling.LAT_BODY)
			var bf := fwd - n * fwd.dot(n)
			apply_force(bf.normalized().cross(n).normalized() * f_lat, p + n * rc_h - global_position)
		else:
			apply_force(wr_f * f_lat, p + n * rc_h - global_position)
		if xfer and not _s7:
			# the part of the lateral force's rolling moment the raised line of action takes off the springs goes
			# to the tyres through the links (next step's loads)
			var tw := 2.0 * float(w["half_track"])
			if w["front"]:
				xf_lat_f += f_lat * rc_h / tw
			else:
				xf_lat_r += f_lat * rc_h / tw
		if _s7:
			pass   # (round 7: applied above)
		elif front_light and not w["front"] and f_long - f_brk > 0.0:
			# (vehicles round 10-26) the drive lifting the front off the road (the BF Injection, the golf caddy
			# flipped over backwards at launch): the drive's pitching arm shrinks to BRAKE_PITCH_K's, as the brake's.
			# The game's cars do not wheelie (strHandlingFlags LOW_SPEED_WHEELIES is not applied); QC_OLD_LAUNCH=1: off
			var h_d := (com - p).dot(n)
			apply_force(wf * f_brk + n_spring * load_s, p - global_position)
			apply_force(wf * (f_long - f_brk), p + n * (h_d * (1.0 - _brake_pitch_k)) - global_position)
			xf_front -= (f_long - f_brk) * h_d * (1.0 - _brake_pitch_k)
		elif f_brk != 0.0 and kind == "car" and not is_bike and not _old_brake:
			# the brake's pitching arm: BRAKE_PITCH_K of the centre of mass's height above the road (the rest of
			# the force acts at the centre of mass's height)
			var h_b := (com - p).dot(n)
			apply_force(wf * (f_long - f_brk) + n_spring * load_s, p - global_position)
			apply_force(wf * f_brk, p + n * (h_b * (1.0 - _brake_pitch_k)) - global_position)
			xf_front -= f_brk * h_b * (1.0 - _brake_pitch_k)
		else:
			apply_force(wf * f_long + n_spring * load_s, p - global_position)
		# wheel spin for the visuals (+ wheelspin when the drive exceeds grip)
		var omega := v_long / r
		if axle_share > 0.0 and float(w["slip"]) > 0.0 and throttle > 0.0:
			omega += signf(speed + 0.01) * float(w["slip"]) * 30.0
		w["omega"] = omega
		w["spin"] = fposmod(float(w["spin"]) + omega * dt, TAU)
	_xfer_front = xf_front / wheelbase if xfer else 0.0
	_s7_xfer_drv = xf_drv7 / wheelbase if _s7 and not xfer and wheelbase > 0.1 and _n_front > 0 and _n_rear > 0 else 0.0
	_s7_xlat_f = xf_lat7_f if _s7 and not xfer else 0.0
	_s7_xlat_r = xf_lat7_r if _s7 and not xfer else 0.0
	_xfer_lat_f = xf_lat_f if xfer else 0.0
	_xfer_lat_r = xf_lat_r if xfer else 0.0
	if _p2 and _r3 and brake > 0.0 and throttle <= 0.01 and gear >= 0 and not handbrake and wheels.any(func(w): return w["contact"]):
		# (round 3) the lift-off's slowing goes on under the footbrake, on top of what the tyres' limit lets the
		# brakes do (through the driven wheels it was lost in their limit: the tailgater's half pedal fell 10 %)
		var coast_add := VehicleHandling.COAST_DECEL
		if _r4_brake_cap:
			# (round 4) ... but only up to the car's limit: where the pedal asks more than the tyres give, the game's
			# cars stop at about fTractionCurveMin x BRAKE_CAP_MIN x g (plus their drag), not at the tyres' limit plus
			# the lift-off rate (VehicleHandling.BRAKE_CAP_MIN; QC_BRAKE_CAP=0: round 3, no limit)
			var lim := hd.mu_min * VehicleHandling.BRAKE_CAP_MIN
			if _r5_brake_cap:
				# (round 5: comet2, dominator, banshee) the limit follows fTractionCurveMax, a little lower when the stop began
				# in first or second gear, and fTractionCurveMin near the stop
				lim = (hd.mu_max * VehicleHandling.BRAKE_CAP_MAX + hd.mu_min * VehicleHandling.BRAKE_CAP_MIN5) * (VehicleHandling.BRAKE_CAP_LOW if _brake_low else 1.0)
				lim = lerpf(lim, minf(lim, hd.mu_min * VehicleHandling.BRAKE_CAP_SLOW), clampf((VehicleHandling.BRAKE_SLOW_V - absf(speed)) / 1.5, 0.0, 1.0))
			coast_add = clampf(lim * VehicleHandling.G - maxf(-brk_sum, 0.0) / mass, 0.0, coast_add)
		if not _r4_brake_engine:
			coast_add = 0.0   # (QC_BRAKE_ENGINE=0: nothing but the brakes under the pedal)
		apply_central_force(-fwd * coast_add * mass * clampf(speed, 0.0, 1.0))
	# 4. aerodynamics: drag (fInitialDragCoeff) and downforce
	apply_central_force(-v * vabs * hd.drag * mass)
	var on_ground := wheels.any(func(w): return w["contact"])
	if on_ground:
		apply_force(-up * VehicleHandling.DOWNFORCE_K * (1.0 + hd.downforce_mod) * mass * speed * speed, com - global_position)
	if kind == "car":
		_flip_assist()
		_flap_parts(dt)
	if is_bike and not knocked_down:
		_bike_balance(dt, vabs)

var _base_com := Vector3.ZERO
var _base_inertia := Vector3.ZERO

## A bike's tightest turn, as lateral g: until the handling-fit round the lesser of tan(fMaxBankAngle) (the lean of a
## balanced turn) and the tyres' grip (QC_BIKE_LAT_K unset); with QC_BIKE_LAT_K, that share of the grip alone (the
## game's bikes corner at 1.5-3.9 g leaning only 14-30 deg: their lean does not set the turn).
## FITTED (10-20 drive logs): the whole grip (QC_BIKE_LAT_K < 0: the old min(tan(bank), grip))
const BIKE_LAT_K := 1.0
func _bike_lat(bank: float) -> float:
	var k := _k("QC_BIKE_LAT_K", BIKE_LAT_K)
	return minf(tan(bank), hd.mu_max) if k < 0.0 else hd.mu_max * k

## FITTED (10-20 drive logs): a bike's handbrake (its rear brake) x 2.5: the game's bikes stop at 1.7-1.85 g on it,
## ours at 0.6-0.7 g (the car rule: the rear axle's half of the mass x fHandBrakeForce g)
const HB_K_BIKE := 2.5

## The rear tyres' side grip with the handbrake on: until the handling-fit round a flat fTractionCurveMin x 0.6
## (QC_HB_LAT_K < 0 restores it); otherwise the normal lateral curve x HB_LAT_K.
## FITTED (10-20 drive logs, 22 car logs re-anchored: handbrake segments' yaw 1.64 -> 1.12 x the game's, RMS yaw 24.0 -> 12.5
## deg/s; 1.2: 0.93 x but more drift): the rear's normal lateral curve x 1.0 with the handbrake on
const HB_LAT_K := 1.0
func _hb_lat(a: float) -> float:
	var k := _k("QC_HB_LAT_K", HB_LAT_K)
	if k < 0.0:
		return hd.mu_min * 0.6
	return hd.lateral_mu(a) * k

## A bike's rider is part of the moving mass (80 kg, ASSUMED: the ped's own mass is
## not read), seated RIDER_COM_UP above seat_f: mass, centre of mass and inertia
## (parallel axes) of bike + rider. Until the feel round (headset 2026-10-14) the
## rider was a constant 785 N pushed down on the seat with the bike's own 230 kg
## (bagger) of inertia: the springs sat 2.5 cm from the 5 cm bump stop, and 3 cm
## road seams at 20 m/s hit it: pitch rate RMS 34 deg/s, vertical 18 m/s2 at the
## eye (tailgater 1.6 deg/s, 2.9 m/s2).
const RIDER_COM_UP := 0.3

func _apply_rider_mass() -> void:
	if not is_bike or hd == null or model == null or _base_inertia == Vector3.ZERO:
		return
	var mr := _env_f("QC_RIDER_MASS", RIDER_MASS) if rider else 0.0
	var mb := hd.mass
	var seat := model.bone_position("seat_f") if model.bone_index("seat_f") >= 0 else _base_com
	var pr := seat + Vector3.UP * RIDER_COM_UP
	var com := (_base_com * mb + pr * mr) / (mb + mr)
	var db := _base_com - com
	var dr := pr - com
	mass = mb + mr
	center_of_mass = com
	_rider_com_z = com.z
	inertia = _base_inertia + Vector3(mb * (db.y * db.y + db.z * db.z) + mr * (dr.y * dr.y + dr.z * dr.z),
		mb * (db.x * db.x + db.z * db.z) + mr * (dr.x * dr.x + dr.z * dr.z),
		mb * (db.x * db.x + db.y * db.y) + mr * (dr.x * dr.x + dr.y * dr.y))

## Boats / subs / aircraft: rotor spin-up and the class's forces (VehicleDynamics).
func _special(dt: float) -> void:
	# (vehicles round 10-26: a dead engine (engine health <= 0: on fire, wrecked) or a stall drives no rotor or
	# propeller: they run down, so a destroyed jet no longer flies on)
	var alive := engine_alive() and not stalled and not fuel_empty and not drowned
	if kind in ["heli", "plane"]:
		rotor_spin = move_toward(rotor_spin, 1.0 if alive and (rider or throttle > 0.0) else 0.0, dt / VehicleDynamics.spin_up_s(self))
	elif kind in ["boat", "sub"]:
		rotor_spin = move_toward(rotor_spin, absf(throttle - brake) if alive else 0.0, dt * 2.0)
	rotor_angle = fposmod(rotor_angle + rotor_spin * dt * (TAU * 5.0), TAU)
	match kind:
		"boat":
			VehicleDynamics.boat(self, dt)
		"sub":
			VehicleDynamics.sub(self, dt)
		"heli":
			VehicleDynamics.heli(self, dt)
		"plane":
			VehicleDynamics.plane(self, dt)

## The model has a retractable landing gear (its gear_f / gear_rl / gear_rr bones: the Lazer, Cuban 800, Titan, jets;
## the Duster, Mammatus and Stuntplane have none and keep theirs down).
func retractable_gear() -> bool:
	return model != null and (model.bone_index("gear_f") >= 0 or model.bone_index("gear_rl") >= 0 or model.bone_index("gear_rr") >= 0)

## An amphibious vehicle (VEHICLE_TYPE_AMPHIBIOUS_AUTOMOBILE / _QUADBIKE: the APC, the Blazer5): its wheels drive it on
## land (the cars' physics) and its hull floats it in water (VehicleDynamics.boat). Until the vehicles round 10-26 it
## took the boats' path alone: the APC never moved on land (the sweep: top speed 0).
func amphibious() -> bool:
	return model != null and str(model.manifest.get("type", "")).begins_with("VEHICLE_TYPE_AMPHIBIOUS")

## A handling value (handling.meta CHandlingData field) as a float.
func hd_values_f(key: String, dflt: float) -> float:
	var v = model.manifest.get("handling", {}).get("values", {}).get(key, dflt)
	return float(v) if typeof(v) in [TYPE_FLOAT, TYPE_INT] else dflt

func _settle_on_ground() -> void:
	# floating vehicles: released where they are (the water holds them)
	if (kind in ["boat", "sub"] and not amphibious()) or wheels.is_empty():
		wait_for_ground = false
		freeze = false
		return
	freeze = true
	var p := global_position
	# a streamed world: wait until the collision under the vehicle is in (else
	# the ray can find a lower surface, e.g. a tunnel, before the road arrives)
	var qw := get_tree().root.find_child("QuestWorld", true, false)
	if qw != null and qw.get("streamer") != null and not qw.streamer.collision_ready_at(p):
		return
	var q := PhysicsRayQueryParameters3D.create(p + Vector3.UP * 3.0, p + Vector3.DOWN * 200.0)
	q.exclude = _ray_exclude
	q.hit_back_faces = true
	var hit := get_world_3d().direct_space_state.intersect_ray(q)
	if hit.is_empty():
		return
	var lowest := INF
	for w in wheels:
		lowest = minf(lowest, float(w["pos"].y) + float(w["rest"]) - float(w["radius"]))
	global_position = Vector3(p.x, hit["position"].y - lowest + 0.01, p.z)
	wait_for_ground = false
	freeze = false

## Impacts from the physics contacts: a contact whose closing speed along its
## normal exceeds IMPACT_MIN_SPEED dents the body there (shader deformation,
## GtaVehicleModel.add_dent), costs health, may shatter the nearest window
## (> 8 m/s within 0.9 m) and unlatch a door / the bonnet / the boot
## (> 10 m/s within 0.9 m: opens a little). Road contacts (normal mostly up
## under the body) are not impacts.
func _integrate_forces(state: PhysicsDirectBodyState3D) -> void:
	var t_if := Time.get_ticks_usec()
	_integrate(state)
	# (perf round 11: inside the physics server's step, which the frame probe can only call "physics step")
	FrameProbe.add("veh.integrate", Time.get_ticks_usec() - t_if)

func _integrate(state: PhysicsDirectBodyState3D) -> void:
	if not _ready_physics or wait_for_ground or kind == "train":   # coupled carriages touch: no impacts
		return
	scrape_v = 0.0
	# a non-physical kick (10-20 headset 6:52: an interior's collision streamed in around the moving car, the solver
	# pushed it out at 390 m/s and it flew 80 m up): no contact changes a car's speed by MAX_DV_TICK in one step (a
	# 50 m/s head-on into a wall is ~55), so such a step keeps the previous velocities and makes no impact
	if _pre_set and not freeze and _kick_guard and (state.linear_velocity - _pre_v).length() > MAX_DV_TICK:
		push_warning("[vehicle] %s: %.0f m/s velocity change in one step (a depenetration kick): ignored" % [
			model_name, (state.linear_velocity - _pre_v).length()])
		state.linear_velocity = _pre_v
		state.angular_velocity = _pre_w
		state.transform = _xf_prev   # (the step already moved it with the kick)
		kicks += 1
		return
	_pre_set = true
	if state.get_contact_count() == 0:
		_pre_v = state.linear_velocity
		_pre_w = state.angular_velocity
		return
	var now := Time.get_ticks_msec() / 1000.0
	# one hit per touched body and side of the car per step (vehicle damage round: every contact point of a face
	# counted as its own hit, 4-8 per crash, and a contact that slid into the next 0.5 m cell hit again 44 ms later)
	var best := {}   # hit key -> [dv, local point, local normal, closing speed]
	for i in state.get_contact_count():
		var other := state.get_contact_collider_object(i)
		if other is PhysicalBone3D:
			continue   # (a ragdoll's body: soft, never a body impact; PedImpacts handles the hit)
		var n := state.get_contact_local_normal(i)          # world-space normal, pointing at this body
		var pos := state.get_contact_local_position(i)      # world-space point
		# closing speed before the solver resolved the contact (the previous step's
		# velocity at the point): the post-contact velocity reads ~40 % low
		var r := pos - state.transform * state.center_of_mass_local
		var pre := _pre_v + _pre_w.cross(r) - state.get_contact_collider_velocity_at_position(i)
		var v_n := -pre.dot(n)
		scrape_v = maxf(scrape_v, (pre + n * v_n).length())   # the sliding part (audio: scrape loop)
		var local_n := global_basis.inverse() * n
		if local_n.y > 0.7 and not (kind in ["plane", "heli"] and v_n >= AIRCRAFT_CRASH_DV):
			continue   # the ground under the car (a hard landing is not a body impact; an aircraft falling onto its belly is)
		if is_bike and n.y > 0.7 and v_n < BIKE_GROUND_DV and not _old_bike_damage:
			continue   # a bike down on its side meeting the ground (tipping over, sliding): no body impact below BIKE_GROUND_DV
		var key := hit_key(state.get_contact_collider_id(i), local_n)
		if _hits.has(key):
			if now - float(_hits[key][0]) < HIT_WINDOW_S:
				_hits[key][0] = now   # still touching: the same hit (sliding along, pushing against)
			else:
				_hits.erase(key)      # apart for HIT_WINDOW_S: the next contact is a new hit
		if v_n < IMPACT_MIN_SPEED or v_n > MAX_DV_TICK:
			continue   # (over MAX_DV_TICK: not a real impact; see the kick guard above)
		var dv := impact_dv(v_n, mass, other_mass(other))
		if not best.has(key) or dv > float(best[key][0]):
			best[key] = [dv, global_transform.affine_inverse() * pos, local_n, v_n]
	for key in best:
		var b: Array = best[key]
		var prev := float(_hits[key][1]) if _hits.has(key) else 0.0
		if float(b[0]) <= prev:
			_hits[key][0] = now
			continue
		_hits[key] = [now, float(b[0])]
		_impact(b[1], b[2], float(b[0]), prev)
	if _hits.size() > 16:
		for k in _hits.keys():
			if now - float(_hits[k][0]) >= HIT_WINDOW_S:
				_hits.erase(k)
	_pre_v = state.linear_velocity
	_pre_w = state.angular_velocity

## The key of one hit: the touched body and the side of this car it touches (front / back / left / right / top),
## so a front crash and a later side swipe on the same streamed chunk are two hits.
static func hit_key(collider_id: int, local_n: Vector3) -> int:
	var a := local_n.abs()
	var side := 0
	if a.z >= a.x and a.z >= a.y:
		side = 1 if local_n.z > 0.0 else 2
	elif a.x >= a.y:
		side = 3 if local_n.x > 0.0 else 4
	else:
		side = 5
	return collider_id * 8 + side

## The touched body's mass for the impact's share: a moving (unfrozen) rigid body's own, else immovable (0 = inf).
static func other_mass(o: Object) -> float:
	if o is RigidBody3D and not (o as RigidBody3D).freeze:
		return (o as RigidBody3D).mass
	# a frozen traffic vehicle (on rails / parked) is woken by its controller on contact (TrafficKnock): its own mass
	if TrafficKnock.on() and o is GtaVehicle and (o as GtaVehicle).controller != null and (o as GtaVehicle).controller.has_method("wake_car"):
		(o as GtaVehicle).controller.call_deferred("wake_car", o)
		return (o as RigidBody3D).mass
	return 0.0

## This body's velocity change in a hit at closing speed v (m/s) along the normal: (1 + e) v m_other / (m + m_other),
## e = CAR_METAL_ELASTICITY (materials.dat); the whole (1 + e) v against the world. A truck that rams a car changes
## the car's speed far more than its own (vehicle damage round: both took the full closing speed).
static func impact_dv(v: float, m_self: float, m_other: float) -> float:
	var share := 1.0 if m_other <= 0.0 else m_other / maxf(m_self + m_other, 1.0)
	return (1.0 + CAR_METAL_ELASTICITY) * v * share

## INFERRED health lost (before the handling's multipliers) for a hit that changes the speed by dv: energy-like,
## HEALTH_K x (dv - HIT_DEAD_DV)^2, nothing below HIT_DEAD_DV (kerbs, parking bumps). See FORMATS "Vehicle damage round".
static func hit_loss(dv: float) -> float:
	var x := maxf(dv - HIT_DEAD_DV, 0.0)
	return HEALTH_K * x * x

## A hit: v is this car's velocity change (impact_dv), prev the part of it already counted for the same hit (a
## harder moment of a contact that was already touching: only the rise costs health, and the dent grows only then).
func _impact(p_local: Vector3, n_local: Vector3, v: float, prev: float = 0.0) -> void:
	impacts += 1
	if not _old_parts and kind == "car":
		model.prewarm_parts()   # (the parts' geometry cut on a worker, ready by the time one breaks off)
	var vm: Dictionary = model.manifest.get("vehicle", {})
	var map_s := maxf(float(vm.get("damageMapScale", 0.7)), 0.1)
	var off_s := float(vm.get("damageOffsetScale", 0.8))
	var deform := hd.f("fDeformationDamageMult", 0.7)
	var radius := minf(DENT_RADIUS * (1.0 + v / 20.0) / sqrt(map_s), 1.2)
	var depth := minf(v * DENT_DEPTH_K * deform, off_s * DENT_DEPTH_MAX)
	if prev > 0.0:
		depth = minf((v - prev) * DENT_DEPTH_K * deform, depth)
	if is_bike and not _old_bike_damage:
		# (vehicles and wildlife round 10-31) a bike's dent in proportion to its size (bike_dent_k): the dent constants
		# were fitted on cars, and a 250 kg bike's velocity change in a crash is several times a car's, so a 14 m/s
		# rear hit pushed a 0.6 m-radius patch of the Vader 21 cm in (the forks, bars and tank of a 0.8 m-wide bike)
		var k := bike_dent_k()
		radius *= k
		depth *= k
	# the contact normal points into this body: push the surface along it
	model.add_dent(p_local, radius, n_local.normalized(), depth)
	var loss := (hit_loss(v) - hit_loss(prev)) * hd.f("fCollisionDamageMult", 1.0)
	body_health = maxf(body_health - loss, 0.0)
	var eloss := loss * hd.f("fEngineDamageMult", 1.0) * engine_share(p_local)
	var ploss := loss * petrol_share(p_local)
	if engine_health - eloss < VehicleDamage.SMOKE_BELOW or ploss >= 1.0:
		# the damage states (smoke, the stalls, below 0 the fire and its countdown) live on VehicleDamage, made on
		# need (collisions left the engine at -1 with no node: dead, silent, no smoke, fire or explosion ever)
		var dmg := VehicleDamage.of(self)
		dmg.damage_engine(eloss)
		dmg.damage_petrol_tank(ploss)
	else:
		engine_health -= eloss
	# glass and latches near the impact
	for b in ["windscreen", "windscreen_r", "window_lf", "window_rf", "window_lr", "window_rr"]:
		if v > 8.0 and model.bone_index(b) >= 0 and model.bone_position(b).distance_to(p_local) < 0.9:
			if model.break_glass(b):
				glass_broken.emit(model.bone_position(b))
				VehicleHits.glass_fx(self, b)   # (glass round 11-03: the shards)
	for d in model.manifest.get("doors", []):
		if v > 10.0 and model.bone_position(d).distance_to(p_local) < 0.9:
			if VehicleDoorsScript.is_open(self, str(d)):
				continue   # (doors round 11-30: an open door swings under VehicleDoors, not sprung ajar)
			_ajar[d] = clampf(float(_ajar.get(d, 0.0)) + 0.12, 0.0, 0.35)
			model.set_door(d, _ajar[d])
	# feel round (headset: "no visible damage after crashes"); thresholds FITTED:
	# a hard frontal / rear hit springs the bonnet / boot (their hinge bones are far
	# from the bumper, so the 0.9 m rule above never reached them)
	var front := p_local.z < hull_min.z * 0.5 and n_local.z > 0.5
	var back := p_local.z > hull_max.z * 0.5 and n_local.z < -0.5
	for pair in [["bonnet", front], ["boot", back]]:
		if bool(pair[1]) and v > 12.0 and model.bone_index(pair[0]) >= 0 and model.manifest.get("doors", []).has(pair[0]):
			_ajar[pair[0]] = clampf(float(_ajar.get(pair[0], 0.0)) + 0.1 + (v - 12.0) * 0.02, 0.0, 0.45)
			model.set_door(pair[0], _ajar[pair[0]])
	# lamps within reach are smashed (their lens geometry collapses onto the bone)
	for b in LAMP_BONES:
		if v > 9.0 and model.bone_index(b) >= 0 and model.bone_position(b).distance_to(p_local) < radius * 0.8:
			model.break_glass(b)
	# a bumper hit hard hangs off its mounts (drops and tilts; GTA breaks it off later)
	for b in ["bumper_f", "bumper_r"]:
		if v > 11.0 and model.bone_index(b) >= 0 and model.bone_position(b).distance_to(p_local) < radius + 0.4:
			_hang[b] = minf(float(_hang.get(b, 0.0)) + (v - 11.0) / 20.0 + 0.2, 1.0)
			model.hang_part(b, _hang[b], p_local.x)
			if float(_hang[b]) >= 1.0 and not _old_parts:
				_break_off.call_deferred(b)   # (hanging by its last mount: off, vehicles round 10-26)
	# (vehicles round 10-26) the fragment parts near the hit lose health; at none they break off (_break_off)
	if not _old_parts:
		for b in PART_BONES:
			if model.bone_index(b) < 0 or model.is_detached(b):
				continue
			var reach := radius + PART_REACH
			var dd := part_centre(b).distance_to(p_local)
			if dd >= reach:
				continue
			_part_hp[b] = float(_part_hp.get(b, part_health(b))) - loss * PART_DAMAGE_K * (1.0 - dd / reach)
			if float(_part_hp[b]) <= 0.0:
				_break_off.call_deferred(b)
	damaged.emit(p_local, v)
	# (vehicles round 10-26) an aircraft hitting something hard, or with its body gone, blows up (the game's planes and
	# helicopters explode in a crash; cars burn first). INFERRED threshold AIRCRAFT_CRASH_DV of its velocity change.
	if kind in ["plane", "heli"] and (v >= AIRCRAFT_CRASH_DV or body_health <= 0.0) and not wrecked():
		VehicleDamage.of(self).explode.call_deferred()
	print("[vehicle] %s impact dv %.1f m/s (counted %.1f) at %s: dent r %.2f d %.3f, -%.0f body %.0f engine %.0f" % [model_name,
		v, prev, p_local, radius, depth, loss, body_health, engine_health])

## The engine's share of a hit at p_local (INFERRED): 1 within ENGINE_NEAR_M (along the car) of the engine
## (VehicleDamage.engine_point_of: its bone, so mid / rear engines too), down to ENGINE_FAR_SHARE a car length away.
func engine_share(p_local: Vector3) -> float:
	var e := VehicleDamage.engine_point_of(self)
	var car_len := maxf(hull_max.z - hull_min.z, 1.0)
	var d := absf(p_local.z - e.z)
	return lerpf(1.0, ENGINE_FAR_SHARE, clampf((d - ENGINE_NEAR_M) / maxf(car_len * 0.6, 0.5), 0.0, 1.0))

## The petrol tank's share (INFERRED): only hits within PETROL_NEAR_M of a petroltank bone, at PETROL_SHARE.
func petrol_share(p_local: Vector3) -> float:
	if model == null or not VehicleDamage.has_petrol_tank(self):
		return 0.0
	var pp := VehicleDamage.petrol_point_of(self)
	return PETROL_SHARE if pp.distance_to(p_local) < PETROL_NEAR_M else 0.0

const ENGINE_NEAR_M := 1.2
## Vehicles and wildlife round (10-31), bikes' damage (QC_OLD_BIKE_DAMAGE=1: before). INFERRED: the game's vehicle
## deformation offsets are relative to the model's own size (its damage map spans the bounds, damageMapScale /
## damageOffsetScale are per model), so a bike's dent is the car-fitted dent scaled by its hull width over a car's
## (BIKE_DENT_REF_W, the tailgater's 1.9 m), at least BIKE_DENT_MIN. A bike lying on the ground takes no body hit from
## it below BIKE_GROUND_DV (the game's bikes tip over and slide without denting; a hard fall above it still counts).
const BIKE_DENT_REF_W := 1.9
const BIKE_DENT_MIN := 0.3
const BIKE_GROUND_DV := 8.0
var _old_bike_damage := _env_flag("QC_OLD_BIKE_DAMAGE")

func bike_dent_k() -> float:
	return clampf((hull_max.x - hull_min.x) / BIKE_DENT_REF_W, BIKE_DENT_MIN, 1.0)
const AIRCRAFT_CRASH_DV := 18.0

## Breaking parts, vehicles round 10-26 (user: "a damaged hood must fly off as in the game, not stay on blocking the
## view"; doors, bumpers, other fragment parts). The frag data (vehexport, the fragment's physics LOD groups: read on
## tailgater, mesa, sanchez, lazer, buzzard) gives every breakable group the same strength 100, minDamageForce 100 and
## damageHealth 1000: the game breaks its vehicle parts in code, by their own health. Here each part in PART_BONES that
## the model has starts at PART_HEALTH (the groups' damageHealth, MEASURED); a hit costs the parts within the dent's
## radius + PART_REACH of their centre the hit's health loss x PART_DAMAGE_K x nearness (INFERRED scale); at 0 the
## part breaks off (GtaVehicleModel.detach_part: a free body with the fragment child's mass, thrown with the car's
## velocity at that point). A bumper hanging by its last mount (hang 1) goes too. A sprung bonnet (ajar) catches the
## wind above BONNET_FLAP_SPEED: it swings fully open (as the game's, over the windscreen) and tears off after
## BONNET_FLAP_S, or at once above BONNET_TEAR_SPEED; an ajar door swings open above DOOR_FLAP_SPEED and tears off
## above DOOR_TEAR_SPEED. INFERRED speeds and times (no capture of a bonnet tearing off yet: the vehicle_parts rows).
## QC_OLD_PARTS=1: nothing breaks off (before this round). At most MAX_LOOSE_PARTS pieces lie in the world (the
## oldest goes first), each for LOOSE_PART_S.
const PART_BONES := ["bonnet", "boot", "door_dside_f", "door_pside_f", "door_dside_r", "door_pside_r", "bumper_f", "bumper_r"]
const PART_HEALTH := 1000.0
const PART_DAMAGE_K := 3.0
const PART_REACH := 0.5
const BONNET_FLAP_SPEED := 15.0
const BONNET_TEAR_SPEED := 24.0
const BONNET_FLAP_S := 1.5
const DOOR_FLAP_SPEED := 18.0
const DOOR_TEAR_SPEED := 28.0
const MAX_LOOSE_PARTS := 10
const LOOSE_PART_S := 60.0
var _part_hp := {}
var _flap_t := {}
var _old_parts := _env_flag("QC_OLD_PARTS")
var parts_off: Array[String] = []
## the pieces this vehicle lost (bodies in the world; may be freed)
var loose_parts: Array = []
static var _loose: Array = []   ## [body, free time (ms)]
var _part_centres := {}

## A part's starting health: its frag group's damageHealth (manifest frag_groups, exports from this round on), else
## PART_HEALTH (the value every group read so far has).
func part_health(b: String) -> float:
	for g in model.manifest.get("frag_groups", []):
		if str(g.get("name", "")) == b and float(g.get("damage_health", 0.0)) > 0.0:
			return float(g["damage_health"])
	return PART_HEALTH

## A part's centre in the vehicle frame (its geometry's bounds, else its bone).
func part_centre(b: String) -> Vector3:
	if _part_centres.has(b):
		return _part_centres[b]
	# (the geometry's bounds only when its mesh is already built: building it costs the main thread at the hit)
	var c := model.bone_position(b)
	var pm: Dictionary = GtaVehicleModel._part_cache.get(model_name + "/" + b, {})
	var bi := model.bone_index(b)
	if not pm.is_empty() and bi >= 0:
		c = model.skeleton.get_bone_global_rest(bi) * (pm["aabb"] as AABB).get_center()
		_part_centres[b] = c
	return c

## Main-thread round (11-10): a part that breaks before the model's cut is ready (the worker task the car's first hit
## starts: the glb read again and ~33k vertices sorted by part, 40-170 ms) waited for that task on the main thread: the
## real drive's 167 ms veh.part_off frame at its first crash (the play log's veh.integrate 94 ms). The break now waits
## for the cut instead (_break_wait, tried again each physics step: the part leaves a few frames after the hit), and
## the player's car has its cut started when the player gets in (VehicleDriver.enter_vehicle).
## QC_OLD_PART_WAIT=1: the main thread waits, as before.
var _old_part_wait := _env_flag("QC_OLD_PART_WAIT")
var _break_wait: Array[String] = []
var part_waits := 0   ## (measurement) breaks that waited for the cut

func _retry_breaks() -> void:
	if model == null or not model.parts_ready_now():
		return
	var w := _break_wait
	_break_wait = []
	for b in w:
		_break_off(b)

func _break_off(b: String) -> void:
	if model == null or not is_inside_tree() or model.is_detached(b):
		return
	# (only where the retry runs: a car whose physics callback is on, see _flap_parts; else the old wait)
	if not _old_part_wait and kind == "car" and is_physics_processing() and not model.parts_ready_now():
		if not _break_wait.has(b):
			_break_wait.append(b)
			part_waits += 1
		return
	var t0 := Time.get_ticks_usec()
	var rb := model.detach_part(b, get_parent())
	FrameProbe.add("veh.part_off", Time.get_ticks_usec() - t0)
	if rb == null:
		return
	parts_off.append(b)
	loose_parts.append(rb)
	if _ajar.has(b):
		_ajar.erase(b)
	rb.add_collision_exception_with(self)
	var p := rb.global_position
	var vel := linear_velocity + angular_velocity.cross(p - global_transform * center_of_mass)
	rb.linear_velocity = vel + global_basis.y * 1.5
	rb.angular_velocity = angular_velocity + global_basis.x * randf_range(-3.0, 3.0)
	var now := Time.get_ticks_msec()
	_loose.append([rb, now + int(LOOSE_PART_S * 1000.0)])
	while _loose.size() > MAX_LOOSE_PARTS:
		var o: Array = _loose.pop_front()
		if is_instance_valid(o[0]):
			(o[0] as Node).queue_free()
	for i in range(_loose.size() - 1, -1, -1):
		if not is_instance_valid(_loose[i][0]):
			_loose.remove_at(i)
		elif int(_loose[i][1]) < now:
			(_loose[i][0] as Node).queue_free()
			_loose.remove_at(i)
	FrameProbe.say("[vehicle] %s: the %s broke off (%.0f kg)" % [model_name, b, rb.mass])

## A sprung bonnet / door at speed (see PART_BONES' notes), each physics step.
func _flap_parts(dt: float) -> void:
	if not _break_wait.is_empty():
		_retry_breaks()
	if _old_parts or _ajar.is_empty():
		return
	var sp := absf(speed)
	for b in _ajar.keys():
		if model.is_detached(b):
			continue
		var bonnet: bool = b == "bonnet"
		var flap := BONNET_FLAP_SPEED if bonnet else DOOR_FLAP_SPEED
		var tear := BONNET_TEAR_SPEED if bonnet else DOOR_TEAR_SPEED
		if sp < flap:
			_flap_t[b] = 0.0
			continue
		_flap_t[b] = float(_flap_t.get(b, 0.0)) + dt
		model.set_door(b, minf(float(_ajar[b]) + float(_flap_t[b]) * 2.0, 1.0))
		if sp >= tear or (bonnet and float(_flap_t[b]) >= BONNET_FLAP_S):
			_break_off(b)
const PETROL_NEAR_M := 1.0
const PETROL_SHARE := 0.5

var _ajar := {}
var _hang := {}
const LAMP_BONES := ["headlight_l", "headlight_r", "taillight_l", "taillight_r", "brakelight_l", "brakelight_r",
	"indicator_lf", "indicator_rf", "indicator_lr", "indicator_rr", "reversinglight_l", "reversinglight_r"]
var _pre_v := Vector3.ZERO
var _pre_w := Vector3.ZERO
var _pre_set := false
## FITTED: the largest velocity change (m/s) one physics step may make (see _integrate_forces); and the count
const MAX_DV_TICK := 70.0
## the suspension rays' layers: everything but the ragdolls' (PedRagdoll.LAYER, layer 10)
const WHEEL_RAY_MASK := 0xFFFFFFFF & ~(1 << 9)
var kicks := 0
var _kick_guard := OS.get_environment("QC_KICK_GUARD") != "0"   ## (QC_KICK_GUARD=0: off, measurement)

## Blown up (VehicleDamage.explode: the engine destroyed): a burnt-out wreck, every lamp and siren off for good.
func wrecked() -> bool:
	return engine_health <= VehicleDamage.ENGINE_DESTROYED

## Engine still alive (engine health above zero): no drive once it is dead.
func engine_alive() -> bool:
	return engine_health > 0.0

## Engine on: alive, and started (someone at the wheel, an AI driver's
## throttle, or a script: SET_VEHICLE_ENGINE_ON). A parked, empty vehicle's
## engine is off (the reference rows: no exhaust, dials at rest).
func engine_running() -> bool:
	return engine_alive() and (engine_on or rider) and not fuel_empty and not stalled and not drowned

## A badly damaged engine (vehicle damage round, INFERRED from the native docs of GET_VEHICLE_ENGINE_HEALTH: "300:
## smoking and losing functionality"): full power down to ENGINE_WEAK_BELOW, then down to ENGINE_MIN_POWER at 0.
func engine_power_factor() -> float:
	if engine_health >= ENGINE_WEAK_BELOW:
		return 1.0
	return lerpf(ENGINE_MIN_POWER, 1.0, clampf(engine_health / ENGINE_WEAK_BELOW, 0.0, 1.0))

const ENGINE_WEAK_BELOW := 300.0
const ENGINE_MIN_POWER := 0.5
## the engine cut out (VehicleDamage: its stalls at low engine health): no drive, no engine sound, until it restarts
var stalled := false
## water round 10-27: the engine drowned (VehicleDynamics.swamped: the engine bay went under water): it never runs again
var drowned := false
## s the hull has been in the water (VehicleDynamics.swamped: the buoyancy fades as it fills)
var water_t := 0.0

func _brake_input() -> float:
	if hold_still or _parked_hold:
		return 1.0
	if kind == "plane" and VehicleDynamics.fit_on(self, "PLANE"):
		return 0.0   # (flying and boating fit 11-12: the player's plane brakes and backs up in VehicleDynamics._plane_fit)
	return throttle if gear < 0 else brake

## Held where it stands (VehicleDriver, while the animated entry / exit plays): full brakes, no drive, no gear change.
var hold_still := false

## Steering and braking fit (11-11): QC_OLD_HANDLING_1111=1 restores the handling before the round (read when the
## vehicle is made, as the other knobs).
var _old_1111 := _env_flag("QC_OLD_HANDLING_1111")
## The physics frame at which the player's own inputs last drove this vehicle (VehicleDriver._controls, the fit's
## replays): what is the player's alone (the game's pad steering rate) applies while it is recent, so a car the
## traffic or a script drives is untouched, and a car the player has left goes back by itself.
var player_frame := -1000000
const PLAYER_FRAMES := 12

func player_driven() -> bool:
	return Engine.get_physics_frames() - player_frame <= PLAYER_FRAMES

func mark_player_driven() -> void:
	player_frame = Engine.get_physics_frames()

## The 11-11 lateral tyre law (VehicleHandling.lat_gain) for the player's cars (QC_HANDLING_1111_ALL=1: every car,
## the traffic's and the scripts' too; QC_LAT_FIT=0: off, the curve of the rounds before for everyone).
var _lat_fit := OS.get_environment("QC_LAT_FIT") != "0"
var _yaw_fit_k := _env_f("QC_YAW_FIT_K", VehicleHandling.YAW_INERTIA_K_FIT) / VehicleHandling.YAW_INERTIA_K
var _yaw_k_now := 1.0
## The game's launch traction (VehicleHandling.launch_grip), an option, OFF: QC_LS_FIT=1.
var _ls_fit := OS.get_environment("QC_LS_FIT") != "0"
## Round 2 (the real game's telemetry rows): the handbrake (QC_HB_FIT=0: before), first gear's push and reverse
## (QC_GEAR1_FIT=0: before); QC_OLD_HANDLING_R2=1: round 1 as it stood (with QC_LS_FIT=0).
var _r2 := not _env_flag("QC_OLD_HANDLING_R2")
var _hb_fit := OS.get_environment("QC_HB_FIT") != "0"
var _g1_fit := OS.get_environment("QC_GEAR1_FIT") != "0"
var _p2 := false
## Round 3 (the second set of rows): the pedal's law, the lift-off, the handbrake's share; QC_OLD_HANDLING_R3=1: round 2.
var _r3 := not _env_flag("QC_OLD_HANDLING_R3")
## Round 4 (FORMATS, section 9): the lift-off rate under the footbrake stops at the car's limit (QC_BRAKE_CAP=0: round 3),
## QC_BRAKE_ENGINE=0: no lift-off rate under the footbrake at all; QC_COAST_CLUTCH=1: the lift-off rate cut by the clutch
## during a change of gear (round 3). QC_OLD_HANDLING_R4=1 (or any older switch): all of round 4 off.
var _r4 := _r3 and not _env_flag("QC_OLD_HANDLING_R4")
var _r4_brake_cap := _r4 and OS.get_environment("QC_BRAKE_CAP") != "0"
var _r4_brake_engine := OS.get_environment("QC_BRAKE_ENGINE") != "0"
var _r4_coast_clutch := not _r4 or OS.get_environment("QC_COAST_CLUTCH") == "1"
## Round 4: the down-shift speeds off the brake (QC_DOWNSHIFT_FIT=0), the launch's multiplier over 1.4 (QC_LS_OVER=0), the
## launch's grip on cars driving both axles (QC_LS_AWD=0), the lift-off rate in an up-shift's first half (QC_SHIFT_COAST=0)
var _r4_downshift := _r4 and OS.get_environment("QC_DOWNSHIFT_FIT") != "0"
var _r4_ls_over := _r4 and OS.get_environment("QC_LS_OVER") != "0"
var _r4_ls_awd := _r4 and OS.get_environment("QC_LS_AWD") != "0"
var _r4_shift_coast := _r4 and OS.get_environment("QC_SHIFT_COAST") != "0"
## Round 3: the steered wheels' slope over the cosine of their angle (VehicleHandling: LAT_COS); QC_LAT_COS=1 on, 0 off.
var _lat_cos := (OS.get_environment("QC_LAT_COS") == "1") if OS.has_environment("QC_LAT_COS") else VehicleHandling.LAT_COS
## Round 4: the steered wheels' side force across the body (VehicleHandling.LAT_BODY; QC_LAT_BODY=1 on, 0 off)
var _lat_body := (OS.get_environment("QC_LAT_BODY") == "1") if OS.has_environment("QC_LAT_BODY") else VehicleHandling.LAT_BODY
## Round 4: the power of that cosine (VehicleHandling.LAT_COS_P; QC_LAT_COS_P overrides)
var _lat_cos_p := _env_f("QC_LAT_COS_P", VehicleHandling.LAT_COS_P)
## Round 5 (FORMATS, section 10; QC_OLD_HANDLING_R5=1 or any older switch: round 4 as it stood). Each part's own switch:
## QC_BRAKE_CAP_MAX=0 (the full pedal's limit from fTractionCurveMax and Min, by the gear the stop began in, fTractionCurveMin
## near the stop), QC_UPSHIFT_HEAVY=0 (the heavy trucks hold first gear past its redline), QC_CLUTCH_FIT=0 (the drive
## back at once at half the shift's time), QC_LAT_DIR=0 (a steered wheel's side force leans towards across its path while
## the tyre grips: less drag in a turn; QC_LAT_DIR_K scales how far, QC_LAT_DIR_SAT where it ends), QC_TORQUE_FIT=0 (the
## engine's fall towards the redline).
var _r5 := _r4 and _r2 and not _old_1111 and not _env_flag("QC_OLD_HANDLING_R5")
var _r5_brake_cap := _r5 and _r4_brake_cap and OS.get_environment("QC_BRAKE_CAP_MAX") != "0"
var _r5_heavy := _r5 and OS.get_environment("QC_UPSHIFT_HEAVY") != "0"
var _r5_clutch := _r5 and OS.get_environment("QC_CLUTCH_FIT") != "0"
var _r5_lat_dir := _r5 and OS.get_environment("QC_LAT_DIR") != "0"
var _lat_dir_k := _env_f("QC_LAT_DIR_K", VehicleHandling.LAT_DIR_K)
var _lat_dir_sat := _env_f("QC_LAT_DIR_SAT", VehicleHandling.LAT_DIR_SAT)
var _r5_torque := _r5 and OS.get_environment("QC_TORQUE_FIT") != "0"
## QC_LS_STATIC=0 (the launch's grip counts at least a wheel's standing load: front drive, reverse), QC_REV_FIT=0 (reverse:
## the pedal's lag and half of first gear's push)
var _r5_ls_static := _r5 and OS.get_environment("QC_LS_STATIC") != "0"
var _r5_rev := _r5 and OS.get_environment("QC_REV_FIT") != "0"
## QC_LS_OVER5=0 (the launch's multiplier above 1.3: round 4's above 1.4), QC_GEAR1_PUSH5=0 (first gear's push by
## fLowSpeedTractionLossMult: round 2's fade)
var _r5_ls_over := _r5 and OS.get_environment("QC_LS_OVER5") != "0"
var _r5_push := _r5 and OS.get_environment("QC_GEAR1_PUSH5") != "0"
var _rev_eff := 0.0
## QC_LAT_CLAMP (1 on, 0 off): past its peak a steered tyre keeps fTractionCurveMax and its force stays across a path no
## further than the fixed axle's peak slip from the wheel's (VehicleHandling.LAT_CLAMP)
var _r5_lat_clamp := _r5 and ((OS.get_environment("QC_LAT_CLAMP") == "1") if OS.has_environment("QC_LAT_CLAMP") else VehicleHandling.LAT_CLAMP)
## QC_UPSHIFT_LIFT (1 on, 0 off): the up-shift comes earlier the lighter the throttle (VehicleHandling.UPSHIFT_LIFT)
var _r5_up_lift := _r5 and ((OS.get_environment("QC_UPSHIFT_LIFT") == "1") if OS.has_environment("QC_UPSHIFT_LIFT") else VehicleHandling.UPSHIFT_LIFT_ON)
## QC_KICKDOWN (1 on, 0 off): with the throttle down the box changes down into second and above at 0.90 of the lower gear's
## redline speed (VehicleHandling.DOWNSHIFT_KICK), not at 0.84 x 0.87 (round 4's guess for the upper gears)
var _r5_kick := _r5 and ((OS.get_environment("QC_KICKDOWN") == "1") if OS.has_environment("QC_KICKDOWN") else VehicleHandling.KICKDOWN_ON)
var _lat_peak_k := _env_f("QC_LAT_PEAK_K", VehicleHandling.LAT_PEAK_K)
var _lat_dip := _env_f("QC_LAT_FRONT_DIP", VehicleHandling.LAT_FRONT_DIP)
## Round 6 (FORMATS, section 11; QC_OLD_HANDLING_R6=1 or any older switch: round 5 as it stood). Each part's own switch:
## QC_HEAVY_LIST=0 (which trucks hold first gear: the sixteen measured ones by name, and their push past the redline),
## QC_UPSHIFT_LIFT6=0 (the light-throttle up-shift at 0.83 of the gear's redline speed: round 5's 0.85), QC_PWR_SLIDE=<k>
## (a driven wheel's side grip under drive: VehicleHandling.PWR_SLIDE_K; 0 off).
var _r6 := _r5 and not _env_flag("QC_OLD_HANDLING_R6")
var _r6_heavy := _r6 and OS.get_environment("QC_HEAVY_LIST") != "0"
var _r6_up_lift := _r6 and OS.get_environment("QC_UPSHIFT_LIFT6") != "0"
var _r6_pwr_k := _env_f("QC_PWR_SLIDE", VehicleHandling.PWR_SLIDE_K) if _r6 else 0.0
## QC_UPSHIFT6=0 (the full-throttle up-shifts at 0.815 / 0.968 of the gear's redline speed: before 0.80 / 0.95), QC_COMB_MIN (1 on,
## 0 off: past its circle a tyre slides at fTractionCurveMin; VehicleHandling.COMB_MIN)
var _r6_upshift := _r6 and OS.get_environment("QC_UPSHIFT6") != "0"
var _r6_comb := _r6 and ((OS.get_environment("QC_COMB_MIN") == "1") if OS.has_environment("QC_COMB_MIN") else VehicleHandling.COMB_MIN)
var _r6_comb_drive := OS.get_environment("QC_COMB_MIN_DRIVE") == "1"   ## (the same under drive: off, it cost the slow full-throttle turns their side grip)
var _r6_comb_band := _env_f("QC_COMB_MIN_BAND", VehicleHandling.COMB_MIN_BAND)
## QC_LAT_CLAMP_MU=0: with QC_LAT_CLAMP the steered tyre past its peak follows its curve down to fTractionCurveMin (1: keeps fTractionCurveMax, round 5's variant)
var _lat_clamp_mu := OS.get_environment("QC_LAT_CLAMP_MU") != "0"
var _r6_pwr_k_awd := _env_f("QC_PWR_SLIDE_AWD", _env_f("QC_PWR_SLIDE", VehicleHandling.PWR_SLIDE_K_AWD)) if _r6 else 0.0   ## (cars driving both axles)
var _r6_pwr_gear := 0 if OS.get_environment("QC_PWR_SLIDE_FIRST") == "1" else 1   ## (not in first gear: there the launch's law holds, the spinning wheel keeps its side grip)
## QC_LAT_DIR_V0 / _V1: round 5's direction law fades in between these speeds (m/s; VehicleHandling.LAT_DIR_V0 / _V1; equal: no fade, round 5)
var _r6_dir_v0 := _env_f("QC_LAT_DIR_V0", VehicleHandling.LAT_DIR_V0) if _r6 else 0.0
var _r6_dir_v1 := _env_f("QC_LAT_DIR_V1", VehicleHandling.LAT_DIR_V1) if _r6 else 0.0
var _r6_pwr_floor := _env_f("QC_PWR_SLIDE_FLOOR", VehicleHandling.PWR_SLIDE_FLOOR)
var _r6_pwr_v0 := _env_f("QC_PWR_SLIDE_V0", VehicleHandling.PWR_SLIDE_V0)
## Handling round 7 (FORMATS "Handling round 7"; QC_OLD_HANDLING_R7=1 or any older switch: round 6 as it stood). Built and
## OFF: QC_PWR_SPIN=1 (a driven wheel past its circle under power spins and slides: VehicleHandling.PWR_SPIN_*; it mended
## the front-drive issi2's full-lock turn and overshot the both-axle cars' steps, and never fires on the rear-drive cars,
## whose rear tyres keep spare grip at full lock in ours); QC_PWR_SPIN_K scales where. The round's suspension has its own
## switch (VehicleHandling.susp7: QC_OLD_SUSPENSION=1, also off under QC_OLD_HANDLING_R7=1).
var _r7 := _r6 and not _env_flag("QC_OLD_HANDLING_R7")
var _r7_spin := _r7 and OS.get_environment("QC_PWR_SPIN") == "1"
var _r7_spin_k := _env_f("QC_PWR_SPIN_K", VehicleHandling.PWR_SPIN_K)
func _heavy_box() -> bool:
	return hd.heavy_box6() if _r6_heavy else hd.heavy_box()
var _brake_low := false   ## (round 5) this stop began in first or second gear
var _brake_was := false
var _ls_circle := _env_flag("QC_LS_CIRCLE")
var _fit_all := _env_flag("QC_HANDLING_1111_ALL")
func fit_lat() -> bool:
	return _lat_fit and not _old_1111 and kind == "car" and not is_bike and (_fit_all or player_driven())

## (an option, QC_WHEEL_DIRECT=1: VehicleDriver) the hands hold the steering wheel and the road wheels follow them at
## once, without the pad's steering rate
var steer_direct := false

func _update_steer(dt: float, vabs: float) -> void:
	if is_bike and _bike_lean_led() and vabs >= BIKE_COORD_SPEED and not _old_bike:
		return   # the bars follow the lean (_bike_balance)
	var lock := hd.steer_lock
	var player_kind := kind in ["car", "bike"] and wheelbase > 0.5 and not _env_flag("QC_OLD_STEER")
	steer_tyre_k = 1.0
	if player_kind and not _env_flag("QC_LINEAR_STEER"):
		# the steering fit (VehicleHandling.STEER_TAU): the angle the input asks
		# for is the same at every speed, and the wheel approaches it exponentially
		var s := clampf(steer, -1.0, 1.0)
		if is_bike:
			s = VehicleHandling.bike_steer_frac(s, vabs, _k("QC_BIKE_STEER_EXP", 1.0))
		var target := s * lock
		# grip limit at speed (headset feedback round; kept, with no valid game log
		# of full input above 7.5 m/s: the high-speed steer phases fell through the
		# world): at most the angle of the tightest turn the grip allows, plus (cars)
		# half the lateral peak slip (fTractionCurveLateral / 2, the pre-fit margin).
		# A clamp, not a scale: small inputs keep the game's angle (0.3 -> 0.0667 lock
		# at 14-50 m/s); bikes only from 8-12 m/s on (the game's bagger holds the
		# whole 35 deg at 7.5 m/s; the clamp is the feel round's lean-led angle)
		if is_bike:
			var bank := deg_to_rad(float(hd.bike.get("fMaxBankAngle", 38.0)))
			var r_bike := vabs * vabs / maxf(_bike_lat(bank) * VehicleHandling.G, 0.1)
			var lim_b := lerpf(lock, minf(lock, atan(wheelbase / maxf(r_bike, 0.01))), smoothstep(8.0, 12.0, vabs))
			target = clampf(target, -lim_b, lim_b)
		elif not _r27_steer:
			# the high-speed fit (VehicleHandling.steer_tyre_k): the wheel keeps the
			# whole angle at every speed (the game's SteeringAngle: 40 deg at 21 m/s),
			# the tyres act on a share of it that falls with speed
			steer_tyre_k = 1.0 if fit_lat() else hd.steer_tyre_k(vabs)
		else:
			var r_min := vabs * vabs / maxf(hd.mu_max * VehicleHandling.G, 0.1)
			var lim := atan(wheelbase / maxf(r_min, 0.01)) + hd.slip_peak * 0.5
			target = clampf(target, -lim, lim)
		if not is_bike and not _old_1111 and player_driven():
			# (steering and braking fit 11-11) the game's wheel rate by speed, the player's car only: the traffic's
			# and the scripts' drivers keep the rate their path following was made with
			steer_angle = target if steer_direct else lerpf(steer_angle, target, VehicleHandling.steer_rate_share(vabs, dt))
			return
		var tau := VehicleHandling.BIKE_STEER_TAU if is_bike else VehicleHandling.STEER_TAU
		steer_angle = lerpf(steer_angle, target, 1.0 - exp(-dt / tau))
		return
	if player_kind:
		# player steering limit at speed (headset feedback round): full input asks
		# for the angle that puts the front tyres at their lateral peak in the
		# tightest turn the grip allows: wheelbase / R (R = v^2 / (mu_max g)) plus
		# the peak slip angle (fTractionCurveLateral / 2). Past it the front tyres
		# only slide (the old 1 / (1 + (v / 30)^2) assist left 24-28 deg of front
		# slip at full lock: the car scrubbed straight on, "on ice").
		if is_bike:
			# a bike turns as tight as its lean allows: lateral g = tan(fMaxBankAngle);
			# the front tyre then runs at a small slip angle (no slip-peak margin: the
			# trail pull in _bike_balance turns it at v tan(steer) / wheelbase)
			var bank := deg_to_rad(float(hd.bike.get("fMaxBankAngle", 38.0)))
			var r_bike := vabs * vabs / maxf(_bike_lat(bank) * VehicleHandling.G, 0.1)
			lock = minf(lock, atan(wheelbase / maxf(r_bike, 0.01)))
		else:
			var r_min := vabs * vabs / maxf(hd.mu_max * VehicleHandling.G, 0.1)
			lock = minf(lock, atan(wheelbase / maxf(r_min, 0.01)) + hd.slip_peak)
	else:
		lock *=1.0 / (1.0 + pow(vabs / VehicleHandling.STEER_SPEED, 2.0))
	var target := clampf(steer, -1.0, 1.0) * lock
	steer_angle = move_toward(steer_angle, target, hd.steer_lock * VehicleHandling.STEER_RATE * dt)

## The feel round's lean-led bike (the bars follow the lean); QC_BIKE_LEAN_LED=1.
## Since the steering fit the bars follow the stick and the lean follows the turn,
## as in the game's log.
static func _bike_lean_led() -> bool:
	return _env_flag("QC_BIKE_LEAN_LED") or _env_flag("QC_LINEAR_STEER")

static func _env_flag(key: String) -> bool:
	return OS.has_environment(key) and OS.get_environment(key) not in ["", "0"]

## Automatic gearbox, fitted to the game's own logs (bar/audio_ref/aud_veh_*
## _drive_log.csv: speed, rpm, gear at 20 Hz; FORMATS "Vehicles round 23"):
## rpm = speed / the gear's redline speed; first -> second at rpm 0.80
## (tailgater 0.82, infernus 0.74, bagger 0.82), the higher gears at 0.95
## (0.93-0.96); down when the lower gear's rpm would be under 0.90 (coasting:
## tailgater 3 -> 2 at 0.85, bagger 0.87, infernus 4 -> 3 at 0.99), not within
## 1 s of the last shift. Clutch: the shift time is 0.9 s / fClutchChangeRate
## (wiki); the logs show no drive for about its first half (speed falling:
## tailgater 0.2 of 0.39 s, bagger 0.4 of 0.69 s, infernus 0.1 of 0.15 s), then
## the drive coming back over the second half. Brake at a standstill selects
## reverse; throttle selects first again.
const UPSHIFT_FIRST := 0.80
const UPSHIFT := 0.95
const DOWNSHIFT := 0.90
var shift_len := 0.0
var _since_shift := 10.0

func _update_gearbox(dt: float) -> void:
	if shift_t > 0.0:
		shift_t -= dt
	_since_shift += dt
	if hold_still:
		rev_frac = 0.0
		return
	if gear >= 0 and brake > 0.1 and throttle < 0.05 and speed < 0.5 and not hd.has_hf(VehicleHandling.HF_NO_REVERSE):
		_set_gear(-1, 0.0)
	elif gear < 0 and throttle > 0.1 and speed > -0.5:
		_set_gear(0, 0.0)
	if gear < 0:
		rev_frac = clampf(-speed / (hd.gear_top_speed(0) * (VehicleHandling.REVERSE_TOP if _p2 and _g1_fit else 0.5)), 0.0, 1.2)
		return
	rev_frac = clampf(speed / hd.gear_top_speed(gear), 0.0, 1.2)
	var heavy := _p2 and _r5_heavy and _heavy_box()
	if heavy:
		rev_frac = minf(rev_frac, 1.0)   # (round 5: the rpm sits at the redline while first gear runs past it)
	if shift_t <= 0.0:
		var up := UPSHIFT_FIRST if gear == 0 else UPSHIFT
		if _p2 and _r6_upshift:
			up = VehicleHandling.UPSHIFT_FIRST6 if gear == 0 else VehicleHandling.UPSHIFT6   # (round 6: MEASURED, twenty cars)
		var over := rev_frac
		if heavy:
			# (round 5) the heavy trucks run first gear past its redline and the others to it (VehicleHandling.heavy_box)
			up = VehicleHandling.UPSHIFT_HEAVY_FIRST if gear == 0 else VehicleHandling.UPSHIFT_HEAVY
			if _r6_heavy:
				up = VehicleHandling.UPSHIFT_HEAVY_FIRST6 if gear == 0 else VehicleHandling.UPSHIFT_HEAVY6
			over = speed / hd.gear_top_speed(gear)
		var lift_up := _p2 and _r5_up_lift and not heavy and brake <= 0.05 and not handbrake
		if lift_up:
			# (round 5) with a light throttle the game changes up earlier: lifted off, hardly above the speed it changes down at
			up = lerpf(VehicleHandling.UPSHIFT_LIFT_FIRST if gear == 0 else (VehicleHandling.UPSHIFT_LIFT6 if _r6_up_lift else VehicleHandling.UPSHIFT_LIFT), up, clampf((throttle - VehicleHandling.SHIFT_THR0) / (1.0 - VehicleHandling.SHIFT_THR0), 0.0, 1.0))
		if over > up and gear < hd.gears - 1 and (throttle > 0.05 or (lift_up and _since_shift > 1.0)):
			_set_gear(gear + 1, hd.shift_up_time)
		elif gear > 0 and _since_shift > 1.0 and speed < hd.gear_top_speed(gear - 1) * _downshift_at():
			_set_gear(gear - 1, hd.shift_down_time)

## The share of the gear below's redline speed under which the box changes down. Round 4 (the player's car,
## VehicleHandling.DOWNSHIFT_FIRST_FIT / DOWNSHIFT_FIT; QC_DOWNSHIFT_FIT=0: DOWNSHIFT throughout): off the brake the
## game changes down far later than under it.
func _downshift_at() -> float:
	if _p2 and _r4_downshift and brake <= 0.05 and _r5_kick and gear >= 2:
		return lerpf(VehicleHandling.DOWNSHIFT_FIT, VehicleHandling.DOWNSHIFT_KICK, clampf((throttle - VehicleHandling.SHIFT_THR0) / (1.0 - VehicleHandling.SHIFT_THR0), 0.0, 1.0))
	if _p2 and _r4_downshift and brake <= 0.05:
		return (VehicleHandling.DOWNSHIFT_FIRST_FIT if gear == 1 else VehicleHandling.DOWNSHIFT_FIT) * lerpf(1.0, VehicleHandling.DOWNSHIFT_THROTTLE, clampf(throttle, 0.0, 1.0))
	return DOWNSHIFT

func _set_gear(g: int, t: float) -> void:
	if g == gear:
		return
	gear = g
	shift_t = t
	shift_len = t
	_since_shift = 0.0
	gear_changed.emit(g)

## Drive available through the clutch during a shift: none for the first half
## of the shift time, back linearly over the second half (the logs' speed trace).
func clutch_factor() -> float:
	if shift_t <= 0.0 or shift_len <= 0.0:
		return 1.0
	if _p2 and _r5_clutch:
		# (round 5) the game's drive is back whole a tenth of the shift's time after its half, not over the whole second half
		return clampf((0.5 - shift_t / shift_len) / VehicleHandling.CLUTCH_BACK, 0.0, 1.0)
	return clampf(1.0 - shift_t / (shift_len * 0.5), 0.0, 1.0)

const EV_POWER_K := 1.55
const EV_MAX_RATIO := 6.7

## Total drive force (N) at the wheels, + = forwards.
func _drive_force() -> float:
	if not engine_alive() or hold_still or fuel_empty or stalled or drowned:
		return 0.0   # (an empty tank / a stall / a drowned engine: the engine is off, the car coasts)
	var cf := clutch_factor() * fuel_feed * engine_power_factor()
	if _p2 and _r4_shift_coast and gear > 0 and throttle > 0.01 and shift_t > shift_len * 0.5 and fuel_feed * engine_power_factor() > 0.0:
		# (round 4) the first half of a change of gear: no drive, and the car slows as if lifted off (the game's speed
		# falls 0.2-1.6 m/s in an up-shift: its lift-off rate x half the shift's time; QC_SHIFT_COAST=0: no force)
		return -VehicleHandling.COAST_DECEL * mass * clampf(speed, 0.0, 1.0)
	if cf <= 0.0 and (not _p2 or _r4_coast_clutch or throttle > 0.01 or gear < 0 or fuel_feed * engine_power_factor() <= 0.0):
		return 0.0
	if gear < 0:
		var frac := clampf(-speed / (hd.gear_top_speed(0) * (VehicleHandling.REVERSE_TOP if _p2 and _g1_fit else 0.5)), 0.0, 1.2)
		if _p2 and _r5_rev:
			# (round 5) reverse answers the pedal with the engine's lag, and pushes with half of first gear's extra
			# (the bodhi2: 0.97 / 1.19 / 1.51 x the plain ratio at 2 / 6 / 10 m/s backwards)
			var push := lerpf(1.0, VehicleHandling.first_gear_push5(clampf(frac, 0.0, 1.0), hd.low_speed_loss) if _r5_push else VehicleHandling.first_gear_push(clampf(frac, 0.0, 1.0), hd.low_speed_loss), VehicleHandling.REV_PUSH_SHARE) if _g1_fit and hd.gears > 1 else 1.0
			return -_rev_eff * hd.drive_accel * hd.ratios[0] * push * VehicleHandling.torque_curve(frac) * mass
		return -brake * hd.drive_accel * hd.ratios[0] * VehicleHandling.torque_curve(frac) * mass
	var r: float = hd.ratios[gear]
	if _p2 and _g1_fit and gear == 0 and hd.gears > 1:
		var rev1 := clampf(speed / hd.gear_top_speed(0), 0.0, 1.0)
		r *= VehicleHandling.first_gear_push5(rev1, hd.low_speed_loss) if _r5_push else VehicleHandling.first_gear_push(rev1, hd.low_speed_loss)
	var frac2 := clampf(speed / hd.gear_top_speed(gear), 0.0, 1.2)
	if hd.gears == 1:
		# a single gear (the electric cars): constant power, the drive ratio EV_POWER_K x the redline speed / speed,
		# at most EV_MAX_RATIO, cut at the redline of the top ratio (FITTED, handling fit on the voltic's 10-20 log:
		# 11.3 / 7.9 / 5.9 / 4.5 / 2.0 m/s2 at 9 / 15 / 21 / 29 / 39 m/s, speed x ratio ~75 m/s; the plain 0.9 ratio
		# gave 1.4 m/s2 at every speed)
		r = clampf(_k("QC_EV_P", EV_POWER_K) * hd.v_ref / maxf(speed, 1.0), hd.ratios[0], EV_MAX_RATIO)
	if throttle <= 0.01 and hd.has_hf(VehicleHandling.HF_FREEWHEEL_NO_GAS):
		return 0.0   # (strHandlingFlags FREEWHEEL_NO_GAS: bicycles coast, no engine braking)
	if throttle <= 0.01:
		# lifting off: VehicleHandling.engine_brake() (a share of the full drive, gear-independent: the logs)
		if _p2 and _r3 and not (_hb_fit and handbrake):
			# (round 3) lifted off in gear the game's cars slow at the same rate whatever their engine, and go on doing
			# so under the footbrake (VehicleHandling.COAST_DECEL)
			if brake > 0.0:
				return 0.0   # (under the footbrake it is added on the body: _physics_process)
			# (round 4) and through a change of gear: the game's lift-off shows no dip at its down-shifts (QC_COAST_CLUTCH=1:
			# round 3, the clutch's share)
			return -VehicleHandling.COAST_DECEL * mass * clampf(speed, 0.0, 1.0) * (cf if _r4_coast_clutch else fuel_feed * engine_power_factor())
		if _p2 and _hb_fit and handbrake:
			return 0.0   # (round 2: the handbrake opens the clutch: the game's rpm falls to idle at once)
		return -hd.engine_brake() * mass * clampf(speed, 0.0, 1.0) * cf if brake <= 0.0 else 0.0
	var tq := VehicleHandling.torque_curve(frac2)
	if _p2 and _r5_torque:
		tq = VehicleHandling.torque_curve_fit(frac2)
	if _p2 and _r5_heavy and _heavy_box():
		# (round 5) a heavy truck's first gear goes on pulling past its redline (0.86 of the plain push at 1.15 x), the others to it
		var over := speed / hd.gear_top_speed(gear)
		if over > 0.9:
			tq = clampf(1.0 - (over - 0.9) * 0.55, 0.6, 1.0) if gear == 0 else maxf(tq, 0.7)
		if _r6_heavy and gear == 0:
			# (round 6, nine trucks) the plain push up to first gear's redline speed, falling by 0.75 per redline speed past it
			tq = clampf(1.0 - (over - 1.0) * VehicleHandling.HEAVY_PUSH_FALL, 0.5, 1.0)
	return _thr_eff * hd.drive_accel * r * tq * mass * cf

## (vehicle weight round 11-07) the engine's throttle after the pedal: up with time constant tau (s), down at once
static func drive_throttle(cur: float, pedal: float, dt: float, tau: float) -> float:
	if pedal <= cur or tau <= 0.0:
		return pedal
	return lerpf(cur, pedal, 1.0 - exp(-dt / tau))

## Anti-roll bars: fAntiRollBarForce x m g per metre of travel difference
## between the wheels of an axle, split by fAntiRollBarBiasFront.
func _anti_roll() -> void:
	if hd.arb_force <= 0.0:
		return
	for front in [true, false]:
		var l = null
		var r = null
		for w in wheels:
			if w["front"] == front:
				if w["right"]:
					r = w
				else:
					l = w
		if l == null or r == null or not (l["contact"] and r["contact"]):
			continue
		var share := (hd.arb_front if front else 1.0 - hd.arb_front) * 2.0
		var f := hd.arb_force * hd.mass * VehicleHandling.G * share * (float(l["travel"]) - float(r["travel"]))
		l["load"] = maxf(0.0, float(l["load"]) + f)
		r["load"] = maxf(0.0, float(r["load"]) - f)

## On its roof or side, the player rocks a car back over with the steering
## (GTA V's behaviour for a stranded player car: left / right input rolls an
## overturned car that way). Only while resting on something, nearly stopped,
## with someone at the wheel. Torque FITTED: FLIP_LEVER x m g (lifting the
## centre of mass over the roof / door edge), roll rate capped at FLIP_RATE.
const FLIP_LEVER := 2.0      ## m
const FLIP_RATE := 2.5       ## rad/s

func _flip_assist() -> void:
	var up := global_basis.y
	if not rider or up.y > 0.5 or absf(steer) < 0.2:
		return
	if linear_velocity.length() > 3.0 or get_colliding_bodies().is_empty():
		return
	var fwd := -global_basis.z
	var rate := angular_velocity.dot(fwd) * signf(steer)
	if rate > FLIP_RATE:
		return
	# strHandlingFlags REDUCED / IMPROVED_RIGHTING_FORCE: half / twice the lever (INFERRED scale)
	var k := 0.5 if hd.has_hf(VehicleHandling.HF_REDUCED_RIGHTING_FORCE) else (2.0 if hd.has_hf(VehicleHandling.HF_IMPROVED_RIGHTING_FORCE) else 1.0)
	apply_torque(fwd * signf(steer) * FLIP_LEVER * k * mass * VehicleHandling.G)

## Bikes: a lean controller holds the bike at the lean of the turn
## (atan(v^2 curvature / g), at most fMaxBankAngle); on a stand when parked.
## the lean the bike is asked to hold (rad, + right), rate-limited (QC_OLD_BIKE=1: before the feel round)
var _lean_des := 0.0
## FITTED for VR comfort (no game log of the lean rate yet; proposed a bike slalom
## row logging GET_ENTITY_ROLL): 38 deg of lean in ~0.6 s
const BIKE_LEAN_RATE := 65.0
## since the steering fit (MEASURED, bar/audio_ref/aud_veh_bagger_steer_log.csv at
## 7.5 m/s): the lean held = BIKE_LEAN_FRAC x the balanced lean of the turn,
## reached with time constant BIKE_LEAN_TAU (s): 19.8 deg after 3 s of full input
## at 0.80 g, 12.5 deg at 0.7 s (peak roll rate ~25 deg/s). The fraction is FITTED
## on our lean controller (0.40 holds 19-20 deg at 0.8 g; the balanced lean is 38.7)
## Bike fit 2 (the lean led by the bars' turn, a stiffer roll controller
## BIKE_ROLL_KP / KD): 0.47 and 0.62 s put ours on the game's lean curve from
## 0.3 s on (7.8 / 7.7 deg at 0.33 s, 15.4 / 15.4 at 1 s, 19.6 / 19.8 at 2.9 s);
## 0.40 / 0.8 with the 160 / 25 controller lagged 0.15-0.2 s and rose to 21.
## Handling fit (10-20 drive logs: the sport / dirt bikes lean 0.22-0.39 of the balanced lean; re-anchored drift 3.72 vs
## 3.81 m/s at 0.47): 0.35
const BIKE_LEAN_FRAC := 0.35
const BIKE_LEAN_TAU := 0.62
const BIKE_ROLL_KP := 500.0
const BIKE_ROLL_KD := 45.0
## above this speed (m/s) a bike's yaw follows its lean (balanced turn)
const BIKE_COORD_SPEED := 4.0
## yaw-rate pull towards the bars' turn (1/s, FITTED: 25 until the feel round; 80
## holds the balanced turn: body slip at full input 25 m/s 15.5 -> 3.5 deg)
const BIKE_YAW_K := 80.0   # lean-led (QC_BIKE_LEAN_LED=1)
## since the steering fit (bars follow the stick): mostly the tyres turn the bike;
## a weak pull keeps a riderless bike straight under full braking from 38 m/s (0:
## it fell over in test_vehicles), blended in from 8 to 15 m/s (none at the logged
## 7.5 m/s: yaw t63 0.15 / 0.08 s, game 0.16 / 0.10; with it 0.11 / 0.04). FITTED
## 10 until the high-speed steering fit; 25: at 10 the riderless bati yawed and
## capsized under full braking from 48 m/s (roll 0 -> 22 deg in 1.5 s).
## Handling fit (10-20 drive logs): 60 (25 until then: re-anchored drift 3.91 vs 4.22 m/s at 25, 4.01 at 100).
const BIKE_YAW_K_FIT := 60.0
## wheelie balance gains (1/s^2, 1/s; FITTED, feel round)
const WHEELIE_K := 200.0
const WHEELIE_D := 25.0

## Bikes' pitch, vehicles round 10-26 (user: "real wheelies and stoppies with the stick; today the tyre barely leaves
## the ground"). Until then nothing read the rider's lean and a stiff controller (WHEELIE_K 200 / s2 per rad) pulled the
## front down the moment it passed fWheelieBalancePoint: no wheelie ever rose more than ~10 deg. Now, all from
## CBikeHandlingData (QC_OLD_WHEELIE=1: before):
##   lean     pitch_in (the left stick's y, as GTA's lean: + forward, - back) pitches the bike, a rider on it only:
##            fLeanBakForceMult / fLeanFwdForceMult x BIKE_LEAN_K rad/s2 (Sanchez 13.5 -> 6.8), on the ground and in
##            the air (GTA's in-air lean); the centre of mass shifts fLeanBakCOMMult / fLeanFwdCOMMult m along the bike
##            (0 on every exported bike)
##   wheelie  the front up, the rear down, past fWheelieBalancePoint: the rider brings the nose back down at
##            fRearBalanceMult x BIKE_BAL_K rad/s2 per rad past it (damped, zeta BIKE_BAL_ZETA), less the more he
##            leans back (none at full back lean: held there, the bike keeps rising and can loop, as the game's);
##            the bars steer at |fWheelieSteerMult| of the grounded pull
##   stoppie  the rear up, the front down, past fStoppieBalancePoint: fFrontBalanceMult the same way, at half with a
##            full forward lean (with none at full lean the Sanchez went over its bars: a stoppie holds, it does not
##            flip, unlike a held wheelie)
##   brakes   fBrakingStabilityMult (-1 .. -1.5): with the brakes on and no forward lean, the nose is held up at
##            -mult x brake x BIKE_BRAKE_STAB_K rad/s2 while the rear is light (no unwanted stoppie)
##   air      fInAirSteerMult: all wheels up, the steering yaws the bike at |mult| x BIKE_AIR_STEER_K rad/s2
## Constants INFERRED (no game log of a wheelie: the capture rows bike_wheelie_* / bike_stoppie_* in
## tools/gta5_capture measure them).
const BIKE_LEAN_K := 0.5
const BIKE_BAL_K := 1.0
const BIKE_BAL_ZETA := 0.7
const BIKE_BRAKE_STAB_K := 2.0
const BIKE_AIR_STEER_K := 1.0
var _old_wheelie := _env_flag("QC_OLD_WHEELIE")
## wheelie / stoppie state (telemetry): seconds the front / rear has been off the ground
var wheelie_t := 0.0
var stoppie_t := 0.0

func _bike_f(key: String, dflt: float) -> float:
	var x = hd.bike.get(key, dflt)
	return float(x) if typeof(x) in [TYPE_FLOAT, TYPE_INT] else dflt

func _bike_pitch(dt: float, pitch: float, front_up: bool) -> void:
	var rear_up := true
	for w in wheels:
		if not w["front"] and w["contact"]:
			rear_up = false
	var right := global_basis.x
	var pr := angular_velocity.dot(right)   # + = nose rising
	var lean := clampf(pitch_in, -1.0, 1.0) if rider else 0.0
	var back := maxf(-lean, 0.0)
	var fwdl := maxf(lean, 0.0)
	var acc := (back * _bike_f("fLeanBakForceMult", 0.0) - fwdl * _bike_f("fLeanFwdForceMult", 0.0)) * BIKE_LEAN_K
	var com_shift := lean * (_bike_f("fLeanFwdCOMMult", 0.0) if lean > 0.0 else _bike_f("fLeanBakCOMMult", 0.0))
	if com_shift != 0.0:
		center_of_mass = Vector3(center_of_mass.x, center_of_mass.y, _rider_com_z - com_shift)
	var bal := deg_to_rad(_bike_f("fWheelieBalancePoint", 10.0))
	var stop := deg_to_rad(_bike_f("fStoppieBalancePoint", -10.0))
	wheelie_t = wheelie_t + dt if front_up and not rear_up else 0.0
	stoppie_t = stoppie_t + dt if rear_up and not front_up else 0.0
	if front_up and not rear_up and pitch > bal:
		var g := _bike_f("fRearBalanceMult", 60.0) * BIKE_BAL_K * (1.0 - back)
		acc += -(pitch - bal) * g - pr * 2.0 * BIKE_BAL_ZETA * sqrt(g)
	elif rear_up and not front_up and pitch < stop:
		var g2 := _bike_f("fFrontBalanceMult", 85.0) * BIKE_BAL_K * (1.0 - 0.5 * fwdl)
		acc += -(pitch - stop) * g2 - pr * 2.0 * BIKE_BAL_ZETA * sqrt(g2)
	var b := _brake_input()
	if b > 0.0 and fwdl <= 0.0 and pitch < 0.0:
		acc += -_bike_f("fBrakingStabilityMult", -1.0) * b * BIKE_BRAKE_STAB_K * clampf(-pitch / 0.05, 0.0, 1.0)
	if acc != 0.0:
		apply_torque(right * acc * inertia.x)
	if front_up and rear_up:
		apply_torque(global_basis.y * (-clampf(steer, -1.0, 1.0)) * absf(_bike_f("fInAirSteerMult", -2.5)) * BIKE_AIR_STEER_K * inertia.y)

## the bike's centre of mass along it with its rider (before a lean shifts it: fLean*COMMult)
var _rider_com_z := 0.0

func _bike_balance(dt: float, vabs: float) -> void:
	var fwd := -global_basis.z
	var max_bank := deg_to_rad(float(hd.bike.get("fMaxBankAngle", 38.0)))
	var wb := 1.5
	if wheels.size() >= 2:
		wb = absf(float(wheels[0]["pos"].z) - float(wheels[1]["pos"].z))
	var old := _old_bike
	var k := 0.0 if old else smoothstep(BIKE_COORD_SPEED * 0.5, BIKE_COORD_SPEED, vabs)
	var curv := tan(steer_angle) / maxf(wb, 0.5)
	var target := clampf(atan(vabs * vabs * curv / VehicleHandling.G), -max_bank, max_bank)
	var lean_led := _bike_lean_led()
	if k > 0.0 and lean_led:
		# the stick asks for a lean: full input = fMaxBankAngle, or the lean of the
		# tightest turn the bars allow (fSteeringLock) at walking pace, or the
		# tyres' grip (fTractionCurveMax)
		var lean_max := minf(minf(max_bank, atan(hd.mu_max)), atan(vabs * vabs * tan(hd.steer_lock) / maxf(wb, 0.5) / VehicleHandling.G))
		target = lerpf(target, clampf(steer, -1.0, 1.0) * lean_max, k)
	elif k > 0.0:
		# the game's bagger turns first and leans after (steer log, 7.5 m/s, full
		# input: yaw 63 % at 0.10 s, the lean 63 % at 0.7 s) and holds about half
		# the balanced lean of its turn (19.8 deg at 0.80 g, balanced 38.7):
		# BIKE_LEAN_FRAC of atan(lateral acceleration / g), approached over BIKE_LEAN_TAU
		var a_lat := speed * -angular_velocity.dot(global_basis.y)   # + = turning right
		if not _env_flag("QC_BIKE_LEAN_ACTUAL"):
			# (bike fit 2) the turn the bars ask for (v^2 tan(steer) / wheelbase, at most
			# the grip / bank limit), so the lean starts with the input: the game leans
			# in from the first frame at ~25 deg/s (exponential, 0.65 s), where the
			# actual turn (until bike fit 2) left ours upright for the first 0.15 s
			a_lat = clampf(vabs * vabs * tan(steer_angle) / maxf(wb, 0.5), -_bike_lat(max_bank) * VehicleHandling.G, _bike_lat(max_bank) * VehicleHandling.G)
		target = lerpf(target, clampf(_k("QC_BIKE_LEAN_FRAC", BIKE_LEAN_FRAC) * _bike_f("fStickLeanMult", 1.0) * atan(a_lat / VehicleHandling.G), -max_bank, max_bank), k)
	if vabs < 0.5:
		target = 0.0
	# parked without a rider: on the side stand, CBikeHandlingData
	# fBikeOnStandLeanAngle (degrees; -10 = towards the left, the stand side)
	# with the bars turned by fBikeOnStandSteerAngle (radians, to the same side)
	if rider and vabs < 0.5:
		target = deg_to_rad(_k("QC_RIDER_LEAN", RIDER_LEAN))
	if not rider and vabs < 0.5:
		target = deg_to_rad(float(hd.bike.get("fBikeOnStandLeanAngle", 0.0)))
		steer_angle = -absf(float(hd.bike.get("fBikeOnStandSteerAngle", 0.0))) * signf(-target) if target != 0.0 else 0.0
	var roll := asin(clampf(global_basis.x.dot(Vector3.UP), -1.0, 1.0)) * -1.0   # + = leaning right
	var roll_rate := angular_velocity.dot(fwd)
	var i_roll := inertia.z
	if old:
		_lean_des = target
	elif not lean_led:
		_lean_des = lerpf(_lean_des, target, 1.0 - exp(-dt / _k("QC_BIKE_LEAN_TAU", BIKE_LEAN_TAU)))
	else:
		# the commanded lean moves at most BIKE_LEAN_RATE (the feel round: a full-input
		# step rolled the rider's view at 120-150 deg/s, the bike snapping over in 0.1 s)
		_lean_des = move_toward(_lean_des, target, deg_to_rad(_k("QC_BIKE_LEAN_RATE", BIKE_LEAN_RATE)) * dt)
	var torque := ((_lean_des - roll) * _k("QC_BIKE_ROLL_KP", 160.0 if old or lean_led else BIKE_ROLL_KP) - roll_rate * _k("QC_BIKE_ROLL_KD", 25.0 if old or lean_led else BIKE_ROLL_KD)) * i_roll
	apply_torque(fwd * torque)
	# wheelie balance: with the front wheel up and the nose past CBikeHandlingData
	# fWheelieBalancePoint (degrees), the rider's weight goes forward and brings it
	# down (gains FITTED, feel round): the bati (1 g in first, 1.4 m wheelbase) looped
	# over onto its tail at full throttle (pitch 47 deg, stuck at 2 m/s; also on master)
	# (riderless too since the high-speed steering fit: test_vehicles' riderless bati
	# sat in a 47 deg wheelie for 14 s at full throttle)
	if not old and _n_front > 0:
		var front_up := true
		for w in wheels:
			if w["front"] and w["contact"]:
				front_up = false
		var pitch := asin(clampf(fwd.y, -1.0, 1.0))
		var bal := deg_to_rad(float(hd.bike.get("fWheelieBalancePoint", 10.0)))
		if _old_wheelie:
			if front_up and pitch > bal:
				var right := global_basis.x
				var pr := angular_velocity.dot(right)
				apply_torque(right * (-(pitch - bal) * WHEELIE_K - maxf(pr, 0.0) * WHEELIE_D) * inertia.x)
		else:
			_bike_pitch(dt, pitch, front_up)
	# the front wheel's trail steers a real bike into its own yaw (we have no
	# steering geometry): yaw rate pulled towards the kinematic v tan(steer) / wheelbase
	# while the wheels are on the ground (FITTED, 25 / s)
	var grounded := wheels.all(func(w): return w["contact"])
	# (vehicles round 10-26) in a wheelie the bars still steer, at |fWheelieSteerMult| of the pull
	var yaw_share := 1.0
	if not grounded and not _old_wheelie and wheelie_t > 0.0:
		grounded = true
		yaw_share = absf(_bike_f("fWheelieSteerMult", -0.5))
	if grounded:
		var up := global_basis.y
		# a right turn (steer_angle > 0) is a negative yaw rate about Godot's up
		# (+ y rotation turns -z towards -x, i.e. left). Until the headset feedback
		# round this was + speed x curv: the pull turned the bike left on right
		# steer while the lean controller leaned it right ("right to left reversed")
		if k > 0.0 and lean_led:
			# a bike turns because it leans: above BIKE_COORD_SPEED the front wheel takes
			# the angle of the balanced turn of the bike's actual lean (curvature g tan(lean)
			# / v^2), so the turn follows the lean instead of leading it (before: the yaw
			# reached 63 % of its final rate within 0.01 s of the input while the lean took
			# 0.1-0.3 s); below it, the bars' kinematic turn (walking pace, foot down)
			var lean := clampf(_lean_des, -max_bank, max_bank)
			var c_lean := VehicleHandling.G * tan(lean) / maxf(vabs * vabs, 0.25)
			var a_lean := clampf(atan(c_lean * wb), -hd.steer_lock, hd.steer_lock)
			steer_angle = lerpf(steer_angle, a_lean, k)
			curv = tan(steer_angle) / maxf(wb, 0.5)
		var r_target := -speed * curv
		if not lean_led and not old:
			# the bars' turn, as tight as the grip allows (the game's bagger at full
			# input, 7 m/s: 0.80 g, ~tan(fMaxBankAngle))
			var r_max := _bike_lat(max_bank) * VehicleHandling.G / maxf(vabs, 0.5)
			r_target = clampf(r_target, -r_max, r_max)
		var r_now := angular_velocity.dot(up)
		var yaw_k := 25.0 if old else _k("QC_BIKE_YAW_K", BIKE_YAW_K if lean_led else _k("QC_BIKE_YAW_FIT", BIKE_YAW_K_FIT) * smoothstep(8.0, 15.0, vabs))
		apply_torque(up * (r_target - r_now) * yaw_k * yaw_share * inertia.y)

static func _env_f(key: String, dflt: float) -> float:
	return float(OS.get_environment(key)) if OS.has_environment(key) else dflt

## Tuning knobs read every tick (QC_* overrides; the handling fit sweeps them): snapshot from the environment when
## the vehicle is made, so each vehicle keeps its own (replay_drive.gd runs several configurations side by side)
## and the tick reads a dictionary, not the environment.
const KNOBS := ["QC_BIKE_LEAN_FRAC", "QC_BIKE_LEAN_TAU", "QC_BIKE_LEAN_RATE", "QC_BIKE_ROLL_KP", "QC_BIKE_ROLL_KD",
	"QC_BIKE_YAW_K", "QC_RIDER_LEAN", "QC_HB_LAT_K", "QC_HB_K", "QC_BIKE_LAT_K", "QC_BIKE_STEER_EXP", "QC_EV_P", "QC_BIKE_YAW_FIT", "QC_LS_LOSS_K", "QC_BIKE_YAW_V0", "QC_BIKE_YAW_V1",
	"QC_DRIVE_TAU"]
var _kn := _knob_snapshot()

static func _knob_snapshot() -> Dictionary:
	var d := {}
	for k in KNOBS:
		if OS.has_environment(k):
			d[k] = float(OS.get_environment(k))
	return d

func _k(key: String, dflt: float) -> float:
	return float(_kn.get(key, dflt))

## The world transform of the driver's eye: seat bone + vehicles.meta
## PovCameraOffset (GTA axes, relative to the seat).
func driver_eye() -> Transform3D:
	var seat := "seat_dside_f"
	if model.bone_index(seat) < 0:
		seat = "seat_f"
	var pov := VehicleHandling.gta_vec(model.manifest.get("pov_camera_offset", [0, 0, 0.6]))
	var p := model.bone_position(seat) + pov
	if is_bike:
		p += bike_pov_offset()
	elif uses_seated_eye(kind, pov) and seated_eyes.has(model_name):
		p = seated_eyes[model_name]
	return global_transform * Transform3D(Basis(), p)

## Boats round 11-04 (headset 11-04, the user's video: on the Seashark and the speedboats the view sat at the hips,
## inside the jacket, the handlebars over the eyes). vehicles.meta gives most boats a zero PovCameraOffset (seashark
## (0, 0, 0.05), dinghy / jetmax / speeder / tropic / suntrap / squalo 0): the game's boat first-person camera follows
## the seated driver's head, as its bikes' does (BIKE_POV), and the eye stood on the seat bone, 0.6-0.7 m under the
## head the seat's own sitting clip gives. Those boats' eye is the clip's SKEL_Head (VehicleDriver.seated_eye: the
## layout's driver sit clip on the player's skeleton) + SEATED_EYE_IN_HEAD in the head bone's frame, per model
## (`seated_eyes`, model frame, filled at entry). Boats whose PovCameraOffset is set (marquis 0.68 m, predator 0.76 m
## up) keep it: the same head rule lands within 3 cm of both, and of the cars' (asea / tailgater) offsets.
## QC_OLD_BOAT_EYE=1: the seat bone + PovCameraOffset, as before.
static var seated_eyes := {}
const SEATED_EYE_IN_HEAD := Vector3(0.085, -0.015, 0.015)   ## FITTED: asea, tailgater, marquis, predator's offsets
const SEATED_EYE_POV_MIN := 0.3   ## m: a PovCameraOffset at least this long is the game's own eye

static func uses_seated_eye(k: String, pov: Vector3) -> bool:
	return k == "boat" and pov.length() < SEATED_EYE_POV_MIN and OS.get_environment("QC_OLD_BOAT_EYE") != "1"

## Bikes: PovCameraOffset is zero: the game's bike first-person camera
## (cameras.ymt BIKE_BAGGER_POV_CAMERA) follows the seated rider's **head**,
## which we have no ped for. The offset is the game's own rendered camera:
## bar/reference/poses_recap.csv veh_bagger_rider (GET_FINAL_RENDERED_CAM_COORD
## with the bagger spawned at (262, -952) heading 270; the car rows' logged
## seat + PovCameraOffset eyes put the road at z 28.35 +- 0.01) is 1.31 m above
## the road, 0.23 m ahead of seat_f and 0.61 m above it (seat_f is 0.70 m up).
## Until the headset feedback round this was zero: the eye sat on the seat
## bone, 0.70 m above the road, and the tank filled the view.
## QC_BIKE_POV "x,y,z" (Godot axes) overrides it.
const BIKE_POV := Vector3(0.0, 0.61, -0.23)

static func bike_pov_offset() -> Vector3:
	if OS.has_environment("QC_BIKE_POV"):
		var a := OS.get_environment("QC_BIKE_POV").split(",")
		return Vector3(float(a[0]), float(a[1]), float(a[2]))
	return BIKE_POV

## Where the player stands to get in: beside the driver door, 0.6 m out.
func driver_door_point() -> Vector3:
	var b := model.bone_position("door_dside_f")
	if b == Vector3.ZERO:
		b = model.bone_position("seat_dside_f") if model.bone_index("seat_dside_f") >= 0 else model.bone_position("seat_f")
	return global_transform * (b + Vector3(-0.6, 0.0, 0.5))

## The occupied vehicle's visuals (and the seated rig, VehicleDriver) are drawn at the
## pose interpolated between the last two physics ticks (Engine
## .get_physics_interpolation_fraction), one tick (14 ms) behind the physics. Without
## it a frame that ran zero or two physics ticks (an uneven frame on the headset)
## moved the whole world past the seated player in a 0 / 28 cm step at 20 m/s: a
## judder in VR (feel round). Only the vehicle the player is in (QC_VEH_SMOOTH=0: off).
var smooth_visual := false:
	set(v):
		smooth_visual = v and OS.get_environment("QC_VEH_SMOOTH") != "0"
		process_priority = -10 if smooth_visual else 0
		if model and not smooth_visual:
			model.transform = Transform3D()
var _xf_prev := Transform3D()

func visual_transform() -> Transform3D:
	if not smooth_visual or wait_for_ground or freeze:
		return global_transform
	return _xf_prev.interpolate_with(global_transform, clampf(Engine.get_physics_interpolation_fraction(), 0.0, 1.0))

func _process(_dt: float) -> void:
	if not _ready_physics:
		return
	if smooth_visual and model:
		# (perf round 72 on High (5): written only when it moved: Node3D's setter re-propagates the whole body's subtree)
		var mt := global_transform.affine_inverse() * visual_transform()
		if not GtaVehicleModel.SKIP_SAME or model.transform != mt:
			model.transform = mt
	if kind == "train" and model.lod == "vlow":
		# a far carriage: wheels and controls are not drawn at vlow
		var c0 := get_viewport().get_camera_3d()
		if c0:
			model.update_lod(c0.global_position)
		return
	for i in wheels.size():
		var w: Dictionary = wheels[i]
		model.set_wheel(i, float(w["steer"]), float(w["spin"]), float(w["travel"]) + hd.raise)
	# the brake and reversing lamps (VehicleLamps): the footbrake held (moving or standing); in reverse gear and rolling back
	# (INFERRED: the footbrake held at a standstill selects reverse here before the car moves)
	if kind == "car" or is_bike:
		var live := not wrecked() and engine_running()
		model.set_lamps(lights, brake > 0.1 and live and speed > -0.3, gear < 0 and live and speed < -0.2)
	var max_wheel := deg_to_rad(float(model.manifest.get("max_steering_wheel_angle", 0.0)))
	if max_wheel <= 0.0:
		max_wheel = deg_to_rad(90.0)
	if kind in ["heli", "plane"]:
		# the aircraft's "steeringwheel" is the pilot's stick / yoke (its hbgrip bones the hands' points, VrWheelGrip):
		# tilted with the roll input like the control surfaces (set_controls' 0.35 share). It took the ground
		# steering at the cars' 90 deg default before (maxSteeringWheelAngle 0): the stick swung flat sideways.
		# INFERRED: the game's stick travel is not in the vehicle data.
		model.set_steering_wheel(clampf(roll_in, -1.0, 1.0) * AIRCRAFT_STICK_TILT)
	else:
		model.set_steering_wheel(steer_angle / maxf(hd.steer_lock, 0.01) * max_wheel)
	if _has_bars:
		# bikes and quads: the front wheels' angle; the jet ski: its steer input over the handling's lock
		model.set_handlebars(clampf(steer, -1.0, 1.0) * hd.steer_lock if kind == "boat" else steer_angle)
	if kind in ["heli", "plane", "boat", "sub"]:
		model.set_rotors(rotor_angle, rotor_spin)
		model.set_controls(pitch_in * 0.35, roll_in * 0.35, steer * 0.5)
	var cam := get_viewport().get_camera_3d()
	if cam:
		model.update_lod(cam.global_position)

## A log line: speed, gear, steering, per-wheel travel / load / slip.
func telemetry() -> String:
	var parts := PackedStringArray()
	for w in wheels:
		parts.append("%s:%+.3f/%.0f/%.2f%s" % [str(w["bone"]).trim_prefix("wheel_"), float(w["travel"]), float(w["load"]),
			float(w["slip"]), "" if w["contact"] else "*"])
	return "v=%.2f m/s gear=%d rev=%.2f steer=%+.1f deg thr=%.2f brk=%.2f %s" % [speed, gear + 1, rev_frac,
		rad_to_deg(steer_angle), throttle, brake, " ".join(parts)]
