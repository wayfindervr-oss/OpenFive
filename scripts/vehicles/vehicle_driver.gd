class_name VehicleDriver
extends Node
## Getting in, driving and getting out, for the player rig (scripts/player/player.gd).
##
## * Enter / exit: within ENTER_RADIUS of a vehicle's driver door the
##   interact button (headset right B, desktop E: Player.interacted; VehButtons, controls round 12-01;
##   QC_OLD_VEH_BUTTONS=1: right A / left X) fades to
##   black, seats the rig and fades back (the ped's enter / exit animations
##   come with the peds step); the same button gets out beside the door.
## * Seated view: the rig is held in the vehicle's frame every frame (car-
##   relative: the car's own motion only, no added camera motion); the head
##   is recentred onto the driver's eye = seat bone (seat_dside_f / seat_f)
##   + vehicles.meta PovCameraOffset, facing the vehicle's forward. Real head
##   movement passes through (lean, look around).
## * Controls (headset): right trigger throttle, left trigger brake / reverse,
##   left stick steering, right A handbrake (12-01; was the right grip, which now
##   holds the weapon wheel off the rim: PlayerWeapons); or grab the steering wheel:
##   a grip pressed with the hand on the rim holds it, the wheel follows the
##   hands' angle about the column (one or both hands), and the triggers stay
##   throttle / brake. Desktop: W throttle, S brake / reverse, A / D steer,
##   Space handbrake, mouse look, H lights.
## * Comfort: optional vignette (`--vignette`, or `vignette = true`) that
##   narrows the view with the car's turn rate and acceleration.

const VehicleLamps := preload("res://scripts/vehicles/vehicle_lamps.gd")
const VehicleHeadlight := preload("res://scripts/vehicles/vehicle_headlight.gd")
const BoatBoarding := preload("res://scripts/vehicles/boat_boarding.gd")   ## boats round 11-04 (no class_name: preloaded)
const BoatDeckScript := preload("res://scripts/vehicles/boat_deck.gd")     ## boats round 2 (11-05)
const VehicleDoorsScript := preload("res://scripts/vehicles/vehicle_doors.gd")   ## doors round 11-30
const VehicleUpkeepScript := preload("res://scripts/vehicles/vehicle_upkeep.gd")   ## (12-24)
const VehButtons := preload("res://scripts/player/veh_buttons.gd")   ## controls round 12-01
signal entered(vehicle: GtaVehicle)
signal exited(vehicle: GtaVehicle)

const ENTER_RADIUS := 1.6
const BOARD_FROM_WATER_UP := 3.5   ## m over the surface a swimmer reaches a boat's entry points (headset round 11-02, INFERRED)
const FADE_TIME := 0.25
const RIM_RADIUS := 0.19       ## steering wheel rim (m); grab within RIM_REACH of it
const RIM_REACH := 0.1

var player: Node3D            ## the Player rig (head, origin, left_hand, right_hand)
var vehicles: Array[GtaVehicle] = []
var upkeep: VehicleUpkeepScript   ## (12-24) the cars the player left, and the vehicles' minute line
var current: GtaVehicle
## the live dashboard of the vehicle we sit in (VehicleDials)
var _dials: VehicleDials
var vignette := false
var world: Node               ## QuestWorld (its floor guard is paused while seated), optional

var _fade_mesh: MeshInstance3D
var _fade_mat: ShaderMaterial
var _fade := 0.0
var _busy := false
var _seat_xf := Transform3D()   ## rig transform in the vehicle's frame
var _look_yaw := 0.0            ## desktop: mouse look in the car
var _saved_layers := Vector2i.ZERO
var _grab := {}                 ## hand -> angle offset when grabbed
var _wheel_angle := 0.0         ## steering wheel angle held by the hands (rad)
var _prev_v := Vector3.ZERO
var _vig := 0.0

func _ready() -> void:
	# quest_world.gd needs the Game autoload: loaded only where it runs (not in
	# the headless --script tests)
	var extra := PackedStringArray()
	if get_tree().root.has_node("Game"):
		extra = load("res://scripts/world/quest_world.gd").extra_args()
	for a in OS.get_cmdline_user_args() + extra:
		if a == "--vignette":
			vignette = true
		elif a.begins_with("--veh-entry="):
			entry_animated = a.trim_prefix("--veh-entry=") != "fade"
	# the optional Realism: Fuel mode (off by default; scripts/realism): its state and the map's pumps
	RealismFuel.init_from_args(OS.get_cmdline_user_args() + extra)
	var pumps := RealismPumps.new()
	pumps.name = "RealismPumps"
	pumps.driver = self
	add_child(pumps)
	upkeep = VehicleUpkeepScript.new()
	upkeep.name = "VehicleUpkeep"
	upkeep.driver = self
	add_child(upkeep)
	if not _old_1111:
		var it := InputTick.new()
		it.name = "InputTick"
		it.driver = self
		add_child(it)
	if player and player.has_signal("interacted"):
		player.interacted.connect(_on_interact)
	_build_overlay()
	# the get-out clip's root motion (exit_spot), read on a loader thread now rather than at the first exit
	if _get_out_off == Vector3.INF and ResourceLoader.exists(GET_OUT_CLIP):
		LoaderWatch.request(GET_OUT_CLIP)
	_warm_seat_clips()

## Getting in cost 922 ms of main thread on the headset (10-19, perf log driver.enter.seat): VrBody.sit_in asked
## ClipDicts for the seat's sitting clip, which parsed the whole clip index (gamedata/anims/index.json, 1.8 MB) and
## loaded the clip there and then. The sitting clips of every layout's driver seat (seat_clips.json) are read on the
## loader threads at start and handed to ClipDicts' cache as they arrive (_poll_seat_clips), so sit_in finds them.
var _seat_wait: Array = []   ## [cache key, path] still loading

## Loader jam 10-30: only the clips a first car needs are read at start, through ClipFeed and ahead of its warm-ups
## (urgent: requested at once): the animated entry's, the standard car's and the sports bike's seat. Every other
## layout's sit / pov_steer (119 text clips, ~25 MB, were requested at start: a FIFO of minutes on the headset's
## loader threads, ahead of the world's loads) comes with that car's entry clips when it is within WARM_NEAR_M
## (_warm_near), and a seat clip not in yet at the entry is read past the loader queue (ClipDicts.load_now).
const SEAT_URGENT := ["veh@std@ds@enter_exit/", "veh@std@ds@base/", "veh@bike@sport@front@base/"]

func _warm_seat_clips() -> void:
	var urgent: Array = []
	for e in seat_warm_list():
		if ClipDicts._anims.has(e[0]):
			continue
		var first := false
		for u: String in SEAT_URGENT:
			first = first or String(e[0]).begins_with(u)
		if first:
			urgent.append(e[1])
			_seat_wait.append(e)
	ClipFeed.want(urgent, "Animation", true)

## [cache key, path] of the clips _warm_seat_clips reads at start: the animated entry's clips first (the car the
## player is most likely to take is a standard one), then every layout's driver-seat sit / pov_steer (also the
## loader-jam test's list: scripts/tests/test_loader_jam.gd).
static func seat_warm_list() -> Array:
	_load_seat_clips()
	var dicts := {"veh@std@ds@base": true, "veh@bike@sport@front@base": true}
	for lay in _seat_clips.get("layouts", {}):
		for s in _seat_clips["layouts"][lay]:
			if int(s.get("seat", -9)) == 0:
				dicts[str(s.get("dict", ""))] = true
	var want: Array = []
	for c in EE_CLIPS:   # (the animated entry's clips)
		want.append([EE_DICT, c])
	for d0 in dicts:
		var d := seat_dict_resolved(String(d0))
		want.append([d, seat_clip_name(d)])
		want.append([String(d), "pov_steer"])   # (VrWheelGrip's first-person steering clip, where the dict has it)
	var out: Array = []
	for w in want:
		var key := "%s/%s" % [String(w[0]).to_lower(), w[1]]
		var path := ClipDicts.ANIMS_DIR.path_join(String(w[0])).path_join(w[1] + ".tres")
		if String(w[0]) == "" or not ResourceLoader.exists(path):
			continue
		out.append([key, path])
	return out

## The entry clips of the vehicles near the player, on the loader threads before they are needed (vehicles round
## 10-26: every layout's own dictionary, ee_plan): every WARM_NEAR_S, the vehicles within WARM_NEAR_M whose entry
## dictionary is not loaded yet (requesting every layout's at start left ~200 loads running at a quick quit: the
## headless jack test crashed at exit).
const WARM_NEAR_S := 1.0
const WARM_NEAR_M := 25.0
var _warm_t := 0.0
var _warmed := {}

func _warm_near(dt: float) -> void:
	_warm_t -= dt
	if _warm_t > 0.0 or player == null or not player.is_inside_tree():
		return
	_warm_t = WARM_NEAR_S
	var p := player.global_position
	for n in player.get_tree().get_nodes_in_group(GtaVehicle.GROUP):
		var v := n as GtaVehicle
		if v == null or v.model == null or _warmed.has(v.model_name) or v.global_position.distance_to(p) > WARM_NEAR_M:
			continue
		_warmed[v.model_name] = true
		var plan := ee_plan(v)
		if plan.is_empty():
			continue
		var want: Array = []
		for c in (plan["in"] as Array) + (plan["out"] as Array) + (plan["jack"] as Array):
			want.append([str(plan["dict"]), str(c)])
		var sd := driver_seat_dict(v)   # (its driver seat's sit and first-person steering clips: VrBody, VrWheelGrip)
		want.append([sd, seat_clip_name(sd)])
		want.append([sd, "pov_steer"])
		for w in want:
			var key := "%s/%s" % [String(w[0]).to_lower(), w[1]]
			var path := ClipDicts.ANIMS_DIR.path_join(String(w[0])).path_join(String(w[1]) + ".tres")
			if ClipDicts._anims.has(key) or not ResourceLoader.exists(path):
				continue
			ClipFeed.want([path], "Animation", true)   # (a car within reach: ahead of the warm-ups)
			_seat_wait.append([key, path])

## (pending clip loads finished before the node goes: a threaded load left running at exit)
func _exit_tree() -> void:
	_finish_seat_clips(5000)

## Finished seat / entry clips into ClipDicts' cache (a few a frame; whichever are in, not only the oldest).
func _poll_seat_clips() -> void:
	if _seat_wait.is_empty():
		return
	var n := 0
	var i := 0
	while i < _seat_wait.size() and n < 8:
		var e: Array = _seat_wait[i]
		var st := ClipFeed.state(e[1])
		if st == ClipFeed.QUEUED or st == ClipFeed.LOADING:
			i += 1
			continue
		n += 1
		_seat_wait.remove_at(i)
		var a := ClipFeed.take(e[1]) as Animation
		if a == null and st == ClipFeed.NONE and ResourceLoader.has_cached(e[1]):
			a = ResourceLoader.load(e[1], "Animation") as Animation   # (read by someone else meanwhile: cached)
		if a != null and not ClipDicts._anims.has(e[0]):
			ClipDicts._anims[e[0]] = a

## Waits (at most `limit_ms`) for the seat clips still loading (exit: no threaded load left running).
func _finish_seat_clips(limit_ms: int) -> void:
	ClipFeed.drain(limit_ms)
	_poll_seat_clips()
	_seat_wait.clear()

static func _load_seat_clips() -> void:
	if _seat_clips.is_empty() and FileAccess.file_exists(SEAT_CLIPS):
		var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(SEAT_CLIPS))
		_seat_clips = d if d is Dictionary else {"layouts": {}}

## XR mode (the Game autoload; absent in headless test runs).
func _is_xr() -> bool:
	var g := get_node_or_null("/root/Game")
	return g != null and bool(g.get("is_xr"))

func add_vehicle(v: GtaVehicle) -> void:
	vehicles.append(v)
	# frontload round: a vehicle placed before the world is in (the scene's own row) gets its live dials made now,
	# behind the loading screen (VehicleDials.prewarm_spare), not at the player's entry
	if v.model != null and world != null and not bool(world.get("loaded")):
		VehicleDials.prewarm_spare(v.model_name, v.model.manifest)

## Fade / vignette overlay: a quad just in front of the head, drawn last.
func _build_overlay() -> void:
	if player == null or not ("head" in player):
		return
	_fade_mesh = MeshInstance3D.new()
	var q := QuadMesh.new()
	q.size = Vector2(2.0, 2.0)
	_fade_mesh.mesh = q
	_fade_mesh.position = Vector3(0, 0, -0.15)
	_fade_mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_fade_mat = ShaderMaterial.new()
	var sh := Shader.new()
	sh.code = """shader_type spatial;
render_mode unshaded, cull_disabled, depth_test_disabled, depth_draw_never, blend_mix;
uniform float fade = 0.0;
uniform float vignette = 0.0;
void fragment() {
	float r = length(UV - vec2(0.5)) * 2.0;   // 0 centre .. 1 quad edge
	float v = smoothstep(0.35 - 0.2 * vignette, 0.75 - 0.3 * vignette, r) * vignette;
	ALBEDO = vec3(0.0);
	ALPHA = clamp(max(fade, v), 0.0, 1.0);
}
"""
	_fade_mat.shader = sh
	_fade_mat.render_priority = 127
	_fade_mesh.material_override = _fade_mat
	_fade_mesh.visible = false
	player.head.add_child(_fade_mesh)

## The vehicle to get into: any spawned vehicle (GtaVehicle.GROUP: the parked row,
## traffic, parked cars, script and police vehicles) plus the ones added here,
## whose nearest door (any door bone, 0.6 m out; bikes and boats: the seat) is
## within ENTER_RADIUS of the player's head (XR: the tracked head, not the rig's
## origin, which room-scale walking leaves behind), within 2 m of height.
## Until the feel round only the vehicles added with add_vehicle were enterable
## (the five parked by --vehicles): traffic and parked cars could not be taken.
func nearest_enterable() -> GtaVehicle:
	if player == null:
		return null
	var best: GtaVehicle = null
	var bd := ENTER_RADIUS
	var p := player.global_position
	if _is_xr() and "head" in player and player.head != null:
		p = Vector3(player.head.global_position.x, player.global_position.y, player.head.global_position.z)
	var cands: Array = vehicles.duplicate()
	if player.is_inside_tree():
		for n in player.get_tree().get_nodes_in_group(GtaVehicle.GROUP):
			if not cands.has(n):
				cands.append(n)
	# headset round 11-02: a swimmer boards a boat from the water, as in the game (it climbs aboard). The height test
	# took the rig's origin, 1.5 m under the surface while swimming, against the boat's seats 1-2 m over it: no boat
	# could be entered from the water. Swimming, a boat's (sub's, amphibian's) entry points count from the surface up
	# to BOARD_FROM_WATER_UP over it (INFERRED reach)
	var swim_y := NAN
	if "swim" in player and player.swim != null and player.swim.active() and not is_nan(player.swim.water_y):
		swim_y = float(player.swim.water_y)
	for v in cands:
		if not enterable(v):
			continue
		var from_water := not is_nan(swim_y) and ((v as GtaVehicle).kind in ["boat", "sub"] or (v as GtaVehicle).amphibious())
		# boats round 11-04: the boat's own in-water entry point (BoatBoarding: the start of its get_in_from_water /
		# climb_up_water clip) within WATER_ENTRY_RADIUS
		if from_water:
			# (boats round 2: every side's entry point, the nearest in reach)
			var eye: Vector3 = player.head.global_position if "head" in player and player.head != null else p
			var wp := BoatBoarding.water_plan_near(v as GtaVehicle, eye)
			if not wp.is_empty():
				var q0 := BoatBoarding.point_world(v as GtaVehicle, wp)
				# (scaled to ENTER_RADIUS: the water point's reach is its own)
				var d0 := Vector2(eye.x, eye.z).distance_to(Vector2(q0.x, q0.z)) * ENTER_RADIUS / BoatBoarding.WATER_ENTRY_RADIUS
				if d0 < bd:
					bd = d0
					best = v
		elif (v as GtaVehicle).kind == "boat" and BoatDeckScript.standing_on(player) == v:
			# boats round 2: standing on its deck, the seat's get_in from where it starts
			var dp := BoatBoarding.deck_entry_plan(v as GtaVehicle)
			if not dp.is_empty():
				var s0 := BoatBoarding.point_world(v as GtaVehicle, dp)
				var d1 := Vector2(p.x, p.z).distance_to(Vector2(s0.x, s0.z)) * ENTER_RADIUS / BoatBoarding.DECK_ENTRY_RADIUS
				if d1 < bd:
					bd = d1
					best = v
		for q in entry_points(v):
			if from_water:
				if q.y - swim_y > BOARD_FROM_WATER_UP or q.y < swim_y - 1.0:
					continue
			elif absf(q.y - p.y) > 2.0:
				continue
			var d := Vector2(p.x, p.z).distance_to(Vector2(q.x, q.z))
			if d < bd:
				bd = d
				best = v
	return best

