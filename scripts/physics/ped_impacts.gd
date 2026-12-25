class_name PedImpacts
extends Node
## Vehicles hitting peds (world physics round): the player's car, and traffic / police cars near the camera. Peds
## carry no collision for cars (a body for each would be an immovable wall to the car's solver), so the contact is
## found here: each physics step, each moving car's collision box (GtaVehicle.hull_min / hull_max, swept over the
## step) against the near peds' standing capsules (PED_R). A hit:
##   * damage from the closing speed (the game's WEAPON_RUN_OVER_BY_CAR / WEAPON_RAMMED_BY_CAR records carry
##     Damage 0: the amount is the game's code; DAMAGE_K is INFERRED) on the ped's health (CombatHits: 200, dead
##     below 100);
##   * dead: a passive ragdoll thrown with the car's velocity at the bumper (RagdollPool.kill); alive: an active
##     ragdoll that stumbles (nm balance_recover_*) and, over KNOCK_FALL_V, falls and gets up (get_up@standard);
##     beyond RagdollPool.NEAR_M the game's clip falls (CombatDeath) / the shove reaction;
##   * the crime (the player's car): CRIME_RUNOVER_PED / CRIME_RUNOVER_COP (crimeinformation.meta), and
##     CRIME_KILL_PED / _COP when it dies; the bystanders' reactions (PedReactions);
##   * blood (PedCombat.blood, the run-over records' WEAPON_EFFECT_GROUP_PUNCH_KICK), the car's crash sound at a
##     share of the speed (INFERRED), and the car's small response: the momentum the ped takes, off the car.
## Peds in a car's path dive away first when they can: CTaskComplexEvasiveStep's clips (move_avoidance@generic_m
## react_<side>_dive_<dir>, the one whose fall runs most away from the car), then get up and flee.

const PED_R := 0.3
const PED_H := 1.75
const MIN_V := 0.7               ## closing speed (m/s) below which a car just nudges a ped aside
const STUMBLE_V := 2.2           ## below: the ped keeps its balance (INFERRED)
const KNOCK_FALL_V := 2.2        ## from here a conscious hit ends on the ground
const DAMAGE_K := 0.75           ## INFERRED: health lost = DAMAGE_K x v^2 (15 m/s: 169, dead; 5 m/s: 19)
const PED_MASS := 80.0           ## the car's response (INFERRED: the ragdoll's own mass is 78-97 kg)
const MOMENTUM_SHARE := 0.6      ## INFERRED: the share of the ped's momentum change the car feels
const DODGE_CHANCE := 0.65       ## INFERRED
const DODGE_MIN_V := 6.0
const DODGE_T := Vector2(0.35, 1.1)   ## time to contact (s) a dive starts in
const DODGE := 102               ## the ped's state while it dives (the population leaves other states alone)
const KNOCKED := 103             ## while its ragdoll runs
const CAR_R := 60.0              ## cars beyond this from the camera are not checked
const DIVE_DICT := "move_avoidance@generic_m"
const GETUP_DICT := "get_up@standard"
const STAGGER_DICT := "nm"

var peds: PedPopulation
var camera: Camera3D
var rng := RandomNumberGenerator.new()
var dodge_chance := DODGE_CHANCE
var stats := {"hits": 0, "kills": 0, "knockdowns": 0, "stumbles": 0, "dodges": 0, "nudges": 0, "checks": 0, "hit_us_max": 0}
var _prev := {}                  ## car instance id -> [position, frame]
var _decided := {}               ## ped instance id -> msec of its last dodge roll
var _last_hit := {}              ## "car|ped" -> msec (one hit per pair per HIT_GAP_MS)
var _dodging := {}               ## AmbientPed -> {phase, t, from}
const HIT_GAP_MS := 600
var last_hit := {}               ## the last hit's details (tests)

