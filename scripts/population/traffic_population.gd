class_name TrafficPopulation
extends Node3D
## Ambient traffic on the game's vehicle path network (PopData lanes):
##   * cars from the slot's car groups (percentages, renormalised over the
##     exported models), spawned on lanes 60-150 m out (out of view when
##     possible), weighted by the nodes' YND density; removed past 170 m, or
##     past 130 m when out of view;
##   * lane following lane by lane through junctions (a connector from one
##     lane's end to the next lane's start; no U-turns), cruise speed from
##     the node's speed class, slower through turns;
##   * stops at traffic-light stop nodes on red / amber (TrafficLights), at
##     stop signs (special 16) for 1.5 s, gives way at junctions without
##     lights (another car inside the junction), keeps a gap to the car ahead,
##     stops for the player and for peds in its corridor;
##   * far cars are kinematic "on rails" (frozen kinematic body, positioned on
##     the lane every physics tick, wheels spun / steered for the visuals);
##     within phys_near m of the player a car switches to the full GtaVehicle
##     physics with an AI driver (pure pursuit on the same path), and back once
##     it is past phys_far m and upright near its lane.
## Each car carries a driver ped (seated idle) within DRIVER_RANGE m: the
## seat's clip set of the model's vehicle layout (population.json
## driver_seats: cars veh@std@ds@base, the bus its driver set, bikes their
## rider sets), at the seat bone (seat_dside_f, bikes seat_f).
## Lane changes: a car held up by a slower car ahead (target below 80 % of
## the lane's speed) moves to the next lane of the same link when that lane is
## clear, over LC_LEN m (cooldown LC_COOLDOWN s; FITTED: overtaking is game
## code, not data).
## Bikes stay on rails near the player too (their AI drive is the cars'); a bike or a parked car about to be struck
## becomes a full physics body with its handling mass (TrafficKnock), a struck bike falls and throws its rider.
## Parked cars: the area's car generators (YMAP CCarGen) within PARKED_RANGE m,
## each rolled once while in range (PARKED_PROB, FITTED), spawned out of view,
## static (no driver), removed past PARKED_DESPAWN m when unseen.

const VehicleLamps := preload("res://scripts/vehicles/vehicle_lamps.gd")
const RenderFree := preload("res://scripts/core/render_free.gd")
const SPAWN_MIN := 50.0
const SPAWN_MAX := 120.0
## in-view spawns down the street: FAR_SHARE of the spawns, FAR_MIN..FAR_MAX m
## (FITTED to the reference street frames: 5-6 cars 100-250 m down the avenue)
const FAR_SHARE := 0.35
const FAR_MIN := 110.0
const FAR_MAX := 250.0
## seen cars stay until DESPAWN_SEEN m
const DESPAWN_SEEN := 300.0
var _far_cand := PackedInt32Array()
var _far_at := Vector3.INF
const DESPAWN := 170.0
const DESPAWN_UNSEEN := 130.0
var phys_near := 16.0
var phys_far := 26.0
const DRIVER_RANGE := 35.0
## Vehicles and wildlife round (10-31), the user's "motorbikes look driverless from far away": the vehicles whose rider
## is never hidden get theirs at every distance the traffic draws them (to DESPAWN_SEEN), the others within
## DRIVER_RANGE as before (their glass hides an empty seat; the game's own AllowPretendOccupants lets it drop them).
const SEATED_RANGE := 320.0

## A vehicle seated at every distance: vehicles.meta AllowPretendOccupants false (the game's own "never pretend
## occupants": every motorbike, bicycle and quad, the jet ski, the emergency trucks) or an open body (FLAG_HAS_NO_ROOF;
## FLAG_EXTRAS_CONVERTIBLE, whose roof is an extra that may be off: INFERRED, the game's pretend occupants of these at
## distance are its code's).
static func always_seated(car: GtaVehicle) -> bool:
	if car == null or car.model == null or OS.get_environment("QC_OLD_RIDERS") == "1":
		return false
	var vm: Dictionary = car.model.manifest.get("vehicle", {})
	if vm.get("AllowPretendOccupants", true) == false:
		return true
	var fl := str(vm.get("flags", ""))
	return fl.contains("FLAG_HAS_NO_ROOF") or fl.contains("FLAG_EXTRAS_CONVERTIBLE")
const ACCEL := 2.5
const DECEL := 6.0
const GAP := 5.0
## cars of each model built up front (perf round 10 measurement knob: QC_POOL_PER_MODEL)
static var POOL_PER_MODEL := int(OS.get_environment("QC_POOL_PER_MODEL")) if OS.has_environment("QC_POOL_PER_MODEL") else 3
## the look-ahead (lights, car ahead, give way, player, peds) is re-planned at
## 10 Hz per car; motion is integrated every physics tick
const PLAN_DT := 0.1
## beyond this (m) a car on rails is re-placed every third physics tick
const FAR_PLACE := 70.0
## three 72 Hz ticks (less a hair for the float sum of three 1/72 steps)
const FAR_PLACE_S := 3.0 / 72.0 - 0.0001
## Quest cap on cars alive (draw calls); target = slot #Cars x CAR_SHARE.
## #Cars is a maximum; the game's on-street count around the camera is far
## lower (FITTED: 0.2, i.e. 20 for PILLBOX at 14:00).
var max_cars := 16
## the optional World menu's Vehicle Density (scripts/world_menu/world_menu.gd; 1 = the game's own, off by default):
## the slot's target car count is scaled by it, as the scripts' SET_VEHICLE_DENSITY_MULTIPLIER_THIS_FRAME would
var density := 1.0
## a driver shot at (VehicleHits) drives at this x the lane's speed
const FLEE_SPEED_K := 1.6
const CAR_SHARE := 0.2

class Agent:
	var car: GtaVehicle
	var model := ""
	var segs: Array = []      ## [{a: Vector3, b: Vector3, lane: int, end_node: int, connector: bool, turn: float}]
	var s := 0.0              ## distance along segs[0]
	var v := 0.0
	var physics := false
	var ride_h := 0.5
	var stop_t := 0.0         ## stop-sign wait
	var give_way_t := 0.0
	var driver: AmbientPed
	var last_lane := -1
	var stuck_t := 0.0
	var reason := ""          ## what limits the speed now (diagnostics)
	var dead_end := false
	var dist := 0.0           ## distance to the camera (at the last plan)
	var yaw := 0.0
	var rest := 0.2           ## wheel travel at rest
	var wb := 2.7             ## wheelbase
	var front := 2.2          ## the body's front ahead of its origin (m: the hull's -Z end; the stop lines)
	var rear := 2.2           ## the body's back behind its origin (m: the hull's +Z end; the gap of the car behind)
	var place_dt := 0.0
	var place_k := 0
	var vt := 0.0             ## target speed, re-planned every PLAN_DT (staggered)
	var plan_t := 0.0
	var plan_step := PLAN_DT  ## (drive perf round 11-08) the interval of its last plan (PLAN_DT, or far and unseen FAR_PLAN_K x)
	var plan_late := 0        ## (main-thread round 11-10) frames its due plan has been held for the frame budget
	var hold_k := 0           ## (main-thread round 11-10) frames its whole step has been held (far and unseen, under pressure)
	var hold_dt := 0.0        ## the held frames' time, stepped with the next
	var seen := true          ## (drive perf round 11-08) in view at the frame's release test (update); near the player: true
	var side_t := 0.0         ## (drive perf round 11-08) to the next LOD / cost / driver step between far and unseen plans
	var bike := false
	var lc_t := 0.0           ## lane-change cooldown
	var parked := false
	var cg := -1              ## parked: the car generator index
	var rail_off := Vector3.ZERO   ## back on rails: the body's offset from its lane, dying away (_place)
	var yaw_off := 0.0             ## back on rails: the body heading off the path heading, dying away (_place)
	var yaw_from_body := false     ## the next _place takes yaw_off from the body (the physics hand-over)
	var lean := 0.0                ## bikes on rails: the body's roll into the turn (rad, + = left; _place)
	var bank := 0.66               ## bikes: the handling's fMaxBankAngle (rad)
	var prev_p := Vector3.ZERO     ## on rails: the path point (+ rail_off) the last _place put the body at
	var has_prev := false
	var knocked := false           ## struck (TrafficKnock): no AI drive, never back on rails (a bike down, a pushed car)
	var woken_t := -1.0            ## > = 0: woken by TrafficKnock this long ago (a bike not struck goes back on rails)
	var rest_t := 0.0              ## a woken parked car: time at rest (frozen again after PARKED_REST_S)
	var seated := -1               ## its rider is seated at every distance (always_seated): -1 not checked yet, 0 / 1
	## traffic round 11-01: what lies ahead on its path, kept for the physics tick it was worked out in (_ahead_info)
	var ahead_tick := -1
	var lane_end_d := {}           ## lane -> distance from the centre to that lane's end (non-connector pieces, MERGE_LOOK)
	var samples: Array = []        ## [point, distance, direction] every CROSS_STEP m (CROSS_LOOK), built on demand
	var samples_tick := -1
	var samples_box := Rect2()     ## the samples' bounds in plan (x, z), grown by CROSS_W
	var junction := Vector2(-1, 0) ## the junction node ahead and the turn into it (_junction_ahead)
	## 11-01 evening: the car its car-ahead rule (or the crossing order) stops it for, null when none (_unlock; the
	## blocker chains test_traffic_overlap prints for the cars stuck 30 s)
	var blocker: Agent = null
	var passing: Agent = null      ## a stand-off this car leaves: its car-ahead, merge and crossing rules leave it out (_unlock)
	var pass_t := 0.0
	# junctions (11-02, _junction_cap): the junction group ahead or in, and this car's turn in it
	var jg := -1                   ## the group (its lowest member node), -1 none
	var j_state := 0               ## J_NONE / J_ASK (at its entry, asking) / J_IN (admitted: in it or committed)
	var j_q := -1                  ## the group whose queue holds it (asking or admitted)
	var j_left_g := -1             ## a group it left while in it, held at a later line (not claimed again from inside)
	var j_in := INF                ## path distance from the centre to the entry line (at j_tick)
	var j_out := INF               ## to where the path leaves the junction
	var j_stop := -1               ## the light / stop-sign node at the entry, -1 none
	var j_tick := -1
	var j_pts: Array = []          ## [point, along from the entry, direction] every J_STEP m, entry to exit (fixed at the ask)
	var j_box := Rect2()           ## their bounds in plan, grown by J_W_MAX
	var j_len := 0.0               ## entry to exit (m)
	var j_prog := 0.0              ## admitted: the centre's distance past the entry line
	var j_ask_t := 0               ## physics frame it first came to the line (held at a red or asking): its place in the order
	var j_wait_g := -1             ## the junction j_ask_t is for
	var j_ver := 0                 ## its asks so far (the conflict cache's stamp: j_pts change with each)
	var j_class := 0               ## 0 straight on, 1 right, 2 left
	var j_rank := 0                ## approach: lanes x 4 + speed class (no light: the bigger road goes first)
	var j_conf := {}               ## other agent -> the along on ITS path past which it is clear of this car's (-1: none)
	var j_w := 2.0                 ## body width (m)
	var j_ready := true            ## asking with room past its exit (11-02 b): only a ready car holds the ones after it
	var j_turn := INF              ## (11-02 b) path distance from the centre to where the turn starts (at j_tick)
	var j_sweep := PackedFloat32Array()   ## (11-02 c) per j_pts sample: the body's swing outside the path (_j_sweeps)
	var j_body: Agent = null       ## (11-02 c) the standing car whose body holds it at its line (_j_body_hit)
	var sweep := 0.0               ## (11-02 c) its body's swing outside its path on the turn ahead, as of its last plan
	var exit_why := ""             ## (11-02 d, diagnostics) why its exit had no room at its last ask
	var exit_light := false        ## (11-02 d) its exit had no room for a red light just past it (a light wait, not stuck)
	## (11-05 m) the chain rule's walk of its path, kept while the path is the same (_chain_walk): distances from the
	## start of segs[0] (a value - s is from the centre)
	var chain_key: Array = []      ## [segs[0], segs.size(), segs[mid], segs[-1], jg] the walk was made for
	var chain_len := 0.0           ## the path's length
	var chain_look := 0.0          ## the look (from the centre at the walk) it was made for
	var chain_lights: Array = []   ## [line, stop node, lane, piece start, applies] of every light on the path
	var chain_spans: Array = []    ## [entry, exit, junction node, node's piece start] of every junction group on it but jg
	## (11-05 m) _extend's last sum of the path's piece lengths, and the path it was summed for (EXTEND_KEEP)
	var ext_total := -INF
	var ext_n := -1
	var ext_first: Dictionary = {}
	var ext_last: Dictionary = {}
	var ext_b := Vector3.ZERO
	## (11-05 n) the path's pieces as packed arrays (_pc), kept while the path is the same: path_ver counts _extend's work
	## on the pieces (added, cut, moved), pops the pieces driven off the front
	var path_ver := 0
	var pops := 0
	var pc_arr: Array = []         ## the segs Array the cache was made for
	var pc_ver := -1
	var pc_pops := 0
	var pc_data: PopData = null
	var pc_dicts: Array = []       ## the pieces (from pc_pops on)
	var pc_a := PackedVector3Array()
	var pc_b := PackedVector3Array()
	var pc_ab := PackedVector3Array()
	var pc_lg := PackedFloat64Array()     ## |b - a| (as _path_hit's own)
	var pc_len := PackedFloat64Array()    ## _seg_len, NAN until asked (its first call stores it on the piece)
	var pc_conn := PackedByteArray()
	var pc_turn := PackedFloat64Array()
	var pc_r := PackedFloat64Array()      ## NAN: no "r"
	var pc_vmax := PackedFloat64Array()   ## NAN: no "vmax"
	var pc_en := PackedInt32Array()
	var pc_lane := PackedInt32Array()
	var pc_past := PackedFloat64Array()   ## stop_past (0 when none)
	var pc_app := PackedByteArray()       ## _light_applies(end_node, lane): 0 not asked, 1 false, 2 true
	var pc_gap := PackedFloat64Array()    ## _stop_gap(end_node), NAN until asked
	## (11-05 n) car.global_position as of the drive loop: read for every car before it (update), again after each _place
	## that moved the body (POS_CACHE)
	var pos := Vector3.ZERO
	var pc_bb := PackedFloat64Array()     ## the pieces' bounds in plan: x0, x1, z0, z1
	## (main-thread round 2, 11-10) the body's basis beside `pos` (car.global_basis: read with it, set by _place), and
	## what the drive step read from or wants written to the car's node: read before the step, written after it
	## (_drive_calc / _drive_apply), so the step itself is plain data and can run beside the main thread
	var bas := Basis.IDENTITY
	var wreck := false             ## a dead engine or a dead driver (read before the step)
	var rot_y := 0.0               ## a physics car's own yaw (car.rotation.y, read before the step: _to_rails)
	var ops: Array = []            ## rare node writes in order: [OP_PHYS, velocity] / [OP_RAILS]
	var in_set := 0                ## physics cars' inputs this step: 0 none, 1 knocked (no handbrake write), 2 driven
	var in_thr := 0.0
	var in_steer := 0.0
	var in_brake := 0.0
	var in_hb := false
	var pl_n := 0                  ## _place ran this step
	var pl_set := false            ## ... and moved the body
	var pl_xf := Transform3D.IDENTITY
	var pl_still := false
	var pl_steer := 0.0
	var pl_vis := false
	var pl_spin := 0.0             ## the wheels' roll this step (m)
	var side_due := false          ## LOD / cost / lamps / driver this step
	## (play-session hitches, 11-10 night) main thread only, never read by the step: the body's velocity as it was last
	## placed on its path (a late step: the car is carried on along it, _coast), and a car the player took while a
	## step was out (it leaves the traffic when the step is back: no write to it meanwhile)
	var co_vel := Vector3.ZERO
	var co_pos := Vector3.ZERO
	var co_t := 0.0
	var co_on := false
	var took := false
	## (bouncing rigs 11-11, _rail_axles) the axles' places along the body: the front wheels' and the other wheels' mean
	## distance ahead of / behind the origin (m; -1: not a two-axle body, the old pose), and the path behind the piece
	## it is on: the corners it has passed with the distance travelled at each (the newest last, RAIL_TRAIL_M of them)
	var ax_f := -1.0
	var ax_r := -1.0
	var odo := 0.0
	var trail_p := PackedVector3Array()
	var trail_d := PackedFloat64Array()
	## (bouncing rigs 11-11, _coast) where the path puts the body COAST_MAX_S / 2 and COAST_MAX_S on from its last place
	## at its speed (pl_*: the step's; co_*: the main thread's copy, with the place itself, for a late step's frames)
	var pl_co_n := 0
	var pl_co1 := Transform3D.IDENTITY
	var pl_co2 := Transform3D.IDENTITY
	var co_n := 0
	var co_x0 := Transform3D.IDENTITY
	var co_x1 := Transform3D.IDENTITY
	var co_x2 := Transform3D.IDENTITY
	## (traffic sirens round 11-30, _siren_plan) giving way to an emergency vehicle with its siren on
	var sy_mode := 0               ## 0 none, 1 pulling over (one behind it in its way), 2 oncoming (slow, keep right)
	var sy_t := 0.0                ## since the siren was last behind it in its way / coming at it (SY_RESUME_S)
	var sy_hold_t := 0.0           ## stopped for a siren this long (SY_MAX_HOLD_S)
	var sy_ign := 0.0              ## sirens not reacted to for this long (after a give-up)
	var sy_heard := false          ## a moving siren within SY_HEAR_M at its last plan (no lane change; the junction hold)
	var sy_cap := INF              ## the speed the siren leaves it (its last plan's)
	var sy_want := 0.0             ## the sideways offset it moves to (m, + right of its path)
	var sy_f1 := 0.0               ## the offset's first two easing stages (_sy_step)
	var sy_f2 := 0.0
	var sy_off := 0.0              ## the offset now (stepped with the travel: _sy_step)
	var sy_rate := 0.0             ## d sy_off / d travel: its heading off the path's
	var sy_since := 1e9            ## m travelled since it was last on a turn piece (_sy_taper: the offset back in after it)
	var sy_eff := 0.0              ## (rails) the offset as last placed (sy_off x _sy_taper) ...
	var sy_slope := 0.0            ## ... and its change per m since the place before: the heading turned by it

var data: PopData
var lights: TrafficLights
var peds: PedPopulation
var hour := 14.0
var camera: Camera3D
var player_node: Node3D
var rng := RandomNumberGenerator.new()
var agents: Array[Agent] = []
var available: Array = []      ## exported vehicle models
var _pool := {}                ## model -> [GtaVehicle]
var _spawn_t := 0.0
var _pool_queue: Array = []
var _pool_wait := 0
var _pool_t := 0.0
const POOL_BUILD_DT := 0.25
var pool_built := 0
var pool_build_us := 0
var _parts_wait := {}          ## model -> parts taken from the worker, built at the next free frame

## parked cars (car generators)
const PARKED_RANGE := 100.0
const PARKED_DESPAWN := 140.0
## share of the slot's #Parked (FITTED: none of the eight reference frames
## shows a parked car, with 2-4 generators in view in the street shots)
const PARKED_SHARE := 0.05
const PARKED_PROB := 0.15
var max_parked := 10
var parked_cars: Array[Agent] = []
var _cg_state := {}            ## generator index -> true (a car on it) / false (rolled empty)
var _parked_t := 0.0
var _parked_first := true
var _hash_model := {}          ## joaat -> exported model
var _hash_group := {}          ## joaat -> car group name
const LC_COOLDOWN := 6.0
const LC_LEN := 15.0
const LC_TIME := 2.5   ## s of travel a lane change takes (INFERRED; traffic driving round)
## on rails: the tightest turn radius (m) the yaw may follow (a car's turning circle; _place)
const YAW_TURN_R := 4.0
## QC_OLD_TRAFFIC=1: the traffic's motion before the 10-20 fixes (measurement: scripts/capture/traffic_motion_check.gd)
static var OLD_MOTION := OS.get_environment("QC_OLD_TRAFFIC") == "1"
## QC_TRAFFIC_LAG_YAW=1: the rails heading eased towards a point ahead (before stability round 14)
static var LAG_YAW := OS.get_environment("QC_TRAFFIC_LAG_YAW") == "1"
## traffic weave round (10-27): QC_OLD_WEAVE=1, the AI drive and rails smoothing before it
static var OLD_WEAVE := OS.get_environment("QC_OLD_WEAVE") == "1"
const YAW_DIST_M := 2.5   ## INFERRED: the heading settles onto the path within ~2.5-7 m of travel (0.2 s at 12 m/s)
const YAW_MIN_R := 3.0    ## INFERRED: the tightest turn on rails at a crawl (below YAW_CAP_V m/s: no spin on the spot)
const YAW_CAP_V := 3.0
## back on rails after the physics hand-over: metres travelled per metre of lane offset taken out (_place)
const RAIL_BLEND_M := 6.0
## bikes on rails: the lean's time constant (s; INFERRED: the game's riders roll into a junction turn over ~0.3 s)
const BIKE_LEAN_TAU := 0.25
## on rails: the most the heading may be off the body's motion (deg; _place)
const SIDE_MAX_DEG := 20.0
## traffic weave round: a tick's motion this far off the heading (rad) is a path piece running back, not a turn the heading
## lags: no clamp then (_place)
const REVERSE_OFF := PI * 0.8

# measurements
var lane_changes := 0
var ai_us := 0
var frames := 0
var spawned_total := 0
var to_physics := 0
var stops_red := 0

func setup(p_data: PopData, p_lights: TrafficLights, p_peds: PedPopulation, seed_v: int = 2) -> void:
	data = p_data
	lights = p_lights
	peds = p_peds
	rng.seed = seed_v
	for m in data.pop.get("vehicles", []):
		if GtaVehicleModel.exists(m):
			available.append(m)
			_hash_model[PopData.joaat(m)] = m
	for g in data.pop.get("car_groups", {}):
		_hash_group[PopData.joaat(g)] = g
	# Fort Zancudo round (11-07): a car generator's popGroup names the popgroups' *ped* group (Zancudo's 100-odd
	# generators: ARMY, 0xE3D976F3, the marines' group), not the vehicle group: read it as the vehicle group of the same
	# name with the VEH_ prefix (ARMY -> VEH_ARMY: crusader, barracks, barracks2, rhino; INFERRED pairing). Before,
	# the hash matched no car group and the generator took the zone's own civilian cars. QC_OLD_CG_GROUP=1: as before.
	if not OLD_CG_GROUP:
		for g in data.pop.get("car_groups", {}):
			var s := str(g)
			if s.begins_with("VEH_"):
				var h := PopData.joaat(s.trim_prefix("VEH_"))
				if not _hash_group.has(h):
					_hash_group[h] = g
	_fixed_models()
	# traffic variety round (10-26): every road model of the game's car popgroups that is exported, not only the
	# export's population.json "vehicles" (31 models of the 171 the 19 groups name; the island tiles' 24 groups 182)
	for g in data.pop.get("car_groups", {}):
		for m in data.pop["car_groups"][g]:
			# (and a driver's seated clip: caddy2's layout has no sit clip in its dictionary; an empty car is a tell)
			if not (m in available) and road_model(str(m)) and data.pop.get("driver_seats", {}).has(m):
				available.append(m)
				_hash_model[PopData.joaat(m)] = m

## A model the road traffic may drive: exported, a car, motorbike or quad (vehicles.meta type). Not the boats of
## VEH_BOATS* (AmbientAirSea, the marinas' generators), trailers, or the bicycles of VEH_BEACH_BIKE (no pedalling
## rider exported: the beach paths' cyclists are left out, documented in FORMATS.md).
static func road_model(m: String) -> bool:
	if m.begins_with("0x") or not _model_type.has(m):
		return false
	return str(_model_type[m]) in ["VEHICLE_TYPE_CAR", "VEHICLE_TYPE_BIKE", "VEHICLE_TYPE_QUADBIKE"]

## Car generators with a fixed model (CCarGen carModel != 0: the marinas' boats, the hangars' planes, the helipads'
## helicopters, forklifts, trailers...) spawn that model when it is exported (gamedata/vehicles/index.json), not only
## the traffic's population.json "vehicles" (before: 50 boats, 17 planes and 6 helicopters, every fixed generator of a
## non-traffic model, resolved to nothing). _model_kind: model -> boat / sub / heli / plane / car.
static var _index_hash := {}
static var _model_kind := {}
static var _model_type := {}   ## model -> vehicles.meta type (VEHICLE_TYPE_CAR ...)
func _fixed_models() -> void:
	if _index_hash.is_empty():
		var t := FileAccess.get_file_as_string(GtaVehicleModel.VEH_DIR.path_join("index.json"))
		var idx = JSON.parse_string(t) if not t.is_empty() else null
		if idx is Dictionary:
			for m in idx:
				_index_hash[PopData.joaat(m)] = m
				_model_type[m] = str((idx[m] as Dictionary).get("type", ""))
				_model_kind[m] = VehicleDynamics.kind_of({"type": _model_type[m]})
	for h in _index_hash:
		if not _hash_model.has(h):
			_hash_model[h] = _index_hash[h]

## Loads POOL_PER_MODEL cars of each model the area's groups can spawn (the
## vehicle glTF is parsed per instance: done up front, under the loading screen).
## Queues POOL_PER_MODEL cars of each model the area's groups can spawn. They
## are built a few per second (POOL_BUILD_DT) in update(), never several in one
## frame: a vehicle instance parses its glTF (GtaVehicleModel has no template
## cache: scripts/population/proposals/vehicles_templates.patch), ~100-250 ms
## each on the desktop. One of every model first, then the rest.
## Area change (Population.load_area): every car of this area back into the pool, and the pool's cars out of
## the tree, for the next area's TrafficPopulation (adopt_pool): a car built here is never built again (each
## costs 20-100 ms of main-thread instancing on the desktop proxy; the freeway drive rebuilt the pool at every
## area boundary).
func hand_over_pool() -> Dictionary:
	finish_frame()
	_stage_finish_now()   # (vehicle build round: a car half-built joins the pool handed over)
	for ag in agents:
		_release(ag)
	agents.clear()
	for ag in parked_cars:
		_release(ag)
	parked_cars.clear()
	var out := _pool
	_pool = {}
	for m in out:
		for car in out[m]:
			if (car as Node).get_parent() == self:
				remove_child(car)
	return out

## Perf round 10: a population reset (Population._use_area past TILE_MAX tiles) keeps this node and its cars:
## every car back into the pool where it is (no remove_child / add_child of ~75 car subtrees, no disabled-mode
## sweep of the old node: the 40-75 ms pop.use_area frames of the soak), the new data and lights in, then the pool
## topped up for the new data's schedules as preload_pool does after an adopt. Drivers go back to `p_peds`.
##
## Stability round 14 (the 10-21 playtest, video 8:53: "the cars around me disappear and new ones load in right in
## front of me" after "tiles rebased (schedule FREEWAY)"): the cars out on the road stay. Each car's path is mapped
## onto the new data by its road nodes' YND keys (lanes by their end nodes and lane number); a car whose lane is not
## in the new data goes back to the pool only when out of view (else it drives the path it has and is removed
## unseen, as a dead end). Parked cars stay on their generators (by position). The game never empties the road
## around the player when its population streams (INFERRED from the references: no such pop in any capture).
func rebase(p_data: PopData, p_lights: TrafficLights, p_peds: PedPopulation) -> void:
	finish_frame()
	var old := data
	var rev := {}   ## old node index -> YND key
	if old != null:
		for k in old._node_key:
			rev[int(old._node_key[k])] = k
	var keep: Array[Agent] = []
	for ag in agents:
		if old != null and _remap_agent(ag, old, p_data, rev):
			keep.append(ag)
		else:
			_release(ag)
	agents = keep
	# (junction groups are node indices of the old data: every car asks again)
	_jq.clear()
	for ag in agents:
		_j_reset(ag)
	var keep_parked: Array[Agent] = []
	_cg_state.clear()
	for ag in parked_cars:
		var ncg := _remap_parked(ag, old, p_data)
		if ncg >= 0:
			ag.cg = ncg
			_cg_state[ncg] = true
			keep_parked.append(ag)
		else:
			_release(ag)
	parked_cars = keep_parked
	rebase_kept = keep.size() + keep_parked.size()
	_parked_first = keep_parked.is_empty()
	_far_cand = PackedInt32Array()
	_far_at = Vector3.INF
	_want_key = ""
	_w_key = ""
	_res_key = ""
	peds = p_peds
	available.clear()
	_hash_model.clear()
	_hash_group.clear()
	setup(p_data, p_lights, p_peds, rng.seed)
	_adopted = _pool.duplicate()
	preload_pool()

var rebase_kept := 0   ## cars kept through the last rebase (moving and parked)

static func _remap_node(i: int, rev: Dictionary, nd: PopData) -> int:
	if i < 0:
		return -1
	var k: Variant = rev.get(i)
	return int(nd._node_key.get(k, -1)) if k != null else -1

static func _remap_lane(l: int, old: PopData, nd: PopData, rev: Dictionary) -> int:
	if l < 0 or l >= old.lane_from.size():
		return -1
	var f := _remap_node(old.lane_from[l], rev, nd)
	var t := _remap_node(old.lane_to[l], rev, nd)
	if f < 0 or t < 0:
		return -1
	for o in nd.lanes_out[f]:
		if nd.lane_to[o] == t and nd.lane_index[o] == old.lane_index[l]:
			return int(o)
	return -1

## The agent's path onto the new data (its segments' lanes and end nodes); the segments past the first one that does
## not map are dropped (the path is extended again from the new data). False when its own lane is not there.
static func _remap_agent(ag: Agent, old: PopData, nd: PopData, rev: Dictionary) -> bool:
	var segs: Array = []
	for sg in ag.segs:
		var s2: Dictionary = (sg as Dictionary).duplicate()
		var nl := _remap_lane(int(sg["lane"]), old, nd, rev)
		if nl < 0:
			break
		s2["lane"] = nl
		if int(sg.get("end_node", -1)) >= 0:
			var ne := _remap_node(int(sg["end_node"]), rev, nd)
			if ne < 0:
				break
			s2["end_node"] = ne
		segs.append(s2)
	while not segs.is_empty() and bool(segs[-1]["connector"]):
		segs.pop_back()   # (a path ends on a lane: _extend goes on from its end)
	if segs.is_empty():
		return false
	ag.segs = segs
	ag.last_lane = _remap_lane(ag.last_lane, old, nd, rev)
	ag.dead_end = false
	return true

## A parked car's generator in the new data (the same spot), -1 when it is not there.
static func _remap_parked(ag: Agent, old: PopData, nd: PopData) -> int:
	if old == null or ag.cg < 0 or ag.cg >= old.parked.size():
		return -1
	var p: Vector3 = old.parked[ag.cg]["pos"]
	for i in nd.parked.size():
		if (nd.parked[i]["pos"] as Vector3).distance_squared_to(p) < 0.04:
			return i
	return -1

## The previous area's pooled cars (hand_over_pool); before preload_pool, which then queues only what is missing.
var _adopted := {}

func adopt_pool(p: Dictionary) -> void:
	finish_frame()
	for m in p:
		for car in p[m]:
			add_child(car)
			_dormant(car, true)
			# the car is ours now: the previous area's TrafficPopulation is freed, and a stale controller made
			# VehicleDriver skip the hand-over (playtest 10-18: the player sat on the AI driver, which kept driving)
			car.controller = self
		_adopted[m] = p[m]
		_built[m] = int(_built.get(m, 0)) + (p[m] as Array).size()

## The schedule under the camera changed or the data grew (Population, island tiles): the pool is
## topped up with the new schedule's models, one car each during play (each instance is main-thread work:
## the area start builds POOL_PER_MODEL under the loading screen; a model's first car can cost 100-300 ms
## on the desktop proxy), built over the frames as at an area start.
func extend_pool() -> void:
	if _st_pending and not OLD_JOIN_WAIT and not join_frame(0, true):
		_extend_due = true   # (a step is out and not back: topped up when it is)
		return
	finish_frame()
	_refresh_resident()
	for m in _resident_ranked():
		if _pool.size() >= MODELS_MAX:
			break
		if _pool.has(m):
			continue
		_pool[m] = []
		_pool_queue.append(m)

## Perf round 10 (memory): at most MODELS_MAX vehicle models resident (templates, textures, engine banks, pooled
## cars). The 10-20 headset sessions sat at 5.9-6.2 GB (PSS) in constant hard trimming; on the desktop the traffic
## alone was +0.64 GB static and +0.9 GB video for 32 models (pool 74 cars -> 25 saved only 0.1 GB: the models'
## templates and textures are the cost, not the cars). Like the game, which streams a limited set of car models in
## and out with the zone's popgroups (INFERRED count: no public number), the most likely models of the schedule
## under the camera are kept, the current slot's first; the rest go when idle (trim_models). QC_VEH_MODELS sets it.
static var MODELS_MAX := int(OS.get_environment("QC_VEH_MODELS")) if OS.has_environment("QC_VEH_MODELS") else 14

## The current schedule's models, most likely first: the slot of this hour weighted x 10 over the day's slots.
func _ranked_models() -> Array:
	var w := {}
	if data == null:
		return []
	for c in data.car_choices(data.slot(hour), available):
		w[c[0]] = float(w.get(c[0], 0.0)) + float(c[1]) * 10.0
	for s in data.pop.get("schedules", {}).get(data.schedule_name, []):
		for c in data.car_choices(s, available):
			w[c[0]] = float(w.get(c[0], 0.0)) + float(c[1])
	var out := w.keys()
	out.sort_custom(func(a, b): return float(w[a]) > float(w[b]) or (float(w[a]) == float(w[b]) and str(a) < str(b)))
	return out

# -- model streaming (traffic variety round, 10-26) ------------------------------------------------------------------
## The street draws from a resident set of at most MODELS_MAX models (_resident), not the schedule's MODELS_MAX
## most likely ones for good: the set is a weighted sample of the whole schedule (every exported road model of its
## popgroups, each group's % shared over its models, the current slot x 10), with every group of the slot holding
## one model first so the street keeps the slot's mix (car_choices renormalises a group over its resident models).
## Every ROTATE_S one resident model retires (no new spawns; its cars drive on) and another of the schedule comes in
## once the retired one's cars are gone and its pool is freed (trim_models), so the street changes over time like
## the game's, which streams a limited set of car models in and out (INFERRED: no public count or period). A zone
## or hour change keeps the residents the new schedule still spawns and refills from it.
const ROTATE_S := 30.0
static var ROTATE_ON := OS.get_environment("QC_VEH_ROTATE") != "0"   ## QC_VEH_ROTATE=0: no rotation (measurement)
var _resident := {}        ## model -> true: the models new cars are drawn from
var _retired := {}         ## model -> true: out of _resident, its pool freed as soon as no car of it is out
var _res_key := ""
var _rotate_t := ROTATE_S
var _res_check_t := 0.0
static var rotations := 0
## measurement: model -> spawns, per schedule name (scripts/capture/soak_drive.gd prints it)
static var seen_by_schedule := {}

## The schedule's road models with their weights (the current slot x 10 + the day's slots), as _ranked_models.
var _w_cache := {}
var _w_key := ""
func _schedule_weights() -> Dictionary:
	if data == null:
		return {}
	var key := "%s/%d/%d" % [data.schedule_name, int(hour) / 2, available.size()]
	if key == _w_key:
		return _w_cache
	_w_key = key
	var w := {}
	_w_cache = w
	for c in data.car_choices(data.slot(hour), available):
		w[c[0]] = float(w.get(c[0], 0.0)) + float(c[1]) * 10.0
	for s in data.pop.get("schedules", {}).get(data.schedule_name, []):
		for c in data.car_choices(s, available):
			w[c[0]] = float(w.get(c[0], 0.0)) + float(c[1])
	return w

func _pick_weighted(w: Dictionary, skip: Dictionary) -> String:
	var tot := 0.0
	for m in w:
		if not skip.has(m):
			tot += float(w[m])
	if tot <= 0.0:
		return ""
	var r := rng.randf() * tot
	for m in w:
		if skip.has(m):
			continue
		r -= float(w[m])
		if r <= 0.0:
			return m
	for m in w:
		if not skip.has(m):
			return m
	return ""

## Brings the resident set up to date with the schedule under the camera (zone / hour): residents the schedule no
## longer spawns retire, each group of the slot gets one model, the rest is filled by weight.
func _refresh_resident() -> void:
	if data == null:
		return
	var key := "%s/%d" % [data.schedule_name, int(hour) / 2]
	if key == _res_key and _resident.size() >= mini(MODELS_MAX, available.size()):
		return
	_res_key = key
	var w := _schedule_weights()
	for m in _resident.keys():
		if not w.has(m):
			_resident.erase(m)
			_retired[m] = true
	var skip := _resident.duplicate()
	for m in _retired:
		skip[m] = true   # (not back while its old cars are still out: the cap)
	var groups: Array = (data.slot(hour).get("cars", []) as Array).duplicate()
	groups.sort_custom(func(a, b): return float(a[1]) > float(b[1]))
	for g in groups:
		if _resident.size() >= MODELS_MAX or float(g[1]) <= 0.0:
			break
		var gw := {}
		var has := false
		for m in data.pop.get("car_groups", {}).get(g[0], []):
			if w.has(m):
				gw[m] = w[m]
				has = has or _resident.has(m)
		if has or gw.is_empty():
			continue
		var p := _pick_weighted(gw, skip)
		if p != "":
			_resident[p] = true
			skip[p] = true
	while _resident.size() < MODELS_MAX:
		var p := _pick_weighted(w, skip)
		if p == "":
			break
		_resident[p] = true
		skip[p] = true

## The resident models, most likely first (the pool builds them in this order).
func _resident_ranked() -> Array:
	var w := _schedule_weights()
	var out := _resident.keys()
	out.sort_custom(func(a, b): return float(w.get(a, 0.0)) > float(w.get(b, 0.0)) or (float(w.get(a, 0.0)) == float(w.get(b, 0.0)) and str(a) < str(b)))
	return out

## One resident model out, another of the schedule in (ROTATE_S). The one retired: the resident used longest ago
## that is not the only model of a group of the slot; the one in: by weight, of the same group when it can be.
func _rotate() -> void:
	if data == null or not _pool_queue.is_empty() or _stage != null or _retired.size() > 1:
		return   # (a swap at a time: the next waits for the last one's successor to be built; the cap holds, extend_pool)
	var w := _schedule_weights()
	if w.size() <= _resident.size():
		return   # the schedule has no more models than the set
	var group_n := {}
	var groups_of := {}
	for g in data.slot(hour).get("cars", []):
		for m in data.pop.get("car_groups", {}).get(g[0], []):
			if _resident.has(m):
				group_n[g[0]] = int(group_n.get(g[0], 0)) + 1
				groups_of[m] = (groups_of.get(m, []) as Array) + [g[0]]
	# (the fewest cars out first: its pool is freed soonest; then the one used longest ago)
	var n_out := {}
	for ag in agents:
		n_out[ag.model] = int(n_out.get(ag.model, 0)) + 1
	for ag in parked_cars:
		n_out[ag.model] = int(n_out.get(ag.model, 0)) + 1
	var out := ""
	var best := INF
	for m in _resident:
		var sole := false
		for g in groups_of.get(m, []):
			sole = sole or int(group_n[g]) <= 1
		if sole:
			continue
		var score := float(n_out.get(m, 0)) * 1.0e13 + float(_model_used.get(m, 0))
		if score < best:
			best = score
			out = m
	if out == "":
		return
	var same := {}
	for g in groups_of.get(out, []):
		for m in data.pop.get("car_groups", {}).get(g, []):
			if w.has(m) and not _resident.has(m):
				same[m] = w[m]
	var skip := _resident.duplicate()
	var inn := _pick_weighted(same, skip) if not same.is_empty() else _pick_weighted(w, skip)
	if inn == "":
		return
	_resident.erase(out)
	_retired[out] = true
	_resident[inn] = true
	rotations += 1

## Every second: the resident set against the schedule, the retired models' frees, the next resident's build.
func _stream_models(dt: float) -> void:
	_res_check_t -= dt
	if _res_check_t > 0.0:
		return
	_res_check_t = 1.0
	if ROTATE_ON and not loading:
		_rotate_t -= 1.0
		if _rotate_t <= 0.0:
			_rotate_t = ROTATE_S
			_rotate()
	# retired models whose cars are all back: freed now (no MODEL_IDLE_S wait), making room for the next resident
	var out_now := {}
	for ag in agents:
		out_now[ag.model] = true
	for ag in parked_cars:
		out_now[ag.model] = true
	for m in _retired.keys():
		if _resident.has(m):
			_retired.erase(m)
		elif not out_now.has(m) and not _parts_wait.has(m) and m != _stage_m:
			if _pool.has(m) or _pool_queue.has(m):
				_drop_model(m)
			_retired.erase(m)
	extend_pool()

## measurement (soak_drive): the resident set, the pool's models and the spawns per schedule so far
func models_report() -> String:
	finish_frame()
	var per := PackedStringArray()
	var all := {}
	for sn in seen_by_schedule:
		per.append("%s=%d" % [sn, (seen_by_schedule[sn] as Dictionary).size()])
		for m in seen_by_schedule[sn]:
			all[m] = true
	return "resident %d %s; pool %d; available %d; rotations %d; seen %d; by schedule %s" % [_resident.size(),
		",".join(_resident_ranked()), _pool.size(), available.size(), rotations, all.size(), " ".join(per)]

## The models new road cars are drawn from: the resident ones with a pool.
func _spawnable() -> Array:
	var out := []
	for m in _pool:
		if _resident.has(m):
			out.append(m)
	return out

func preload_pool() -> void:
	GtaVehicleModel.warm_shaders()
	VehicleJackScript.warm()   # the carjack's clip in before the player can take a car
	if FrameProbe.installed:
		load("res://scripts/vehicles/boat_wake.gd").warm()   # (stall frames 11-11: the boats' wake material, not at the first boat)
	var models := {}
	# perf round 10: the schedule under the camera's MODELS_MAX most likely models (was every schedule of the
	# loaded zones: 32 models on the island tiles), the adopted ones counted first
	var aw := _schedule_weights()
	for m in _adopted:
		models[m] = true
		# (traffic variety round: the cars handed over stay residents when this schedule spawns them; the others
		# retire, freed once none of theirs is out)
		if aw.has(m) and _resident.size() < MODELS_MAX:
			_resident[m] = true
		elif not _resident.has(m) and m in available:
			_retired[m] = true
	_refresh_resident()
	for m in _resident_ranked():
		if models.size() >= MODELS_MAX:
			break
		models[m] = true
	_pool_queue.clear()
	for m in _adopted:
		_pool[m] = _adopted[m]
	for k in POOL_PER_MODEL:
		for m in models:
			if not _pool.has(m):
				_pool[m] = []
			if k >= (_adopted[m] as Array).size() if _adopted.has(m) else true:
				_pool_queue.append(m)
	_adopted = {}
	# one car per POOL_BUILD_DT: VehicleReflections.ensure() adds the scene's
	# probe deferred, so cars made in the same frame each made a probe of their
	# own (30 probes: the 9 fps / crash; fixed in ensure() by the proposal patch,
	# avoided here because the next car comes frames later)
	_pool_wait = 2

## set by Population while the world's loading screen is up: the pool builds a car every frame then (the
## first car of an area cost 0.9-1.2 s and each further one 20-90 ms of main-thread instancing on the
## desktop proxy; during play they were the traffic half of the "slows down when peds load in")
var loading := false

## QC_POOL_PLAYTEST=1 (measurement): the pool builds as in play from the start (the headset's case where the loading
## screen ended before the pool was built)
var _playtest := OS.get_environment("QC_POOL_PLAYTEST") == "1"

func _build_pool_step(dt: float) -> void:
	var ld := loading and not _playtest
	if _stage != null:
		_pool_t -= dt
		_stage_step(ld)
		return
	if _pool_queue.is_empty():
		return
	if _pool_wait > 0:
		_pool_wait -= 1
		return
	_pool_t -= dt
	if _pool_t > 0.0 and not ld:
		return
	# the model's template is prepared off the main thread (GtaVehicleModel.
	# request_template): build the first queued car whose template is in
	var pick := -1
	var tq := Time.get_ticks_usec()
	for i in _pool_queue.size():
		if pick >= 0 and Time.get_ticks_usec() - tq > 2000:
			break   # (stability round 7: the templates' commits over several frames, not all in one)
		var qm: String = _pool_queue[i]
		# perf round 6: during play only a model's first car, or a further one a spawn asked for (_demand)
		if ON_DEMAND and not ld and not _demand.has(qm) and not _has_none(qm):
			continue
		GtaVehicleModel.request_template(qm)
		if pick < 0 and GtaVehicleModel.template_ready(qm):
			pick = i
	FrameProbe.add("pool.tpl", Time.get_ticks_usec() - tq)
	if pick < 0:
		return
	# perf round 2: the scene copy and materials are made on a worker first (GtaVehicleModel.request_parts),
	# and during play one heavy build per frame across the systems (FrameProbe.claim_heavy)
	var pm: String = _pool_queue[pick]
	var parts: Dictionary = _parts_wait.get(pm, {})
	if parts.is_empty():
		var tp := Time.get_ticks_usec()
		GtaVehicleModel.request_parts(pm)
		parts = GtaVehicleModel.take_parts(pm)
		FrameProbe.add("pool.parts", Time.get_ticks_usec() - tp)
		if parts.is_empty():
			return   # the parts job is running
	if not ld and not FrameProbe.claim_heavy():
		_parts_wait[pm] = parts   # another system built something heavy this frame: next frame
		return
	# the model's shared dashboard dials in a frame of their own
	var tpl: Dictionary = GtaVehicleModel._templates.get(pm, {})
	var tdl := Time.get_ticks_usec()
	var dials_ok := ld or tpl.is_empty() or VehicleDials.ensure_shared(pm, tpl["manifest"])
	# frontload round: behind the loading screen, a live set of the model's dials too (the player's entry takes it)
	if ld and not tpl.is_empty():
		VehicleDials.prewarm_spare(pm, tpl["manifest"])
	if ld:
		VehicleDials.ViewportPool.fill()   # (perf round 72 on High (12): the in-play dials / scope viewports, made here)
	FrameProbe.add("pool.dials", Time.get_ticks_usec() - tdl)
	if not dials_ok:
		_parts_wait[pm] = parts
		return
	_parts_wait.erase(pm)
	_pool_t = POOL_BUILD_DT
	var m: String = _pool_queue.pop_at(pick)
	_demand.erase(m)
	if STAGED and not ld:
		_stage_begin(m, {} if parts.has("failed") else parts, tdl)
		return
	var t0 := Time.get_ticks_usec()
	var car := _make(m, {} if parts.has("failed") else parts)
	pool_build_us += Time.get_ticks_usec() - t0
	FrameProbe.add("pool.make", Time.get_ticks_usec() - t0)
	if not ld and build_hist.size() < 1000:
		var parts_ms := {}   # (vehicle build round: every build's sections, for soak_drive's means)
		for k in FrameProbe._sections:
			if (str(k).begins_with("veh.") or str(k).begins_with("pool.")) and int(FrameProbe._sections[k]) > 50:
				parts_ms[k] = snappedf(int(FrameProbe._sections[k]) / 1000.0, 0.1)
		build_hist.append([m, snappedf((Time.get_ticks_usec() - t0) / 1000.0, 0.1), snappedf((Time.get_ticks_usec() - tdl) / 1000.0, 0.1),
			_has_none(m) or int(_built.get(m, 0)) == 1, parts_ms, snappedf((Time.get_ticks_usec() - tdl) / 1000.0, 0.1), 1])
	if car:
		_pool[m].append(car)
		_built[m] = int(_built.get(m, 0)) + 1
		pool_built += 1
	if _pool_queue.is_empty():
		print("[traffic] pool: %d cars built over the frames, %.0f ms of instancing in all" % [pool_built, pool_build_us / 1000.0])

## Vehicle build round (10-26): in play a car is built over several frames (GtaVehicle.spawn_begin / spawn_step), not
## in one: the 5.9-13.6 ms a car of the desktop soak (the traffic variety round's 241 builds in 15 min, one frame each)
## become steps of at most ~STAGE_BUDGET_US + one step a frame. The car goes into the tree first, dormant (hidden, no
## process, no physics, its collision out, 1 km under the map: _dormant), and joins the pool, where spawns take cars
## from, only once its last step is done: never seen nor in play half-built. Under the loading screen the build stays
## in one go (_make). QC_VEH_STAGED=0: every build in one frame (before).
static var STAGED := OS.get_environment("QC_VEH_STAGED") != "0"
## steps run in a frame while the build's main thread this frame is under this (the next one may still take its own)
const STAGE_BUDGET_US := 1000
var _stage: GtaVehicle = null   ## the car being built
var _stage_m := ""
var _stage_us := 0              ## main thread so far
var _stage_worst := 0           ## its worst frame
var _stage_frames := 0
var _stage_first := false
var _stage_parts := {}          ## (measurement) the build's sections, summed over its frames

func _stage_begin(m: String, parts: Dictionary, t_frame: int) -> void:
	var t0 := Time.get_ticks_usec()
	var car := GtaVehicle.new()
	car.name = "Traffic_%s_%d" % [m, spawned_total + _pool.size() * 10 + rng.randi() % 1000]
	car.visible = false
	car.process_mode = Node.PROCESS_MODE_DISABLED
	car.position = Vector3(0, -1000, 0)
	add_child(car)
	_dormant(car, true)
	car.spawn_begin(m, parts)
	# the vehicle's summary line printed on a worker (each print 1-11 ms of main thread on the desktop proxy)
	car.log_async = true
	_stage = car
	_stage_m = m
	_stage_us = Time.get_ticks_usec() - t0
	_stage_worst = 0
	_stage_frames = 0
	_stage_first = _has_none(m)
	_stage_parts = {}
	_stage_step(false, t_frame)

## One frame of the staged build: steps while under STAGE_BUDGET_US (all of them when `all`: the loading screen
## came up meanwhile, or the pool is handed over). t_frame: when this frame's build work began (the dials, the begin).
func _stage_step(all: bool, t_frame: int = -1) -> void:
	if t_frame < 0:
		if not all and not FrameProbe.claim_heavy():
			return   # another system built something heavy this frame: next frame
		t_frame = Time.get_ticks_usec()
	var t0 := Time.get_ticks_usec()
	var r := GtaVehicle.STEP_MORE
	while r == GtaVehicle.STEP_MORE:
		r = _stage.spawn_step()
		if not all and Time.get_ticks_usec() - t_frame >= STAGE_BUDGET_US:
			break
	var now := Time.get_ticks_usec()
	_stage_us += now - t0
	pool_build_us += now - t0
	_stage_worst = maxi(_stage_worst, now - t_frame)
	_stage_frames += 1
	FrameProbe.add("pool.make", now - t0)
	for k in FrameProbe._sections:
		if str(k).begins_with("veh.") or str(k).begins_with("pool."):
			_stage_parts[k] = int(_stage_parts.get(k, 0)) + int(FrameProbe._sections[k])
	if r == GtaVehicle.STEP_MORE:
		return
	var car := _stage
	var m := _stage_m
	_stage = null
	_stage_m = ""
	if r == GtaVehicle.STEP_FAILED:
		car.queue_free()
		return
	car.controller = self   # VehicleDriver hands the car over with player_took()
	_dormant(car, true)
	if build_hist.size() < 1000 and not all:
		var parts_ms := {}
		for k in _stage_parts:
			if int(_stage_parts[k]) > 50:
				parts_ms[k] = snappedf(int(_stage_parts[k]) / 1000.0, 0.1)
		build_hist.append([m, snappedf(_stage_us / 1000.0, 0.1), snappedf(_stage_us / 1000.0, 0.1), _stage_first, parts_ms,
			snappedf(_stage_worst / 1000.0, 0.1), _stage_frames])
	if not _pool.has(m):
		_pool[m] = []
	_pool[m].append(car)
	_built[m] = int(_built.get(m, 0)) + 1
	pool_built += 1
	if _pool_queue.is_empty():
		print("[traffic] pool: %d cars built over the frames, %.0f ms of instancing in all" % [pool_built, pool_build_us / 1000.0])

## The car being built, if any, finished now (the pool handed over) or dropped (its model went: freed piecewise).
func _stage_finish_now() -> void:
	while _stage != null:
		_stage_step(true)

func _stage_drop() -> void:
	if _stage != null:
		_free_cars.append(_stage)
		_stage = null
		_stage_m = ""

## Perf round 6: the pool's further cars of a model are built during play only when a spawn wanted that model and
## found its pool empty (each build is one main-thread frame of 10-40 ms on the headset, 35-350 ms for a model's
## first car: the 21:28 / 21:39 device logs' population.physics rows while the traffic filled up). Under the
## loading screen everything queued is built as before; the world fades in once every model has its first car
## (firsts_pending, pipeline_warmup).
var ON_DEMAND := OS.get_environment("QC_POOL_DEMAND") != "0"   ## QC_POOL_DEMAND=0: every queued car in play (before)
var _demand := {}   ## model -> true: a spawn wanted it and its pool was empty
## measurement: [model, make ms, dials + make ms, first of its model, {section: ms}, worst frame ms, frames] of each
## car built during play (soak_drive prints the spread; one frame before the staged build)
static var build_hist: Array = []
var _built := {}    ## model -> cars built (pooled or out driving)

func _has_none(m: String) -> bool:
	return int(_built.get(m, 0)) == 0 and (_pool.get(m, []) as Array).is_empty()

## True while a queued model has no car at all yet (its first build is still to come).
func firsts_pending() -> bool:
	if _stage != null and _stage_first:
		return true
	for m in _pool_queue:
		if _has_none(m):
			return true
	return false

func _make(m: String, parts: Dictionary = {}) -> GtaVehicle:
	var t0 := Time.get_ticks_usec()
	var car := GtaVehicle.new()
	car.name = "Traffic_%s_%d" % [m, spawned_total + _pool.size() * 10 + rng.randi() % 1000]
	car.log_async = STAGED   # (its summary line printed on a worker: 4-10 ms a car under the loading screen)
	add_child(car)
	t0 = Population._probe("veh.mk.add", t0)
	if not car.spawn(m, parts):
		car.queue_free()
		return null
	t0 = Population._probe("veh.mk.spawn", t0)
	car.controller = self   # VehicleDriver hands the car over with player_took()
	_dormant(car, true)
	Population._probe("veh.mk.dormant", t0)
	return car

## A pooled car does nothing: hidden, no process (wheel / LOD updates), no
## physics, its collision off.
func _dormant(car: GtaVehicle, on: bool) -> void:
	_set_kinematic(car, true)
	car.visible = not on
	car.set_process(not on)
	car.process_mode = Node.PROCESS_MODE_DISABLED if on else Node.PROCESS_MODE_INHERIT
	if on:
		car.global_position = Vector3(0, -1000, 0)

func _set_kinematic(car: GtaVehicle, on: bool) -> void:
	car.wait_for_ground = false
	car.freeze_mode = RigidBody3D.FREEZE_MODE_KINEMATIC
	var xf := car.global_transform
	var was := car.freeze
	car.freeze = on
	if on and not was and not OLD_REFREEZE and car.is_inside_tree():
		# (11-08, as PoliceDispatch._parked, ba61f980) a body frozen again at rest keeps the kinematic target it had on
		# its rails, and the next step put it back there (a knocked parked car jumped back to its spot): its transform
		# is set again where it stands, on the physics server and the node. QC_OLD_TRAFFIC_REFREEZE=1: not.
		PhysicsServer3D.body_set_state(car.get_rid(), PhysicsServer3D.BODY_STATE_TRANSFORM, xf)
		car.global_transform = xf
	car.set_physics_process(not on)
	car.handbrake = false

func _ride_height(car: GtaVehicle) -> float:
	var lowest := INF
	for w in car.wheels:
		lowest = minf(lowest, float(w["pos"].y) + car.hd.lower + 1.0 / (car.hd.susp_force * maxf(car.wheels.size(), 1)) - float(w["radius"]))
	return -lowest if is_finite(lowest) else 0.5

func _camera_pos() -> Vector3:
	var c := camera if camera else get_viewport().get_camera_3d()
	return c.global_position if c else Vector3.ZERO

func _in_view(p: Vector3) -> bool:
	var c := camera if camera else get_viewport().get_camera_3d()
	if not OLD_VIEW_CACHE and c != null and XrView._xr(c):
		return _in_view_xr(c, p + Vector3.UP)
	return c != null and XrView.in_frustum(c, p + Vector3.UP)

## Traffic round (11-05 n): XrView.in_frustum for the XR camera made its six planes (XrView._planes) at every call: ~45
## calls a frame (every car's release test, the spawns' and parked cars' view tests). The planes are kept with the
## projection and camera transform they were made from and made again when either differs (Projection / Transform3D
## ==: exact), so every answer is in_frustum's own. QC_OLD_VIEW_CACHE=1: in_frustum at every call, as before.
static var OLD_VIEW_CACHE := OS.get_environment("QC_OLD_VIEW_CACHE") == "1"
var _vc_proj := Projection.IDENTITY
var _vc_xf := Transform3D()
var _vc_planes: Array = []
var _vc_have := false

func _in_view_xr(c: Camera3D, p: Vector3) -> bool:
	if not c.is_inside_tree():
		return false
	var o: Array = []
	if not XrView.projection(c, o):
		return true
	var pr: Projection = o[0]
	var xf := c.get_camera_transform()
	if not _vc_have or pr != _vc_proj or xf != _vc_xf:
		_vc_planes = XrView._planes(pr, xf)
		_vc_proj = pr
		_vc_xf = xf
		_vc_have = true
	for pl: Plane in _vc_planes:
		if pl.is_point_over(p):
			return false
	return true

# -- per physics tick ----------------------------------------------------------

var skip_ai := false   ## measurement switch (scripts/capture/pop_perf.gd)

func update(dt: float) -> void:
	if skip_ai:
		return
	# (a step still out: only when nothing joined it in its frame. Play-session hitches 11-10 night: the main thread
	# does not wait for it. While it is out the traffic's own data is the thread's: nothing is released, spawned or
	# read this frame, the time is kept for the next step, and the join carries the cars on along their paths.)
	dt = _late_gate(dt)
	if dt < 0.0:
		return
	var tps := Time.get_ticks_usec()
	_build_pool_step(dt)
	FrameProbe.add("traffic.pool", Time.get_ticks_usec() - tps)
	var tfr := Time.get_ticks_usec()
	_stream_models(dt)
	_free_step()
	_trim_t -= dt
	# (only under memory pressure: freeing a pooled car is 10-20 ms of main thread on the desktop proxy, and the
	# long-drive soak's growth was the caches, not the pool: 74 -> 87 cars over 29 km)
	# (perf round 10: also whenever more than MODELS_MAX models are resident; the frees are piecewise now)
	if _trim_t <= 0.0 and TRIM_ON and (MemBudget.pressure > 0 or _pool.size() > MODELS_MAX):
		_trim_t = 5.0
		trim_models(MemBudget.pressure > 1)
	FrameProbe.add("traffic.trim", Time.get_ticks_usec() - tfr)
	var t0 := Time.get_ticks_usec()
	frames += 1
	var cam := _camera_pos()
	var sl := data.slot(hour)
	var trl := Time.get_ticks_usec()
	for ag in agents:
		_read_pose(ag)   # (the physics cars moved in the ticks; the release, spawn and wake passes read pos / bas too)
	for i in range(agents.size() - 1, -1, -1):
		var ag := agents[i]
		var p := ag.car.global_position
		var d := p.distance_to(cam)
		var at_end := ag.dead_end and ag.segs.size() == 1 and ag.s >= _seg_len(ag.segs[0]) - 0.5
		# the player sits in it (a hand-over that did not reach us): it leaves the traffic now
		if ag.car.rider:
			player_took(ag.car)
			continue
		# never under the player's nose (a car the player stands in front of stays)
		if player_node and p.distance_to(player_node.global_position) < 40.0 and not at_end:
			ag.seen = true
			continue
		var seen := _in_view(p)
		ag.seen = seen
		# (11-01 evening: a car stuck 30 s went in view too, cars vanishing out of a jam in front of the player; in view
		# it now stays until STUCK_SEEN_S. QC_OLD_STUCK=1: as before)
		var stuck_out := ag.stuck_t > 30.0 and (OLD_STUCK or not seen or ag.stuck_t > STUCK_SEEN_S)
		if (d > DESPAWN and not seen) or d > DESPAWN_SEEN or (d > DESPAWN_UNSEEN and not seen and not ag.physics) or stuck_out \
				or (at_end and not _in_view(p)):
			_release(ag)
			agents.remove_at(i)
	FrameProbe.add("traffic.release", Time.get_ticks_usec() - trl)
	_spawn_t -= dt
	if _spawn_t <= 0.0:
		var want := mini(int(round(float(sl.get("max_cars", 0)) * CAR_SHARE * density)), max_cars)
		if agents.size() >= want:
			_spawn_t = 0.15
		elif OLD_BUDGET or FrameBudget.allow(&"traffic.spawn", FrameBudget.LOW, 4):
			# (main-thread round 11-10: a due spawn waits for a frame with room, at most 4 frames)
			_spawn_t = 0.15
			var tsp := Time.get_ticks_usec()
			if _spawn_on_thread():
				_spawn_request(cam, sl, agents.size() < want / 2)   # (main-thread round 10: searched on the thread)
			else:
				_spawn(cam, sl, agents.size() < want / 2)
			FrameProbe.add("traffic.spawn", Time.get_ticks_usec() - tsp)
			if not OLD_BUDGET:
				FrameBudget.done(&"traffic.spawn")
	var tkn := Time.get_ticks_usec()
	_wake_step(dt)
	FrameProbe.add("traffic.knock", Time.get_ticks_usec() - tkn)
	_st_sl = sl
	_st_tps = tps
	_st_t0 = t0
	_st_post = true
	_sec_us.fill(0)
	_sec_used.fill(0)
	_step_begin(dt, cam)

## (tests) The cars' drive step alone, as update runs it: the reads, every car's step, the writes (with `async_on`
## the step on the traffic's thread, waited for here).
func drive_step(dt: float, cam: Vector3) -> void:
	finish_frame()
	_st_post = false
	_step_begin(dt, cam)
	finish_frame(false)

func _step_begin(dt: float, cam: Vector3) -> void:
	var tdr := Time.get_ticks_usec()
	_driver_slots = 1
	_ext_slots = CHAIN_EXT_SLOTS
	# main-thread round 2 (11-10): everything the drive step reads from outside the traffic's own data is read here, on
	# the main thread, before it: each car's pose (pos, bas: as the 11-05 position cache, now with the basis), a dead
	# engine or driver, the player's place, the peds a car stops for. The step (_drive_calc for every car, in order)
	# then touches plain data only and writes no node: what it wants written is kept on the agent and written by
	# _drive_apply. With `async_on` (Population: the game; not the tests) the step runs on the traffic's own thread
	# while the main thread goes on with the frame, and finish_frame (the TrafficJoin node, late in the frame; or any
	# call into the traffic before it) waits for it and writes the nodes. Else (and with QC_OLD_TRAFFIC_ASYNC=1, the
	# 11-05 QC_OLD_POS_CACHE, or per-car sections) each car's writes follow its step at once, on the main thread, in
	# the order they always had. The same arithmetic in the same order either way: test_traffic_overlap's state hash
	# is the one from before the split.
	for ag in agents:
		_read_car(ag)
	_read_world()
	# main-thread round 11-10 (FrameBudget): with a budget set, the plans of a frame beyond PLAN_SLICE_US wait a frame
	# (rails cars further than PLAN_HOLD_M, at most PLAN_HOLD_MAX frames: a burst of due plans is spread, each still
	# within 45 ms of its 0.1-0.3 s slot), and under pressure a far and unseen rails car (the FAR_PLAN cars) steps every
	# other frame over both frames' time. Near, seen and physics cars: every frame, as before. QC_OLD_TRAFFIC_BUDGET=1
	# (or no budget: the desktop, the tests): as before.
	_plan_spent_us = 0
	_plan_cap_us = PLAN_SLICE_US if (not OLD_BUDGET and FrameBudget.active()) else 0
	_st_press = not OLD_BUDGET and FrameBudget.pressed()
	_st_dt = dt
	_st_end_t = _vis_t   # (the time this step's places are for, on the frames' clock: _coast)
	stepped_s += dt
	_st_cam = cam
	_st_tdr = tdr
	_st_task_us = 0
	if _can_async():
		_ensure_worker()
		_st_pending = true
		_late_frame = false
		async_steps += 1
		_st_main_us = Time.get_ticks_usec() - tdr
		_st_post_us = Time.get_ticks_usec()
		_sem_go.post()
		return
	_st_now = true
	_drive_all()
	_st_now = false
	if _sp_req:
		_spawn_run()
		_spawn_apply()
	_post_step(false)

## -- the drive step beside the main thread (main-thread round 2) ------------------------------------------------------
## QC_OLD_TRAFFIC_ASYNC=1: the step on the main thread, each car's node writes right after its own step, as before
static var OLD_ASYNC := OS.get_environment("QC_OLD_TRAFFIC_ASYNC") == "1"
const OP_PHYS := 1
const OP_RAILS := 2
## set by Population in the game (a TrafficJoin node calls finish_frame late in the frame); tests set it and call
## finish_frame themselves
var async_on := false
var async_steps := 0       ## (measurement) steps run on the thread
var async_wait_us := 0     ## (measurement) time finish_frame waited for the thread
var async_task_us := 0     ## (measurement) the thread's time in the steps
var async_early := 0       ## (measurement) steps joined before the join node (a call into the traffic)
var _pl_ok := false
var _pl_pos := Vector3.ZERO
var _ped_pos := PackedVector3Array()
## (traffic sirens round 11-30, _read_sirens) the emergency vehicles whose siren is on, read before the step
var _em_pos := PackedVector3Array()
var _em_fwd := PackedVector3Array()     ## their heading (flat, unit)
var _em_v := PackedFloat32Array()       ## their forward speed (m/s)
var _em_car: Array = []                 ## the vehicles (a traffic car with a siren never gives way to itself)
var _em_park := PackedVector3Array()    ## while any siren is on: points along the parked cars' bodies ...
var _em_park_r := PackedFloat32Array()  ## ... and the body's half width at each
var _st_press := false
var _st_dt := 0.0
var _st_cam := Vector3.ZERO
var _st_sl: Dictionary = {}
var _st_tps := 0
var _st_t0 := 0
var _st_tdr := 0
var _st_main_us := 0
var _st_task_us := 0
var _st_pending := false
var _st_now := false       ## the step applies each car's writes as it goes (not on the thread)
var _st_post := true       ## the rest of update's frame follows the step (not drive_step)
var _sec_quiet := false
var _worker: Thread
var _worker_quit := false
var _sem_go: Semaphore
var _sem_done: Semaphore

## (main thread) What a car's step reads of its node: the pose, a dead engine or driver, a physics body's yaw.
func _read_car(ag: Agent) -> void:
	_read_pose(ag)
	ag.wreck = not ag.car.engine_alive() or (ag.driver != null and bool(ag.driver.get_meta("qc_dead", false)))
	if ag.physics:
		ag.rot_y = ag.car.rotation.y

## (main thread) What the steps read of the world: the player's place, the peds a car stops for.
func _read_world() -> void:
	_pl_ok = player_node != null
	_pl_pos = player_node.global_position if _pl_ok else Vector3.ZERO
	_ped_pos.clear()
	if peds:
		for p in peds.peds:
			if not is_instance_valid(p):
				continue   # (a corpse freed since the peds' last update: stability round 12)
			if p.state == AmbientPed.DRIVER or not p.visible:
				continue
			_ped_pos.append(p.global_position)
	_read_sirens()

## (main thread; traffic sirens round 11-30) The emergency vehicles whose siren is on (SirenLights.live: the player's
## car, the dispatch's units, any vehicle with a siren fitted): where, which way, how fast; and while any is on, the
## parked cars' bodies (the kerb a car pulls over to). Nothing on: two empty clears and a loop over the few sirens fitted.
func _read_sirens() -> void:
	_em_pos.clear()
	_em_fwd.clear()
	_em_v.clear()
	_em_car.clear()
	_em_park.clear()
	_em_park_r.clear()
	if OLD_SIREN_YIELD:
		return
	for sl in SirenLights.live:
		if not is_instance_valid(sl) or not sl.siren_on():
			continue
		var car := sl.get_parent() as Node3D
		if car == null:
			continue
		var xf := car.global_transform
		var f := -xf.basis.z
		f.y = 0.0
		if f.length_squared() < 1e-4:
			continue
		_em_pos.append(xf.origin)
		_em_fwd.append(f.normalized())
		var gv := car as GtaVehicle
		_em_v.append(gv.speed if gv != null else 0.0)
		_em_car.append(car)
	if _em_pos.is_empty():
		return
	for pk in parked_cars:
		var c := pk.car
		if c == null or not is_instance_valid(c) or not c.is_inside_tree():
			continue
		var xf := c.global_transform
		var hw := maxf((c.hull_max.x - c.hull_min.x) * 0.5, 0.8)
		var reach := maxf(maxf(c.hull_max.z, -c.hull_min.z) - hw, 0.0)
		var ax := xf.basis.z
		ax.y = 0.0
		ax = ax.normalized() if ax.length_squared() > 1e-4 else Vector3.ZERO
		_em_park.append(xf.origin)
		_em_park.append(xf.origin + ax * reach)
		_em_park.append(xf.origin - ax * reach)
		_em_park_r.append(hw)
		_em_park_r.append(hw)
		_em_park_r.append(hw)

## One car's step with its reads before and its writes after (tests that drive single cars; the game: update).
func _drive(ag: Agent, dt: float, cam: Vector3) -> void:
	finish_frame()
	_read_car(ag)
	_read_world()
	_drive_calc(ag, dt, cam)
	_drive_apply(ag)

## car.global_transform into pos / bas (main thread).
func _read_pose(ag: Agent) -> void:
	var car := ag.car
	if car.is_inside_tree():
		var xf := car.global_transform
		ag.pos = xf.origin
		ag.bas = xf.basis
	else:
		ag.pos = car.position
		ag.bas = car.basis

func _can_async() -> bool:
	# (the node at the origin: a car's local transform is its global one, which _place_calc relies on)
	return async_on and not OLD_ASYNC and not OLD_POS_CACHE and BATCH_SECTIONS and is_inside_tree() \
		and global_transform == Transform3D.IDENTITY

func _ensure_worker() -> void:
	if _worker != null:
		return
	_sem_go = Semaphore.new()
	_sem_done = Semaphore.new()
	_worker_quit = false
	_worker = Thread.new()
	_worker.start(_worker_main)

func _worker_main() -> void:
	# (the step reads script variables of the cars and nothing of the scene tree; the checks would only turn a
	# missed node read into an error and a zero)
	Thread.set_thread_safety_checks_enabled(false)
	# (main-thread round 3: the main thread waits for this step at the join, so the main thread's priority)
	ThreadTune.here("traffic", ThreadTune.MAIN_NICE)
	ThreadTune.here_env("traffic", "QC_TRAFFIC_NICE")   # (stall frames 11-11: unset by default)
	if ThreadTune.WATCH:
		ThreadTune.traffic_tid = ThreadTune.my_tid()   # (QC_STALL_ATTR=1: this thread's time on and off a core in a long frame)
	while true:
		_sem_go.wait()
		if _worker_quit:
			return
		var t0 := Time.get_ticks_usec()
		if TEST_STALL_EVERY > 0 and async_steps % TEST_STALL_EVERY == 0:
			OS.delay_msec(TEST_STALL_MS)   # (tests, measurement: a thread without a core)
		_drive_all()
		_spawn_run()   # (main-thread round 10: an asked spawn pass, after the cars' step)
		_st_task_us = maxi(Time.get_ticks_usec() - t0, 1)
		_sem_done.post()

func _stop_worker() -> void:
	finish_frame()
	if _worker == null:
		return
	_worker_quit = true
	_sem_go.post()
	_worker.wait_to_finish()
	_worker = null

## Every car's step, in the agents' order (the thread, or the main thread with `_st_now`).
func _drive_all() -> void:
	var dt := _st_dt
	var cam := _st_cam
	var press := _st_press
	var trace := TRACE
	_tr_car_us = 0
	_tr_car = null
	for ag in agents:
		if press and ag.hold_k < 1 and not ag.physics and not ag.seen and ag.dist > FAR_PLAN_M:
			ag.hold_k += 1
			ag.hold_dt += dt
			step_holds += 1
			continue
		var tc := 0
		var s0 := 0
		var s1 := 0
		var s2 := 0
		if trace:
			tc = Time.get_ticks_usec()
			s0 = _sec_us[S_EXTEND]
			s1 = _sec_us[S_PLAN]
			s2 = _sec_us[S_PLACE]
		if ag.hold_k > 0:
			ag.hold_k = 0
			var hd := ag.hold_dt
			ag.hold_dt = 0.0
			_drive_calc(ag, dt + hd, cam)
		else:
			_drive_calc(ag, dt, cam)
		if trace:
			var us := Time.get_ticks_usec() - tc
			if us > _tr_car_us:
				_tr_car_us = us
				_tr_car = ag
				_tr_car_parts = [_sec_us[S_EXTEND] - s0, _sec_us[S_PLAN] - s1, _sec_us[S_PLACE] - s2]
		if _st_now:
			_drive_apply(ag)

## (main thread) The step out on the thread waited for and its node writes made, then the rest of the frame's
## update. Nothing when no step is out. Called by the TrafficJoin node (Population), and first thing by everything
## that reads or changes the traffic from outside its own update (`early`).
func finish_frame(early: bool = true) -> void:
	if not _st_pending:
		return
	if early:
		async_early += 1
	var tw := Time.get_ticks_usec()
	_sem_done.wait()
	_taken(tw)

## -- Play-session hitches (11-10 night): the main thread does not wait for the step ----------------------------------
## The user's play log of 11-10 (20:40): in 77 of its 264 five-second windows the traffic thread's step took 50-410 ms
## (it costs 1.4 ms a frame), with the time in whatever part it was in (two windows: 259 and 268 ms inside
## _place_calc, sixty lines of arithmetic), and the main thread waited for it: at the join (traffic.join: 16.4 s of
## the session), and inside whatever called into the traffic first (the tiles' swap right after the step's start, a
## struck car, a car entry). The step is not slow, its thread is not running (see FORMATS.md "Play-session hitches
## (11-10 night)").
## So the join asks instead of waiting (JOIN_GRACE_US at most): a step that is not back leaves its cars where the
## last one put them, carried on along their paths at the speed they had (_coast: a straight line, for at most
## COAST_MAX_S), and the next update asks again before anything else: until it is back nothing of the traffic's data
## is touched by the main thread (no release, spawn, read or parked pass) and the frames' time is kept (_late_dt) for
## the next step, which drives it in one (as a far car's held step does). The step that comes back late places its
## cars where they are by then (its place plus that time at its speed). The calls into the traffic that happen in
## play no longer wait either: counts() answers from the last step; a car the player takes is the player's at once
## and only its entry in `agents` goes when the step is back (the step's writes and the carry-on leave it alone); a
## struck or woken car is handled when the step is back; Population's tile swap and the schedule's pool top-up wait
## for a frame with the step in. Area changes, the pool's hand-over and the tests' drive_step still
## wait (finish_frame). With the step back in time, as on every frame of the desktop runs, nothing differs: the same
## calls in the same order. QC_OLD_TRAFFIC_JOIN_WAIT=1: the join and the calls wait, as before.
static var OLD_JOIN_WAIT := OS.get_environment("QC_OLD_TRAFFIC_JOIN_WAIT") == "1"
const JOIN_GRACE_US := 1000   ## the join waits this long for a step about to end (asked every JOIN_POLL_US)
const JOIN_POLL_US := 100
const COAST_MAX_S := 0.5      ## a late step's cars are carried on for this long at most; its time beyond is not driven
const COAST_AGE_MAX_S := 0.75 ## ... and never a car whose last placement is older than this
var async_late := 0           ## (measurement) steps not back at their frame's join
var async_late_frames := 0    ## (measurement) frames drawn without their step
var async_late_max_us := 0    ## (measurement) the longest a step was out when a join asked
var async_deferred := 0       ## (measurement) calls into the traffic put off until the step was back
var late_lost_s := 0.0        ## (measurement) time not driven (steps out for over COAST_MAX_S)
var stepped_s := 0.0          ## (measurement) time the steps were given
var _late_dt := 0.0           ## the time of the updates that found the step still out
var _late_frame := false      ## the step in flight has been missed by a join or an update
var _vis_t := 0.0             ## the frames' clock (s): every update's time, late or not (never the time dropped)
var _st_end_t := 0.0          ## the frames' clock at the end of the step in flight / last taken back
var _apply_adv := 0.0         ## (_place_apply) a late step's placement is moved on by this time
var _st_post_us := 0
var _deferred: Array[Callable] = []
var _extend_due := false
var _counts_last := {}
## (tests, measurement) the thread sleeps TEST_STALL_MS in every TEST_STALL_EVERY-th step: a thread without a core
static var TEST_STALL_EVERY := int(OS.get_environment("QC_TRAFFIC_TEST_STALL_EVERY")) if OS.has_environment("QC_TRAFFIC_TEST_STALL_EVERY") else 0
static var TEST_STALL_MS := int(OS.get_environment("QC_TRAFFIC_TEST_STALL_MS")) if OS.has_environment("QC_TRAFFIC_TEST_STALL_MS") else 0

## (main thread, the update's first thing) A step still out is asked for. Not back: -1 (the frame's time kept for the
## next step, at most COAST_MAX_S of it; nothing of the traffic may be touched this frame). Else the time to step:
## `dt` and the time of the frames a late step was out.
func _late_gate(dt: float) -> float:
	if _st_pending:
		if OLD_JOIN_WAIT:
			finish_frame()
		elif not join_frame(0, true):
			if _late_dt + dt <= COAST_MAX_S:
				_late_dt += dt
				_vis_t += dt
			else:
				late_lost_s += dt   # (a step out for longer than the cars are carried on: that time is not driven)
			_late_frame = true
			return -1.0
	_vis_t += dt
	if _late_dt > 0.0:
		dt += _late_dt
		_late_dt = 0.0
	return dt

## (tests) drive_step with the join asking instead of waiting: true when the step came back within `grace_us`.
func drive_step_ask(dt: float, cam: Vector3, grace_us: int) -> bool:
	dt = _late_gate(dt)
	if dt >= 0.0:
		_st_post = false
		_step_begin(dt, cam)
	return join_frame(grace_us)

## Whether a step is out on the thread (the traffic's data is the thread's until it is taken back).
func step_out() -> bool:
	return _st_pending

## (main thread) The step taken back if it has ended, without waiting for it (`grace_us`: at most that long, for a
## step about to end). True when no step is out afterwards. From the TrafficJoin node a step that is not back counts
## as late and its cars are carried on for the frame; `from_update`: the next frame's update asking first.
func join_frame(grace_us: int = JOIN_GRACE_US, from_update: bool = false) -> bool:
	if not _st_pending:
		return true
	if OLD_JOIN_WAIT:
		finish_frame(false)
		return true
	var tw := Time.get_ticks_usec()
	var ok := _sem_done.try_wait()
	while not ok and Time.get_ticks_usec() - tw < grace_us:
		OS.delay_usec(JOIN_POLL_US)
		ok = _sem_done.try_wait()
	if ok:
		_taken(tw)
		return true
	var now := Time.get_ticks_usec()
	async_wait_us += now - tw
	tr_wait_us += now - tw
	if not from_update:
		if not _late_frame:
			_late_frame = true
			async_late += 1
		async_late_frames += 1
		async_late_max_us = maxi(async_late_max_us, now - _st_post_us)
		FrameProbe.add("traffic.join", now - tw)
		FrameProbe.add("w.traffic.late", now - _st_post_us)   # (how long the thread's step has been out: not main-thread time)
		_coast()
	return false

## (main thread) A late step's cars carried on: each where its last placement and its speed then put it by now on the
## frames' clock (a straight line from that place; a far car, placed every third tick, from its own last place, so no
## car is ahead of its path when its next place comes in). The clock stops COAST_MAX_S after the step went out.
func _coast() -> void:
	for ag in agents:
		if ag.co_on and not ag.took and ag.co_vel != Vector3.ZERO:
			var age := _vis_t - ag.co_t
			if age > 0.0 and age < COAST_AGE_MAX_S:
				if ag.co_n == 2:
					ag.car.transform = _coast_pose(ag.co_x0, ag.co_x1, ag.co_x2, age)   # (along its path: _pose_ahead)
				else:
					ag.car.position = ag.co_pos + ag.co_vel * age

## (main thread) A call into the traffic while a step is out and not back yet: run when it is. False (nothing put
## off: go on now) when no step is out, or it has just ended and was taken back here.
func _put_off(c: Callable) -> bool:
	if not _st_pending or OLD_JOIN_WAIT:
		return false
	if join_frame(0, true):
		return false
	_deferred.append(c)
	async_deferred += 1
	return true

## (main thread) The ended step's node writes, then the rest of the frame's update and the calls put off meanwhile.
func _taken(tw: int) -> void:
	_st_pending = false
	var ta := Time.get_ticks_usec()
	async_wait_us += ta - tw
	async_task_us += _st_task_us
	_trace_step(ta - tw)
	FrameProbe.add("traffic.join", ta - tw)
	FrameProbe.add("w.traffic.task", _st_task_us)   # (the thread's time: not the main thread's)
	_st_now = true
	_sec_quiet = true
	_apply_adv = _late_dt   # (0 for a step back in its own frame)
	for ag in agents:
		_drive_apply(ag)
	_apply_adv = 0.0
	_sec_quiet = false
	_st_now = false
	var te := Time.get_ticks_usec()
	FrameProbe.add("traffic.apply", te - ta)
	_spawn_apply()   # (main-thread round 10: the car the thread's spawn pass found; before the parked pass)
	te = Time.get_ticks_usec()
	_st_main_us += te - tw
	_post_step(true)
	if not _deferred.is_empty():
		var q := _deferred
		_deferred = []
		for c in q:
			c.call()
	if _extend_due:
		_extend_due = false
		extend_pool()

## -- (measurement) the thread's steps ---------------------------------------------------------------------------------
## QC_TRAFFIC_TRACE=1: each car's time in the step (the dearest car of a step is named in its [slow_step] line);
## QC_SLOW_STEP_US=<us>: a step that took the thread longer prints `[slow_step]` (its cars, its parts, the dearest car).
## trace_report(): the steps since the last report: count, the thread's ms a step mean / max, steps of 2 / 5 / 20 / 50 ms
## and more, the main thread's longest wait, the late steps and the frames drawn without one.
static var TRACE := OS.get_environment("QC_TRAFFIC_TRACE") == "1"
static var SLOW_STEP_US := int(OS.get_environment("QC_SLOW_STEP_US")) if OS.has_environment("QC_SLOW_STEP_US") else 0
static var live: TrafficPopulation = null
var tr_steps := 0
var tr_task_us := 0
var tr_task_max_us := 0
var tr_over := [0, 0, 0, 0]
var tr_wait_max_us := 0
var tr_wait_us := 0
var tr_car_max_us := 0
var tr_car_max := ""
var _tr_car_us := 0
var _tr_car: Agent = null
var _tr_car_parts := [0, 0, 0]

func _trace_step(wait_us: int) -> void:
	live = self
	var us := _st_task_us
	tr_steps += 1
	tr_task_us += us
	tr_task_max_us = maxi(tr_task_max_us, us)
	var k := 0
	for lim in [2000, 5000, 20000, 50000]:
		if us >= lim:
			tr_over[k] += 1
		k += 1
	tr_wait_max_us = maxi(tr_wait_max_us, wait_us)
	tr_wait_us += wait_us
	var who := ""
	if TRACE and _tr_car != null:
		who = "%s %d us (extend %d, plan %d, place %d) dist %.0f v %.1f segs %d physics %s reason %s" % [_tr_car.model, _tr_car_us,
			_tr_car_parts[0], _tr_car_parts[1], _tr_car_parts[2], _tr_car.dist, _tr_car.v, _tr_car.segs.size(), _tr_car.physics, _tr_car.reason]
		if _tr_car_us > tr_car_max_us:
			tr_car_max_us = _tr_car_us
			tr_car_max = who
	if SLOW_STEP_US > 0 and us >= SLOW_STEP_US:
		FrameProbe.say("[slow_step] %d us: %d cars, extend %d us, plan %d us, place %d us, the main thread waited %d us%s%s" % [us, agents.size(),
			_sec_us[S_EXTEND], _sec_us[S_PLAN], _sec_us[S_PLACE], wait_us, (" | dearest car: " + who) if who != "" else "",
			" | LATE" if _late_frame else ""])

static func trace_report() -> String:
	var t := live
	if t == null or not is_instance_valid(t):
		return "no traffic thread"
	var n := maxi(t.tr_steps, 1)
	var s := "steps %d, the thread %.2f ms a step (max %.1f), steps >= 2 / 5 / 20 / 50 ms: %d / %d / %d / %d, the main thread's longest wait %.2f ms (%.3f ms a step), late steps %d (%d frames without their step, out for %.0f ms at most), put off %d, time not driven %.2f s, spawn passes cut %d, spawn passes on the thread %d, join %s%s" % [
		t.tr_steps, t.tr_task_us / 1000.0 / n, t.tr_task_max_us / 1000.0, t.tr_over[0], t.tr_over[1], t.tr_over[2], t.tr_over[3],
		t.tr_wait_max_us / 1000.0, t.tr_wait_us / 1000.0 / n, t.async_late, t.async_late_frames, t.async_late_max_us / 1000.0,
		t.async_deferred, t.late_lost_s, t.spawn_try_cuts, t.spawn_thread_passes, "waits (old)" if OLD_JOIN_WAIT else "asks",
		(" | dearest car: " + t.tr_car_max) if t.tr_car_max != "" else ""]
	t.tr_steps = 0
	t.tr_task_us = 0
	t.tr_task_max_us = 0
	t.tr_over = [0, 0, 0, 0]
	t.tr_wait_max_us = 0
	t.tr_wait_us = 0
	t.tr_car_max_us = 0
	t.tr_car_max = ""
	t.async_late = 0
	t.async_late_frames = 0
	t.async_late_max_us = 0
	t.async_deferred = 0
	t.late_lost_s = 0.0
	t.spawn_try_cuts = 0
	t.spawn_thread_passes = 0
	return s

## (main thread) After the cars' steps and writes: the sections, the parked cars, the tick's statistics.
func _post_step(on_thread: bool) -> void:
	if not _st_post:
		return
	if BATCH_SECTIONS and on_thread:
		for k in SECTIONS.size():
			if _sec_used[k]:
				FrameProbe.add("w." + SECTIONS[k], _sec_us[k])   # (the thread's time, not the main thread's)
	elif BATCH_SECTIONS:
		for k in SECTIONS.size():
			if _sec_used[k]:
				FrameProbe.add(SECTIONS[k], _sec_us[k])
	var tpk := Time.get_ticks_usec()
	# (on the thread: the main thread's part of the drive, the reads before and the wait and writes after)
	FrameProbe.add("traffic.drive", _st_main_us if on_thread else tpk - _st_tdr)
	_update_parked(_st_dt, _st_cam, _st_sl)
	FrameBudget.done(&"traffic.parked")   # (when the pass ran)
	FrameProbe.add("traffic.parked", Time.get_ticks_usec() - tpk)
	var tick := (_st_tdr - _st_tps + _st_main_us + Time.get_ticks_usec() - tpk) if on_thread else Time.get_ticks_usec() - _st_tps
	ai_us += tick - (_st_t0 - _st_tps)
	tick_n += 1
	tick_sum_us += tick
	tick_max_us = maxi(tick_max_us, tick)
	if tick > 2000:
		tick_over_2ms += 1

## perf round 6: per physics tick, the whole update (pool step included): count, sum, worst, ticks over 2 ms
## (scripts/capture/traffic_probe.gd)
var tick_n := 0
var tick_sum_us := 0
var tick_max_us := 0
var tick_over_2ms := 0

## The player takes `car` (VehicleDriver: entering it, or pulling its driver out):
## it leaves the traffic for good (out of agents / parked_cars, never back to the pool,
## no AI input, no driver reacquired). Its driver is jacked (VehicleJack: the game's
## jack_base_victim clip from the seat to the road beside the driver door, then it
## walks away from the car; a seat with no exported jack clip: put out at the door),
## the body gets full physics, collision and wheel updates, the player's LOD. The car
## moves up to the Population node: a rebuilt population (Population._use_area frees
## this node) would free the player's car with it. A parked car's generator stays
## empty until it is out of range. Returns false for a car that is not ours.
func player_took(car: GtaVehicle) -> bool:
	# (play-session hitches 11-10 night: a step out and not back is not waited for. The car is the player's at once,
	# as before: its driver, its body, its place in the tree. Only its entry in `agents`, the list the thread is
	# walking, stays until the step is back; `took` keeps the step's writes and the carry-on off it meanwhile)
	var out := _st_pending and not OLD_JOIN_WAIT and not join_frame(0, true)
	if not out:
		finish_frame()
	for list in [agents, parked_cars]:
		for i in list.size():
			var ag: Agent = list[i]
			if ag.car != car:
				continue
			if ag.took:
				return true
			var jacked := ag.driver
			ag.driver = null
			if ag.parked and ag.cg >= 0:
				_cg_state[ag.cg] = false
				if not OLD_TAKEN and ag.cg < data.parked.size():
					_cg_taken[cg_key(data.parked[ag.cg]["pos"])] = weakref(car)
			var v0 := car.linear_velocity if ag.physics else -car.global_basis.z * ag.v
			if out and list == agents:
				ag.took = true
				async_deferred += 1
				_deferred.append(func() -> void: agents.erase(ag))
				if not car.freeze:
					v0 = car.linear_velocity   # (the body's own: `physics` and `v` are the thread's while the step is out)
				elif ag.co_on:
					v0 = ag.co_vel
			else:
				list.remove_at(i)
			if jacked != null and peds:
				if not is_instance_valid(jacked) or VehicleJackScript.start(peds, jacked, car) == null:
					if is_instance_valid(jacked):
						peds.release_driver(jacked)
			if get_parent() != null and car.get_parent() == self:
				car.reparent(get_parent())
			car.disable_mode = CollisionObject3D.DISABLE_MODE_REMOVE
			car.process_mode = Node.PROCESS_MODE_INHERIT
			car.visible = true
			car.collision_layer = 1
			car.collision_mask = 1
			car.contact_monitor = true
			car.set_process(true)
			_set_kinematic(car, false)
			car.linear_velocity = v0
			car.throttle = 0.0
			car.brake = 0.0
			car.steer = 0.0
			car.hold_still = false   # (a struck parked car's held wheels: _wake)
			car.handbrake = false
			car.model.lod_override = ""
			car.controller = null
			taken = taken.filter(func(c: Variant) -> bool: return is_instance_valid(c))   # (12-24: VehicleUpkeep frees them)
			taken.append(car)
			return true
	return false

## cars the player has taken (no longer traffic; moved up to the Population node)
var taken: Array[GtaVehicle] = []
const VehicleJackScript := preload("res://scripts/vehicles/vehicle_jack.gd")

func _release(ag: Agent) -> void:
	_j_leave(ag)
	ag.car.hold_still = false   # (a struck parked car's: the pooled body may come back as moving traffic)
	ag.car.handbrake = false
	if ag.driver and peds:
		peds.release_driver(ag.driver)
		ag.driver = null
	_dormant(ag.car, true)
	_model_used[ag.model] = Time.get_ticks_msec()
	# a damaged car (dents, a VehicleDamage state, a wreck) never comes back as a fresh one: its burnt paint, broken
	# glass and dead engine would ride along on the next spawn; freed instead (piecewise, _free_step)
	if ag.car.wrecked() or ag.car.impacts > 0 or ag.car.get_node_or_null("VehicleDamage") != null:
		_free_cars.append(ag.car)
		return
	if not _pool.has(ag.model):
		_pool[ag.model] = []   # (a model trimmed while this car was out: it is the schedule's again)
	_pool[ag.model].append(ag.car)

# -- memory (stability round 7) ---------------------------------------------------
## The 10-19 headset session was killed by the Quest's memory limit after a drive from the city to Sandy Shores:
## the pool kept every model it ever built (cars, templates, textures, engine banks) while the schedules along the
## way brought new ones (the desktop soak: 32 -> 36+ templates, 857 -> 1024 cached textures in 8 km). Like the
## game, which streams vehicle models in and out with the zones' popgroups, a model the current schedule no longer
## spawns and no car of it has been out for MODEL_IDLE_S goes while the app is over its memory budget (MemBudget
## pressure 1; MODEL_IDLE_PRESSURE_S at pressure 2): its pooled cars (one freed per frame), and, when nothing else
## holds it, its template, textures and engine banks (GtaVehicleModel.evict).
const MODEL_IDLE_S := 45.0
## QC_MEM_TRIM=0 (measurement): no trims, the pool keeps every model as before (with --no-mem-budget: the old memory curve)
static var TRIM_ON := OS.get_environment("QC_MEM_TRIM") != "0"
var _trim_t := 5.0
const MODEL_IDLE_PRESSURE_S := 5.0
var _model_used := {}      ## model -> msec a car of it was last taken out or put back
var _free_cars: Array = [] ## pooled cars of trimmed models, freed one per frame
var models_trimmed := 0

## The models the current schedule spawns (every slot of the day), and those out on the road or parked.
var _want_cache := {}
var _want_key := ""

func _models_wanted() -> Dictionary:
	var key := "%s/%d" % [data.schedule_name, int(hour)] if data != null else ""
	if key != _want_key:
		_want_key = key
		_want_cache = {}
		# perf round 10: the schedule's MODELS_MAX most likely models (was every model of the schedule); traffic
		# variety round: the resident set (_refresh_resident)
		_refresh_resident()
		for m in _resident:
			_want_cache[m] = true
	var want := _want_cache.duplicate()
	for ag in agents:
		want[ag.model] = true
	for ag in parked_cars:
		want[ag.model] = true
	return want

## Drops the pooled cars of models that are idle and out of the schedule; returns how many models went.
func trim_models(pressure: bool) -> int:
	finish_frame()
	var want := _models_wanted()
	var now := Time.get_ticks_msec()
	var idle_ms := (MODEL_IDLE_PRESSURE_S if pressure else MODEL_IDLE_S) * 1000.0
	var gone: Array = []
	for m in _pool.keys():
		if want.has(m) or _demand.has(m) or _parts_wait.has(m) or m == _stage_m:
			continue
		if not _model_used.has(m):
			_model_used[m] = now   # (first seen idle now)
			continue
		if now - int(_model_used[m]) < idle_ms:
			continue
		gone.append(m)
	for m in gone:
		_drop_model(m)
	return gone.size()

## A model out of the pool: its pooled cars freed piecewise (_free_step), then its template (GtaVehicleModel.evict).
func _drop_model(m: String) -> void:
	if m == _stage_m:
		_stage_drop()
	for car in _pool.get(m, []):
		_free_cars.append(car)
	_pool.erase(m)
	_built.erase(m)
	_model_used.erase(m)
	_demand.erase(m)
	_pool_queue = _pool_queue.filter(func(q): return q != m)
	models_trimmed += 1
	_evict_q.append(m)

## Models whose cars are being freed: their template goes once the last one is.
var _evict_q: Array = []

func _free_step() -> void:
	if not _free_cars.is_empty():
		var car: Node = _free_cars.back()
		# perf round 10: a few nodes per tick (1 ms), not the whole car in one (10-20 ms)
		# (the car is dormant: hidden, no process, out of the pool and the agents)
		if not is_instance_valid(car) or Population.free_piecewise(car, 1000):
			_free_cars.pop_back()
		return
	if _evict_q.is_empty():
		return
	var m: String = _evict_q.pop_front()
	if _pool.has(m):
		return   # wanted again meanwhile
	if not GtaVehicleModel.evict(m) and (GtaVehicleModel._tpl_tasks.has(m) or GtaVehicleModel._tpl_tex.has(m) 			or GtaVehicleModel._parts_tasks.has(m)):
		_evict_q.append(m)   # (a worker job of it still runs: later; before, the template stayed for good)
		if GtaVehicleModel._parts_tasks.has(m):
			# a parts job nobody will take (the model went while it ran): its scene copy freed when done
			var r: Variant = GtaVehicleModel.take_parts(m).get("root")
			if is_instance_valid(r) and r is Node and (r as Node).get_parent() == null:
				RenderFree.free_node(r)   # stability round 21: built on a worker, its materials may still be queued

## `th` (main-thread round 10): the pass's search on the traffic's thread after the cars' step (_spawn_run): the view
## from the planes kept by _spawn_request, the other cars from their pos read at the update's start (what their nodes
## held then: the same values the old pass read), no node touched; the found car and agent are left in _sp_car /
## _sp_ag for _spawn_apply (main thread, at the join). `anywhere` comes already resolved.
func _spawn(cam: Vector3, sl: Dictionary, anywhere: bool, th := false) -> void:
	# stability round 14 (the 10-21 playtest: after a tile rebase emptied the road, new cars appeared 40 m ahead in
	# view): the half-empty fill places cars in view only under the loading screen; in play a car comes in out of
	# view (SPAWN_MIN..SPAWN_MAX) or far down the road (FAR_MIN..), as the game's do
	if not th:
		anywhere = anywhere and (loading or OS.get_environment("QC_TRAFFIC_FILL_IN_VIEW") == "1")
	var tq := Time.get_ticks_usec()
	var choices := data.car_choices(sl, _spawnable())
	if choices.is_empty():
		choices = data.car_choices(sl, _pool.keys())   # (a zone change: the new set's models still building)
	if OS.has_environment("QC_TRAFFIC_ONLY"):
		# (measurement only, vehicles and wildlife round 10-31: the riders probe) the traffic of these models
		choices = []
		for om in OS.get_environment("QC_TRAFFIC_ONLY").split(","):
			choices.append([om, 1.0])
	if choices.is_empty():
		return
	# a share of the spawns goes to lanes in view far down the street (the game
	# shows traffic hundreds of metres down an avenue, coronas to 300 m)
	var far := rng.randf() < FAR_SHARE
	if _far_at.distance_to(cam) > 8.0:
		_far_cand = data.lanes_near(cam, FAR_MAX)
		_far_at = cam
	var cand := _far_cand if far else data.lanes_near(cam, SPAWN_MAX)
	if th:
		_sp_lanes_us += Time.get_ticks_usec() - tq
	else:
		FrameProbe.add("traffic.spawn.lanes", Time.get_ticks_usec() - tq)
	if cand.is_empty():
		return
	# play-session hitches (11-10 night): a pass tries up to 10 lanes, and a try that gets as far as the car's first
	# path (_extend: a junction's curves and lane choice, 10-30 ms on the desktop at an interchange) and is then
	# refused (a squeezed step, past its line) goes on to the next: traffic.spawn 44-54 ms in the jet's low pass back
	# to the airport in both desktop runs, the play log's population.traffic 69 and 141 ms there. With a frame budget
	# (the headset; not the desktop or the tests: as the plans' slice) a pass that has used SPAWN_TRY_US stops trying;
	# the next pass is 0.15 s later. QC_OLD_SPAWN_TRIES=1: all 10, as before.
	var t_try0 := Time.get_ticks_usec()
	var try_cap := (_sp_try_cap if th else not OLD_SPAWN_TRIES and not OLD_BUDGET and FrameBudget.active())
	var try_us := SPAWN_TRY_THREAD_US if th else SPAWN_TRY_US
	for _try in 10:
		if try_cap and _try > 0 and Time.get_ticks_usec() - t_try0 > try_us:
			spawn_try_cuts += 1
			return
		var l := cand[rng.randi() % cand.size()]
		var mid := data.lane_a[l].lerp(data.lane_b[l], 0.5)
		var d := mid.distance_to(cam)
		if far:
			if d < FAR_MIN or not (_sp_in_view(mid) if th else _in_view(mid)):
				continue
		elif not anywhere and (d < SPAWN_MIN or (_sp_in_view(mid) if th else _in_view(mid))):
			continue
		if anywhere and (d < 12.0 or (d < 40.0 and (_sp_in_view(mid) if th else _in_view(mid)))):
			continue
		# YND density 0..15 as the spawn weight
		if rng.randi() % 16 > int(data.node_density[data.lane_from[l]]) + 2:
			continue
		if data.lane_length(l) < 4.0 or (_car_near_pos(mid, 14.0) if th else _car_near(mid, 14.0)) or (data.lanes_out[data.lane_to[l]] as Array).is_empty():
			continue
		if not OLD_SPAWN_GAP and _in_junction_box(l, mid):
			continue   # (11-02 d) not inside a junction: a mule spawned past its line at 7.7 m/s across an admitted turn, Legion's (108, -995)
		var m := PopData.pick(choices, rng)
		var pool: Array = _pool.get(m, [])
		if pool.is_empty():
			_demand[m] = true
			continue
		var car: GtaVehicle = pool.pop_back()
		_model_used[m] = Time.get_ticks_msec()
		var seen: Dictionary = seen_by_schedule.get(data.schedule_name, {})
		seen[m] = int(seen.get(m, 0)) + 1
		seen_by_schedule[data.schedule_name] = seen
		var ag := Agent.new()
		ag.car = car
		ag.model = m
		if not th:
			_read_pose(ag)   # (th: at _spawn_apply; nothing of the search reads the new agent's pose)
		ag.ride_h = _ride_height(car)
		ag.bike = car.wheels.size() == 2
		ag.bank = _bank_of(car)
		ag.rest = car.hd.lower + 1.0 / (car.hd.susp_force * maxf(car.wheels.size(), 1))
		ag.front = absf(car.hull_min.z) if car.hull_min.z < 0.0 else 2.2
		ag.rear = car.hull_max.z if car.hull_max.z > 0.0 else 2.2
		if car.wheels.size() >= 2:
			ag.wb = absf(float(car.wheels[0]["pos"].z) - float(car.wheels[-1]["pos"].z))
		_set_axles(ag)
		var d0 := data.lane_b[l] - data.lane_a[l]
		ag.yaw = atan2(-d0.x, -d0.z)
		ag.dist = data.lane_a[l].distance_to(cam)
		ag.segs = [_lane_seg(l)]
		ag.s = data.lane_length(l) * 0.5
		ag.v = data.lane_speed(l) * 0.7
		# (11-03 g) not with its front over the lane's light or stop line: a bus spawned mid-way along Vinewood's 9.8 m bay
		# 528:250 -> 528:247 stood with its front 3.5 m past the line, in the sweep of the turns there (the benson turning
		# 1.87 rad from the north passed 1.2 m from it). The line is the lane's end; the body stays behind it.
		# QC_OLD_SPAWN_LINE=1: such spawns as before
		var to_line := data.lane_length(l) * 0.5 - ag.front - STOP_GAP
		var line_end := data.light_of_stop.has(data.lane_to[l]) or int(data.node_special[data.lane_to[l]]) == 16
		if not OLD_SPAWN_LINE and line_end and to_line < 0.5:
			pool.append(car)
			seen[m] = int(seen[m]) - 1
			spawn_line_skips += 1
			continue
		# spawned short of a red / amber stop line: slow enough to stop at it
		if lights and lights.stop_state(data.lane_to[l]) != TrafficLights.GO:
			ag.v = minf(ag.v, _stop_speed(data.lane_length(l) * 0.5 - 1.5 if OLD_SPAWN_LINE else to_line))
		if not OLD_SPAWN_GAP:
			# (11-02 d) and slow enough to stop behind the car ahead: a bus spawned 15 m behind a bus standing in a queue,
			# at 0.7 of the lane's speed, had no room to stop (bodies + GAP + 5.6 m of braking) and drove 3 m into it,
			# Legion's (267, -910). No room at all for the body: not this lane
			var room := _spawn_room(ag, mid, d0.normalized(), th)
			if room < 0.0:
				pool.append(car)
				seen[m] = int(seen[m]) - 1
				continue
			ag.v = minf(ag.v, _stop_speed(room))
			# (and slow enough for a turn just ahead: a car spawned 7 m short of Vinewood's (210, 200) 1.67 rad turn, at
			# 0.7 of the lane's 12.5 m/s, took it at 6.8 m/s on a 5.8 m radius: a heading snap)
			var tex := Time.get_ticks_usec()
			_extend(ag)
			if th:
				_sp_extend_us += Time.get_ticks_usec() - tex
			else:
				FrameProbe.add("traffic.spawn.extend", Time.get_ticks_usec() - tex)   # (freeway main thread 11-12, measurement)
			var along := data.lane_length(l) * 0.5
			var squeezed := false
			var ref := d0   ## (the way the road runs before the piece: the last lane or turn piece's direction)
			for k in range(1, ag.segs.size()):
				var sg: Dictionary = ag.segs[k]
				if along > 40.0:
					break
				var step_pc := bool(sg["connector"]) and float(sg["turn"]) <= 0.35
				if not OLD_SPAWN_STEP and step_pc and absf(_seg_dir_off(sg, ref)) > SPAWN_STEP_MAX:
					squeezed = true   # (11-03 e) a step squeezed into what is left of the lane: see SPAWN_STEP_MAX
					break
				if not step_pc:
					ref = (sg["b"] as Vector3) - (sg["a"] as Vector3)
				if bool(sg["connector"]) and float(sg["turn"]) > 0.35:
					var v_turn := clampf(6.5 * (PI * 0.5) / maxf(float(sg["turn"]), 0.01), 2.5, 6.5)
					if sg.has("r"):
						v_turn = clampf(minf(v_turn, sqrt(JC_ACC * float(sg["r"]))), 2.5, 6.5)
					ag.v = minf(ag.v, sqrt(v_turn * v_turn + 2.0 * DECEL * 0.5 * along))
				along += _seg_len(sg)
			if squeezed:
				pool.append(car)
				seen[m] = int(seen[m]) - 1
				spawn_step_skips += 1
				continue
			if not OLD_SPAWN_ENTRY:
				# (11-03 h) nor with its front past its junction's entry line (the junction plan's line, _jspan, which can lie
				# before the lane's end): it would go in unasked. Little Seoul's 4279 (-645, -959): a benson spawned 3.6 m
				# into the 7.2 m lane 3620 past its line was in the junction at once and turned left across the rear of a
				# bus admitted before it and standing in the box (the unasked entry checks only admitted cars' ways, not
				# their bodies). QC_OLD_SPAWN_ENTRY=1: such spawns as before
				_jspan(ag)
				var past := ag.jg >= 0 and ag.j_in - ag.front < STOP_GAP + 0.5
				# (11-04 j) nor where it could not stop at that line: a bus spawned on Legion's 8447 at 8.6 m/s 9.2 m short
				# of 7931's entry (the merge at (154, -899)) asked first at 2.2 m with the queue to the light at (172, -848)
				# already past the exit, could not stop even at full braking and went in on the commit: it stood in the
				# span, light 7897's cars held behind it (seed 37: 2 gridlocks once round j's red-beyond rule held the
				# rest). Not spawned there (made elsewhere); slowing it to stop at the line instead (QC_SPAWN_ASK_SLOW=1)
				# changed every run's traffic and cost flow. QC_OLD_SPAWN_ASK=1: spawned at the lane's speed, as before
				if not past and ag.jg >= 0 and not OLD_SPAWN_ASK:
					var v_ask := _stop_speed(ag.j_in - ag.front - STOP_GAP)
					if v_ask < ag.v:
						spawn_ask_slows += 1
						if SPAWN_ASK_SKIP:
							past = true   # (not spawned here: as one past its line)
						else:
							ag.v = v_ask
				ag.j_tick = -1
				ag.jg = -1
				if past:
					pool.append(car)
					seen[m] = int(seen[m]) - 1
					spawn_entry_skips += 1
					continue
		ag.plan_t = rng.randf() * PLAN_DT
		if th:
			_sp_car = car
			_sp_ag = ag
			return
		_spawn_wake(ag, car)
		return

## (main thread) A found car woken, painted, lit and placed, and its agent added (the pass's last part).
func _spawn_wake(ag: Agent, car: GtaVehicle) -> void:
	var tw := Time.get_ticks_usec()
	_dormant(car, false)
	car.set_process(false)
	var rest := car.hd.lower + 1.0 / (car.hd.susp_force * maxf(car.wheels.size(), 1))
	for i in car.wheels.size():
		car.model.set_wheel(i, 0.0, 0.0, rest + car.hd.raise)
	tw = Population._probe("traffic.spawn.wake", tw)
	_paint(car)
	tw = Population._probe("traffic.spawn.paint", tw)
	# headlights on in the dark: visualsettings.dat vehicle.lights.sunset / sunrise (20 / 6.5 h; VehicleLamps)
	car.lights = VehicleLamps.night_hour(hour)
	tw = Population._probe("traffic.spawn.lights", tw)
	_place(ag, 0.0)
	Population._probe("traffic.spawn.place", tw)
	agents.append(ag)
	spawned_total += 1

## (11-02 d) QC_OLD_SPAWN_GAP=1: a spawn keeps 0.7 of the lane's speed whatever stands ahead
static var OLD_SPAWN_GAP := OS.get_environment("QC_OLD_SPAWN_GAP") == "1"
static var OLD_SPAWN_TRIES := OS.get_environment("QC_OLD_SPAWN_TRIES") == "1"
static var SPAWN_TRY_US := 2500
var spawn_try_cuts := 0   ## (measurement) spawn passes ended early by SPAWN_TRY_US

## -- Main-thread round 10 (11-25): the spawn pass's search on the traffic's thread ---------------------------------------
## The pass (lane picks, view and density tests, the other cars' gaps, the model and pool, the first path and junction
## checks: _extend at an interchange is 10-30 ms on the desktop) ran on the main thread inside update, capped at
## SPAWN_TRY_US of wall time on the headset. With the drive step on the thread (_can_async), update only asks for a
## pass (_spawn_request: the camera's view planes, the hour's slot, the fill flag, read on the main thread) and the
## traffic's thread runs it after the cars' step (_spawn_run); the car it found is woken, painted, lit, placed and
## added by _spawn_apply on the main thread when the step is taken back (the join), before the parked pass. So the new
## car is stepped from the next frame (it stands where it was placed for that frame, out of view or far down a lane),
## the pass reads the other cars' places of the update's start (as before) but their speeds after the step, and the
## random draws of the pass come after the step's instead of before: the traffic is not the same car for car as
## before (user OK 11-25: spawns may be a frame late). Not exact. QC_OLD_SPAWN_THREAD=1: the pass in update, as before.
static var OLD_SPAWN_THREAD := OS.get_environment("QC_OLD_SPAWN_THREAD") == "1"
## the try cap on the thread (with a frame budget, as SPAWN_TRY_US): a long pass delays the step's return to the join,
## not the main thread. INFERRED: 5 ms leaves the headset's step (~2.2 ms) well inside the ~10 ms before the join
static var SPAWN_TRY_THREAD_US := int(OS.get_environment("QC_SPAWN_TRY_THREAD_US")) if OS.has_environment("QC_SPAWN_TRY_THREAD_US") else 5000
var spawn_thread_passes := 0   ## (measurement) passes run on the thread
var _sp_req := false
var _sp_cam := Vector3.ZERO
var _sp_sl: Dictionary = {}
var _sp_anywhere := false
var _sp_try_cap := false
var _sp_view := 0              ## 0: no camera (nothing in view), 1: the planes, 2: everything in view
var _sp_planes: Array = []
var _sp_car: GtaVehicle = null
var _sp_ag: Agent = null
var _sp_us := 0
var _sp_lanes_us := 0
var _sp_extend_us := 0

## The pass goes to the thread (the step goes there this frame).
func _spawn_on_thread() -> bool:
	return not OLD_SPAWN_THREAD and not OLD_VIEW_CACHE and _can_async()

## (main thread, update) A pass asked for: what it reads of the scene kept for the thread. The view: _in_view's own
## answer from the same planes (XR: the kept planes of _in_view_xr, made again here when the projection or transform
## differ; flat: Camera3D.get_frustum, the planes is_position_in_frustum tests), each tested at p + UP.
func _spawn_request(cam: Vector3, sl: Dictionary, anywhere: bool) -> void:
	_sp_req = true
	_sp_cam = cam
	_sp_sl = sl
	_sp_anywhere = anywhere and (loading or OS.get_environment("QC_TRAFFIC_FILL_IN_VIEW") == "1")
	_sp_try_cap = not OLD_SPAWN_TRIES and not OLD_BUDGET and FrameBudget.active()
	_sp_planes = []
	var c := camera if camera else get_viewport().get_camera_3d()
	if c == null:
		_sp_view = 0
	elif XrView._xr(c):
		_sp_view = 0
		if c.is_inside_tree():
			var o: Array = []
			if not XrView.projection(c, o):
				_sp_view = 2
			else:
				var pr: Projection = o[0]
				var xf := c.get_camera_transform()
				if not _vc_have or pr != _vc_proj or xf != _vc_xf:
					_vc_planes = XrView._planes(pr, xf)
					_vc_proj = pr
					_vc_xf = xf
					_vc_have = true
				_sp_planes = _vc_planes.duplicate()
				_sp_view = 1
	else:
		_sp_planes = c.get_frustum()
		_sp_view = 1

## (the traffic's thread) _in_view from the planes kept by _spawn_request.
func _sp_in_view(p: Vector3) -> bool:
	if _sp_view != 1:
		return _sp_view == 2
	var q := p + Vector3.UP
	for pl: Plane in _sp_planes:
		if pl.is_point_over(q):
			return false
	return true

## (the traffic's thread, or the main thread when the step stays there) The asked pass's search.
func _spawn_run() -> void:
	if not _sp_req:
		return
	_sp_req = false
	var t0 := Time.get_ticks_usec()
	spawn_thread_passes += 1
	_spawn(_sp_cam, _sp_sl, _sp_anywhere, true)
	_sp_us += Time.get_ticks_usec() - t0

## (main thread, at the join) The car the thread's pass found, woken and added; the pass's sections.
func _spawn_apply() -> void:
	if _sp_us > 0:
		FrameProbe.add("w.traffic.spawn", _sp_us)   # (the thread's time, not the main thread's)
		if _sp_lanes_us > 0:
			FrameProbe.add("w.traffic.spawn.lanes", _sp_lanes_us)
		if _sp_extend_us > 0:
			FrameProbe.add("w.traffic.spawn.extend", _sp_extend_us)
		_sp_us = 0
		_sp_lanes_us = 0
		_sp_extend_us = 0
	if _sp_car == null:
		return
	var car := _sp_car
	var ag := _sp_ag
	_sp_car = null
	_sp_ag = null
	if not is_instance_valid(car):
		return
	var t0 := Time.get_ticks_usec()
	_read_pose(ag)
	_spawn_wake(ag, car)
	FrameProbe.add("traffic.spawn.apply", Time.get_ticks_usec() - t0)
const SPAWN_LOOK := 40.0
## (traffic round 11-03 e) No spawn where the path's first 40 m has a step (a merge, a jog onto a one-lane link) running
## more than SPAWN_STEP_MAX rad off the lane: a car spawned mid-lane leaves the step only the rest of the lane, not
## MERGE_TIME of travel. Vinewood's (221, 245): a bus spawned 9 m before the one-lane fork 528:304 -> 528:298 took its
## 4 m jog in 7.5 m, 42 deg off the road, and its front swung over the oncoming lane into a mule. A car driving there
## plans the step 60 m ahead (_extend). QC_OLD_SPAWN_STEP=1: such spawns as before
static var OLD_SPAWN_STEP := OS.get_environment("QC_OLD_SPAWN_STEP") == "1"
static var OLD_SPAWN_LEVEL := OS.get_environment("QC_OLD_SPAWN_LEVEL") == "1"
## (11-03 g) QC_OLD_SPAWN_LINE=1: a car may spawn with its front past its lane's light / stop line
static var OLD_SPAWN_LINE := OS.get_environment("QC_OLD_SPAWN_LINE") == "1"
var spawn_line_skips := 0    ## (measurement) spawns refused for a front past the lane's line
## (11-03 h) QC_OLD_SPAWN_ENTRY=1: a car may spawn with its front past its junction's entry line
static var OLD_SPAWN_ENTRY := OS.get_environment("QC_OLD_SPAWN_ENTRY") == "1"
## (11-04 j) QC_OLD_SPAWN_ASK=1: a car spawned short of its junction's entry keeps its speed, as before (see _spawn)
static var OLD_SPAWN_ASK := OS.get_environment("QC_OLD_SPAWN_ASK") == "1"
var spawn_ask_slows := 0    ## (measurement) spawns that could not stop at their junction's entry (slowed or refused)
## QC_SPAWN_ASK_SLOW=1: such a spawn is slowed to stop there instead of refused (the variant tried first)
static var SPAWN_ASK_SKIP := OS.get_environment("QC_SPAWN_ASK_SLOW") != "1"
var spawn_entry_skips := 0   ## (measurement) spawns refused for a front past the junction's entry line
const SPAWN_GRADE := 0.12
const SPAWN_STEP_MAX := 0.35
var spawn_step_skips := 0
## The angle (rad, signed in plan) of piece sg's direction off `d0`.
static func _seg_dir_off(sg: Dictionary, d0: Vector3) -> float:
	var dv: Vector3 = (sg["b"] as Vector3) - (sg["a"] as Vector3)
	if Vector2(dv.x, dv.z).length() < 0.05 or Vector2(d0.x, d0.z).length() < 0.05:
		return 0.0
	return Vector2(d0.x, d0.z).angle_to(Vector2(dv.x, dv.z))

## Lane l's midpoint `mid` lies in the box of the junction group at either of its ends (no box: within 8 m of the
## group's node).
func _in_junction_box(l: int, mid: Vector3) -> bool:
	if OLD_JUNCTIONS:
		return false
	for n in [data.lane_from[l], data.lane_to[l]]:
		var g := _jgroup(int(n))
		if g < 0:
			continue
		var bx: Rect2 = _jgrp_box.get(g, Rect2())
		if bx.has_area() and bx.has_point(Vector2(mid.x, mid.z)):
			return true
		if not bx.has_area() and Vector2(mid.x - data.node_pos[g].x, mid.z - data.node_pos[g].z).length() < 8.0:
			return true
	return false

## The room (m) a car spawned at `p` heading `dir` has to the body of the nearest car ahead on its way (its front to
## that one's back, less GAP); INF none within SPAWN_LOOK. A car ahead within 3 m of the line (in plan, same level).
func _spawn_room(ag: Agent, p: Vector3, dir: Vector3, th := false) -> float:
	var best := INF
	for o in agents:
		var rel := (o.pos if th else o.car.global_position) - p
		# (11-03 e) on a hill the car ahead stands higher or lower than the spawn point by the road's grade: 3 m flat
		# missed a bus 15.6 m up Vinewood's (190, 146) grade (its centre a ride height over the lane as well), and the
		# bus spawned behind it at 8.75 m/s drove into it. Stacked roads are further apart than 3 m + SPAWN_GRADE of the
		# distance. QC_OLD_SPAWN_LEVEL=1: 3 m at any distance
		var lvl := 3.0 if OLD_SPAWN_LEVEL else 3.0 + SPAWN_GRADE * Vector2(rel.x, rel.z).length()
		if absf(rel.y) > lvl:
			continue
		var along := rel.x * dir.x + rel.z * dir.z
		if absf(along) > SPAWN_LOOK:
			continue
		var side := absf(rel.x * dir.z - rel.z * dir.x)
		if side > 3.0:
			continue
		if along < 0.0:
			# (one coming up behind: room to stop short of the new car's back from its own speed)
			if -along - o.front - ag.rear - GAP < o.v * o.v / (2.0 * DECEL * 0.7):
				return -1.0
			continue
		best = minf(best, along - ag.front - o.rear - GAP)
	return best

const PAINT_SLOTS := ["primary", "secondary", "pearl", "wheel", "interior", "dashboard"]

## A random colour combination of the model's carvariations (as the game picks
## one per spawn), through the carcols palette (population.json car_palette).
func _paint(car: GtaVehicle) -> void:
	var combos: Array = car.model.manifest.get("colour_combinations", [])
	var pal: Array = data.pop.get("car_palette", [])
	if combos.is_empty() or pal.is_empty():
		return
	var c = combos[rng.randi() % combos.size()]
	var idx: Array = c["value"] if c is Dictionary else c
	var cols := {}
	for k in mini(idx.size(), PAINT_SLOTS.size()):
		var i := int(idx[k])
		if i >= 0 and i < pal.size() and pal[i] != null:
			cols[PAINT_SLOTS[k]] = {"rgb": pal[i]}
	var mats: Dictionary = car.model.manifest.get("materials", {})
	for key in car.model.materials:
		if mats.has(key):
			(car.model.materials[key] as ShaderMaterial).set_shader_parameter("paint_color", VehicleMaterials.paint_param(mats[key], cols))
	car.model.refresh_merged("paint_color")   # perf round 9: the merged surfaces' copy of the paint

func _car_near(p: Vector3, r: float) -> bool:
	for ag in agents:
		if ag.car.global_position.distance_to(p) < r:
			return true
	return false

## (the traffic's thread) _car_near from the poses read at the update's start
func _car_near_pos(p: Vector3, r: float) -> bool:
	for ag in agents:
		if ag.pos.distance_to(p) < r:
			return true
	return false

func _lane_seg(l: int) -> Dictionary:
	return {"a": data.lane_a[l], "b": data.lane_b[l], "lane": l, "end_node": data.lane_to[l], "connector": false, "turn": 0.0}

## Keeps at least ~60 m of path ahead: lane -> connector -> lane ...
## Perf round 72 on High (6): the path's length ahead from the pieces' cached lengths (_seg_len: the same
## distance_to, kept in the piece until its ends move, which erases it), not re-measured every tick: the same sum to the
## bit; and the "every way out leads back" tests as plain loops (_all_lead_to: Array.all's answer, empty = true) instead
## of a new lambda per lane looked at. QC_TRAFFIC_EXTEND_LEN=0: as before.
static var EXTEND_CACHED := OS.get_environment("QC_TRAFFIC_EXTEND_LEN") != "0"
## (traffic round 11-05 m, the lead's perf ask) _extend runs for every car every tick and summed all its pieces (20-40)
## each time to find there was nothing to add: 1.3 ms a tick of the 4.7 ms drive at 40 cars (Legion seed 5, desktop).
## The sum is kept with the path it was made for (its piece count, first and last piece and the last piece's end) and
## reused while that path has more than EXTEND_KEEP_M past the horizon: a piece driven off, added, replaced or cut back
## changes the key and the sum is made again, so every extension is decided on the same sum as before (a smoothing that
## moves a middle piece's ends changes the length by centimetres, well inside the margin). QC_OLD_EXTEND_KEEP=1: summed
## every tick, as before
static var OLD_EXTEND_KEEP := OS.get_environment("QC_OLD_EXTEND_KEEP") == "1"
const EXTEND_KEEP_M := 2.0

## True when every lane in `outs` ends at node `to` (true for none, as Array.all).
func _all_lead_to(outs: Array, to: int) -> bool:
	for o in outs:
		if data.lane_to[o] != to:
			return false
	return true

## `horizon`: the path is planned this far ahead (m; the junction chain's look plans further: _j_chain_room)
## (drive round 2) max_iter > 0: at most that many ways on added this call (the chain look-ahead's spread extension).
## Returns the path planned ahead of the centre (m) as it stands after.
func _extend(ag: Agent, horizon: float = 60.0, max_iter: int = -1) -> float:
	var ahead := -ag.s
	if not OLD_EXTEND_KEEP and EXTEND_CACHED and not ag.segs.is_empty():
		var n := ag.segs.size()
		var last: Dictionary = ag.segs[-1]
		if ag.ext_n == n and ag.ext_total - ag.s >= horizon + EXTEND_KEEP_M and is_same(ag.ext_last, last) \
				and is_same(ag.ext_first, ag.segs[0]) and ag.ext_b == (last["b"] as Vector3):
			return ag.ext_total - ag.s
		for sg in ag.segs:
			ahead += _seg_len(sg)
		ag.ext_total = ahead + ag.s
		ag.ext_n = n
		ag.ext_first = ag.segs[0]
		ag.ext_last = last
		ag.ext_b = last["b"]
	elif EXTEND_CACHED:
		for sg in ag.segs:
			ahead += _seg_len(sg)
	else:
		for sg in ag.segs:
			ahead += (sg["b"] as Vector3).distance_to(sg["a"])
	var guard := 0
	var guard_max := 8 if horizon <= 60.0 else 8 + int(ceilf((horizon - 60.0) / 8.0))
	if max_iter > 0:
		guard_max = mini(guard_max, max_iter)
	while ahead < horizon and guard < guard_max:
		guard += 1
		ag.path_ver += 1   # (11-05 n: the pieces may change from here on; _pc's arrays are made again)
		var last: Dictionary = ag.segs[-1]
		var l := int(last["lane"])
		if bool(last["connector"]):
			break
		var outs: Array = data.lanes_out[data.lane_to[l]]
		var best := -1
		var bs := -INF
		var d0: Vector3 = (data.lane_b[l] - data.lane_a[l]).normalized()
		if ROAD_JOINS and not OLD_MOTION:
			# (the piece as it lies: a joined lane's start moved onto the car's lane)
			var dl: Vector3 = (last["b"] as Vector3) - (last["a"] as Vector3)
			if dl.length() > 0.5:
				d0 = dl.normalized()
		var only_back := _all_lead_to(outs, data.lane_from[l]) if EXTEND_CACHED else outs.all(func(o): return data.lane_to[o] == data.lane_from[l])
		# between junctions a car keeps its lane (the out lane nearest to where it
		# is: lane changes are _try_lane_change's); at a junction it picks a way
		var junction := (data.node_flags[data.lane_to[l]] & 1) != 0
		var road_sc := {}   ## out lanes' end node -> that road's draw (junctions)
		for o in outs:
			if data.lane_to[o] == data.lane_from[l] and not only_back:
				continue   # no U-turns (unless the road ends: a dead end turns round)
			var d1: Vector3 = (data.lane_b[o] - data.lane_a[o]).normalized()
			var sc: float
			# never into a road with no way on (a cul-de-sac the network ends in:
			# the car would stand at its end until unseen) while another way exists
			var blind := (data.lanes_out[data.lane_to[o]] as Array).is_empty()
			if not blind and not OLD_MOTION:
				# nor into a cul-de-sac (every way out of its end turns back): a car turning round in it swung
				# about on the spot (10-20 headset)
				var o_from: int = data.lane_from[o]
				blind = _all_lead_to(data.lanes_out[data.lane_to[o]], o_from) if EXTEND_CACHED \
					else (data.lanes_out[data.lane_to[o]] as Array).all(func(x): return data.lane_to[x] == o_from)
			if junction and ROAD_JOINS:
				# traffic driving round: the way on is drawn per road (the out lanes' end node), the lane on it is the one
				# nearest the car's (before: per lane, so a car going straight through took the next lane over in 4 of
				# 10 crossings, a 5.4 m swerve across the junction)
				var rk: int = data.lane_to[o]
				if not road_sc.has(rk):
					road_sc[rk] = d0.dot(d1) * 0.6 + rng.randf()
					# (traffic round 11-01: "odd turns": a car in the right lane of a two-lane approach turned left across
					# the lane beside it, which went straight on, inside the junction) a turn is taken from its own side's
					# lane: left (right-hand traffic) only from the innermost lane, right only from the outermost, when
					# the approach has more lanes; the other ways stay for when no way on is left (INFERRED: the game's
					# YND turn-lane flags are not exported; its drivers turn from the matching lane)
					if not OLD_QUEUE and _turn_lane_wrong(l, d0, d1):
						road_sc[rk] = float(road_sc[rk]) - 50.0
					# (11-03 e) and a fork (a way on within TURN_LANE_MIN of straight) from the lane on its side
					if not OLD_FORK and _fork_lane_wrong(l, outs, rk, d0):
						road_sc[rk] = float(road_sc[rk]) - 50.0
						fork_skips += 1
					# (11-03 f) and a turn across a separate approach beside it into the same junction node
					if not OLD_APPROACH_LANE and _approach_lane_wrong(l, outs, rk, d0, d1):
						road_sc[rk] = float(road_sc[rk]) - 50.0
						approach_skips += 1
					# (11-02) the YND's "cannot go left" on the approach node (flags0 128, the junction sidecar): no left
					# turn at this junction while another way exists (Legion's (172, -818) hub: its two-lane east and west
					# light stops, whose left turns crossed the oncoming lanes inside the hub)
					if not OLD_JUNCTIONS and (data.node_flags[data.lane_from[l]] & PopData.NF_CANNOT_GO_LEFT) \
							and acos(clampf(d0.dot(d1), -1.0, 1.0)) > TURN_LANE_MIN and d0.cross(d1).y > 0.0:
						road_sc[rk] = float(road_sc[rk]) - 50.0
						no_left_skips += 1
					# (11-03 g) and the left-turn bay beside such an approach turns left
					# (a turn back of 2.5 rad or more is not the bay's left turn: Legion's bays turned 2.7 rad round on the spot)
					if not OLD_SLIP_LEFT and _slip_left(l, outs) and not (acos(clampf(d0.dot(d1), -1.0, 1.0)) > TURN_LANE_MIN \
							and acos(clampf(d0.dot(d1), -1.0, 1.0)) < 2.5 and d0.cross(d1).y > 0.0):
						road_sc[rk] = float(road_sc[rk]) - 50.0
						slip_skips += 1
					# (traffic round 11-02 b) the junctions.xml entrance's lane rules, at a light stop with a template (the
					# approach lane's start node): bLeftLaneIsAheadOnly, the left lane (index 0) goes straight on only;
					# bRightLaneIsRightOnly, the right lane turns right only (INFERRED from the names; on approaches of
					# two lanes or more)
					if not PopData.OLD_TEMPLATES and data.stop_tpl.has(data.lane_from[l]):
						road_sc[rk] = float(road_sc[rk]) - _tpl_lane_penalty(l, d0, d1)
				sc = float(road_sc[rk]) * 100.0 - data.lane_a[o].distance_to(data.lane_b[l])
				if not OLD_TWIN_LINK:
					# (11-03 g) a one-lane link ending on its node beside another one ending there: the lane on its side
					var tw := _twin_side(l)
					if tw != Vector3.ZERO:
						sc -= TWIN_K * (data.lane_a[o] - data.lane_b[l]).dot(tw)
					elif not OLD_TURN_INTO:
						sc -= _turn_into_penalty(o, rk, outs, d0, d1)
			elif junction:
				sc = d0.dot(d1) * 0.6 + rng.randf() + (0.4 if data.lane_index[o] == data.lane_index[l] else 0.0)
			elif ROAD_JOINS and data.lane_count[o] == 1 and data.lane_count[l] > 1:
				# (a one-lane link off a wider one starts on the node, not on a lane: the one the car's lane leads to
				# is the one whose end lies nearest the line of the car's lane)
				var rel_o := data.lane_b[o] - data.lane_b[l]
				rel_o.y = 0.0
				sc = d0.dot(d1) * 2.0 - absf(rel_o.dot(d0.cross(Vector3.UP)))
			else:
				sc = d0.dot(d1) * 2.0 - data.lane_a[o].distance_to(data.lane_b[l])
			if blind:
				sc -= 100000.0
			if sc > bs:
				bs = sc
				best = o
		if best < 0:
			ag.dead_end = true   # the network ends here (area edge): removed when unseen
			break
		var d1b: Vector3 = (data.lane_b[best] - data.lane_a[best]).normalized()
		var turn := acos(clampf(d0.dot(d1b), -1.0, 1.0))
		var ca: Vector3 = last["b"]
		var cb: Vector3 = data.lane_a[best]
		var ns := _lane_seg(best)
		if not OLD_TWIN_LINK and junction and ROAD_JOINS and not OLD_MOTION and last != ag.segs[0] \
				and not bool(last["connector"]) and int(last["lane"]) == l:
			# (11-03 g) a twin one-lane link (_twin_side): its way leaves the link's line before the node, aimed at the start
			# of its own lane on the road on (on its side, away from the twin), so the two links' streams stay apart through
			# the node; the junction's arc then starts from there. Not for a lane on the twin's side of the node (a turn
			# across the twin's way keeps its line and its arc), nor where that would bend the link's way over TWIN_BEND
			var tw := _twin_side(l)
			if tw != Vector3.ZERO and ca.distance_to(data.node_pos[data.lane_to[l]]) < 0.5:
				var rel_t := cb - ca
				rel_t.y = 0.0
				var a_t: Vector3 = last["a"]
				var nd := cb - a_t
				nd.y = 0.0
				if rel_t.length() > 0.3 and rel_t.length() < TWIN_REACH and rel_t.dot(tw) <= 0.0 and nd.length() > 5.0 \
						and acos(clampf(nd.normalized().dot(d0), -1.0, 1.0)) < TWIN_BEND:
					var len_t := _seg_len(last)
					last["b"] = cb
					last.erase("len")
					ahead += _seg_len(last) - len_t
					ca = cb
					d0 = nd.normalized()
					d1b = (data.lane_b[best] - data.lane_a[best]).normalized()
					turn = acos(clampf(d0.dot(d1b), -1.0, 1.0))
					twin_picks += 1
		# traffic driving round (10-26: "cars turn sharply for no reason", the same spots for every car): a one-lane
		# link's nodes lie on its lane, a wider link's on its centre line, so where they meet (a two-lane road splitting
		# into one-lane links, or one-lane links joining one) the lanes as built step 2-5 m sideways at the node and
		# back along the one-lane link (every such join of the downtown data: 89 of 89). Going on along the road, the
		# one lane continues from the wider link's lane: it starts at the car's lane end (into a one-lane link) or ends
		# at the next lane's start (out of one).
		var merged := false   ## the step taken as a lane change (_merge_step): no trims at the node
		if not OLD_MOTION and ROAD_JOINS and turn < JOIN_TURN and ca.distance_to(cb) > 0.05 and ca.distance_to(cb) < JOIN_MAX_STEP:
			var n_in := int(data.lane_count[l])
			var n_out := int(data.lane_count[best])
			var no_stop := not data.light_of_stop.has(data.lane_to[l]) and int(data.node_special[data.lane_to[l]]) != 16
			var end_b := data.lane_b[best]
			var lat_b := _merge_step(ca, end_b, d0)
			if n_out == 1 and n_in > 1 and not OLD_WEAVE and no_stop and lat_b > MERGE_MIN \
					and lat_b > data.lane_length(best) * MERGE_SLOPE:
				# traffic weave round: into a one-lane link whose far end lies a lane or more aside (a wider road going on
				# as one-lane links along its centre line: (-633, -8), 5 m over a 6 m link), the step as a merge over
				# MERGE_TIME s (back along the path, then to the link's end, on along the road's direction)
				var want_b := clampf(_step_len(lat_b, data.lane_speed(best), MERGE_TIME), LC_LEN, MERGE_MAX_M)
				var back_b := _trim_back(ag, maxf(want_b - data.lane_length(best), 0.0))
				ahead -= back_b
				last = ag.segs[-1]
				ca = last["b"]
				var dlb: Vector3 = (last["b"] as Vector3) - (last["a"] as Vector3)
				if dlb.length() > 0.05:
					d0 = dlb.normalized()
				ns["a"] = end_b - d0 * MERGE_TAIL_M
				cb = ns["a"]
				d1b = d0
				turn = 0.0
				merged = true
				lane_merges += 1
			elif n_out == 1 and n_in > 1:
				ns["a"] = ca
				cb = ca
				d1b = ((ns["b"] as Vector3) - ca).normalized()
				turn = acos(clampf(d0.dot(d1b), -1.0, 1.0))
				one_lane_joins += 1
			# (11-02 c: and between two one-lane links whose lanes lie a metre or more apart, Vinewood's (300, 151): a 4.4 m
			# step taken in the plain curve's 12 m at 12.5 m/s, 25 m/s2 sideways)
			elif (n_out > 1 or (not OLD_STEP_LEN and n_in == 1 and not junction)) and not OLD_WEAVE and no_stop \
					and _merge_step(ca, cb, d0) > MERGE_MIN \
					and (n_in > 1 or _merge_step(ca, cb, d0) > _seg_len(last) * MERGE_SLOPE):
				# traffic weave round (10-27, the video's Route 1 at (495, 6560): a box truck swerving 25 deg where the
				# road's two westbound lanes become one): a lane that ends, or a lane offset that jumps by a metre or more
				# (lane count changes), met halfway at the node was a 2.7 m step over 6-12 m links at 25 m/s; out of a
				# one-lane link (its nodes on its lane) onto a wider road's lane a lane aside, the step over the last
				# one-lane link (2-6 m downtown). The step is taken as a lane change instead: an S-curve over MERGE_TIME s
				# of the road's speed, half of it back along the path already planned (not into a junction turn or past a
				# stop line), the rest along the next lane.
				_merge_into(ag, best, ns)
				last = ag.segs[-1]
				ahead = -ag.s
				for sgm in ag.segs:
					ahead += _seg_len(sgm)
				ca = last["b"]
				var dl: Vector3 = (last["b"] as Vector3) - (last["a"] as Vector3)
				if dl.length() > 0.05:
					d0 = dl.normalized()
				cb = ns["a"]
				d1b = (data.lane_b[best] - data.lane_a[best]).normalized()
				turn = acos(clampf(d0.dot(d1b), -1.0, 1.0))
				merged = true
				lane_merges += 1
			elif n_in == 1 and n_out > 1 and last != ag.segs[0]:
				var len0 := _seg_len(last)
				last["b"] = cb
				last.erase("len")
				ahead += _seg_len(last) - len0
				ca = cb
				d0 = ((last["b"] as Vector3) - (last["a"] as Vector3)).normalized()
				turn = acos(clampf(d0.dot(d1b), -1.0, 1.0))
				one_lane_joins += 1
			elif n_in > 1 and n_out > 1:
				# two wider links whose lane offsets differ (YND lane offset / lane count changes: 0.3-0.7 m on most
				# downtown links, more where a lane ends): the lanes meet halfway at the node, the step spread over both
				# links as a slight bend each (a step taken in a short S-curve was a 40-110 deg/s yaw pulse at 12 m/s)
				var meet := (ca + cb) * 0.5 if last != ag.segs[0] else ca
				if meet != ca:
					var len1 := _seg_len(last)
					last["b"] = meet
					last.erase("len")
					ahead += _seg_len(last) - len1
					d0 = ((last["b"] as Vector3) - (last["a"] as Vector3)).normalized()
				ns["a"] = meet
				ca = meet
				cb = meet
				d1b = ((ns["b"] as Vector3) - meet).normalized()
				turn = acos(clampf(d0.dot(d1b), -1.0, 1.0))
				lane_meets += 1
		ns["turn"] = turn
		if OLD_MOTION:
			if ca.distance_to(cb) > 0.3:
				ag.segs.append({"a": ca, "b": cb, "lane": best, "end_node": -1, "connector": true, "turn": turn})
				ahead += ca.distance_to(cb)
		else:
			# a curve from lane to lane (10-20 headset: "zig-zagging"): the lanes are straight node-to-node pieces,
			# and consecutive lanes of a road meet with a kink or a short sideways step where the lane offsets
			# change (0.5-1 m in under a metre: a 50-80 deg/s yaw swing at 12 m/s each way). Short gaps: both lanes
			# trimmed back by a few times the step (or the bend) and joined by a cubic curve; a junction crossing:
			# the curve from the one lane's direction into the other's.
			var gap := ca.distance_to(cb)
			var trim := 0.0
			var trim_b := 0.0
			var en_l: int = data.lane_to[l]
			# (a lane ending at a junction, a light or a stop sign keeps its end: the stop line; only the next lane's
			# start moves on)
			var stop_line := data.light_of_stop.has(en_l) or int(data.node_special[en_l]) == 16
			var stop_node := junction or stop_line
			var en_b: int = data.lane_to[best]
			# (not into a lane that ends at a junction, a light or a stop sign: its end may have to give room for the turn
			# there to start earlier, TURN_AHEAD_K, and a lane cut to half its length for this curve had none: the turn's
			# curve ran backwards)
			var smooth := ROAD_JOINS and not OLD_WEAVE and turn <= KINK_MAX and gap < 0.3 and (data.node_flags[en_b] & 1) == 0 				and not data.light_of_stop.has(en_b) and int(data.node_special[en_b]) != 16
			var jc_r := -1.0
			var jc_in := 0.0    ## straight on along this lane's line before the arc (m)
			var jc_out := 0.0   ## and along the next lane's line after it
			var jc_arc := false ## (11-02 c) a junction arc (not a jog or an S)
			var jc := not OLD_JCURVE and not merged and (junction or stop_line) and turn > KINK_MAX and turn < 2.5 				and gap < JC_GAP_MAX
			if merged:
				pass   # (the S-curve of the merge: its ends are set)
			elif jc:
				# (traffic round 11-02 b) a turn at a junction node (or a bend at a stop line) as an arc of JC_R_* (INFERRED)
				# round the corner where the two lanes' lines meet: it starts R tan(turn / 2) before that corner on this lane
				# and ends as far past it on the next. Before, the lane kept its end at the node, the curve ran from there
				# into the next lane as far as 0.4 of the shorter lane (nothing at all from 6 m apart), and the turn-back
				# only made room for the next lane's start: a 60 deg turn at Legion's (255.5, -946) over ~2 m (20 m/s2
				# sideways at the turn speed), a 114 deg one downtown (-258, -669) whose curve looped back at its end
				var r_turn := JC_R_LEFT if d0.cross(d1b).y > 0.0 else JC_R_RIGHT
				# (a bus or a box truck turns wider: its body's ends swing out of a tight arc into the lanes beside)
				r_turn = maxf(r_turn, ag.wb * JC_WB_K)
				var t_arc := r_turn * tan(minf(turn, 2.4) * 0.5)
				var rel_c := cb - ca
				var den := d0.x * d1b.z - d0.z * d1b.x
				var t_a := (rel_c.x * d1b.z - rel_c.z * d1b.x) / den   # (ca to the corner along d0)
				var corner := ca + d0 * t_a
				var t_b := (cb.x - corner.x) * d1b.x + (cb.z - corner.z) * d1b.z   # (the corner to cb along d1)
				var room_in := _seg_len(last) - 0.5
				if last == ag.segs[0]:
					room_in = _seg_len(last) - ag.s - 0.5
				if stop_line and not junction:
					room_in = minf(room_in, JC_STOP_TRIM)   # (the stop line stays at the node: stop_past below)
				# (one tangent both ways, as long as both lanes allow: the next lane's share counts from the corner, a lane
				# starting before the corner (Legion's (222, -1040): 5.6 m) has that much more)
				# (and never more than leaves the lane's far end its own share: Legion's (106, -999) 113 deg turn took all but
				# 0.3 m of an 18.7 m lane, and the 37 deg bend at its far end had 0.35 m)
				var room_out := minf(data.lane_length(best) * JC_OUT_SHARE + maxf(-t_b, 0.0), data.lane_length(best) - minf(data.lane_length(best) * 0.3, JC_OUT_KEEP))
				var t_sym := maxf(minf(t_arc, minf(t_a + maxf(room_in, 0.0), t_b + maxf(room_out, 0.0))), 0.5)
				trim = clampf(t_sym - t_a, 0.0, maxf(room_in, 0.0))
				trim_b = clampf(t_sym - t_b, 0.0, maxf(room_out, 0.0))
				# (a jog: the lanes' lines meet behind this lane's end but ahead of the next one's start, or the other way
				# round: two roughly parallel lanes a lane or more apart with a bend between them, Legion's (108, -999)
				# southbound, 6.7 m across with a 24 deg bend. There is no corner to go round: the step is taken as an S
				# over the room both lanes have, as below; before, the arc's lead-out ran 15 m back from the next lane's
				# start and the way hooked round on itself)
				var jog := (t_a < -1.0 and t_b > 1.0) or (t_a > 1.0 and t_b < -1.0)
				if jog and not OLD_JOG and turn > JOG_ARC_TURN and t_a < 0.0 and -t_a < JOG_ARC_REACH and t_b < JOG_ARC_REACH \
						and t_arc - t_a <= maxf(room_in, 0.0):
					# (11-03 f) a real corner a few metres behind this lane's end: a one-lane link's lane ends on its node, in
					# the middle of the junction, past where its line meets the next lane's (downtown's 463:922 -> 463:904 ->
					# 463:943, a 54 deg right turn whose lines meet 3.4 m short of the node). Taken as a jog it was a sine step
					# with a 2.2 m radius at its start, driven at 3 m/s over its last 25 m, and the light's 7.3 s green
					# passed two cars through. The arc round that corner, with the lane trimmed back to it. QC_OLD_JOG=1
					jog = false
					jog_arcs += 1
				if jog:
					trim = clampf(t_arc, 0.0, maxf(room_in, 0.0))
					trim_b = clampf(t_arc, 0.0, maxf(data.lane_length(best) * JC_OUT_SHARE, 0.0))
				# (an S: the next lane starts on the far side from the turn, a lane or more across: a one-way link out of
				# a two-way road's junction node, centred on the node line, downtown's (-85, -614): the right lane's
				# curve swung 70 deg left and back right within 6 m. The step is spread over as much of both lanes as
				# there is, STEP_AHEAD_K of the step at least where they allow)
				var lat_s := rel_c.x * d0.z - rel_c.z * d0.x   # (+: to the left of the way in, from above)
				var jc_s_prev := jc_s_curves
				if absf(lat_s) > 1.0 and ((lat_s > 0.0) != (d0.cross(d1b).y > 0.0) or jog):
					var need_s := absf(lat_s) * STEP_AHEAD_K
					var fwd_s := rel_c.dot(d0) + trim + trim_b
					if fwd_s < need_s:
						var more_b := minf(need_s - fwd_s, maxf(data.lane_length(best) * 0.7 - trim_b, 0.0))
						trim_b += more_b
						trim = minf(trim + maxf(need_s - fwd_s - more_b, 0.0), maxf(room_in, trim))
						jc_s_curves += 1
				if (stop_line or junction) and trim > 0.0 and not OLD_STOPS:
					# (the line, or the junction node the old rules measure to, stays where it was)
					last["stop_past"] = float(last.get("stop_past", 0.0)) + trim
				jc_curves += 1
				# (the arc's ends: where the trims leave the lanes further from the corner than the arc's tangent, the way
				# runs straight on along the lane's line to it (a lane ending 11 m short of a 115 deg corner, Legion's
				# (225, -1034): the curve ran straight and hooked round in its last 3 m, a 0.4 m radius)
				var t_in := t_a + trim
				var t_out := t_b + trim_b
				var arc := jc_s_curves == jc_s_prev and not jog
				jc_arc = arc
				jc_in = maxf(t_in - t_sym, 0.0) if arc else 0.0
				jc_out = maxf(t_out - t_sym, 0.0) if arc else 0.0
				# (the arc's radius as the trims left it: the turn speed, _target_speed; a jog or an S by its length)
				jc_r = maxf(minf(minf(t_in, t_out), t_sym), 0.5) / tan(minf(turn, 2.4) * 0.5) if arc 					else maxf(trim + trim_b + rel_c.dot(d0), 1.0) / maxf(2.0 * tan(minf(turn, 2.4) * 0.5), 0.1)
			elif gap < 6.0 and (gap > 0.05 or turn > (SMOOTH_MIN_TURN if smooth else 0.05)) and turn < 2.5:   # (a turn round: no trims, the plain curve)
				trim_b = clampf(maxf(gap * 3.0, turn * 6.0), 0.0, minf(8.0, minf(_seg_len(last), data.lane_length(best)) * 0.4))
				if smooth:
					# traffic weave round (10-27): the road's bends between links as one smooth curve through the lanes'
					# midpoints (each join's curve runs from halfway along the one lane to halfway along the next, up to
					# SMOOTH_TRIM_MAX m). A highway's node chain bends 0.5-2 deg at every node, the signs alternating
					# (the YND's quarter-metre node grid: Great Ocean Highway 57.0 / 57.6 deg, Senora Freeway -18.1 /
					# -17.1 / -18.7 deg); as KINK_R arcs (0.2-0.5 m long) each was a 7-20 deg/s yaw twitch at 25 m/s,
					# one way then the other: the weave
					var half := minf(data.lane_length(l), data.lane_length(best)) * 0.5
					trim_b = maxf(minf(minf(SMOOTH_TRIM_MAX, half), minf(_seg_len(last) - 0.05, _seg_len(ns) * 0.5)), 0.0)
				elif ROAD_JOINS and turn <= KINK_MAX and gap < 0.3:
					# traffic driving round: a bend of the road between links (no junction turn) as an arc of
					# KINK_R (its tangent length R tan(turn / 2)), as far as both pieces allow: turn x 6 m made the
					# polyline's 3-15 deg bends 0.2-1.5 m curves, a 40-90 deg/s yaw pulse at each node at 12 m/s
					trim_b = clampf(KINK_R * tan(turn * 0.5), 0.0, minf(KINK_TRIM_MAX, minf(_seg_len(last), _seg_len(ns)) * 0.45))
				# (along the road through a junction node with no light or stop sign there is no line to keep)
				trim = 0.0 if (stop_line if smooth else stop_node) else trim_b
				var lat_p := _merge_step(ca, cb, d0)
				if not OLD_STEP_LEN and ROAD_JOINS and not smooth and turn <= KINK_MAX and lat_p > MERGE_MIN:
					# (11-02 c) a sideways step of a metre or more between lanes the branches above leave (a junction node
					# between them, one-lane links): over _step_len, as far as both lanes allow
					var want_p := _step_len(lat_p, data.lane_speed(best), 0.0) * 0.5
					trim_b = clampf(want_p, trim_b, maxf(data.lane_length(best) * 0.6, trim_b))
					if not stop_node:
						trim = clampf(want_p, trim, maxf(_seg_len(last) - 0.5, trim))
				if not OLD_JCURVE and not smooth and (junction or stop_line) and turn > SMOOTH_MIN_TURN and turn <= KINK_MAX:
					# (traffic round 11-02 b) a bend of the road through a junction node or at a stop line: the KINK_R arc
					# reaches back along this lane as well as on (the lane kept its end at the node: the heading started
					# to change at the node, all of the bend after it)
					var room_k := _seg_len(last) - 0.5
					if last == ag.segs[0]:
						room_k = _seg_len(last) - ag.s - 0.5
					if stop_line:
						room_k = minf(room_k, JC_STOP_TRIM)   # (the stop line stays at the node: stop_past)
					trim = clampf(minf(KINK_R * tan(turn * 0.5), room_k), 0.0, KINK_TRIM_MAX)
					if stop_line and trim > 0.0 and not OLD_STOPS:
						last["stop_past"] = float(last.get("stop_past", 0.0)) + trim
				if smooth:
					# (never past the piece's own start: a piece the trims at both ends had used up turned round, a
					# 0.05 m piece pointing back that the rails' no-crabbing clamp spun the car about for a tick)
					trim = clampf(_seg_len(last) - 0.25, 0.0, trim)
				if last == ag.segs[0]:
					if smooth:
						trim = clampf(_seg_len(last) - ag.s - 0.2, 0.0, trim)   # (as far as the car has not passed)
					elif ag.s > _seg_len(last) - trim - 0.2:
						trim = 0.0   # (already past where the curve would start)
			if trim > 0.0:
				var dtrim := d0
				if not OLD_WEAVE and _seg_len(last) > 0.05:
					dtrim = (ca - (last["a"] as Vector3)).normalized()   # (along the piece as it lies)
				last["b"] = ca - dtrim * trim
				last.erase("len")
				ahead -= trim
				ca = last["b"]
			if trim_b > 0.0:
				ns["a"] = cb + d1b * trim_b
				if not OLD_WEAVE:
					# (its cached length was the untrimmed lane's when the trim read it: the car then crossed the piece at
					# a fraction of its speed and the next join's trims overran it, a piece turned round)
					ns.erase("len")
				cb = ns["a"]
			# stability round 14 (the 10-21 video 9:09, Route 68 at the dish array: a car crossing the lanes sideways):
			# a turn whose next lane begins level with or behind this lane's end (the junction node's lane offsets put
			# the westbound lane's start 4 m behind the southbound lane's stop line) made a curve that ran backwards,
			# the car moving at 60-100 deg to its heading. The turn starts earlier on this lane instead, so the next
			# lane's start lies ahead of it by TURN_AHEAD_K of its sideways distance.
			# (and a sideways step onto a lane offset across the road, turn < 0.35: the 8 m S-step at Legion Square's
			# avenue that moved cars at 30-60 deg to their heading; STEP_AHEAD_K of the step forward)
			var rel := cb - ca
			rel.y = 0.0
			var lat_d := absf(rel.dot(d0.cross(Vector3.UP)))
			var bend := turn > 0.35
			if (bend or lat_d > 1.0) and turn < 2.5 and not OLD_MOTION and jc_r < 0.0:
				var fwd_d := rel.dot(d0)
				var need := clampf(lat_d * (TURN_AHEAD_K if bend else STEP_AHEAD_K), 1.5, 8.0 if bend else 14.0)
				if fwd_d < need:
					var room := _seg_len(last) - 0.5
					if last == ag.segs[0]:
						room = minf(room, _seg_len(last) - ag.s - 0.5)
					var back := clampf(need - fwd_d, 0.0, maxf(room, 0.0))
					if back > 0.01:
						last["b"] = ca - d0 * back
						last.erase("len")
						ahead -= back
						ca = last["b"]
						turn_backs += 1
						# (traffic driving round: the stop line stays where it is, `back` m past this lane's new end: the
						# cars turning at a light / stop sign stopped up to 8-14 m short of it)
						if stop_node and not OLD_STOPS:
							last["stop_past"] = float(last.get("stop_past", 0.0)) + back
			var curve_from := ag.segs.size()
			var cb_arc := cb
			if jc_in > 0.05:
				# (11-02 b: on along this lane's line to the arc)
				var c_in := ca + d0 * jc_in
				ag.segs.append({"a": ca, "b": c_in, "lane": best, "end_node": -1, "connector": true, "turn": turn, "r": jc_r})
				ahead += jc_in
				ca = c_in
			if jc_out > 0.05:
				cb_arc = cb - d1b * jc_out
			if ca.distance_to(cb_arc) > 0.3:
				var cs: Array = []
				if OLD_EASE or not ROAD_JOINS or (smooth and not merged):
					# (11-02 c: a bend along the road eased too, its pieces as fine as the gentle curve's)
					if not OLD_EASE and ROAD_JOINS:
						cs = _ease_turn(ca, d0, cb_arc, d1b, best, turn, SMOOTH_PIECE_TURN, clampi(int(ceil(ca.distance_to(cb_arc) / 2.0)), 4, 10))
						for c in cs:
							c.erase("r")
					if cs.is_empty():
						cs = _curve_segs(ca, d0, cb_arc, d1b, best, turn, smooth and not merged, 40 if merged else 10)
					if jc_r > 0.0:
						for c in cs:
							c["r"] = jc_r
				else:
					# (11-02 c) continuous curvature: a junction arc as a clothoid-arc-clothoid, a step (a merge, a jog, an S,
					# a lane offset between links) as a sine step
					var lat_e := absf((cb_arc - ca).dot(d0.cross(Vector3.UP)))
					if jc_arc or (not merged and jc_r < 0.0 and (turn > KINK_MAX or (turn > 0.05 and lat_e < 0.3))):
						cs = _ease_turn(ca, d0, cb_arc, d1b, best, turn)
						# (of the eased turn and the cubic, the one whose tightest radius is larger: where the tangents are
						# very unequal, a lane ending at the corner and the next one starting far past it, the blend bends
						# hard; and the cubic's own radius, not the arc's it stood in for, sets its speed: Vinewood's
						# (210, 200), a 1-2 m hook at 7 m/s)
						var cub := _curve_segs(ca, d0, cb_arc, d1b, best, turn, false, 10)
						var r_cub := _tightest_r(cub, d0)
						# (the clothoids' peak is ~1.3x the arc's curvature by design: the cubic only where the blend bends
						# much harder than that, EASE_KEEP)
						if cs.is_empty() or float(cs[0]["r"]) < r_cub * EASE_KEEP:
							cs = cub
							for c in cs:
								c["r"] = r_cub
						else:
							ease_turns += 1
							# (the turn speed: the clothoids reach their peak curvature only briefly and smoothly, so they are
							# driven at the speed of the arc of the same length, 1 / (1 - EASE_RAMP) of the peak's radius; the
							# peak's own radius cut Vinewood's admitted cars by a third)
							var r_drive := float(cs[0]["r"]) / (1.0 - EASE_RAMP)
							for c in cs:
								c["r"] = r_drive
					else:
						cs = _ease_step(ca, d0, cb_arc, d1b, best, turn, 40 if merged else 10)
						if cs.is_empty():
							cs = _curve_segs(ca, d0, cb_arc, d1b, best, turn, false, 40 if merged else 10)
						if turn > KINK_MAX:
							var r_s := _tightest_r(cs, d0)
							for c in cs:
								c["r"] = r_s
					if jc_r > 0.0 and not cs.is_empty():
						# (the curve's own tightest radius, and the straight piece before it the same)
						jc_r = minf(jc_r, float(cs[0].get("r", jc_r)))
						for c in cs:
							c["r"] = jc_r
						if jc_in > 0.05:
							ag.segs[-1]["r"] = jc_r
				for c in cs:
					ag.segs.append(c)
					ahead += _seg_len(c)
			if jc_out > 0.05:
				ag.segs.append({"a": cb_arc, "b": cb, "lane": best, "end_node": -1, "connector": true, "turn": turn, "r": jc_r})
				ahead += jc_out
			if merged and _trim_junction >= 0:
				# (a merge through a junction node: the curve piece ending nearest the node carries it, the give-way there)
				var jp := data.node_pos[_trim_junction]
				var bi := -1
				var bd := INF
				for k in range(maxi(curve_from - 1, 0), ag.segs.size()):
					var dd := Vector2(jp.x - ag.segs[k]["b"].x, jp.z - ag.segs[k]["b"].z).length()
					if dd < bd and int(ag.segs[k]["end_node"]) < 0:
						bd = dd
						bi = k
				if bi >= 0:
					ag.segs[bi]["end_node"] = _trim_junction
				_trim_junction = -1
		ag.segs.append(ns)
		ahead += _seg_len(ns)
		if not OLD_ROAD_SMOOTH and ROAD_JOINS and not OLD_MOTION:
			_smooth_tail(ag)
	return ahead

## (traffic round 11-03 h) The road's lane line as a smooth line. Along a road the lanes are node-to-node pieces whose
## lane offsets differ by a few tenths of a metre from link to link, and where the links are short (2-5 m) every join's
## bend is a short curve the other way from the last: Legion's eastbound outer lane past (300-340, -865), the right turn's
## lane on after round g's #5, bends of 94 -> 97 -> 86 -> 90 -> 87 -> 90 deg within 40 m (the lane wandering 0.9 m), a
## 3.5 m/s2 sideways swing one way then 2 m/s2 the other within half a second: one probe swerve per car at each of
## 8478 and 8498 (102 in the 4 Legion runs at 40 cars; the inner lane's one bend at 8464, 53). Each path vertex between
## two along-the-road pieces is moved to the mean of the path over ROAD_SMOOTH_W m round it (the window cut short,
## symmetrically, at a fixed vertex: a junction node, a light's or stop sign's line, a junction turn's arc, a break in
## the path), at most ROAD_SMOOTH_MAX m sideways, its height kept: a box filter that takes out the lanes' sub-metre
## zigzag and leaves bends and lane changes (longer than the window) nearly as they are. Done once per vertex, when the
## path reaches ROAD_SMOOTH_W / 2 past it; never the piece the car is on. INFERRED: the game's cars follow the road's
## curve, not each node's lane offset. QC_OLD_ROAD_SMOOTH=1: the lane pieces as they are, as before.
static var OLD_ROAD_SMOOTH := OS.get_environment("QC_OLD_ROAD_SMOOTH") == "1"
const ROAD_SMOOTH_W := 12.0     ## m: the window the path is averaged over
const ROAD_SMOOTH_MAX := 0.5    ## m: the most a vertex moves sideways
const ROAD_SMOOTH_STEP := 0.5   ## m: a vertex whose cut window is narrower than this either side stays
## m of path past a vertex's window before it is smoothed: the next joins' trims (SMOOTH_TRIM_MAX) and a merge's trim
## back (half of MERGE_MAX_M) reach this far back, and a window that saw the path before them gave its neighbour a
## different move (a 7 deg kink over a 0.25 m piece in test_traffic_road_joins)
const ROAD_SMOOTH_SETTLE := 36.0
## m/s: roads faster than this keep their pieces (the city's short links are the zigzag; on a highway the averaging of
## the 10-27 midpoint curves gave yaw pulses over test_traffic_weave's 12 deg/s at 25 m/s)
const ROAD_SMOOTH_VMAX := 15.0
var road_smooths := 0           ## (measurement) path vertices moved over 5 cm

## True when the vertex between pieces a and b (b following a) must stay where it is.
func _smooth_fixed(a: Dictionary, b: Dictionary) -> bool:
	if (a["b"] as Vector3).distance_to(b["a"]) > 0.05:
		return true
	for sg in [a, b]:
		if bool(sg["connector"]) and float(sg["turn"]) > KINK_MAX:
			return true
		if data.lane_speed(int(sg["lane"])) > ROAD_SMOOTH_VMAX:
			return true   # (the fast roads' gentle curves are the weave round's own, midpoint to midpoint)
		if float(sg.get("r", -1.0)) > 0.0 or float(sg.get("stop_past", 0.0)) > 0.0:
			return true
	var en := int(a["end_node"])
	if en >= 0 and (data.light_of_stop.has(en) or int(data.node_special[en]) == 16):
		return true
	return false

## Drive perf round (11-08; the headset's 20-60 ms traffic.plan frames): _extend smooths the tail after
## every piece it adds, and _smooth_tail set up every vertex's fixed flag (_smooth_fixed: dictionary reads, the lane's
## speed, the stop tables) and the nearest fixed vertices both ways over the whole path each time, though it moves a
## vertex or two: the chain rule's extension to its look (_chain_walk: 16-59 pieces onto a 60-110 piece path) was
## O(pieces^2), 1.6-3.8 ms a plan on the desktop. Now the fixed flags are made only for the vertices it takes (and kept
## for the call), the nearest fixed vertex found by walking out from it, and a vertex's window mean sums only the pieces
## from the first that reaches into its window (vs is ordered; the pieces skipped added nothing), and the walk stops at
## the first done vertex in reach: the same vertices, the same moves (test_traffic_overlap's state hash).
## QC_OLD_SMOOTH_TAIL=1: as before.
static var OLD_SMOOTH_TAIL := OS.get_environment("QC_OLD_SMOOTH_TAIL") == "1"

func _smooth_tail(ag: Agent) -> void:
	var n := ag.segs.size()
	if n < 3:
		return
	if not OLD_SMOOTH_TAIL:
		_smooth_tail_lazy(ag)
		return
	# (each vertex's distance along the path from segs[0].a; the fixed ones)
	var vs := PackedFloat32Array()   # vertex i = segs[i].b
	vs.resize(n)
	var fixed := PackedByteArray()
	fixed.resize(n)
	var along := 0.0
	for i in n:
		along += _seg_len(ag.segs[i])
		vs[i] = along
		fixed[i] = 1 if i == 0 or i == n - 1 or _smooth_fixed(ag.segs[i], ag.segs[i + 1]) else 0
	var tail := vs[n - 1]
	var half_w := ROAD_SMOOTH_W * 0.5
	# (from the newest vertex that has its whole window back to the first one already done)
	var moves: Array = []
	# (the nearest fixed vertex behind and ahead of each: the window is cut there, symmetrically)
	var lo_at := PackedFloat32Array()
	lo_at.resize(n)
	var hi_at := PackedFloat32Array()
	hi_at.resize(n)
	var last_fixed := 0.0
	for q in n:
		lo_at[q] = last_fixed
		if fixed[q] == 1:
			last_fixed = vs[q]
	var next_fixed := tail
	for q in range(n - 1, -1, -1):
		hi_at[q] = next_fixed
		if fixed[q] == 1:
			next_fixed = vs[q]
	var i := n - 2
	while i >= 1:
		var sg: Dictionary = ag.segs[i]
		var s := vs[i]
		if sg.has("sm") or tail - s < half_w + ROAD_SMOOTH_SETTLE:
			i -= 1
			continue   # (done; or its window ahead is not planned yet, or the next join's trims may still change it)
		if fixed[i] == 1:
			sg["sm"] = true
			i -= 1
			continue
		var h := minf(half_w, minf(s - lo_at[i], hi_at[i] - s))
		sg["sm"] = true
		if h < ROAD_SMOOTH_STEP:
			i -= 1
			continue
		# (the path's exact mean over [s - h, s + h]: each piece's share is its clipped part's midpoint times its length,
		# so the move is a smooth function of s and two vertices a few centimetres apart move alike)
		var acc := Vector3.ZERO
		var w := 0.0
		for j in n:
			var pj: Dictionary = ag.segs[j]
			var L := _seg_len(pj)
			var st := vs[j] - L
			var c0 := maxf(st, s - h)
			var c1 := minf(vs[j], s + h)
			if c1 <= c0:
				continue
			var tm := ((c0 + c1) * 0.5 - st) / maxf(L, 0.001)
			acc += (pj["a"] as Vector3).lerp(pj["b"], clampf(tm, 0.0, 1.0)) * (c1 - c0)
			w += c1 - c0
		if w < 0.001:
			i -= 1
			continue
		var p: Vector3 = sg["b"]
		var d := acc / w - p
		d.y = 0.0
		if d.length() > ROAD_SMOOTH_MAX:
			d = d.normalized() * ROAD_SMOOTH_MAX
		moves.append([i, p + d])
		i -= 1
	for m in moves:
		var a: Dictionary = ag.segs[int(m[0])]
		var b: Dictionary = ag.segs[int(m[0]) + 1]
		a["b"] = m[1]
		b["a"] = m[1]
		a.erase("len")
		b.erase("len")
		road_smooths += 1

## _smooth_tail_lazy's fixed flag of vertex i (segs[i].b), made once per call into `fx` (0 not made, 1 free, 2 fixed).
func _sm_fixed(ag: Agent, fx: Array, i: int, n: int) -> bool:
	var f: int = fx[i]
	if f == 0:
		f = 2 if i == 0 or i == n - 1 or _smooth_fixed(ag.segs[i], ag.segs[i + 1]) else 1
		fx[i] = f
	return f == 2

## _smooth_tail with the fixed flags made where they are asked (above): the same walk, tests and arithmetic.
func _smooth_tail_lazy(ag: Agent) -> void:
	var n := ag.segs.size()
	var vs := PackedFloat32Array()   # vertex i = segs[i].b
	vs.resize(n)
	var along := 0.0
	for i in n:
		along += _seg_len(ag.segs[i])
		vs[i] = along
	var fx: Array = []
	fx.resize(n)
	fx.fill(0)
	var tail := vs[n - 1]
	var half_w := ROAD_SMOOTH_W * 0.5
	var moves: Array = []
	var i := n - 2
	while i >= 1:
		var sg: Dictionary = ag.segs[i]
		var s := vs[i]
		if tail - s >= half_w + ROAD_SMOOTH_SETTLE and sg.has("sm"):
			# (every vertex before a done one is done: they were all in reach when it was, and every vertex in reach is
			# marked done by the call that reaches it; pieces are only added at the path's end, trimmed within its last
			# ROAD_SMOOTH_SETTLE m, or the path made anew)
			break
		if sg.has("sm") or tail - s < half_w + ROAD_SMOOTH_SETTLE:
			i -= 1
			continue
		if _sm_fixed(ag, fx, i, n):
			sg["sm"] = true
			i -= 1
			continue
		# (the nearest fixed vertex behind and ahead: vertex 0 and the last are fixed)
		var lo := 0.0
		for q in range(i - 1, -1, -1):
			if _sm_fixed(ag, fx, q, n):
				lo = vs[q]
				break
		var hi := tail
		for q in range(i + 1, n):
			if _sm_fixed(ag, fx, q, n):
				hi = vs[q]
				break
		var h := minf(half_w, minf(s - lo, hi - s))
		sg["sm"] = true
		if h < ROAD_SMOOTH_STEP:
			i -= 1
			continue
		var acc := Vector3.ZERO
		var w := 0.0
		# (the pieces before the window's start and after its end add nothing: 1 cm either side kept for the float32 vs)
		var j0 := maxi(vs.bsearch(s - h - 0.01, true) - 1, 0)
		for j in range(j0, n):
			var pj: Dictionary = ag.segs[j]
			var L := _seg_len(pj)
			var st := vs[j] - L
			if st > s + h + 0.01:
				break
			var c0 := maxf(st, s - h)
			var c1 := minf(vs[j], s + h)
			if c1 <= c0:
				continue
			var tm := ((c0 + c1) * 0.5 - st) / maxf(L, 0.001)
			acc += (pj["a"] as Vector3).lerp(pj["b"], clampf(tm, 0.0, 1.0)) * (c1 - c0)
			w += c1 - c0
		if w < 0.001:
			i -= 1
			continue
		var p: Vector3 = sg["b"]
		var d := acc / w - p
		d.y = 0.0
		if d.length() > ROAD_SMOOTH_MAX:
			d = d.normalized() * ROAD_SMOOTH_MAX
		moves.append([i, p + d])
		i -= 1
	for m in moves:
		var a: Dictionary = ag.segs[int(m[0])]
		var b: Dictionary = ag.segs[int(m[0]) + 1]
		a["b"] = m[1]
		b["a"] = m[1]
		a.erase("len")
		b.erase("len")
		road_smooths += 1

## (traffic round 11-02 b) junction turns as arcs reaching both ways (_extend). QC_OLD_JCURVE=1: as before (the lane
## keeps its end at the junction node, the curve runs into the next lane only).
static var OLD_JCURVE := OS.get_environment("QC_OLD_JCURVE") == "1"
## (traffic round 11-02 b) QC_OLD_JREADY=1: an asking car with no room past its exit still holds the cars after it
static var OLD_JREADY := OS.get_environment("QC_OLD_JREADY") == "1"
const JC_R_RIGHT := 8.0     ## m, a right turn's radius (INFERRED: a city corner's kerb radius plus half a lane)
const JC_R_LEFT := 12.0     ## m, a left turn's (across the junction, INFERRED)
const JC_T_MAX := 12.0      ## m, the most a tangent reaches back or on
const JC_STOP_TRIM := 2.0   ## m, the most a bend at a light's / stop sign's line starts before it (the line stays: stop_past)
const JC_OUT_SHARE := 0.45  ## of the next lane, the most the curve takes (its far end has its own curve)
const JC_WB_K := 1.8        ## the tightest junction arc is this many wheelbases (INFERRED: a bus's 6.5 m wheelbase, ~12 m)
const JC_ACC := 4.0         ## m/s2, the most a junction turn takes sideways (INFERRED: brisk city driving, ~0.4 g)
const JC_GAP_MAX := 20.0    ## m, lanes ends further apart than this keep the plain curve
const JC_OUT_KEEP := 4.0    ## m of the next lane left for its far end's own curve (at most 0.3 of it)
var jc_curves := 0
var jc_s_curves := 0
## (11-03 f) a junction turn of more than JOG_ARC_TURN rad whose lanes' lines meet within JOG_ARC_REACH m behind its lane's
## end (and before the next lane's start) is an arc round that corner, not a jog. QC_OLD_JOG=1: a jog, as before
static var OLD_JOG := OS.get_environment("QC_OLD_JOG") == "1"
const JOG_ARC_TURN := 0.7
const JOG_ARC_REACH := 6.0
var jog_arcs := 0           ## (measurement) junction turns taken as arcs that were jogs before

## (11-02 b) QC_OLD_JENTRY=1: a merge curve carrying a junction is entered at the node; QC_OLD_AHEAD_W=1: the car ahead's
## centre counts within 1.8 m of the path
static var OLD_JENTRY := OS.get_environment("QC_OLD_JENTRY") == "1"
static var OLD_AHEAD_W := OS.get_environment("QC_OLD_AHEAD_W") == "1"
static var OLD_STOP_T := OS.get_environment("QC_OLD_STOP_T") == "1"

## (11-02 b) The front's distance short of a light's stop node: its junctions.xml entrance's fStoppingDistance (0-8 m,
## INFERRED from the name: the game's own stop line per approach, 0.4-7.2 m on Legion's), else STOP_GAP.
func _stop_gap(node: int) -> float:
	if PopData.OLD_TEMPLATES or not data.light_of_stop.has(node):
		return STOP_GAP
	var st: Variant = data.stop_tpl.get(node)
	if st == null:
		return STOP_GAP
	return clampf(float(data.junc_tpl[int(st[0])]["ent"][int(st[1])][3]), 0.0, 8.0)

## stops at a light / stop sign: the car's front this far short of the stop node (INFERRED: the junction-stop node
## (special 15) and the stop-sign node (16) mark the stop line; the game's cars stand with the bumper at it)
const STOP_GAP := 0.5
static var OLD_STOPS := OS.get_environment("QC_OLD_STOPS") == "1"
## traffic driving round: lanes joined along the road (_extend: one-lane joins, lanes meeting halfway, bends as arcs).
## Along the road only (lanes within JOIN_TURN of each other), steps under JOIN_MAX_STEP m (the data's are 0.3-5 m).
## QC_TRAFFIC_ROAD_JOINS=0: off (the steps and short bends as before)
static var ROAD_JOINS := OS.get_environment("QC_TRAFFIC_ROAD_JOINS") != "0"
const JOIN_TURN := 0.6
const JOIN_MAX_STEP := 6.0
var one_lane_joins := 0
var lane_meets := 0
## bends between links (_extend): up to KINK_MAX rad (a junction turn above), as arcs of KINK_R m (INFERRED: the game's
## cars follow the road's curve; 40 m keeps a 12 m/s car under ~17 deg/s), each trim at most KINK_TRIM_MAX m
const KINK_MAX := 0.35
const KINK_R := 40.0
const KINK_TRIM_MAX := 12.0
## traffic weave round (10-27): a sideways step between wider links of over MERGE_MIN m (a lane that ends or starts, a lane
## offset jump) is taken over MERGE_TIME s of the road's speed (INFERRED, as LC_TIME: the game's cars merge as they change
## lanes), at most MERGE_MAX_M m; bends between links curve from lane midpoint to lane midpoint, each side at most
## SMOOTH_TRIM_MAX m (INFERRED: the game's cars follow the road's curve, not its node polyline)
const MERGE_MIN := 1.0
const MERGE_TIME := 2.5
const MERGE_MAX_M := 70.0
const MERGE_SLOPE := 0.1    ## out of / into a one-lane link: a merge where the step is over a tenth of the link (~6 deg)
const MERGE_TAIL_M := 0.6   ## into a one-lane link: the link's last metre along the road's direction (its own heading on)
const SMOOTH_TRIM_MAX := 25.0
const SMOOTH_MIN_TURN := 0.002   ## rad: below this a join is left as it is (0.1 deg)
const SMOOTH_PIECE_TURN := 0.005 ## rad: a gentle curve's pieces each turn at most this (the rails yaw eases over the rest)
var lane_merges := 0
const TURN_AHEAD_K := 0.6  ## INFERRED: a quarter circle reaches ahead as far as aside; 0.6 keeps it tight
const STEP_AHEAD_K := 2.0   ## INFERRED: a sideways step of a lane over twice its width ahead (<= ~30 deg)
var turn_backs := 0         ## turns started earlier (a next lane behind the stop line)

## The sideways step (m) from the end `ca` of a lane heading d0 to the start `cb` of the next.
static func _merge_step(ca: Vector3, cb: Vector3, d0: Vector3) -> float:
	var rel := cb - ca
	rel.y = 0.0
	return absf(rel.dot(d0.cross(Vector3.UP)))

## A merge onto lane `best` (its piece `ns`): up to MERGE_TIME s of the road's speed, half back along the planned path
## (_trim_back), the rest along the lane (ns starts there).
## (traffic round 11-02 c) The length a sideways step of `w` m at `v` m/s takes: at least `t` s of travel, and long
## enough that the sine step's peak sideways acceleration (2 pi w v^2 / L^2) stays under STEP_ACC. The island's lanes are
## 4-5.5 m apart (Legion's 8425: 5.3 m): a change over 2.5 s at 9-12 m/s was 7-8.6 m/s2 sideways, the probe's swerves.
## QC_OLD_STEP_LEN=1: the time alone, as before.
static var OLD_STEP_LEN := OS.get_environment("QC_OLD_STEP_LEN") == "1"
const STEP_ACC := 1.5       ## m/s2 (INFERRED: an unhurried lane change, ~0.15 g)
const STEP_VMAX_ACC := 4.5  ## m/s2: a step the lanes leave short is driven slowly enough for this (INFERRED: under the
                            ## probe's 5 m/s2 swerve line; 3 m/s2 held Vinewood's many short steps to a crawl, -30% throughput)
func _step_len(w: float, v: float, t: float) -> float:
	var L := v * t
	if not OLD_STEP_LEN:
		L = maxf(L, v * sqrt(TAU * absf(w) / STEP_ACC))
	return L

func _merge_into(ag: Agent, best: int, ns: Dictionary) -> void:
	var want := clampf(data.lane_speed(best) * MERGE_TIME, LC_LEN, MERGE_MAX_M)
	if not OLD_STEP_LEN:
		var last: Dictionary = ag.segs[-1]
		var dl: Vector3 = (last["b"] as Vector3) - (last["a"] as Vector3)
		var w := _merge_step(last["b"], data.lane_a[best], dl.normalized() if dl.length() > 0.05 else (data.lane_b[best] - data.lane_a[best]).normalized())
		want = clampf(_step_len(w, data.lane_speed(best), MERGE_TIME), LC_LEN, MERGE_MAX_M)
	var fwd_m := minf(want * 0.5, data.lane_length(best) * 0.8)
	_trim_back(ag, want - fwd_m)
	var d1n := (data.lane_b[best] - data.lane_a[best]).normalized()
	ns["a"] = data.lane_a[best] + d1n * fwd_m
	ns.erase("len")

## Takes up to `want` m off the end of the agent's planned path (for a merge's S-curve): never into the piece the car is
## on past it, a junction turn's curve (a connector turning over KINK_MAX) or past an earlier lane ending at a junction,
## light or stop sign (its stop line). A junction the path ended at (the merge node: no light or stop sign there) is
## left in _trim_junction for the merge's curve to carry (_extend: the curve piece ending nearest the node). The
## distance taken (m).
var _trim_junction := -1
func _trim_back(ag: Agent, want: float) -> float:
	var done := 0.0
	var first := true
	_trim_junction = -1
	while done < want - 0.01 and not ag.segs.is_empty():
		var sg: Dictionary = ag.segs[-1]
		if bool(sg["connector"]) and float(sg["turn"]) > KINK_MAX:
			break
		var en := int(sg["end_node"])
		if not first and en >= 0 and ((data.node_flags[en] & 1) != 0 or data.light_of_stop.has(en) or int(data.node_special[en]) == 16):
			break
		var L := _seg_len(sg)
		var room := L
		if is_same(sg, ag.segs[0]):
			room = maxf(L - ag.s - 1.0, 0.0)
		var take := minf(want - done, room)
		if first and en >= 0 and (data.node_flags[en] & 1) != 0 and take > 0.0:
			_trim_junction = en
			sg["end_node"] = -1   # (the junction is no longer this piece's end: the curve carries it)
		first = false
		if take >= L - 0.05 and not is_same(sg, ag.segs[0]) and ag.segs.size() > 1:
			ag.segs.pop_back()
			done += L
			continue
		if take > 0.0:
			var dv: Vector3 = ((sg["b"] as Vector3) - (sg["a"] as Vector3)) / maxf(L, 0.001)
			sg["b"] = (sg["b"] as Vector3) - dv * take
			sg.erase("len")
			done += take
		break
	return done

## Connector pieces along a cubic curve from `a` (heading da) to `b` (heading db): chords of ~2 m (at most 10).
## gentle: a bend along the road (traffic weave round): pieces of at most SMOOTH_PIECE_TURN rad each rather than ~2 m
## max_n: the most pieces (a merge's long S-curve: up to 40, its chords ~2 m as a junction curve's)
const CURVE_PIECE_TURN := 0.1
const CURVE_MAX_PIECES := 24
func _curve_segs(a: Vector3, da: Vector3, b: Vector3, db: Vector3, lane: int, turn: float, gentle: bool = false, max_n: int = 10) -> Array:
	var d := a.distance_to(b)
	# handle length: a third of the chord for a straight step, ~0.55 of it for a right-angle turn (a circle's)
	var k := d * lerpf(0.34, 0.55, clampf(turn / (PI * 0.5), 0.0, 1.0))
	if not OLD_JUNCTIONS and turn > 0.35 and not gentle:
		# (11-02) 0.55 is a circle's handle over its RADIUS; over the chord a circular arc of angle t wants
		# (2/3) tan(t / 4) / sin(t / 2): 0.39 at 90 deg, 0.42 at 108. The longer handles overshot: a sharp junction turn
		# whose next lane starts close beside it made a loop with a 90 deg corner between 0.2 m pieces (the hub's
		# westbound right turn north, test_traffic_overlap). QC_OLD_JUNCTIONS=1: as before.
		var tt := minf(turn, 2.6)
		k = d * maxf(0.34, (2.0 / 3.0) * tan(tt * 0.25) / maxf(sin(tt * 0.5), 0.05))
	var p1 := a + da * k
	var p2 := b - db * k
	var n := clampi(int(ceil(d / 2.0)), 1, max_n)
	if not OLD_QUEUE and ROAD_JOINS and not OLD_MOTION and not gentle:
		# (traffic round 11-01, "odd turns": a junction turn's curve was cut by its length alone, 2-3 pieces for a short
		# 60-90 deg turn: 20-44 deg corners at its start and between its pieces (the overlap probe: 77 places at Legion
		# Square), a heading snap on rails. At most CURVE_PIECE_TURN rad a piece)
		# (the curve's own turning, from its control polygon: an S or a turn-back bends more than its two ends differ)
		var mid := p2 - p1
		var bend := turn
		if mid.length() > 0.01:
			bend = maxf(turn, da.angle_to(mid) + mid.angle_to(db))
		n = clampi(maxi(n, int(ceil(bend / CURVE_PIECE_TURN))), 1, maxi(max_n, CURVE_MAX_PIECES))
	if gentle:
		n = clampi(int(ceil(turn / SMOOTH_PIECE_TURN)), 1, n)
	var out: Array = []
	var prev := a
	for i in range(1, n + 1):
		var t := float(i) / float(n)
		var u := 1.0 - t
		var q := a * (u * u * u) + p1 * (3.0 * u * u * t) + p2 * (3.0 * u * t * t) + b * (t * t * t)
		out.append({"a": prev, "b": q, "lane": lane, "end_node": -1, "connector": true, "turn": turn})
		prev = q
	return out

## (traffic round 11-02 c) Continuous curvature: the cubics above start and end a turn, a lane change or a merge with
## the curvature of their middle (a junction turn's 8 m arc from straight at 6.5 m/s: 5 m/s2 sideways in an instant,
## the probe's swerves at 10-15 m/s3 on every turn entry). QC_OLD_EASE=1: the cubics, as before.
static var OLD_EASE := OS.get_environment("QC_OLD_EASE") == "1"
## of a turn's length, each end's clothoid (its curvature growing linearly from zero to the turn's: INFERRED, a driver
## winds the wheel on over about a quarter of the turn)
const EASE_RAMP := 0.25
const EASE_SUB := 4         ## integration steps per piece
const STEP_PIECE_M := 2.0   ## m, the longest piece of a sideways step
const STEP_PIECE_TURN := 0.025   ## rad of heading change, the most a step's piece turns
const EASE_KEEP := 0.65     ## the eased turn is kept while its tightest radius is at least this share of the cubic's
var ease_turns := 0
var ease_steps := 0

## A turn from `a` (heading da) to `b` (heading db) whose curvature rises linearly from zero, holds and falls back to
## zero (a trapezoid over its length, EASE_RAMP at each end: a clothoid-arc-clothoid): the symmetric shape for the turn
## angle scaled to the chord, and what is left over (tangents of unequal length) taken out with a smootherstep blend,
## whose first and second derivatives are zero at both ends (the ends' headings and zero curvature stay as they are).
## The pieces carry "r", the tightest radius along them (the turn speed, _target_speed). [] when it would not do.
func _ease_turn(a: Vector3, da: Vector3, b: Vector3, db: Vector3, lane: int, turn: float, piece_turn: float = CURVE_PIECE_TURN, max_n: int = CURVE_MAX_PIECES) -> Array:
	var d0 := Vector2(da.x, da.z).normalized()
	var d1 := Vector2(db.x, db.z).normalized()
	var th := atan2(d0.x * d1.y - d0.y * d1.x, d0.dot(d1))   # signed, from d0 to d1 (x towards z)
	var chord := Vector2(b.x - a.x, b.z - a.z)
	if absf(th) < 0.05 or chord.length() < 0.5:
		return []
	var n := clampi(int(ceil(absf(th) / piece_turn)), 4, max_n)
	var m := n * EASE_SUB
	# the unit-length shape in d0's frame (x along d0, y to the turn's side)
	var pts := PackedVector2Array([Vector2.ZERO])
	var p := Vector2.ZERO
	var r := EASE_RAMP
	for i in m:
		var u := (float(i) + 0.5) / float(m)
		var f: float
		if u < r:
			f = u * u / (2.0 * r)
		elif u <= 1.0 - r:
			f = r * 0.5 + (u - r)
		else:
			f = (1.0 - r) - (1.0 - u) * (1.0 - u) / (2.0 * r)
		var ph := th * f / (1.0 - r)
		p += Vector2(cos(ph), sin(ph)) / float(m)
		if (i + 1) % EASE_SUB == 0:
			pts.append(p)
	var e1 := pts[-1]
	if e1.length() < 0.05:
		return []
	var S := chord.length() / e1.length()
	# (the frame: d0 and its normal on the side positive angles turn to)
	var nx := Vector2(-d0.y, d0.x)
	var out: Array = []
	var prev := a
	var a2 := Vector2(a.x, a.z)
	var res := Vector2(b.x, b.z) - (a2 + (d0 * e1.x + nx * e1.y) * S)
	if res.length() > chord.length() * 0.8:
		return []   # (tangents far too unequal for the blend: the cubic)
	for i in range(1, n + 1):
		var u := float(i) / float(n)
		var w := u * u * u * (10.0 - 15.0 * u + 6.0 * u * u)
		var q2 := a2 + (d0 * pts[i].x + nx * pts[i].y) * S + res * w
		var q := Vector3(q2.x, lerpf(a.y, b.y, w), q2.y) if i < n else b
		out.append({"a": prev, "b": q, "lane": lane, "end_node": -1, "connector": true, "turn": turn})
		prev = q
	var r_eff := _tightest_r(out, da)
	for c in out:
		c["r"] = r_eff
	return out

## The tightest radius along a run of pieces (each corner's turn over the piece after it), entered heading `da`.
static func _tightest_r(cs: Array, da: Vector3) -> float:
	var kmax := 0.0
	var dir_prev := Vector2(da.x, da.z)
	for c in cs:
		var dir := Vector2((c["b"] as Vector3).x - (c["a"] as Vector3).x, (c["b"] as Vector3).z - (c["a"] as Vector3).z)
		var L := dir.length()
		if L > 0.001:
			kmax = maxf(kmax, absf(dir_prev.angle_to(dir)) / maxf(L, 0.05))
			dir_prev = dir
	return 1.0 / maxf(kmax, 0.001)

## A sideways step from `a` (heading da) to `b` (heading db, the way on), for lane changes, merges and the lane steps
## between links: in db's frame the step follows u - sin(2 pi u) / (2 pi) (zero curvature at both ends, the least peak
## jerk of the usual shapes: 4 pi^2 w / L^3 at speed^3, against the quintic's 60 w / L^3), and a quintic Hermite term
## carries the start heading off the way on. [] when the step is not one (the headings too far apart, too short).
## Bouncing rigs (11-11): a lane change on a slope lifted the car off the road and sank it into it. The step's points
## took their height from the sideways ease (u - sin(2 pi u) / 2 pi) instead of the distance along it: between the
## step's ends the car was up to 0.16 x the step's height change above the road in its first half and as far under it
## in its second (the 11-11 run on the Great Ocean Highway north of Chumash: an asea changing lanes over 62 m on a 9 %
## descent rose 0.87 m over the road and then sank 1.19 m into it, 2.4 s in all, at any frame rate). The height now
## falls evenly along the step, as the lanes it joins do. QC_OLD_STEP_HEIGHT=1: as before.
static var OLD_STEP_HEIGHT := OS.get_environment("QC_OLD_STEP_HEIGHT") == "1"
func _ease_step(a: Vector3, da: Vector3, b: Vector3, db: Vector3, lane: int, turn: float, max_n: int) -> Array:
	var x := Vector2(db.x, db.z).normalized()
	var y := Vector2(-x.y, x.x)
	var d0 := Vector2(da.x, da.z).normalized()
	var rel := Vector2(b.x - a.x, b.z - a.z)
	var L := rel.dot(x)
	var al := atan2(x.x * d0.y - x.y * d0.x, x.dot(d0))
	if L < 1.0 or absf(al) > 0.6:
		return []
	var w := rel.dot(y)
	var ta := tan(al) * L
	# (pieces of ~1.5 m and at most ~0.06 rad of heading each: the polyline's corners are the rails' yaw steps; 2 m
	# pieces of a sine step at 12.5 m/s were 20 m/s3 jerks at the corners)
	var n := clampi(maxi(int(ceil(L / STEP_PIECE_M)), int(ceil((absf(al) + 3.0 * absf(w) / L) / STEP_PIECE_TURN))), 4, maxi(max_n, CURVE_MAX_PIECES))
	var a2 := Vector2(a.x, a.z)
	var out: Array = []
	var prev := a
	for i in range(1, n + 1):
		var u := float(i) / float(n)
		var sg := u - sin(TAU * u) / TAU
		var h1 := u - 6.0 * u * u * u + 8.0 * u * u * u * u - 3.0 * u * u * u * u * u
		var q2 := a2 + x * (L * u) + y * (w * sg + ta * h1)
		# (bouncing rigs 11-11) the height by the distance along the step (u), not by the sideways ease (sg): see OLD_STEP_HEIGHT
		var q := Vector3(q2.x, lerpf(a.y, b.y, sg if OLD_STEP_HEIGHT else u), q2.y) if i < n else b
		out.append({"a": prev, "b": q, "lane": lane, "end_node": -1, "connector": true, "turn": turn})
		prev = q
	if absf(w) > 0.3:
		# (the speed this step can be driven at: its peak sideways acceleration 2 pi w v^2 / L^2 no more than STEP_VMAX_ACC;
		# a lane step the data leaves short, a 4.4 m one over 12 m between Vinewood's one-lane links at (300, 151), was
		# 25 m/s2 at 12.5 m/s)
		var vmax := L * sqrt(STEP_VMAX_ACC / (TAU * absf(w)))
		for c in out:
			c["vmax"] = vmax
	ease_steps += 1
	return out

func _seg_len(sg: Dictionary) -> float:
	var l = sg.get("len")
	if l == null:
		l = (sg["b"] as Vector3).distance_to(sg["a"])
		sg["len"] = l
	return l

func _pos_at(ag: Agent, dist: float) -> Vector3:
	var s := ag.s + dist
	for sg in ag.segs:
		var L := _seg_len(sg)
		if s <= L:
			return (sg["a"] as Vector3).lerp(sg["b"], s / maxf(L, 0.001))
		s -= L
	return ag.segs[-1]["b"]

## Target speed from what is ahead: lane speed, turns, lights, stop signs,
## give way, the car ahead, the player, peds on the road.
func _target_speed(ag: Agent, dt: float) -> float:
	var sg0: Dictionary = ag.segs[0]
	var vt := data.lane_speed(int(sg0["lane"]))
	ag.reason = "cruise"
	# combat round 4 (VehicleHits): a dead engine or a dead driver rolls to a stop; a driver shot at flees, fast
	# and through the lights (FLEE_SPEED_K: INFERRED; the game's flee-in-vehicle drives recklessly)
	if ag.wreck:   # (read before the step: update)
		ag.reason = "wrecked"
		return 0.0
	var fleeing := ag.car.flee_until_ms > Time.get_ticks_msec()
	if fleeing:
		vt *= FLEE_SPEED_K
		ag.reason = "flee"
	var here := ag.pos
	var fwd := -ag.bas.z
	fwd.y = 0.0
	fwd = fwd.normalized()
	var stop_sign_ahead := false
	var t_path := Time.get_ticks_usec()
	var r_near := INF   ## (11-02 c) the tightest turn radius within 12 m (the body's sweep, the car-ahead rule)
	# along the path: turns, stop nodes (dist = distance to the end of segment k)
	if OLD_PATH_CACHE:
		var dist := _seg_len(sg0) - ag.s
		var k := 0
		for sg in ag.segs:
			# (11-02: from 0.35 rad, 20 deg: "cannot go left" sends the hub's westbound cars through its 27 deg right turn,
			# whose curve is 2 m long; at the lane's 12.5 m/s it was a 13-22 deg heading snap a tick. QC_OLD_JUNCTIONS=1: 0.5)
			if bool(sg["connector"]) and float(sg["turn"]) > (0.5 if OLD_JUNCTIONS else 0.35):
				# turning at a junction: down to 6.5 m/s at the turn (lateral acceleration)
				var to_start := maxf(dist - _seg_len(sg), 0.0)
				# 6.5 m/s through a right-angle turn, slower through a sharper one (a dead end's turn round: 2.5 m/s)
				var v_turn := 6.5 if OLD_MOTION else clampf(6.5 * (PI * 0.5) / maxf(float(sg["turn"]), 0.01), 2.5, 6.5)
				if sg.has("r"):
					# (11-02 b: a junction arc of known radius: no more than JC_ACC sideways)
					v_turn = clampf(minf(v_turn, sqrt(JC_ACC * float(sg["r"]))), 2.5, 6.5)
					if to_start < 12.0:
						r_near = minf(r_near, float(sg["r"]))
				vt = _cap(ag, vt, lerpf(v_turn, vt, clampf(to_start / 25.0, 0.0, 1.0)), "turn")
			if sg.has("vmax") and not OLD_STEP_LEN:
				# (11-02 c) a short sideways step: no faster than its own limit (_ease_step)
				var to_st := maxf(dist - _seg_len(sg), 0.0)
				vt = _cap(ag, vt, lerpf(maxf(float(sg["vmax"]), 4.0), vt, clampf(to_st / 15.0, 0.0, 1.0)), "step")
			var en := int(sg["end_node"])
			if en >= 0 and dist < 45.0 and not fleeing:
				# traffic driving round: the distance from the car's front to the stop line (the stop node: this lane's end,
				# or `stop_past` beyond it where the turn starts earlier). Before, from the car's centre: 1.4 m short of the
				# node at lights and 1.2 at stop signs, the front ~1 m over the line; and turning cars stopped at the
				# turn-back, up to 8-14 m short. QC_OLD_STOPS=1: as before.
				# (the stop is known only while its piece is ahead: the car's centre stays 0.5 m short of the piece's end, so
				# a turn starting more than ~front m before the line still stops that much short of it)
				var past := minf(float(sg.get("stop_past", 0.0)), ag.front + STOP_GAP - 0.5)
				var ds := dist if OLD_STOPS else dist + past - ag.front
				var st := lights.stop_state(en) if lights and _light_applies(en, int(sg["lane"])) else TrafficLights.GO
				var stop_here := st == TrafficLights.STOP or (st == TrafficLights.AMBER_LIGHT and ds > ag.v * ag.v / (2.0 * DECEL) + 2.0)
				if stop_here:
					vt = _cap(ag, vt, _stop_speed(ds - (1.5 if OLD_STOPS else _stop_gap(en))), "light")
				elif int(data.node_special[en]) == 16:
					stop_sign_ahead = true
					if ds < (3.0 if OLD_STOPS else STOP_GAP + 1.0) and ag.stop_t < 1.5:
						ag.stop_t += dt
						vt = _cap(ag, vt, 0.0, "stop_sign")
					elif ag.stop_t < 1.5:
						vt = _cap(ag, vt, _stop_speed(ds - (1.0 if OLD_STOPS else STOP_GAP)), "stop_sign")
				# give way at junctions without lights: another car inside the junction
				# (the junction `stop_past` beyond the piece's end where a turn or a merge starts before it: traffic weave round)
				var gw_d := dist if OLD_WEAVE else dist + float(sg.get("stop_past", 0.0))
				# (11-02: a junction of a group gives way by its plan, _junction_cap)
				if (data.node_flags[en] & 1) and not data.light_of_stop.has(en) and gw_d < 12.0 and ag.give_way_t < 4.0 \
						and (OLD_JUNCTIONS or OLD_QUEUE or _jgroup(en) < 0):
					var jp := data.node_pos[en]
					for o in agents:
						if o == ag:
							continue
						var op := (o.car.global_position if OLD_POS_CACHE else o.pos)
						if op.distance_to(jp) < 9.0 and (o.segs[0]["lane"] != sg0["lane"]) and o.v > 0.5:
							var of := -o.bas.z
							if absf(of.dot(fwd)) < 0.7:
								vt = _cap(ag, vt, _stop_speed(gw_d - 6.0), "give_way")
								ag.give_way_t += dt
								break
			dist += _seg_len(ag.segs[k + 1]) if k + 1 < ag.segs.size() else 0.0
			k += 1
			if dist > 60.0:
				break
	else:
		var off := _pc(ag)
		var n := ag.pc_dicts.size()
		var dist := _pc_len(ag, off) - ag.s
		var turn_min := 0.5 if OLD_JUNCTIONS else 0.35
		var pconn := ag.pc_conn
		var pturn := ag.pc_turn
		var pvmax := ag.pc_vmax
		var pen := ag.pc_en
		for j in range(off, n):
			var turn := pturn[j]
			if pconn[j] == 1 and turn > turn_min:
				var to_start := maxf(dist - _pc_len(ag, j), 0.0)
				var v_turn := 6.5 if OLD_MOTION else clampf(6.5 * (PI * 0.5) / maxf(turn, 0.01), 2.5, 6.5)
				var r := ag.pc_r[j]
				if not is_nan(r):
					v_turn = clampf(minf(v_turn, sqrt(JC_ACC * r)), 2.5, 6.5)
					if to_start < 12.0:
						r_near = minf(r_near, r)
				# (_cap inline)
				var c_turn := lerpf(v_turn, vt, clampf(to_start / 25.0, 0.0, 1.0))
				if c_turn < vt:
					ag.reason = "turn"
					vt = c_turn
			var vmax := pvmax[j]
			if not is_nan(vmax) and not OLD_STEP_LEN:
				var to_st := maxf(dist - _pc_len(ag, j), 0.0)
				var c_step := lerpf(maxf(vmax, 4.0), vt, clampf(to_st / 15.0, 0.0, 1.0))
				if c_step < vt:
					ag.reason = "step"
					vt = c_step
			var en := pen[j]
			if en >= 0 and dist < 45.0 and not fleeing:
				var sp := ag.pc_past[j]
				var past := minf(sp, ag.front + STOP_GAP - 0.5)
				var ds := dist if OLD_STOPS else dist + past - ag.front
				var st := TrafficLights.GO
				if lights and _pc_applies(ag, j):
					st = lights.stop_state(en)
				var stop_here := st == TrafficLights.STOP or (st == TrafficLights.AMBER_LIGHT and ds > ag.v * ag.v / (2.0 * DECEL) + 2.0)
				if stop_here:
					var c_light := _stop_speed(ds - (1.5 if OLD_STOPS else _pc_gap(ag, j)))
					if c_light < vt:
						ag.reason = "light"
						vt = c_light
				elif int(data.node_special[en]) == 16:
					stop_sign_ahead = true
					if ds < (3.0 if OLD_STOPS else STOP_GAP + 1.0) and ag.stop_t < 1.5:
						ag.stop_t += dt
						vt = _cap(ag, vt, 0.0, "stop_sign")
					elif ag.stop_t < 1.5:
						vt = _cap(ag, vt, _stop_speed(ds - (1.0 if OLD_STOPS else STOP_GAP)), "stop_sign")
				var gw_d := dist if OLD_WEAVE else dist + sp
				if (data.node_flags[en] & 1) and not data.light_of_stop.has(en) and gw_d < 12.0 and ag.give_way_t < 4.0 \
						and (OLD_JUNCTIONS or OLD_QUEUE or _jgroup(en) < 0):
					var jp := data.node_pos[en]
					for o in agents:
						if o == ag:
							continue
						var op := (o.car.global_position if OLD_POS_CACHE else o.pos)
						if op.distance_to(jp) < 9.0 and (o.segs[0]["lane"] != sg0["lane"]) and o.v > 0.5:
							var of := -o.bas.z
							if absf(of.dot(fwd)) < 0.7:
								vt = _cap(ag, vt, _stop_speed(gw_d - 6.0), "give_way")
								ag.give_way_t += dt
								break
			if j + 1 < n:
				var l1 := ag.pc_len[j + 1]
				dist += l1 if not is_nan(l1) else _pc_len(ag, j + 1)
			if dist > 60.0:
				break
	if ag.dead_end:
		var left := -ag.s
		for sg in ag.segs:
			left += _seg_len(sg)
		vt = _cap(ag, vt, _stop_speed(left - 1.0), "dead_end")
	if ag.v > 3.0:
		ag.give_way_t = 0.0
	# (11-02 b: not while a stop sign is still ahead: a car on a curve piece short of the line, the curve of a bend at
	# the line, had its wait zeroed every plan and stood at the sign until the 30 s stuck rule, downtown's (-245, -687).
	# QC_OLD_STOP_T=1: as before)
	if ag.segs.size() > 1 and int(ag.segs[0]["end_node"]) < 0 and (OLD_STOP_T or not stop_sign_ahead):
		ag.stop_t = 0.0
	# (traffic sirens round 11-30) an emergency vehicle's siren near: pull over, slow, hold (_siren_plan; its speed cap at
	# the end, its junction hold in _junction_cap). No siren on and none just reacted to: not called
	if not OLD_SIREN_YIELD and (not _em_pos.is_empty() or ag.sy_mode != 0 or ag.sy_off != 0.0 or ag.sy_heard or ag.sy_ign > 0.0):
		var tsy := Time.get_ticks_usec()
		_siren_plan(ag, dt, here, fwd)
		siren_us += Time.get_ticks_usec() - tsy
	# obstacles on the path ahead (along the lanes and connectors, so curves and
	# turns are followed): the car ahead, the player, peds on the road
	var t_ahead := Time.get_ticks_usec()
	if rule_us.size() >= 10:
		rule_us[8] += t_ahead - t_path
	var skip := _unlock(ag, dt) if not OLD_UNLOCK else null
	ag.blocker = null
	var least := INF
	var look := 8.0 + ag.v * 2.0
	if not OLD_QUEUE:
		look += ag.front + 4.0   # (the bodies: a bus's back is ~6 m behind its centre; the gap is measured past them)
	# (11-02 c) on a turn the body swings outside its path (_j_sweeps): a long body's is checked below (the sweep guard;
	# widening the car-ahead rule by it held the cars round every turning bus, -25% admitted at Legion seed 23)
	var sweep_a := 0.0
	if not OLD_BODY and r_near < 60.0:
		var reach_a := maxf(ag.front, ag.rear)
		sweep_a = clampf(sqrt(r_near * r_near + reach_a * reach_a) - r_near, 0.0, 2.5)
		if sweep_a < SWEEP_MIN:
			sweep_a = 0.0   # (a car's own swing, ~0.3 m, is inside the rules' margins: only the long bodies')
	ag.sweep = sweep_a
	for o in agents:
		if o == ag or o == skip:
			continue
		var op := (o.car.global_position if OLD_POS_CACHE else o.pos)
		if op.distance_to(here) > look + 6.0:
			continue
		var of2 := -o.bas.z
		var along := OLD_MOTION or of2.dot(fwd) > 0.7
		if OLD_QUEUE:
			var f := _path_hit(ag, op, look, 1.8)
			if f < INF:
				# following: up to the car ahead's own speed; a car across the path (a junction): stop short of it
				# (until the 10-20 fix both crossing cars kept the other's speed and crept into each other)
				vt = _cap(ag, vt, _stop_speed(f - GAP - 4.5) + (o.v * 0.8 if along else 0.0), "car_ahead")
			continue
		# (traffic round 11-01, the headset's "three cars inside each other at a stop light") the room between the
		# bodies: this car's front to the other's back (a fixed 4.5 m for both halves left a bus or a box truck 3-4 m
		# inside the car it queued behind), and the other's body, not only its centre (a bus standing at an angle in a
		# junction, its centre off this path and its tail across it, was driven through by the cross traffic)
		var room := INF
		var oc := o.bas.z
		oc.y = 0.0
		# (the centre, then points every ~2 m along the body to its ends)
		var n_body := clampi(int(ceil((o.front + o.rear) / 2.0)), 2, 8)
		# (11-05 n: the body test below asks the same _path_hit again: kept from here, NAN = not asked yet; OLD_PATH_CACHE)
		var near_hit := NAN
		if along and o.front + o.rear < 7.0:
			n_body = 0   # (a car of a car's length ahead on the path: its centre with its back's length is enough)
		else:
			near_hit = _path_hit(ag, op, look + o.front + o.rear, 1.8 + maxf(o.front, o.rear))
			if is_inf(near_hit):
				n_body = 0   # (no part of its body can be near the path)
		for kp in n_body + 1:
			var pt := op
			var need := o.rear if along else 1.3
			if kp > 0:
				var u := float(kp - 1) / float(n_body - 1)   # 0 = the back end, 1 = the front end
				pt = op + oc * lerpf(maxf(o.rear - 0.5, 0.0), -maxf(o.front - 0.5, 0.0), u)
				need = 0.5
			# (the body points: both half widths, a hair less; a bus passing 3 m from a stopped bus beside its lane met it)
			var hw := 1.8 if kp == 0 else maxf(1.5, (ag.car.hull_max.x - ag.car.hull_min.x + o.car.hull_max.x - o.car.hull_min.x) * 0.5 - 0.2)
			if kp == 0 and not OLD_AHEAD_W:
				# (11-02 b) the centre of a car ahead counts within both half widths of the path (1.8 m was less than a
				# van and a car side by side: two paths parting at a lane split, Vinewood's (270, 179), let one car drive
				# through the other's tail)
				hw = maxf(1.8, (ag.car.hull_max.x - ag.car.hull_min.x + o.car.hull_max.x - o.car.hull_min.x) * 0.5 + 0.15)
			var f := _path_hit(ag, pt, look, hw)
			if f < INF:
				room = minf(room, f - ag.front - need - GAP)
		if not OLD_BODY and is_inf(room) and n_body == 0 and along and (OLD_PATH_CACHE or is_nan(near_hit)):
			near_hit = _path_hit(ag, op, look + o.front + o.rear, 1.8 + maxf(o.front, o.rear))
		if not OLD_BODY and is_inf(room) and (n_body > 0 or (along and not is_inf(near_hit))):
			# (11-02 c) and its body's corners, within this car's half width: a body at an angle to the path (a queue tail
			# on a lane converging with this one, Legion's (257, -926), downtown's (-130, -752)) has its corners
			# further out than the points along its middle, and they were driven into
			var ow := (o.car.hull_max.x - o.car.hull_min.x) * 0.5
			var orr := Vector3(-oc.z, 0.0, oc.x).normalized() * ow
			var hw_c := (ag.car.hull_max.x - ag.car.hull_min.x) * 0.5 + 0.1
			for pc in [op + oc * o.rear + orr, op + oc * o.rear - orr, op - oc * o.front + orr, op - oc * o.front - orr]:
				var fc := _path_hit(ag, pc, look, hw_c)
				if fc < INF:
					room = minf(room, fc - ag.front - 0.2 - CORNER_GAP)
		if room < INF:
			vt = _cap(ag, vt, _stop_speed(room) + (o.v * 0.8 if along and room > 0.0 else 0.0), "car_ahead")
			if room < least:
				least = room
				ag.blocker = o
	# (11-02 d) not once it is over its junction's line: a bus held mid-turn by its sweep stood in the box, and the cross
	# street waited on it (downtown's (-120, -710), a gridlock through a queue); the plan's standing-body check holds it
	# at its line instead. QC_OLD_SWEEP_IN=1: the guard runs inside the junction too
	var in_box := ag.j_state == J_IN and ag.j_prog + ag.front > 0.0 and not OLD_SWEEP_IN
	if not OLD_BODY and sweep_a > 0.6 and vt > 0.1 and ag.dist < RULES_RANGE and not in_box:
		# (11-02 c) a long body on a tight turn: its sides and back swing over what lies beside its path, which no rule
		# along the path sees (a bus turning left into a lane swung over the car waiting behind the merge, downtown's
		# (-220, -681)). Its footprint stepped along the path (_sweep_clear) clear of every car standing near
		for o in agents:
			if o == ag or o == skip or o.v > 1.0:
				continue
			if (o.car.global_position if OLD_POS_CACHE else o.pos).distance_to(here) > ag.front + ag.rear + o.front + o.rear + 4.0:
				continue
			# (not one on the path ahead: the car-ahead rule's; the next SWEEP_LOOK m of the turn)
			# (nor one waiting for this car: holding for it would be a stand-off)
			if o == ag.blocker or o.blocker == ag or _path_hit(ag, (o.car.global_position if OLD_POS_CACHE else o.pos), 40.0, (ag.car.hull_max.x - ag.car.hull_min.x + o.car.hull_max.x - o.car.hull_min.x) * 0.5) < INF:
				continue
			if not _sweep_clear(ag, o, SWEEP_LOOK):
				vt = _cap(ag, vt, 0.0, "sweep")
				if ag.blocker == null:
					ag.blocker = o
				sweep_holds += 1
				break
	if not OLD_TURN_GUARD and vt > 0.1 and ag.dist < RULES_RANGE:
		vt = _turn_guard(ag, vt, here)
	# (the junction rules only where they can change anything: a car already held to a stop needs none, and past
	# RULES_RANGE m from the camera a brief overlap is not seen)
	# (11-02: the junction's plan first, whatever the speed: it keeps the car's turn in the junction's order)
	var j_rule := false
	if not OLD_QUEUE and not OLD_JUNCTIONS:
		var tj := Time.get_ticks_usec()
		if ag.dist < RULES_RANGE:
			vt = _junction_cap(ag, vt, least)
		elif ag.j_state != J_NONE and ag.j_state != J_IN:
			_j_leave(ag)
		j_rule = ag.jg >= 0
		if rule_us.size() >= 5:
			rule_us[4] += Time.get_ticks_usec() - tj
	if not OLD_QUEUE and vt > 0.1 and ag.dist < RULES_RANGE:
		var tm := Time.get_ticks_usec()
		vt = _merge_cap(ag, vt)
		if not OLD_MERGE_GEO and vt > 0.1:
			vt = _merge_geo_cap(ag, vt)
		var tb := Time.get_ticks_usec()
		if not j_rule:
			vt = _box_cap(ag, vt)
		var tc := Time.get_ticks_usec()
		if not j_rule:
			vt = _cross_cap(ag, vt)
		if rule_us.size() >= 4:   # (a headless --script run may skip the static initialiser)
			rule_us[0] += tb - tm
			rule_us[3] += tm - t_ahead
			rule_us[1] += tc - tb
			rule_us[2] += Time.get_ticks_usec() - tc
	# (traffic sirens round 11-30: a car pulled over looks for the player and the peds along its path moved over with it)
	var sy_v := Vector3.ZERO
	if ag.sy_off != 0.0:
		sy_v = fwd.cross(Vector3.UP) * (ag.sy_off * _sy_taper(ag))
	if _pl_ok and _pl_pos.distance_to(here) < look + 10.0:
		var f2 := _path_hit(ag, _pl_pos if ag.sy_off == 0.0 else _pl_pos - sy_v, look + 4.0, 1.9)
		if f2 < INF:
			vt = _cap(ag, vt, _stop_speed(f2 - 4.0), "player")
	# (the peds a car stops for: the valid, visible ones that are not drivers, their places read before the step)
	for pp in _ped_pos:
		if pp.distance_to(here) > 18.0:
			continue
		var f3 := _path_hit(ag, pp if ag.sy_off == 0.0 else pp - sy_v, minf(look, 14.0), 1.6)
		if f3 < INF:
			vt = _cap(ag, vt, _stop_speed(f3 - 3.5), "ped")
	if ag.sy_cap < vt:
		vt = ag.sy_cap
		ag.reason = "siren"
	return maxf(vt, 0.0)

## 11-01 evening (city traffic still bad: test_traffic_overlap's 240 s at Legion released 34 of 279 cars as stuck for
## 30 s, most in stand-offs). Two or more cars stopped at a junction, each held by the next one (its car-ahead rule's
## nearest body on its path, or the crossing order: Agent.blocker), wait for each other for ever: a turning car whose
## curve passes the front of a car at its stop line, which in turn has the turning car's body across its own path.
## They stood until the 30 s stuck rule took them away. The cycle is broken where the bodies allow it: a member stopped
## UNLOCK_S whose own footprint, swept along its path past its blocker (_sweep_clear: the hulls less 0.1 m a side, not
## the rules' margins), does not touch that blocker where it stands, drives on and leaves that one car out of its
## rules until it is clear of it (PASS_MAX_S at most); every other car still holds it as before. One member a cycle
## (the lowest id of those that can). A cycle whose bodies really are in each other's way stays. QC_OLD_UNLOCK=1: off.
static var OLD_UNLOCK := OS.get_environment("QC_OLD_UNLOCK") == "1"
const UNLOCK_S := 2.0
const PASS_MAX_S := 8.0
const UNLOCK_CYCLE := 6
const SWEEP_STEP := 0.5
var unlocks := 0

## The car left out of `ag`'s rules this plan (null: none).
func _unlock(ag: Agent, dt: float) -> Agent:
	if ag.passing != null:
		var o := ag.passing
		ag.pass_t += dt
		var gone := o.car == null or not is_instance_valid(o.car) or not agents.has(o)
		if gone or ag.pass_t > PASS_MAX_S or is_inf(_path_hit(ag, o.pos, 30.0, 2.0 + maxf(o.front, o.rear))):
			ag.passing = null
			return null
		return o
	if ag.v > 0.3 or ag.stuck_t < UNLOCK_S or ag.blocker == null:
		return null
	# the cycle through the blockers, every member standing still
	var cyc: Array = [ag]
	var b := ag.blocker
	while b != null and b != ag and cyc.size() < UNLOCK_CYCLE:
		if b.v > 0.3 or b.passing != null or b in cyc:
			return null
		cyc.append(b)
		b = b.blocker
	if b != ag:
		return null
	# the lowest id among the members that can leave their blocker
	for m in cyc:
		if m.get_instance_id() < ag.get_instance_id() and m.blocker != null and _sweep_clear(m, m.blocker):
			return null
	if not _sweep_clear(ag, ag.blocker):
		return null
	ag.passing = ag.blocker
	ag.pass_t = 0.0
	unlocks += 1
	return ag.passing

## `ag`'s footprint (its hull, 0.1 m in a side), stepped SWEEP_STEP m at a time along its path until its back is past
## `o`'s far end, touches `o`'s footprint where it stands: false; else true.
func _sweep_clear(ag: Agent, o: Agent, max_reach: float = INF) -> bool:
	var oc := _footprint(o.car, o.pos, -o.bas.z)
	var reach := minf(ag.pos.distance_to(o.pos) + o.front + o.rear + ag.rear + 1.0, max_reach)
	var along := -ag.s
	var next := SWEEP_STEP
	for sg in ag.segs:
		var a: Vector3 = sg["a"]
		var bb: Vector3 = sg["b"]
		var L := _seg_len(sg)
		var dir := (bb - a) / maxf(L, 0.001)
		while next <= along + L and next <= reach:
			if next >= along:
				var p := a.lerp(bb, (next - along) / maxf(L, 0.001))
				if not _sep2(_footprint(ag.car, p, dir), oc):
					return false
			next += SWEEP_STEP
		along += L
		if along > reach:
			break
	return true

## (traffic round 11-03 h) The last guard on a turn: a car on (or about to take) a junction turn steps its footprint along
## its path as far as it needs to stop (+ TURN_GUARD_M) and stops short of the first place it would touch a standing car's
## body (any length of body, inside the box too). The junction rules decide on paths and widths at the ask, and the body
## checks there see the cars standing then; a car that came to stand afterwards beside the turn's start, in the lane on
## or the one beside, had its corner swept over. Of the 9 contacts in round h's runs before this, 8 were such a turn (4.1-6.0
## m/s, buses and box trucks most) into a car standing in a queue: Little Seoul's 4279 (-644, -959), a left turn from 3620
## into the rear of a benson standing in 3621, its straight-on lane; downtown's (-125, -698); Vinewood's (366, 143) and
## (348, 88); Legion's (243, -960). Every standing car counts, the one the stand-off rule lets it pass too (that rule's own
## sweep test uses the path's heading, not the body's lagging one), and the guard runs at a standstill as well (gated on
## the car's speed it let a stopped car pull away and stop again, creeping into the body half a metre at a time). The
## standing body is grown TURN_GUARD_GROW all round; the body's heading is stepped as the rails ease it (_place).
## INFERRED: the game's drivers do not drive into a standing car. QC_OLD_TURN_GUARD=1: off
static var OLD_TURN_GUARD := OS.get_environment("QC_OLD_TURN_GUARD") == "1"
const TURN_GUARD_M := 3.0
const TURN_GUARD_GROW := 0.3   ## m the standing body is grown by all round
var turn_guard_holds := 0   ## (measurement) car-plans slowed short of a standing body their turn would sweep over

func _turn_guard(ag: Agent, vt: float, here: Vector3) -> float:
	var reach := ag.v * ag.v / DECEL + TURN_GUARD_M   # (twice the full-braking distance: the plan runs every PLAN_DT)
	# (a junction turn within the reach + the body ahead of the centre)
	var along := -ag.s
	var turning := false
	for sg in ag.segs:
		if along > reach + ag.front:
			break
		if bool(sg["connector"]) and float(sg["turn"]) > KINK_MAX:
			turning = true
			break
		along += _seg_len(sg)
	if not turning:
		return vt
	var first := INF
	var who: Agent = null
	for o in agents:
		if o == ag or o.v > 1.0:
			continue
		if (o.car.global_position if OLD_POS_CACHE else o.pos).distance_to(here) > ag.front + ag.rear + o.front + o.rear + reach:
			continue
		var h := _sweep_hit(ag, o, reach)
		if h < first:
			first = h
			who = o
	if who == null:
		return vt
	turn_guard_holds += 1
	var cap := _stop_speed(maxf(first - SWEEP_STEP, 0.0))
	if cap < vt and ag.blocker == null:
		ag.blocker = who
	return _cap(ag, vt, cap, "sweep")

## The first distance along ag's path (from its centre, SWEEP_STEP steps up to `reach`) at which its footprint touches
## o's where it stands; INF none.
func _sweep_hit(ag: Agent, o: Agent, reach: float) -> float:
	var oc := _footprint(o.car, o.pos, -o.bas.z)
	# (with TURN_GUARD_GROW m all round: the rails' yaw is only modelled)
	var oc2 := Vector2(o.pos.x, o.pos.z)
	for i in oc.size():
		var e := oc[i] - oc2
		oc[i] = oc[i] + e.normalized() * TURN_GUARD_GROW * 1.414
	var along := -ag.s
	var next := SWEEP_STEP
	# (the body's heading as the rails set it, _place: the direction between the path's points half a wheelbase (0.8-2 m)
	# behind and ahead, eased in by the distance rolled (YAW_DIST_M; under YAW_CAP_V no faster than a YAW_MIN_R turn),
	# and never over SIDE_MAX_DEG off the way the body moves; stepped the same way here)
	var yaw := ag.bas.get_euler().y
	var slow := ag.v < YAW_CAP_V
	var k := 1.0 - exp(-SWEEP_STEP / YAW_DIST_M)
	var hw := clampf(ag.wb * 0.5, 0.8, 2.0)
	var lim := deg_to_rad(SIDE_MAX_DEG)
	# (11-05 n, OLD_SWEEP_CIRCLE) the two footprints' bounding circles: a step whose circles lie apart (by 5 cm) cannot
	# touch, and _sep2 would find the separating axis; o's height read once (o does not move during the walk)
	var circ := not OLD_SWEEP_CIRCLE
	var oy := o.pos.y
	var r_ab := 0.0
	if circ:
		var mn := ag.car.hull_min
		var mx := ag.car.hull_max
		var r_a := 0.0
		for c in [Vector2(mn.x + 0.1, mn.z + 0.1), Vector2(mx.x - 0.1, mn.z + 0.1), Vector2(mx.x - 0.1, mx.z - 0.1), Vector2(mn.x + 0.1, mx.z - 0.1)]:
			r_a = maxf(r_a, (c as Vector2).length())
		var r_o := 0.0
		for q in oc:
			r_o = maxf(r_o, (q - oc2).length())
		r_ab = r_a + r_o + 0.05
	for sg in ag.segs:
		var a: Vector3 = sg["a"]
		var bb: Vector3 = sg["b"]
		var L := _seg_len(sg)
		var dir := (bb - a) / maxf(L, 0.001)
		var mv_yaw := atan2(-dir.x, -dir.z)
		while next <= along + L and next <= reach:
			if next >= along:
				var p := a.lerp(bb, (next - along) / maxf(L, 0.001))
				var fr := _pos_at(ag, next + hw) - _pos_at(ag, maxf(next - hw, -ag.s))
				var path_yaw := atan2(-fr.x, -fr.z) if Vector2(fr.x, fr.z).length() > 0.05 else mv_yaw
				var stp := angle_difference(yaw, path_yaw) * k
				if slow:
					stp = clampf(stp, -SWEEP_STEP / YAW_MIN_R, SWEEP_STEP / YAW_MIN_R)
				yaw += stp
				var off := angle_difference(mv_yaw, yaw)
				if ag.v > 1.0 and absf(off) > lim and absf(off) < REVERSE_OFF:
					yaw = mv_yaw + clampf(off, -lim, lim)
				var dk := Vector3(-sin(yaw), 0.0, -cos(yaw))
				if circ:
					if absf(p.y - oy) < 3.0 and Vector2(p.x - oc2.x, p.z - oc2.y).length() <= r_ab \
							and not _sep2(_footprint(ag.car, p, dk), oc):
						return next
				elif absf(p.y - o.pos.y) < 3.0 and not _sep2(_footprint(ag.car, p, dk), oc):
					return next
			next += SWEEP_STEP
		along += L
		if along > reach:
			break
	return INF

## Traffic round (11-05 n): _sweep_hit (the turn guard's footprint walk, ~190 us a call on the desktop) builds and tests
## the footprints (_footprint, _sep2) only at steps where the two bodies' bounding circles meet; apart (by 5 cm more than
## both radii) two convex footprints always have a separating edge axis, so the answer is the same. QC_OLD_SWEEP_CIRCLE=1:
## every step tested, as before.
static var OLD_SWEEP_CIRCLE := OS.get_environment("QC_OLD_SWEEP_CIRCLE") == "1"

## A car's hull in plan (x, z), 0.1 m in a side, centred at `p` facing `fwd`.
static func _footprint(car: GtaVehicle, p: Vector3, fwd: Vector3) -> PackedVector2Array:
	var f := Vector2(fwd.x, fwd.z).normalized()
	var r := Vector2(-f.y, f.x)
	var mn := car.hull_min
	var mx := car.hull_max
	var out := PackedVector2Array()
	for c in [Vector2(mn.x + 0.1, mn.z + 0.1), Vector2(mx.x - 0.1, mn.z + 0.1), Vector2(mx.x - 0.1, mx.z - 0.1), Vector2(mn.x + 0.1, mx.z - 0.1)]:
		# local x right, local z back (-z forward)
		out.append(Vector2(p.x, p.z) + r * c.x - f * c.y)
	return out

## Two convex quads apart (a separating axis among their edges' normals).
static func _sep2(a: PackedVector2Array, b: PackedVector2Array) -> bool:
	for poly in [a, b]:
		for i in 4:
			var e: Vector2 = poly[(i + 1) % 4] - poly[i]
			var ax := Vector2(-e.y, e.x)
			var amin := INF
			var amax := -INF
			var bmin := INF
			var bmax := -INF
			for q in a:
				var d := q.dot(ax)
				amin = minf(amin, d)
				amax = maxf(amax, d)
			for q in b:
				var d := q.dot(ax)
				bmin = minf(bmin, d)
				bmax = maxf(bmax, d)
			if amax < bmin or bmax < amin:
				return true
	return false

## Traffic round (11-05 n): the path's pieces read from packed arrays instead of their dictionaries in _path_hit (~60
## calls a tick, each walking up to the look's pieces) and the plan's path loop (_target_speed). The arrays are kept
## with the path they were read from: the same segs Array, no _extend work on it since (Agent.path_ver: every change to
## a piece's ends or fields is made in _extend's loop, which also erases the piece's kept length), the pieces driven off
## counted (Agent.pops: the arrays' offset), the same PopData; anything else makes them again. _seg_len is still asked
## at the same places as before (its first call stores the length on the piece), _light_applies (a function of the data
## only) once a piece; _path_hit first tests the point against the pieces' bounds in plan (a point further than half_w
## outside them is near none). Identical results. QC_OLD_PATH_CACHE=1: the dictionaries, as before.
static var OLD_PATH_CACHE := OS.get_environment("QC_OLD_PATH_CACHE") == "1"

## The offset of segs[0] in ag's arrays (made again first when they are not for this path).
func _pc(ag: Agent) -> int:
	var n := ag.segs.size()
	var off := ag.pops - ag.pc_pops
	if is_same(ag.segs, ag.pc_arr) and ag.pc_ver == ag.path_ver and ag.pc_data == data and off >= 0 \
			and n + off == ag.pc_dicts.size() and (n == 0 or is_same(ag.segs[0], ag.pc_dicts[off])):
		return off
	ag.pc_arr = ag.segs
	ag.pc_ver = ag.path_ver
	ag.pc_pops = ag.pops
	ag.pc_data = data
	ag.pc_dicts = ag.segs.duplicate()
	# (new arrays, filled here and only read after: a local alias of one never goes stale)
	var pa := PackedVector3Array()
	var pb := PackedVector3Array()
	var pab := PackedVector3Array()
	var plg := PackedFloat64Array()
	var pconn := PackedByteArray()
	var pturn := PackedFloat64Array()
	var pr := PackedFloat64Array()
	var pvmax := PackedFloat64Array()
	var pen := PackedInt32Array()
	var plane := PackedInt32Array()
	var ppast := PackedFloat64Array()
	pa.resize(n)
	pb.resize(n)
	pab.resize(n)
	plg.resize(n)
	pconn.resize(n)
	pturn.resize(n)
	pr.resize(n)
	pvmax.resize(n)
	pen.resize(n)
	plane.resize(n)
	ppast.resize(n)
	var x0 := INF
	var x1 := -INF
	var z0 := INF
	var z1 := -INF
	for j in n:
		var sg: Dictionary = ag.segs[j]
		var a: Vector3 = sg["a"]
		var b: Vector3 = sg["b"]
		var ab := b - a
		pa[j] = a
		pb[j] = b
		pab[j] = ab
		plg[j] = ab.length()
		pconn[j] = 1 if bool(sg["connector"]) else 0
		pturn[j] = float(sg["turn"])
		pr[j] = float(sg["r"]) if sg.has("r") else NAN
		pvmax[j] = float(sg["vmax"]) if sg.has("vmax") else NAN
		pen[j] = int(sg["end_node"])
		plane[j] = int(sg["lane"])
		ppast[j] = float(sg.get("stop_past", 0.0))
		# (the bounds in plan: a + ab, as _path_hit's own points are made)
		var e := a + ab
		x0 = minf(x0, minf(a.x, e.x))
		x1 = maxf(x1, maxf(a.x, e.x))
		z0 = minf(z0, minf(a.z, e.z))
		z1 = maxf(z1, maxf(a.z, e.z))
	ag.pc_a = pa
	ag.pc_b = pb
	ag.pc_ab = pab
	ag.pc_lg = plg
	ag.pc_conn = pconn
	ag.pc_turn = pturn
	ag.pc_r = pr
	ag.pc_vmax = pvmax
	ag.pc_en = pen
	ag.pc_lane = plane
	ag.pc_past = ppast
	ag.pc_bb = PackedFloat64Array([x0, x1, z0, z1])
	var pl := PackedFloat64Array()
	pl.resize(n)
	pl.fill(NAN)
	ag.pc_len = pl
	var pp := PackedByteArray()
	pp.resize(n)
	ag.pc_app = pp
	var pg := PackedFloat64Array()
	pg.resize(n)
	pg.fill(NAN)
	ag.pc_gap = pg
	return 0

## _light_applies(end_node, lane) of piece j (a function of the data only: kept).
func _pc_applies(ag: Agent, j: int) -> bool:
	var c := ag.pc_app[j]
	if c == 0:
		c = 2 if _light_applies(ag.pc_en[j], ag.pc_lane[j]) else 1
		ag.pc_app[j] = c
	return c == 2

## _stop_gap(end_node) of piece j (a function of the data only: kept).
func _pc_gap(ag: Agent, j: int) -> float:
	var g := ag.pc_gap[j]
	if is_nan(g):
		g = _stop_gap(ag.pc_en[j])
		ag.pc_gap[j] = g
	return g

## _seg_len of piece j.
func _pc_len(ag: Agent, j: int) -> float:
	var l := ag.pc_len[j]
	if is_nan(l):
		l = _seg_len(ag.pc_dicts[j])
		ag.pc_len[j] = l
	return l

## Distance along the car's path ahead (from its front) at which `p` lies
## within half_w of the path, or INF (only within `look` m).
func _path_hit(ag: Agent, p: Vector3, look: float, half_w: float) -> float:
	if not OLD_PATH_CACHE:
		return _path_hit_pc(ag, p, look, half_w)
	var along := -ag.s
	for sg in ag.segs:
		var a: Vector3 = sg["a"]
		var b: Vector3 = sg["b"]
		var ab := b - a
		var L := ab.length()
		if L > 0.01:
			var t := clampf((p - a).dot(ab) / (L * L), 0.0, 1.0)
			var q := a + ab * t
			var d := Vector2(p.x - q.x, p.z - q.z).length()
			var s := along + t * L
			if d < half_w and absf(p.y - q.y) < 3.0 and s > 0.5 and s < look:
				return s
		along += L
		if along > look:
			break
	return INF

func _path_hit_pc(ag: Agent, p: Vector3, look: float, half_w: float) -> float:
	var off := _pc(ag)
	var n := ag.pc_dicts.size()
	if n == off:
		return INF
	# (further than half_w + 1 cm outside the pieces' bounds in plan: within half_w of none of them)
	var m := half_w + 0.01
	var bb := ag.pc_bb
	if p.x < bb[0] - m or p.x > bb[1] + m or p.z < bb[2] - m or p.z > bb[3] + m:
		return INF
	var pa := ag.pc_a
	var pab := ag.pc_ab
	var plg := ag.pc_lg
	var along := -ag.s
	for j in range(off, n):
		var L := plg[j]
		if L > 0.01:
			var a := pa[j]
			var ab := pab[j]
			var t := clampf((p - a).dot(ab) / (L * L), 0.0, 1.0)
			var q := a + ab * t
			var d := Vector2(p.x - q.x, p.z - q.z).length()
			var s := along + t * L
			if d < half_w and absf(p.y - q.y) < 3.0 and s > 0.5 and s < look:
				return s
		along += L
		if along > look:
			break
	return INF

## A junction turn of more than TURN_LANE_MIN rad from lane `l` into direction d1 that its lane may not take: left
## (counter-clockwise from above) from any but the innermost lane (index 0), right from any but the outermost, on an
## approach of more than one lane its way.
const TURN_LANE_MIN := 0.5
func _turn_lane_wrong(l: int, d0: Vector3, d1: Vector3) -> bool:
	var turn := acos(clampf(d0.dot(d1), -1.0, 1.0))
	if turn < TURN_LANE_MIN:
		return false
	var n_fwd := 0
	for o in data.lanes_out[data.lane_from[l]]:
		if data.lane_to[o] == data.lane_to[l]:
			n_fwd += 1
	if n_fwd < 2:
		return false
	var left := d0.cross(d1).y > 0.0
	var k := int(data.lane_index[l])
	return (left and k != 0) or (not left and k != n_fwd - 1)

## (traffic round 11-03 e) A fork taken from the wrong lane: the road on (out lanes ending at node `rk`) runs within
## TURN_LANE_MIN of straight on, its nearest lane starts over FORK_STEP m to the side of lane l's end, and another lane
## of l's approach ends at least FORK_GAIN m nearer to it. Downtown's (-232, -877): a 2 + 2 road forks at node 463:255
## into its own two lanes on and a one-lane link on the node line; a car in the outer lane took the one-lane link, a
## 9.9 m step across the inner lane inside the junction, and locked with the car coming up that lane (a 2-car deadlock).
## INFERRED: the game's drivers take a fork from the lane on its side, as they turn from the matching lane (the YND's
## lane flags are not exported). QC_OLD_FORK=1: any lane takes any fork.
static var OLD_FORK := OS.get_environment("QC_OLD_FORK") == "1"
const FORK_STEP := 3.0
const FORK_GAIN := 1.5
var fork_skips := 0          ## (measurement) roads on marked down for a car in the wrong lane for that fork
func _fork_lane_wrong(l: int, outs: Array, rk: int, d0: Vector3) -> bool:
	var side := d0.cross(Vector3.UP)
	side.y = 0.0
	if side.length() < 0.01:
		return false
	side = side.normalized()
	var mine := INF
	var others := INF
	var n_app := 0
	for o in outs:
		if data.lane_to[o] != rk:
			continue
		var d1: Vector3 = (data.lane_b[o] - data.lane_a[o]).normalized()
		if acos(clampf(d0.dot(d1), -1.0, 1.0)) >= TURN_LANE_MIN:
			return false   # (a turn: _turn_lane_wrong's)
		n_app = 0
		for k in data.lanes_out[data.lane_from[l]]:
			if data.lane_to[k] != data.lane_to[l]:
				continue
			n_app += 1
			var rel: Vector3 = data.lane_a[o] - data.lane_b[k]
			var lat := absf(rel.x * side.x + rel.z * side.z)
			if k == l:
				mine = minf(mine, lat)
			else:
				others = minf(others, lat)
	return n_app > 1 and mine > FORK_STEP and others < mine - FORK_GAIN

## (traffic round 11-03 f) A turn from the wrong one of two approaches side by side: lane l and another link's lane end at
## the same junction node from within TURN_LANE_MIN of the same way, that one APPROACH_SIDE m or more to the side the
## turn goes, and the way on (road rk) is this lane's sharpest turn to that side while a gentler way on exists. The lane
## rule above only sees lanes of one link; downtown's light 463:904 has two one-lane links side by side from the east
## (463:899 / 463:922, one phase): a bus from the left one turning right (1.71 rad, north) crossed the right one's
## stream going on north-west, and waited for it through every green (the junction's spillback into 7005, round e).
## INFERRED: the game's drivers turn from the approach on the turn's side. QC_OLD_APPROACH_LANE=1: any approach.
static var OLD_APPROACH_LANE := OS.get_environment("QC_OLD_APPROACH_LANE") == "1"
const APPROACH_SIDE := 2.5
var approach_skips := 0      ## (measurement) roads on marked down for a turn across an approach beside it
func _approach_lane_wrong(l: int, outs: Array, rk: int, d0: Vector3, d1: Vector3) -> bool:
	var turn := acos(clampf(d0.dot(d1), -1.0, 1.0))
	if turn < TURN_LANE_MIN:
		return false
	var right := d0.cross(d1).y < 0.0
	var from_l: int = data.lane_from[l]
	# (the sharpest way on to that side, with a gentler one left)
	var gentler := false
	for o in outs:
		var r2: int = data.lane_to[o]
		if r2 == rk or r2 == from_l:
			continue
		var d2: Vector3 = (data.lane_b[o] - data.lane_a[o]).normalized()
		var t2 := acos(clampf(d0.dot(d2), -1.0, 1.0))
		if t2 > 2.5:
			continue   # (a turn back)
		if t2 >= turn - 0.05:
			if (d0.cross(d2).y < 0.0) == right:
				return false   # (a sharper one that way: not this one)
			continue
		gentler = true
	if not gentler:
		return false
	var j: int = data.lane_to[l]
	var side := d0.cross(Vector3.UP)   # (the right of the way in, from above)
	side.y = 0.0
	side = side.normalized() * (1.0 if right else -1.0)
	var mid := (data.lane_a[l] + data.lane_b[l]) * 0.5
	for k in data.lanes_near(data.node_pos[j], 40.0):
		if k == l or data.lane_to[k] != j or data.lane_from[k] == from_l:
			continue
		var dk: Vector3 = (data.lane_b[k] - data.lane_a[k])
		dk.y = 0.0
		if dk.length() < 1.0 or acos(clampf(dk.normalized().dot(Vector3(d0.x, 0.0, d0.z).normalized()), -1.0, 1.0)) > TURN_LANE_MIN:
			continue
		var mk := (data.lane_a[k] + data.lane_b[k]) * 0.5
		var rel := mk - mid
		if absf(rel.y) < 3.0 and rel.x * side.x + rel.z * side.z > APPROACH_SIDE:
			return true
	return false

## (traffic round 11-03 g) Two one-lane links side by side into one junction node. A one-lane link's lane lies on its node
## line (the YND's lane offset 0), so two such links coming in from the same way end on the same point, the junction
## node: downtown's light 463:904 (-257.5, -667), 463:899 from the east and 463:922 from the east-north-east, one phase.
## Their cars both took the nearer of 463:943's two lanes, and the two lanes' starts lie 2.7 m either side of the node,
## so the pick was a tie the float noise settled: both links into the right lane, the left link's way a 22 m lane change
## across the right link's stream, which the junction plan let through one car at a time (the bus at 899's line, the
## 7005 spillback). The game puts both links on one phase, so its drivers pass side by side: each link takes the next
## road's lane on its own side (the left link the left lane), its way leaving the link's line before the node towards
## that lane. INFERRED (no lane flags in the data). Only for such twin links (one-lane, lanes ending on the node, within
## TURN_LANE_MIN of the same way, the other APPROACH_SIDE m or more to the side); wider approaches keep the nearest lane.
## QC_OLD_TWIN_LINK=1: the nearest lane, as before.
static var OLD_TWIN_LINK := OS.get_environment("QC_OLD_TWIN_LINK") == "1"
const TWIN_K := 2.0          ## m of score per metre of the next lane's start towards the twin link
var _twin := {}              ## lane -> the unit side towards its twin link (ZERO: none)
var _twin_data: PopData = null
var twin_picks := 0          ## (measurement) ways from a twin link aimed at the next lane's start before the node
const TWIN_REACH := 6.0      ## m: the next lane's start this near the node
const TWIN_BEND := 0.35      ## rad: the most the link's way bends to aim at it

## The unit direction (in plan) from lane l towards a twin one-lane link ending on the same junction node; ZERO none.
func _twin_side(l: int) -> Vector3:
	if data != _twin_data:
		_twin.clear()
		_twin_data = data
	var c: Variant = _twin.get(l)
	if c != null:
		return c
	var out := Vector3.ZERO
	var j: int = data.lane_to[l]
	var d0 := data.lane_b[l] - data.lane_a[l]
	d0.y = 0.0
	if data.lane_count[l] == 1 and d0.length() > 1.0 and data.lane_b[l].distance_to(data.node_pos[j]) < 0.5:
		d0 = d0.normalized()
		var side := d0.cross(Vector3.UP)   # (the right of the way in)
		side.y = 0.0
		side = side.normalized()
		var mid := (data.lane_a[l] + data.lane_b[l]) * 0.5
		for k in data.lanes_near(data.node_pos[j], 40.0):
			if k == l or data.lane_to[k] != j or data.lane_from[k] == data.lane_from[l] or data.lane_count[k] != 1:
				continue
			if data.lane_b[k].distance_to(data.node_pos[j]) > 0.5:
				continue
			var dk := data.lane_b[k] - data.lane_a[k]
			dk.y = 0.0
			if dk.length() < 1.0 or acos(clampf(dk.normalized().dot(d0), -1.0, 1.0)) > TURN_LANE_MIN:
				continue
			var rel := (data.lane_a[k] + data.lane_b[k]) * 0.5 - mid
			var lat := rel.x * side.x + rel.z * side.z
			if absf(rel.y) < 3.0 and absf(lat) > APPROACH_SIDE:
				out = side * signf(lat)
				break
	_twin[l] = out
	return out

## (traffic round 11-03 g) A junction turn enters the road on by the lane on its own side: a right turn the rightmost
## lane, a left turn the leftmost (the way that crosses no lane of that road). The lane was the one whose start lies
## nearest this lane's end, so a turn could take the far lane: Vinewood's 528:243, a bus or box truck turning right
## (1.87 rad) from 528:260's right lane took 528:243 -> 528:254's left lane (9.3 m against 10.4 m), its arc cutting
## past the line of the bay 528:250 -> 528:247 beside that road's left lane; a car standing at that line was struck
## (1 in 8 runs, round f's and this round's). INFERRED (the game's turns as seen; no lane flags in the data). Straight
## on (under TURN_LANE_MIN) keeps the nearest lane. QC_OLD_TURN_INTO=1: the nearest lane for turns too
static var OLD_TURN_INTO := OS.get_environment("QC_OLD_TURN_INTO") == "1"
const TURN_INTO_K := 20.0    ## score per lane away from the turn's side (more than any distance between a road's lanes)

## The score penalty for taking out lane o of road rk on a turn from direction d0 into d1: TURN_INTO_K per lane between
## it and the road's lane on the turn's side; 0 straight on or a turn back.
func _turn_into_penalty(o: int, rk: int, outs: Array, d0: Vector3, d1: Vector3) -> float:
	var turn := acos(clampf(d0.dot(d1), -1.0, 1.0))
	if turn < TURN_LANE_MIN or turn > 2.5:
		return 0.0
	var n := 0
	for x in outs:
		if data.lane_to[x] == rk and data.lane_from[x] == data.lane_from[o]:
			n += 1
	if n < 2:
		return 0.0
	var k := int(data.lane_index[o])
	var left := d0.cross(d1).y > 0.0
	return TURN_INTO_K * float(k if left else n - 1 - k)

## (traffic round 11-03 g) Left-turn bays. The YND marks a one-lane approach to a junction with flags1 1 (CodeWalker's
## "slip road", the junction sidecar's NF_SLIP); on the island 173 of the 222 such approaches lie on the left of an
## approach into the same junction node, from the same way, whose node says "cannot go left" (flags0 128), and every one
## is a one-lane link whose lane ends on the junction node. That is a left-turn lane beside lanes that may not turn left.
## Its cars took any way: Legion's light 464:61 (106, -999), the bay 464:97 -> 464:61 beside the two-lane 464:99 ->
## 464:61 on one phase, its lane crossing the main road's left lane inside the junction (5.6 m left of it at the line,
## 2.7 m right at the node); going straight on it waited on (and was waited on by) the main road's stream, one car a
## green, and the bay's queue backed up the merge into it at 464:161 (120-130, -890 to -930): the gridlocks there.
## INFERRED (the flags' names, their pattern): such a bay's cars turn left while a left turn exists. QC_OLD_SLIP_LEFT=1:
## any way.
static var OLD_SLIP_LEFT := OS.get_environment("QC_OLD_SLIP_LEFT") == "1"
var _slip := {}              ## lane -> true: a left-turn bay (_slip_left)
var _slip_data: PopData = null
var slip_skips := 0          ## (measurement) ways on marked down for a left-turn bay's car

## True when lane l is a left-turn bay into its junction node: its start node NF_SLIP, an approach on its right (from
## within TURN_LANE_MIN of its way, its start APPROACH_SIDE m or more aside) whose start node cannot go left, and a left
## turn among `outs`.
func _slip_left(l: int, outs: Array) -> bool:
	if data != _slip_data:
		_slip.clear()
		_slip_data = data
	var c: Variant = _slip.get(l)
	if c != null:
		return bool(c)
	var out := false
	var a: int = data.lane_from[l]
	var j: int = data.lane_to[l]
	var d0 := data.lane_b[l] - data.lane_a[l]
	d0.y = 0.0
	if (data.node_flags[a] & PopData.NF_SLIP) != 0 and d0.length() > 1.0:
		d0 = d0.normalized()
		var side := d0.cross(Vector3.UP)   # (the right of the way in)
		side.y = 0.0
		side = side.normalized()
		var beside := false
		for k in data.lanes_near(data.node_pos[j], 60.0):
			if k == l or data.lane_to[k] != j or data.lane_from[k] == a:
				continue
			if (data.node_flags[data.lane_from[k]] & PopData.NF_CANNOT_GO_LEFT) == 0:
				continue
			var dk := data.lane_b[k] - data.lane_a[k]
			dk.y = 0.0
			if dk.length() < 1.0 or acos(clampf(dk.normalized().dot(d0), -1.0, 1.0)) > TURN_LANE_MIN:
				continue
			var rel := data.lane_a[k] - data.lane_a[l]
			if absf(rel.y) < 3.0 and rel.x * side.x + rel.z * side.z > APPROACH_SIDE:
				beside = true
				break
		if beside:
			for o in outs:
				if data.lane_to[o] == a:
					continue
				var d1: Vector3 = (data.lane_b[o] - data.lane_a[o]).normalized()
				var t1 := acos(clampf(d0.dot(d1), -1.0, 1.0))
				if t1 > TURN_LANE_MIN and t1 < 2.5 and d0.cross(d1).y > 0.0:
					out = true
					break
	_slip[l] = out
	return out

## (11-02 b) The score penalty (0 / 50) for the way d1 from lane l by its junctions.xml entrance's lane rules.
var tpl_lane_skips := 0
const TPL_RIGHT_MAX := 2.2   ## rad: a sharper "right" is a turn back, not the right lane's right turn
func _tpl_lane_penalty(l: int, d0: Vector3, d1: Vector3) -> float:
	var st: Array = data.stop_tpl[data.lane_from[l]]
	var e: Array = data.junc_tpl[int(st[0])]["ent"][int(st[1])]
	var bits := int(e[4])
	if bits & (PopData.JT_LEFT_AHEAD_ONLY | PopData.JT_RIGHT_RIGHT_ONLY) == 0:
		return 0.0
	var n_fwd := 0
	for o in data.lanes_out[data.lane_from[l]]:
		if data.lane_to[o] == data.lane_to[l]:
			n_fwd += 1
	if n_fwd < 2:
		return 0.0
	var turn := acos(clampf(d0.dot(d1), -1.0, 1.0))
	var k := int(data.lane_index[l])
	var right := turn >= TURN_LANE_MIN and turn < TPL_RIGHT_MAX and d0.cross(d1).y < 0.0
	if (bits & PopData.JT_LEFT_AHEAD_ONLY) and k == 0 and turn >= TURN_LANE_MIN:
		tpl_lane_skips += 1
		return 50.0
	if (bits & PopData.JT_RIGHT_RIGHT_ONLY) and k == n_fwd - 1 and not right:
		tpl_lane_skips += 1
		return 50.0
	return 0.0

## Traffic round (11-01; the headset session: "three traffic cars sitting inside each other at a stop light").
## QC_OLD_QUEUE=1: the queue and merge rules before the round (a fixed 4.5 m of bodies; no merge order; lane changes
## clear 10 m behind / 12 m ahead of the car's centre).
static var OLD_QUEUE := OS.get_environment("QC_OLD_QUEUE") == "1"
## a merge is looked for this far ahead (m along the path)
const MERGE_LOOK := 35.0
## (measurement) us spent in the round's rules: merge, box, cross, the car-ahead loop
static var rule_us := PackedInt64Array([0, 0, 0, 0, 0, 0, 0, 0, 0, 0])

## Two cars entering the same lane from different ways (junction turns from two approaches into one exit lane, a lane
## change into a lane another car comes up): the car ahead along the path only sees the other once both are on that
## lane, by then side by side. The point where this car's next lane begins (after its connector or lane-change curve)
## is checked against every moving car whose path reaches the same point: the one nearer it goes first, the other keeps
## the gap it would keep behind it on the lane (bodies + GAP). A car held at a light or a stop (not moving, no plan to)
## does not claim the merge. INFERRED: the game's drivers give way at merges; their rules are code.
func _merge_cap(ag: Agent, vt: float) -> float:
	# (the lanes' own starts differ by approach: each car's curve trims them; their ends do not. The merge is ordered
	# by the distance to the end of the lane both enter)
	_ahead_info(ag)
	# (11-02 d) and where two links' lanes join away from a junction node: Vinewood's (428, 106), connectors 6540 and
	# 6543 into one lane at 10-12 m/s, met side by side (round c's bus-and-car merge there). QC_OLD_MERGE_ANY=1: merges
	# at junctions only, as before
	if ag.junction.x == -1.0 and OLD_MERGE_ANY:
		return vt   # (merges are at junctions here: the lane changes clear their own way, _try_lane_change)
	var along := -ag.s
	var lane := -1
	var d_self := 0.0
	var seen_conn := false
	for sg in ag.segs:
		if bool(sg["connector"]):
			seen_conn = true
		elif seen_conn:
			lane = int(sg["lane"])
			d_self = along + _seg_len(sg)
			break
		along += _seg_len(sg)
		if along > MERGE_LOOK:
			break
	if lane < 0 and not OLD_MERGE_ANY:
		return _merge_node_cap(ag, vt)
	if lane < 0 or along < -1.0:
		return vt
	var mp := data.lane_b[lane]
	for o in agents:
		if o == ag or o == ag.passing or o.segs.is_empty():
			continue
		if (o.car.global_position if OLD_POS_CACHE else o.pos).distance_to(mp) > d_self + MERGE_LOOK:
			continue
		if o.v < 0.5 and o.vt < 0.5:
			continue   # (held at a light or a stop: it does not claim the merge)
		var d_o := _path_dist_to(o, lane)
		if is_inf(d_o):
			continue
		if d_o > d_self or (d_o == d_self and o.car.get_instance_id() > ag.car.get_instance_id()):
			continue   # this car goes first
		var room := d_self - d_o - (ag.front + o.rear + GAP)
		vt = _cap(ag, vt, _stop_speed(room) + (o.v * 0.8 if room > 0.0 else 0.0), "merge")
	return vt

## (traffic round 11-03 e) Merges the lane and node orders miss: two cars whose paths come together side by side at a
## shallow angle (within both half widths + MERGE_GEO_W, headings within ~37 deg) where neither path has a lane or a
## node in common within reach, neither car on the other's path yet. The car-ahead rule sees the other only once its
## body is on its own path, by then beside it: both stopped, nose to flank (Vinewood's (428, 106) bus and benson on
## connectors 6562 / 6540; Legion's (115, -791) 4183 / 4197 at 11 m/s). Ordered as _merge_cap orders: by each car's
## distance along its own path to the first pair of samples (CROSS_STEP apart) that meet; the one further back keeps
## the gap behind the other. Only cars within MERGE_GEO_LOOK m, moving (or about to), heading within 60 deg of this one.
## INFERRED: the game's drivers give way at merges. QC_OLD_MERGE_GEO=1: none.
static var OLD_MERGE_GEO := OS.get_environment("QC_OLD_MERGE_GEO") == "1"
const MERGE_GEO_LOOK := 30.0
const MERGE_GEO_W := 0.3
var merge_geo_holds := 0     ## (measurement) car-plans slowed by the geometric merge order
func _merge_geo_cap(ag: Agent, vt: float) -> float:
	var here := ag.pos
	var fa := -ag.bas.z
	var mine: Array = []
	for o in agents:
		if o == ag or o == ag.passing or o.segs.is_empty() or (o.v < 0.5 and o.vt < 0.5):
			continue
		var op := (o.car.global_position if OLD_POS_CACHE else o.pos)
		if op.distance_to(here) > MERGE_GEO_LOOK or absf(op.y - here.y) > 4.0:
			continue
		if fa.dot(-o.bas.z) < 0.5:
			continue
		# (two cars of one junction's queue: its plan orders them)
		if ag.j_q >= 0 and o.j_q == ag.j_q and ag.j_state != J_NONE and o.j_state != J_NONE:
			continue
		# (one on the other's way already, ahead or behind: the car-ahead rule's)
		if _path_hit(ag, op, MERGE_GEO_LOOK, 1.6) < INF or _path_hit(o, here, MERGE_GEO_LOOK, 1.6) < INF:
			continue
		if mine.is_empty():
			mine = _samples_of(ag)
			if mine.is_empty():
				return vt
		var theirs := _samples_of(o)
		if theirs.is_empty() or not ag.samples_box.intersects(o.samples_box):
			continue
		var w := (ag.car.hull_max.x - ag.car.hull_min.x + o.car.hull_max.x - o.car.hull_min.x) * 0.5 + MERGE_GEO_W
		var w2 := w * w
		var d_self := INF
		var d_o := INF
		for p in mine:
			var pp: Vector3 = p[0]
			for q in theirs:
				var qq: Vector3 = q[0]
				var dx := pp.x - qq.x
				var dz := pp.z - qq.z
				if dx * dx + dz * dz < w2 and absf(pp.y - qq.y) < 3.0 and (p[2] as Vector3).dot(q[2] as Vector3) > 0.8:
					d_self = float(p[1])
					d_o = float(q[1])
					break
			if d_self < INF:
				break
		if is_inf(d_self):
			continue
		if d_o > d_self or (d_o == d_self and o.car.get_instance_id() > ag.car.get_instance_id()):
			continue   # (this car goes first)
		var room := d_self - d_o - (ag.front + o.rear + GAP)
		var cap := _stop_speed(room) + (o.v * 0.8 if room > 0.0 else 0.0)
		if cap < vt:
			merge_geo_holds += 1
			vt = _cap(ag, vt, cap, "merge")
			if vt < 0.1 and ag.blocker == null:
				ag.blocker = o
	return vt

## (11-02 d) A merge made of curve pieces only (two links' merge curves meeting at a node, no lane piece between within
## MERGE_LOOK): ordered by the distance to that node, the first end node on this car's curve pieces.
func _merge_node_cap(ag: Agent, vt: float) -> float:
	var along := -ag.s
	var node := -1
	var d_self := 0.0
	for sg in ag.segs:
		along += _seg_len(sg)
		if bool(sg["connector"]) and int(sg["end_node"]) >= 0:
			node = int(sg["end_node"])
			d_self = along
			break
		if along > MERGE_LOOK:
			break
	if node < 0 or d_self < 0.0:
		return vt
	var mp := data.node_pos[node]
	for o in agents:
		if o == ag or o == ag.passing or o.segs.is_empty():
			continue
		if (o.car.global_position if OLD_POS_CACHE else o.pos).distance_to(mp) > d_self + MERGE_LOOK:
			continue
		if o.v < 0.5 and o.vt < 0.5:
			continue
		var d_o := INF
		var al := -o.s
		for sg in o.segs:
			al += _seg_len(sg)
			if int(sg["end_node"]) == node:
				d_o = al
				break
			if al > d_self + MERGE_LOOK:
				break
		if is_inf(d_o) or d_o < 0.0:
			continue
		if d_o > d_self or (d_o == d_self and o.car.get_instance_id() > ag.car.get_instance_id()):
			continue
		var room := d_self - d_o - (ag.front + o.rear + GAP)
		vt = _cap(ag, vt, _stop_speed(room) + (o.v * 0.8 if room > 0.0 else 0.0), "merge")
	return vt

## Into a junction only with room past it: a car whose way on is queued back to the junction (the car ahead on the
## exit lane slow and less than this car's length + GAP past the lane's start) waits at its line instead of stopping
## inside the junction, across the cross traffic's way (the overlap probe: a bus held on its connector at Legion Square
## for 20 s while the green cross traffic drove through it). INFERRED: the game's cars hold short of a blocked junction.
func _box_cap(ag: Agent, vt: float) -> float:
	_ahead_info(ag)
	if ag.junction.x < 0.0:
		return vt   # (no junction ahead, or already in one)
	var along := -ag.s
	var d_conn := INF   ## from the centre to the junction connector's start
	var d_exit := INF   ## to the exit lane's start
	for i in ag.segs.size():
		var sg: Dictionary = ag.segs[i]
		if bool(sg["connector"]) and is_inf(d_conn):
			if i > 0 and int(ag.segs[i - 1]["end_node"]) >= 0 and (data.node_flags[int(ag.segs[i - 1]["end_node"])] & 1):
				d_conn = along
		elif not bool(sg["connector"]) and not is_inf(d_conn):
			d_exit = along
			break
		along += _seg_len(sg)
		if along > MERGE_LOOK:
			break
	if is_inf(d_conn) or is_inf(d_exit) or d_conn - ag.front < 0.5:
		return vt   # (no junction ahead, or already in it: drive on out)
	var need := ag.front + ag.rear + GAP
	for o in agents:
		if o == ag or o.v > 3.0:
			continue
		var op := (o.car.global_position if OLD_POS_CACHE else o.pos)
		if op.distance_to(ag.pos) > d_exit + need + 15.0:
			continue
		var f := _path_hit(ag, op, d_exit + need + o.rear + 2.0, 1.8)
		if f < INF and f > d_exit - 0.5 and f - o.rear - d_exit < need:
			return _cap(ag, vt, _stop_speed(d_conn - ag.front - STOP_GAP), "box")
	return vt

## Crossing paths in a junction (the overlap probe: a car turning across the oncoming lanes and a car going straight met
## in the middle; each saw the other only once its body was on its own path, side by side by then). Two cars whose
## paths through the same junction node cross (sampled every CROSS_STEP m over CROSS_LOOK m, closer than CROSS_W, at
## an angle) settle who goes first the same way from both sides: the car turning more yields (a left turn gives way to
## the oncoming straight traffic, as the game's drivers do); else the one arriving later (time to the crossing), ties by
## instance id. The one yielding stops short of the crossing until the other has passed it. INFERRED rules (code in the
## game); the YND has no priority data.
const CROSS_LOOK := 24.0
const CROSS_STEP := 2.4
const CROSS_W := 2.6

## The junction node the path enters within CROSS_LOOK m (the end node of the lane before a connector), -1 none; and
## the largest connector turn up to it.
func _junction_ahead(ag: Agent) -> Vector2:
	var along := -ag.s
	for i in ag.segs.size():
		var sg: Dictionary = ag.segs[i]
		var en := int(sg["end_node"])
		if not bool(sg["connector"]) and en >= 0 and (data.node_flags[en] & 1) and i + 1 < ag.segs.size() \
				and bool(ag.segs[i + 1]["connector"]):
			return Vector2(en, float(ag.segs[i + 1]["turn"]))
		along += _seg_len(sg)
		if along > CROSS_LOOK:
			break
	# already on the connector: the junction behind its start
	if bool(ag.segs[0]["connector"]):
		return Vector2(-2, float(ag.segs[0]["turn"]))
	return Vector2(-1, 0.0)

## Points along the path ahead every CROSS_STEP m from the centre: [Vector3 point, distance, Vector3 direction].
func _path_samples(ag: Agent) -> Array:
	var out: Array = []
	var along := -ag.s
	var next := 0.0
	for sg in ag.segs:
		var a: Vector3 = sg["a"]
		var b: Vector3 = sg["b"]
		var L := _seg_len(sg)
		while next <= along + L and next <= CROSS_LOOK:
			if next >= along:
				var dir := (b - a) / maxf(L, 0.001)
				out.append([a.lerp(b, (next - along) / maxf(L, 0.001)), next, dir])
			next += CROSS_STEP
		along += L
		if along > CROSS_LOOK:
			break
	return out

## 11-01 evening: a car stuck 30 s in view stays until STUCK_SEEN_S (update: it is released out of view at 30 s).
const STUCK_SEEN_S := 90.0
static var OLD_STUCK := OS.get_environment("QC_OLD_STUCK") == "1"

## 11-01 evening: head-on paths through a junction. Two approaches into one node from opposite sides can share a
## corridor (the YND's one-way links meeting at Legion's (172, -818) node: the eastbound lanes at y -816 / -821 and the
## westbound ones on the same lines), and the crossing order left them out (only paths meeting at an angle, |cos| <
## 0.8): both drove in and stood nose to nose until the 30 s stuck rule took them away. Paths meeting head-on within
## HEAD_W (the bodies' widths: a normal road's opposite lanes are 3 m or more apart) are put in the same order now.
## QC_OLD_HEADON=1: as before.
const HEAD_W := 1.9
static var OLD_HEADON := OS.get_environment("QC_OLD_HEADON") == "1"

## Two path samples ([point, along, direction]) in conflict: crossing within CROSS_W, or head-on within HEAD_W.
func _conflict(p: Array, q: Array) -> bool:
	var pp: Vector3 = p[0]
	var qq: Vector3 = q[0]
	if absf(pp.y - qq.y) >= 3.0:
		return false
	var dd := Vector2(pp.x - qq.x, pp.z - qq.z).length()
	if dd >= CROSS_W:
		return false
	var dot := (p[2] as Vector3).dot(q[2] as Vector3)
	return absf(dot) < 0.8 or (dd < HEAD_W and dot < -0.8 and not OLD_HEADON)

func _cross_cap(ag: Agent, vt: float) -> float:
	_ahead_info(ag)
	var j := ag.junction
	if j.x == -1.0:
		return vt
	var mine: Array = []
	var here := ag.pos
	for o in agents:
		if o == ag or o == ag.passing or o.segs.is_empty():
			continue
		if (o.car.global_position if OLD_POS_CACHE else o.pos).distance_squared_to(here) > CROSS_LOOK * CROSS_LOOK * 2.0:
			continue
		_ahead_info(o)
		var jo := o.junction
		if jo.x == -1.0:
			continue
		if j.x >= 0.0 and jo.x >= 0.0 and j.x != jo.x:
			continue   # (both still short of different junctions)
		if mine.is_empty():
			mine = _samples_of(ag)
			if mine.is_empty():
				return vt
		var theirs := _samples_of(o)
		if not ag.samples_box.intersects(o.samples_box):
			continue
		var hit_self := INF
		var hit_o := INF
		var head := not OLD_HEADON
		for p in mine:
			var pp: Vector3 = p[0]
			for q in theirs:
				var qq: Vector3 = q[0]
				var dx := pp.x - qq.x
				var dz := pp.z - qq.z
				var d2 := dx * dx + dz * dz
				if d2 < CROSS_W * CROSS_W and absf(pp.y - qq.y) < 3.0:
					var dot := (p[2] as Vector3).dot(q[2] as Vector3)
					if absf(dot) < 0.8 or (head and dot < -0.8 and d2 < HEAD_W * HEAD_W):
						hit_self = float(p[1])
						hit_o = float(q[1])
						break
			if hit_self < INF:
				break
		if hit_self == INF:
			continue
		if not OLD_HEADON:
			# (11-01 evening) the other's side of the shared stretch: its own first sample near any of this car's.
			# The pair above is this car's first conflict and whichever of the other's samples met it first; on paths
			# sharing a stretch (head-on, or a long shallow crossing) that is the far end of the stretch for the other,
			# so each car saw itself first and neither gave way (both sides must read the same two distances)
			var first_o := INF
			for q in theirs:
				for p in mine:
					if _conflict(p, q):
						first_o = float(q[1])
						break
				if first_o < INF:
					break
			hit_o = minf(hit_o, first_o)
		# (the samples are up to AHEAD_TICKS old: less what each car has driven since)
		var now_t := Engine.get_physics_frames()
		hit_self -= ag.v * float(now_t - ag.samples_tick) / 72.0
		hit_o -= o.v * float(now_t - o.samples_tick) / 72.0
		if hit_self < -0.5:
			continue
		if hit_o < -(o.rear + ag.front * 0.0):
			continue   # (the other's middle already past the crossing by its back: it is clearing it)
		# who yields: decided the same from both sides
		var t_self := hit_self / maxf(ag.v, 1.0)
		var t_o := hit_o / maxf(o.v, 1.0)
		var o_moving := o.v > 0.5 or o.vt > 0.5
		var yield_me := false
		if absf(j.y - jo.y) > 0.3:
			yield_me = j.y > jo.y and o_moving
		else:
			yield_me = o_moving and (t_o < t_self or (t_o == t_self and o.car.get_instance_id() < ag.car.get_instance_id()))
		if not yield_me:
			continue
		var room := hit_self - ag.front - CROSS_W
		if room < -1.0:
			continue   # (already in the crossing: drive on out of it)
		vt = _cap(ag, vt, _stop_speed(room), "cross")
		if vt < 0.1 and ag.blocker == null:
			ag.blocker = o
	return vt

## ---------------------------------------------------------------------------------------------------------------
## Junctions (11-02; the 11-01 evening round left 31 cars stuck 30 s, almost all at Legion's (172, -818) hub, where the
## crossing order was decided inside the junction, by link geometry, after the cars were already nose to nose).
## Now a junction is the YND's own: a junction node (flags2 4, not a highway one), with the junction nodes linked to it
## closer than J_LINK m or lying in its junction record's box (the record's heightmap extent, the junctions sidecar:
## popexport.export_junctions), one group. Each car finds the first group on its path and its entry line there: the
## light's stop line (YND special 15) or the stop sign's (16) when they are this junction's, else where its path enters
## the box (at most J_BOX_ENTRY m before the turn starts), else where the turn starts; and its exit: where the path
## leaves the box (or the turn ends). Within its braking distance + J_ASK_M m of the line, not held by a light, a stop
## sign's wait or a car standing between it and the line, it asks the junction. It goes in (is admitted) when no car
## already admitted has a path through the junction near its own (the bodies' widths, not one following the other) that
## it has not yet cleared, no car asking before it in the junction's order conflicts, and its exit has room (the
## 11-01 box rule at the exit). Otherwise it waits with its front at the line. An admitted car keeps no junction rule
## (only the car ahead and the merge order) until its back is past the exit; a light turning red before it reaches the
## line takes it out again. The order (one plan for the whole junction, the same from every side): no light at both,
## the bigger approach first (lanes x 4 + speed class; a stop sign's approach 0); then straight on, right, left (a left
## turn gives way to the oncoming traffic); then who asked first; then the instance id. INFERRED rules (the game's are
## code; the YND has the light and stop-sign nodes, junction records and "cannot go left", no give-way data).
## QC_OLD_JUNCTIONS=1: as before (the crossing order and box rule inside the junction, no "cannot go left").
static var OLD_JUNCTIONS := OS.get_environment("QC_OLD_JUNCTIONS") == "1"
enum { J_NONE, J_ASK, J_IN }
const J_LINK := 15.0        ## m: junction nodes linked closer than this are one junction (a divided road's crossing)
const J_LOOK := 70.0        ## m: a junction's first member node is looked for this far along the path
const J_BOX_ENTRY := 12.0   ## m: no light or stop sign: the entry is where the path enters the box, at most this before the turn
## m: the exit is where the path leaves the box, at most this past the turn's end (a record's grid is a rectangle over the
## approaches too: 45 m took in the next light's queue, and a car admitted and queued there held the junction for a cycle)
const J_BOX_EXIT := 12.0
## (traffic round 11-03 h) A junction group with no record box ran to the end of the connector run through it: Legion's
## 464:161 (125, -905), where the long merge (a 30 m curve) into the left-turn bay to light 464:61 meets the southbound
## road, counted all 30 m as the junction. The southbound queue to light 464:99 stood on that curve as admitted cars "in"
## 161, and the cross way at 161 waited on them (seed 11: 2 gridlocks). Such a junction now ends J_BOX_EXIT m past its
## node, as a boxed one's exit is cut at its box (or J_BOX_EXIT past the turn): the queue past there is the exit's room
## (_j_exit_free), not the junction. INFERRED. QC_OLD_NOBOX_EXIT=1: to the end of the connector run, as before
static var OLD_NOBOX_EXIT := OS.get_environment("QC_OLD_NOBOX_EXIT") == "1"
var nobox_cuts := 0         ## (measurement) junction spans cut short for a group with no box
## (traffic round 11-03 i) A stop line far before its junction. Legion's stop sign 7909 at (132, -896): its line is 40-53 m
## before the node of the junction it was taken for (group 7872, 464:161's merge), the long merge curve 8352 / 8350 into
## the left-turn bay between; the span ran from that line through the whole curve (57.6 m). Cars that went on from the
## sign and then queued on the curve, behind the queue to the light at (109, -975), were "in" the junction, and the next
## car at the sign (and the queue behind it, back to (145, -875)) waited for them to clear it: seed 5's 5-car jam (round
## h's priority 2), and seed 23's, 11's and 37's the same (a 4-car cycle once). Where a light's or stop sign's line lies
## over LIGHT_FAR_M before the turn, the line still stops the cars (the light and stop-sign rules of _target_speed, as at
## any line) but is not the junction's entry: the junction is asked for where the path reaches it (its box, or the
## node), and the queue on the curve is a queue. INFERRED. QC_OLD_LIGHT_FAR=1: the line is the entry up to 45 m, as before
static var OLD_LIGHT_FAR := OS.get_environment("QC_OLD_LIGHT_FAR") == "1"
const LIGHT_FAR_M := 25.0
var light_far_skips := 0    ## (measurement) junction spans whose light line was too far before the turn to be the entry
const J_STEP := 2.0         ## m between the junction path's samples
const J_ASK_M := 10.0       ## m: a car asks this far (plus its braking distance) before its line
const J_GROUP_MAX := 12
const J_TURN_WAIT_S := 4.0  ## s: a turning car asking this long no longer gives way to straight-on traffic by its turn, only by who asked first (INFERRED)
var _jgrp := {}             ## node -> its group (the lowest member node), -1 none
var _jgrp_box := {}         ## group -> Rect2 in plan (x, z): the members' record boxes merged
var _jgrp_data: PopData = null
var _jq := {}               ## group -> [Agent] asking or admitted
var j_admits := 0           ## (measurement) cars admitted
var j_waits := 0            ## car-plans held at an entry
var no_left_skips := 0      ## left turns not taken for "cannot go left"

## The junction group of node n (-1: not a junction node, or a highway one).
func _jgroup(n: int) -> int:
	if data != _jgrp_data:
		_jgrp.clear()
		_jgrp_box.clear()
		_jgrp_data = data
	var c: Variant = _jgrp.get(n)
	if c != null:
		return int(c)
	if n < 0 or n >= data.node_flags.size() or (data.node_flags[n] & 1) == 0 or (data.node_flags[n] & 4) != 0:
		_jgrp[n] = -1
		return -1
	var members: Array[int] = [n]
	var seen := {n: true}
	var i := 0
	while i < members.size() and members.size() < J_GROUP_MAX:
		var m: int = members[i]
		i += 1
		var pm := data.node_pos[m]
		var bm: Rect2 = data.junc_box.get(m, Rect2())
		var r := J_LINK
		if bm.has_area():
			r = maxf(r, bm.size.length() * 0.5 + 8.0)
		for l in data.lanes_near(pm, r):
			for x in [data.lane_from[l], data.lane_to[l]]:
				if seen.has(x) or (data.node_flags[x] & 1) == 0 or (data.node_flags[x] & 4) != 0:
					continue
				var px := data.node_pos[x]
				var same := false
				if (data.lane_from[l] == m or data.lane_to[l] == m) and Vector2(px.x - pm.x, px.z - pm.z).length() < J_LINK:
					same = true   # (linked to m, close)
				elif bm.has_area() and bm.has_point(Vector2(px.x, px.z)):
					same = true   # (in m's box)
				else:
					var bx: Rect2 = data.junc_box.get(x, Rect2())
					same = bx.has_area() and bx.has_point(Vector2(pm.x, pm.z))   # (m in its box)
				if same:
					seen[x] = true
					members.append(x)
	# (a member already in a group found from another node: that group, so every car reads the same one)
	var g: int = members.min()
	for m in members:
		var gm: Variant = _jgrp.get(m)
		if gm != null and int(gm) >= 0:
			g = mini(g, int(gm))
	var box: Rect2 = _jgrp_box.get(g, Rect2())
	for m in members:
		_jgrp[m] = g
		var bm2: Rect2 = data.junc_box.get(m, Rect2())
		if bm2.has_area():
			box = bm2 if not box.has_area() else box.merge(bm2)
	if box.has_area():
		_jgrp_box[g] = box
	return g

## (11-02) A light's stop node on a two-way link (Legion's 464:466, the hub's north approach, 2 + 2 lanes) also ends the
## lanes leaving the junction the other way: those cars stopped at it for the light behind them, and the queue backed
## into the junction. The light holds a lane only when the lane runs towards its junction. QC_OLD_JUNCTIONS=1: any lane.
func _light_applies(s: int, lane: int) -> bool:
	if OLD_JUNCTIONS or lane < 0:
		return true
	var ls: Variant = data.light_of_stop.get(s)
	if ls == null:
		return true
	var j := data.node_pos[int(data.lights[int(ls[0])]["junction"])]
	var to_j := j - data.node_pos[s]
	var dir := data.lane_b[lane] - data.lane_a[lane]
	return to_j.x * dir.x + to_j.z * dir.z > 0.0

## The group whose light or stop sign node `s` is (a stop sign: -2, any junction ahead).
func _stop_group(s: int) -> int:
	var ls: Variant = data.light_of_stop.get(s)
	if ls != null:
		return _jgroup(int(data.lights[int(ls[0])]["junction"]))
	return -2 if int(data.node_special[s]) == 16 else -1

## Points along the path from d0 to d1 m (from the centre) every `step` m: [point, distance, direction].
func _path_points(ag: Agent, d0: float, d1: float, step: float) -> Array:
	var out: Array = []
	var along := -ag.s
	var next := d0
	for sg in ag.segs:
		var a: Vector3 = sg["a"]
		var b: Vector3 = sg["b"]
		var L := _seg_len(sg)
		while next <= along + L and next <= d1:
			if next >= along:
				out.append([a.lerp(b, (next - along) / maxf(L, 0.001)), next, (b - a) / maxf(L, 0.001)])
			next += step
		along += L
		if along > d1:
			break
	return out

## The first (or, from d0 on, the last before leaving) path distance in d0..d1 whose point lies in `box`; INF none.
func _path_box(ag: Agent, box: Rect2, d0: float, d1: float, last: bool) -> float:
	if not OLD_PATH_BOX:
		return _path_box_walk(ag, box, d0, d1, last)
	var found := INF
	for p in _path_points(ag, d0, d1, 1.0):
		var pp: Vector3 = p[0]
		var inside := box.has_point(Vector2(pp.x, pp.z))
		if inside:
			found = float(p[1])
			if not last:
				return found
		elif last and float(p[1]) > d0 + 0.5:
			break
	return found

## Traffic round (11-05 n): _path_box without the list of points: the same 1 m points (_path_points' own expressions)
## tested as they are made, no [point, distance, direction] array per metre (_jspan's two box scans were ~60 % of its
## time); the walk still asks _seg_len of every piece _path_points did. Identical results. QC_OLD_PATH_BOX=1: as before.
static var OLD_PATH_BOX := OS.get_environment("QC_OLD_PATH_BOX") == "1"

func _path_box_walk(ag: Agent, box: Rect2, d0: float, d1: float, last: bool) -> float:
	var found := INF
	var along := -ag.s
	var next := d0
	var done := false
	# (the path's arrays, _pc, unless OLD_PATH_CACHE)
	var off := -1 if OLD_PATH_CACHE else _pc(ag)
	var j := off - 1
	for sg in ag.segs:
		j += 1
		var L := _seg_len(sg) if off < 0 else _pc_len(ag, j)
		if not done:
			var a: Vector3 = sg["a"] if off < 0 else ag.pc_a[j]
			var b: Vector3 = sg["b"] if off < 0 else ag.pc_b[j]
			while next <= along + L and next <= d1:
				if next >= along:
					var pp := a.lerp(b, (next - along) / maxf(L, 0.001))
					if box.has_point(Vector2(pp.x, pp.z)):
						found = next
						if not last:
							done = true
							break
					elif last and next > d0 + 0.5:
						done = true
						break
				next += 1.0
		along += L
		if along > d1:
			break
	return found

## The first junction group on the path, its entry line and exit (from the centre), the light / stop node at the entry.
## Kept AHEAD_TICKS ticks (j_tick); the distances are as of j_tick.
func _jspan(ag: Agent, skip_g: int = -1) -> void:
	var tick := Engine.get_physics_frames()
	if ag.j_tick >= 0 and tick - ag.j_tick < AHEAD_TICKS and tick >= ag.j_tick:
		return
	ag.j_tick = tick
	ag.jg = -1
	ag.j_in = INF
	ag.j_out = INF
	ag.j_stop = -1
	var along := -ag.s
	var stop_d := INF
	var stop_n := -1
	var g := -1
	var conn_start := INF
	var exit_conn := INF
	var run_start := INF   ## (11-02 b) where the run of connector pieces the car is looking at began
	var node_d := INF      ## (11-03 h) where the path reaches the group's first member node
	# (11-05 n: the pieces from the path's arrays, _pc; the same walk)
	var off := -1 if OLD_PATH_CACHE else _pc(ag)
	var j := off - 1
	for sg in ag.segs:
		j += 1
		var L := _seg_len(sg) if off < 0 else _pc_len(ag, j)
		var en := int(sg["end_node"]) if off < 0 else ag.pc_en[j]
		var conn := bool(sg["connector"]) if off < 0 else ag.pc_conn[j] == 1
		if g < 0:
			if along > J_LOOK:
				return
			if not conn:
				run_start = INF
			elif is_inf(run_start):
				run_start = along
			if en >= 0:
				if not conn and (data.light_of_stop.has(en) or int(data.node_special[en]) == 16):
					stop_d = along + L + (float(sg.get("stop_past", 0.0)) if off < 0 else ag.pc_past[j])
					stop_n = en
				# (a connector piece can carry the junction: a merge's curve through it, _trim_back)
				if data.node_flags[en] & 1:
					g = _jgroup(en)
					if g >= 0 and g == skip_g:
						g = -1   # (11-05 q: the junction it is in, the next-line rule: the next one is wanted; its line is not the next's)
						stop_n = -1
					elif g >= 0:
						conn_start = along + L
						exit_conn = conn_start
						node_d = conn_start
						if conn and not OLD_JENTRY and not is_inf(run_start):
							# (11-02 b) a merge's curve carrying the junction (_trim_back): the way into it begins where the
							# curve does, not at the node. Two lanes into one link at Legion's (203, -1088): the car held
							# at the node line already stood across the other lane's curve, which was let through
							conn_start = maxf(run_start, along + L - J_BOX_ENTRY)
					elif along + L > 0.0:
						stop_n = -1   # (a junction outside the groups, a highway one: the line before it is not the next one's)
		elif conn or (en >= 0 and (data.node_flags[en] & 1) and _jgroup(en) == g):
			exit_conn = along + L   # (on to another member: still in it)
		else:
			exit_conn = along       # (the exit lane's start)
			break
		along += L
	if g < 0:
		return
	ag.jg = g
	var box: Rect2 = _jgrp_box.get(g, Rect2())
	var entry := conn_start
	var far := not OLD_LIGHT_FAR and stop_n >= 0 and conn_start - stop_d > LIGHT_FAR_M
	if far:
		light_far_skips += 1
	if stop_n >= 0 and stop_d <= conn_start + 1.0 and conn_start - stop_d < 45.0 and _stop_group(stop_n) in [g, -2] and not far:
		entry = stop_d
		ag.j_stop = stop_n
	elif box.has_area():
		entry = minf(_path_box(ag, box, conn_start - J_BOX_ENTRY, conn_start, false), conn_start)
	var out := exit_conn
	if box.has_area():
		var bl := _path_box(ag, box, exit_conn, exit_conn + J_BOX_EXIT, true)
		if bl < INF:
			out = maxf(out, bl)
	elif not OLD_NOBOX_EXIT and out > node_d + J_BOX_EXIT:
		# (11-03 h) a junction with no record box ends J_BOX_EXIT past its node, as a boxed one's exit is cut (see
		# OLD_NOBOX_EXIT)
		out = node_d + J_BOX_EXIT
		nobox_cuts += 1
	ag.j_in = entry
	ag.j_out = maxf(out, entry)
	ag.j_turn = conn_start

func _j_reset(ag: Agent) -> void:
	ag.j_state = J_NONE
	ag.jg = -1
	ag.j_tick = -1
	ag.j_pts = []
	ag.j_conf = {}

## Out of its junction's queue (asking or admitted).
func _j_leave(ag: Agent) -> void:
	if ag.j_state != J_NONE:
		var q: Variant = _jq.get(ag.j_q)
		if q != null:
			(q as Array).erase(ag)
			if (q as Array).is_empty():
				_jq.erase(ag.j_q)
	ag.j_state = J_NONE
	ag.j_q = -1
	ag.j_tick = -1
	ag.j_conf = {}
	ag.j_body = null

## Asks its junction: the path through it fixed as samples, its order keys.
func _j_ask(ag: Agent, j_in: float, j_out: float) -> void:
	ag.j_state = J_ASK
	ag.j_q = ag.jg
	if ag.j_wait_g != ag.jg:
		ag.j_wait_g = ag.jg
		ag.j_ask_t = Engine.get_physics_frames()
	ag.j_ver += 1
	ag.j_pts = _path_points(ag, j_in, maxf(j_out, j_in + 0.1), J_STEP)
	for p in ag.j_pts:
		p[1] = float(p[1]) - j_in
	ag.j_len = j_out - j_in
	ag.j_conf = {}
	ag.j_sweep = PackedFloat32Array()
	ag.j_w = ag.car.hull_max.x - ag.car.hull_min.x
	var box := Rect2()
	for i in ag.j_pts.size():
		var pp: Vector3 = ag.j_pts[i][0]
		box = Rect2(pp.x, pp.z, 0.0, 0.0) if i == 0 else box.expand(Vector2(pp.x, pp.z))
	ag.j_box = box.grow(ag.j_w * 0.5 + 1.0)
	ag.j_class = 0
	if ag.j_pts.size() >= 2:
		var d0: Vector3 = ag.j_pts[0][2]
		var d1: Vector3 = ag.j_pts[-1][2]
		if acos(clampf(d0.dot(d1), -1.0, 1.0)) > TURN_LANE_MIN:
			ag.j_class = 2 if d0.cross(d1).y > 0.0 else 1
	var lane := int(ag.segs[0]["lane"])
	ag.j_rank = 0 if (ag.j_stop >= 0 and int(data.node_special[ag.j_stop]) == 16) \
		else int(data.lane_count[lane]) * 4 + int(data.node_speed[data.lane_to[lane]])
	if not _jq.has(ag.j_q):
		_jq[ag.j_q] = []
	(_jq[ag.j_q] as Array).append(ag)

## o goes before ag (the same answer from both sides).
func _j_first(o: Agent, ag: Agent) -> bool:
	var lit_o := o.j_stop >= 0 and data.light_of_stop.has(o.j_stop)
	var lit_a := ag.j_stop >= 0 and data.light_of_stop.has(ag.j_stop)
	if not (lit_o and lit_a) and o.j_rank != ag.j_rank:
		return o.j_rank > ag.j_rank
	# (a turning car that has waited J_TURN_WAIT_S goes by its ask like the rest: a stream of straight-on traffic kept a
	# left turn at its line through the whole green, every cycle)
	var now := Engine.get_physics_frames()
	var co := 0 if now - o.j_ask_t > J_TURN_WAIT_S * 72.0 else o.j_class
	var ca := 0 if now - ag.j_ask_t > J_TURN_WAIT_S * 72.0 else ag.j_class
	if co != ca:
		return co < ca
	if o.j_ask_t != ag.j_ask_t:
		return o.j_ask_t < ag.j_ask_t
	return o.get_instance_id() < ag.get_instance_id()

## How far along o's junction path (from its entry) o is in ag's way: the last of o's samples near one of ag's (within
## the bodies' half widths + 0.4 m, at the same level, not the same way), -1 none. Cached per pair and ask.
func _j_conf(ag: Agent, o: Agent) -> float:
	var c: Variant = ag.j_conf.get(o)
	if c != null and int(c[0]) == o.j_ver:
		return float(c[1])
	var last := -1.0
	if ag.j_box.intersects(o.j_box) and not ag.j_pts.is_empty() and not o.j_pts.is_empty():
		# (the bodies' half widths, and a long body's corners off its curve: a bus turning sweeps ~1 m wider)
		var w := (ag.j_w + o.j_w) * 0.5 + 0.6 + 0.1 * maxf(ag.front + ag.rear, o.front + o.rear)
		var w2 := w * w
		# (one lane: the same entry point and way, the one behind follows the other: no conflict)
		var p0: Vector3 = ag.j_pts[0][0]
		var q0: Vector3 = o.j_pts[0][0]
		var same_lane := Vector2(p0.x - q0.x, p0.z - q0.z).length() < 1.5 \
			and (ag.j_pts[0][2] as Vector3).dot(o.j_pts[0][2] as Vector3) > 0.95
		var merge_at := INF
		# (11-02 c) the bodies' sweep off their paths on the curves (_j_sweeps) in place of a tenth of the longer body: a
		# bus's corner swung 1.4 m outside a 12 m arc, over a car admitted before it and standing past the crossing
		# point (downtown's (-220, -681))
		var sw_a := PackedFloat32Array()
		var sw_o := PackedFloat32Array()
		var w0 := w
		if not OLD_BODY:
			if ag.j_sweep.size() != ag.j_pts.size():
				ag.j_sweep = _j_sweeps(ag)
			if o.j_sweep.size() != o.j_pts.size():
				o.j_sweep = _j_sweeps(o)
			sw_a = ag.j_sweep
			sw_o = o.j_sweep
			w0 = (ag.j_w + o.j_w) * 0.5 + 0.6
			var sw_max := 0.0
			for x in sw_a:
				sw_max = maxf(sw_max, x)
			for x in sw_o:
				sw_max = maxf(sw_max, x)
			w2 = maxf(w, w0 + sw_max) * maxf(w, w0 + sw_max)
		if not same_lane:
			for qi in o.j_pts.size():
				var q: Array = o.j_pts[qi]
				var qq: Vector3 = q[0]
				var qd: Vector3 = q[2]
				for pk in ag.j_pts.size():
					var p: Array = ag.j_pts[pk]
					var pp: Vector3 = p[0]
					var dx := pp.x - qq.x
					var dz := pp.z - qq.z
					var lim2 := w2
					if not OLD_BODY:
						# (11-03 e) the swing in place of the tenth of the longer body, as round c meant: the max with it
						# kept 1.2 m more round every bus on the straight parts of its way too (QC_OLD_CONF_W=1)
						var lm := w0 + maxf(sw_a[pk], sw_o[qi]) if not OLD_CONF_W else maxf(w0 + maxf(sw_a[pk], sw_o[qi]), w)
						lim2 = lm * lm
					if not OLD_HEADPAR and (p[2] as Vector3).dot(qd) < -0.8:
						# (11-02 d) two ways running past each other in opposite directions: the bodies' half widths + 0.6 m
						# and their swing there, not the tenth of the longer body (a turning body's corners). Vinewood's
						# (374, 174): a bus standing in its queue on the one-lane link 222 -> 213 held the northbound lane
						# 4.4 m away for good, and the two junctions' queues locked each other (a gridlock cycle)
						var lh := (ag.j_w + o.j_w) * 0.5 + 0.6
						if not OLD_BODY:
							lh += maxf(sw_a[pk], sw_o[qi])
						lim2 = lh * lh
					if dx * dx + dz * dz < lim2 and absf(pp.y - qq.y) < 3.0:
						if (p[2] as Vector3).dot(qd) < 0.8:
							last = float(q[1])
						elif is_inf(merge_at):
							merge_at = float(q[1])   # (two ways into one lane: the first shared point)
						break
		if merge_at < INF:
			# (a merge: clear once the other is a gap past the point where the ways join; the merge order and the car
			# ahead keep the gap from there)
			last = maxf(last, merge_at + ag.front + GAP)
	ag.j_conf[o] = [o.j_ver, last]
	return last

## (traffic round 11-02 c) body-corner and standing-body checks. Off by default for a while (lead 11-02: they gridlocked
## 2 of 8 runs behind short greens); on again from round 11-02 d, whose exit, gap and commit rules keep the boxes clear.
## QC_OLD_BODY=1: none of them
static var OLD_BODY := OS.get_environment("QC_OLD_BODY") == "1"
## (11-03 e) QC_OLD_CONF_W=1: _j_conf keeps the tenth-of-body margin as the least, with the body rules on
static var OLD_CONF_W := OS.get_environment("QC_OLD_CONF_W") == "1"
## (11-03 f) QC_OLD_BODY_ANTI=1: _j_body_hit leaves out bodies facing against the junction way, as before
static var OLD_BODY_ANTI := OS.get_environment("QC_OLD_BODY_ANTI") == "1"
var j_body_holds := 0       ## (measurement) asks held by a standing body in the sweep
var sweep_holds := 0        ## (measurement) car-plans of long bodies held by their turn's sweep
const SWEEP_LOOK := 6.0
const SWEEP_MIN := 0.6      ## m: a swing under this (a car's on a city turn, ~0.3 m) is inside the rules' margins
const CORNER_GAP := 1.0     ## m kept to a body's corner the middle points missed (the queue gap is to the middle's)     ## m of path a long body's footprint is stepped along on a turn

## The sweep of ag's body off its junction path, per sample: on a curve of radius r a body reaching L past its centre
## swings sqrt(r^2 + L^2) - r outside it (a bus, L ~6 m, on a 12 m arc: 1.4 m; its corner went over the bonnet of a car
## standing at its line, Legion's (115, -987), downtown's (-219, -681)).
func _j_sweeps(ag: Agent) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	var n := ag.j_pts.size()
	out.resize(n)
	var reach := maxf(ag.front, ag.rear)
	for i in n:
		var a: Vector3 = ag.j_pts[maxi(i - 1, 0)][2]
		var b: Vector3 = ag.j_pts[mini(i + 1, n - 1)][2]
		var k := absf(Vector2(a.x, a.z).angle_to(Vector2(b.x, b.z))) / (J_STEP * float(mini(i + 1, n - 1) - maxi(i - 1, 0)) + 0.001)
		var r := 1.0 / maxf(k, 0.001)
		out[i] = clampf(sqrt(r * r + reach * reach) - r, 0.0, 2.5) if r < 60.0 else 0.0
		if out[i] < SWEEP_MIN:
			out[i] = 0.0
	if not OLD_BODY_SWEEP:
		_j_sweeps_body(ag, out)
	return out

## (traffic round 11-03 i) The junction rules' sweep from the body's stepped footprint, as the turn guard steps it
## (_sweep_hit: the heading as _place sets it, eased by distance and held within SIDE_MAX_DEG of the way it moves). The
## radius model above puts the front's swing round the curve's own samples; a long body's tail swings out as it pivots
## into a tight turn, round the samples *before* the turn, which it never saw. Downtown's (-129, -700), 20 cars seed 5:
## a bus turning 2.09 rad out of 7998 swung its back over the line of 7997 beside it, where a mule (asking after it) had
## stopped at its line: the turn guard held the bus for the mule, the mule's car-ahead rule held it for the bus's tail
## (a 2-car deadlock; without the guard, a contact). Each footprint corner, stepped SWEEP_STEP m along the junction path
## (straight on before its first sample and past its last), counts at the sample nearest it: its distance from that
## sample less the body's half width, so that sample's circle (the rules test bodies within half widths + sweep of a
## sample) reaches the corner. The larger of the two models is kept. QC_OLD_BODY_SWEEP=1: the radius model alone
static var OLD_BODY_SWEEP := OS.get_environment("QC_OLD_BODY_SWEEP") == "1"
const BODY_SWEEP_MAX := 4.0   ## m: the most a sample's sweep is grown by the footprint (a bus's tail on a hairpin)

func _j_sweeps_body(ag: Agent, out: PackedFloat32Array) -> void:
	var n := ag.j_pts.size()
	if n < 2:
		return
	# (only a way that turns: its directions over KINK_MAX apart somewhere)
	var turns := false
	var d_first: Vector3 = ag.j_pts[0][2]
	for i in n:
		var di: Vector3 = ag.j_pts[i][2]
		if absf(Vector2(d_first.x, d_first.z).angle_to(Vector2(di.x, di.z))) > KINK_MAX:
			turns = true
			break
	if not turns:
		return
	var pos := PackedVector2Array()
	var dist := PackedFloat32Array()
	for i in n:
		var pp: Vector3 = ag.j_pts[i][0]
		pos.append(Vector2(pp.x, pp.z))
		dist.append(float(ag.j_pts[i][1]))
	var dl: Vector3 = ag.j_pts[-1][2]
	var d0v := Vector2(d_first.x, d_first.z).normalized()
	var dlv := Vector2(dl.x, dl.z).normalized()
	var last := dist[n - 1]
	var hw := clampf(ag.wb * 0.5, 0.8, 2.0)
	var reach := maxf(ag.front, ag.rear)
	var half := ag.j_w * 0.5
	var mn := ag.car.hull_min
	var mx := ag.car.hull_max
	var corners := [Vector2(mn.x, mn.z), Vector2(mx.x, mn.z), Vector2(mx.x, mx.z), Vector2(mn.x, mx.z)]
	var k := 1.0 - exp(-SWEEP_STEP / YAW_DIST_M)
	var lim := deg_to_rad(SIDE_MAX_DEG)
	var d := -(reach + hw)
	var yaw := atan2(-d0v.x, -d0v.y)
	var seg := 0
	while d <= last + reach:
		var p := _jp_at(pos, dist, d0v, dlv, d)
		var fr := _jp_at(pos, dist, d0v, dlv, d + hw) - _jp_at(pos, dist, d0v, dlv, d - hw)
		var mv := _jp_at(pos, dist, d0v, dlv, d + 0.25) - _jp_at(pos, dist, d0v, dlv, d - 0.25)
		var mv_yaw := atan2(-mv.x, -mv.y)
		var path_yaw := atan2(-fr.x, -fr.y) if fr.length() > 0.05 else mv_yaw
		yaw += angle_difference(yaw, path_yaw) * k
		var off := angle_difference(mv_yaw, yaw)
		if absf(off) > lim and absf(off) < REVERSE_OFF:
			yaw = mv_yaw + clampf(off, -lim, lim)
		var f := Vector2(-sin(yaw), -cos(yaw))
		var r := Vector2(-f.y, f.x)
		while seg < n - 1 and dist[seg + 1] <= d:
			seg += 1
		for c in corners:
			var cc: Vector2 = p + r * c.x - f * c.y
			# (the nearest sample, round the body's place on the path)
			var best := -1
			var bd := INF
			for j in range(maxi(seg - 5, 0), mini(seg + 6, n)):
				var dd := cc.distance_squared_to(pos[j])
				if dd < bd:
					bd = dd
					best = j
			if best == 0 and (cc - pos[0]).dot(d0v) < -J_STEP * 0.5:
				continue   # (behind the way's start: the approach lane, the car-ahead rule's)
			if best == n - 1 and (cc - pos[n - 1]).dot(dlv) > J_STEP * 0.5:
				continue   # (past its end: the exit lane's)
			var e := minf(sqrt(bd) - half, BODY_SWEEP_MAX)
			if e >= SWEEP_MIN and e > out[best]:
				out[best] = e
		d += SWEEP_STEP

## A point on a junction way's samples at distance `d` from its entry (straight on before the first and past the last).
static func _jp_at(pos: PackedVector2Array, dist: PackedFloat32Array, d0v: Vector2, dlv: Vector2, d: float) -> Vector2:
	var n := pos.size()
	if d <= dist[0]:
		return pos[0] + d0v * (d - dist[0])
	if d >= dist[n - 1]:
		return pos[n - 1] + dlv * (d - dist[n - 1])
	var i := clampi(int((d - dist[0]) / J_STEP), 0, n - 2)
	while i > 0 and dist[i] > d:
		i -= 1
	while i < n - 2 and dist[i + 1] < d:
		i += 1
	var t := (d - dist[i]) / maxf(dist[i + 1] - dist[i], 0.001)
	return pos[i].lerp(pos[i + 1], t)

## (traffic round 11-03 i) The standing-body check at the ask, for a long body's side swing. Downtown's (-129, -700), 40
## cars seed 5 (once #1 was in): a bus asking at the turn's start in 7997 (past its light, at 1.8 m/s) was let wait for a
## bus admitted after it from 7998 beside it, whose 2.09 rad turn swung its tail over the first bus's front: a contact,
## then the turn guard and the first bus's car-ahead rule waited on each other (a deadlock). Two cases the check missed:
## a car still rolling up to its line (it counted standing cars only), and a body alongside the way (it counted only
## those lying across it or, 11-03 f, facing against it). Now an asking car of the same junction at BODY_ASK_V m/s or
## less counts with its body grown by its stopping distance, and a body alongside the way counts where it lies beyond
## both half widths and only the long body's sweep reaches it (a car on the way itself stays the car-ahead rule's).
## The gap check against traffic outside the junction (_j_gap_hit) adds the sweep too: the second bus there came up
## 7997 at 7.3 m/s through the junction before (in its queue, not this one's) as the turning bus was admitted, 3.7 m
## beside its way (both half widths + 0.6 m: 3.1 m), and could not stop short of the swing.
## The one found is the asking car's j_body: it does not wait for the asking car in the order (11-02 c), so it goes
## first. QC_OLD_BODY_SIDE=1: standing cars across or against the way only, as before
static var OLD_BODY_SIDE := OS.get_environment("QC_OLD_BODY_SIDE") == "1"
const BODY_ASK_V := 3.0

## A car standing (not admitted to this junction) whose body ag's junction path would sweep: its body's middle points
## within both half widths + the sweep + 0.2 m of a sample, and lying across the path (one running along it is the
## car-ahead rule's and the exit's). null: none.
func _j_body_hit(ag: Agent) -> Agent:
	if ag.j_pts.is_empty():
		return null
	if ag.j_sweep.size() != ag.j_pts.size():
		ag.j_sweep = _j_sweeps(ag)
	var hw_a := ag.j_w * 0.5 + 0.2
	for o in agents:
		if o == ag or o == ag.passing or (o.j_state == J_IN and o.j_q == ag.j_q):
			continue
		# (11-03 i) and a car asking at this junction that is coming to stand at its line (BODY_ASK_V m/s or less): its
		# body where it will stand (its stopping distance on). See OLD_BODY_SIDE
		var to_stop := 0.0
		if o.v > 0.5:
			if OLD_BODY_SIDE or o.v > BODY_ASK_V or o.j_state != J_ASK or o.j_q != ag.j_q:
				continue
			to_stop = o.v * o.v / (2.0 * DECEL * 0.7)
		var op := (o.car.global_position if OLD_POS_CACHE else o.pos)
		var ol := o.front + o.rear + to_stop
		if not ag.j_box.grow(ol + 3.0).has_point(Vector2(op.x, op.z)):
			continue
		var of := -o.bas.z
		of.y = 0.0
		of = of.normalized()
		var ow := (o.car.hull_max.x - o.car.hull_min.x) * 0.5
		var nb := clampi(int(ceil(ol / 2.0)), 1, 7)
		for kb in nb + 1:
			var bp := op + of * lerpf(-o.rear + ow * 0.5, o.front + to_stop - ow * 0.5, float(kb) / float(nb))
			for i in ag.j_pts.size():
				var pp: Vector3 = ag.j_pts[i][0]
				var lim := hw_a + ow + ag.j_sweep[i]
				var dx := pp.x - bp.x
				var dz := pp.z - bp.z
				if dx * dx + dz * dz < lim * lim and absf(pp.y - bp.y) < 3.0:
					var pd: Vector3 = ag.j_pts[i][2]
					# (11-03 f) and one facing against the way where the long body swings (its sweep there): a bus turning
					# 1.87 rad at Vinewood's (193, 202) swung its front over a bus standing at the next approach's line,
					# which faces the turn's end; no rule saw it (the car-ahead rule's are along the path). QC_OLD_BODY_ANTI=1
					var anti := not OLD_BODY_ANTI and pd.dot(of) < -0.9 and ag.j_sweep[i] > 0.0
					# (11-03 i) and one alongside the way, beyond both half widths, that only the long body's swing reaches
					# (a tail swinging out into the next lane as the body pivots into its turn). See OLD_BODY_SIDE
					var side := not OLD_BODY_SIDE and ag.j_sweep[i] > 0.0 and dx * dx + dz * dz > (hw_a + ow) * (hw_a + ow)
					if absf(pd.dot(of)) < 0.9 or anti or side:
						j_body_holds += 1
						return o
	return null

## Room past the exit (the 11-01 box rule, at the junction's exit): no slow car within this car's length + GAP of it.
func _j_exit_room(ag: Agent, j_out: float) -> bool:
	var need := ag.front + ag.rear + GAP
	var here := ag.pos
	for o in agents:
		if o == ag or o.v > 3.0 or o == ag.passing:
			continue
		var op := o.pos
		if op.distance_to(here) > j_out + need + 15.0:
			continue
		var f := _path_hit(ag, op, j_out + need + o.rear + 2.0, 1.8)
		if f < INF and f > j_out - 0.5 and f - o.rear - j_out < need:
			ag.blocker = o
			return false
	return true

## (traffic round 11-02 d) "Don't block the box". The 11-02 exit rule saw only cars already slow past the exit, and each
## asking car counted the same free space: two or three cars were admitted into room for one, and a queue moving up to
## the next light (still over 3 m/s, about to stop) was no obstacle. The last one in stopped inside the junction, the
## cross street waited on it, and where two junctions are close (Vinewood's (370, 160) and (376, 167); downtown's
## (-230, -676) and (-257, -667)) each one's queue stood in the other's box until the 30 s rule. Now the room past the
## exit is:
## * less the bodies (+ GAP) of the cars already admitted to the same exit and not yet past it (they will stand there);
## * up to any car that is slow (<= 3 m/s) or about to stop (its plan's target under 1 m/s), not only slow ones;
## * and a light whose stop line lies between the entry and the exit + this car's length holds it while it is red or
##   amber (a junction whose exit runs straight into the next light's line, closer than a body: the car would stop at
##   that line with its back in this junction).
## An admitted car whose front has not reached its line yet checks again each plan and, while it can still stop at the
## line, gives its place up when the room has gone (as a light turning amber takes it out). INFERRED: the game's drivers
## hold short of a junction they could not clear; the rules are code. QC_OLD_EXIT=1: the 11-02 rule alone.
static var OLD_EXIT := OS.get_environment("QC_OLD_EXIT") == "1"
## (11-02 d) QC_OLD_QUEUE_RED=1: the exit's room does not count the queue forming at a red light past it
static var OLD_QUEUE_RED := OS.get_environment("QC_OLD_QUEUE_RED") == "1"
static var OLD_SWEEP_IN := OS.get_environment("QC_OLD_SWEEP_IN") == "1"
static var OLD_BEHIND := OS.get_environment("QC_OLD_BEHIND") == "1"
## (11-03 g) QC_OLD_BEHIND_LOOK=1: the car-behind check at a junction ask looks 30 m along the other car's path
static var OLD_BEHIND_LOOK := OS.get_environment("QC_OLD_BEHIND_LOOK") == "1"
static var OLD_MERGE_ANY := OS.get_environment("QC_OLD_MERGE_ANY") == "1"
const QUEUE_RED_LOOK := 40.0   ## m past the exit + a body a red light's queue is counted for
## (traffic round 11-03 h) A slow queue past the exit. The exit's room left out every car over 3 m/s still planning to
## move on; a stop-and-go queue creeping at 3-6 m/s behind the car ahead was free room. Vinewood's (366, 143): the
## westbound queue out of 528:193 along 6604 -> 6694 crept and stood in turn; buses were admitted into 4582 behind its
## creeping tail, stood in the box when it stopped, and the southbound turn at (366, 162) waited on them (seed 5: 3
## gridlocks). A car following the car ahead (its plan's reason car_ahead) at SLOW_QUEUE_V or less now counts as a
## queue. INFERRED. QC_OLD_SLOW_QUEUE=1: over 3 m/s is free room, as before
static var OLD_SLOW_QUEUE := OS.get_environment("QC_OLD_SLOW_QUEUE") == "1"
const SLOW_QUEUE_V := 6.0
## (traffic round 11-04 j) A car ahead being stopped at a line. Two junctions back to back: Legion's light 7897 group
## and the merge 7931 at (151, -893) on 8445, downtown's (-221, -673) and Legion's (279, -913) 8389 beyond 8360's exit.
## The car ahead, past this junction's exit, was rolling up to the next junction's line (or a light's) at 4-9 m/s
## under that line's stop curve, held there for its own exit's room: free room by the speed rules above, so a car was
## let in behind it and stood in this box when it stopped (seed 23 / 37: the 8445 boxes). A car whose plan is held at
## a line (its reason light, box, junction or stop sign) is now an obstacle whatever its speed: it will stand there.
## INFERRED. QC_OLD_HELD_AHEAD=1: by its speed alone, as before
static var OLD_HELD_AHEAD := OS.get_environment("QC_OLD_HELD_AHEAD") == "1"
const HELD_REASONS := ["light", "box", "junction", "stop_sign"]
## (traffic round 11-04 j) The red light past the path's end. A car plans its path ~60 m ahead (_extend); the red light's
## queue past a junction's exit was looked for on that path only. Where the junction is long or the next light far,
## the light lay past the path's end and the queue forming at it was free room: Legion's 7931 (the light 7897 at
## (147, -917) through the merge at (151, -896), a 46.6 m span), whose exit runs ~20 m into the queue to the light at
## (172, -848): a bus asking at its line (that light 74 m on, the path 60 m) went in behind the queue rolling up to it
## and stood with its back in the span (seed 37: 2 gridlocks, 3 boxes blocked); Little Seoul's 4279, the eastbound
## queue to the light at (-559, -961), 67 m past the exit (round i's 2 gridlock entries). With no light on the path
## within the look, the path's last lane is walked on (the straightest way out of each node, never through another
## junction) up to the look; a red or amber light found there is the queue's line, and the cars on the walked lanes
## count as on the path. INFERRED: the game's drivers see the queue ahead. QC_OLD_RED_BEYOND=1: the path only, as before
static var OLD_RED_BEYOND := OS.get_environment("QC_OLD_RED_BEYOND") == "1"
var red_beyond_holds := 0   ## (measurement) exit checks whose red light was found past the path's end
func _red_beyond(ag: Agent, path_end: float, max_d: float) -> Dictionary:
	var last: Dictionary = ag.segs[-1]
	if bool(last["connector"]):
		return {}
	var l := int(last["lane"])
	var d := path_end
	if int(last["end_node"]) < 0:
		d += (last["b"] as Vector3).distance_to(data.lane_b[l])
	var lanes := {}
	for _i in 12:
		if d > max_d:
			return {}
		var node := data.lane_to[l]
		if data.light_of_stop.has(node) and _light_applies(node, l):
			var st := lights.stop_state(node)
			if st == TrafficLights.STOP or st == TrafficLights.AMBER_LIGHT:
				return {"d": d, "lanes": lanes}
			return {}
		var dl := data.lane_b[l] - data.lane_a[l]
		var best := -1
		var bd := -INF
		var n_out := 0
		for o in data.lanes_out[node]:
			var oi := int(o)
			if data.lane_to[oi] == data.lane_from[l]:
				continue
			n_out += 1
			var od := data.lane_b[oi] - data.lane_a[oi]
			var c := Vector2(dl.x, dl.z).normalized().dot(Vector2(od.x, od.z).normalized())
			if c > bd:
				bd = c
				best = oi
		# (never through a junction where the car could turn: a merge's node, one way on, is walked through)
		if best < 0 or bd < 0.5 or ((data.node_flags[node] & 1) != 0 and n_out > 1):
			return {}
		lanes[best] = d
		d += data.lane_length(best)
		l = best
	return {}

## (traffic round 11-04 k) A body standing over the path past the exit, its centre off it. The exit's room found a car
## by its centre (within 1.8 m of the path). Legion's long merge, seed 5: the one-lane left-turn bay to the light at
## (109, -975) leaves the two-lane road at (118, -944) and runs beside its inner lane, 1-4 m from it, for ~20 m. With the
## bay's queue full back to its mouth, a mule stood in it with its tail over the inner lane and its centre ~3.8 m off it;
## the through cars' car-ahead rule (the body's corners) stopped behind it, but the exit check for 7872 behind them did
## not see it: an asea was let in with room for one more car and stood with its back 4 m in the span, and the merge's
## other way waited on it (3 gridlock entries, 4 boxes). A standing or queued car whose hull corner lies within this
## car's half width + 0.1 m of the path past the exit now counts as an obstacle there, its back at that corner.
## INFERRED: the game's drivers see a car standing across their way. QC_OLD_EXIT_BODY=1: by the centre only, as before
static var OLD_EXIT_BODY := OS.get_environment("QC_OLD_EXIT_BODY") == "1"
var exit_body_holds := 0    ## (measurement) exit checks held by a body over the path whose centre is off it
## The least distance along ag's path (within `look`) at which a hull corner of o lies within ag's half width + 0.1 m of
## it; INF none.
func _body_on_path(ag: Agent, o: Agent, look: float) -> float:
	var op := o.pos
	var oc := o.bas.z
	oc.y = 0.0
	if oc.length() < 0.01:
		return INF
	oc = oc.normalized()
	var ow := (o.car.hull_max.x - o.car.hull_min.x) * 0.5
	var orr := Vector3(-oc.z, 0.0, oc.x) * ow
	var hw := (ag.car.hull_max.x - ag.car.hull_min.x) * 0.5 + 0.1
	var best := INF
	for pc in [op + oc * o.rear + orr, op + oc * o.rear - orr, op - oc * o.front + orr, op - oc * o.front - orr]:
		best = minf(best, _path_hit(ag, pc, look, hw))
	return best

## (traffic round 11-04 l) Back-to-back junctions: the queue to a red light past the next junction(s). The exit's room
## saw a red light's queue only up to the first light on the path (red or green) within ~40 m past the exit, on a path
## planned ~60 m ahead, and the walk past the path's end stops at the first junction with more than one way on. Where
## junctions follow each other closely the queue to a red light further on stands through them: Legion's light 7870
## (its 31.5-47 m span) -> 7826 (its entry at 7870's exit) -> 7789 (6 m on) -> the light at (221, -1018), red for 45 s; the
## light 7870 -> 7905 (25 m past the exit) -> the light at (282, -874), red for 43 s at the ask; Little Seoul's 4279 ->
## the green light 4276 -> the light at (-559, -961). A car let in on its green behind cars still rolling up to that
## queue stood in 7870 / 4279 behind a car held at the next junction's line (10 of round k's 11 boxes). The red light
## was already red at the ask in every case looked at: it lay past the next junction, out of sight of the rule. Now,
## asking, the car plans its path CHAIN_LOOK m past its exit's room (its own way on, the way it will take) and looks for
## the first red or amber light on it, past green lights and junctions. Where other junctions' spans lie between the
## exit and that light, the queue to it is laid out from its line back: every car on the path that heads for that light
## (its body + GAP), then the cars admitted with this one to the same exit, then this car; a car that would stand in
## another junction's span stops at that junction's line instead (it would not be let in: "don't block the box"), so
## the span is no queue room; and this car's own slot may be at such a line only CHAIN_STOP_M past its body beyond the
## exit (closer, it comes out of its turn too fast to stop there). The room is checked by the sum too: the length between
## the exit and the line less the spans and the queued bodies. A car held at a line (light, box, junction, stop sign)
## before the red light is the queue's head instead. With no slot past its exit it is not let in. GTA V's own data does
## treat two junction nodes 18.7-30 m apart as one junction (three of junctions.xml's 150 templates carry two junction nodes and
## one plan); the YND has no keep-clear or linked-junction flag. The rule here is INFERRED from that and from the game's
## drivers holding short of a junction they could not clear. QC_OLD_CHAIN=1: as before
static var OLD_CHAIN := OS.get_environment("QC_OLD_CHAIN") == "1"
const CHAIN_LOOK := 80.0   ## m past the exit + this car's room the path is planned and the red light looked for
const CHAIN_STOP_M := 5.0   ## m: a car's own slot at another junction's line needs this much more than its body past its exit (a stop from REACH_V at 0.7 DECEL)
var chain_holds := 0        ## (measurement) exit checks with no slot in the queue laid out through the next junctions
var chain_checks := 0       ## (measurement) exit checks with another junction's span before a red light
var chain_hold_at := {}     ## (measurement, 11-05 m) chain holds by the asking car's place (GTA x, y to 10 m)


## The spans [in, out] (from the centre) of the junction groups other than ag's own on its path from `from_d` to `to_d`,
## as _jspan makes its group's span.
func _chain_spans(ag: Agent, from_d: float, to_d: float) -> Array:
	var spans: Array = []
	var along := -ag.s
	var g := -1
	var run_start := INF
	var stop_d := INF
	var entry := 0.0
	var exit_conn := 0.0
	var node_d := 0.0
	var node_st := 0.0
	for sg in ag.segs:
		if along > to_d:
			break
		var L := _seg_len(sg)
		var en := int(sg["end_node"])
		var conn := bool(sg["connector"])
		if g >= 0:
			if conn or (en >= 0 and (data.node_flags[en] & 1) and _jgroup(en) == g):
				exit_conn = along + L
				along += L
				continue
			exit_conn = along
			spans.append([entry, _chain_out(ag, g, exit_conn, node_d), node_d, node_st])
			g = -1
			stop_d = INF
		if not conn:
			run_start = INF
		elif is_inf(run_start):
			run_start = along
		if en >= 0:
			if not conn and (data.light_of_stop.has(en) or int(data.node_special[en]) == 16):
				stop_d = along + L + float(sg.get("stop_past", 0.0))
			if data.node_flags[en] & 1:
				var g2 := _jgroup(en)
				if g2 >= 0 and g2 != ag.jg and along + L > from_d:
					g = g2
					node_d = along + L
					node_st = along
					exit_conn = node_d
					entry = node_d
					if conn and not is_inf(run_start):
						entry = maxf(run_start, node_d - J_BOX_ENTRY)
					var box: Rect2 = _jgrp_box.get(g, Rect2())
					if stop_d <= node_d + 1.0 and node_d - stop_d < LIGHT_FAR_M:
						entry = stop_d
					elif box.has_area():
						entry = minf(_path_box(ag, box, node_d - J_BOX_ENTRY, node_d, false), entry)
		along += L
	if g >= 0:
		spans.append([entry, _chain_out(ag, g, exit_conn, node_d), node_d, node_st])
	return spans

## (traffic round 11-05 m) The chain rule's walk, kept between asks. Round l's rule walked the whole ~100-130 m path at
## every ask (10 Hz a car near a junction): its length, every light on it, every junction group's span (with 1 m path
## samples against each group's box), and two passes over the cars near it; the junction plan went from 0.57-0.61 to
## 0.70-1.10 ms a tick at 40 cars. The path's lights and spans do not change while the path does not: they are kept from
## the start of segs[0] and remade only when the path changes (a piece driven off, added or replaced, or another
## junction group taken). The lights' states are read at each ask. QC_OLD_CHAIN_WALK=1: walked at every ask, as before
static var OLD_CHAIN_WALK := OS.get_environment("QC_OLD_CHAIN_WALK") == "1"
var chain_walks := 0        ## (measurement) chain walks made (the rest of the asks used the kept one)

## Drive round 2 (user OK 11-08; the drive perf round's proposal 2): the chain rule's walk extended a 60 m path to its look
## (j_out + room + CHAIN_LOOK, 100-150 m) in one go at the junction approach: 16-59 pieces, ~5 ms on the headset in one frame.
## Now the paths of the cars within RULES_RANGE are kept planned CHAIN_PRE_M ahead, a way on at a time, CHAIN_EXT_SLOTS cars
## a frame (_drive), so the walk finds its look planned (a car with a path made anew, a spawn or a lane change, still has it
## extended at once). The rule sees the same look; the routes' random draws come in another order. (Extending only part
## of the look at the walk and the rest a way a frame made the rule look short: test_traffic_overlap seeds 5 / 23, 3 / 5
## overlaps, 1 deadlock, 2 released stuck against 0 / 1, 0, 0.) QC_OLD_CHAIN_EXT=1: as before.
static var OLD_CHAIN_EXT := OS.get_environment("QC_OLD_CHAIN_EXT") == "1"
const CHAIN_PRE_M := 155.0
const CHAIN_EXT_SLOTS := 2
var _ext_slots := CHAIN_EXT_SLOTS

func _chain_walk(ag: Agent, look: float) -> void:
	var n := ag.segs.size()
	var k := ag.chain_key
	if k.size() == 5 and int(k[1]) == n and is_same(k[0], ag.segs[0]) and is_same(k[2], ag.segs[n / 2]) \
			and is_same(k[3], ag.segs[-1]) and int(k[4]) == ag.jg \
			and (ag.chain_len - ag.s >= look or ag.chain_look - ag.s >= look - 1.0):
		return   # (the same path, long enough, or made for this look and not extendable further then)
	var plan := -ag.s
	for sg in ag.segs:
		plan += _seg_len(sg)
	if plan < look:
		_extend(ag, look)
	chain_walks += 1
	var al := 0.0
	ag.chain_lights = []
	for sg in ag.segs:
		var L := _seg_len(sg)
		var en := int(sg["end_node"])
		if en >= 0 and not bool(sg["connector"]) and data.light_of_stop.has(en):
			ag.chain_lights.append([al + L + float(sg.get("stop_past", 0.0)), en, int(sg["lane"]), al, _light_applies(en, int(sg["lane"]))])
		al += L
	ag.chain_len = al
	ag.chain_look = look + ag.s
	ag.chain_spans = _chain_spans(ag, -INF, INF)
	for sp in ag.chain_spans:
		for i in 4:
			sp[i] = float(sp[i]) + ag.s
	n = ag.segs.size()
	ag.chain_key = [ag.segs[0], n, ag.segs[n / 2], ag.segs[-1], ag.jg]

func _chain_out(ag: Agent, g: int, exit_conn: float, node_d: float) -> float:
	var box: Rect2 = _jgrp_box.get(g, Rect2())
	if box.has_area():
		var bl := _path_box(ag, box, exit_conn, exit_conn + J_BOX_EXIT, true)
		return maxf(exit_conn, bl) if bl < INF else exit_conn
	return minf(exit_conn, node_d + J_BOX_EXIT)

## True when o's planned path takes `lane` (the red light's) or ends before it could tell (`d_left` m on from o).
func _chain_heads(o: Agent, lane: int, d_left: float) -> bool:
	var along := -o.s
	for sg in o.segs:
		if not bool(sg["connector"]) and int(sg["lane"]) == lane:
			return true
		along += _seg_len(sg)
	return along < d_left

## The front position a car `len_o` long whose front would be at `pos` takes when it may not stand in a span it has
## not entered (its front at `cur` now): that span's line.
func _chain_slot(spans: Array, pos: float, len_o: float, cur: float) -> float:
	for _k in 4:
		var moved := false
		for sp in spans:
			var a := float(sp[0])
			var b := float(sp[1])
			if pos - len_o < b and pos > a and cur <= a + 0.5:
				pos = a - STOP_GAP
				moved = true
		if not moved:
			break
	return pos

## (traffic round 11-05 m) The queue to a red light through a green one. The queue-to-red rule (11-02 d) stops at the
## first light past the exit, red or green: a green light's queue flows. Little Seoul's 4279 (-645, -960) eastbound: the
## light 4276 6.5 m past the exit (its junction in no group of its own on the path, so no span for the rule above), the
## red light 4258 at (-557, -961) 107 m on, past the queue-to-red rule's reach (exit + body + QUEUE_RED_LOOK, ~95 m), and
## its queue standing back through 4276's line to 40 m past the exit (six cars, 66 m of bodies and gaps in 69 m): a bus
## let in from 4279's line on its green stood with its back 11 m in the box (seed 9, 10 s, the north- and southbound ways
## held). Now the rule above lays the queue out with no spans too when a light's line lies between the exit and the red
## light (or the held car at the queue's head), or the red light lies past the queue-to-red rule's reach: the cars on the
## path heading for the red light, their bodies + GAP from its line back, and this car's slot past its exit. INFERRED
## (as the rule above). QC_OLD_CHAIN_GREEN=1: the rule only with another junction's span between, as before
static var OLD_CHAIN_GREEN := OS.get_environment("QC_OLD_CHAIN_GREEN") == "1"
var chain_green_checks := 0   ## (measurement) chain checks with no span, through a green light's line

## A (not red) light's line on the path between `a` and `b` m from the centre (the lights that apply to the path's lane).
func _light_between(ag: Agent, a: float, b: float) -> bool:
	if b <= a:
		return false
	if not OLD_CHAIN_WALK:
		for e in ag.chain_lights:
			var d := float(e[0]) - ag.s
			if d >= b:
				break
			if d > a and bool(e[4]):
				return true
		return false
	var al := -ag.s
	for sg in ag.segs:
		var L := _seg_len(sg)
		var en := int(sg["end_node"])
		if en >= 0 and not bool(sg["connector"]) and data.light_of_stop.has(en):
			var d := al + L + float(sg.get("stop_past", 0.0))
			if d >= b:
				return false
			if d > a and _light_applies(en, int(sg["lane"])):
				return true
		al += L
		if al > b:
			break
	return false

## The junction chain's room (above): false when the queue laid out to the red light leaves this car no slot past its
## exit. `skip`: the cars admitted with it to the same exit.
func _j_chain_room(ag: Agent, j_out: float, need: float, skip: Dictionary) -> bool:
	var look := j_out + need + CHAIN_LOOK
	var d_red := INF
	var red_lane := -1
	var spans_all: Array = []
	if not OLD_CHAIN_WALK:
		# (11-05 m) the path's lights and spans as kept (_chain_walk); the lights' states now
		_chain_walk(ag, look)
		for e in ag.chain_lights:
			if float(e[3]) - ag.s > look:
				break
			var d := float(e[0]) - ag.s
			if d > j_out and bool(e[4]):
				var st := lights.stop_state(int(e[1]))
				if st == TrafficLights.STOP or st == TrafficLights.AMBER_LIGHT:
					d_red = d
					red_lane = int(e[2])
					break
		var to_d := minf(d_red, look)
		for sp in ag.chain_spans:
			if float(sp[3]) - ag.s > to_d:
				break
			if float(sp[2]) - ag.s > j_out:
				spans_all.append([float(sp[0]) - ag.s, float(sp[1]) - ag.s])
	else:
		var plan := -ag.s
		for sg in ag.segs:
			plan += _seg_len(sg)
		if plan < look:
			_extend(ag, look)
		var al := -ag.s
		for sg in ag.segs:
			var L := _seg_len(sg)
			var en := int(sg["end_node"])
			if en >= 0 and not bool(sg["connector"]) and data.light_of_stop.has(en):
				var d := al + L + float(sg.get("stop_past", 0.0))
				if d > j_out and _light_applies(en, int(sg["lane"])):
					var st := lights.stop_state(en)
					if st == TrafficLights.STOP or st == TrafficLights.AMBER_LIGHT:
						d_red = d
						red_lane = int(sg["lane"])
						break
			al += L
			if al > look:
				break
		# (no other junction before the light or the look's end: nothing for this rule, before any car is looked at)
		spans_all = _chain_spans(ag, j_out, minf(d_red, look))
	var any_span := false
	for sp in spans_all:
		if float(sp[0]) < minf(d_red, look) - 0.5:
			any_span = true
			break
	var far_q := j_out + need + QUEUE_RED_LOOK   ## (11-05 m) the queue-to-red rule's reach
	var red_far := d_red > far_q and not is_inf(d_red)   ## (past that reach: the rule above did not see this queue)
	if not any_span and (OLD_CHAIN_GREEN or is_inf(d_red) or (not red_far and not _light_between(ag, j_out + 0.5, d_red))):
		return true
	# (or the queue's head is a car held at a line on the path before that (its plan's reason light, box, junction or stop
	# sign): Legion seed 5's mule at the line of light 7748's junction held by that junction's plan on its green, the queue
	# behind it standing on through 7789 and 7826, 61 s; its back is the queue's line. Any standing car as the head cost
	# more flow for more boxes: 3 / 0 / 3 vs 1 / 0 / 2)
	var here := ag.pos
	# (11-05 m) the cars on the path found once for the held head and the queue below (round l: two passes, each car's
	# _path_hit twice; the second's look is never longer than the first's). QC_OLD_CHAIN_WALK=1: two passes
	var near: Array = []
	if not OLD_CHAIN_WALK:
		var l0 := minf(d_red, look)
		for o in agents:
			if o == ag or skip.has(o):
				continue
			var op := (o.car.global_position if OLD_POS_CACHE else o.pos)
			if op.distance_to(here) > l0 + o.rear + 10.0:
				continue
			var f := _path_hit(ag, op, l0 + 1.0, 1.8)
			if f < INF:
				near.append([f, o])
		for e in near:
			var o: Agent = e[1]
			if not (o.reason in HELD_REASONS and o.vt < 1.0):
				continue
			var f := float(e[0])
			var line := f - o.rear - GAP + STOP_GAP
			if f - o.rear > j_out + 0.5 and line < d_red:
				d_red = line
				red_lane = -1
	else:
		for o in agents:
			if o == ag or skip.has(o) or not (o.reason in HELD_REASONS and o.vt < 1.0):
				continue
			var op := (o.car.global_position if OLD_POS_CACHE else o.pos)
			if op.distance_to(here) > minf(d_red, look) + o.rear + 10.0:
				continue
			var f := _path_hit(ag, op, minf(d_red, look) + 1.0, 1.8)
			var line := f - o.rear - GAP + STOP_GAP
			if f < INF and f - o.rear > j_out + 0.5 and line < d_red:
				d_red = line
				red_lane = -1
	if is_inf(d_red):
		return true
	var spans: Array = []
	for sp in spans_all:
		if float(sp[0]) < d_red - 0.5:
			spans.append(sp)   # (not the red light's own junction, past its line)
	if spans.is_empty():
		# (no junction between: the queue-to-red rule's, unless a green light's line lies between, 11-05 m below)
		if OLD_CHAIN_GREEN or (not red_far and not _light_between(ag, j_out + 0.5, d_red - 0.5)):
			return true
		chain_green_checks += 1
	chain_checks += 1
	var ahead: Array = []
	if not OLD_CHAIN_WALK:
		for e in near:
			var o: Agent = e[1]
			var f := float(e[0])
			if f + o.front > j_out - 0.5 and f < d_red + 1.0 and (red_lane < 0 or _chain_heads(o, red_lane, d_red - f)):
				ahead.append([f, o])
	else:
		for o in agents:
			if o == ag or skip.has(o):
				continue
			var op := (o.car.global_position if OLD_POS_CACHE else o.pos)
			if op.distance_to(here) > d_red + o.rear + 10.0:
				continue
			var f := _path_hit(ag, op, d_red + 1.0, 1.8)
			if f < INF and f + o.front > j_out - 0.5 and f < d_red + 1.0 and (red_lane < 0 or _chain_heads(o, red_lane, d_red - f)):
				ahead.append([f, o])
	ahead.sort_custom(func(x: Array, y: Array) -> bool: return float(x[0]) > float(y[0]))
	var pos := d_red - STOP_GAP
	for e in ahead:
		var o: Agent = e[1]
		var len_o := o.front + o.rear
		pos = _chain_slot(spans, pos, len_o, float(e[0]) + o.front)
		pos -= len_o + GAP
	for o in skip:
		var oa: Agent = o
		pos = _chain_slot(spans, pos, oa.front + oa.rear, -INF)
		pos -= oa.front + oa.rear + GAP
	var pos_ag := pos
	pos = _chain_slot(spans, pos, ag.front + ag.rear, ag.front)
	if pos < pos_ag and pos < j_out + ag.rear + ag.front + CHAIN_STOP_M:
		# (its own slot moved to a span's line too close past its exit: it would reach that line at its turn's speed and
		# go in on the commit. Legion seed 23: a tailgater let into 7870 with its slot at 7826's line 9.6 m past the exit
		# came out of the turn at 8.7 m/s 3.7 m short of that line and stood in 7826)
		pos = -INF
	# (and by the sum: the room between the exit and the line less the spans and the queue's bodies. Laid out alone, a car
	# was taken to stop at a span's line when in the run it went in behind a car stuck in that span: Legion seed 23's
	# tailgater let into 7870 with the slot 0.5 m past its exit, the queue standing on through 7826 and 7789)
	var free := d_red - STOP_GAP - j_out
	for sp in spans:
		free -= maxf(minf(float(sp[1]), d_red) - maxf(float(sp[0]), j_out), 0.0)
	for e in ahead:
		var o: Agent = e[1]
		var inside := false
		for sp in spans:
			if float(e[0]) + o.front > float(sp[0]) + 0.5 and float(e[0]) - o.rear < float(sp[1]):
				inside = true   # (its body in a span: that room is already out)
				break
		if not inside:
			free -= o.front + o.rear + GAP
	for o in skip:
		free -= (o as Agent).front + (o as Agent).rear + GAP
	if pos < j_out + ag.rear + ag.front or free < ag.front + ag.rear:
		chain_holds += 1
		var hk := Vector2i(roundi(here.x / 10.0) * 10, roundi(-here.z / 10.0) * 10)
		chain_hold_at[hk] = int(chain_hold_at.get(hk, 0)) + 1
		ag.exit_why = "chain queue to light at %.1f through %d junctions (exit %.1f, %d cars, slot %.1f, free %.1f)" % [d_red, spans.size(), j_out, ahead.size(), pos, free]
		ag.exit_light = true
		return false
	return true

## (traffic round 11-05 o) The exit's room by the queue's real stopping gaps. The exit rule packed the cars behind a car
## standing past the exit at body + GAP each; the queue does not stop that close. The car-ahead rule stops a car where
## the first of its path's pieces within its half width (both bodies' half widths + 0.15 m for the centre, - 0.2 m for
## a long body's points) of the car ahead's centre (or back point) lies GAP + its front + the other's back ahead
## (`_path_hit`: the clamped end of a piece short of the point counts), so a car stops up to that half width further
## back than GAP, by where the pieces end: 0 on one long piece, ~2 m on a lane of short pieces. Little Seoul seed 47's
## 4279 (-645, -960): standing queue gaps over the run 4.5-7.5 m (the probe's 3206 samples: 1,210 at 4.5-5.5, 989 at
## 5.5-7.5); a tailgater let in with one car admitted ahead and 18.2 m of room before a stopped mule (12.8 needed) stood
## with its back 5.6 m in the box (round n's trace), the southbound benson waited on it and the queue behind through
## 3774 (the round's gridlock). Now the slots behind a standing car past the exit are laid out by that rule itself, on
## this car's path (the pieces past the exit are the same for the cars admitted with it): the cars admitted to the same
## exit (farthest first), then this car, each stopping where its car-ahead rule would stop it behind the one before;
## this car's back must be past the exit. No queue-gap figure is documented for GTA V (the public docs list none; its
## AI is code); this is our own rule's gap, so the slots match where our cars will stand. QC_OLD_QUEUE_STOP=1: body +
## GAP each, as before
static var OLD_QUEUE_STOP := OS.get_environment("QC_OLD_QUEUE_STOP") == "1"
const QUEUE_STOP_SLACK := 3.0   ## m a gap may exceed GAP by (a half width + the 0.15 m): only then is the layout run
var queue_stop_holds := 0   ## (measurement) exit checks held by the laid-out slots that body + GAP would have let in
## The along distance (ag's frame) of a follower's centre stopped behind a leader whose centre is at `lp` facing `ld`
## (unit, forward), as the car-ahead rule stops it: the centre's hit less the follower's front, the leader's back and
## GAP; for a long leader also its body points' (need 0.5). `w_f` / `w_l`: hull widths. INF: the leader is off the path.
func _queue_stop_at(ag: Agent, lp: Vector3, ld: Vector3, l_front: float, l_rear: float, w_l: float,
		f_front: float, w_f: float, look: float) -> float:
	var x := INF
	var hw := maxf(1.8, (w_f + w_l) * 0.5 + 0.15)
	var h := _path_hit(ag, lp, look, hw)
	if h < INF:
		x = h - f_front - l_rear - GAP
	if l_front + l_rear >= 7.0:
		var n_body := clampi(int(ceil((l_front + l_rear) / 2.0)), 2, 8)
		var hw_b := maxf(1.5, (w_f + w_l) * 0.5 - 0.2)
		for kp in n_body:
			var u := float(kp) / float(n_body - 1)
			var pt := lp - ld * lerpf(maxf(l_rear - 0.5, 0.0), -maxf(l_front - 0.5, 0.0), u)
			var hb := _path_hit(ag, pt, look, hw_b)
			if hb < INF:
				x = minf(x, hb - f_front - 0.5 - GAP)
	return x

## The direction of ag's path at along distance d (unit, in plan).
func _dir_at(ag: Agent, d: float) -> Vector3:
	var v := _pos_at(ag, d + 0.5) - _pos_at(ag, d - 0.5)
	v.y = 0.0
	return v.normalized() if v.length() > 0.01 else -ag.bas.z

## This car's back (along, ag's frame) when it and the cars admitted with it (`order`, farthest on first) stand behind
## o, laid out by _queue_stop_at; NAN if a slot is off the path (then body + GAP stands).
func _queue_back(ag: Agent, o: Agent, op: Vector3, order: Array) -> float:
	var look := 200.0
	var lp := op
	var ld := -o.bas.z
	ld.y = 0.0
	ld = ld.normalized()
	var lf := o.front
	var lr := o.rear
	var lw := o.car.hull_max.x - o.car.hull_min.x
	var x := INF
	for f in order + [ag]:
		var fa: Agent = f
		var fw := fa.car.hull_max.x - fa.car.hull_min.x
		x = _queue_stop_at(ag, lp, ld, lf, lr, lw, fa.front, fw, look)
		if is_inf(x):
			return NAN
		lp = _pos_at(ag, x)
		ld = _dir_at(ag, x)
		lf = fa.front
		lr = fa.rear
		lw = fw
	return x - ag.rear

## (traffic round 11-05 p) The cars moving up to a standing car past the exit. The exit's room counts a car past the
## exit as an obstacle when it is slow, held at a line or creeping in a queue (11-02 d, 11-03 h, 11-04 j); a car still
## driving at speed towards a standing queue (no red light in reach to make it one) was free room. Legion seed 53's 8359
## (180, -806): a tailgater let in from the light 8386 on its green with 27.9 m between the exit and a standing queue's
## tail (a speedo, the queue on to (140, -891)), an asea admitted ahead of it and a mule at 9 m/s between: both stopped
## behind the speedo and the tailgater stood with its back in the turn's box for 27 s. Now, where a standing car (under
## 0.5 m/s, its plan under 1 m/s) lies past the exit within the room + QUEUE_RED_LOOK, the moving cars on the path between
## the exit and it that head for its lane take their bodies + GAP from the room up to its back. INFERRED (as the rules
## above; no public figure). QC_OLD_STAND_QUEUE=1: moving cars are free room, as before
static var OLD_STAND_QUEUE := OS.get_environment("QC_OLD_STAND_QUEUE") == "1"
var stand_queue_holds := 0  ## (measurement) exit checks held by the cars moving up to a standing car past the exit
## (traffic round 11-05 q) And the cars joining the path past the exit. Vinewood seed 5's 4582 (366, 163): a benson let
## into its 1.55 rad left turn with 15.1 m to a speedo slowing to its line ahead (need 14.6) was overtaken in that room by
## a bus on lane 6610, which joins the exit's way at (340, 153): the bus nearer the join went first (_merge_cap), and the
## benson stood in the box for 27 s (a mule behind it 10 s). Now a moving car not on the path whose own planned path
## (MERGE_LOOK m, _path_dist_to) takes one of this path's lanes between the exit and the standing car, reaching that
## lane's end before this car does (the merge order, as _merge_cap orders it), takes its body + GAP from the room too.
## INFERRED (as above). QC_OLD_STAND_MERGE=1: cars on the path only
static var OLD_STAND_MERGE := OS.get_environment("QC_OLD_STAND_MERGE") == "1"
var stand_merges := 0       ## (measurement) cars counted by the merge order where their way joins the path past the exit

func _stand_queue_room(ag: Agent, j_out: float, look: float, need: float, skip: Dictionary) -> bool:
	var lk := look + QUEUE_RED_LOOK
	var here := ag.pos
	var s_f := INF
	var s_o: Agent = null
	var movers: Array = []
	var joiners: Array = []
	for o in agents:
		if o == ag or o == ag.passing or skip.has(o):
			continue
		var op := (o.car.global_position if OLD_POS_CACHE else o.pos)
		if op.distance_to(here) > lk + o.rear + 10.0:
			continue
		var f := _path_hit(ag, op, lk, 1.8)
		if is_inf(f):
			if not OLD_STAND_MERGE and (o.v >= 0.5 or o.vt >= 0.5):
				joiners.append(o)
			continue
		if o.v < 0.5 and o.vt < 1.0:
			if f - o.rear > j_out and f < s_f:
				s_f = f
				s_o = o
		else:
			movers.append([f, o])
	if s_o == null or (movers.is_empty() and joiners.is_empty()):
		return true
	var lane := -1
	for sg in s_o.segs:
		if not bool(sg["connector"]):
			lane = int(sg["lane"])
			break
	var occ := 0.0
	var n := 0
	for e in movers:
		var o: Agent = e[1]
		if float(e[0]) < s_f and (lane < 0 or _chain_heads(o, lane, s_f - float(e[0]))):
			occ += o.front + o.rear + GAP
			n += 1
	if not joiners.is_empty():
		# (11-05 q) the cars on other ways that join this path past the exit ahead of it in the merge order: the lanes of
		# this path between the exit and the standing car, each ordered as _merge_cap orders (OLD_STAND_MERGE)
		var lanes: Array = []
		var al := -ag.s
		for sg in ag.segs:
			var L := _seg_len(sg)
			if not bool(sg["connector"]) and al + L > j_out and al < s_f:
				lanes.append([int(sg["lane"]), al + L])
			al += L
			if al > s_f:
				break
		for o in joiners:
			var oa: Agent = o
			for e in lanes:
				var d_o := _path_dist_to(oa, int(e[0]))
				if is_inf(d_o):
					continue
				if d_o < float(e[1]) and (lane < 0 or _chain_heads(oa, lane, s_f)):
					occ += oa.front + oa.rear + GAP
					n += 1
					stand_merges += 1
				break
	if n == 0 or s_f - s_o.rear - j_out - occ >= need:
		return true
	stand_queue_holds += 1
	ag.blocker = s_o
	ag.exit_why = "standing queue behind %s at %.1f, %d moving up (exit %.1f, occupied %.1f, need %.1f)" % [s_o.model, s_f, n, j_out, occ, need]
	return false
var exit_revokes := 0       ## (measurement) admitted cars that gave their place up before the line (no room past the exit)
var exit_holds := 0         ## (measurement) asking car-plans with no room past the exit
func _j_exit_free(ag: Agent, j_in: float, j_out: float) -> bool:
	if OLD_EXIT:
		return _j_exit_room(ag, j_out)
	ag.exit_why = ""
	ag.exit_light = false
	var need := ag.front + ag.rear + GAP
	var reserved := 0.0
	var skip := {}
	if not ag.j_pts.is_empty():
		var ex: Vector3 = ag.j_pts[-1][0]
		var exd: Vector3 = ag.j_pts[-1][2]
		for o in (_jq.get(ag.j_q, []) as Array):
			if o == ag or o.j_state != J_IN or o.j_pts.is_empty() or o.j_prog - o.rear > o.j_len:
				continue
			var oe: Vector3 = o.j_pts[-1][0]
			var od: Vector3 = o.j_pts[-1][2]
			if Vector2(oe.x - ex.x, oe.z - ex.z).length() < 2.0 and od.dot(exd) > 0.8 and absf(oe.y - ex.y) < 3.0:
				reserved += o.front + o.rear + GAP
				skip[o] = true
	var here := ag.pos
	var look := j_out + need + reserved
	# (a red or amber light's line not far past the exit: the cars between the exit and it are a queue forming, whatever
	# their speed now. Their bodies + GAP each are taken from the room up to that line; Downtown's (-221, -676) and
	# Legion's (150, -895): a car admitted behind cars still rolling up to the next red stopped in the box)
	var d_red := INF
	var beyond := {}
	if not OLD_QUEUE_RED:
		var al := -ag.s
		var found := false
		if OLD_PATH_CACHE:
			for sg in ag.segs:
				var L := _seg_len(sg)
				var en := int(sg["end_node"])
				if en >= 0 and not bool(sg["connector"]) and data.light_of_stop.has(en) and lights:
					var d := al + L + float(sg.get("stop_past", 0.0))
					if d > j_out and _light_applies(en, int(sg["lane"])):
						found = true
						var st := lights.stop_state(en)
						if st == TrafficLights.STOP or st == TrafficLights.AMBER_LIGHT:
							d_red = d
						break
				al += L
				if al > look + QUEUE_RED_LOOK:
					found = true
					break
		else:
			# (11-05 n: the same walk over the path's arrays, _pc)
			var off := _pc(ag)
			var pen := ag.pc_en
			var pconn := ag.pc_conn
			for j in range(off, ag.pc_dicts.size()):
				var L := _pc_len(ag, j)
				var en := pen[j]
				if en >= 0 and pconn[j] == 0 and data.light_of_stop.has(en) and lights:
					var d := al + L + ag.pc_past[j]
					if d > j_out and _pc_applies(ag, j):
						found = true
						var st := lights.stop_state(en)
						if st == TrafficLights.STOP or st == TrafficLights.AMBER_LIGHT:
							d_red = d
						break
				al += L
				if al > look + QUEUE_RED_LOOK:
					found = true
					break
		# (11-04 j) the planned path (~60 m) ends before the look: its lanes walked on to the next light (OLD_RED_BEYOND)
		if not found and not OLD_RED_BEYOND and lights and al > j_out:
			var bw := _red_beyond(ag, al, look + QUEUE_RED_LOOK)
			if not bw.is_empty():
				d_red = float(bw["d"])
				beyond = bw["lanes"]
				red_beyond_holds += 1
	var order: Array = []
	if d_red < INF:
		var occupied := 0.0
		for o in agents:
			if o == ag or skip.has(o):
				continue
			var op := (o.car.global_position if OLD_POS_CACHE else o.pos)
			if op.distance_to(here) > d_red + o.rear + 10.0:
				continue
			var f := _path_hit(ag, op, d_red + 1.0, 1.8)
			if is_inf(f) and not beyond.is_empty() and not o.segs.is_empty() and not bool(o.segs[0]["connector"]):
				var bs: Variant = beyond.get(int(o.segs[0]["lane"]))
				if bs != null:
					f = float(bs) + o.s
			if f < INF and f + o.front > j_out - 0.5 and f < d_red + 1.0:
				occupied += o.front + o.rear + GAP
		if d_red - j_out - occupied - STOP_GAP < need + reserved - GAP:
			ag.exit_why = "queue to light at %.1f (exit %.1f, occupied %.1f, need %.1f, reserved %.1f)" % [d_red, j_out, occupied, need, reserved]
			ag.exit_light = true
			return false
	# (11-04 l) the queue to a red light past the next junctions (OLD_CHAIN)
	if not OLD_CHAIN and lights:
		var tc := Time.get_ticks_usec()
		var room := _j_chain_room(ag, j_out, need + reserved, skip)
		if rule_us.size() >= 7:
			rule_us[6] += Time.get_ticks_usec() - tc
		if not room:
			return false
	# (11-05 p) the cars still moving up to a standing car past the exit, on the path as the chain rule planned it out
	# (OLD_STAND_QUEUE)
	if not OLD_STAND_QUEUE:
		var ts := Time.get_ticks_usec()
		var sq_ok := _stand_queue_room(ag, j_out, look, need + reserved, skip)
		if rule_us.size() >= 10:
			rule_us[9] += Time.get_ticks_usec() - ts   # (11-05 r, measurement: the standing-queue and next-line rules' time)
		if not sq_ok:
			return false
	for o in agents:
		if o == ag or o == ag.passing or skip.has(o) or (o.v > 3.0 and o.vt >= 1.0 \
				and (OLD_SLOW_QUEUE or o.reason != "car_ahead" or o.v > SLOW_QUEUE_V) \
				and (OLD_HELD_AHEAD or not (o.reason in HELD_REASONS))):
			continue
		var op := (o.car.global_position if OLD_POS_CACHE else o.pos)
		if op.distance_to(here) > look + o.rear + 15.0:
			continue
		var f := _path_hit(ag, op, look + o.rear + 2.0, 1.8)
		if is_inf(f) and not OLD_EXIT_BODY:
			# (11-04 k) its centre off the path, its body over it: the nearest of its hull corners on the path counts as
			# its back (a bay's queue tail at the bay's mouth)
			var fc := _body_on_path(ag, o, look + 2.0)
			if fc < INF and fc > j_out - 0.5 and fc - j_out < need + reserved:
				exit_body_holds += 1
				ag.blocker = o
				ag.exit_why = "body of %s at %.1f (exit %.1f, need %.1f, reserved %.1f)" % [o.model, fc, j_out, need, reserved]
				return false
		if f < INF and f > j_out - 0.5 and f - o.rear - j_out < need + reserved:
			ag.blocker = o
			ag.exit_why = "car %s at %.1f (exit %.1f, need %.1f, reserved %.1f)" % [o.model, f, j_out, need, reserved]
			return false
		# (11-05 o) the slots laid out by the queue's real stopping gaps (OLD_QUEUE_STOP)
		if not OLD_QUEUE_STOP and f < INF and f > j_out - 0.5 \
				and f - o.rear - j_out < need + reserved + QUEUE_STOP_SLACK * float(skip.size() + 1):
			if order.is_empty() and not skip.is_empty():
				order = skip.keys()
				order.sort_custom(func(x: Agent, y: Agent) -> bool: return x.j_prog > y.j_prog)
			var back := _queue_back(ag, o, op, order)
			if not is_nan(back) and back < j_out:
				queue_stop_holds += 1
				ag.blocker = o
				ag.exit_why = "queue behind %s at %.1f: back %.1f (exit %.1f, %d admitted ahead)" % [o.model, f, back, j_out, skip.size()]
				return false
	# (a red light whose line lies within a body past the exit: it would stop there with its back in the junction)
	var along := -ag.s
	# (11-05 n: over the path's arrays, _pc; the same walk)
	var off2 := -1 if OLD_PATH_CACHE else _pc(ag)
	var j2 := off2 - 1
	for sg in ag.segs:
		j2 += 1
		var L := _seg_len(sg) if off2 < 0 else _pc_len(ag, j2)
		var en := int(sg["end_node"]) if off2 < 0 else ag.pc_en[j2]
		if en >= 0 and (not bool(sg["connector"]) if off2 < 0 else ag.pc_conn[j2] == 0) and data.light_of_stop.has(en):
			var d := along + L + (float(sg.get("stop_past", 0.0)) if off2 < 0 else ag.pc_past[j2])
			if d > j_in + 1.0 and d - ag.front < j_out + ag.rear + 1.0 and lights \
					and (_light_applies(en, int(sg["lane"])) if off2 < 0 else _pc_applies(ag, j2)):
				var st := lights.stop_state(en)
				if st == TrafficLights.STOP or st == TrafficLights.AMBER_LIGHT:
					ag.exit_why = "light %d at %.1f (exit %.1f)" % [en, d, j_out]
					ag.exit_light = true
					return false
				# (11-04 l) green, but turning before this car's front reaches its line (OLD_LIGHT_SOON)
				if not OLD_LIGHT_SOON:
					var t_reach := _reach_time(ag, d - ag.front)
					var left := lights.green_left(en, t_reach + 1.0)
					if left + REACH_AMBER_S < t_reach:
						light_soon_holds += 1
						ag.exit_why = "light %d at %.1f turns in %.1f s, reached in %.1f s (exit %.1f)" % [en, d, left, t_reach, j_out]
						ag.exit_light = true
						return false
		along += L
		if along > j_out + need:
			break
	# (11-05 q) the queue that may stand at the next junction's line, where that line lies within a body + NEXT_LINE_M
	# past this exit (OLD_NEXT_LINE)
	var tn := Time.get_ticks_usec()
	var nl_ok := _next_line_room(ag, j_out, need, reserved, skip, here)
	if rule_us.size() >= 10:
		rule_us[9] += Time.get_ticks_usec() - tn
	return nl_ok

func _next_line_room(ag: Agent, j_out: float, need: float, reserved: float, skip: Dictionary, here: Vector3) -> bool:
	if not OLD_NEXT_LINE:
		var save := [ag.jg, ag.j_in, ag.j_out, ag.j_stop, ag.j_tick, ag.j_turn]
		ag.j_tick = -1
		_jspan(ag, ag.jg)
		var g2 := ag.jg
		var in2 := ag.j_in
		ag.jg = save[0]
		ag.j_in = save[1]
		ag.j_out = save[2]
		ag.j_stop = save[3]
		ag.j_tick = save[4]
		ag.j_turn = save[5]
		if g2 >= 0 and g2 != ag.jg and in2 > j_out - 0.5 and in2 - j_out < ag.front + ag.rear + NEXT_LINE_M:
			next_line_checks += 1
			var occ := 0.0
			for o in agents:
				if o == ag or o == ag.passing or skip.has(o) or (o.j_state == J_IN and o.j_q == g2):
					continue
				var op := (o.car.global_position if OLD_POS_CACHE else o.pos)
				if op.distance_to(here) > in2 + o.rear + 10.0:
					continue
				var f := _path_hit(ag, op, in2 + 1.0, 1.8)
				if f < INF and f + o.front > j_out - 0.5 and f < in2 + 1.0:
					occ += o.front + o.rear + GAP
			if occ > 0.0 and in2 - j_out - occ - STOP_GAP < need + reserved - GAP:
				next_line_holds += 1
				ag.exit_why = "next junction %d's line at %.1f (exit %.1f, occupied %.1f, need %.1f, reserved %.1f)" % [g2, in2, j_out, occ, need, reserved]
				return false
	return true

## (traffic round 11-05 q) The next junction's line as a queue's line. Where the next junction's span begins close past
## this one's exit, the cars between the two can be held at the next one's line by its own plan (its order, its exit's
## room), whatever their speed at this car's ask, and none of the rules above counts them: they are neither slow nor
## held yet, and no red light makes them a queue. Downtown seed 17's 7005 (-200, -681): a benson was let in with a mule
## ahead of it at 8.6 m/s and 32.7 m of exit; 8059's span begins 3.8 m past that exit, the mule stopped at 8059's line
## (held by its order) and the benson stood with its back in 7005's box for 10 s. Now, where the next junction group on
## the path (its span as _jspan makes it, this group left out) begins within this car's body + NEXT_LINE_M past the
## exit, the cars on the path between the exit and that line that are not admitted to it take their bodies + GAP from
## the room up to the line, as a red light's queue does (11-02 d). INFERRED (the game's drivers hold short of a junction
## they could not clear; no public figure). QC_OLD_NEXT_LINE=1: as before
static var OLD_NEXT_LINE := OS.get_environment("QC_OLD_NEXT_LINE") == "1"
const NEXT_LINE_M := 10.0   ## m past a body: about a stop from a junction turn's REACH_V at COMMIT_EXIT_K, with a margin
var next_line_checks := 0   ## (measurement) exit checks with the next junction's line within a body + NEXT_LINE_M
var next_line_holds := 0    ## (measurement) exit checks held by the queue that may stand at the next junction's line

## (traffic round 11-04 l) A light whose line lies within this car's body past the exit (the rule above: no room to
## stand between the two) still green at the ask, turning before the car gets there. Downtown's 7005 -> light 7018 at
## (-231, -670), 1.8 m past the exit: a benson let in from standstill on 7.5 s of green, behind a bus that then stopped
## at that light, stood in the box and the cross way waited on it (seed 5, round k's note; a 2-car gridlock on this
## round's first run). The time to the line: from the car's speed at ACCEL, up to REACH_V on a turn (a junction turn's
## speed) or the lane's speed straight on, less REACH_AMBER_S (a car that close at the amber goes on).
## INFERRED: the game's drivers do not start across a junction they cannot leave before the light past it turns.
## QC_OLD_LIGHT_SOON=1: by the light's state now, as before
static var OLD_LIGHT_SOON := OS.get_environment("QC_OLD_LIGHT_SOON") == "1"
const REACH_V := 6.5
## s: a car this close to the line when it turns amber goes on (at REACH_V the amber rule's stopping distance + 2 m is
## ~5.5 m, 0.85 s; INFERRED)
const REACH_AMBER_S := 1.0
var light_soon_holds := 0   ## (measurement) exit checks held for a light just past the exit turning before the car gets there

func _reach_time(ag: Agent, dist: float) -> float:
	var v0 := maxf(ag.v, 0.0)
	# (a turn at REACH_V, straight on at the lane's speed)
	var vc := maxf(v0, REACH_V if ag.j_class != 0 or ag.segs.is_empty() else maxf(REACH_V, data.lane_speed(int(ag.segs[0]["lane"]))))
	var d := maxf(dist, 0.0)
	var t1 := (vc - v0) / ACCEL
	var d1 := (v0 + vc) * 0.5 * t1
	if d <= d1:
		return (-v0 + sqrt(v0 * v0 + 2.0 * ACCEL * d)) / ACCEL
	return t1 + (d - d1) / vc

## (traffic round 11-02 d) Gap acceptance against traffic outside the junction's queue. A junction path can run across
## or into a lane whose cars are not this junction's (their paths do not pass its member nodes): Legion's (178, -1030),
## where a car stepping from lane 8156 across lane 8155 through node 6692 was admitted while a car came up 8155 at
## 9.6 m/s, which is in no queue of that junction. Neither saw the other in time; they stopped side by side, bodies
## locked, until the 30 s rule. An asking car now also waits while a moving car (over GAP_V_MIN m/s) not asking or
## admitted here would reach any of its junction path's samples (within both half widths + 0.6 m, at the same level)
## within GAP_T s. A car behind it on its own way is left out (it follows), as is one whose path never meets the
## junction path ahead of where that car is. INFERRED: the game's drivers give way to the traffic they join or cross;
## its rules are code. QC_OLD_GAP=1: no gap check.
static var OLD_GAP := OS.get_environment("QC_OLD_GAP") == "1"
static var OLD_COMMIT := OS.get_environment("QC_OLD_COMMIT") == "1"
## (11-03 g) QC_OLD_COMMIT_BODY=1: a car past the point of stopping commits whatever body stands in its sweep, as before
static var OLD_COMMIT_BODY := OS.get_environment("QC_OLD_COMMIT_BODY") == "1"
var commit_body_holds := 0   ## (measurement) commits held for a standing body in the sweep
## (11-03 h) QC_OLD_COMMIT_SCAN=1: the junction ask's queue scan ends at the first asking car that goes first
static var OLD_COMMIT_SCAN := OS.get_environment("QC_OLD_COMMIT_SCAN") == "1"
## (11-03 h) QC_OLD_HELD_BEHIND=1: a car held behind the asking car's body still holds it at the junction
static var OLD_HELD_BEHIND := OS.get_environment("QC_OLD_HELD_BEHIND") == "1"
var held_behind_skips := 0  ## (measurement) junction conflicts left out for a car standing behind the asking one
## (11-03 i) QC_OLD_COMMIT_EXIT=1: a car with no room past the exit commits on the 0.7 braking curve, as before
static var OLD_COMMIT_EXIT := OS.get_environment("QC_OLD_COMMIT_EXIT") == "1"
const COMMIT_EXIT_K := 0.9   ## of DECEL: the braking a car with no room past the exit uses before it commits
static var OLD_EARLY := OS.get_environment("QC_OLD_EARLY") == "1"
var j_early_holds := 0      ## (measurement) asking car-plans stopped short of their line by an admitted car's way

## Front-to-stop distance (m) short of the first point before its line where this car's front would come within both half
## widths + 0.6 m of a still-uncleared admitted car's junction way; INF none.
func _j_early(ag: Agent, j_in: float, g: int = -2) -> float:
	var q: Array = _jq.get(ag.j_q if g == -2 else g, [])
	if j_in <= 0.5 or q.is_empty():
		return INF
	var pts: Array = []
	var best := INF
	for o in q:
		if o == ag or o.j_state != J_IN or o.j_pts.is_empty() or o.j_prog - o.rear > o.j_len:
			continue
		# (not one ahead on this car's own way: the car-ahead rule keeps that gap)
		if _path_hit(ag, o.pos, j_in + ag.front + 2.0, 1.8) < INF:
			continue
		if pts.is_empty():
			pts = _path_points(ag, ag.front, j_in + ag.front, 1.0)
		var w: float = (ag.j_w + o.j_w) * 0.5 + 0.6
		# (11-03 i) its sweep made here if no rule has yet (an admitted car whose way met no other: the tail's swing was
		# never seen). QC_OLD_BODY_SWEEP=1: as before
		if not OLD_BODY and not OLD_BODY_SWEEP and o.j_sweep.size() != o.j_pts.size():
			o.j_sweep = _j_sweeps(o)
		var sw: PackedFloat32Array = o.j_sweep if o.j_sweep.size() == o.j_pts.size() else PackedFloat32Array()
		for p in pts:
			var pp: Vector3 = p[0]
			if not o.j_box.grow(1.0).has_point(Vector2(pp.x, pp.z)):
				continue
			var hit := false
			for ki in o.j_pts.size():
				var k: Array = o.j_pts[ki]
				var kk: Vector3 = k[0]
				var wk := w + (sw[ki] if not sw.is_empty() else 0.0)
				if Vector2(pp.x - kk.x, pp.z - kk.z).length() < wk and absf(pp.y - kk.y) < 3.0 						and float(k[1]) >= o.j_prog - o.rear:
					hit = true
					break
			if hit:
				best = minf(best, float(p[1]) - ag.front - 1.0)
				break
	if best < INF:
		j_early_holds += 1
	return best
var j_commits := 0          ## (measurement) cars admitted because they could no longer stop at the line
## (11-02 d) QC_OLD_HEADPAR=1: ways passing in opposite directions keep the tenth-of-body margin (_j_conf)
static var OLD_HEADPAR := OS.get_environment("QC_OLD_HEADPAR") == "1"
const GAP_T := 3.0
const GAP_V_MIN := 1.0
const GAP_LOOK := 45.0
var gap_holds := 0          ## (measurement) asking car-plans held by traffic outside the junction
func _j_gap_hit(ag: Agent) -> Agent:
	if OLD_GAP or ag.j_pts.is_empty():
		return null
	var here := ag.pos
	for o in agents:
		if o == ag or o == ag.passing or o.v < GAP_V_MIN or o.j_q == ag.j_q or o.segs.is_empty():
			continue
		var op := (o.car.global_position if OLD_POS_CACHE else o.pos)
		var reach := o.v * GAP_T + o.front
		if not ag.j_box.grow(reach + 2.0).has_point(Vector2(op.x, op.z)):
			continue
		# (behind this car on its own way: the car-ahead rule's)
		if _path_hit(o, here, reach + ag.rear + 2.0, 1.8) < INF:
			continue
		var w := (ag.j_w + (o.car.hull_max.x - o.car.hull_min.x)) * 0.5 + 0.6
		# (11-03 i) with this car's sweep (a long body's swing over the next lane: OLD_BODY_SIDE)
		var sw := PackedFloat32Array()
		if not OLD_BODY and not OLD_BODY_SIDE:
			if ag.j_sweep.size() != ag.j_pts.size():
				ag.j_sweep = _j_sweeps(ag)
			sw = ag.j_sweep
		var bx := ag.j_box.grow(2.5) if not sw.is_empty() else ag.j_box
		for q in _path_points(o, 0.0, reach, J_STEP):
			var qq: Vector3 = q[0]
			if not bx.has_point(Vector2(qq.x, qq.z)):
				continue
			for pi in ag.j_pts.size():
				var pp: Vector3 = ag.j_pts[pi][0]
				var dx := pp.x - qq.x
				var dz := pp.z - qq.z
				var wl := w + (sw[pi] if not sw.is_empty() else 0.0)
				if dx * dx + dz * dz < wl * wl and absf(pp.y - qq.y) < 3.0:
					gap_holds += 1
					return o
	return null

## (traffic round 11-05 u) A line inside the span. A junction group's approaches do not all begin at its edge: on
## Legion's long merge 7931 (151, -903) the lane 8447 joins the 8445 curve partway along it, and a car asking from 8447
## stands at its line with its body over the curve's way. A car asking from 8445 at the span's start was let in on its
## own exit's room and order (the 8447 car, held by its exit's room, was not ready and holds nobody), drove up the curve
## and stood behind that car with its back in the box (set B seeds 101 / 137, set A seed 41: 10 s boxes, the asea
## at 8447 held by the queue to the light at (172, -848); and set B seed 107's 3-car blocker cycle there, a speedo at
## 8447 waiting for a bus admitted from 8377 that stood behind a mule behind the speedo). Now a car of the same junction asking, slow (under 1 m/s),
## whose centre (within both half widths + 0.15 m, as the car-ahead rule) or a hull corner (within this car's half
## width + 0.1 m) lies on this car's way between its line and its exit holds it at its line; that car is this one's
## j_body, so it does not wait for this one in the order. INFERRED (a car does not drive into a junction it cannot
## pass through; no public figure). QC_OLD_INNER_LINE=1: as before
static var OLD_INNER_LINE := OS.get_environment("QC_OLD_INNER_LINE") == "1"
var inner_line_holds := 0   ## (measurement) asks held by a car of the same junction standing at a line inside the span

func _j_inner_hit(ag: Agent, j_in: float, j_out: float) -> Agent:
	var hw_a := ag.car.hull_max.x - ag.car.hull_min.x
	for oo in (_jq.get(ag.j_q, []) as Array):
		var o: Agent = oo
		if o == ag or o == ag.passing or o.j_state != J_ASK or o.v > 1.0:
			continue
		var op: Vector3 = (o.car.global_position if OLD_POS_CACHE else o.pos)
		var hw := maxf(1.8, (hw_a + o.car.hull_max.x - o.car.hull_min.x) * 0.5 + 0.15)
		var f := _path_hit(ag, op, j_out + o.rear + 1.0, hw)
		if f < INF:
			f -= o.rear
		else:
			f = _body_on_path(ag, o, j_out + 1.0)
		if f < INF and f > j_in + 0.5 and f < j_out:
			inner_line_holds += 1
			return o
	return null

## The junction's plan for this car (see above). `ahead_room`: the car-ahead rule's room to the nearest body on its path.
func _junction_cap(ag: Agent, vt: float, ahead_room: float) -> float:
	if ag.segs.is_empty():
		return vt
	if ag.j_state == J_IN:
		# (a light gone red before it reached the line: out again, it stops at the line)
		if ag.j_stop >= 0 and lights and ag.j_prog + ag.front < 0.0:
			var ds0 := -ag.j_prog - ag.front
			var st0 := lights.stop_state(ag.j_stop)
			if st0 == TrafficLights.STOP or (st0 == TrafficLights.AMBER_LIGHT and ds0 > ag.v * ag.v / (2.0 * DECEL) + 2.0):
				_j_leave(ag)
				return vt
		# (11-02 d) the room past the exit gone before its front reached the line: it gives its place up while it can
		# still stop at the line (don't block the box)
		if not OLD_EXIT and ag.j_prog + ag.front < 0.0 and -ag.j_prog - ag.front > ag.v * ag.v / (2.0 * DECEL * 0.7) + 2.0 \
				and not _j_exit_free(ag, -ag.j_prog, ag.j_len - ag.j_prog):
			_j_leave(ag)
			exit_revokes += 1
			return vt
		# (in and held at a light or stop sign further on: a later line, the next junction's; its claim on this one ends
		# there, or the junction behind it stood still for that light's whole red)
		if ag.v < 0.5 and ag.j_prog + ag.front >= 0.0 and (ag.reason == "light" or ag.reason == "stop_sign"):
			var g0 := ag.j_q
			_j_leave(ag)
			ag.j_left_g = g0
		return vt
	_jspan(ag)
	if ag.jg != ag.j_left_g:
		ag.j_left_g = -1
	if ag.jg < 0 or (ag.j_state == J_ASK and ag.j_q != ag.jg):
		_j_leave(ag)
		if ag.jg < 0:
			return vt
	var drift := ag.v * float(Engine.get_physics_frames() - ag.j_tick) / 72.0
	var j_in := ag.j_in - drift
	var j_out := ag.j_out - drift
	if j_in < 0.0 and ag.jg != ag.j_left_g and not OLD_JENTRY and ag.j_state != J_IN 			and ag.j_turn - drift - ag.front > 0.0 and ag.j_turn - drift > j_in:
		# (11-02 b) past the box's edge but short of the turn: the turn's start is its line. A junction whose box
		# begins where the last one's ends (downtown's (-221, -676) after (-257, -667)) was entered unasked, straight
		# from the last one, and two admitted cars turned across each other
		j_in = ag.j_turn - drift
	if j_in < 0.0:
		if ag.jg == ag.j_left_g:
			return vt   # (left it at a later line: no claim again)
		# (the centre already past the line: spawned in it, or in it when the plan began; it drives on out)
		var unasked := ag.j_state != J_IN
		if ag.j_state == J_NONE:
			_j_ask(ag, j_in, j_out)
		if unasked and not OLD_BODY:
			# (11-02 c) not over an admitted car's way: a bus's centre 7 m past its box's edge with its turn still ahead
			# (its front past the turn's start, so the turn was not its line) came in unasked across a car admitted before
			# it, downtown's (-220, -681). It waits where it is until that one is clear
			for o in (_jq.get(ag.j_q, []) as Array):
				if o != ag and o != ag.passing and o.j_state == J_IN:
					var c := _j_conf(ag, o)
					if c >= 0.0 and o.j_prog - o.rear < c + 0.5:
						ag.j_state = J_ASK
						j_waits += 1
						var dt_in := maxf(ag.j_turn - drift - ag.front - 0.5, 0.0)
						vt = _cap(ag, vt, _stop_speed(dt_in), "junction")
						if vt < 0.1 and ag.blocker == null:
							ag.blocker = o
						return vt
		ag.j_state = J_IN
		ag.j_prog = -j_in
		ag.j_wait_g = -1
		j_admits += 1
		return vt
	var ds := j_in - ag.front - (_stop_gap(ag.j_stop) if ag.j_stop >= 0 else STOP_GAP)
	var hold := ahead_room < ds - 1.0   # (a car standing between it and the line: it asks once that one is in)
	if hold and ag.j_state == J_ASK and ag.blocker != null and ag.blocker.j_state == J_IN and ag.blocker.j_q == ag.j_q:
		return vt   # (a car of this junction across its line: it keeps its turn, the car-ahead rule holds it)
	if not hold and ag.j_stop >= 0:
		if lights and data.light_of_stop.has(ag.j_stop):
			var st := lights.stop_state(ag.j_stop)
			hold = st == TrafficLights.STOP or (st == TrafficLights.AMBER_LIGHT and ds > ag.v * ag.v / (2.0 * DECEL) + 2.0)
		elif int(data.node_special[ag.j_stop]) == 16:
			hold = ag.stop_t < 1.5   # (the stop sign's wait first: _target_speed)
	# (traffic sirens round 11-30) a car that hears a siren coming through its junction holds at its line while it can
	# still stop there (_siren_j); one already in goes on out
	var sy_hold := false
	if not hold and ag.sy_heard and not OLD_SIREN_YIELD and ds + 0.5 > ag.v * ag.v / (2.0 * DECEL) and _siren_j(ag, j_in):
		hold = true
		sy_hold = true
		siren_j_holds += 1
	if hold or ds > ag.v * ag.v / (2.0 * DECEL * 0.7) + J_ASK_M:
		if ag.j_state == J_ASK:
			_j_leave(ag)
		# (first at the line, held by a red or its stop sign's wait: its place in the order counts from now, so at the green
		# the side that waited goes first, not whichever stream arrives at speed)
		if hold and ds < 3.0 and ahead_room >= ds - 1.0 and ag.j_wait_g != ag.jg:
			ag.j_wait_g = ag.jg
			ag.j_ask_t = Engine.get_physics_frames()
		# (never over the line unasked: a car following one in held the queue gap past the line and crept in behind it)
		if hold and not OLD_EARLY and ds < 20.0:
			# (11-02 d) held at a red too: short of an admitted car's way where it passes before the line (a bus turning
			# past a car stopping at its light, Vinewood's (192, 202))
			ds = minf(ds, _j_early(ag, j_in, ag.jg))
		return _cap(ag, vt, _stop_speed(ds), "siren" if sy_hold else ag.reason) if hold else vt
	if ag.j_state == J_NONE:
		_j_ask(ag, j_in, j_out)
	var by: Agent = null
	# (traffic round 11-02 b) an asking car whose exit has no room is not ready: it keeps its place in the order but
	# does not hold the cars after it whose ways have room (the junction stood for whole greens behind one car whose
	# exit was queued back from the next light). QC_OLD_JREADY=1: every asking car holds the ones after it.
	var exit_ok := true
	if not OLD_JREADY:
		var tx := Time.get_ticks_usec()
		exit_ok = _j_exit_free(ag, j_in, j_out)
		if rule_us.size() >= 7:
			rule_us[5] += Time.get_ticks_usec() - tx
		ag.j_ready = exit_ok
		if not exit_ok:
			exit_holds += 1
	var here_a := ag.pos
	for o in (_jq.get(ag.j_q, []) as Array):
		if o == ag or o == ag.passing:
			continue
		# (11-02 d) not a car behind it on its own way (its path ahead runs through this car): that one follows it in
		# and cannot clear the conflict first. Legion's (124, -919): an asking benson waited for a mule admitted behind
		# it from the other lane's line; the mule's car-ahead rule held it behind the benson, a 2-car deadlock
		# (11-03 g) looked for as far as that car is behind (and a body more), not 30 m: Legion's 464:168 -> 464:161, an
		# asea asking at the long merge into the left-turn bay waited for a mule 30.1 m behind it in its own lane, which
		# was queued behind a bus behind the asea: a 3-car blocker cycle. QC_OLD_BEHIND_LOOK=1: 30 m
		var behind_look := 30.0 if OLD_BEHIND_LOOK else maxf(30.0, o.pos.distance_to(here_a) + ag.front + o.front + GAP)
		if not OLD_BEHIND and _path_hit(o, here_a, behind_look, ag.j_w * 0.5 + 0.6) < INF:
			continue
		# (11-03 h) nor a car standing behind this one's body (its car-ahead rule held by this car): it cannot clear the
		# conflict first either. Legion's 7931 (151, -896), the merge at the end of the long curve 8447: a mule asking
		# there waited for a tailgater admitted from the other lane, 3 m to its side and 5 m behind, whose path ahead ran
		# into the mule's body (not through its centre, so the check above missed it): a 2-car deadlock.
		# QC_OLD_HELD_BEHIND=1: such a car holds it, as before
		if not OLD_HELD_BEHIND and o.blocker == ag and o.reason == "car_ahead" and o.v < 0.5:
			held_behind_skips += 1
			continue
		if o.j_state == J_IN:
			var c := _j_conf(ag, o)
			if c >= 0.0 and o.j_prog - o.rear < c + 0.5:
				by = o
				break
		elif by == null and (OLD_JREADY or o.j_ready) and _j_first(o, ag) and _j_conf(ag, o) >= 0.0 and (OLD_BODY or o.j_body != ag):
			by = o
			# (11-03 h) and on through the queue for an admitted car in its way: the commit below goes in past an asking
			# car, never past an admitted one. Vinewood's 4582 (360, 137): a benson committed at 8.8 m/s on its left turn,
			# the scan having stopped at an asking speedo ahead of the speedo admitted on the opposite left turn (conf 20 m,
			# not yet past it); the two met head-on in the middle. QC_OLD_COMMIT_SCAN=1: the first such car ends the scan
			if OLD_COMMIT_SCAN:
				break
	# (11-02 d) a car that can no longer stop short of its line goes in unless an admitted car's way is in its own: the
	# softer holds (the order, the exit's room, the gap, a standing body) came too late for it, and held it as an
	# asking car past its line, which the admitted cars' plans do not see (Legion's (229, -1038): a mule held at
	# 7.5 m/s 3 m short of the line rolled into the junction across a benson admitted there). QC_OLD_COMMIT=1: as before
	# (11-03 g) nor while a standing body lies in its turn's sweep (_j_body_hit): that one cannot move out of the way, so
	# the car stops at (or just past) its line instead. Vinewood's (183, 202): a benson asking at 9.1 m/s 21.6 m short of
	# its line was held for a bus standing at the bay's line in its turn's sweep; the hold's stop speed and the commit
	# test are the same 0.7 DECEL curve, its speed lagged the plan (every PLAN_DT s) and it went in on the commit with
	# 12.4 m left, its front swinging over the bus's. (Committing only at full braking instead cost 8 car-km at 40 cars:
	# cars held past their lines on the steps there.) QC_OLD_COMMIT_BODY=1: the commit sees no standing body, as before
	var body_c: Agent = null
	if not OLD_COMMIT and not OLD_COMMIT_BODY and not OLD_BODY and ds < ag.v * ag.v / (2.0 * DECEL * 0.7) - 0.5 \
			and (by == null or by.j_state != J_IN):
		body_c = _j_body_hit(ag)
		if body_c != null:
			by = body_c
			ag.j_body = body_c
			commit_body_holds += 1
	# (11-03 i) with no room past the exit, it commits only when it cannot stop at COMMIT_EXIT_K of full braking: held at
	# the 0.7 curve's stop speed, a car a plan behind that curve went in on the commit with no room to clear (36 of 150
	# commits on Legion seed 5 had no room, most needing 4.3-5 m/s2 to stop). Legion's 464:161 merge (127, -927): a mule
	# at 9.9 m/s 10.7 m short of its line (4.6 m/s2 to stop) went in behind the queue to the light at (109, -975) and
	# stood with its back in the box, the long merge's queue held behind it (seed 5's 5-car jam); Little Seoul's 4279
	# (-667, -960): a bus at 4.9 m/s 2.3 m short (5.2 m/s2) went in behind the eastbound queue, stood in the box and the
	# north- and southbound queues waited on it (the 2 gridlocks). INFERRED: the game's drivers brake hard rather than
	# block a junction. QC_OLD_COMMIT_EXIT=1: the 0.7 curve whatever the exit
	var commit_k := 0.7 if (exit_ok or OLD_COMMIT_EXIT) else COMMIT_EXIT_K
	if not OLD_COMMIT and body_c == null and ds < ag.v * ag.v / (2.0 * DECEL * commit_k) - 0.5 and (by == null or by.j_state != J_IN):
		ag.j_state = J_IN
		ag.j_prog = -j_in
		ag.j_wait_g = -1
		j_admits += 1
		j_commits += 1
		return vt
	if by == null and exit_ok:
		by = _j_gap_hit(ag)   # (11-02 d) traffic outside the junction about to cross its way
	if by == null and not OLD_BODY:
		# (11-02 c) a standing body its sweep would touch (_j_body_hit): it waits at its line, and the one standing there
		# does not wait for it in the order (its claim is set aside until that one has gone)
		by = _j_body_hit(ag)
		ag.j_body = by
	if by == null and not OLD_INNER_LINE:
		# (11-05 u) a car of this junction standing at a line inside this car's span (_j_inner_hit)
		by = _j_inner_hit(ag, j_in, j_out)
		if by != null:
			ag.j_body = by
	if by == null and (exit_ok if not OLD_JREADY else _j_exit_room(ag, j_out)):
		ag.j_state = J_IN
		ag.j_prog = -j_in
		ag.j_wait_g = -1
		j_admits += 1
		return vt
	j_waits += 1
	if not OLD_EARLY:
		# (11-02 d) and short of where its front would come within reach of an admitted car's way before its line: on
		# converging approaches (Legion's (205, -1077) merge) the line is past the point where the two ways are already a
		# body apart, and a car held at its line stood with its nose in the way of the bus admitted before it; both stopped
		# for each other until the 30 s rule
		ds = minf(ds, _j_early(ag, j_in))
	vt = _cap(ag, vt, _stop_speed(ds), "junction" if by != null else "box")
	if vt < 0.1 and by != null and ag.blocker == null:
		ag.blocker = by
	return vt

## Distance along o's path from its centre to the end of `lane` (its first piece on that lane, not a connector), INF
## when its path within MERGE_LOOK m (to that piece's start) does not take that lane.
func _path_dist_to(o: Agent, lane: int) -> float:
	_ahead_info(o)
	# (the cache's distance less what the car has driven since: AHEAD_TICKS at most)
	return float(o.lane_end_d.get(lane, INF)) - o.v * float(Engine.get_physics_frames() - o.ahead_tick) / 72.0

## What lies ahead on a car's path, kept AHEAD_TICKS physics ticks (the merge and crossing checks read every nearby
## car's; the plans are staggered over PLAN_DT, so a per-tick cache was rebuilt for nearly every car every tick: the
## overlap probe's drive cost 1.6 -> 3.8 ms a tick with 40 cars).
const AHEAD_TICKS := 7
## the merge, box and crossing rules run for cars within this of the camera (m)
const RULES_RANGE := 160.0
func _ahead_info(o: Agent) -> void:
	var tick := Engine.get_physics_frames()
	if o.ahead_tick >= 0 and tick - o.ahead_tick < AHEAD_TICKS and tick >= o.ahead_tick:
		return
	o.ahead_tick = tick
	o.lane_end_d.clear()
	var along := -o.s
	for sg in o.segs:
		if not bool(sg["connector"]):
			var ln := int(sg["lane"])
			if not o.lane_end_d.has(ln):
				o.lane_end_d[ln] = along + _seg_len(sg)
		along += _seg_len(sg)
		if along > MERGE_LOOK:
			break
	o.junction = _junction_ahead(o)

func _samples_of(o: Agent) -> Array:
	var tick := Engine.get_physics_frames()
	if o.samples_tick < 0 or tick - o.samples_tick >= AHEAD_TICKS or tick < o.samples_tick:
		o.samples_tick = tick
		o.samples = _path_samples(o)
		var box := Rect2()
		for i in o.samples.size():
			var p: Vector3 = o.samples[i][0]
			if i == 0:
				box = Rect2(p.x, p.z, 0.0, 0.0)
			else:
				box = box.expand(Vector2(p.x, p.z))
		o.samples_box = box.grow(CROSS_W)
	return o.samples

func _cap(ag: Agent, vt: float, cap: float, why: String) -> float:
	if cap < vt:
		ag.reason = why
		return cap
	return vt

func _stop_speed(d: float) -> float:
	return sqrt(maxf(2.0 * DECEL * 0.7 * maxf(d, 0.0), 0.0))

## Perf round 72 on High (6): _drive's per-car section times (extend, plan, place, lod, cost, driver) are summed over
## the tick's cars and handed to FrameProbe once per section a tick (update), not once per car: the same section totals
## in every frame, ~6 FrameProbe calls a tick instead of ~6 a car. QC_TRAFFIC_BATCH_SECTIONS=0: per car, as before.
static var BATCH_SECTIONS := OS.get_environment("QC_TRAFFIC_BATCH_SECTIONS") != "0"
## (drive perf round 11-08: "traffic.plan_phys", the physics cars' share of traffic.plan, a measurement)
const SECTIONS := ["traffic.extend", "traffic.plan", "traffic.place", "traffic.lod", "traffic.cost", "traffic.driver",
	"traffic.plan_phys"]
const S_EXTEND := 0
const S_PLAN := 1
const S_PLACE := 2
const S_LOD := 3
const S_COST := 4
const S_DRIVER := 5
const S_PLAN_PHYS := 6
var _sec_us := PackedInt64Array([0, 0, 0, 0, 0, 0, 0])
var _sec_used := PackedByteArray([0, 0, 0, 0, 0, 0, 0])

## Traffic round (11-05 n): main-thread cost, every change with identical results (converter/FORMATS.md "Traffic round
## (11-05 n)"). QC_OLD_PLACE_SAME=1: _place sets the body's transform and the wheels' bases even when they are already so.
static var OLD_PLACE_SAME := OS.get_environment("QC_OLD_PLACE_SAME") == "1"
## The other cars' positions in the plan's loops over `agents` (the car ahead, the sweep and turn guards, give way, the
## merges, the box and cross caps, the junction's body, gap, exit and chain checks, lane changes: ~20 loops of up to 40
## cars, each read a native Node3D.global_position) from Agent.pos: every car's global_position read once before the
## drive loop (update), and again after _place moves its body (the only thing that moves a car within the loop: a
## physics car moves in the physics step, between loops). The same values: identical results. Loops over a junction's
## queue or a car's blocker keep the node read (a car the player took is out of `agents` but can still be in a queue).
## QC_OLD_POS_CACHE=1: the node read everywhere, as before.
static var OLD_POS_CACHE := OS.get_environment("QC_OLD_POS_CACHE") == "1"

## Drive round 2 (user OK 11-08; the drive perf round's proposal 1): a physics car (within phys_near of the player) plans at
## the rails cars' PLAN_DT (10 Hz, staggered) instead of every frame (45-72 Hz; its plans were the bench's 27-57 ms
## traffic.plan_phys frames); its throttle / steer / brake still follow that plan's speed every frame (_drive_physics), and
## its rules' timers advance by PLAN_DT a plan (every frame they advanced PLAN_DT a frame: a stop sign's 1.5 s wait was a
## third of a second). QC_OLD_PHYS_PLAN=1: every frame, as before.
static var PHYS_PLAN_DT := OS.get_environment("QC_OLD_PHYS_PLAN") != "1"

## Drive perf round (11-08; the lead's brief: amortising the AI of far and unseen cars is allowed): a rails car further
## than FAR_PLAN_M from the camera and out of view at the frame's release test (Agent.seen) plans every FAR_PLAN_K x
## PLAN_DT (0.3 s) instead of every PLAN_DT; its rules' timers (stop signs, give way) advance by that interval. In view,
## nearer, or in physics: every PLAN_DT as before. Its body LOD / cost / driver switches keep their PLAN_DT step (a car
## coming into view has its LOD as now). Regression: test_traffic_overlap Legion seeds 5 / 23, 240 s: overlaps 1 / 1 (2 / 1
## before), deadlocks 0 / 0 (0 / 1), released stuck 0 / 0 (0 / 1). QC_OLD_FAR_PLAN=1: every car every PLAN_DT, as before.
static var OLD_FAR_PLAN := OS.get_environment("QC_OLD_FAR_PLAN") == "1"
const FAR_PLAN_M := 40.0
const FAR_PLAN_K := 3.0
var far_plans := 0   ## (measurement) plans made at the far and unseen interval
## Main-thread round (11-10): see update()'s drive loop
static var OLD_BUDGET := OS.get_environment("QC_OLD_TRAFFIC_BUDGET") == "1"
const PLAN_SLICE_US := 1500
const PLAN_HOLD_M := 25.0
const PLAN_HOLD_MAX := 2
var _plan_spent_us := 0
var _plan_cap_us := 0
var plan_holds := 0   ## (measurement) due plans held a frame
var step_holds := 0   ## (measurement) far and unseen cars' steps held a frame
## (diagnostic) QC_SLOW_PLAN_US=<us>: a plan slower than this prints a [slow_plan] line with rule_us's parts of it
static var SLOW_PLAN_US := int(OS.get_environment("QC_SLOW_PLAN_US")) if OS.has_environment("QC_SLOW_PLAN_US") else 0
const RULE_NAMES := ["merge", "box", "cross", "ahead+j", "junction", "exit", "chain", "lane_chg", "path", "queue_next", "guard"]

func _sec(k: int, us: int) -> void:
	if _sec_quiet:
		return   # (the node writes after a step on the thread: counted as traffic.apply)
	if BATCH_SECTIONS:
		_sec_us[k] += us
		_sec_used[k] = 1
	else:
		FrameProbe.add(SECTIONS[k], us)

## One car's step: plain data only (see update). What it wants written to the car's node is left on the agent for
## _drive_apply.
func _drive_calc(ag: Agent, dt: float, cam: Vector3) -> void:
	var tx := Time.get_ticks_usec()
	var ahead := _extend(ag)
	if not OLD_CHAIN_EXT and _ext_slots > 0 and ahead < CHAIN_PRE_M and ag.dist < RULES_RANGE and not ag.dead_end:
		# (drive round 2) a way on towards the chain rule's look, CHAIN_EXT_SLOTS cars a frame
		_ext_slots -= 1
		_extend(ag, CHAIN_PRE_M, 1)
	var tpl := Time.get_ticks_usec()
	_sec(S_EXTEND, tpl - tx)
	ag.plan_t -= dt
	var plan_now := ag.plan_t <= 0.0 or (ag.physics and not PHYS_PLAN_DT)
	if plan_now and _plan_cap_us > 0 and _plan_spent_us > _plan_cap_us and not ag.physics and ag.dist > PLAN_HOLD_M 			and ag.plan_late < PLAN_HOLD_MAX:
		ag.plan_late += 1
		plan_holds += 1
		plan_now = false
	if plan_now:
		ag.plan_late = 0
		var step := PLAN_DT
		if not OLD_FAR_PLAN and not ag.physics and not ag.seen and ag.dist > FAR_PLAN_M:
			step = PLAN_DT * FAR_PLAN_K
			far_plans += 1
		ag.plan_step = step
		ag.plan_t = step
		ag.side_t = PLAN_DT
		if SLOW_PLAN_US > 0 and rule_us.size() >= 10:
			var r0 := rule_us.duplicate()
			var ts0 := Time.get_ticks_usec()
			ag.vt = _target_speed(ag, step)
			var us := Time.get_ticks_usec() - ts0
			if us > SLOW_PLAN_US:
				var dd: PackedStringArray = []
				for k in rule_us.size():
					dd.append("%s %d" % [RULE_NAMES[k] if k < RULE_NAMES.size() else str(k), rule_us[k] - r0[k]])
				print("[slow_plan] %d us: %s physics %s v %.1f reason %s j %d dist %.0f segs %d agents %d | %s" % [us, ag.model, ag.physics,
					ag.v, ag.reason, ag.j_state, ag.dist, ag.segs.size(), agents.size(), ", ".join(dd)])
		else:
			ag.vt = _target_speed(ag, step)
		# (traffic sirens round 11-30: not while a siren is heard or given way to, nor moved over)
		if ag.reason == "car_ahead" and not ag.physics and ag.lc_t <= 0.0 and ag.j_state == J_NONE \
				and ag.vt < data.lane_speed(int(ag.segs[0]["lane"])) * 0.8 and not ag.sy_heard and ag.sy_mode == 0 and ag.sy_off == 0.0:
			var tlc := Time.get_ticks_usec()
			_try_lane_change(ag)
			if rule_us.size() >= 10:
				rule_us[7] += Time.get_ticks_usec() - tlc
	var tpe := Time.get_ticks_usec()
	_plan_spent_us += tpe - tpl
	_sec(S_PLAN, tpe - tpl)
	if ag.physics:
		_sec(S_PLAN_PHYS, tpe - tpl)
	var vt := ag.vt
	if vt < 0.1 and ag.v < 0.3:
		# (traffic round 11-02 b) waiting for a red light, or queued behind a car that is, is not stuck: the game's
		# junctions.xml plans have 3-5 phases of ~10 s, a red of 22-44 s, and the 30 s rule took cars out of the queues
		if OLD_STUCK_LIGHT or not _light_queued(ag):
			ag.stuck_t += dt
		elif OLD_GRID or not _grid_chain(ag):
			ag.stuck_t = 0.0
		# (11-02 d) else the clock waits: in a gridlock (its chain of blockers passes a car held by a junction for a car
		# stopped inside that junction, the cross street waiting on a queue that stands in the box) a red only pauses it.
		# Round b's exemption reset those clocks at each red, so a gridlock went on for minutes. QC_OLD_GRID=1: reset at
		# every red, as before
	else:
		ag.stuck_t = 0.0
	if lights and vt < 0.1 and ag.v > 1.0:
		stops_red += 0
	ag.lc_t -= dt
	var near_player := not ag.bike and _pl_ok and ag.pos.distance_to(_pl_pos) < phys_near
	if near_player and not ag.physics:
		ag.physics = true
		to_physics += 1
		ag.ops.append([OP_PHYS, -ag.bas.z * ag.v])
	elif ag.physics and _pl_ok and ag.pos.distance_to(_pl_pos) > phys_far \
			and ag.bas.y.dot(Vector3.UP) > 0.9 and _off_path(ag) < 3.0 and not ag.knocked:
		_to_rails(ag)
	if ag.physics and ag.knocked:
		ag.stuck_t = 0.0
		ag.in_set = 1
		ag.in_thr = 0.0
		ag.in_steer = 0.0
		ag.in_brake = 0.0 if ag.bike else 1.0
	elif ag.physics:
		if ag.woken_t >= 0.0:
			ag.woken_t += dt
			# woken for a contact that did not come: back on rails where it is (a bike's AI drive is the rails')
			if ag.bike and ag.woken_t > WOKEN_BACK_S and ag.car.impacts == 0 and ag.bas.y.dot(Vector3.UP) > 0.9:
				ag.woken_t = -1.0
				_to_rails(ag)
		if ag.physics:
			if ag.sy_off != 0.0 or ag.sy_want != 0.0:
				_sy_step(ag, maxf(ag.v, 0.0) * dt)   # (traffic sirens round 11-30)
			_drive_physics(ag, vt, dt)
	else:
		ag.v = move_toward(ag.v, vt, (ACCEL if vt > ag.v else DECEL) * dt)
		_rails_advance(ag, dt)
		if ag.sy_off != 0.0 or ag.sy_want != 0.0:
			_sy_step(ag, ag.v * dt)   # (traffic sirens round 11-30: the sideways move with the travel)
		# far cars are re-placed at a third of the tick rate (24 Hz). Perf round 72 on High (10): by the time stepped as
		# well as by the calls, so with one step a frame covering two ticks (Population: the AI once a frame) a far car
		# is still re-placed every 3 ticks' time (every other frame at 36 fps), not every 3 frames. Per tick both fire
		# on the third tick.
		ag.place_dt += dt
		ag.place_k += 1
		if ag.dist < FAR_PLACE or ag.place_k >= 3 or ag.place_dt >= FAR_PLACE_S:
			var tpc := Time.get_ticks_usec()
			_place_calc(ag, ag.place_dt)
			_sec(S_PLACE, Time.get_ticks_usec() - tpc)
			ag.place_dt = 0.0
			ag.place_k = 0
	# (an admitted car's progress through its junction: out of it once its back is past the exit)
	if ag.j_state == J_IN:
		ag.j_prog += ag.v * dt
		if ag.j_prog - ag.rear > ag.j_len:
			_j_leave(ag)
	# LOD, cost switches and the driver: with the plan (10 Hz)
	# (drive perf round 11-08: and every PLAN_DT between a far and unseen car's plans: its body's LOD keeps the 10 Hz step)
	if ag.plan_t < ag.plan_step - 0.0001 and not ag.physics:
		if ag.plan_step <= PLAN_DT:
			return
		ag.side_t -= dt
		if ag.side_t > 0.0:
			return
		ag.side_t = PLAN_DT
	ag.dist = ag.pos.distance_to(cam)
	ag.side_due = true

## A rails car's travel over `dt` at its speed: along its path, the pieces behind it dropped (each one's end kept as a
## corner of its trail, _rail_axles).
func _rails_advance(ag: Agent, dt: float) -> void:
	ag.s += ag.v * dt
	ag.odo += ag.v * dt
	while ag.segs.size() > 1 and ag.s > _seg_len(ag.segs[0]):
		ag.s -= _seg_len(ag.segs[0])
		_trail_add(ag, ag.segs[0]["a"], ag.segs[0]["b"], _seg_len(ag.segs[0]), ag.odo - ag.s)
		ag.segs.pop_front()
		ag.pops += 1
		if not bool(ag.segs[0]["connector"]):
			ag.stop_t = 0.0
	if ag.s > _seg_len(ag.segs[0]):
		ag.odo -= ag.s - _seg_len(ag.segs[0])   # (the path's end: not travelled)
		ag.s = _seg_len(ag.segs[0])

## (main thread) The node writes of the car's last _drive_calc, in the order the step made them: the hand-over to
## physics or back to the rails, a physics car's inputs, a rails car's place and wheels, then its LOD, cost, lamps and
## driver.
func _drive_apply(ag: Agent) -> void:
	var car := ag.car
	if ag.took:
		# (the player took it while the step was out: it leaves the traffic right after these writes; nothing to it)
		ag.ops.clear()
		ag.in_set = 0
		ag.pl_n = 0
		ag.pl_set = false
		ag.side_due = false
		return
	if not ag.ops.is_empty():
		for op in ag.ops:
			if int(op[0]) == OP_PHYS:
				ag.co_on = false   # (a free body from here: not carried on by a late step)
				_set_kinematic(car, false)
				car.linear_velocity = op[1]
			else:
				if car.hd != null:
					car.mass = car.hd.mass
				_set_kinematic(car, true)
		ag.ops.clear()
	if ag.in_set != 0:
		car.throttle = ag.in_thr
		car.steer = ag.in_steer
		car.brake = ag.in_brake
		if ag.in_set == 2:
			car.handbrake = ag.in_hb
		ag.in_set = 0
	if ag.pl_n > 0:
		var tpc := Time.get_ticks_usec()
		_place_apply(ag)
		_sec(S_PLACE, Time.get_ticks_usec() - tpc)
	if not ag.side_due:
		return
	ag.side_due = false
	var d := ag.dist
	var tl := Time.get_ticks_usec()
	_car_lod(ag, d)
	var tc := Time.get_ticks_usec()
	_sec(S_LOD, tc - tl)
	_car_cost(ag, d, true)
	_sec(S_COST, Time.get_ticks_usec() - tc)
	# headlights follow the clock (a car spawned in the afternoon keeps driving at night)
	var night := VehicleLamps.night_hour(hour)
	if car.lights != night:
		car.lights = night
	# the brake lamps on rails: slowing for the plan's speed, or held at a stop (the physics cars: GtaVehicle._process)
	if not ag.physics and car.model != null:
		car.model.set_lamps(car.lights, ag.vt < ag.v - 0.5 or (ag.v < 0.3 and ag.vt < 0.1), false)
	var tdv := Time.get_ticks_usec()
	if ag.seated < 0:
		ag.seated = 1 if always_seated(car) else 0
	var drive_r := DRIVER_RANGE if ag.seated == 0 else SEATED_RANGE
	if d < drive_r and ag.driver == null and peds and _driver_slots > 0:
		_driver_slots -= 1
		var ds: Dictionary = data.pop.get("driver_seats", {}).get(ag.model, {})
		ag.driver = peds.acquire_driver(str(ds.get("dict", "veh@std@ds@base")), str(ds.get("clip", "sit")))
		if ag.driver:
			ag.driver.reparent(car)
			var bone := "seat_dside_f" if car.model.bone_index("seat_dside_f") >= 0 else "seat_f"
			var seat := car.model.bone_position(bone)
			ag.driver.transform = Transform3D(Basis(), seat - Vector3(0, ag.driver.root_height, 0))
	elif d > drive_r * 1.2 and ag.driver != null:
		peds.release_driver(ag.driver)
		ag.driver = null
	_sec(S_DRIVER, Time.get_ticks_usec() - tdv)

## (traffic round 11-02 b) QC_OLD_STUCK_LIGHT=1: a car waiting at a red light counts towards the 30 s stuck rule
static var OLD_STUCK_LIGHT := OS.get_environment("QC_OLD_STUCK_LIGHT") == "1"
static var OLD_GRID := OS.get_environment("QC_OLD_GRID") == "1"

## (11-02 d) The chain of stopped blockers from ag (up to 8) has a car held by its junction ("junction" / "box") for a car
## that stands inside the junction it was admitted to: a gridlock's signature.
func _grid_chain(ag: Agent) -> bool:
	var b := ag
	for _i in 8:
		if b == null or b.blocker == null or b.v > 0.3:
			return false
		var o := b.blocker
		if (b.reason == "junction" or b.reason == "box") and o.v < 0.3 and o.j_state == J_IN and o.j_prog + o.front > 0.5 				and o.j_prog - o.rear < o.j_len:
			return true
		b = o
		if b == ag:
			return false
	return false

## Held by a red light, itself or through the chain of stopped cars ahead of it (Agent.blocker, up to LIGHT_QUEUE_HOPS).
## (traffic round 11-04 l) followed LIGHT_QUEUE_HOPS cars up the queue (8 before: Little Seoul's 3771 seed 5, a bus held
## for a red 11.8 m past its exit with nine cars queued behind it on the curve to (-660, -1030); the ninth was taken out by
## the 30 s rule as stuck). QC_OLD_LIGHT_HOPS=1: 8
static var OLD_LIGHT_HOPS := OS.get_environment("QC_OLD_LIGHT_HOPS") == "1"
const LIGHT_QUEUE_HOPS := 20
func _light_queued(ag: Agent) -> bool:
	var b := ag
	for _i in (8 if OLD_LIGHT_HOPS else LIGHT_QUEUE_HOPS):
		if b == null or b.v > 0.3:
			return false
		if b.reason == "light" or (b.reason == "box" and b.exit_light and not OLD_EXIT):
			return true
		b = b.blocker
		if b == ag:
			return false
	return false

## Back on rails where the body is (no snap onto the lane: _place takes the offset out as it rolls on).
func _to_rails(ag: Agent) -> void:
	ag.physics = false
	ag.woken_t = -1.0
	ag.has_prev = false
	ag.trail_p.clear()   # (the body drove itself: the corners behind are not where its wheels were)
	ag.trail_d.clear()
	# (the body's own yaw, car.rotation.y: Node3D's Euler angles of the local basis, read before the step)
	ag.yaw = ag.rot_y
	ag.yaw_from_body = true
	ag.v = maxf(ag.car.speed, 0.0)
	ag.sy_eff = 0.0
	ag.sy_slope = 0.0
	if not OLD_MOTION:
		ag.rail_off = ag.pos - (_pos_at(ag, 0.0) + Vector3.UP * ag.ride_h)
		if not OLD_RAIL_AXLES and ag.ax_f + ag.ax_r > 0.5:
			ag.rail_off.y -= _rail_axles(ag, _pos_at(ag, 0.0)).y   # (the height the rails pose adds there: no step up or down)
		if ag.sy_off != 0.0:
			# (traffic sirens round 11-30) the offset of a car moved over for a siren is _place's own: not left in rail_off
			var td := _pos_at(ag, 1.0) - _pos_at(ag, -minf(1.0, ag.s))
			td.y = 0.0
			ag.sy_eff = ag.sy_off * _sy_taper(ag)
			if td.length_squared() > 1e-4:
				ag.rail_off -= td.normalized().cross(Vector3.UP) * ag.sy_eff
	ag.ops.append([OP_RAILS])   # (the mass back to the handling's, the body kinematic: _drive_apply)

# -- struck traffic (TrafficKnock) ---------------------------------------------------
## a woken bike that was not struck goes back on rails after this (s)
const WOKEN_BACK_S := 1.0
## a woken parked car at rest this long is frozen again where it stands (s)
const PARKED_REST_S := 2.0
var knocks := {"woken": 0, "bikes_down": 0, "riders": 0}

## Every frozen vehicle with its collision on (within COLLIDE_NEAR of the player) that a moving vehicle is about to
## touch becomes a free body (TrafficKnock.wake).
func _wake_step(_dt: float) -> void:
	if player_node == null or not TrafficKnock.on():
		return
	var pp := player_node.global_position
	var frozen: Array[Agent] = []
	for list in [agents, parked_cars]:
		for ag in list:
			if not ag.physics and ag.car.collision_layer != 0 and ag.car.freeze and ag.car.global_position.distance_to(pp) < COLLIDE_NEAR:
				frozen.append(ag)
	if frozen.is_empty():
		return
	var movers: Array[GtaVehicle] = []
	for n in get_tree().get_nodes_in_group(GtaVehicle.GROUP):
		var c := n as GtaVehicle
		if c != null and not c.freeze and c.visible and c.is_inside_tree() and c.linear_velocity.length_squared() > 1.0 				and c.global_position.distance_to(pp) < COLLIDE_NEAR + 10.0:
			movers.append(c)
	for ag in frozen:
		var tv := Vector3.ZERO if ag.parked else -ag.car.global_basis.z * ag.v
		for m in movers:
			if m != ag.car and TrafficKnock.closing(m, ag.car, tv):
				_wake(ag)
				break

## The agent's frozen body as a free one (TrafficKnock.wake), its AI drive kept (cars) or its brakes on (parked).
func _wake(ag: Agent) -> void:
	if ag.physics:
		return
	var tv := Vector3.ZERO if ag.parked else -ag.car.global_basis.z * ag.v
	ag.physics = true
	ag.woken_t = 0.0
	ag.rest_t = 0.0
	knocks["woken"] += 1
	if not ag.parked:
		to_physics += 1
	TrafficKnock.wake(ag.car, tv, ag.driver != null)
	ag.car.hold_still = false
	if ag.parked:
		# a parked GTA V car: handbrake on and its wheels held (gameplay fixes 10-25). Before, brake 1.0: at a standstill
		# the gearbox took the footbrake for reverse (GtaVehicle._drive_force, gear < 0), so a T-boned parked car, once
		# stopped, drove itself backwards at ~7 m/s (12-14 m "slides"). hold_still: full brakes, no drive, no gear
		# change (VehicleDriver clears it when the player gets in)
		ag.car.handbrake = true
		ag.car.brake = 0.0
		ag.car.throttle = 0.0
		ag.car.hold_still = true
	if not ag.car.has_meta("qc_knock_hooked"):
		ag.car.set_meta("qc_knock_hooked", true)
		ag.car.damaged.connect(_on_car_hit.bind(ag.car))

## GtaVehicle.wake_car hook (other_mass: a contact with a frozen traffic body the look-ahead missed).
func wake_car(car: Object) -> void:
	if _put_off(wake_car.bind(car)):
		return
	finish_frame()
	for list in [agents, parked_cars]:
		for ag in list:
			if ag.car == car:
				_wake(ag)
				return

func _agent_of(car: GtaVehicle) -> Agent:
	for list in [agents, parked_cars]:
		for ag in list:
			if ag.car == car:
				return ag
	return null

## A woken vehicle took a hit (GtaVehicle.damaged: its own velocity change dv): a bike goes down and throws its rider.
func _on_car_hit(_p_local: Vector3, dv: float, car: GtaVehicle) -> void:
	if _put_off(_on_car_hit.bind(_p_local, dv, car)):
		return
	finish_frame()
	var ag := _agent_of(car)
	if ag == null or not ag.physics:
		return
	# (a struck car's driver drives on: the AI keeps it; a parked car has none)
	if not ag.bike or dv < TrafficKnock.KNOCK_DV or car.knocked_down:
		return
	ag.knocked = true
	TrafficKnock.knock_down(car)
	knocks["bikes_down"] += 1
	var rider := ag.driver
	ag.driver = null
	if rider != null:
		knocks["riders"] += 1
		# (after the physics step: the bike's velocity is the hit's outcome then)
		(func() -> void:
			if is_instance_valid(rider) and is_instance_valid(car):
				var how := TrafficKnock.throw_rider(peds, rider, car, dv)
				print("[traffic] %s struck (dv %.1f m/s): down, rider %s" % [car.model_name, dv, how])).call_deferred()

## perf round 6: drivers seated per tick (each is a ped taken from the pool and re-parented: 1-2 ms on the desktop
## proxy; several cars coming into DRIVER_RANGE together made a 2.4 ms tick)
var _driver_slots := 1

## Cost of a car on rails: no collision, contact reports or wheel / steering
## updates (GtaVehicle._process) unless it matters: collision within
## COLLIDE_NEAR m of the player (the rig bumps into it) or in physics mode;
## the wheel visuals within VISUAL_NEAR m of the camera.
const COLLIDE_NEAR := 30.0
const VISUAL_NEAR := 60.0
func _car_cost(ag: Agent, d_cam: float, step: bool = false) -> void:
	var car := ag.car
	# (from the drive step: the car's and the player's places as the step had them)
	var near_p := ag.physics
	if not near_p:
		if step:
			near_p = _pl_ok and ag.pos.distance_to(_pl_pos) < COLLIDE_NEAR
		else:
			near_p = player_node != null and car.global_position.distance_to(player_node.global_position) < COLLIDE_NEAR
	var want_layer := 1 if near_p else 0
	if car.collision_layer != want_layer:
		car.collision_layer = want_layer
		car.collision_mask = want_layer
	car.contact_monitor = ag.physics
	# GtaVehicle._process writes the hub / suspension / steering-wheel bones every
	# frame, which re-skins the whole body (40 k vertices) each frame: only in
	# physics mode; on rails _place turns the wheel nodes (no bones)
	if car.is_processing() != ag.physics:
		car.set_process(ag.physics)
	# away from the player and without a driver the body leaves the physics
	# space altogether (disable_mode REMOVE): moving a frozen body every tick
	# still updates its shapes in the broadphase
	var pm := Node.PROCESS_MODE_INHERIT if near_p or ag.driver != null else Node.PROCESS_MODE_DISABLED
	if car.process_mode != pm:
		car.disable_mode = CollisionObject3D.DISABLE_MODE_REMOVE
		car.process_mode = pm

## Body LOD for ambient cars at the data's vehicles.meta lodDistances x1 (the
## Quest path's entity LOD scale; GtaVehicleModel uses x2, the PC scale, for
## the player's car): hd (the _hi model) < d0, med < d1, low < d2, else vlow.
func _car_lod(ag: Agent, d: float) -> void:
	var m := ag.car.model
	var dists: Array = m.manifest.get("lod_distances", [15, 30, 60, 120])
	var want := "vlow"
	for i in 3:
		if d < float(dists[i]):
			want = GtaVehicleModel.LODS[i]
			break
	m.lod_override = want
	if m.lod != want:
		m.set_lod(want)

## Distance from the car to its path (for the hand-back to kinematic).
func _off_path(ag: Agent) -> float:
	var best := INF
	var p := ag.pos
	for sg in ag.segs:
		var a: Vector3 = sg["a"]
		var b: Vector3 = sg["b"]
		var ab := b - a
		var t := clampf((p - a).dot(ab) / maxf(ab.length_squared(), 0.001), 0.0, 1.0)
		var dd := p.distance_to(a + ab * t) - ag.ride_h
		if dd < best:
			best = dd
			if ag.segs[0] != sg:
				pass
	return best

## On rails: position on the path, yaw along it (smoothed), pitch from the
## slope, wheels spun by the distance travelled and steered by the turn rate.
func _place(ag: Agent, dt: float) -> void:
	_read_pose(ag)
	_place_calc(ag, dt)
	_place_apply(ag)

## The place's arithmetic (plain data): the body's transform, steer and roll into the agent (pl_*).
func _place_calc(ag: Agent, dt: float) -> void:
	var p := _pos_at(ag, 0.0)
	var cur_yaw := ag.yaw
	var pitch := 0.0
	var new_yaw := cur_yaw
	# (traffic sirens round 11-30) a car moving over for a siren: its offset beside the path (taken out before a turn and
	# back in after it: _sy_taper) and its heading off the path's by the slope it moves over at since its last place
	var sy_eff := 0.0
	var sy_yaw := 0.0
	if ag.sy_off != 0.0 or ag.sy_eff != 0.0:
		sy_eff = ag.sy_off * _sy_taper(ag)
		var ds_sy := maxf(ag.v, 0.0) * dt
		if ds_sy > 0.001:
			ag.sy_slope = (sy_eff - ag.sy_eff) / ds_sy
		elif dt > 0.0:
			ag.sy_slope = 0.0
		ag.sy_eff = sy_eff
		sy_yaw = -atan(ag.sy_slope)
	elif ag.sy_slope != 0.0:
		ag.sy_slope = 0.0
	var pdir := Vector3.ZERO
	if not OLD_MOTION and not LAG_YAW:
		# stability round 14 (the 10-21 playtest: traffic weaving, crossing lanes sideways): the body's heading is the
		# path's own direction between where its rear and front wheels are on it (a car whose wheels follow the
		# path), a function of the distance travelled only. It was the direction to a point 3 m ahead, eased in
		# with dt and capped at the tightest turn's yaw per metre: on a sharp junction curve the position followed
		# the path while the heading lagged (cars moving 50-100 deg off their heading), then caught up (yaw-rate
		# reversals at speed: the weave). A car standing still keeps its heading (no turning on the spot); after the
		# physics hand-over the body's own heading blends into the path's over RAIL_BLEND_M of travel (yaw_off).
		var h := clampf(ag.wb * 0.5, 0.8, 2.0)
		var front := _pos_at(ag, h)
		var rear := _pos_at(ag, -minf(h, ag.s))
		var dir := front - rear
		if dir.length() < 0.05:
			dir = -ag.bas.z
		dir = dir.normalized()
		pdir = dir
		pitch = asin(clampf(dir.y, -0.5, 0.5))
		var path_yaw := atan2(-dir.x, -dir.z)
		if ag.yaw_from_body:
			ag.yaw_from_body = false
			ag.yaw_off = angle_difference(path_yaw, cur_yaw)
		if ag.yaw_off != 0.0 and dt > 0.0:
			ag.yaw_off = move_toward(ag.yaw_off, 0.0, maxf(ag.v, 0.5) * dt / RAIL_BLEND_M)
		var aim := path_yaw + ag.yaw_off
		if sy_yaw != 0.0:
			aim += sy_yaw
		# eased in by the distance rolled (YAW_DIST_M), not by time: the same at any frame rate, nothing while standing,
		# the polyline's small kinks smoothed (a yaw-rate pulse at each, the weave counted as reversals)
		if dt > 0.0:
			var ds := maxf(ag.v, 0.0) * dt
			var k := 1.0 - exp(-ds / YAW_DIST_M)
			# and never faster than a turn of YAW_MIN_R (a car turns only as it rolls: no spin at a crawl)
			var step := angle_difference(cur_yaw, aim) * k
			if ag.v < YAW_CAP_V:
				step = clampf(step, -ds / YAW_MIN_R, ds / YAW_MIN_R)
			new_yaw = cur_yaw + step
		else:
			new_yaw = aim
	else:
		var ahead := _pos_at(ag, 3.0)
		var behind := _pos_at(ag, -0.5) if ag.s > 0.5 else p
		var dir := ahead - behind
		if dir.length() < 0.01:
			dir = -ag.bas.z
		dir = dir.normalized()
		pdir = dir
		var yaw := atan2(-dir.x, -dir.z)
		pitch = asin(clampf(dir.y, -0.5, 0.5))
		new_yaw = lerp_angle(cur_yaw, yaw, clampf(dt * 6.0, 0.0, 1.0)) if dt > 0.0 else yaw
	if dt > 0.0 and LAG_YAW and not OLD_MOTION:
		# a car turns only as it rolls (10-20 headset: "cars rotating in place"): at most the yaw of its tightest
		# turn over the distance it moved (wheelbase / tan(full lock), YAW_TURN_R at least). Until this fix a car
		# stopped at a stop line swung round on the spot towards the junction turn 3 m ahead, and one put back on its
		# lane after the physics hand-over turned to the lane's heading where it stood
		var max_step := ag.v * dt / maxf(ag.wb / tan(0.6), YAW_TURN_R)
		new_yaw = cur_yaw + clampf(angle_difference(cur_yaw, new_yaw), -max_step, max_step)
	# (traffic sirens round 11-30) moved over beside its path (level: the path's height stays the body's)
	if sy_eff != 0.0:
		var pr := Vector3(pdir.x, 0.0, pdir.z)
		if pr.length_squared() > 1e-6:
			p += pr.normalized().cross(Vector3.UP) * sy_eff
	# never crabbing: the heading stays within SIDE_MAX_DEG of the way the body actually moves this tick (playtest
	# 2026-10-22: a traffic bike crossed a junction broadside; traffic_motion_check counted bikes and cars 35-57 deg
	# off their heading where a connector's last short segment kinks into the next lane, the eased heading lagging
	# the position). INFERRED: the game's vehicles never slide sideways on their paths.
	if not OLD_MOTION and dt > 0.0 and ag.v > 1.0:
		var mv := p + ag.rail_off - ag.prev_p
		mv.y = 0.0
		if ag.has_prev and mv.length() > 0.02:
			var mv_yaw := atan2(-mv.x, -mv.z)
			var off := angle_difference(mv_yaw, new_yaw)
			var lim := deg_to_rad(SIDE_MAX_DEG)
			# traffic weave round: not when the body moved back against its heading (a junction curve's short piece that
			# runs back where the next lane starts behind the turn: 72 places on the island): the clamp swung the car
			# round 150-180 deg for a tick (up to 11,000 deg/s in traffic_weave_sweep) and back
			if absf(off) > lim and (OLD_WEAVE or absf(off) < REVERSE_OFF):
				new_yaw = mv_yaw + clampf(off, -lim, lim)
	ag.prev_p = p + ag.rail_off
	ag.has_prev = true
	var yaw_rate := angle_difference(cur_yaw, new_yaw) / maxf(dt, 0.001)
	ag.yaw = new_yaw
	# the offset left by the physics hand-over (the car where the body was, not snapped onto the lane) dies away
	# as it rolls on (RAIL_BLEND_M of travel per metre of offset)
	if ag.rail_off != Vector3.ZERO and dt > 0.0:
		ag.rail_off = ag.rail_off.move_toward(Vector3.ZERO, maxf(ag.v, 0.5) * dt / RAIL_BLEND_M)
	# bikes lean into the turn (playtest 2026-10-22: a traffic bike turned across the junction bolt upright, its bars
	# straight): the balanced lean of the turn it follows, tan(lean) = v x yaw rate / g, at most the handling's
	# fMaxBankAngle, eased (BIKE_LEAN_TAU), about the tyres' line on the road (the rider leans with the body)
	var roll := 0.0
	if ag.bike and not OLD_MOTION:
		var want := clampf(atan(ag.v * yaw_rate / VehicleHandling.G), -ag.bank, ag.bank) if ag.v > 1.0 else 0.0
		if dt > 0.0:
			ag.lean = lerpf(ag.lean, want, 1.0 - exp(-dt / BIKE_LEAN_TAU))
		roll = ag.lean
	# (bouncing rigs 11-11) the pitch and the height of a body whose axles are on the path: see _rail_axles
	var lift := 0.0
	if not OLD_RAIL_AXLES and not OLD_MOTION and ag.ax_f + ag.ax_r > 0.5:
		var pa := _rail_axles(ag, p)
		pitch = pa.x
		lift = pa.y
	# the traffic node sits at the origin: the local transform is the global one
	var bas := Basis.from_euler(Vector3(pitch, new_yaw, roll))
	var xf := Transform3D(bas, p + (bas.y if roll != 0.0 else Vector3.UP) * ag.ride_h + ag.rail_off + Vector3(0.0, lift, 0.0))
	# (traffic round 11-05 n) a car standing still (v 0: nothing moved along the path) is placed where it already is: the
	# set is left out when the body is there already (Transform3D ==, exact: the same body, the same physics state; each
	# set re-sent the body to the physics server and every mesh of it to the renderer). A moving car is set as before
	# (the test would only add a read). QC_OLD_PLACE_SAME=1: set every time, as before
	var still := not OLD_PLACE_SAME and ag.v == 0.0
	# (the body's transform is pos / bas: the traffic node sits at the origin, and both are read from the node before
	# the step and set here with it)
	if not still or Transform3D(ag.bas, ag.pos) != xf:
		ag.pl_set = true
		ag.pl_xf = xf
		ag.pos = xf.origin
		ag.bas = xf.basis
	ag.pl_co_n = 0
	if not OLD_COAST_LINE and not OLD_RAIL_AXLES and not OLD_MOTION and ag.pl_set and ag.v > 1.0 and ag.dist < COAST_PATH_M \
			and ag.ax_f + ag.ax_r > 0.5:
		var reach := ag.v * COAST_MAX_S
		ag.pl_co1 = _pose_ahead(ag, reach * 0.5, roll, sy_eff)
		ag.pl_co2 = _pose_ahead(ag, reach, roll, sy_eff)
		ag.pl_co_n = 2
	var steer := clampf(atan(yaw_rate * ag.wb / maxf(ag.v, 1.0)), -0.6, 0.6) if ag.v > 0.2 else 0.0
	ag.pl_n += 1
	ag.pl_still = still
	ag.pl_steer = steer
	ag.pl_vis = ag.dist < VISUAL_NEAR
	if ag.pl_vis:
		ag.pl_spin += ag.v * dt

## Bouncing rigs (11-11; the 11-11 play video: oncoming trucks nose-up with their wheels off the road). On rails the
## body stood with its origin on the path and the pitch of the path's piece under the origin (the path 2 m ahead
## against the path up to 2 m behind, never behind the start of the piece it is on). A car's origin is between its
## axles, 1.3 m from each; a truck's is under its cab (the pounder: front axle 3.3 m ahead, the rear pair 5.1 m
## behind, the tail 7.5 m behind). Where the road's slope changes at a path node the whole body took the new slope
## as its origin passed the node, its far axle left on the old slope: in the air over a crest, in the road in a dip,
## and the pitch changed within 2 m of travel (at 25 m/s: 0.08 s, one or two frames at 20 fps). Measured
## (test_rail_axles, 6 % slope changes): the pounder's wheel line 0.30 m off the road and 2.1 deg off its pitch, the
## bus 0.22 m, the packer 0.17 m, an asea 0.08 m; on the Great Ocean Highway (rig_bounce, 45 fps) a bus 0.60 m and
## 4.5 deg, 0.28 m at the 95th percentile. Now the body stands as a body whose axles are on the
## path: the front axle's point on the path ahead, the rear axles' (their middle) on the path behind (the piece
## it is on, then the corners it has passed: Agent.trail_p), the pitch the line between them, the origin on that
## line. A function of the distance travelled only, as the heading: the same at any frame rate. The place in plan
## and the heading are as before (the rules' gaps, sweeps and stop lines are unchanged), and a car with its origin
## between close axles stands within centimetres of where it did. Vehicles without a front and a rear axle
## (ax_f + ax_r <= 0.5: none of the game's road vehicles) keep the old pose. QC_OLD_RAIL_AXLES=1: the old pose.
static var OLD_RAIL_AXLES := OS.get_environment("QC_OLD_RAIL_AXLES") == "1"
const RAIL_TRAIL_M := 16.0   ## the path kept behind the car (the longest rear overhang of the axles: the bus's 8 m, twice)

## The axles' distances from the origin along the body (Agent.ax_f ahead, ax_r behind).
static func _set_axles(ag: Agent) -> void:
	var zf := 0.0
	var nf := 0
	var zr := 0.0
	var nr := 0
	for w in ag.car.wheels:
		var z := float((w["pos"] as Vector3).z)
		if bool(w["front"]):
			zf += z
			nf += 1
		else:
			zr += z
			nr += 1
	if nf == 0 or nr == 0:
		ag.ax_f = -1.0
		ag.ax_r = -1.0
		return
	ag.ax_f = -zf / nf
	ag.ax_r = zr / nr

## A corner the car has passed (`b`, at `d` m of its travel; `a`, `piece` m before it, starts an empty trail).
static func _trail_add(ag: Agent, a: Vector3, b: Vector3, piece: float, d: float) -> void:
	if ag.trail_d.is_empty():
		ag.trail_p.append(a)
		ag.trail_d.append(d - piece)
	ag.trail_p.append(b)
	ag.trail_d.append(d)
	while ag.trail_d.size() > 2 and ag.trail_d[1] < d - RAIL_TRAIL_M:
		ag.trail_p.remove_at(0)
		ag.trail_d.remove_at(0)

## The path's point `d` m behind the car (d > 0): on the piece it is on, else on the corners it has passed; further
## back than they reach (a car just spawned or just back on rails), the line of the oldest piece known carried on.
func _pos_behind(ag: Agent, d: float) -> Vector3:
	var n := ag.trail_d.size()
	if d <= ag.s or n == 0:
		return _pos_at(ag, -d)
	var want := ag.odo - d
	if want >= ag.trail_d[n - 1]:
		return _pos_at(ag, -d)
	for i in range(n - 2, -1, -1):
		if ag.trail_d[i] <= want:
			var span := ag.trail_d[i + 1] - ag.trail_d[i]
			return ag.trail_p[i].lerp(ag.trail_p[i + 1], (want - ag.trail_d[i]) / maxf(span, 0.001))
	var back := (ag.trail_p[0] - ag.trail_p[1]) if n >= 2 else ((ag.segs[0]["a"] as Vector3) - (ag.segs[0]["b"] as Vector3))
	if back.length() < 0.001:
		return ag.trail_p[0]
	return ag.trail_p[0] + back.normalized() * (ag.trail_d[0] - want)

## The path's point `off` m ahead of the car (behind it when negative).
func _path_pt(ag: Agent, off: float) -> Vector3:
	return _pos_at(ag, off) if off >= 0.0 else _pos_behind(ag, -off)

## The rails pose of a body on its axles, its origin `off` m further along the path at the point `p`: Vector2(pitch
## (rad, + nose up), the origin's height above `p` (m)).
func _rail_axles(ag: Agent, p: Vector3, off: float = 0.0) -> Vector2:
	var fa := _path_pt(ag, off + ag.ax_f)
	var ra := _path_pt(ag, off - ag.ax_r)
	var run := Vector2(fa.x - ra.x, fa.z - ra.z).length()
	var wb := ag.ax_f + ag.ax_r
	if run < wb * 0.25:
		# (the path doubles back under the body, a hairpin connector: the path's own slope at the origin)
		var h := clampf(wb * 0.5, 0.8, 2.0)
		var dir := _pos_at(ag, off + h) - _pos_at(ag, off - minf(h, ag.s + off))
		return Vector2(asin(clampf(dir.normalized().y, -0.5, 0.5)) if dir.length() > 0.05 else 0.0, 0.0)
	return Vector2(clampf(atan2(fa.y - ra.y, run), -PI / 6.0, PI / 6.0), ra.y + (fa.y - ra.y) * ag.ax_r / wb - p.y)

## Bouncing rigs (11-11): a late step's cars follow their paths. A step that is not back at its frame's join left its
## cars carried on in a straight line along the body's forward axis at the speed they had (_coast, up to COAST_MAX_S;
## and the late step's own places moved on the same way, _place_apply): at 25 m/s that is up to 12 m straight on,
## off a bend sideways and off a crest or into a dip by the slope's change x the distance (6 % to level: 0.4 m at
## 0.25 s, 0.75 m at 0.5 s), with the pitch and heading frozen, and back onto the path when the step came in: with
## steps late in a third of the frames (the 11-11 session at 17-30 fps) the traffic near the player hopped. Now each
## placement within COAST_PATH_M of the camera also works out where the path puts the body COAST_MAX_S / 2 and
## COAST_MAX_S on at its speed (the same pose rule: _rail_axles, the heading the path's between the wheels), and a
## late step's frames draw the body between those places (position along the two chords, the rotation turned with
## it). Further cars and standing ones as before. With every step back in time nothing differs.
## QC_OLD_COAST_LINE=1: the straight line, as before.
static var OLD_COAST_LINE := OS.get_environment("QC_OLD_COAST_LINE") == "1"
const COAST_PATH_M := 120.0

## The body's rails place `d` m further along its path (roll: its lean now; side: its offset beside the path for a siren,
## m to the right: traffic sirens round 11-30).
func _pose_ahead(ag: Agent, d: float, roll: float, side: float = 0.0) -> Transform3D:
	var p := _pos_at(ag, d)
	var h := clampf(ag.wb * 0.5, 0.8, 2.0)
	var dir := _pos_at(ag, d + h) - _path_pt(ag, d - h)
	var yaw := atan2(-dir.x, -dir.z) if Vector2(dir.x, dir.z).length() > 0.05 else ag.yaw
	if side != 0.0 and Vector2(dir.x, dir.z).length() > 0.05:
		p += Vector3(dir.x, 0.0, dir.z).normalized().cross(Vector3.UP) * side
	var pa := _rail_axles(ag, p, d)
	var bas := Basis.from_euler(Vector3(pa.x, yaw, roll))
	return Transform3D(bas, p + (bas.y if roll != 0.0 else Vector3.UP) * ag.ride_h + ag.rail_off + Vector3(0.0, pa.y, 0.0))

## The place `age` s on from x0 through x1 (COAST_MAX_S / 2 on) and x2 (COAST_MAX_S on); past x2 straight on.
static func _coast_pose(x0: Transform3D, x1: Transform3D, x2: Transform3D, age: float) -> Transform3D:
	var f := age / (COAST_MAX_S * 0.5)
	if f <= 1.0:
		return Transform3D(x0.basis.slerp(x1.basis, clampf(f, 0.0, 1.0)), x0.origin.lerp(x1.origin, f))
	return Transform3D(x1.basis.slerp(x2.basis, clampf(f - 1.0, 0.0, 1.0)), x1.origin.lerp(x2.origin, f - 1.0))

## (main thread) The place written to the car: its transform, steer and speed, its wheels and a bike's bars.
func _place_apply(ag: Agent) -> void:
	var car := ag.car
	var n := ag.pl_n
	ag.pl_n = 0
	if ag.pl_set:
		ag.pl_set = false
		ag.co_vel = -ag.pl_xf.basis.z * ag.v
		ag.co_pos = ag.pl_xf.origin
		ag.co_t = _st_end_t
		ag.co_on = true
		ag.co_n = ag.pl_co_n
		if ag.co_n == 2:
			ag.co_x0 = ag.pl_xf
			ag.co_x1 = ag.pl_co1
			ag.co_x2 = ag.pl_co2
		if _apply_adv > 0.0:
			# (a step back late: the car where it is by now, its place plus the frames since at its speed)
			if ag.co_n == 2:
				car.transform = _coast_pose(ag.co_x0, ag.co_x1, ag.co_x2, _apply_adv)
			else:
				var xl := ag.pl_xf
				xl.origin += ag.co_vel * _apply_adv
				car.transform = xl
		else:
			car.transform = ag.pl_xf
	var steer := ag.pl_steer
	var still := ag.pl_still
	car.steer_angle = -steer
	car.speed = ag.v
	var vis := ag.pl_vis
	var roll := ag.pl_spin
	ag.pl_spin = 0.0
	if not vis or n <= 0:
		return
	var rest := ag.rest
	var m := car.model
	for i in car.wheels.size():
		var w: Dictionary = car.wheels[i]
		w["travel"] = rest
		w["steer"] = -steer if w["front"] else 0.0
		w["spin"] = fposmod(float(w["spin"]) + roll / float(w["radius"]), TAU)
		# the wheel nodes only (GtaVehicleModel.set_wheel without the bones)
		if vis and i < m.wheel_nodes.size():
			if not still:
				m.wheel_nodes[i].basis = Basis(Vector3.UP, -float(w["steer"]))
				m.wheel_spin[i].basis = Basis(Vector3.RIGHT, -float(w["spin"]))
			else:
				# (11-05 n: standing still, as GtaVehicleModel.set_wheel's SKIP_SAME: a wheel already turned so is left alone)
				var wb := Basis(Vector3.UP, -float(w["steer"]))
				if m.wheel_nodes[i].basis != wb:
					m.wheel_nodes[i].basis = wb
				var sb := Basis(Vector3.RIGHT, -float(w["spin"]))
				if m.wheel_spin[i].basis != sb:
					m.wheel_spin[i].basis = sb
	# a bike's handlebars and upper forks turn with its front wheel (GtaVehicle._process does it in physics mode; on
	# rails its _process is off): the bones re-skin the bike's body, so only when the turn changed (bikes are small)
	if ag.bike and absf(car.steer_angle - float(car.get_meta("bars", 0.0))) > 0.004:
		car.set_meta("bars", car.steer_angle)
		m.set_handlebars(car.steer_angle)

## A bike's fMaxBankAngle (its handling's CBikeHandlingData), rad.
static func _bank_of(car: GtaVehicle) -> float:
	var b: Variant = car.hd.bike if car.hd != null else {}
	return deg_to_rad(float((b as Dictionary).get("fMaxBankAngle", 38.0)) if b is Dictionary else 38.0)

## Full physics: pure pursuit on the path, throttle / brake from the speed error.
func _drive_physics(ag: Agent, vt: float, _dt: float) -> void:
	var car := ag.car
	var v := car.speed
	ag.v = maxf(v, 0.0)
	# advance s along the path to the car's projection
	var p := ag.pos
	for _k in 4:
		var sg: Dictionary = ag.segs[0]
		var a: Vector3 = sg["a"]
		var b: Vector3 = sg["b"]
		var ab := b - a
		var t := (p - a).dot(ab) / maxf(ab.length_squared(), 0.001)
		ag.s = clampf(t, 0.0, 1.0) * ab.length()
		if t > 1.0 and ag.segs.size() > 1:
			ag.segs.pop_front()
			ag.pops += 1
			_extend(ag)
		else:
			break
	var look := maxf(6.0, v * 0.6)
	var target := _pos_at(ag, look)
	if ag.sy_off != 0.0:
		# (traffic sirens round 11-30) moved over for a siren: the pursuit's point beside the path by the offset
		var td := _pos_at(ag, look + 1.0) - _pos_at(ag, look - 1.0)
		td.y = 0.0
		if td.length_squared() > 1e-4:
			target += td.normalized().cross(Vector3.UP) * (ag.sy_off * _sy_taper(ag))
	var local := Transform3D(ag.bas, ag.pos).affine_inverse() * target
	var alpha := atan2(local.x, -local.z)
	var wb := 2.7
	if car.wheels.size() >= 2:
		wb = absf(float(car.wheels[0]["pos"].z) - float(car.wheels[-1]["pos"].z))
	var delta := atan(2.0 * wb * sin(alpha) / look)
	# the tyres act on steer_tyre_k of the wheel angle at speed (GtaVehicle._update_steer, the player's high-speed
	# steering fit): the AI asks for the wheel angle that gives the pursuit's turn (until the 10-20 fix it asked for
	# the kinematic angle, ran wide of its lane at speed and swung back: the zig-zag)
	if not OLD_MOTION:
		delta /= maxf(car.hd.steer_tyre_k(maxf(v, 0.0)), 0.2)
	# (the inputs are written to the car by _drive_apply)
	ag.in_set = 2
	ag.in_steer = clampf(delta / maxf(car.hd.steer_lock, 0.01), -1.0, 1.0)
	var e := vt - v
	ag.in_thr = clampf(e * 0.4 + 0.1, 0.0, 1.0) if e > -0.3 else 0.0
	var stopped := vt < 0.1 and v < 0.5
	ag.in_brake = clampf(-e * 0.4, 0.0, 1.0) if e < -0.6 else 0.0
	# held at a standstill on the handbrake (the footbrake at rest selects reverse: GtaVehicle._update_gearbox)
	ag.in_hb = stopped and not OLD_MOTION
	if OLD_MOTION and stopped:
		ag.in_brake = 1.0
	if car.gear < 0:
		ag.in_brake = 0.0

func counts() -> Dictionary:
	if _st_pending and not OLD_JOIN_WAIT and not _counts_last.is_empty() and not join_frame(0, true):
		return _counts_last.duplicate()   # (a step is out and not back: the last step's counts)
	finish_frame()
	var c := {"cars": agents.size(), "physics": 0, "stopped": 0, "drivers": 0, "parked": parked_cars.size(),
		"lane_changes": lane_changes, "bikes": 0}
	for ag in agents:
		if ag.physics:
			c["physics"] += 1
		if ag.v < 0.3:
			c["stopped"] += 1
		if ag.driver:
			c["drivers"] += 1
		if ag.bike:
			c["bikes"] += 1
	_counts_last = c.duplicate()
	return c

# -- traffic sirens round (11-30) ---------------------------------------------------------------------------------------
## The user's 11-30 headset play: driving police3 with its siren on, the traffic did not react. In the game the traffic
## gives way to an emergency vehicle running its siren, the player's or the AI's (converter/FORMATS.md "Traffic sirens
## round (11-30)"). Every vehicle whose SirenLights is on (lights shown and wailing: SirenLights.live, read before the
## step by _read_sirens) is heard by the traffic cars within SY_HEAR_M (the siren's own shocking event's audio reaction
## range, shockingevents.ymt) when it is moving (SY_EV_MIN_V). Each car's plan (_siren_plan, on the traffic's thread):
##   pull over   one coming up behind it the same way, in its way (within SY_CORRIDOR_M of its line) and closing on it
##               (or within SY_CLOSE_M): the car moves over to the right of its lane (the kerb lane: to the road's edge
##               less PopData.KERB_GAP; another lane: SY_LANE_GAP short of its line), clear of the peds, parked and
##               standing cars there (_sy_room), braking at SY_DECEL to SY_CRAWL_V until it is over, then to a stop; a
##               car more than SY_LEFT_M left of the line lets it by on its right (it stops where it is). Held until
##               the vehicle's back is past its front (SY_PASS_M); then no faster than it is for SY_RESUME_S, then it
##               moves off and back onto its path.
##   oncoming    one coming at it (opposite headings) within SY_ONC_W of its line, its lights seen within SY_ONC_SEE_M:
##               down to SY_ONC_V and over to the right as above, until they have passed, then SY_RESUME_S.
##   junction    a car short of its junction's line (_junction_cap) holds at the line while one is heard coming through
##               that junction (_siren_j), if it can still stop there; one in the junction goes on out. A car whose line
##               is within SY_J_NEAR_M does not move over (it holds at the line).
## The sideways move follows the travel (_sy_step: three easing stages over max(v x SY_TAU, SY_L_MIN) m each, an
## S-curve with no jerk at its ends; a standing car never slides), drawn by _place (rails, the heading turned by its
## slope) or steered by the AI driver (physics), taken out before a turn piece and brought back after it (_sy_taper).
## No lane changes while a siren is heard. A car stopped SY_MAX_HOLD_S for a siren that does not come by gives up and
## ignores sirens SY_IGNORE_S. QC_OLD_SIREN_YIELD=1: no reaction, as before.
static var OLD_SIREN_YIELD := OS.get_environment("QC_OLD_SIREN_YIELD") == "1"
const SY_HEAR_M := 30.0       ## CEventShockingSiren AudioReactionRange (x64a.rpf data/tune/shockingevents.ymt); INFERRED: drivers too
const SY_LEVEL_M := 4.0       ## m apart in height: another level (a bridge, a flyover), not heard as on this road
const SY_EV_MIN_V := 2.0      ## m/s: a siren slower than this is standing; no one gives way to it (INFERRED)
const SY_SAME_DOT := 0.7      ## heading dot over this: the same way; under minus this: oncoming (~45 deg either side)
const SY_CORRIDOR_M := 4.0    ## m either side of its line: in its way (its lane, and the next lanes' near halves) (INFERRED)
const SY_LEFT_M := 1.0        ## m left of its line: it passes on the car's right; the car stops but does not move over
const SY_PASS_M := 3.5        ## m its centre past the car's front: gone by (a car's rear overhang and a margin)
const SY_CLOSE_M := 15.0      ## m: this near behind, a car gives way even to one not closing on it (INFERRED)
const SY_ONC_W := 12.0        ## m to its left: the oncoming lanes of a four-lane road
const SY_ONC_SEE_M := 60.0    ## m: an oncoming one's lights are seen this far ahead (INFERRED; heard only within SY_HEAR_M)
const SY_ONC_V := 5.0         ## m/s an oncoming car slows to (INFERRED)
const SY_RESUME_S := 1.0      ## s after it has gone by (or its siren stopped) before a car moves off (INFERRED)
const SY_MAX_HOLD_S := 15.0   ## s stopped for a siren that does not come by: given up (INFERRED; no stand-off)
const SY_IGNORE_S := 10.0     ## s sirens are then not reacted to
const SY_DECEL := DECEL * 0.7 ## m/s2: the braking of a car giving way (the stop curve the traffic brakes on for a light)
const SY_CRAWL_V := 2.0       ## m/s: a car pulling over rolls on at least this until it is over (then stops) (INFERRED)
const SY_OVER_M := 0.15       ## m short of its offset: over
const SY_TAU := 0.4           ## s: each of the sideways move's three easing stages over the travel of this long at its speed ...
const SY_L_MIN := 2.0         ## ... and over at least this many metres (a ~2 m/s2 peak sideways at 12.5 m/s, 4.5 deg off its lane)
const SY_LANE_GAP := 0.5      ## m a car not in the kerb lane keeps from its lane's line
const SY_J_NEAR_M := 20.0     ## m: a car this near its junction's line holds there rather than move over
const SY_J_CLEAR_M := 12.0    ## m: the siren this far past a junction's line has gone through it (INFERRED)
const SY_J_LAT_M := 20.0      ## m: its line passes within this of the junction line's point: it comes through that junction
const SY_TAPER_TURN := 0.35   ## rad: a turn piece (the turn rule's); the offset is out by SY_TAPER_GAP before one ...
const SY_TAPER_M := 10.0      ## ... taken out over this
const SY_TAPER_GAP := 1.0
const SY_PED_CLEAR := 0.7     ## m kept between a car's side and a ped's body (0.3 m)
const SY_CAR_CLEAR := 0.4     ## m kept from the side of a parked or another car
var siren_yields := 0         ## (measurement) cars that began to give way (pull over / oncoming)
var siren_j_holds := 0        ## (measurement) car-plans held at a junction's line for a siren
var siren_us := 0             ## (measurement) the traffic's thread's time in _siren_plan

## One plan's look for sirens (the traffic's thread; `step` the plan's interval, `here` / `fwd` the car's place and
## heading): the mode, the offset to move to (sy_want) and the speed it leaves the car (sy_cap).
func _siren_plan(ag: Agent, step: float, here: Vector3, fwd: Vector3) -> void:
	ag.sy_heard = false
	ag.sy_cap = INF
	if ag.sy_ign > 0.0:
		ag.sy_ign -= step
	var pull := false
	var onc := false
	var keep := false
	# (a driver fleeing a shooting does not stop for anyone: VehicleHits)
	if ag.sy_ign <= 0.0 and not ag.wreck and not ag.knocked and ag.car.flee_until_ms <= Time.get_ticks_msec():
		for i in _em_pos.size():
			if _em_car[i] == ag.car:
				continue
			var rel := here - _em_pos[i]
			if absf(rel.y) > SY_LEVEL_M:
				continue
			rel.y = 0.0
			var ev := _em_v[i]
			var d2 := rel.length_squared()
			if ev < SY_EV_MIN_V or d2 > SY_ONC_SEE_M * SY_ONC_SEE_M:
				continue
			var heard := d2 <= SY_HEAR_M * SY_HEAR_M
			ag.sy_heard = ag.sy_heard or heard
			var ef := _em_fwd[i]
			var along := rel.dot(ef)   ## how far ahead of it the car is, along its heading
			var lat := rel.dot(ef.cross(Vector3.UP))   ## and to its right
			var head := fwd.dot(ef)
			if head > SY_SAME_DOT:
				if heard and along > -(ag.front + SY_PASS_M) and absf(lat) < SY_CORRIDOR_M and (along < SY_CLOSE_M or ev * head > ag.v + 0.5):
					pull = true
					keep = keep or lat < -SY_LEFT_M
			elif head < -SY_SAME_DOT and along > 0.0 and lat < SY_CORRIDOR_M and lat > -SY_ONC_W:
				onc = true   # (its lights seen ahead: SY_ONC_SEE_M)
	if pull or onc:
		if ag.sy_mode == 0:
			siren_yields += 1
		ag.sy_mode = 1 if pull else 2
		ag.sy_t = 0.0
	elif ag.sy_mode != 0:
		ag.sy_t += step
		if ag.sy_t >= SY_RESUME_S:
			ag.sy_mode = 0
	if ag.sy_mode == 0:
		ag.sy_hold_t = 0.0
		ag.sy_want = 0.0
		return
	if ag.v < 0.3:
		ag.sy_hold_t += step
		if ag.sy_hold_t > SY_MAX_HOLD_S:
			ag.sy_mode = 0
			ag.sy_hold_t = 0.0
			ag.sy_ign = SY_IGNORE_S
			ag.sy_want = 0.0
			return
	# where to: the right of its lane, clear of what stands there; not when it is passed on its right, nor near or in a
	# junction (it holds at the line), nor on a turn piece; once it has gone by (the resume's wait), where it is going
	var drift := ag.v * float(Engine.get_physics_frames() - ag.j_tick) / 72.0
	var near_j := ag.j_state == J_IN or (ag.jg >= 0 and ag.j_in - drift < SY_J_NEAR_M)
	var edge := _sy_edge(ag)
	if ag.sy_t > 0.0:
		ag.sy_want = clampf(ag.sy_want, 0.0, edge)
	elif keep or near_j:
		ag.sy_want = clampf(ag.sy_off, 0.0, edge)
	elif edge > 0.0:
		var p0 := _pos_at(ag, 0.0)
		var pd := _pos_at(ag, 6.0) - p0
		pd.y = 0.0
		pd = pd.normalized() if pd.length_squared() > 0.01 else fwd
		ag.sy_want = clampf(_sy_room(ag, p0, pd), 0.0, edge)
	else:
		ag.sy_want = 0.0
	# how fast: pulling over, on until the move is done and stopping as it ends, held there until it has gone by; then no
	# faster than it was (no braking on behind it) for SY_RESUME_S; oncoming, down to SY_ONC_V. Never braking harder than
	# SY_DECEL for it (the other rules may)
	var cap := 0.0
	if ag.j_state == J_IN and ag.j_prog + ag.front >= 0.0:
		return   # (in a junction: it goes on out of it, not moved over, as fast as its rules let it)
	if ag.sy_t > 0.0:
		cap = ag.v
	elif ag.sy_mode == 1:
		cap = SY_CRAWL_V if absf(ag.sy_want - ag.sy_off) > SY_OVER_M else 0.0
	else:
		cap = SY_ONC_V
	ag.sy_cap = maxf(cap, ag.v - SY_DECEL * step)

## The most a car may move over to the right of its path in its lane (m): the kerb lane (no lane of its link to its
## right) to the road's edge less PopData.KERB_GAP, another lane to SY_LANE_GAP short of its line; 0 on a turn piece.
func _sy_edge(ag: Agent) -> float:
	var sg0: Dictionary = ag.segs[0]
	if bool(sg0["connector"]) and float(sg0["turn"]) > SY_TAPER_TURN:
		return 0.0
	var l := int(sg0["lane"])
	if l < 0 or l >= data.lane_from.size():
		return 0.0
	var w := PopData.LANE_WIDTH_NARROW if l < data.lane_narrow.size() and data.lane_narrow[l] == 1 else PopData.LANE_WIDTH
	var hw := (ag.car.hull_max.x - ag.car.hull_min.x) * 0.5
	var kerb := true
	for o in data.lanes_out[data.lane_from[l]]:
		if data.lane_to[o] == data.lane_to[l] and int(data.lane_index[o]) == int(data.lane_index[l]) + 1:
			kerb = false
			break
	return maxf(w * 0.5 - hw - (PopData.KERB_GAP if kerb else SY_LANE_GAP), 0.0)

## The most a car may move over to the right (m) for what stands beside its way: the peds, the parked cars, the other
## cars and the player to its right (more than 0.5 m off its line; the ones on it are the car-ahead rule's), from its
## back to where its move and stop end. Straight along `pd` from the path's point `p0` (INF: nothing there).
func _sy_room(ag: Agent, p0: Vector3, pd: Vector3) -> float:
	var right := pd.cross(Vector3.UP)
	var hw := (ag.car.hull_max.x - ag.car.hull_min.x) * 0.5
	var lo := -(ag.rear + 1.0)
	var hi := ag.front + clampf(ag.v * ag.v / (2.0 * SY_DECEL) + 8.0, 12.0, 30.0)
	var room := INF
	for pp in _ped_pos:
		room = minf(room, _sy_side(pp, 0.3 + SY_PED_CLEAR, p0, pd, right, lo, hi, hw))
	for k in _em_park.size():
		room = minf(room, _sy_side(_em_park[k], _em_park_r[k] + SY_CAR_CLEAR, p0, pd, right, lo, hi, hw))
	if _pl_ok:
		room = minf(room, _sy_side(_pl_pos, 0.5 + SY_CAR_CLEAR, p0, pd, right, lo, hi, hw))
	for o in agents:
		if o == ag or o.pos.distance_squared_to(p0) > (hi + 8.0) * (hi + 8.0):
			continue
		var ax := o.bas.z
		ax.y = 0.0
		ax = ax.normalized() if ax.length_squared() > 1e-4 else Vector3.ZERO
		# (a car going its way with its back ahead of this one's front is the car-ahead rule's: it stops behind it, never
		# beside it, so a queue pulls over behind its first car)
		var rel := o.pos - p0
		if -ax.dot(pd) > SY_SAME_DOT and rel.x * pd.x + rel.z * pd.z - o.rear > ag.front:
			continue
		var ohw := (o.car.hull_max.x - o.car.hull_min.x) * 0.5
		var reach := maxf(maxf(o.front, o.rear) - ohw, 0.0)
		var r := ohw + SY_CAR_CLEAR
		room = minf(room, _sy_side(o.pos, r, p0, pd, right, lo, hi, hw))
		if reach > 0.0:
			room = minf(room, _sy_side(o.pos + ax * reach, r, p0, pd, right, lo, hi, hw))
			room = minf(room, _sy_side(o.pos - ax * reach, r, p0, pd, right, lo, hi, hw))
	return room

static func _sy_side(q: Vector3, r: float, p0: Vector3, pd: Vector3, right: Vector3, lo: float, hi: float, hw: float) -> float:
	var rel := q - p0
	if absf(rel.y) > SY_LEVEL_M:
		return INF
	var al := rel.x * pd.x + rel.z * pd.z
	if al < lo or al > hi:
		return INF
	var lat := rel.x * right.x + rel.z * right.z
	if lat < 0.5:
		return INF
	return lat - r - hw

## The sideways move over `ds` m of travel: sy_want through three easing stages in series, each over max(v x SY_TAU,
## SY_L_MIN) m (an S-curve whose slope and curvature start and end at nothing: no jerk at its ends, no weave; a
## standing car does not move sideways). sy_rate is the slope it moves over at.
func _sy_step(ag: Agent, ds: float) -> void:
	var sg0: Dictionary = ag.segs[0]
	if bool(sg0["connector"]) and float(sg0["turn"]) > SY_TAPER_TURN:
		ag.sy_since = 0.0
	elif ds > 0.0:
		ag.sy_since += ds
	if ds <= 0.0:
		return
	var k := 1.0 - exp(-ds / maxf(ag.v * SY_TAU, SY_L_MIN))
	ag.sy_f1 += (ag.sy_want - ag.sy_f1) * k
	ag.sy_f2 += (ag.sy_f1 - ag.sy_f2) * k
	var nx := ag.sy_off + (ag.sy_f2 - ag.sy_off) * k
	ag.sy_rate = (nx - ag.sy_off) / ds
	ag.sy_off = nx
	if ag.sy_want == 0.0 and absf(ag.sy_off) < 0.003 and absf(ag.sy_f1) < 0.003 and absf(ag.sy_f2) < 0.003:
		ag.sy_off = 0.0
		ag.sy_f1 = 0.0
		ag.sy_f2 = 0.0
		ag.sy_rate = 0.0

## The share of the offset a car carries here: 1, down to 0 over the SY_TAPER_M before a turn piece (SY_TAPER_GAP
## short of it), and back to 1 over the SY_TAPER_M after one (sy_since): the move is out before the car turns and comes
## back in only as it rolls on after the turn (none of it at once as the turn piece is left).
func _sy_taper(ag: Agent) -> float:
	var k := clampf((ag.sy_since - SY_TAPER_GAP) / SY_TAPER_M, 0.0, 1.0)
	var d := -ag.s
	for sg in ag.segs:
		if bool(sg["connector"]) and float(sg["turn"]) > SY_TAPER_TURN:
			return minf(k, clampf((d - SY_TAPER_GAP) / SY_TAPER_M, 0.0, 1.0))
		d += _seg_len(sg)
		if d > SY_TAPER_M + SY_TAPER_GAP:
			break
	return k

## A siren the car hears (within SY_HEAR_M, moving) coming through its junction: its line passes within SY_J_LAT_M of
## the car's entry line (`j_in` m along the car's path) and it is not yet SY_J_CLEAR_M past that line.
func _siren_j(ag: Agent, j_in: float) -> bool:
	var jp := _pos_at(ag, maxf(j_in, 0.0))
	for i in _em_pos.size():
		if _em_car[i] == ag.car or _em_v[i] < SY_EV_MIN_V:
			continue
		var e := _em_pos[i]
		if absf(e.y - ag.pos.y) > SY_LEVEL_M or Vector2(e.x - ag.pos.x, e.z - ag.pos.z).length() > SY_HEAR_M:
			continue
		var rel := jp - e
		rel.y = 0.0
		var ef := _em_fwd[i]
		if rel.dot(ef) > -SY_J_CLEAR_M and absf(rel.dot(ef.cross(Vector3.UP))) < SY_J_LAT_M:
			return true
	return false

# -- lane changes ---------------------------------------------------------------

## Moves the car to a neighbouring lane of the same link (same from / to
## nodes, lane index +-1) when that lane is clear around and LC_LEN m ahead.
func _try_lane_change(ag: Agent) -> void:
	var sg0: Dictionary = ag.segs[0]
	if bool(sg0["connector"]):
		return
	var l := int(sg0["lane"])
	var en := int(sg0["end_node"])
	# traffic driving round: the change over LC_TIME of travel (at least LC_LEN): 15 m at 12-18 m/s was a 20-30 deg
	# swerve, a 60+ deg/s yaw pulse ("cuts hard across the lane"; INFERRED: the game's cars change lanes over ~2-3 s)
	# (as long as the lane leaves room for: the link's lanes are where a change can go)
	var lc_len := LC_LEN if OLD_MOTION or not ROAD_JOINS else clampf(ag.v * LC_TIME, LC_LEN, maxf(_seg_len(sg0) - ag.s - 2.0, LC_LEN))
	if _seg_len(sg0) - ag.s < 12.0 or en < 0 or (data.node_flags[en] & 1) or data.light_of_stop.has(en) \
			or int(data.node_special[en]) == 16:
		return   # not into a junction / stop line
	var opts := []
	for o in data.lanes_out[data.lane_from[l]]:
		if data.lane_to[o] == data.lane_to[l] and absi(int(data.lane_index[o]) - int(data.lane_index[l])) == 1:
			opts.append(o)
	if opts.is_empty():
		return
	var t: int = opts[rng.randi() % opts.size()]
	var a2 := data.lane_a[t]
	var b2 := data.lane_b[t]
	var ab := b2 - a2
	var L2sq := maxf(ab.length_squared(), 0.001)
	var here := _pos_at(ag, 0.0)
	if not OLD_MOTION and ROAD_JOINS and not OLD_STEP_LEN:
		# (11-02 c) long enough for the lanes' spacing (_step_len); where the lane leaves no room for that, no change
		var w_lc := _merge_step(here, a2, ab.normalized())
		var need_lc := maxf(_step_len(w_lc, ag.v, LC_TIME), LC_LEN)
		if need_lc > _seg_len(sg0) - ag.s - 2.0:
			ag.lc_t = 1.0
			return
		lc_len = need_lc
	var q0 := _pos_at(ag, lc_len)
	var tq := clampf((q0 - a2).dot(ab) / L2sq, 0.0, 1.0)
	var q := a2 + ab * tq
	var th := clampf((here - a2).dot(ab) / L2sq, 0.0, 1.0)
	# clear: no car within 2.5 m of the target lane from 10 m behind to 12 m past q
	var L2 := sqrt(L2sq)
	var t_lo := th - 10.0 / L2
	var t_hi := tq + 12.0 / L2
	for o in agents:
		if o == ag:
			continue
		var op := (o.car.global_position if OLD_POS_CACHE else o.pos)
		var to := (op - a2).dot(ab) / L2sq
		if not OLD_QUEUE:
			# (traffic round 11-01) the bodies and the closing speed: behind, this car's back + the other's front + GAP +
			# what a faster car closes over the change; ahead, this front + the other's back + GAP. 10 m from the centre
			# let a bus change lanes onto the bonnet of a car coming up at 12 m/s
			var behind := ag.rear + o.front + GAP + maxf(o.v - ag.v, 0.0) * LC_TIME
			var ahead := ag.front + o.rear + GAP
			t_lo = th - behind / L2
			t_hi = tq + ahead / L2
		if to < t_lo or to > t_hi:
			continue
		var cp := a2 + ab * to
		if Vector2(op.x - cp.x, op.z - cp.z).length() < 2.5:
			ag.lc_t = 1.0
			return
	var rest := {"a": q, "b": b2, "lane": t, "end_node": data.lane_to[t], "connector": false, "turn": 0.0}
	if OLD_MOTION:
		ag.segs = [{"a": here, "b": q, "lane": t, "end_node": -1, "connector": true, "turn": 0.0}, rest]
	else:
		# an S-curve into the other lane (was one straight diagonal: a yaw step at each end)
		var dl := (b2 - a2).normalized()
		var dh := -ag.bas.z
		dh.y = 0.0
		dh = dh.normalized() if dh.length() > 0.01 else dl
		ag.segs = [] if OLD_EASE or not ROAD_JOINS else _ease_step(here, dh, q, dl, t, 0.0, 40)   # (11-02 c: zero curvature at its ends)
		if ag.segs.is_empty():
			ag.segs = _curve_segs(here, dh, q, dl, t, 0.0, false, 10 if OLD_WEAVE else 40)   # (2 m chords: 6 m ones were 20 deg/s yaw kinks)
		ag.segs.append(rest)
	_trail_add(ag, sg0["a"], here, ag.s, ag.odo)   # (the new path starts where the car is: the old one behind it stays its trail)
	ag.s = 0.0
	ag.lc_t = LC_COOLDOWN
	lane_changes += 1

# -- parked cars ------------------------------------------------------------------

func _update_parked(dt: float, cam: Vector3, sl: Dictionary) -> void:
	_parked_t -= dt
	if _parked_t > 0.0 or data.parked.is_empty():
		return
	# (main-thread round 11-10: the half-second pass waits for a frame with room, at most 4 frames)
	if not OLD_BUDGET and not FrameBudget.allow(&"traffic.parked", FrameBudget.LOW, 4):
		return
	_parked_t = 0.5
	for i in range(parked_cars.size() - 1, -1, -1):
		var ag := parked_cars[i]
		if ag.car.rider:
			player_took(ag.car)
			continue
		var p := ag.car.global_position
		var d := p.distance_to(cam)
		ag.dist = d
		var as_ := ag.cg >= 0 and ag.cg < data.parked.size() and _is_airsea(data.parked[ag.cg])
		if d > (AIRSEA_DESPAWN + 60.0 if as_ else DESPAWN) or (d > (AIRSEA_DESPAWN if as_ else PARKED_DESPAWN) and not _in_view(p)):
			_cg_state.erase(ag.cg)
			_release(ag)
			parked_cars.remove_at(i)
		else:
			_car_lod(ag, d)
			_car_cost(ag, d)
			if ag.physics:
				# a pushed parked car at rest is frozen again where it stands
				var still := ag.car.linear_velocity.length() < 0.15 and ag.car.angular_velocity.length() < 0.1
				ag.rest_t = ag.rest_t + 0.5 if still else 0.0
				if ag.rest_t >= PARKED_REST_S and (player_node == null or player_node.global_position.distance_to(p) > 6.0):
					ag.physics = false
					ag.woken_t = -1.0
					_set_kinematic(ag.car, true)
					ag.car.set_process(false)
	# in view allowed while the pool is still being built after the area loads
	# the slot's #Parked scaled like #Cars (CAR_SHARE: the references show no
	# parked car at any of the eight poses), capped for the Quest
	var want_parked := mini(int(round(float(sl.get("max_parked", 20)) * PARKED_SHARE)), max_parked)
	var first := _parked_first or firsts_pending()
	if not firsts_pending():
		_parked_first = false
	var n_road := 0
	var n_airsea := 0
	for ag in parked_cars:
		if ag.cg >= 0 and ag.cg < data.parked.size() and _is_airsea(data.parked[ag.cg]):
			n_airsea += 1
		else:
			n_road += 1
	var night := VehicleLamps.night_hour(hour)
	for k in (range(data.parked.size()) if OLD_PARKED_GRID else _parked_candidates(cam)):
		var c: Dictionary = data.parked[k]
		var d: float = (c["pos"] as Vector3).distance_to(cam)
		var st = _cg_state.get(k)
		var airsea := _is_airsea(c)
		var flags := int(c.get("flags", 0))
		if st is bool:
			if d > (AIRSEA_DESPAWN if airsea else PARKED_DESPAWN) and not st:
				_cg_state.erase(k)   # rolled empty: rolled again next time in range
			continue
		var full := n_airsea >= max_airsea if airsea else (n_road >= max_parked if flags & CG_IGNORE_DENSITY else n_road >= want_parked)
		if d > (AIRSEA_RANGE if airsea else PARKED_RANGE) or full:
			if st != null and d > (AIRSEA_DESPAWN if airsea else PARKED_DESPAWN):
				_cg_state.erase(k)
			continue
		if not first and _in_view(c["pos"]):
			continue   # appears out of view only
		if st == null:
			if _cg_held(c, airsea):
				continue   # (taken slots 11-15: the vehicle the player took from it is still about; no state, asked again)
			if not cg_allowed(flags, night):
				_cg_state[k] = false
				continue
			# one roll per visit; a "want" waits for a pooled car of its model. A fixed boat / plane / helicopter
			# and a Force Spawn generator are not rolled (INFERRED: the marinas, hangars, Zancudo's apron and the
			# police helipads are stocked whenever the player comes by)
			# (Fort Zancudo round 11-07: an army generator, popGroup -> VEH_ARMY, is not rolled either: the base's
			# yards and apron are stocked when the player comes by, INFERRED as the hangars; QC_OLD_CG_GROUP=1: rolled)
			if not airsea and not (flags & CG_FORCE_SPAWN) and not _stocked_group(int(c["group"])) and rng.randf() >= PARKED_PROB:
				_cg_state[k] = false
				continue
			_cg_state[k] = "want"
		var r := _spawn_parked(k, c, sl)
		if r == 0:
			_cg_state[k] = false
		elif r > 0:
			_cg_state[k] = true
			if airsea:
				n_airsea += 1
			else:
				n_road += 1

## Traffic round (11-05 n): the generators _update_parked's loop can act on, in index order: those within AIRSEA_RANGE
## (the longest range at which a generator with no state does anything; horizontal cells of the generators' points,
## 64 m, made once per data) and those with a state (_cg_state: their despawn checks). Every other generator went
## through the loop to a `continue` with nothing changed (no state, out of its range), so the loop's work, its rolls
## (rng) and its spawns are the same and in the same order; ~2,000 generators a pass (every 0.5 s) were measured for
## the few within range. QC_OLD_PARKED_GRID=1: every generator, as before.
static var OLD_PARKED_GRID := OS.get_environment("QC_OLD_PARKED_GRID") == "1"
## (Fort Zancudo round 11-07: the generators' popGroup read as VEH_<name>, their models built when none is pooled)
static var OLD_CG_GROUP := OS.get_environment("QC_OLD_CG_GROUP") == "1"
## (Fort Zancudo round 11-07) QC_OLD_PG_CELLS=1: the 11-05 n candidate grid as it shipped (its cells left empty: no
## parked generator ever spawns; the A/B arm for the tests and the headset)
static var OLD_PG_CELLS := OS.get_environment("QC_OLD_PG_CELLS") == "1"
## (11-08) QC_OLD_TRAFFIC_REFREEZE=1: a re-frozen traffic body keeps its rails' last kinematic target (_set_kinematic)
static var OLD_REFREEZE := OS.get_environment("QC_OLD_TRAFFIC_REFREEZE") == "1"
## the generator groups stocked whenever the player comes by (no PARKED_PROB roll): the military's (INFERRED)
const STOCKED_GROUPS := ["VEH_ARMY"]

func _stocked_group(h: int) -> bool:
	return not OLD_CG_GROUP and h != 0 and str(_hash_group.get(h, "")) in STOCKED_GROUPS
const PARKED_CELL := 64.0
var _pg_parked: Array = []
var _pg_n := -1
var _pg_cells := {}   ## Vector2i -> PackedInt32Array of generator indices

func _parked_candidates(cam: Vector3) -> PackedInt32Array:
	if not is_same(_pg_parked, data.parked) or _pg_n != data.parked.size():
		_pg_parked = data.parked
		_pg_n = data.parked.size()
		_pg_cells = {}
		for k in _pg_n:
			var pk: Vector3 = (data.parked[k] as Dictionary)["pos"]
			var cell := Vector2i(floori(pk.x / PARKED_CELL), floori(pk.z / PARKED_CELL))
			# (Fort Zancudo round 11-07: a packed array is a value, so `(_pg_cells[cell] as PackedInt32Array).append(k)`
			# appended to a copy: every cell stayed empty and no generator without a state was ever a candidate, so no
			# parked car, boat, plane or helicopter spawned anywhere since traffic round 11-05 n. Written back now.)
			if OLD_PG_CELLS:
				if not _pg_cells.has(cell):
					_pg_cells[cell] = PackedInt32Array()
				(_pg_cells[cell] as PackedInt32Array).append(k)   # (the 11-05 n code as it was: appends to a copy)
				continue
			var ks: PackedInt32Array = _pg_cells.get(cell, PackedInt32Array())
			ks.append(k)
			_pg_cells[cell] = ks
	var pick := {}
	var r := AIRSEA_RANGE + 1.0
	for cx in range(floori((cam.x - r) / PARKED_CELL), floori((cam.x + r) / PARKED_CELL) + 1):
		for cz in range(floori((cam.z - r) / PARKED_CELL), floori((cam.z + r) / PARKED_CELL) + 1):
			var ks: Variant = _pg_cells.get(Vector2i(cx, cz))
			if ks != null:
				for k in (ks as PackedInt32Array):
					pick[k] = true
	for k in _cg_state:
		if int(k) >= 0 and int(k) < _pg_n:
			pick[int(k)] = true
	var out := PackedInt32Array(pick.keys())
	out.sort()
	return out

## CCarGen flags (CodeWalker's car generator panel names them; what each does in the game is INFERRED from the
## name): 1 Force Spawn, 2 Ignore Density, 4 Police, 8 Firetruck, 16 Ambulance, 32 During Day, 64 At Night,
## 128 / 256 Align Left / Right, 512 Single Player, 1024 Network Player, 2048 Low Priority, 4096 Prevent Entry.
## (The island: 9,689 generators; 3680 = Low Priority + both players + day + night is the common value.)
const CG_FORCE_SPAWN := 1
const CG_IGNORE_DENSITY := 2
const CG_POLICE := 4
const CG_FIRETRUCK := 8
const CG_AMBULANCE := 16
const CG_DAY := 32
const CG_NIGHT := 64
const CG_ALIGN_LEFT := 128
const CG_ALIGN_RIGHT := 256
static var ALIGN_OFF := OS.get_environment("QC_OLD_CG_ALIGN") == "1"   ## (1: the generators' points as they are, as before)
const CG_SINGLE_PLAYER := 512
const CG_NETWORK_PLAYER := 1024
## fixed boats / aircraft: their own budget (a marina or an apron is a group of them), range and despawn
## (INFERRED: the game's generators spawn ~100-160 m out; aircraft and boats are seen across open ground / water)
const AIRSEA_RANGE := 160.0
const AIRSEA_DESPAWN := 220.0
var max_airsea := 8

## A generator spawns in story mode at this hour: not network-only; During Day / At Night by the vehicles' lamp
## hours (VehicleLamps: night = their headlights' hours); neither bit: any hour.
static func cg_allowed(flags: int, night: bool) -> bool:
	if flags & CG_NETWORK_PLAYER and not (flags & CG_SINGLE_PLAYER):
		return false
	var day_b := flags & CG_DAY != 0
	var night_b := flags & CG_NIGHT != 0
	if day_b != night_b:
		return night_b == night
	return true

## The generator's fixed model is a boat, submarine, helicopter or plane.
func _is_airsea(c: Dictionary) -> bool:
	var h := int(c["model"])
	if h == 0:
		return false
	var m := str(_hash_model.get(h, ""))
	return str(_model_kind.get(m, "car")) in ["boat", "sub", "heli", "plane"]

## Placement height of a fixed generator's vehicle at `pos` (the generator's point): a boat on the water (the
## water level the buoyancy uses: QuestWorld.water_height_at, the sea at 0) unless the ground under it is above the
## water (a boat on a trailer / slipway / dry dock: on the ground); others on the world collision under the point.
## Returns {pos, water: true when on the water}.
func _parked_ground(car: GtaVehicle, pos: Vector3) -> Dictionary:
	var space := get_world_3d().direct_space_state if is_inside_tree() else null
	var hit := {}
	if space:
		var up := 2.0 if car.kind != "heli" else 3.0
		var q := PhysicsRayQueryParameters3D.create(pos + Vector3.UP * up, pos + Vector3.DOWN * 6.0, 1)
		hit = space.intersect_ray(q)
	if car.kind in ["boat", "sub"]:
		var wh := VehicleDynamics.water_height(car, pos)
		# the water is the one under the generator (within a few m of its z; the sea's 0 under a lake's boat at
		# 198 m is not): else the generator's own z, the waterline it was placed at
		if absf(wh - pos.y) > 4.0:
			wh = pos.y - 0.5
		if not hit.is_empty() and float(hit["position"].y) > wh + 0.2:
			return {"pos": hit["position"], "water": false}
		return {"pos": Vector3(pos.x, wh, pos.z), "water": true}
	return {"pos": hit["position"] if not hit.is_empty() else pos, "water": false}

## Taken slots (11-15; the playtest: "when taking a boat out on the water, another spawned right on top in its spot as
## soon as I took the wheel"). A generator the player took a vehicle from kept that only in `_cg_state` (false until
## the camera passed the despawn distance), and `rebase` (the island tiles under the player change: driving, sailing,
## flying) clears `_cg_state`, a population rebuild drops the whole manager: the generator came back as never used and
## refilled (out of view: the spot behind the driver's seat) while the vehicle the player took was still there. Now a
## generator keeps the vehicle taken from it (`_cg_taken`, by the generator's position, across rebases and rebuilds)
## and is not used again while that vehicle exists within the generator's own spawn range of it (PARKED_RANGE, aircraft
## and boats AIRSEA_RANGE), and a spawn needs its spot clear of every vehicle: the traffic's, the parked ones', the
## ones the player took (SPOT_CLEAR_M, aircraft and boats SPOT_CLEAR_AIRSEA_M). The same rule for cars, bikes, boats,
## planes and helicopters (INFERRED from the game: a generator is not refilled while what was taken from it is about,
## and never on top of a vehicle). QC_OLD_TAKEN_SLOTS=1: as before (also AmbientAirSea's static points).
static var OLD_TAKEN := OS.get_environment("QC_OLD_TAKEN_SLOTS") == "1"
static var _cg_taken := {}     ## Vector3i (the generator's position, dm) -> WeakRef of the vehicle the player took
const SPOT_CLEAR_M := 5.0
const SPOT_CLEAR_AIRSEA_M := 10.0

static func cg_key(p: Vector3) -> Vector3i:
	return Vector3i(roundi(p.x * 10.0), roundi(p.y * 10.0), roundi(p.z * 10.0))

## The generator `c` is held by the vehicle the player took from it (that vehicle exists, within the generator's range).
func _cg_held(c: Dictionary, airsea: bool) -> bool:
	if OLD_TAKEN or _cg_taken.is_empty():
		return false
	var key := cg_key(c["pos"])
	var w: Variant = _cg_taken.get(key)
	if w == null:
		return false
	var car: Variant = (w as WeakRef).get_ref()
	var p: Vector3 = c["pos"]
	if car == null or not is_instance_valid(car) or not (car as Node3D).is_inside_tree():
		_cg_taken.erase(key)
		return false
	var q := (car as Node3D).global_position
	if Vector2(q.x - p.x, q.z - p.z).length() > (AIRSEA_RANGE if airsea else PARKED_RANGE):
		_cg_taken.erase(key)
		return false
	return true

## No vehicle within r m of `pos`: parked ones and the ones the player took (the traffic's lane cars: the check above).
func _spot_clear(pos: Vector3, r: float, with_airsea := true) -> bool:
	for o in parked_cars:
		if o.car.global_position.distance_to(pos) < r:
			return false
	for i in taken.size():
		var v: Variant = taken[i]   # (a freed car may be left in the list)
		if is_instance_valid(v) and (v as Node3D).is_inside_tree() and (v as Node3D).global_position.distance_to(pos) < r:
			return false
	if with_airsea and airsea != null and is_instance_valid(airsea) and airsea.has_method("spot_clear") and not airsea.call("spot_clear", pos, r):
		return false
	return true

## the AmbientAirSea (Population): its scenario boats and aircraft block a generator's spot too
var airsea: Node = null

## A static car on generator k: 1 spawned, 0 nothing (blocked / no model),
## -1 no pooled car of the model yet.
func _spawn_parked(k: int, c: Dictionary, sl: Dictionary) -> int:
	var pos: Vector3 = c["pos"]
	if player_node and player_node.global_position.distance_to(pos) < 4.0:
		return 0
	for o in agents:
		if o.car.global_position.distance_to(pos) < 5.0:
			return 0
	if not OLD_TAKEN and not _spot_clear(pos, SPOT_CLEAR_AIRSEA_M if _is_airsea(c) else SPOT_CLEAR_M):
		return 0
	var m := ""
	var flags := int(c.get("flags", 0))
	var service := ""
	if flags & CG_POLICE:
		service = "police"
	elif flags & CG_FIRETRUCK:
		service = "firetruk"
	elif flags & CG_AMBULANCE:
		service = "ambulance"
	if int(c["model"]) != 0:
		m = str(_hash_model.get(int(c["model"]), ""))
	elif service != "" and _model_kind.has(service):
		m = service   # a Police / Firetruck / Ambulance generator without a model: that service's vehicle (INFERRED)
	else:
		var choices: Array
		if int(c["group"]) != 0 and _hash_group.has(int(c["group"])):
			choices = data.car_choices({"cars": [[_hash_group[int(c["group"])], 100]]}, _pool.keys())
			if choices.is_empty() and not OLD_CG_GROUP:
				# (Fort Zancudo round 11-07) none of the group's models pooled yet (the army's trucks are no traffic
				# model): any of its exported models, queued and built like a fixed generator's (the "want" waits)
				choices = data.car_choices({"cars": [[_hash_group[int(c["group"])], 100]]}, _model_kind.keys())
		else:
			choices = data.car_choices(sl, _spawnable())
			if choices.is_empty():
				choices = data.car_choices(sl, _pool.keys())
		# a generator's spot is a car's length: no buses (our choice)
		choices = choices.filter(func(ch): return ch[0] != "bus")
		if not choices.is_empty():
			m = PopData.pick(choices, rng)
	var pool: Array = _pool.get(m, [])
	if m.is_empty():
		return 0
	if pool.is_empty():
		_demand[m] = true
		if not _pool.has(m):
			# a fixed model outside the traffic's schedule (a boat, a plane, a forklift): its first car built
			# over the frames like any queued model, and trimmed again when idle (trim_models)
			_pool[m] = []
		if not (m in available) and not _pool_queue.has(m):
			_pool_queue.append(m)
		return -1
	var car: GtaVehicle = pool.pop_back()
	_model_used[m] = Time.get_ticks_msec()
	var ag := Agent.new()
	ag.car = car
	ag.model = m
	ag.parked = true
	ag.cg = k
	ag.ride_h = _ride_height(car)
	ag.bike = car.wheels.size() == 2
	ag.bank = _bank_of(car)
	ag.yaw = float(c["yaw"])
	_dormant(car, false)
	car.set_process(false)
	var rest := car.hd.lower + 1.0 / (car.hd.susp_force * maxf(car.wheels.size(), 1))
	for i in car.wheels.size():
		car.model.set_wheel(i, 0.0, 0.0, rest + car.hd.raise)
	_paint(car)
	car.lights = false
	car.speed = 0.0
	car.steer_angle = 0.0
	# headset round 11-02: Align Left / Right (128 / 256) on a road: the car against that side (PopData.kerb_offset; the
	# taxi left in Legion Square's right-hand driving lane). Not for boats and aircraft (their generators are no roads)
	if flags & (CG_ALIGN_LEFT | CG_ALIGN_RIGHT) and not ALIGN_OFF and car.kind in ["car", "bike", "quadbike"]:
		var fwd_v := Basis.from_euler(Vector3(0.0, ag.yaw, 0.0)) * Vector3.FORWARD
		var off := data.kerb_offset(pos, fwd_v, flags & CG_ALIGN_RIGHT != 0, (car.hull_max.x - car.hull_min.x) * 0.5)
		pos += fwd_v.cross(Vector3.UP).normalized() * off
	# a generator's z is not the ground (Legion's sit 1-1.7 m above the kerb):
	# the car goes onto the world collision under it, like the game's probe (a boat onto the water)
	var ground := _parked_ground(car, pos)
	pos = ground["pos"]
	if ground["water"]:
		ag.ride_h = VehicleDynamics.float_origin_above_water(car)
	elif car.kind in ["boat", "sub"] or car.wheels.is_empty():
		ag.ride_h = -car.hull_min.y   # on its keel / skids
	car.transform = Transform3D(Basis.from_euler(Vector3(0.0, ag.yaw, 0.0)), pos + Vector3.UP * ag.ride_h)
	ag.dist = pos.distance_to(_camera_pos())
	_car_lod(ag, ag.dist)
	_car_cost(ag, ag.dist)
	parked_cars.append(ag)
	return 1

## parts taken but not built (the manager leaves): their scene copies were never in the tree
func _exit_tree() -> void:
	_stop_worker()
	GtaVehicle.wait_log_tasks()   # (vehicle build round: the staged cars' summary lines, printed on workers)
	for m in _parts_wait:
		var r: Variant = (_parts_wait[m] as Dictionary).get("root")
		if is_instance_valid(r) and r is Node and (r as Node).get_parent() == null:
			RenderFree.free_node(r)
	_parts_wait.clear()