## A vehicle the player can get into now: spawned, drawn, not a train carriage.
static func enterable(v: Object) -> bool:
	if not is_instance_valid(v) or not (v is GtaVehicle):
		return false
	var g := v as GtaVehicle
	# (a blown-up wreck cannot be entered: vehicles round 10-26, the destroyed jet flown again)
	return g.is_inside_tree() and g.is_visible_in_tree() and g.model != null and g.kind != "train" \
		and str(g.model.manifest.get("type", "")) != "VEHICLE_TYPE_TRAILER" and not g.wrecked()

## World points the player gets in from: 0.6 m out from each door bone (side by
## the bone's x), the driver door point, and beside the hull level with each seat
## (both sides; at most 1.6 m from the seat: wings and rotors are not the cabin):
## open bikes, quads and boats have no door bones.
static func entry_points(v: GtaVehicle) -> Array[Vector3]:
	var out: Array[Vector3] = [v.driver_door_point()]
	for d in v.model.manifest.get("doors", []):
		if v.model.bone_index(str(d)) < 0:
			continue
		var b := v.model.bone_position(str(d))
		out.append(v.global_transform * (b + Vector3(0.6 * signf(b.x if absf(b.x) > 0.05 else -1.0), 0.0, 0.3)))
	for seat in ["seat_dside_f", "seat_f", "seat_pside_f", "seat_dside_r", "seat_pside_r"]:
		if v.model.bone_index(seat) < 0:
			continue
		var sb := v.model.bone_position(seat)
		var xl := maxf(v.hull_min.x - 0.6, sb.x - 1.6)
		var xr := minf(v.hull_max.x + 0.6, sb.x + 1.6)
		out.append(v.global_transform * Vector3(xl, sb.y, sb.z))
		out.append(v.global_transform * Vector3(xr, sb.y, sb.z))
	return out

func _on_interact() -> void:
	if _busy:
		return
	if VehButtons.old and _sub_a_held():
		return   # (the submersible: the right A is its descend, as the game's pad; the left X gets out)
	if VehButtons.b_taken(player):
		return   # (12-01: the right B is the phone's back, the weapon wheel's page or the shop's back just now)
	if current:
		exit_vehicle()
	else:
		var v := nearest_enterable()
		if v:
			enter_vehicle(v)

## What drives `v` and hands it over with player_took(v): its controller, or else the
## nearest ancestor that has player_took (a car whose controller went stale: the 10-18
## playtest's traffic cars adopted from a freed TrafficPopulation kept a dead controller,
## the hand-over was skipped and the AI kept driving with its driver in the seat).
static func controller_of(v: GtaVehicle) -> Object:
	if v.controller != null and is_instance_valid(v.controller) and v.controller.has_method("player_took"):
		return v.controller
	var n := v.get_parent()
	while n != null:
		if n.has_method("player_took"):
			return n
		n = n.get_parent()
	return null

## The vehicle under the player leaves the scene (freed by whoever spawned it: e.g. a
## police unit's despawn): the player gets out at its door first.
func _on_vehicle_gone() -> void:
	if not is_inside_tree() or player == null or not is_instance_valid(player) or not player.is_inside_tree():
		return   # the whole scene is going (quit, scene change)
	if current != null and is_instance_valid(current):
		push_warning("[driver] %s left the scene with the player in it: out" % current.model_name)
		_busy = false
		exit_vehicle(true)

## A hit on the player's vehicle is felt in both hands (vehicles round 10-26, user: "aircraft damage isn't felt"): the
## game shakes the pad on vehicle impacts; here both Touch controllers pulse, amplitude dv / IMPACT_RUMBLE_DV (at
## least 0.15), 0.08 s + 0.01 s per m/s (INFERRED: the game's pad shake values are its code's). The last pulse is kept
## for tests.
const IMPACT_RUMBLE_DV := 20.0
var last_rumble := Vector2.ZERO   ## (amplitude, seconds)

func _on_vehicle_hit(_point: Vector3, dv: float) -> void:
	var amp := clampf(dv / IMPACT_RUMBLE_DV, 0.15, 1.0)
	var secs := clampf(0.08 + dv * 0.01, 0.08, 0.5)
	last_rumble = Vector2(amp, secs)
	if current != null and is_instance_valid(current) and current.is_bike and dv >= BIKE_KNOCK_OFF_DV and not _busy:
		knock_off.call_deferred(dv)
	if player == null or not _is_xr():
		return
	for hand in [player.get("left_hand"), player.get("right_hand")]:
		if hand is XRController3D:
			(hand as XRController3D).trigger_haptic_pulse("haptic", 0.0, amp, secs, 0.0)

## A bike lying on its side is stood back up as the player gets on (vehicles round 10-26: the game's rider picks a
## fallen bike up on entry): upright on its heading, its wheels on the ground under it at their rest travel, still; a
## struck traffic bike's balance controller back (knocked_down off). Returns true when it was down (> 30 deg of roll
## or pitch).
static func right_bike(v: GtaVehicle) -> bool:
	if v == null or not v.is_bike or v.global_basis.y.dot(Vector3.UP) > cos(deg_to_rad(30.0)):
		return false
	var f := -v.global_basis.z
	f.y = 0.0
	if f.length_squared() < 1e-4:
		f = v.global_basis.y
		f.y = 0.0
	var yaw := atan2(-f.x, -f.z)
	var p := v.global_position
	var lowest := INF
	for w in v.wheels:
		lowest = minf(lowest, float((w["pos"] as Vector3).y) + float(w["rest"]) - float(w["radius"]))
	var ground_y := p.y - 1.0
	if v.is_inside_tree():
		var q := PhysicsRayQueryParameters3D.create(p + Vector3.UP * 1.5, p + Vector3.DOWN * 4.0)
		q.exclude = [v.get_rid()]
		q.collision_mask = GtaVehicle.WHEEL_RAY_MASK
		var hit := v.get_world_3d().direct_space_state.intersect_ray(q)
		if not hit.is_empty():
			ground_y = float(hit["position"].y)
	v.global_transform = Transform3D(Basis(Vector3.UP, yaw), Vector3(p.x, ground_y - (lowest if is_finite(lowest) else -0.4) + 0.02, p.z))
	v.linear_velocity = Vector3.ZERO
	v.angular_velocity = Vector3.ZERO
	v.knocked_down = false
	print("[driver] %s was down: stood back up" % v.model_name)
	return true

## The player off a bike (vehicles round 10-26): a hit that changes the bike's speed by BIKE_KNOCK_OFF_DV or more, or
## the bike down on its side (BIKE_DOWN_ROLL for BIKE_DOWN_S). The game throws its rider as a ragdoll; in VR the view
## does not tumble (VR-forced, FORMATS "VR differences"): the player lands where the throw ends (along the bike's
## velocity before the hit, KNOCK_THROW_S of it, at most KNOCK_THROW_MAX m), hurt (health (dv - HIT_DEAD) x
## KNOCK_HURT_K), the bike left to fall (its balance controller off). INFERRED thresholds: the game's knock-off rule
## is its code's (SET_PED_CAN_BE_KNOCKED_OFF_VEHICLE's levels), no data.
## PlayerHealth.GROUP, by value (a reference to the combat class here would compile its chain with this script: in
## the headless --script tests that chain fails before the Game autoload exists and this script's static
## initialisers were skipped: entry_animated false, the get-out offset zero)
const PLAYER_HEALTH_GROUP := &"qc_player_health"
const BIKE_KNOCK_OFF_DV := 7.0
const BIKE_DOWN_ROLL := 60.0
const BIKE_DOWN_S := 0.3
const KNOCK_THROW_S := 0.35
const KNOCK_THROW_MAX := 6.0
const KNOCK_HURT_K := 4.0
var knocked_off := 0
var _down_t := 0.0
var _pre_hit_v := Vector3.ZERO

func knock_off(dv: float) -> void:
	if current == null or not is_instance_valid(current) or _busy:
		return
	var v := current
	var vel := _pre_hit_v if _pre_hit_v.length() > v.linear_velocity.length() else v.linear_velocity
	var throw := Vector3(vel.x, 0.0, vel.z) * KNOCK_THROW_S
	if throw.length() > KNOCK_THROW_MAX:
		throw = throw.normalized() * KNOCK_THROW_MAX
	knocked_off += 1
	print("[driver] knocked off %s (dv %.1f m/s)" % [v.model_name, dv])
	await exit_vehicle(true)
	v.knocked_down = true
	if player != null and player.is_inside_tree() and throw.length() > 0.2:
		var to := player.global_position + throw
		var q := PhysicsRayQueryParameters3D.create(player.global_position + Vector3.UP * 1.0, to + Vector3.UP * 1.0)
		q.exclude = [v.get_rid(), player.get_rid()] if player is CollisionObject3D else [v.get_rid()]
		var hit := player.get_world_3d().direct_space_state.intersect_ray(q)
		if hit.is_empty():
			player.global_position = to
	var ph := get_tree().get_first_node_in_group(PLAYER_HEALTH_GROUP) if is_inside_tree() else null
	if ph != null and ph.has_method("damage"):
		ph.call("damage", maxf(dv - GtaVehicle.HIT_DEAD_DV, 0.0) * KNOCK_HURT_K)

## Seats the player in `v` (with a fade unless `instant`).
func enter_vehicle(v: GtaVehicle, instant := false) -> void:
	_busy = true
	# frontload round: the doors' sounds (played when the entry ends, GtaAudio._on_entered) resolved and read on workers
	# meanwhile
	var ea: Node = v.get_node_or_null("EngineAudio") if is_instance_valid(v) else null
	if ea != null and ea.has_method("prepare_sound"):
		ea.call("prepare_sound", "door_open")
		ea.call("prepare_sound", "door_close")
	# main-thread round 11-10: the player's car has its breakable parts cut on a worker now (before, at its first hit:
	# a part breaking in that hit waited for the cut on the main thread). QC_OLD_PART_WAIT=1: at the first hit.
	# (12-24: started below, once the traffic has let go of the car: GtaVehicleModel.OLD_PART_COLLECT)
	var cut: bool = is_instance_valid(v) and v.model != null and not GtaVehicle._env_flag("QC_OLD_PART_WAIT")
	if cut and GtaVehicleModel.OLD_PART_COLLECT:
		v.model.prewarm_parts()
	# boats round 11-04: aboard from the water / a pier with the boat's own clips (BoatBoarding)
	var boat_plan := {} if instant else boat_entry_plan(v)
	var why := "" if instant or not boat_plan.is_empty() else anim_enter_reason(v)
	var animated := not instant and why == ""
	if not instant and not animated:
		print("[driver] entry into %s: fade (%s%s)" % [v.model_name if is_instance_valid(v) else "?", why, (", boat: " + boat_why) if boat_why != "" else ""])
		await _fade_to(1.0)
	if not is_instance_valid(v):
		_busy = false
		await _fade_to(0.0)
		return
	# a traffic / parked car (or anything with a controller) lets go of it for good; its
	# driver is jacked out (TrafficPopulation.player_took -> VehicleJack) behind the fade
	var tl := Time.get_ticks_usec()
	var ctl := controller_of(v)
	var jack := animated and boat_plan.is_empty() and _has_driver(v)
	if ctl != null:
		# (animated: the victim's clip from its start, in step with the player's jack_base_perp)
		VehicleJackScript.start_at = 0.0 if jack else VehicleJackScript.JACK_SKIP
		ctl.player_took(v)
		VehicleJackScript.start_at = VehicleJackScript.JACK_SKIP
	tl = _lap("driver.enter.took", tl)
	if cut:
		v.model.prewarm_parts()
	if v.is_bike:
		right_bike(v)
	v.wait_for_ground = false
	if v.freeze and v.freeze_mode == RigidBody3D.FREEZE_MODE_KINEMATIC:
		v.freeze = false
		v.set_physics_process(true)
	if current != null and is_instance_valid(current) and current != v and current.model:
		current.model.seat_glass(false)   # (a script moved the player from one driver's seat to another)
	current = v
	# whoever frees the vehicle under the player (a despawn, a script) gets the player out first
	if not v.tree_exiting.is_connected(_on_vehicle_gone):
		v.tree_exiting.connect(_on_vehicle_gone)
	if not v.damaged.is_connected(_on_vehicle_hit):
		v.damaged.connect(_on_vehicle_hit)
	if player is CollisionObject3D:
		_saved_layers = Vector2i(player.collision_layer, player.collision_mask)
		player.collision_layer = 0
		player.collision_mask = 0
	if player is CharacterBody3D:
		player.velocity = Vector3.ZERO
	if "seated" in player:
		player.seated = true
	else:
		player.set_physics_process(false)
	if world and "guard_paused" in world:
		world.guard_paused = true
	v.smooth_visual = true
	if GtaVehicle.uses_seated_eye(v.kind, VehicleHandling.gta_vec(v.model.manifest.get("pov_camera_offset", [0, 0, 0.6]))):
		GtaVehicle.seated_eyes[v.model_name] = seated_eye(v)
	_recentre()
	tl = _lap("driver.enter.seat", tl)
	var faded := false
	if animated:
		var seat_final := _seat_xf
		# the car stays where it is while the clips play (the game's jacked / entered car stands still): taken from
		# the traffic it had no brake or handbrake on (player_took releases them) and rolled off, past the clip's
		# "vehicle moving" limit, and the entry faded halfway (10-20 headset, 5:27)
		v.hold_still = true
		var ok := false
		if not boat_plan.is_empty():
			ok = await _play_boat_seq(v, boat_plan, seat_final, true)
		else:
			ok = await _play_enter(v, seat_final, jack)
		if is_instance_valid(v):
			v.hold_still = false
		_seat_xf = seat_final
		if not ok:
			# interrupted (the car moved, the player was hit, the car went): the rest behind the fade
			await _fade_to(1.0)
			faded = true
		if not is_instance_valid(v):
			_busy = false
			await _fade_to(0.0)
			return
	tl = Time.get_ticks_usec()
	# doors round 11-30: behind a faded entry the driver's door ends shut, as the game's ped pulls it to (d_close_in);
	# one left open (an officer's, a script's) stayed open before
	if not instant and not animated and not _old_doors and v.model != null:
		var dd := str(ee_plan(v).get("door", ""))
		if dd != "" and VehicleDoorsScript.is_open(v, dd):
			v.model.set_door(dd, 0.0)
	_seat_body(v)
	tl = _lap("driver.enter.sit", tl)
	v.brake = 0.0
	v.handbrake = false
	v.rider = true
	var bfx := v.get_node_or_null("BoatFx")
	if bfx != null:
		bfx.set("mounted", true)   # (boats round 11-04: the bow spray's mounted variant on the player's boat)
	if v.model:
		v.model.seat_glass(true)   # (the windows reflect nothing from inside: cheaper reflections 12-25)
		_dials = VehicleDials.attach(v.model, true)
	tl = _lap("driver.enter.dials", tl)
	_grab.clear()
	_prev_v = v.linear_velocity
	entered.emit(v)
	tl = _lap("driver.enter.signal", tl)
	print("[driver] in %s (%s)" % [v.model_name, "instant" if instant else ("animated" if animated and not faded else "fade")])
	if not instant and (not animated or faded):
		await _fade_to(0.0)
	_busy = false