func _ready() -> void:
	rng.seed = 7
	process_physics_priority = 10   # after the vehicles have moved this step
	# (Jolt round 2) the ragdoll pool from the start: it makes its spare body sets ahead of the first hit
	(func() -> void: if is_inside_tree(): RagdollPool.of(self)).call_deferred()

func _cam() -> Vector3:
	var c := camera if camera != null else get_viewport().get_camera_3d()
	return c.global_position if c != null else Vector3.ZERO

var _later: Array = []   ## [Callable, part name]: one per physics step

func _physics_process(dt: float) -> void:
	if not _later.is_empty():
		var e: Array = _later.pop_front()
		var tl := Time.get_ticks_usec()
		var c: Callable = e[0]
		if c.is_valid():
			c.call()
		_part(str(e[1]), tl)
	if peds == null or not is_instance_valid(peds) or dt <= 0.0:
		return
	var t0 := Time.get_ticks_usec()
	var cam := _cam()
	var now := Time.get_ticks_msec()
	var frame := Engine.get_physics_frames()
	var any := false
	for n in get_tree().get_nodes_in_group(GtaVehicle.GROUP):
		var car := n as GtaVehicle
		if car == null or not car.is_inside_tree() or not car.visible or car.model == null:
			continue
		var pos := car.global_position
		var id := car.get_instance_id()
		var pv: Array = _prev.get(id, [])
		_prev[id] = [pos, frame]
		if pv.is_empty() or int(pv[1]) != frame - 1:
			continue
		var vel := (pos - (pv[0] as Vector3)) / dt
		if vel.length_squared() < MIN_V * MIN_V or vel.length() > 90.0 or pos.distance_to(cam) > CAR_R:
			continue
		any = true
		_check_car(car, vel, dt, now)
	if any or not _dodging.is_empty():
		_step_dodges(dt)
	if _prev.size() > 256:
		_prev.clear()
	FrameProbe.add("physics.ped_impacts", Time.get_ticks_usec() - t0)

func _check_car(car: GtaVehicle, vel: Vector3, dt: float, now: int) -> void:
	var xf := car.global_transform
	var inv := xf.affine_inverse()
	var mn := car.hull_min
	var mx := car.hull_max
	var reach := maxf(mx.length(), mn.length()) + vel.length() * 1.2 + 1.5
	var cpos := xf.origin
	var v_local := xf.basis.inverse() * vel
	if not OLD_PED_POINTS:
		var frame := Engine.get_physics_frames()
		var pts := _ped_points(frame)
		var ev0 := _events
		for e in pts:
			var p: AmbientPed = e[0]
			var pp: Vector3 = e[1]
			if _events != ev0:
				# (a hit or a dive this step: the rest of this car's peds as they are now, as before)
				if not is_instance_valid(p) or p.gone or p.state == AmbientPed.DRIVER or p.get_meta("qc_dead", false):
					continue
				if not p.visible or p.state == KNOCKED and not _shot_down(p):
					continue
				pp = _ped_point(p)
			var dx2 := pp.x - cpos.x
			var dz2 := pp.z - cpos.z
			if dx2 * dx2 + dz2 * dz2 > reach * reach:
				continue
			_check_ped(car, p, pp, vel, v_local, inv, mn, mx, dt, now)
		# (a peds' list changed by a hit or a dive: made again for the next car)
		if _events != ev0:
			_pp_tick = -1
		return
	for p in peds.peds:
		if not is_instance_valid(p) or p.gone or p.state == AmbientPed.DRIVER or p.get_meta("qc_dead", false):
			continue
		if p.state == KNOCKED or not p.visible:
			continue
		var pp := p.global_position
		if p.state == DODGE:
			# a diving ped is where its clip has carried its body (the dive's travel is in the root bone's track)
			var rb := p.skeleton.find_bone("SKEL_ROOT")
			if rb >= 0:
				var w := p.skeleton.global_transform * p.skeleton.get_bone_global_pose(rb).origin
				pp = Vector3(w.x, pp.y, w.z)
		var dx := pp.x - cpos.x
		var dz := pp.z - cpos.z
		if dx * dx + dz * dz > reach * reach:
			continue
		stats["checks"] += 1
		var c_local := inv * (pp + Vector3.UP * (PED_H * 0.5))
		if c_local.y - PED_H * 0.5 > mx.y or c_local.y + PED_H * 0.5 < mn.y:
			continue
		# the ped's centre relative to the box, swept back over this step (the car moved v dt into it)
		var a := c_local + v_local * dt
		var hit_t := _segment_box(a, c_local, mn - Vector3(PED_R, 0, PED_R), mx + Vector3(PED_R, 0, PED_R))
		if hit_t >= 0.0:
			var key := "%d|%d" % [car.get_instance_id(), p.get_instance_id()]
			if now - int(_last_hit.get(key, -100000)) < HIT_GAP_MS:
				continue
			_last_hit[key] = now
			_hit(car, p, vel, c_local, mn, mx)
		elif p.state != DODGE and vel.length() > DODGE_MIN_V:
			_maybe_dodge(car, p, v_local, c_local, mn, mx, now)

## Drive perf round (11-08; physics.ped_impacts 0.45-0.67 ms a frame on the headset's city drive): every moving car near
## the camera went over every ped each physics step, reading each one's validity, state, meta, visibility and position
## (~15 cars x ~20 peds x 2 steps a frame). The peds that pass those tests and their points are made once per step
## (_ped_points) and each car tests its reach against them, in the same order. A hit or a dive (_events) can change a
## ped's state or point within the step: from then on that car's remaining peds are tested live, as before, and the list
## is made again for the next car. The same peds checked with the same values: the same hits and dives.
## QC_OLD_PED_POINTS=1: every car reads every ped, as before.
static var OLD_PED_POINTS := OS.get_environment("QC_OLD_PED_POINTS") == "1"
var _events := 0         ## hits and dives started (a ped's state or point may have changed)
var _pp: Array = []      ## [AmbientPed, Vector3 point] the peds the cars test this step
var _pp_tick := -1

func _ped_points(frame: int) -> Array:
	if _pp_tick == frame:
		return _pp
	_pp = []
	for p in peds.peds:
		if not is_instance_valid(p) or p.gone or p.state == AmbientPed.DRIVER or p.get_meta("qc_dead", false):
			continue
		if not p.visible or p.state == KNOCKED and not _shot_down(p):
			continue
		_pp.append([p, _ped_point(p)])
	_pp_tick = frame
	return _pp

## (round 3) Held by a shot's ragdoll, or getting up from one: a car over it still kills it (_run_over). One a car has knocked
## down is left alone, as before.
static func _shot_down(p: AmbientPed) -> bool:
	if not ShotTuning.on:
		return false
	var r := p.get_node_or_null("PedRagdoll") as PedRagdoll
	return r != null and not r.dead and r.of_shot

## A car over someone who was shot: its speed's damage, and only what kills counts (his body is pushed by the hull anyway).
func _run_over(car: GtaVehicle, p: AmbientPed, vel: Vector3) -> void:
	var dmg := DAMAGE_K * vel.length_squared()
	var h := float(p.get_meta("qc_health", CombatHits.PED_HEALTH)) - dmg
	if p.get_meta("qc_invincible", false) or h >= CombatHits.PED_DEAD_BELOW:
		return
	p.set_meta("qc_health", h)
	stats["hits"] += 1
	stats["kills"] += 1
	var player_car := is_player_car(car, _cam())
	var at := p.global_position + Vector3.UP * 0.4
	last_hit = {"speed": vel.length(), "damage": dmg, "killed": true, "ped": p, "car": car, "player": player_car}
	_later.append([_blood.bind(p, at, vel.normalized(), true), "blood"])
	_later.append([_sound.bind(car, at, vel.length()), "sound"])
	CombatDeath.kill(p, vel, "", "", false)
	var r := p.get_node_or_null("PedRagdoll") as PedRagdoll
	if r != null and r.is_live():
		r.push_at(at, vel * 0.6 + Vector3.UP * 0.8, 1.5)
	_crime_and_events(p, car, player_car, true)