func exit_vehicle(instant := false) -> void:
	if current == null:
		return
	_busy = true
	# boats round 11-04: off a boat on open water into it with the boat's own clip (BoatBoarding.water_exit_plan)
	var water_out := {} if instant else boat_exit_plan(current)
	var why := "" if instant or not water_out.is_empty() else anim_exit_reason(current)
	var animated := not instant and why == ""
	if not instant and not animated:
		print("[driver] exit from %s: fade (%s%s)" % [current.model_name, why, (", boat: " + boat_why) if boat_why != "" else ""])
		await _fade_to(1.0)
	var v := current
	var faded := false
	if animated:
		v.hold_still = true
		var ok := false
		if not water_out.is_empty():
			ok = await _play_boat_seq(v, water_out, _seat_xf, false)
		else:
			ok = await _play_exit(v)
		if is_instance_valid(v):
			v.hold_still = false
		if not ok:
			await _fade_to(1.0)
			faded = true
		if not is_instance_valid(v):
			current = null
			_busy = false
			await _fade_to(0.0)
			return
	current = null
	if v.tree_exiting.is_connected(_on_vehicle_gone):
		v.tree_exiting.disconnect(_on_vehicle_gone)
	if v.damaged.is_connected(_on_vehicle_hit):
		v.damaged.disconnect(_on_vehicle_hit)
	_col_hold = false
	_has_last_ok = false
	v.throttle = 0.0
	v.brake = 0.0   # (held brake at a standstill = reverse: the handbrake parks it)
	v.steer = 0.0
	v.handbrake = true
	v.rider = false
	var bfx := v.get_node_or_null("BoatFx")
	if bfx != null:
		bfx.set("mounted", false)
	v.smooth_visual = false
	if v.model:
		v.model.seat_glass(false)
	if _dials != null and is_instance_valid(_dials):
		VehicleDials.park_spare(_dials)   # (frontload round: kept for the next car of its type, else freed)
		_dials = null
		if v.model:
			VehicleDials.attach(v.model, false)   # back to the shared at-rest dials
	var spot := exit_spot(v)
	if not water_out.is_empty():
		spot = water_out["spot"]
	var out: Vector3 = spot["pos"]
	var yaw := float(spot["yaw"])
	var head_off := Vector3.ZERO
	if _is_xr() and "head" in player and player.head != null:
		# XR: the view keeps its heading (no forced turn as the fade lifts: the rig keeps its yaw, levelled) and the
		# tracked head, not the rig's origin (room-scale offset), lands over the exit spot
		yaw = atan2(-player.global_basis.z.x, -player.global_basis.z.z)
		var rel: Vector3 = player.head.global_position - player.global_position
		head_off = Vector3(rel.x, 0.0, rel.z)
	player.global_transform = Transform3D(Basis(Vector3.UP, yaw), out - head_off)
	if player is CharacterBody3D:
		player.velocity = Vector3.ZERO
	# the floor guard's "last spot it stood on" was where the player got in (the 10-19 headset run: out of a car
	# overturned on a kerb 1.5 km away, the guard judged the rig inside geometry and sent it back to the plaza
	# where it got in): the exit spot is the new last good spot
	if world != null and "_last_good" in world and not spot.get("water", false) and not spot.has("deck"):   # (not a spot in the water / on a deck that moves)
		world.set("_last_good", out)
	if "body" in player and player.body != null and player.body.has_method("stand_up"):
		player.body.stand_up()
	if player is CollisionObject3D:
		player.collision_layer = _saved_layers.x
		player.collision_mask = _saved_layers.y
		if spot.has("deck") or v.get_node_or_null("BoatDeck") != null:
			player.collision_mask |= BoatDeckScript.DECK_MASK   # (boats round 2: standing on its deck)
			if spot.has("deck"):
				player.collision_mask &= ~BoatDeckScript.SKIRT_MASK   # (the swimmer's skirt rises over the deck floor)
			if player is PhysicsBody3D:
				(player as PhysicsBody3D).add_collision_exception_with(v)
	if "head" in player and player.head is Camera3D and not _is_xr():
		player.head.rotation = Vector3(player.head.rotation.x, 0, 0)
	if "seated" in player:
		player.seated = false
	else:
		player.set_physics_process(true)
	if world and "guard_paused" in world:
		world.guard_paused = false
	exited.emit(v)
	print("[driver] out of %s (%s)" % [v.model_name, "instant" if instant else ("animated" if animated and not faded else "fade")])
	if not instant and (not animated or faded):
		await _fade_to(0.0)
	_busy = false

# -- animated entry / exit -----------------------------------------------------------------------------
## Getting in and out as GTA V's first-person view shows it, instead of a fade to black (the pause menu's Camera page
## row "Animated Vehicle Entry", QuestPrefs PREF_VEH_ENTRY: On by default; Off, or `--veh-entry=fade`, keeps the
## fade). The player's body plays the driver seat's own clips (gamedata/anims/veh@std@ds@enter_exit, the dictionary
## VehicleJack plays the victim's half from): d_open_out (opens the door from outside), get_in, d_close_in; a car
## with its driver in: jack_base_perp (pulls the driver out and gets in, the victim's jack_base_victim from its
## start beside it), d_close_in; out: get_out, d_close_out. The clips' movers share one frame (get_in's end, get_out's
## start, d_close_in and jack_base_perp's end are the same seated root, (-0.445, 0.549, -0.053); d_open_out's end and
## d_close_out the standing one), anchored so the seated root is the seat bone (where VrBody.sit_in seats the body).
## The driver door's bone follows the clip phases (opening over d_open_out / the jack's first 30 %, closing with the
## close clips; INFERRED timings: the door's own clips are not exported).
## VR comfort (FORMATS "VR differences (allowed)"): the view does not ride the clip's head. It moves level (yaw and
## position only, no pitch / roll / bob) from where the player stood to the clip's standing spot while the door
## opens, down to the seated eye height still outside the door opening, then straight in through the opening onto the
## driver's eye (the reverse on the way out), paced by the clip's mover so view and body arrive together; the
## rig's yaw turns from the player's heading to the seat's over the same stretch. The tracked head stays on top.
## The arms follow the clip (no hand IK) until the seated pose's hands-on-wheel takes over.
## Since the vehicles round 10-26 every class plays its own layout's clips (ee_plan: bikes get_in / get_out from
## their side, the Lazer's climb_up, helicopters and planes their door clips). The fade stays for what the clips do
## not cover: a vehicle moving faster than ANIM_MAX_SPEED or not upright, the standing spot without ground (a boat on
## open water) or blocked, the exit spot not the clip's, a train, or (mid-clip) the vehicle moving, the player hit,
## the vehicle gone: the rest then completes behind the fade.
const EE_DICT := "veh@std@ds@enter_exit"
const EE_CLIPS := ["d_open_out", "get_in", "d_close_in", "get_out", "d_close_out", "jack_base_perp"]
## Doors round 11-30 (the user's 11-30 headset play): the door clips from the clip-set fallbacks (ee_plan), the door's
## swing from the clips' own Door tags (door_at), a door left open closed behind a faded entry; the doors' physics in
## VehicleDoors. QC_OLD_DOORS=1: before the round.
static var _old_doors := OS.get_environment("QC_OLD_DOORS") not in ["", "0"]
const DOOR_CLIPS := ["d_open_out", "d_close_in", "d_close_out"]
const ANIM_MAX_SPEED := 1.0
const VehicleJackScript := preload("res://scripts/vehicles/vehicle_jack.gd")
static var entry_animated := true
var _anim_on := false
## the last sequence (captures, tests): "enter" / "exit", "done" / "aborted: ..."
var last_anim := {}

static func ee_clip(clip: String) -> Animation:
	return ee_clip_of(EE_DICT, clip)

static func ee_clip_of(dict: String, clip: String) -> Animation:
	var key := "%s/%s" % [dict, clip]
	if ClipDicts._anims.has(key):
		return ClipDicts._anims[key]
	var path := ClipDicts.ANIMS_DIR.path_join(dict).path_join(clip + ".tres")
	var a: Animation = ClipDicts.load_now(path) if ResourceLoader.exists(path) else null   # (never behind the loader queue)
	ClipDicts._anims[key] = a
	return a

static func _mv(a: Animation, t: float) -> Transform3D:
	return VehicleJackScript.mover(a, clampf(t, 0.0, a.length))

## Every class's own entry / exit (vehicles round 10-26, the user: "use the game's own enter / exit clips for every
## vehicle class"; until then only cars with a driver door played veh@std@ds@enter_exit and everything else faded).
## The layout's driver entry point (seat_clips.json "entry": vehiclelayouts.meta EntryPoints -> the entry point whose
## AccessableSeats has the first seat -> CVehicleEntryPointAnimInfo EntryClipSetMap / ExitClipSetMap -> clip_sets.ymt:
## converter gta5.seatclips) names its dictionary: veh@std@ds@enter_exit, veh@low@front_ds@enter_exit,
## veh@van@ds@enter_exit, veh@truck@ds@enter_exit, veh@bike@sport@front@ds, veh@bike@dirt@front@ds,
## veh@bicycle@bmx@front@ds, veh@helicopter@ds@enter_exit, veh@plane@cuban@front@ds@enter_exit,
## veh@plane@lazer@front@ds@enter_exit ... (110 of the 125 layouts; the online-only "anim@" sets fall back by class:
## EE_FALLBACK, ASSUMED close). The sequence comes from what the dictionary holds: in = d_open_out (when the layout
## has a door bone and the clip) + get_in (climb_up where there is no get_in: the Lazer's ladder) + d_close_in; out =
## get_out + d_close_out; with a driver in it, jack_base_perp + d_close_in. The seated root is the end of the in clip.
const EE_FALLBACK := {"car": EE_DICT, "bike": "veh@bike@sport@front@ds", "bicycle": "veh@bicycle@bmx@front@ds",
	"heli": "veh@helicopter@ds@enter_exit", "plane": "veh@plane@cuban@front@ds@enter_exit", "boat": "veh@boat@speed@fds@enter_exit",
	"sub": "veh@submersible@ds@enter_exit"}
static var _plans: Dictionary = {}

## {"dict", "in": [clips], "out": [clips], "jack": [clips] (none: []), "seated": the in clip ending seated,
## "door": the door bone ("" none), "seat": the seat bone}; {} when the vehicle has no usable clips.
## Whether the entry dictionary has a clip, without loading it (load-hang fix 10-28: ee_plan ran from _warm_near on the
## main thread, and a sync load() of a clip _warm_seat_clips had requested threaded waited for that load behind the
## world's queued low-priority loads: a 231 s frame on the headset with the story pack's anims mounted)
static func ee_has(dict: String, clip: String) -> bool:
	var key := "%s/%s" % [dict, clip]
	if ClipDicts._anims.has(key):
		return ClipDicts._anims[key] != null
	return ResourceLoader.exists(ClipDicts.ANIMS_DIR.path_join(dict).path_join(clip + ".tres"))

static func ee_plan(v: GtaVehicle) -> Dictionary:
	if v == null or v.model == null:
		return {}
	if _plans.has(v.model_name):
		return _plans[v.model_name]
	_load_seat_clips()
	var lay := str((_seat_clips.get("models", {}) as Dictionary).get(v.model_name, ""))
	var e: Dictionary = (_seat_clips.get("entry", {}) as Dictionary).get(lay, {})
	var cls := "bicycle" if str(v.model.manifest.get("type", "")) == "VEHICLE_TYPE_BICYCLE" else ("bike" if v.is_bike else v.kind)
	var dict := str(e.get("entry", ""))
	if dict == "" or not ee_has(dict, "get_out"):
		dict = str(EE_FALLBACK.get(cls, EE_DICT))
	var door := str(e.get("door", "door_dside_f" if dict == EE_DICT else ""))
	if door != "" and v.model.bone_index(door) < 0:
		door = ""
	var seat := "seat_dside_f" if v.model.bone_index("seat_dside_f") >= 0 else ("seat_f" if v.model.bone_index("seat_f") >= 0 else "")
	var seated := "get_in" if ee_has(dict, "get_in") else ("climb_up" if ee_has(dict, "climb_up") else "")
	var plan := {}
	if seated != "" and seat != "" and ee_has(dict, "get_out"):
		# doors round 11-30: the door clips (d_open_out, d_close_in, d_close_out) come from the dictionary's clip-set
		# fallbacks when it has none of its own, as the game resolves a clip missing from a set (clip_sets.ymt
		# fallbackId, seat_clips.json "fallbacks"): LAYOUT_STD_STRATUM's and LAYOUT_LOW_DUNE's dictionaries (-> veh@low@
		# front_ds@enter_exit), LAYOUT_TRUCK_TOW's and _BIFF's (-> veh@truck@ds@enter_exit) hold get_in / get_out only:
		# their drivers had the door snap open for get_in and snap shut at the end, no close clip; the Mixer's
		# d_close_out, the Titan's / Lazer's door clips from their common sets. (A dictionary with no get_out, e.g.
		# LAYOUT_RANGER's and LAYOUT_STD_HIGHWINDOW's, already plays the standard car's whole set: EE_FALLBACK.)
		# QC_OLD_DOORS=1: the entry dictionary's own clips only.
		var src := {}
		var has := func(c: String) -> bool:
			if ee_has(dict, c):
				return true
			if _old_doors or c not in DOOR_CLIPS:
				return false
			for d2 in dict_chain(dict).slice(1):
				if ee_has(str(d2), c):
					src[c] = str(d2)
					return true
			return false
		var inn: Array = []
		if door != "" and has.call("d_open_out"):
			inn.append("d_open_out")
		inn.append(seated)
		if door != "" and has.call("d_close_in"):
			inn.append("d_close_in")
		var out: Array = ["get_out"]
		if door != "" and has.call("d_close_out"):
			out.append("d_close_out")
		var jack: Array = []
		if has.call("jack_base_perp"):
			jack.append("jack_base_perp")
			if door != "" and has.call("d_close_in"):
				jack.append("d_close_in")
		plan = {"dict": dict, "in": inn, "out": out, "jack": jack, "seated": seated, "door": door, "seat": seat, "src": src}
	_plans[v.model_name] = plan
	return plan

## The clips' frame in the vehicle model's frame: the seated root on the seat bone.
static func ee_anchor(v: GtaVehicle) -> Transform3D:
	var plan := ee_plan(v)
	if plan.is_empty():
		var seat0 := v.model.bone_position("seat_dside_f")
		return Transform3D(Basis(), seat0) * _mv(ee_clip("get_in"), 1e6).affine_inverse()
	var seat := v.model.bone_position(str(plan["seat"]))
	return Transform3D(Basis(), seat) * _mv(ee_clip_of(str(plan["dict"]), str(plan["seated"])), 1e6).affine_inverse()

## A clip of the vehicle's own entry dictionary (its plan's; a door clip from the dictionary's fallback when the plan
## took it from there), else the cars'.
static func ee_clip_v(v: GtaVehicle, clip: String) -> Animation:
	var plan := ee_plan(v)
	if plan.is_empty():
		return ee_clip(clip)
	return ee_clip_of(str((plan.get("src", {}) as Dictionary).get(clip, plan["dict"])), clip)

## Doors round 11-30: the frame a clip of the plan plays in. The entry dictionary's own clips share one frame
## (ee_anchor); a door clip from a fallback dictionary is placed so it joins the clip it follows or precedes:
## d_open_out ends where the seated clip starts, d_close_in starts where the seated clip (and the jack) ends, on the
## seat, d_close_out starts where get_out ends.
static func ee_clip_anchor(v: GtaVehicle, clip: String) -> Transform3D:
	var anchor := ee_anchor(v)
	var plan := ee_plan(v)
	if plan.is_empty():
		return anchor
	var own := str(plan["dict"])
	if str((plan.get("src", {}) as Dictionary).get(clip, own)) == own:
		return anchor
	var a := ee_clip_v(v, clip)
	var seated := ee_clip_of(own, str(plan["seated"]))
	if a == null or seated == null:
		return anchor
	match clip:
		"d_open_out":
			return anchor * _mv(seated, 0.0) * _mv(a, 1e6).affine_inverse()
		"d_close_in":
			return anchor * _mv(seated, 1e6) * _mv(a, 0.0).affine_inverse()
		"d_close_out":
			var go := ee_clip_v(v, "get_out")
			return ee_clip_anchor(v, "get_out") * _mv(go, 1e6) * _mv(a, 0.0).affine_inverse() if go != null else anchor
	return anchor

func _has_driver(v: GtaVehicle) -> bool:
	return not v.find_children("*", "AmbientPed", true, false).is_empty()   # its driver seated in it

## Why the animated entry / exit cannot play for `v` ("" = it can). Every fallback to the fade is printed with its
## reason (the device file log, scripts/core/file_log.gd: the 10-20 headset run's entries all faded and nothing said
## why).
func _anim_shape_reason(v: GtaVehicle) -> String:
	if not entry_animated:
		return "option off (Animated Vehicle Entry / --veh-entry=fade)"
	if v == null or not is_instance_valid(v) or v.model == null:
		return "no vehicle"
	if v.kind == "train":
		return "a train"
	var plan := ee_plan(v)
	if plan.is_empty():
		return "no entry / exit clips for %s (layout %s)" % [v.model_name, (_seat_clips.get("models", {}) as Dictionary).get(v.model_name, "?")]
	if v.global_basis.y.y <= 0.9:
		return "vehicle not upright"
	if v.linear_velocity.length() >= ANIM_MAX_SPEED:
		return "vehicle moving %.1f m/s" % v.linear_velocity.length()
	return ""

func _anim_shape_ok(v: GtaVehicle) -> bool:
	return _anim_shape_reason(v) == ""