## Where a car's box meets a ped: its position, or a diving ped's where its clip has carried its body.
func _ped_point(p: AmbientPed) -> Vector3:
	var pp := p.global_position
	if p.state == DODGE:
		var rb := p.skeleton.find_bone("SKEL_ROOT")
		if rb >= 0:
			var w := p.skeleton.global_transform * p.skeleton.get_bone_global_pose(rb).origin
			pp = Vector3(w.x, pp.y, w.z)
	return pp

## The rest of _check_car for one ped within the car's reach (its point pp).
func _check_ped(car: GtaVehicle, p: AmbientPed, pp: Vector3, vel: Vector3, v_local: Vector3, inv: Transform3D, mn: Vector3,
		mx: Vector3, dt: float, now: int) -> void:
	stats["checks"] += 1
	var c_local := inv * (pp + Vector3.UP * (PED_H * 0.5))
	if c_local.y - PED_H * 0.5 > mx.y or c_local.y + PED_H * 0.5 < mn.y:
		return
	var a := c_local + v_local * dt
	var hit_t := _segment_box(a, c_local, mn - Vector3(PED_R, 0, PED_R), mx + Vector3(PED_R, 0, PED_R))
	if hit_t >= 0.0:
		var key := "%d|%d" % [car.get_instance_id(), p.get_instance_id()]
		if now - int(_last_hit.get(key, -100000)) < HIT_GAP_MS:
			return
		_last_hit[key] = now
		_hit(car, p, vel, c_local, mn, mx)
	elif p.state != DODGE and p.state != KNOCKED and vel.length() > DODGE_MIN_V:
		_maybe_dodge(car, p, v_local, c_local, mn, mx, now)

## Entry parameter (0..1) of the segment a -> b into the box [mn, mx] (x-z slabs; y checked by the caller), -1 none.
static func _segment_box(a: Vector3, b: Vector3, mn: Vector3, mx: Vector3) -> float:
	var t0 := 0.0
	var t1 := 1.0
	var d := b - a
	for ax in [0, 2]:
		if absf(d[ax]) < 1e-9:
			if a[ax] < mn[ax] or a[ax] > mx[ax]:
				return -1.0
		else:
			var ta := (mn[ax] - a[ax]) / d[ax]
			var tb := (mx[ax] - a[ax]) / d[ax]
			if ta > tb:
				var s := ta
				ta = tb
				tb = s
			t0 = maxf(t0, ta)
			t1 = minf(t1, tb)
			if t0 > t1:
				return -1.0
	return t0

static func is_player_car(car: GtaVehicle, cam: Vector3) -> bool:
	return car.controller == null and car.global_position.distance_to(cam) < 4.5

func _hit(car: GtaVehicle, p: AmbientPed, vel: Vector3, c_local: Vector3, mn: Vector3, mx: Vector3) -> void:
	_events += 1
	var th := Time.get_ticks_usec()
	_hit_body(car, p, vel, c_local, mn, mx)
	var us := Time.get_ticks_usec() - th
	stats["hit_us_max"] = maxi(int(stats["hit_us_max"]), us)
	stats["hit_us_last"] = us
	FrameProbe.add("physics.ped_hit", us)

func _hit_body(car: GtaVehicle, p: AmbientPed, vel: Vector3, c_local: Vector3, mn: Vector3, mx: Vector3) -> void:
	if p.state == KNOCKED:
		_run_over(car, p, vel)
		return
	var xf := car.global_transform
	# the contact: the box face the ped is nearest outside of (car frame), its normal towards the ped
	var q := c_local.clamp(mn, mx)
	var n_local := Vector3(c_local.x - q.x, 0.0, c_local.z - q.z)
	if n_local.length_squared() < 1e-6:
		var vl := xf.basis.inverse() * vel
		n_local = Vector3(vl.x, 0.0, vl.z)
		var ax := 0 if absf(n_local.x) > absf(n_local.z) else 2
		n_local = Vector3(signf(n_local.x), 0, 0) if ax == 0 else Vector3(0, 0, signf(n_local.z))
	n_local = n_local.normalized()
	var n := (xf.basis * n_local).normalized()
	n.y = 0.0
	n = n.normalized() if n.length_squared() > 1e-6 else -vel.normalized()
	var ped_v := Vector3.ZERO   # (walking speed: small against the car's)
	var v_imp := maxf((vel - ped_v).dot(n), 0.0)
	var at := xf * Vector3(q.x, clampf(c_local.y - 0.4, mn.y, mx.y), q.z)
	at.y = clampf(at.y, p.global_position.y + 0.3, p.global_position.y + 1.2)
	stats["hits"] += 1
	var cam := _cam()
	var player_car := is_player_car(car, cam)
	if v_imp < MIN_V:
		_nudge(p, car, n)
		return
	var dmg := DAMAGE_K * v_imp * v_imp
	if p.get_meta("qc_invincible", false):
		dmg = 0.0
	var h := float(p.get_meta("qc_health", CombatHits.PED_HEALTH)) - dmg
	p.set_meta("qc_health", h)
	var killed := h < CombatHits.PED_DEAD_BELOW
	var top := xf * Vector3(0, mx.y * 0.6 + mn.y * 0.4, 0)   # (the bonnet line, about)
	# INFERRED: the struck part takes 0.9 of the car's velocity and a lift (the body rolls onto the bonnet)
	var hit_vel := vel * 0.9 + Vector3.UP * (0.18 * v_imp)
	last_hit = {"speed": v_imp, "damage": dmg, "killed": killed, "ped": p, "car": car, "player": player_car}
	_dodging.erase(p)
	var tp := Time.get_ticks_usec()
	# (the blood and the sound a physics step later: the hit's own step keeps to the ragdoll; 2-4 ms of the
	# sound graph's nodes on the desktop proxy would land on the same frame otherwise)
	_later.append([_blood.bind(p, at, n, killed), "blood"])
	_later.append([_sound.bind(car, at, v_imp), "sound"])
	_car_response(car, at, n, v_imp)
	if killed:
		stats["kills"] += 1
		if p.has_meta("qc_on_kill") or not RagdollPool.wants(p) or \
				not RagdollPool.of(self).kill(p, ped_v, hit_vel, at, top.y, n.cross(Vector3.UP) * -minf(v_imp * 0.4, 8.0)):
			CombatDeath.kill(p, vel, "", "", true)
	else:
		_knock(p, car, vel, hit_vel, at, top.y, v_imp, n, player_car)
	tp = _part("ragdoll", tp)
	_crime_and_events(p, car, player_car, killed)
	_part("crime", tp)

## Per-part cost of the last hit (stats "last_<part>_us"; FrameProbe "physics.hit.<part>").
func _part(what: String, since: int) -> int:
	var now := Time.get_ticks_usec()
	stats["last_%s_us" % what] = now - since
	FrameProbe.add("physics.hit." + what, now - since)
	return now