func anim_enter_reason(v: GtaVehicle) -> String:
	var r := _anim_shape_reason(v)
	if r != "":
		return r
	# the standing spot at the door holds the rig
	var stand := v.global_transform * ee_stand_point(v, false)
	var q := PhysicsRayQueryParameters3D.create(stand + Vector3.UP * 1.0, stand + Vector3.DOWN * 3.0)
	q.exclude = [v.get_rid(), player.get_rid()] if player is CollisionObject3D else [v.get_rid()]
	var hit := player.get_world_3d().direct_space_state.intersect_ray(q)
	if hit.is_empty():
		return "no ground at the door's standing spot"
	# the car itself does not count here: the clip's ped stands in the open door's swing, inside the convex hull's
	# side (the hull spans the mirrors along the whole flank); until the 10-20 fix the hull blocked the spot of every
	# car whose mirrors stand out, and the entry faded. Its seated driver (being jacked) does not count either.
	if not _capsule_free(hit["position"] + Vector3.UP * 0.02, v, true):
		return "the door's standing spot is blocked"
	return ""

## Where the entry starts standing (vehicle model frame): the end of d_open_out (the door opened), else the start of
## the first clip (a bike's get_in, the Lazer's climb_up, the jack).
static func ee_stand_point(v: GtaVehicle, jack: bool) -> Vector3:
	var plan := ee_plan(v)
	var clips: Array = plan.get("jack", []) if jack and not (plan.get("jack", []) as Array).is_empty() else plan.get("in", ["d_open_out"])
	var first := str(clips[0])
	var a := ee_clip_v(v, first)
	return (ee_clip_anchor(v, first) * _mv(a, 1e6 if first == "d_open_out" else 0.0)).origin

func anim_enter_ok(v: GtaVehicle) -> bool:
	return anim_enter_reason(v) == ""

func anim_exit_reason(v: GtaVehicle) -> String:
	var r := _anim_shape_reason(v)
	if r != "":
		return r
	var clip_pt := v.global_transform * (ee_anchor(v) * _mv(ee_clip_v(v, "get_out"), 1e6)).origin
	var spot: Vector3 = exit_spot(v)["pos"]
	if Vector2(spot.x, spot.z).distance_to(Vector2(clip_pt.x, clip_pt.z)) >= 0.1:
		return "the exit spot is not the clip's (blocked beside the door)"
	return ""

func anim_exit_ok(v: GtaVehicle) -> bool:
	return anim_exit_reason(v) == ""

## The rig's head (eye) placed at `eye` (vehicle frame) with yaw basis `b` (vehicle frame): _seat_xf.
func _view_at(eye: Vector3, b: Basis, head_local: Vector3) -> void:
	_seat_xf = Transform3D(b, eye - b * head_local)

func _player_health() -> float:
	var pw := get_tree().root.find_child("PlayerWeapons", true, false) if is_inside_tree() else null
	var h: Variant = pw.get("health") if pw != null else null
	return float(h.get("health")) if h is Object and "health" in h else -1.0

## Door opening while a clip plays (0 shut .. 1 open).
static func _door_amount(clip: String, f: float) -> float:
	match clip:
		"d_open_out":
			return smoothstep(0.25, 1.0, f)
		"jack_base_perp":
			return smoothstep(0.0, 0.3, f)
		"get_in":
			return 1.0
		"d_close_in":
			return 1.0 - smoothstep(0.15, 0.75, f)
		"get_out":
			return smoothstep(0.05, 0.45, f)
		"d_close_out":
			return 1.0 - smoothstep(0.3, 0.9, f)
	return 0.0

## Doors round 11-30: where the hand takes the door and lets it go, as phases of the clip: the clip's own "Door" tags
## (Start 1 / Start 0; the converter keeps them as metadata "door" from this round on), else DOOR_TAGS, MEASURED from
## veh@std@ds@enter_exit's tags with the converter's ycd reader (the other layouts' until their clips are exported
## again). (-1, -1): the clip has none (get_in holds the door, the jack opens it over its first 30 %, INFERRED).
const DOOR_TAGS := {"d_open_out": Vector2(0.368, 0.895), "d_close_in": Vector2(0.455, 0.758),
	"get_out": Vector2(0.071, 0.286), "d_close_out": Vector2(0.116, 0.36)}
const DOOR_CLOSING := ["d_close_in", "d_close_out"]

static func door_window(a: Animation, clip: String) -> Vector2:
	if a != null and a.has_meta("door"):
		var w: Variant = a.get_meta("door")
		if w is PackedFloat32Array and (w as PackedFloat32Array).size() >= 2:
			return Vector2((w as PackedFloat32Array)[0], (w as PackedFloat32Array)[1])
	return DOOR_TAGS.get(clip, Vector2(-1.0, -1.0))

## The door's opening (0 shut .. 1 open) at phase f of `clip`, from `from` (its opening when the clip began): the
## door clips swing it over their Door window (smoothstep, INFERRED shape) from where it was, closing to shut or
## opening to its stop; a clip with no window holds it (get_in) or opens it over its first 30 % (jack_base_perp).
static func door_at(clip: String, a: Animation, f: float, from: float) -> float:
	if _old_doors:
		return _door_amount(clip, f)
	var w := door_window(a, clip)
	if w.x < 0.0:
		match clip:
			"jack_base_perp":
				return maxf(from, smoothstep(0.0, 0.3, f))
			"get_in", "climb_up":
				return from
		return _door_amount(clip, f)
	var k := smoothstep(w.x, maxf(w.y, w.x + 0.01), f)
	if clip in DOOR_CLOSING:
		return from * (1.0 - k)
	return lerpf(from, 1.0, k)

## the clip playing now in the animated entry / exit ("" none: captures, tests)
var anim_clip := ""

## Plays `clips` on the body and the door; `view` (Callable(clip, t, f) -> void) places the view each frame.
## False when interrupted.
func _play_clips(v: GtaVehicle, clips: Array, view: Callable, what: String) -> bool:
	_anim_on = true
	var door := str(ee_plan(v).get("door", ""))
	var body: Node = player.body if "body" in player else null
	var hp0 := _player_health()
	var ok := true
	var reason := ""
	# the door's opening as the clips leave it (a door already open, an officer's, starts where it is)
	var door_now := VehicleDoorsScript.amount(v, door) if door != "" and not _old_doors else 0.0
	for clip in clips:
		var a := ee_clip_v(v, clip)
		var anchor := ee_clip_anchor(v, clip)
		var from := door_now
		anim_clip = clip
		var t := 0.0
		while t <= a.length:
			if not is_instance_valid(v) or not v.is_inside_tree():
				ok = false
				reason = "vehicle gone"
				break
			if v.linear_velocity.length() > ANIM_MAX_SPEED * 2.0:
				ok = false
				reason = "vehicle moving %.1f m/s" % v.linear_velocity.length()
				break
			var hp := _player_health()
			if hp0 >= 0.0 and hp >= 0.0 and hp < hp0:
				ok = false
				reason = "player hit"
				break
			var f := t / maxf(a.length, 1e-3)
			if door != "":
				door_now = door_at(clip, a, f, from)
				v.model.set_door(door, door_now)
			if body != null and body.has_method("pose_vehicle_clip"):
				body.pose_vehicle_clip(v.model, a, t, anchor * _mv(a, t))
			view.call(clip, t, f)
			await get_tree().process_frame
			t += get_process_delta_time()
		if not ok:
			break
	if is_instance_valid(v) and v.model and door != "":
		v.model.set_door(door, 0.0)
	anim_clip = ""
	_anim_on = false
	last_anim = {"what": what, "result": "done" if ok else "aborted: " + reason}
	print("[driver] %s animation %s" % [what, last_anim["result"]])
	return ok

func _play_enter(v: GtaVehicle, seat_final: Transform3D, jack: bool) -> bool:
	var anchor := ee_anchor(v)
	var vinv := v.global_transform.affine_inverse()
	var eye_seat := vinv * v.driver_eye().origin
	var b_seat := seat_final.basis
	var head_local := b_seat.inverse() * (eye_seat - seat_final.origin)
	# where the rig is now, in the car's frame (yaw only)
	var rig_l := vinv * player.global_transform
	var fwd := -rig_l.basis.z
	var b_start := Basis(Vector3.UP, atan2(-fwd.x, -fwd.z))
	var p_cur := rig_l * head_local
	var ground := anchor.origin.y
	var plan := ee_plan(v)
	var m_stand := ee_stand_point(v, jack)
	var eye_h := clampf(p_cur.y - ground, 1.2, 1.9)
	var p_stand := Vector3(m_stand.x, ground + eye_h, m_stand.z)
	var p_mid := Vector3(lerpf(eye_seat.x, p_stand.x, 0.5), eye_seat.y, eye_seat.z)
	var x_seat := v.model.bone_position(str(plan["seat"])).x
	var u_max := [0.0]
	var anchors := {}   # clip -> its frame (ee_clip_anchor), once per clip
	var view := func(clip: String, t: float, f: float) -> void:
		var a := ee_clip_v(v, clip)
		if not anchors.has(clip):
			anchors[clip] = ee_clip_anchor(v, clip)
		var x := ((anchors[clip] as Transform3D) * _mv(a, t)).origin.x
		var u := clampf((x - m_stand.x) / (x_seat - m_stand.x), 0.0, 1.0) if absf(x_seat - m_stand.x) > 0.05 else 1.0
		u = maxf(u, u_max[0])
		if clip == "d_close_in":
			u = 1.0
		u_max[0] = u
		var approach := 1.0
		if clip == "d_open_out":
			approach = smoothstep(0.0, 1.0, f)
		elif clip == "jack_base_perp":
			approach = smoothstep(0.0, 0.3, f)
		var eye: Vector3
		if u <= 0.0:
			eye = p_cur.lerp(p_stand, approach)
		elif u < 0.5:
			eye = p_stand.lerp(p_mid, smoothstep(0.0, 1.0, u / 0.5))
		else:
			eye = p_mid.lerp(eye_seat, smoothstep(0.0, 1.0, (u - 0.5) / 0.5))
		_view_at(eye, b_start.slerp(b_seat, smoothstep(0.0, 1.0, u)), head_local)
	var clips: Array = plan["jack"] if jack and not (plan["jack"] as Array).is_empty() else plan["in"]
	return await _play_clips(v, clips, view, "enter")

func _play_exit(v: GtaVehicle) -> bool:
	var anchor := ee_anchor(v)
	var vinv := v.global_transform.affine_inverse()
	var eye_seat := vinv * v.driver_eye().origin
	var b0 := _seat_xf.basis
	var head_local := _head_rig()
	var ground := anchor.origin.y
	var plan := ee_plan(v)
	var m_out := (anchor * _mv(ee_clip_v(v, "get_out"), 1e6)).origin
	var eye_h := float(player.get("EYE_HEIGHT")) if "EYE_HEIGHT" in player else 1.65
	var p_out := Vector3(m_out.x, ground + eye_h, m_out.z)
	var p_mid := Vector3(lerpf(eye_seat.x, p_out.x, 0.5), eye_seat.y, eye_seat.z)
	var x_seat := v.model.bone_position(str(plan["seat"])).x
	var view := func(clip: String, t: float, _f: float) -> void:
		var u := 1.0
		if clip == "get_out":
			var x := (anchor * _mv(ee_clip_v(v, clip), t)).origin.x
			u = clampf((x - x_seat) / (m_out.x - x_seat), 0.0, 1.0) if absf(m_out.x - x_seat) > 0.05 else 1.0
		var eye: Vector3
		if u < 0.5:
			eye = eye_seat.lerp(p_mid, smoothstep(0.0, 1.0, u / 0.5))
		else:
			eye = p_mid.lerp(p_out, smoothstep(0.0, 1.0, (u - 0.5) / 0.5))
		_view_at(eye, b0, head_local)
	return await _play_clips(v, plan["out"], view, "exit")

## Boats round 11-04: the player is swimming (PlayerSwim).
func _swimming() -> bool:
	return player != null and "swim" in player and player.swim != null and player.swim.active()

## The boat entry `v` takes now ({} none: the usual entry): from the water, the boat's water plan when the swimmer is
## in its reach (BoatBoarding.water_plan); on foot beside a boat on a pier / dock, its pier plan when the plan's
## standing spot has ground under it (the dinghy's pier_get_in when that ground is PIER_RISE_MIN over its deck-level
## get_in's start; the speedboats' climb_up + get_in). The boat must be upright and slower than ANIM_MAX_SPEED.
func boat_entry_plan(v: GtaVehicle) -> Dictionary:
	boat_why = ""
	if v == null or not is_instance_valid(v) or v.model == null or v.kind != "boat" or BoatBoarding.off() or not entry_animated:
		boat_why = "not a boat / off"
		return {}
	if v.global_basis.y.y <= 0.9 or v.linear_velocity.length() >= ANIM_MAX_SPEED:
		boat_why = "not upright or moving %.1f m/s" % v.linear_velocity.length()
		return {}
	var eye: Vector3 = player.head.global_position if "head" in player and player.head != null else player.global_position + Vector3.UP * 1.65
	if _swimming():
		# (boats round 2: the nearest of its entry points in reach, either side, the stern)
		var wp := BoatBoarding.water_plan_near(v, eye)
		if not wp.is_empty():
			print("[driver] %s from the water (%s): %s" % [v.model_name, wp.get("ep", ""), wp["seq"]])
			return wp
		var w0 := BoatBoarding.water_plan(v)
		boat_why = "no water plan" if w0.is_empty() else "entry points out of reach of the eye %s (%s at %s)" % [eye, w0.get("ep", ""), BoatBoarding.point_world(v, w0)]
		return {}
	var feet := player.global_position
	# boats round 2: standing on its deck (BoatDeck), the seat's get_in from its start
	if BoatDeckScript.standing_on(player) == v:
		var dp := BoatBoarding.deck_entry_plan(v)
		if not dp.is_empty():
			var s0 := BoatBoarding.point_world(v, dp)
			if Vector2(feet.x, feet.z).distance_to(Vector2(s0.x, s0.z)) <= BoatBoarding.DECK_ENTRY_RADIUS + 0.4:
				print("[driver] %s from the deck: %s" % [v.model_name, dp["seq"]])
				return dp
		boat_why = "on the deck, %s" % ("no deck get_in" if dp.is_empty() else "too far from the helm")
		return {}
	var best := {}
	var best_d := INF
	for high in [true, false]:
		for pp in BoatBoarding.pier_plans(v, high):
			var stand := BoatBoarding.point_world(v, pp)
			if high:
				# the dinghy's deck-level get_in start vs the ground under the player
				var low := ee_clip_of(BoatBoarding.find_clip(BoatBoarding._entry_dict(v), "get_in"), "get_in")
				if low == null or feet.y - (v.model.global_transform * (ee_anchor(v) * _mv(low, 0.0)).origin).y < BoatBoarding.PIER_RISE_MIN:
					continue
			var dd := Vector2(feet.x, feet.z).distance_to(Vector2(stand.x, stand.z))
			if dd > ENTER_RADIUS + 1.0 or dd >= best_d:
				continue
			var q := PhysicsRayQueryParameters3D.create(stand + Vector3.UP * 1.0, stand + Vector3.DOWN * 1.5)
			q.exclude = [v.get_rid(), player.get_rid()] if player is CollisionObject3D else [v.get_rid()]
			if player.get_world_3d().direct_space_state.intersect_ray(q).is_empty():
				continue
			best = pp
			best_d = dd
		if not best.is_empty():
			print("[driver] %s from the pier (%s): %s" % [v.model_name, best.get("ep", ""), best["seq"]])
			return best
	boat_why = "on foot, no pier plan in reach"
	return {}

## Why the last boat_entry_plan / boat_exit_plan was {} (printed with the fade fallback; captures, tests).
var boat_why := ""

## Off `v` into the water ({} none): a boat on water where the usual exit spot is in the water (exit_spot "water"),
## its water exit clip; "spot": where the clip ends, as the swimmer stands there.
func boat_exit_plan(v: GtaVehicle) -> Dictionary:
	boat_why = ""
	if v == null or not is_instance_valid(v) or v.model == null or v.kind != "boat" or BoatBoarding.off() or not entry_animated:
		boat_why = "not a boat / off"
		return {}
	if v.global_basis.y.y <= 0.9 or v.linear_velocity.length() >= ANIM_MAX_SPEED:
		boat_why = "not upright or moving %.1f m/s" % v.linear_velocity.length()
		return {}
	# boats round 2: up onto the deck (the speedboats' get_out, the dinghy's get_out_to_stand) where it ends over the
	# boat's deck (BoatDeck) with room for the rig
	var dk := _deck_exit(v)
	if not dk.is_empty():
		return dk
	var deck_why := boat_why
	if v.get_node_or_null("BoatDeck") != null:
		print("[driver] %s: no deck exit (%s)" % [v.model_name, deck_why])
	var spot := exit_spot(v)
	if not spot.get("water", false):
		boat_why = "the exit spot %s is not in the water%s" % [spot.get("pos"), ("; deck: " + deck_why) if deck_why != "" else ""]
		return {}
	var xp := BoatBoarding.water_exit_plan(v)
	if xp.is_empty():
		boat_why = "no water exit clip"
		return {}
	var end: Vector3 = v.model.global_transform * (xp["point"] as Vector3)
	var wh := VehicleDynamics.water_quad_height(v, end)
	if is_nan(wh):
		boat_why = "no water at the clip's end %s" % end
		return {}
	var feet := Vector3(end.x, wh + PlayerSwim.EYE_ABOVE_SURFACE - PlayerSwim.EYE_HEIGHT, end.z)
	if not _capsule_free(feet, v):
		boat_why = "the clip's end %s is blocked" % feet
		return {}
	var out := xp.duplicate()
	out["spot"] = {"pos": feet, "yaw": spot["yaw"], "water": true}
	return out

## Boats round 2: the deck exit of `v` ({} none; boat_why says why): BoatBoarding.deck_exit_plan whose end lies over
## the boat's own deck (BoatDeck.floor_at within DECK_END_TOL of the clip's root) and holds the rig's capsule (the
## boat's convex hull left out: the player does not collide with it near a deck). "spot": standing there, "deck": v.
const DECK_END_TOL := 0.3
const DECK_CLEAR := 0.15   ## m over the deck floor the exit spot's capsule is tested (INFERRED)

## The body's root height over its feet (the clips' mover height; 1.0 m without a body).
func _root_lift() -> float:
	var body: Node = player.body if player != null and "body" in player else null
	var av: Variant = body.get("avatar") if body != null else null
	if av is PedAvatar:
		return (av as PedAvatar).root_height * (av as PedAvatar).scale.y
	return 1.0

func _deck_exit(v: GtaVehicle) -> Dictionary:
	if v.get_node_or_null("BoatDeck") == null:
		boat_why = "no deck"
		return {}
	var dp := BoatBoarding.deck_exit_plan(v)
	if dp.is_empty():
		boat_why = "no deck exit clip"
		return {}
	# (the clips' mover is the ped root, the avatar's root height over the feet: VrBody.pose_vehicle_clip)
	var end: Vector3 = v.model.global_transform * ((dp["point"] as Vector3) - Vector3.UP * _root_lift())
	var fy := BoatDeckScript.floor_at(v, end)
	if is_nan(fy) or absf(fy - end.y) > DECK_END_TOL:
		boat_why = "%s ends off the deck (%s, floor %s)" % [dp["seq"][0][1], end, fy]
		return {}
	var feet := Vector3(end.x, fy + 0.02, end.z)
	var ex: Array[RID] = [v.get_rid()]
	# (its own deck left out too: the clip puts the ped there; a boat rocking at rest tilted its seat backs into the
	# capsule (the Jetmax off Del Perro), and the rig settles on the floor by itself)
	for dn in ["BoatDeck", "BoatSkirt"]:
		var dnode := v.get_node_or_null(dn) as CollisionObject3D
		if dnode != null:
			ex.append(dnode.get_rid())
	if player is CollisionObject3D:
		ex.append((player as CollisionObject3D).get_rid())
	# (the swimmer's skirt left out: boarded from the water, the saved mask still has it, and it stands over the
	# waterline inside the hull's outline, where the deck is)
	# (tested DECK_CLEAR over the floor: a boat rocking at rest tilts the floor under the capsule's round bottom)
	var probe := feet + Vector3.UP * DECK_CLEAR
	if not _capsule_free_ex(probe, ex, BoatDeckScript.SKIRT_MASK):
		boat_why = "%s's end %s is blocked (by %s)" % [dp["seq"][0][1], feet, _blocker(probe, ex, BoatDeckScript.SKIRT_MASK)]
		return {}
	var out := dp.duplicate()
	var fwd := -(v.model.global_transform.basis * Basis(Vector3.UP, float(dp["yaw"]))).z
	out["spot"] = {"pos": feet, "yaw": atan2(-fwd.x, -fwd.z), "deck": v}
	return out

## Plays a boat plan's clip sequence on the body (BoatBoarding: [[dict, clip], ...] in one anchored frame), the view on
## the clips' own head (VR comfort: level, smoothed, position only; the yaw turns from the player's to the seat's over
## the sequence, as the land entry's). In (`entering`): first ALIGN_S drawing the view from the swimmer's eye onto the
## clip's start (the game's water_align), the last BOAT_VIEW_SETTLE_S onto the driver's eye. Out: from the driver's eye
## onto the clip's head. False when interrupted.
const BOAT_VIEW_SMOOTH_S := 0.12
const BOAT_VIEW_SETTLE_S := 0.35

func _play_boat_seq(v: GtaVehicle, plan: Dictionary, seat_final: Transform3D, entering: bool) -> bool:
	_anim_on = true
	var anchor: Transform3D = plan["anchor"]
	var seq: Array = plan["seq"]
	var vinv := v.global_transform.affine_inverse()
	var eye_seat := vinv * v.driver_eye().origin
	var b_seat := seat_final.basis
	var head_local := b_seat.inverse() * (eye_seat - seat_final.origin) if entering else _head_rig()
	var rig_l := vinv * player.global_transform
	var fwd := -rig_l.basis.z
	var b_start := Basis(Vector3.UP, atan2(-fwd.x, -fwd.z)) if entering else _seat_xf.basis
	var p_cur := rig_l * head_local if entering else eye_seat
	var body: Node = player.body if "body" in player else null
	var av: Variant = body.get("avatar") if body != null else null
	var sk: Skeleton3D = (av as PedAvatar).skeleton if av is PedAvatar else null
	var hi := sk.find_bone("SKEL_Head") if sk != null else -1
	var rel := Transform3D()
	var lift := 1.0
	if hi >= 0:
		rel = (body as Node3D).global_transform.affine_inverse() * sk.global_transform
		lift = (av as PedAvatar).root_height * (av as PedAvatar).scale.y
	var total := 0.0
	var anims: Array = []
	var poses: Array = []
	for pair in seq:
		var a := BoatBoarding._anim(pair)
		if a == null:
			_anim_on = false
			return false
		anims.append(a)
		poses.append(ClipPoseScript.new(a, sk) if hi >= 0 else null)
		total += a.length
	var hp0 := _player_health()
	var ok := true
	var reason := ""
	var e_s := p_cur
	var prev_eye := Vector3(NAN, NAN, NAN)
	var max_step := 0.0   ## the view's fastest speed (m/s), for tests (VR comfort)
	var align := BoatBoarding.ALIGN_S if entering else 0.0
	var tt := -align   # sequence clock (negative: the align)
	var done_t := 0.0
	var i := 0
	while i < anims.size():
		if not is_instance_valid(v) or not v.is_inside_tree():
			ok = false
			reason = "vehicle gone"
			break
		if v.linear_velocity.length() > ANIM_MAX_SPEED * 2.0:
			ok = false
			reason = "vehicle moving %.1f m/s" % v.linear_velocity.length()
			break
		var hp := _player_health()
		if hp0 >= 0.0 and hp >= 0.0 and hp < hp0:
			ok = false
			reason = "player hit"
			break
		var a: Animation = anims[i]
		var t := clampf(tt - done_t, 0.0, a.length)
		if body != null and body.has_method("pose_vehicle_clip"):
			body.pose_vehicle_clip(v.model, a, t, anchor * _mv(a, t))
		# the clip's head (its eye) in the vehicle's frame, else its root 0.7 m up
		var target: Vector3
		if hi >= 0:
			target = BoatBoarding.head_at(anchor, a, poses[i], hi, t, rel, lift) * GtaVehicle.SEATED_EYE_IN_HEAD
		else:
			target = (anchor * _mv(a, t)).origin + Vector3.UP * 0.7
		var dt := get_process_delta_time()
		if tt < 0.0:
			# the align: from the swimmer's eye onto the clip's start
			e_s = p_cur.lerp(target, smoothstep(0.0, 1.0, (tt + align) / maxf(align, 1e-3)))
		else:
			e_s = e_s.lerp(target, 1.0 - exp(-dt / BOAT_VIEW_SMOOTH_S))
		var eye := e_s
		var left := total - maxf(tt, 0.0)
		if entering and left < BOAT_VIEW_SETTLE_S:
			eye = e_s.lerp(eye_seat, smoothstep(0.0, 1.0, 1.0 - left / BOAT_VIEW_SETTLE_S))
		var f := clampf(maxf(tt, 0.0) / maxf(total, 1e-3), 0.0, 1.0)
		var b := b_start.slerp(b_seat, smoothstep(0.0, 1.0, f)) if entering else b_start
		if not is_nan(prev_eye.x):
			max_step = maxf(max_step, eye.distance_to(prev_eye) / maxf(dt, 1e-3))
		prev_eye = eye
		_view_at(eye, b, head_local)
		await get_tree().process_frame
		tt += get_process_delta_time()
		if tt - done_t > a.length:
			done_t += a.length
			i += 1
	_anim_on = false
	last_anim = {"what": "enter" if entering else "exit", "result": "done" if ok else "aborted: " + reason, "seq": seq, "view_speed_max": max_step}
	print("[driver] boat %s animation %s (%s)" % ["enter" if entering else "exit", last_anim["result"], seq])
	return ok

## The tracked head in the rig's frame (desktop: the standing eye height, as _recentre).
func _head_rig() -> Vector3:
	if _is_xr() and "head" in player and player.head != null:
		return player.to_local(player.head.global_position)
	return Vector3(0, 1.65, 0)

## Where the player stands after getting out: {"pos": feet (world), "yaw": facing}. GTA's driver get-out clip
## (veh@std@ds@enter_exit get_out, 0.93 s) moves the ped's mover from the seat to beside the door: its root
## motion (gamedata/anims metadata, Godot axes) is 0.92 m out to the left and 0.14 m back, facing the car's
## forward; cars whose own layout clip is not exported use it (ASSUMED close, as the jack does), bikes, boats and
## aircraft stand 0.45 m out from the hull level with the seat. The spot must hold the rig's capsule (the car
## itself counts: an overturned car lies over its door point, the 10-19 headset run's kerb flip); when it does not,
## further out, the other side, behind, in front, and last on the hull's top. The car's level frame (yaw only)
## places the fallbacks of an overturned car.
const GET_OUT_CLIP := "res://gamedata/anims/veh@std@ds@enter_exit/get_out.tres"
const EXIT_HULL_GAP := 0.45
static var _get_out_off := Vector3.INF

static func get_out_offset() -> Vector3:
	if _get_out_off == Vector3.INF:
		_get_out_off = Vector3(-0.92, 0.0, 0.14)   # (the clip's value, when it is not exported)
		# (ClipDicts.load_now: a finished request taken, a queued one never waited for)
		var a: Animation = ClipDicts.load_now(GET_OUT_CLIP) if ResourceLoader.exists(GET_OUT_CLIP) else null
		if a != null and a.has_meta("mover_t"):
			var jack: GDScript = load("res://scripts/vehicles/vehicle_jack.gd")
			var m0: Transform3D = jack.mover(a, 0.0)
			var m1: Transform3D = jack.mover(a, a.length)
			var d := (m0.affine_inverse() * m1).origin
			_get_out_off = Vector3(d.x, 0.0, d.z)
	return _get_out_off

## The vehicle's own get_out clip's root motion (vehicles round 10-26: every class's, ee_plan), cached per dictionary;
## the cars' get_out_offset where the vehicle has no plan.
static var _go_offsets: Dictionary = {}
static func get_out_offset_v(v: GtaVehicle) -> Vector3:
	var plan := ee_plan(v)
	if plan.is_empty() or str(plan["dict"]) == EE_DICT:
		return get_out_offset()
	var dict := str(plan["dict"])
	if not _go_offsets.has(dict):
		var a := ee_clip_of(dict, "get_out")
		var off := get_out_offset()
		if a != null and a.has_meta("mover_t"):
			var m0: Transform3D = VehicleJackScript.mover(a, 0.0)
			var m1: Transform3D = VehicleJackScript.mover(a, a.length)
			var d := (m0.affine_inverse() * m1).origin
			off = Vector3(d.x, 0.0, d.z)
		_go_offsets[dict] = off
	return _go_offsets[dict]

func exit_spot(v: GtaVehicle) -> Dictionary:
	var face := atan2(-v.global_basis.z.x, -v.global_basis.z.z)
	var upright := v.global_basis.y.y > 0.5
	var frame := v.global_transform if upright else Transform3D(Basis(Vector3.UP, face), v.global_position)
	var seat_b := "seat_dside_f" if v.model.bone_index("seat_dside_f") >= 0 else "seat_f"
	var seat := v.model.bone_position(seat_b)
	var cands: Array[Vector3] = []   # vehicle frame (x, z); y: the seat's
	var clip_spot := not ee_plan(v).is_empty() and v.kind != "train"
	if clip_spot:
		# the get_out clip's end in the clips' frame (ee_anchor: the in clip's seated root on the seat); the cars'
		# std dictionary keeps the root-motion offset from the seat (its get_out starts where get_in ends)
		if str(ee_plan(v)["dict"]) == EE_DICT:
			var o := get_out_offset()
			cands.append(Vector3(seat.x + o.x, seat.y, seat.z + o.z))
		else:
			var e := (ee_anchor(v) * _mv(ee_clip_v(v, "get_out"), 1e6)).origin
			cands.append(Vector3(e.x, seat.y, e.z))
	if upright:
		# the door point (aircraft, boats: their door bone; wings and floats stand out of the hull box)
		cands.append(v.global_transform.affine_inverse() * v.driver_door_point())
		cands.append(Vector3(maxf(v.hull_min.x - EXIT_HULL_GAP, seat.x - 1.2), seat.y, seat.z))
	var side := minf(v.hull_min.x - EXIT_HULL_GAP, seat.x - 0.5)
	cands.append(Vector3(side, seat.y, seat.z))
	cands.append(Vector3(side - 0.5, seat.y, seat.z))
	cands.append(Vector3(maxf(v.hull_max.x + EXIT_HULL_GAP, -seat.x + 0.5), seat.y, seat.z))
	cands.append(Vector3(seat.x, seat.y, v.hull_max.z + EXIT_HULL_GAP + 0.3))
	cands.append(Vector3(seat.x, seat.y, v.hull_min.z - EXIT_HULL_GAP - 0.3))
	var space := player.get_world_3d().direct_space_state
	var top := v.global_position.y + maxf(v.hull_max.y, 1.0) + 1.5
	for ci in cands.size():
		var c: Vector3 = cands[ci]
		var w := frame * c
		var q := PhysicsRayQueryParameters3D.create(Vector3(w.x, top, w.z), Vector3(w.x, v.global_position.y - absf(v.hull_min.y) - 4.0, w.z))
		q.exclude = [v.get_rid(), player.get_rid()] if player is CollisionObject3D else [v.get_rid()]
		q.hit_back_faces = true
		var hit := space.intersect_ray(q)
		# water round 10-27: water beside the vehicle deeper than a swimmer stands (a boat on open water, a sunk car):
		# out into the water there (PlayerSwim takes the rig: at the surface, or under it and up), as the game does
		var wh := VehicleDynamics.water_quad_height(v, w)
		if not is_nan(wh) and (hit.is_empty() or (hit["position"] as Vector3).y < wh - PlayerSwim.SWIM_START_DEPTH):
			var seat_w := frame * seat
			var pw := Vector3(w.x, minf(seat_w.y - 0.5, wh + PlayerSwim.EYE_ABOVE_SURFACE - PlayerSwim.EYE_HEIGHT), w.z)
			if _capsule_free(pw, v, ci == 0 and upright and clip_spot and v.kind == "car"):
				return {"pos": pw, "yaw": face, "water": true}
			continue
		if hit.is_empty():
			continue
		var p: Vector3 = hit["position"] + Vector3.UP * 0.02
		# the get-out clip's own spot (the first candidate of an upright car): the car's convex hull does not count
		# (its flank spans the mirrors: it covered the clip's spot of most cars and the exit faded, 10-20 headset)
		# (the hull is ignored for the clip's spot of cars and two-wheelers only: a quad's, an amphibian's or a
		# submarine's convex hull reaches over its own get_out spot and the rig stood inside it)
		if _capsule_free(p, v, ci == 0 and upright and clip_spot and (v.is_bike or (v.kind == "car" and not v.amphibious()))):
			return {"pos": p, "yaw": face}
	if upright and v.kind in ["boat", "sub"]:
		# a boat with no room beside it in the water nor anywhere to stand (water round 10-27: open water is swum in
		# above): the player stands up at the helm, on the deck beside the seat (INFERRED floor 0.5 m under the seat
		# bone). Before: "on top of the hull", the Marquis's mast top 20 m up.
		var helm := frame * Vector3(seat.x, seat.y - 0.5, seat.z)
		push_warning("[driver] open water beside %s: out at the helm %s" % [v.model_name, helm])
		return {"pos": helm, "yaw": face}
	# nowhere beside it: on top of the hull (the game climbs out of an overturned car onto it)
	var roof :=v.global_position + Vector3.UP * (maxf(v.hull_max.y, 0.5) + 0.05)
	var q2 := PhysicsRayQueryParameters3D.create(roof + Vector3.UP * 2.0, roof + Vector3.DOWN * 4.0)
	q2.exclude = [player.get_rid()] if player is CollisionObject3D else []
	q2.hit_back_faces = true
	var h2 := space.intersect_ray(q2)
	if not h2.is_empty():
		roof = h2["position"] + Vector3.UP * 0.02
	push_warning("[driver] no room beside %s: out on top at %s" % [v.model_name, roof])
	return {"pos": roof, "yaw": face}