func _knock(p: AmbientPed, car: GtaVehicle, vel: Vector3, hit_vel: Vector3, at: Vector3, top: float, v_imp: float, n: Vector3,
		player_car := true) -> void:
	# animals round 10-27: an animal gets up with its own get-up clip and flees (AmbientAnimals)
	if AmbientAnimals.of_ped(p) and AmbientAnimals.instance != null:
		if v_imp >= KNOCK_FALL_V:
			stats["knockdowns"] += 1
		else:
			stats["stumbles"] += 1
		AmbientAnimals.instance.knocked(p, car.global_position, null if player_car else car)
		return
	p.detach_prop()
	if p.scenario_index >= 0:
		peds._scenario_used.erase(p.scenario_index)
		p.scenario_index = -1
	var falls := v_imp >= KNOCK_FALL_V
	if falls:
		stats["knockdowns"] += 1
	else:
		stats["stumbles"] += 1
	if not RagdollPool.wants(p):
		peds._shove(p, vel.normalized() * 1.2)
		return
	# the stumble clip: the balance recovery whose lean runs most along the push (the push in the ped's frame)
	var clip := _stagger_clip(p, n)
	var prev_state := p.state
	if ShotTuning.on:
		RagdollPool._hold(p, car.global_position, false)   # (round 3: from here the pool has it: "WHO HAS A PERSON")
	else:
		p.state = KNOCKED
	var r := RagdollPool.of(self).knock(p, STAGGER_DICT, clip, Vector3.ZERO,
		hit_vel * (1.0 if falls else 0.6), at, top, 0.18 if v_imp > 5.0 else (0.45 if falls else -1.0),
		_on_knock_done.bind(car.global_position, null if player_car else car))
	if r == null:
		if p.has_meta("qc_held"):
			p.remove_meta("qc_held")
		p.state = prev_state
		peds._shove(p, vel.normalized() * 1.2)

## `by`: the car that knocked the ped down when it is not the player's (combat round 10-27: the ped's EVENT_DAMAGE
## is then not the player's doing; before, a ped knocked down by the traffic fought the player). Untyped: the car may be gone
## by now (a police car when the stars end), and a freed one in a typed argument is a call that never happens.
func _on_knock_done(ped: AmbientPed, alive: bool, from: Vector3, by: Variant = null) -> void:
	if not alive or not is_instance_valid(ped) or ped.get_meta("qc_dead", false):
		return
	if ShotTuning.on and RagdollPool.hand_back(ped):
		return
	# back to the population: walking away from the car (the population's own walk-away)
	var away := ped.global_position - from
	away.y = 0.0
	ped.away_dir = away.normalized() if away.length_squared() > 0.01 else -ped.global_basis.z
	ped.state = AmbientPed.AWAY
	ped.state_t = 0.0
	ped.play("loco", "", "walk", 0.3)
	if PedReactions.exists():
		PedReactions.of(self).ped_hit(ped, from, false, by if is_instance_valid(by) else null)

func _stagger_clip(p: AmbientPed, push: Vector3) -> String:
	return stagger_clip_for(p, push)

## The balance recovery (nm balance_recover_<narrow|wide>_<left|centre|right>) for a push in the world: its side by
## the push's side in the ped's frame, wide when the push runs along the ped's facing (INFERRED pick).
static func stagger_clip_for(p: AmbientPed, push: Vector3) -> String:
	var local := p.global_basis.inverse() * push
	var side := "centre"
	if local.x > 0.5:
		side = "right"
	elif local.x < -0.5:
		side = "left"
	return "balance_recover_%s_%s" % ["wide" if absf(local.z) > 0.5 else "narrow", side]

## A slow contact: the ped is pushed out of the car's way and does the shove reaction (no ragdoll, no damage).
func _nudge(p: AmbientPed, car: GtaVehicle, n: Vector3) -> void:
	stats["nudges"] += 1
	p.global_position += n * 0.25
	if p.state in [AmbientPed.WANDER, AmbientPed.WAIT, AmbientPed.SCENARIO, AmbientPed.AWAY, AmbientPed.CROSS]:
		peds._shove(p, n * 1.2)

func _blood(p: Variant, at: Vector3, n: Vector3, killed: bool) -> void:   # (untyped: freed by the next step perhaps)
	if not PedCombat.exists() or not is_instance_valid(p):
		return
	var pc := PedCombat.of(self)
	var part := PedCombat.body_part(p, at, n)
	pc.blood(part, "WEAPON_EFFECT_GROUP_PUNCH_KICK", at, n, killed)