## The rig's capsule standing at `feet` touches nothing (the vehicle itself included; aircraft left out: their one
## convex hull spans the rotor disc / wings over the door); true when the rig has no shape.
func _capsule_free(feet: Vector3, v: GtaVehicle, ignore_vehicle := false) -> bool:
	if not (player is CollisionObject3D):
		return true
	if ignore_vehicle:
		var ex: Array[RID] = [player.get_rid(), v.get_rid()]
		for n in v.find_children("*", "CollisionObject3D", true, false):
			ex.append((n as CollisionObject3D).get_rid())
		return _capsule_free_ex(feet, ex)
	# (typed: the untyped ternary array failed the call for every aircraft exit: "does not have the same element type")
	var ex2: Array[RID] = [player.get_rid()]
	if v.kind in ["heli", "plane"]:
		ex2.append(v.get_rid())
	return _capsule_free_ex(feet, ex2)

## What the rig's capsule at `feet` touches (names, for the logs).
func _blocker(feet: Vector3, exclude: Array[RID], drop_mask := 0) -> String:
	var cs: CollisionShape3D = null
	for ch in player.get_children():
		if ch is CollisionShape3D and (ch as CollisionShape3D).shape != null:
			cs = ch
			break
	if cs == null:
		return "-"
	var sq := PhysicsShapeQueryParameters3D.new()
	sq.shape = cs.shape
	sq.transform = Transform3D(Basis(), feet + Vector3.UP * 0.05) * cs.transform
	sq.collision_mask = (_saved_layers.y if _saved_layers.y != 0 else 1) & ~drop_mask
	sq.exclude = exclude
	var names := PackedStringArray()
	for h in player.get_world_3d().direct_space_state.intersect_shape(sq, 4):
		var o: Object = h.get("collider")
		names.append(str((o as Node).get_path()) if o is Node else str(o))
	return ", ".join(names)

func _capsule_free_ex(feet: Vector3, exclude: Array[RID], drop_mask := 0) -> bool:
	var cs: CollisionShape3D = null
	for ch in player.get_children():
		if ch is CollisionShape3D and (ch as CollisionShape3D).shape != null:
			cs = ch
			break
	if cs == null:
		return true
	var sq := PhysicsShapeQueryParameters3D.new()
	sq.shape = cs.shape
	sq.transform = Transform3D(Basis(), feet + Vector3.UP * 0.05) * cs.transform
	sq.collision_mask = (_saved_layers.y if _saved_layers.y != 0 else 1) & ~drop_mask
	sq.exclude = exclude
	return player.get_world_3d().direct_space_state.intersect_shape(sq, 1).is_empty()

## The player's body (VrBody) sits in the driver's seat: seat bone, the layout's
## sitting clip (gamedata/ai/seat_clips.json: vehiclelayouts -> clip set; cars
## veh@std@ds@base, the bagger veh@bike@police@front@base ...).
const SEAT_CLIPS := "res://gamedata/ai/seat_clips.json"
static var _seat_clips: Dictionary = {}

## The driver seat's clip dictionary of `v` (seat_clips.json's layout, seat 0; the standard car's / sports bike's
## when the layout has none): the one _seat_body sits the body with.
static func driver_seat_dict(v: GtaVehicle) -> String:
	_load_seat_clips()
	var dict_name := "veh@bike@sport@front@base" if v.is_bike else "veh@std@ds@base"
	var lay: String = str(_seat_clips.get("models", {}).get(v.model_name, ""))
	for s in _seat_clips.get("layouts", {}).get(lay, []):
		if int(s.get("seat", -9)) == 0:
			dict_name = str(s.get("dict", dict_name))
	return seat_dict_resolved(dict_name)

## Boats round 11-04: a seat dictionary that holds no sitting clip takes its clip set's fallback's (clip_sets.ymt
## fallbackId, as the game resolves a clip missing from a set): the Tropic's / Suntrap's veh@boat@tropic@fds@base and the
## Squalo's veh@boat@squalo@fds@base hold only enter / exit / jack clips and fall back to veh@boat@speed@fds@base (whose
## sit_idle and pov_steer the body then plays; it sat in the cars' sit before). seat_clips.json "fallbacks" (dict ->
## [fallback dicts], converter gta5.seatclips) when present, else SEAT_DICT_FALLBACK (the same chains, names only:
## converter run 11-04). QC_OLD_BOAT_EYE=1: the layout's own dictionary, as before.
const SEAT_DICT_FALLBACK := {
	"veh@boat@tropic@fds@base": ["veh@boat@speed@fds@base"],
	"veh@boat@squalo@fds@base": ["veh@boat@speed@fds@base"],
	"veh@boat@tropic@fps@base": ["veh@boat@speed@fps@base"],
	"veh@boat@squalo@fps@base": ["veh@boat@speed@fps@base"],
	"veh@boat@marquis@ps@base": ["veh@boat@speed@fps@base"],
	"veh@boat@passenger@enter_exit": ["veh@boat@speed@fps@base"],
	"veh@boat@tropic@rear@enter_exit": ["veh@boat@tropic@fds@enter_exit", "veh@boat@speed@fds@enter_exit"],
	"veh@boat@squalo@rear@enter_exit": ["veh@boat@speed@fds@enter_exit"],
	"veh@boat@tropic@fds@enter_exit": ["veh@boat@speed@fds@enter_exit"],
	"veh@boat@squalo@fds@enter_exit": ["veh@boat@speed@fds@enter_exit"],
	"veh@boat@marquis@ds@enter_exit": ["veh@boat@predator@ds@enter_exit"],
}

## The dictionary and its clip-set fallbacks, in the game's search order.
static func dict_chain(dict_name: String) -> Array:
	_load_seat_clips()
	var fb: Dictionary = _seat_clips.get("fallbacks", SEAT_DICT_FALLBACK)
	var out: Array = [dict_name]
	for d in fb.get(dict_name, []):
		out.append(str(d))
	return out

static func seat_dict_resolved(dict_name: String) -> String:
	if OS.get_environment("QC_OLD_BOAT_EYE") == "1":
		return dict_name
	for d in dict_chain(dict_name):
		for c in SEAT_CLIP_ORDER:
			if ee_has(str(d), c):
				return str(d)
	return dict_name

func _seat_body(v: GtaVehicle) -> void:
	_manual_lights = false
	_lights_t = 0.0
	if not ("body" in player) or player.body == null or not player.body.has_method("sit_in") or v.model == null:
		return
	var bone := "seat_dside_f" if v.model.bone_index("seat_dside_f") >= 0 else "seat_f"
	_load_seat_clips()
	_poll_seat_clips()   # (no wait: sit_in reads a clip not in yet past the loader queue, ClipDicts.load_now)
	var dict_name := driver_seat_dict(v)
	# the model node: drawn at the vehicle's interpolated pose (GtaVehicle.smooth_visual)
	player.body.sit_in(v.model, v.model.bone_position(bone), dict_name, seat_clip_name(dict_name))

## The sitting clip of a seat dictionary (boats round 11-04): "sit" (cars, bikes), else "still", else "sit_idle" (the
## boats' veh@boat@jetski@front@base, veh@boat@speed@fds@base, @tropic, @marquis ... hold no "sit": the body sat in
## the cars' veh@std@ds@base sit on the Seashark and every speedboat). VrWheelGrip reads the same order.
const SEAT_CLIP_ORDER := ["sit", "still", "sit_idle"]

static func seat_clip_name(dict_name: String) -> String:
	# (boat seats only: the other layouts keep "sit", whatever VrBody falls back to when it is missing)
	if OS.get_environment("QC_OLD_BOAT_EYE") == "1" or not dict_name.begins_with("veh@boat@"):
		return "sit"
	for c in SEAT_CLIP_ORDER:
		if ee_has(dict_name, c):
			return c
	return "sit"

## The driver's seated eye in `v`'s model frame (boats round 11-04, GtaVehicle.uses_seated_eye): the layout's sitting
## clip posed on the player's skeleton (ClipPose at t 0), its SKEL_Head placed as VrBody.sit_in places the body (the
## ped root on the seat bone), + GtaVehicle.SEATED_EYE_IN_HEAD in the head's frame. Stored in GtaVehicle.seated_eyes.
## Without a body (or the clip): the seat + SEATED_EYE_FALLBACK (the probe's head rise over the boats' seats,
## 0.63-0.70 m, + the eye).
const SEATED_EYE_FALLBACK := Vector3(0.0, 0.72, 0.0)
const ClipPoseScript := preload("res://scripts/chars/clip_pose.gd")

func seated_eye(v: GtaVehicle) -> Vector3:
	var bone := "seat_dside_f" if v.model.bone_index("seat_dside_f") >= 0 else "seat_f"
	var seat := v.model.bone_position(bone)
	var eye := seat + SEATED_EYE_FALLBACK
	var dict_name := driver_seat_dict(v)
	var a: Animation = ee_clip_of(dict_name, seat_clip_name(dict_name))   # (by its file: never the clip index)
	var body: Node = player.get("body") if player != null and "body" in player else null
	var av: Variant = body.get("avatar") if body != null else null
	if a != null and av is PedAvatar and (av as PedAvatar).skeleton != null:
		var sk: Skeleton3D = (av as PedAvatar).skeleton
		var hi := sk.find_bone("SKEL_Head")
		if hi >= 0:
			var lift := (av as PedAvatar).root_height * (av as PedAvatar).scale.y
			var rel: Transform3D = (body as Node3D).global_transform.affine_inverse() * sk.global_transform
			var head: Transform3D = Transform3D(Basis(), seat - Vector3(0.0, lift, 0.0)) * rel * ClipPoseScript.new(a, sk).global(hi, 0.0)
			eye = head * GtaVehicle.SEATED_EYE_IN_HEAD
	return eye

## Head back onto the driver's eye (the runtime's recentre, Player.recentered).
func recentre() -> void:
	if current:
		_recentre()

## Rig placement in the car: the tracked head lands on the driver's eye, the
## view's yaw on the car's forward (seated recentre, as GTA's seat camera).
func _recentre() -> void:
	var eye_local: Vector3 = current.global_transform.affine_inverse() * current.driver_eye().origin
	var head_local := Vector3(0, 1.65, 0)
	var yaw := 0.0
	if _is_xr() and player.head:
		head_local = player.to_local(player.head.global_position)
		var f: Vector3 = player.global_basis.inverse() * -player.head.global_basis.z
		yaw = atan2(-f.x, -f.z)   # head yaw in the rig's frame
	else:
		_look_yaw = 0.0
	var b := Basis(Vector3.UP, -yaw)
	_seat_xf = Transform3D(b, eye_local - b * head_local)

func _process(dt: float) -> void:
	var t0 := Time.get_ticks_usec()
	_poll_seat_clips()
	if current == null:
		_warm_near(dt)
	_process_body(dt)
	FrameProbe.add("driver", Time.get_ticks_usec() - t0)

func _process_body(dt: float) -> void:
	if (current == null or not is_instance_valid(current)) and _headlight.vehicle != null:
		_headlight.update(null)   # (out of the car: its real light and the map's slot go back)
	if current == null:
		_hull_view(dt)
		return
	if not is_instance_valid(current):
		current = null
		return
	_place_rig()
	if not _anim_on:
		if _old_1111:
			_controls(dt)   # (since 11-11 the inputs are read at the physics tick: InputTick)
		_weapon_inputs()
	_auto_lights()
	_headlight.update(current)
	if RealismFuel.enabled:
		RealismFuel.tick(current, dt)
	_update_vignette(dt)
	_update_dials()

## The dashboard from the vehicle state: rpm as the game's CurrentRPM (the drive
## logs, bar/audio_ref/aud_veh_*_drive_log.csv: 0.2 at idle, speed / the gear's
## redline in gear, i.e. our rev_frac, never under idle; until the feel round
## 0.2 + 0.8 x rev_frac, which read 0.6 for the game's 0.5); speed in mph
## (the game feeds the dashboards its drive-wheel speed "after being converted to
## mph": public native docs, GET_VEHICLE_DASHBOARD_SPEED; km/h read 1.6x high and
## pinned the VDT_TRUCK needle, TOP_SPEED 120, at 75 mph: FORMATS "Dials: mph").
func _update_dials() -> void:
	if _dials == null or not is_instance_valid(_dials):
		return
	if _dials.aircraft:
		var e := current.global_rotation_degrees
		var vv := current.linear_velocity
		_dials.update_aircraft(fposmod(e.y, 360.0), e.z, e.x, Vector2(vv.x, vv.z).length() * 1.94384,
			vv.y, current.global_position.y)
	else:
		var rpm := clampf(maxf(current.rev_frac, 0.2), 0.0, 1.0) if current.engine_running() else 0.0
		# fuel: the Realism: Fuel tank level when that mode is on, else the rest position as always
		_dials.update_car(rpm, absf(current.speed) * 2.23694,
			RealismFuel.dial_fuel(current, VehicleDials.REST_FUEL), 0.5, current.gear + 1)
		if RealismFuel.enabled or not _dials._lamps.is_empty():
			_dials.update_lights(RealismFuel.low(current))

func _physics_process(_dt: float) -> void:
	var t0 := Time.get_ticks_usec()
	_physics_process_body(_dt)
	FrameProbe.add("driver.physics", Time.get_ticks_usec() - t0)

func _physics_process_body(dt: float) -> void:
	if BoatDeckScript.player != player and player is CollisionObject3D:
		BoatDeckScript.player = player as CollisionObject3D   # (boats round 2: the decks' collision is the player's)
	if current and is_instance_valid(current):
		_guard_ground(dt)
		_place_rig()
		_pre_hit_v = current.linear_velocity
		# a bike down on its side throws its rider off (knock_off)
		if current.is_bike and not _busy and not _anim_on:
			var roll := rad_to_deg(acos(clampf(current.global_basis.y.dot(Vector3.UP), -1.0, 1.0)))
			_down_t = _down_t + dt if roll > BIKE_DOWN_ROLL else 0.0
			if _down_t >= BIKE_DOWN_S:
				_down_t = 0.0
				knock_off(0.0)

## The player's vehicle never drives off the streamed collision (10-14 headset: hit something on the freeway at
## speed and fell through the map): where the collision under it, or COL_AHEAD_S ahead along its velocity, is
## not in yet, it is held (kinematic, its velocities kept) until it is; and if it still ends up falling with no
## floor anywhere under it, it goes back to the last spot it stood on (velocities zeroed).
const COL_AHEAD_S := 0.5
const FALL_SPEED := 12.0
var _col_hold := false
var _hold_lin := Vector3.ZERO
var _hold_ang := Vector3.ZERO
var _hold_xf := Transform3D()
var _last_ok := Transform3D()
var _has_last_ok := false
var _ok_t := 0.0