func _sound(car: Variant, at: Vector3, v: float) -> void:
	if not is_instance_valid(car) or car.model == null:
		return
	# INFERRED: the car's own hard-impact sound (its VehicleCollisionSettings) at half the speed's level (a body is
	# soft against a wall); one layer, not the crash's sweetener / deformation ones
	var c: Dictionary = WeaponAudio.vehicle(car.model_name).get("collisions", {})
	if c.is_empty():
		GtaVehicleSfx.play_crash_at(car, car.model_name, at, v * 0.5)
		return
	var r: Array = c.get("collision", [0.0, 25.0])
	var amp := clampf((v * 0.5 - float(r[0])) / maxf(float(r[1]) - float(r[0]), 0.1), 0.1, 1.0)
	WeaponAudio.play(car, str((c.get("material_sounds", {}) as Dictionary).get("hard", "")), at, linear_to_db(amp), 4.0, 150.0)

## The car feels the momentum it gives the ped (a 1,500 kg car at 15 m/s: ~0.5 m/s), at the contact.
func _car_response(car: GtaVehicle, at: Vector3, n: Vector3, v: float) -> void:
	if car.freeze or car.mass <= 0.0:
		return
	var j := n * (-PED_MASS * v * MOMENTUM_SHARE)
	car.apply_impulse(j, at - car.global_position)

func _crime_and_events(p: AmbientPed, car: GtaVehicle, player_car: bool, killed: bool) -> void:
	if not player_car or AmbientAnimals.of_ped(p):
		return   # (an animal run over is no crime: INFERRED, as shooting one)
	var cop := Wanted.is_cop(p)
	Wanted.report("CRIME_RUNOVER_COP" if cop else "CRIME_RUNOVER_PED", car.global_position, p)
	if killed:
		Wanted.report("CRIME_KILL_COP" if cop else "CRIME_KILL_PED", car.global_position, p)
		if PedReactions.exists():
			PedReactions.of(self).ped_hit(p, car.global_position, true)

# -- dives ----------------------------------------------------------------------------------------------------------

func _maybe_dodge(car: GtaVehicle, p: AmbientPed, v_local: Vector3, c_local: Vector3, mn: Vector3, mx: Vector3, now: int) -> void:
	if not p.state in [AmbientPed.WANDER, AmbientPed.WAIT, AmbientPed.CROSS, AmbientPed.SCENARIO, AmbientPed.AWAY]:
		return
	if AmbientAnimals.of_ped(p):
		return   # (the dives are the people's move_avoidance clips)
	var id := p.get_instance_id()
	if now - int(_decided.get(id, -100000)) < 3000:
		return
	# time to contact: the ped's path in the car's frame over the next DODGE_T.y s
	var b := c_local - v_local * DODGE_T.y
	var tc := _segment_box(c_local, b, mn - Vector3(PED_R + 0.2, 0, PED_R + 0.2), mx + Vector3(PED_R + 0.2, 0, PED_R + 0.2))
	if tc < 0.0:
		return
	var secs := tc * DODGE_T.y
	if secs < DODGE_T.x:
		return
	_decided[id] = now
	if rng.randf() >= dodge_chance or not CombatClips.ready(DIVE_DICT):
		return
	# away from the car's line: the side of its axis the ped is on (car frame x), in the world
	var side := signf(c_local.x) if absf(c_local.x) > 0.05 else (1.0 if rng.randf() < 0.5 else -1.0)
	var escape := (car.global_basis * Vector3(side, 0, 0)).normalized()
	escape.y = 0.0
	var clip := _dive_clip(p, escape.normalized())
	if clip.is_empty():
		return
	if p.scenario_index >= 0:
		peds._scenario_used.erase(p.scenario_index)
		p.scenario_index = -1
	p.detach_prop()
	if not CombatClips.play(p, DIVE_DICT, clip, 0.1, true):
		return
	_events += 1
	p.state = DODGE
	p.state_t = 0.0
	stats["dodges"] += 1
	_dodging[p] = {"phase": "dive", "t": 0.0, "from": car.global_position, "clip": clip, "at": 0.0,
		"by": null if is_player_car(car, _cam()) else car}