func _guard_ground(dt: float) -> void:
	var sm: Node = world.get("streamer") if world != null and "streamer" in world else null
	if sm == null or not sm.has_method("collision_ready_at"):
		return
	var v := current
	# a vehicle someone else holds (settling onto the ground after a spawn, a capture placing it): not ours
	if not _col_hold and (v.freeze or v.wait_for_ground):
		return
	var p := v.global_position
	var lin := _hold_lin if _col_hold else v.linear_velocity
	var ahead := p + lin * COL_AHEAD_S
	var ready: bool = sm.collision_ready_at(p) and sm.collision_ready_at(ahead)
	# high in the air (an aircraft, nothing within 60 m below): nothing to hit yet, never held mid-air (11-01: the Lazer)
	if not ready and not _col_hold and not _floor_below(v, p, 60.0):
		ready = true
	if not ready and not _col_hold:
		_col_hold = true
		_hold_lin = v.linear_velocity
		_hold_ang = v.angular_velocity
		_hold_xf = v.global_transform
		print("[driver] collision ahead not streamed in at %s (%.0f m/s): vehicle held" % [p, lin.length()])
	if ready and _col_hold:
		_col_hold = false
		v.linear_velocity = _hold_lin
		v.angular_velocity = _hold_ang
		print("[driver] collision in: vehicle released")
	if _col_hold:
		# held in place, not frozen (a freeze mode switch of the body is not used: the body keeps its state)
		v.global_transform = _hold_xf
		v.linear_velocity = Vector3.ZERO
		v.angular_velocity = Vector3.ZERO
		return
	# a floor under the vehicle (its own body left out)
	var q := PhysicsRayQueryParameters3D.create(p + Vector3.UP * 2.0, p + Vector3.DOWN * 60.0)
	q.exclude = [v.get_rid(), player.get_rid()] if player is CollisionObject3D else [v.get_rid()]
	q.hit_back_faces = true
	var hit := v.get_world_3d().direct_space_state.intersect_ray(q)
	if not hit.is_empty() and p.y - float(hit["position"].y) < 3.0:
		_ok_t += dt
		if _ok_t > 0.25:
			_ok_t = 0.0
			_last_ok = v.global_transform
			_has_last_ok = true
	elif hit.is_empty() and v.linear_velocity.y < -FALL_SPEED and _has_last_ok and sm.has_collision_cell(p) 			and _ground_above(v, p) and not _flying_under(v):
		# fell through = the ground's surface is above it; a jet diving at 300 m has none above (11-01 headset: the
		# Lazer was put back on the runway twice)
		push_warning("[driver] vehicle fell through the world at %s: back to %s" % [p, _last_ok.origin])
		v.global_transform = _last_ok.translated(Vector3.UP * 0.5)
		v.linear_velocity = Vector3.ZERO
		v.angular_velocity = Vector3.ZERO

func _floor_below(v: Node3D, p: Vector3, depth: float) -> bool:
	var q := PhysicsRayQueryParameters3D.create(p + Vector3.UP * 2.0, p + Vector3.DOWN * depth)
	q.exclude = [(v as CollisionObject3D).get_rid()]
	return not v.get_world_3d().direct_space_state.intersect_ray(q).is_empty()

## An aircraft in flight is never "fallen through": 11-12 play test, the Lazer diving at 81 m over the sea under the
## Zancudo bridge had the bridge above it and no floor within 60 m below, and was put back on the road it had left.
## Flying = a plane or helicopter moving over FLY_UNDER_V m/s across the ground. QC_OLD_FALL_RESCUE=1: as before.
const FLY_UNDER_V := 15.0
var _old_fall_rescue := OS.get_environment("QC_OLD_FALL_RESCUE") not in ["", "0"]

func _flying_under(v: GtaVehicle) -> bool:
	if _old_fall_rescue or not (v.kind in ["plane", "heli"]):
		return false
	var lv := v.linear_velocity
	return Vector2(lv.x, lv.z).length() > FLY_UNDER_V

func _ground_above(v: Node3D, p: Vector3) -> bool:
	var q := PhysicsRayQueryParameters3D.create(p + Vector3.UP * 800.0, p + Vector3.UP * 0.5)
	q.exclude = [(v as CollisionObject3D).get_rid()]
	return not v.get_world_3d().direct_space_state.intersect_ray(q).is_empty()

func _place_rig() -> void:
	var vx := current.visual_transform()
	var xf := vx * _seat_xf
	if not _is_xr() and not _anim_on:
		xf = vx * Transform3D(Basis(Vector3.UP, _look_yaw), _seat_xf.origin)
	if current.is_bike:
		xf = _level_bike_view(vx, xf)
	if _anim_on:
		# getting in / out: the view level in the world (yaw only), the head where the path puts it
		var hl := _head_rig()
		var eye := xf * hl
		var f := -xf.basis.z
		var b := Basis(Vector3.UP, atan2(-f.x, -f.z))
		xf = Transform3D(b, eye - b * hl)
	player.global_transform = xf

## The rider's view follows only BIKE_VIEW_ROLL of the bike's lean, rolled about the
## bike's forward axis through the eye (VR comfort: a forced difference, documented
## in FORMATS "Vehicles: feel round"; the game's first-person bike camera leans with
## the bike). The user's headset ride (2026-10-14) rolled the whole view up to 40 deg
## in 0.1 s: "really off and jarring". The bike, bars and arms still lean in view.
## QC_BIKE_VIEW_ROLL overrides it (1 = the full lean).
const BIKE_VIEW_ROLL := 0.35

func _level_bike_view(vx: Transform3D, xf: Transform3D) -> Transform3D:
	var k := float(OS.get_environment("QC_BIKE_VIEW_ROLL")) if OS.has_environment("QC_BIKE_VIEW_ROLL") else BIKE_VIEW_ROLL
	if k >= 1.0:
		return xf
	var fwd := (-vx.basis.z).normalized()
	var level_right := fwd.cross(Vector3.UP)
	if level_right.length_squared() < 1e-4:
		return xf
	var a := vx.basis.x.normalized().signed_angle_to(level_right.normalized(), fwd)
	var r := Basis(fwd, a * (1.0 - k))
	var eye := vx * (current.global_transform.affine_inverse() * current.driver_eye().origin)
	return Transform3D(r, eye - r * eye) * xf

func _unhandled_input(event: InputEvent) -> void:
	if current == null or _is_xr() or FrontendState.gameplay_input_blocked():
		return
	if event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		_look_yaw = clampf(_look_yaw - event.relative.x * 0.0025, -2.4, 2.4)
	elif event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_H:
		current.lights = not current.lights
		_manual_lights = true

## The player's vehicle lights follow the clock (vehicle.lights.sunset / sunrise: VehicleLamps), as the game's
## automatic headlights (INFERRED: GTA V's player cars switch theirs on at night by themselves); the desktop's H key
## takes over until the player gets out. (Playtest 2026-10-22: on the headset, with no H key, they never came on.)
var _manual_lights := false
var _headlight := VehicleHeadlight.new()
var _lights_t := 0.0
func _auto_lights() -> void:
	if _manual_lights or current == null:
		return
	_lights_t -= get_process_delta_time()
	if _lights_t > 0.0:
		return
	_lights_t = 1.0
	var h := _clock_hour()
	if h < 0.0:
		return
	var on := VehicleLamps.night_hour(h)
	if current.lights != on:
		current.lights = on

func _clock_hour() -> float:
	if world != null and is_instance_valid(world) and "weather" in world and world.weather != null and world.weather.has_method("hour"):
		return float(world.weather.hour())
	return -1.0

## Inputs -> the vehicle. Capture scripts set `autopilot = true` and drive
## the vehicle themselves.
var autopilot := false

## Steering and braking fit (11-11), the input path (QC_OLD_HANDLING_1111=1: as before):
## * The inputs are read at each physics tick, before the vehicle's step (InputTick), not in _process. Godot runs a
##   frame's physics ticks before its _process, so a value read in _process waited for the next frame's ticks: one
##   rendered frame of delay between the controller and the car (14 ms at 72 fps, 28 ms at 36, 42 ms at 24) that the
##   game's pad does not have (its wheel moves in the frame the stick does: the drive logs' wheel rate fits the
##   frame's own stick value with a residual of 0.003, the previous frame's with 0.013).
## * The triggers have the pad's dead zone (VehicleHandling.trigger_to_pedal).
## * With the hands on the steering wheel the road wheels follow the hands at once (GtaVehicle.steer_direct). The
##   game's steering rate by speed (VehicleHandling.steer_rate_share) is its pad's: a stick that snaps to any angle in
##   a frame. Hands on a wheel already turn at a hand's rate, and the rate on top of them made the road wheels lag the
##   wheel in the player's hands by 0.09 s at rest to 0.19 s from 30 m/s (user, play test 11-12: "driving feels weird
##   when turning"). VR-forced: the rate stays on the thumbstick path. QC_WHEEL_DIRECT=0: the pad's rate behind the
##   hands too (11-11 to 11-12).
var _old_1111 := OS.get_environment("QC_OLD_HANDLING_1111") not in ["", "0"]
var _wheel_direct := OS.get_environment("QC_WHEEL_DIRECT") != "0"

## Drive trace (11-12): the player's own driving, ten rows a second, beside the session log
## (logs/drive_<yyyymmdd_hhmmss>.csv on the headset, user://qc_logs on the desktop): what the controls asked and what
## the vehicle did, so a play test's "feels off" can be read against the game's telemetry rows. Not shown to the
## player. QC_DRIVE_TRACE=0: off.
const TRACE_DT := 0.1
const TRACE_KEEP := 8
var _trace_on := OS.get_environment("QC_DRIVE_TRACE") != "0"
var _trace_f: FileAccess
var _trace_t := 0.0
var _trace_clock := 0.0
var _trace_flush := 0.0
var _trace_prev_v := Vector3.ZERO
var _trace_prev_body: Object = null

func _drive_trace(v: GtaVehicle, dt: float) -> void:
	if not _trace_on or autopilot or v == null or not is_instance_valid(v):
		return
	_trace_clock += dt
	_trace_t += dt
	if _trace_t < TRACE_DT:
		return
	var span := _trace_t
	_trace_t = 0.0
	if _trace_f == null:
		var dir := "/sdcard/Android/data/com.questcity.game/files/logs" if OS.has_feature("android") else ProjectSettings.globalize_path("user://qc_logs")
		DirAccess.make_dir_recursive_absolute(dir)
		var old := Array(DirAccess.get_files_at(dir)).filter(func(n: String) -> bool: return n.begins_with("drive_") and n.ends_with(".csv"))
		old.sort()
		while old.size() > TRACE_KEEP - 1:
			DirAccess.remove_absolute(dir.path_join(old.pop_front()))
		var d := Time.get_datetime_dict_from_system()
		_trace_f = FileAccess.open(dir.path_join("drive_%04d%02d%02d_%02d%02d%02d.csv" % [d["year"], d["month"], d["day"], d["hour"], d["minute"], d["second"]]), FileAccess.WRITE)
		if _trace_f == null:
			_trace_on = false
			return
		_trace_f.store_line("t,vehicle,kind,hands,wheel_deg,steer_in,steer_deg,throttle,brake,handbrake,gear,speed,v_fwd,v_side,v_up,lat_g,lon_g,yaw_dps,pitch_dps,roll_dps,pitch_deg,roll_deg,heading_deg,pitch_in,roll_in,dive_in,x,y,z")
	var b := v.global_transform.basis.orthonormalized()
	var vel := v.linear_velocity
	var lv := b.inverse() * vel
	var acc := Vector3.ZERO
	if _trace_prev_body == v:
		acc = b.inverse() * ((vel - _trace_prev_v) / maxf(span, 1e-3))
	_trace_prev_v = vel
	_trace_prev_body = v
	var av := b.inverse() * v.angular_velocity
	var e := v.global_rotation_degrees
	var p := v.global_position
	# (Godot's axes: local -z forward, +x right, +y up; side and lateral g + to the right)
	_trace_f.store_line("%.2f,%s,%s,%d,%.1f,%.3f,%.2f,%.3f,%.3f,%d,%d,%.2f,%.2f,%.2f,%.2f,%.3f,%.3f,%.1f,%.1f,%.1f,%.1f,%.1f,%.1f,%.3f,%.3f,%.3f,%.1f,%.1f,%.1f" % [
		_trace_clock, v.model_name, v.kind, int(v.steer_direct), rad_to_deg(_wheel_angle), v.steer, rad_to_deg(v.steer_angle),
		v.throttle, v.brake, int(v.handbrake), v.gear, vel.length(), -lv.z, lv.x, lv.y, acc.x / 9.81, -acc.z / 9.81,
		-rad_to_deg(av.y), rad_to_deg(av.x), -rad_to_deg(av.z), e.x, e.z, e.y, v.pitch_in, v.roll_in, v.dive_in, p.x, p.y, p.z])
	_trace_flush += span
	if _trace_flush >= 2.0:
		_trace_flush = 0.0
		_trace_f.flush()

class InputTick extends Node:
	var driver: VehicleDriver
	func _init() -> void:
		process_physics_priority = -90   # before the vehicles' own physics step
	func _physics_process(dt: float) -> void:
		driver._controls_tick(dt)

func _controls_tick(dt: float) -> void:
	if current == null or not is_instance_valid(current) or _anim_on:
		return
	_controls(dt)
	_drive_trace(current, dt)

func _controls(_dt: float) -> void:
	if autopilot:
		return
	var v := current
	v.mark_player_driven()
	v.steer_direct = false
	if FrontendState.gameplay_input_blocked():
		# the pause menu has the pad. The game stops the world under its pause menu; here the world runs on
		# (VR-forced: the headset keeps rendering it), so the car is held on its handbrake rather than coasting (the
		# foot brake reverses a stopped car)
		v.throttle = 0.0
		v.steer = 0.0
		v.brake = 0.0
		v.handbrake = true
		v.dive_in = 0.0
		if v.kind == "sub":
			v.pitch_in = 0.0
		return
	if v.kind in ["heli", "plane"]:
		_air_controls(v)
		return
	if not pad.is_empty():
		# (tests: the Touch controllers' mapping below without the hands)
		v.throttle = VehicleHandling.trigger_to_pedal(float(pad.get("rt", 0.0)))
		v.brake = VehicleHandling.trigger_to_pedal(float(pad.get("lt", 0.0)))
		v.steer = VehicleHandling.stick_to_steer((pad.get("stick", Vector2.ZERO) as Vector2).x)
		v.handbrake = float(pad.get("rgrip", 0.0)) > 0.6 if VehButtons.old else (bool(pad.get("a", false)) and v.kind != "sub")
		v.pitch_in = lean_input((pad.get("stick", Vector2.ZERO) as Vector2).y) if v.is_bike else 0.0
		_sub_controls(v)
		return
	if _is_xr() and driveby:
		# combat round 10-27, a drive-by (PlayerWeapons.driveby): the right hand holds the gun and its trigger fires;
		# the throttle is the left stick pushed forward, the brake the left trigger, steering the left hand on the
		# wheel / grips or the left stick's x (VR-forced: the Touch controllers have no other free axis)
		var lh2: XRController3D = player.left_hand
		var rh2: XRController3D = player.right_hand
		var st := lh2.get_vector2("primary")
		v.throttle = driveby_throttle(st.y)
		v.brake = VehicleHandling.trigger_to_pedal(lh2.get_float("trigger"))
		_grab.erase(rh2)
		var held2 := _update_grab(lh2, null)
		if held2:
			var lockw2 := deg_to_rad(float(v.model.manifest.get("max_steering_wheel_angle", 90.0)))
			v.steer = clampf(_wheel_angle / maxf(lockw2, 0.1), -1.0, 1.0)
			v.steer_direct = _wheel_direct
		else:
			v.steer = VehicleHandling.stick_to_steer(st.x)
			_wheel_angle = 0.0
		v.handbrake = false if VehButtons.old else _a_handbrake(rh2)
		v.pitch_in = 0.0
	elif _is_xr():
		var rh: XRController3D = player.right_hand
		var lh: XRController3D = player.left_hand
		v.throttle = VehicleHandling.trigger_to_pedal(rh.get_float("trigger"))
		v.brake = VehicleHandling.trigger_to_pedal(lh.get_float("trigger"))
		var held := _update_grab(lh, rh)
		if held:
			var lockw := deg_to_rad(float(v.model.manifest.get("max_steering_wheel_angle", 90.0)))
			v.steer = clampf(_wheel_angle / maxf(lockw, 0.1), -1.0, 1.0)
			v.steer_direct = _wheel_direct
		else:
			v.steer = VehicleHandling.stick_to_steer(lh.get_vector2("primary").x)
			_wheel_angle = 0.0
		v.handbrake = (rh.get_float("grip") > 0.6 and not _grab.has(rh)) if VehButtons.old else _a_handbrake(rh)
		v.pitch_in = lean_input(lh.get_vector2("primary").y) if v.is_bike else 0.0
	else:
		v.throttle = Input.get_action_strength("move_forward")
		v.brake = Input.get_action_strength("move_back")
		v.steer = Input.get_action_strength("move_right") - Input.get_action_strength("move_left")
		v.handbrake = Input.is_key_pressed(KEY_SPACE)
		v.pitch_in = (float(Input.is_key_pressed(KEY_KP_8)) - float(Input.is_key_pressed(KEY_KP_5))) if v.is_bike else 0.0
	_sub_controls(v)

## Flying and boating fit (11-12): the submersible's descend / ascend, which no control of ours drove (GtaVehicle.dive_in
## stayed 0: the player could not dive). The game's pad (the public control list): INPUT_VEH_SUB_DESCEND on A,
## INPUT_VEH_SUB_ASCEND on X, Left Ctrl / Left Shift on the keyboard; throttle, brake and the turn on the triggers and
## the left stick as a boat's (they already are). On the Touch controllers: the right A descends (the game's own
## button; here A also gets out of a vehicle, so in the submersible it does not: the left X still does), the right B
## ascends (the game's X is our "get out" on the left hand; B is the free button above A, and the submersible has no
## drive-by for it to draw). Desktop: Left Ctrl descends, Left Shift ascends. `pad` (tests): {a, b}. Both held: neither.
## QC_OLD_SUB_1112=1 / QC_OLD_AIR_WATER_1112=1: as before (no dive control).
var _old_sub_1112 := OS.get_environment("QC_OLD_AIR_WATER_1112") not in ["", "0"] or OS.get_environment("QC_OLD_SUB_1112") not in ["", "0"]