## The dive clip whose fall (its head's travel, as CombatDeath measures a death clip's) runs most along `escape`.
func _dive_clip(p: AmbientPed, escape: Vector3) -> String:
	var best := ""
	var bd := -INF
	var lib := CombatClips.library(DIVE_DICT)
	for c in lib.get_animation_list():
		var fall := CombatDeath.fall_dir(p.skeleton, DIVE_DICT, str(c))
		var w := p.skeleton.global_basis * fall
		w.y = 0.0
		var s := w.normalized().dot(escape) if w.length_squared() > 1e-6 else -1.0
		if s > bd:
			bd = s
			best = str(c)
	return best

func _step_dodges(dt: float) -> void:
	for k in _dodging.keys():
		if not is_instance_valid(k) or (k as AmbientPed).get_meta("qc_dead", false) or (k as AmbientPed).state != DODGE:
			_dodging.erase(k)
			continue
		var p := k as AmbientPed
		var d: Dictionary = _dodging[p]
		d["t"] = float(d["t"]) + dt
		# the clip's mover (the game's root motion, metadata/mover_distance: not in the bone tracks) carries the node
		var a_now := p.player.current_animation_position
		var a_len := maxf(p.clip_length(), 0.01)
		var anim := p.player.get_animation(p.player.current_animation) if p.player.current_animation != "" else null
		if anim != null and anim.has_meta("mover_distance") and a_now > float(d["at"]):
			var mv: Vector3 = anim.get_meta("mover_distance")
			p.global_position += p.global_basis * (mv * ((a_now - float(d["at"])) / a_len))
		d["at"] = a_now
		if p.player.current_animation_position < p.clip_length() - 0.05 and p.player.is_playing():
			continue
		if str(d["phase"]) == "dive":
			# where the dive left the body: the get-up starts there (root and head of the clip's last frame)
			var a := CombatClips.library(DIVE_DICT).get_animation(str(d["clip"]))
			var sk := p.skeleton
			var root_i := sk.find_bone("SKEL_ROOT")
			var head := sk.find_bone("SKEL_Head")
			var cp := RagdollClipPose.make(sk, a, PackedInt32Array([root_i, head]))
			cp.sample(a.length)
			var w_root := sk.global_transform * cp.global_of(root_i).origin
			var w_head := sk.global_transform * cp.global_of(head).origin
			var front_local := AmbientPed.bind_global_rest(sk, root_i).basis.inverse() * (sk.transform.basis.inverse() * Vector3(0, 0, -1))
			var front := (sk.global_basis * cp.global_of(root_i).basis * front_local).normalized()
			var clip := "back" if front.y > 0.0 else "front"
			if not CombatClips.ready(GETUP_DICT) or not CombatClips.has_clip(GETUP_DICT, clip):
				_dodge_done(p, d)
				continue
			var g := RagdollClipPose.make(sk, CombatClips.library(GETUP_DICT).get_animation(clip), PackedInt32Array([root_i, head]))
			g.sample(0.0)
			PedRagdoll.align_to(p, sk.transform * g.global_of(root_i).origin, sk.transform * g.global_of(head).origin, w_root, w_head)
			CombatClips.play(p, GETUP_DICT, clip, 0.15, true)
			d["phase"] = "getup"
			d["at"] = 0.0
		else:
			_dodge_done(p, d)

func _dodge_done(p: AmbientPed, d: Dictionary) -> void:
	_dodging.erase(p)
	_on_knock_done(p, true, d["from"], d.get("by") if d.get("by") != null and is_instance_valid(d.get("by")) else null)