## Round 4 (round e's `spitch` rows): the stick's pitch, the game's INPUT_VEH_SUB_PITCH_UD (the pad's left stick up /
## down; MEASURED: read through the driving controls' dead zone, 0.625 raw -> 0.5; stick back = nose up). Ours: the left
## stick's y on the Touch controller (forward = nose down, as the aircraft's stick; its x already steers), the same
## dead zone; desktop Numpad 8 (nose down) / Numpad 5 (nose up), the keys our aircraft pitch on and the game's own for
## a vehicle's pitch. `pad` (tests): the stick's y. Into GtaVehicle.pitch_in (+ = nose down), which nothing else reads
## on a submersible. QC_OLD_SUB_1112D=1 (or the older submersible switches): no pitch control.
var _old_sub_1112d := not VehicleDynamics.sub_pitch_on()

## The submersible's pitch input (GtaVehicle.pitch_in: + nose down) from the stick's y (+ forward).
static func sub_pitch_input(stick_y: float) -> float:
	return VehicleHandling.stick_to_steer(stick_y)

## The dive input (GtaVehicle.dive_in: + down) from the two buttons.
static func sub_dive_input(descend: bool, ascend: bool) -> float:
	return float(descend) - float(ascend)

func _sub_seat() -> bool:
	return current != null and is_instance_valid(current) and current.kind == "sub" and not _old_sub_1112

## The right A held in the submersible (VR): its descend, not "get out".
func _sub_a_held() -> bool:
	return _sub_seat() and pad.is_empty() and _is_xr() and player.right_hand.is_button_pressed("ax_button") 		and not player.left_hand.is_button_pressed("ax_button")

func _sub_controls(v: GtaVehicle) -> void:
	if v.kind != "sub" or _old_sub_1112:
		return
	if not pad.is_empty():
		v.dive_in = sub_dive_input(bool(pad.get("a", false)), bool(pad.get("b" if VehButtons.old else "x", false)))
		v.pitch_in = 0.0 if _old_sub_1112d else sub_pitch_input((pad.get("stick", Vector2.ZERO) as Vector2).y)
	elif _is_xr():
		var rh: XRController3D = player.right_hand
		# (12-01: the ascend on the left X, the pad's own; the right B gets out)
		var up: bool = rh.is_button_pressed("by_button") if VehButtons.old else player.left_hand.is_button_pressed("ax_button")
		v.dive_in = sub_dive_input(rh.is_button_pressed("ax_button"), up)
		v.pitch_in = 0.0 if _old_sub_1112d else sub_pitch_input(player.left_hand.get_vector2("primary").y)
	else:
		v.dive_in = sub_dive_input(Input.is_key_pressed(KEY_CTRL), Input.is_key_pressed(KEY_SHIFT))
		v.pitch_in = 0.0 if _old_sub_1112d else float(Input.is_key_pressed(KEY_KP_8)) - float(Input.is_key_pressed(KEY_KP_5))

## Set by PlayerWeapons while the player's drive-by gun is out (combat round 10-27).
var driveby := false

## Vehicle weapons round (11-07): the seat's own weapons (VehicleWeapons, made on the first frame in an armed
## vehicle, gone with the vehicle or the seat). VR: right B held fires, the right stick's click picks the next weapon;
## desktop: left mouse (captured) fires, X picks the next. B is the drive-by gun's draw in unarmed vehicles; in an
## armed one the game's driver has no drive-by (VR differences: the bindings).
var weapons: VehicleWeapons
var _cycle_was := false

func _weapon_inputs() -> void:
	if weapons != null and (not is_instance_valid(weapons) or weapons.vehicle != current):
		if is_instance_valid(weapons):
			weapons.queue_free()
		weapons = null
	if weapons == null and current != null and not current.has_node("VehicleWeapons"):
		weapons = VehicleWeapons.attach(current, player, 0)
	elif weapons == null and current != null:
		weapons = current.get_node("VehicleWeapons") as VehicleWeapons
	if weapons == null:
		return
	var fire := false
	var cyc := false
	if FrontendState.gameplay_input_blocked():
		pass
	elif not pad.is_empty():
		fire = bool(pad.get("b" if VehButtons.old else "x", false))
		cyc = bool(pad.get("r3", false))
	elif _is_xr():
		var rh: XRController3D = player.right_hand
		# (12-01: the left X, the vehicle's weapon button; the right B gets out. QC_OLD_VEH_BUTTONS=1: right B)
		fire = rh.is_button_pressed("by_button") if VehButtons.old else player.left_hand.is_button_pressed("ax_button")
		cyc = rh.is_button_pressed("primary_click")
	else:
		fire = Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT) and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED
		cyc = Input.is_key_pressed(KEY_X)
	weapons.firing = fire
	if VehicleWeapons.pressed_edge(cyc, _cycle_was):
		weapons.cycle()
	_cycle_was = cyc

## Whether the player's seat has its own weapons now (PlayerWeapons: X fires them, it does not draw the drive-by gun;
## QC_OLD_VEH_BUTTONS=1: B).
func armed_seat() -> bool:
	if _sub_seat():
		return true   # (the submersible: X is its ascend (old: B), there is no drive-by gun to draw)
	return weapons != null and is_instance_valid(weapons) and current != null and weapons.vehicle == current

## The drive-by throttle from the left stick's y (forward +), with the vehicle sticks' dead zone.
static func driveby_throttle(y: float) -> float:
	return maxf(VehicleHandling.stick_to_steer(y), 0.0)

## Bikes: the left stick's y is the rider's lean, as GTA's pad (stick up: lean forward, down: lean back; the bike's
## pitch_in, + forward), with the vehicle sticks' dead zone (VehicleHandling.STICK_DEADZONE, linear beyond it).
static func lean_input(y: float) -> float:
	return VehicleHandling.stick_to_steer(y)

## Aircraft (GTA V's pad layout for planes and helicopters, on the Touch controllers): right trigger throttle /
## collective up (RT), left trigger brake / collective down (LT), left stick pitch (forward = nose down) and roll,
## the grips rudder / yaw (LB / RB: left grip yaw left, right grip yaw right), left stick click the landing gear
## (L3). No steering-wheel grab (the yoke / cyclic is the stick). Desktop, as the game's PC defaults: W / S
## throttle, A / D yaw, numpad 8 / 5 pitch down / up, numpad 4 / 6 roll, G landing gear (INFERRED key).
## `pad` (tests): the Touch controllers' values {rt, lt, stick: Vector2, lgrip, rgrip}, read instead of the hands.
var pad := {}
var _gear_was := false
## Flying and boating fit (11-12), MEASURED: the game reads every flying control through the pad's dead zone, a quarter
## of the travel and linear beyond it (the telemetry rows' cn_* columns against the raw values set: the stick's two
## axes, both triggers, the yaw buttons; no difference left in any of 46 air rows). The same as the driving controls
## (VehicleHandling.STICK_DEADZONE / trigger_to_pedal), so the aircraft take them too: until now the triggers and the
## grips went in as they stood and the stick had a 0.08 dead zone. QC_OLD_AIR_WATER_1112=1: as before.
var _old_air_1112 := OS.get_environment("QC_OLD_AIR_WATER_1112") not in ["", "0"]

## Raw [throttle, brake, stick, yaw] -> the controls' values.
static func air_map(thr: float, brk: float, stick: Vector2, yaw: float) -> Array:
	return [VehicleHandling.trigger_to_pedal(thr), VehicleHandling.trigger_to_pedal(brk),
		Vector2(VehicleHandling.stick_to_steer(stick.x), VehicleHandling.stick_to_steer(stick.y)), VehicleHandling.stick_to_steer(yaw)]
func _air_controls(v: GtaVehicle) -> void:
	var stick := Vector2.ZERO
	var gear := false
	if _is_xr() or not pad.is_empty():
		var rt := 0.0
		var lt := 0.0
		var lg := 0.0
		var rg := 0.0
		if not pad.is_empty():
			rt = float(pad.get("rt", 0.0))
			lt = float(pad.get("lt", 0.0))
			stick = pad.get("stick", Vector2.ZERO)
			lg = float(pad.get("lgrip", 0.0))
			rg = float(pad.get("rgrip", 0.0))
			gear = bool(pad.get("l3", false))
		else:
			var rh: XRController3D = player.right_hand
			var lh: XRController3D = player.left_hand
			rt = rh.get_float("trigger")
			lt = lh.get_float("trigger")
			stick = lh.get_vector2("primary")
			lg = lh.get_float("grip")
			rg = rh.get_float("grip")
			gear = lh.is_button_pressed("primary_click")
		v.throttle = rt
		v.brake = lt
		v.steer = clampf(rg - lg, -1.0, 1.0)
	else:
		v.throttle = Input.get_action_strength("move_forward")
		v.brake = Input.get_action_strength("move_back")
		v.steer = Input.get_action_strength("move_right") - Input.get_action_strength("move_left")
		stick = Vector2(float(Input.is_key_pressed(KEY_KP_6)) - float(Input.is_key_pressed(KEY_KP_4)),
			float(Input.is_key_pressed(KEY_KP_8)) - float(Input.is_key_pressed(KEY_KP_5)))
		gear = Input.is_key_pressed(KEY_G)
	if _old_air_1112:
		# a small dead zone, as the vehicle sticks (Touch sticks rest at up to ~0.05)
		stick = Vector2(stick.x if absf(stick.x) > 0.08 else 0.0, stick.y if absf(stick.y) > 0.08 else 0.0)
	else:
		var m := air_map(v.throttle, v.brake, stick, v.steer)
		v.throttle = m[0]
		v.brake = m[1]
		stick = m[2]
		v.steer = m[3]
	v.pitch_in = clampf(stick.y, -1.0, 1.0)
	v.roll_in = clampf(stick.x, -1.0, 1.0)
	v.handbrake = false
	# (vehicles round 10-26: only a retractable gear, and not while a wheel is on the ground)
	if gear and not _gear_was and v.kind == "plane" and not v.wheels.is_empty() and v.retractable_gear() \
			and (not v.gear_down or not v.wheels.any(func(w): return w["contact"])):
		v.gear_down = not v.gear_down
	_gear_was = gear
	_wheel_angle = 0.0
	_grab.clear()

## Hands on the steering wheel: returns true while at least one hand holds it.
func _update_grab(lh: XRController3D, rh: XRController3D) -> bool:
	var m := current.model
	var bi := m.bone_index("steeringwheel")
	if bi < 0:
		_grab.clear()
		return false
	var wxf := m.skeleton.global_transform * m.skeleton.get_bone_global_rest(bi)
	var axis := (-wxf.basis.z).normalized()   # column, pointing at the dashboard (GTA +Y)
	var centre := wxf.origin
	var ref := wxf.basis.y.normalized()       # wheel "up" at rest
	for hand in [lh, rh]:
		if hand == null:
			continue   # (a drive-by: the gun hand does not take the wheel)
		var gripping: bool = hand.get_float("grip") > 0.6
		var p: Vector3 = hand.global_position - centre
		var inplane := p - axis * p.dot(axis)
		var ang := atan2(inplane.dot(axis.cross(ref)), inplane.dot(ref))   # + = clockwise as the driver sees it
		if gripping and not _grab.has(hand) and not (hand == rh and _weapon_wheel_open()):
			var on_rim := absf(inplane.length() - RIM_RADIUS) < RIM_REACH and absf(p.dot(axis)) < RIM_REACH
			if on_rim:
				_grab[hand] = _wheel_angle - ang
		elif not gripping and _grab.has(hand):
			_grab.erase(hand)
	if _grab.is_empty():
		return false
	var sum := 0.0
	for hand in _grab:
		var p2: Vector3 = hand.global_position - centre
		var ip := p2 - axis * p2.dot(axis)
		var a2 := atan2(ip.dot(axis.cross(ref)), ip.dot(ref))
		sum += wrapf(a2 + float(_grab[hand]), -PI * 1.5, PI * 1.5)
	_wheel_angle = sum / float(_grab.size())
	return true

## Controls round 12-01: the right A held is the handbrake (VehButtons; was the right grip off the rim). Not while the
## weapon wheel is open (A pages it there) nor in the submersible (A descends).
func _a_handbrake(rh: XRController3D) -> bool:
	return rh.is_button_pressed("ax_button") and not _weapon_wheel_open() and current != null and current.kind != "sub"

## The player's weapon wheel is open (PlayerWeapons: the right grip held off the rim, 12-01): the right hand's grip
## does not take the steering wheel meanwhile.
func _weapon_wheel_open() -> bool:
	var w: Node = player.get_node_or_null("Weapons") if player != null else null
	return w != null and bool(w.get("wheel_open"))

## Whether `hand` holds the steering wheel's rim (PlayerWeapons: a right grip on the rim is not the weapon wheel's).
func hand_on_wheel(hand: Node) -> bool:
	return _grab.has(hand)

func _update_vignette(dt: float) -> void:
	if _fade_mesh == null:
		return
	var target := 0.0
	if vignette and current:
		var acc := (current.linear_velocity - _prev_v).length() / maxf(dt, 1e-3)
		var yaw_rate := absf(current.angular_velocity.dot(current.global_basis.y))
		target = clampf(yaw_rate / 1.2 + maxf(acc - 2.0, 0.0) / 10.0, 0.0, 0.8)
	if current:
		_prev_v = current.linear_velocity
	_vig = lerpf(_vig, target, clampf(dt * 4.0, 0.0, 1.0))
	_fade_mat.set_shader_parameter("vignette", _vig)
	_fade_mesh.visible = _vig > 0.01 or _fade > 0.01

## Main-thread time of a step of getting in (a FrameProbe section; printed when long).
func _lap(section: String, t0: int) -> int:
	var now := Time.get_ticks_usec()
	FrameProbe.add(section, now - t0)
	if now - t0 > 20000:
		print("[driver] %s %.0f ms" % [section, (now - t0) / 1000.0])
	return now

## Boats round 2 (the 11-04 video, 0:05: swimming beside a boat the view went inside its hull). The swimmer's capsule
## now collides with the hull's own shape (BoatDeck), but the tracked head leans out of the capsule: when the eye (or
## the near plane in front of it, HULL_NEAR m ahead) is inside a boat's hull (BoatDeck.inside), the view fades to black
## over HULL_FADE_S and back as it leaves. VR-forced (the game's third-person swim camera never enters a hull; its
## first-person view is not head-tracked). QC_OLD_HULL_VIEW=1: no fade.
const HULL_NEAR := 0.1
const HULL_FADE_S := 0.12
const HULL_CHECK_R := 12.0
var hull_fade := 0.0     ## 0..1 (tests)
var hull_inside := false

func _hull_view(dt: float) -> void:
	if _fade_mesh == null or _busy or OS.get_environment("QC_OLD_HULL_VIEW") == "1":
		return
	var want := false
	if _swimming() and "head" in player and player.head != null and player.is_inside_tree():
		var eye: Vector3 = player.head.global_position
		var ahead: Vector3 = eye - player.head.global_basis.z * HULL_NEAR
		for n in player.get_tree().get_nodes_in_group(BoatDeckScript.GROUP):
			var b: GtaVehicle = n.get("boat")
			if b == null or not is_instance_valid(b) or b.global_position.distance_to(eye) > HULL_CHECK_R:
				continue
			if BoatDeckScript.inside(b, eye) or BoatDeckScript.inside(b, ahead):
				want = true
				break
	hull_inside = want
	var to := 1.0 if want else 0.0
	if is_equal_approx(hull_fade, to):
		return
	hull_fade = move_toward(hull_fade, to, dt / HULL_FADE_S)
	_fade_mat.set_shader_parameter("fade", maxf(_fade, hull_fade))
	_fade_mesh.visible = _fade > 0.01 or _vig > 0.01 or hull_fade > 0.01

func _fade_to(target: float) -> void:
	if _fade_mesh == null:
		return
	_fade_mesh.visible = true
	var t := 0.0
	var start := _fade
	while t < FADE_TIME:
		await get_tree().process_frame
		t += get_process_delta_time()
		_fade = lerpf(start, target, clampf(t / FADE_TIME, 0.0, 1.0))
		_fade_mat.set_shader_parameter("fade", _fade)
	_fade = target
	_fade_mat.set_shader_parameter("fade", _fade)
	_fade_mesh.visible = _fade > 0.01 or _vig > 0.01
