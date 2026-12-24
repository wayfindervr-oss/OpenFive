class_name ScriptedPlayer
extends RefCounted
## TEST ONLY (headless story runs): plays the player's part so missions that wait on player input
## move on. Never used by the game: the VR player does these things.
##
## Steps run one after another, each advanced once per frame by tick(delta):
##   walk_to(gta_pos, speed)          on foot, straight line (default walk 1.74 m/s, the clip's pace)
##   enter_vehicle(handle | -1)       the player sits in that vehicle (-1: the nearest script vehicle
##                                     within 30 m); IS_PED_IN_ANY_VEHICLE etc. then answer for it
##   drive_to(gta_pos, speed)         the vehicle (and the player in it) heads straight for the point
##   drive_route(route, speed)        follows a waypoint recording's points (WaypointRoute)
##   exit_vehicle()
##   aim_at(handle, seconds)          holds AIM with the aim ray on the entity's chest, for the time
##   place(handle, gta_pos)            puts a script ped there at once: stands in for ped navigation the
##                                     host does not run yet (TASK_GO_* inside sequences); use sparingly
##   fight(cond, radius, gap)        shoots the nearest living ped that hates the player (or fights it) within radius,
##                                     one pistol round every gap s (ScriptCombat.damage, as the player's gun would),
##                                     until cond is true
##   wait_frames(n) / wait_until(callable)
## Positions are GTA world coordinates (x east, y north, z up), as the scripts use them.

const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")
const NativesAim := preload("res://scripts/script_vm/natives/natives_aim.gd")
const WALK := 1.74
const AIM := 25
const ATTACK := 24
const PISTOL := 0x1B06D571  # joaat("weapon_pistol")

var host
var steps: Array = []     # [kind, args...]
var notes: PackedStringArray = []
var _aim_target := 0
var _aim_left := 0.0
var _driver := _Driver.new()
var _released: Array = []  # controls released this frame (their just-released flag is cleared on the next tick)

## Stands in for VehicleDriver: ScriptHost.ped_vehicle reads `current`.
class _Driver:
	extends RefCounted
	var current: Node3D = null
	func add_vehicle(_v) -> void:
		pass

## The headless player node: aim_ray() points at the aimed entity while aiming.
class AimingPlayer:
	extends Node3D
	var ray: Array = []
	func aim_ray() -> Array:
		return ray

func _init(h) -> void:
	host = h
	host.read_input = false
	host.vehicle_driver = _driver

func walk_to(p: Vector3, speed := WALK) -> ScriptedPlayer:
	steps.push_back(["walk", p, speed])
	return self

## walk_to() a point `dest_fn` returns each frame (a vehicle to get back to; Vector3.INF: not known yet), stopping 2 m short.
func walk_to_by(dest_fn: Callable, speed := WALK) -> ScriptedPlayer:
	steps.push_back(["walk_fn", dest_fn, speed])
	return self

func enter_vehicle(h: Variant = -1) -> ScriptedPlayer:
	steps.push_back(["enter", h])
	return self

## enter_vehicle() on the vehicle a script keeps in a static ([script, static index]).
func enter_static(script: String, static_index: int) -> ScriptedPlayer:
	steps.push_back(["enter", [script, static_index]])
	return self

func exit_vehicle() -> ScriptedPlayer:
	steps.push_back(["exit"])
	return self

func drive_to(p: Vector3, speed := 12.0) -> ScriptedPlayer:
	steps.push_back(["drive", p, speed])
	return self

## drive_to() a point `dest_fn` returns each frame (a mission's blipped destination; Vector3.INF: not known yet).
func drive_to_by(dest_fn: Callable, speed := 12.0) -> ScriptedPlayer:
	steps.push_back(["drive_fn", dest_fn, speed])
	return self

func drive_route(route: String, speed := 12.0) -> ScriptedPlayer:
	steps.push_back(["route", route, speed, 0.0])
	return self

func aim_at(h: int, seconds := 2.0) -> ScriptedPlayer:
	steps.push_back(["aim", h, seconds])
	return self

## aim_at() on the ped `handle_fn` returns when the step starts (a ped the mission makes later, found by its model
## or role rather than by a handle number fixed in advance).
func aim_at_by(handle_fn: Callable, seconds := 2.0) -> ScriptedPlayer:
	steps.push_back(["aim", handle_fn, seconds])
	return self

func place(h: int, p: Vector3) -> ScriptedPlayer:
	steps.push_back(["place", h, p])
	return self

## Keeps within `near` metres of a ped (walking, running when far) until `cond` is true.
func follow(h: int, cond: Callable, near := 3.0) -> ScriptedPlayer:
	steps.push_back(["follow", h, cond, near])
	return self

## follow() on the ped `handle_fn` returns, resolved each frame (the ped a mission blips for the player to follow).
func follow_by(handle_fn: Callable, cond: Callable, near := 3.0) -> ScriptedPlayer:
	steps.push_back(["follow", handle_fn, cond, near])
	return self

## Presses a pad control (just pressed in the first frame, held, released after `frames`).
func press(control: int, frames := 2) -> ScriptedPlayer:
	steps.push_back(["press", control, frames, 0])
	return self

## follow() on the ped a script keeps in a static (resolved each frame: it may not exist yet).
func follow_static(script: String, static_index: int, cond: Callable, near := 3.0) -> ScriptedPlayer:
	steps.push_back(["follow", [script, static_index], cond, near])
	return self

## Stands `dist` m ahead of a vehicle a script keeps in a static (its forward axis), facing it, until
## `cond` is true (stepping into a moving car's path, as the player does in armenian2's alley).
func stand_ahead(script: String, static_index: int, dist: float, cond: Callable) -> ScriptedPlayer:
	steps.push_back(["ahead", [script, static_index], dist, cond])
	return self

## Drives `gap` m behind a vehicle (the handle `target` returns each frame) along the way it moves, until `cond` is
## true: a race or a chase behind a recorded car (the car's path is the road).
func chase(target: Callable, cond: Callable, gap := 12.0) -> ScriptedPlayer:
	steps.push_back(["chase", target, cond, gap, Vector3.INF, Vector2.ZERO])
	return self

func fight(cond: Callable, radius := 60.0, gap := 0.45) -> ScriptedPlayer:
	steps.push_back(["fight", cond, radius, gap, 0.0])
	return self

func wait_frames(n: int) -> ScriptedPlayer:
	steps.push_back(["wait", n])
	return self

func wait_until(cond: Callable) -> ScriptedPlayer:
	steps.push_back(["until", cond])
	return self

func busy() -> bool:
	return not steps.is_empty()

func _note(s: String) -> void:
	notes.push_back("f %d %s" % [host.vm.frame, s])

func _gta_pos(n: Node3D, ped: bool) -> Vector3:
	var a: Array = NativesWorld.to_gta(NativesWorld.gpos(n))
	return Vector3(a[0], a[1], a[2] + (NativesWorld.PED_ROOT_HEIGHT if ped else 0.0))

func _static_handle(ref: Array) -> int:
	for r in host.thread_rows():
		if String(r[1]).to_lower() == String(ref[0]):
			return int(host.vm.thread_statics(r[0])[int(ref[1])])
	return 0

func player_pos() -> Vector3:
	return _gta_pos(host.player, true)

func _set_player(p: Vector3) -> void:
	host.move_entity(host.player_handle(), NativesWorld.to_godot(p.x, p.y, p.z))

## Moves the vehicle (and the player in it) a step toward a point; true when there.
func _drive_step(to: Vector3, speed: float, delta: float) -> bool:
	var veh: Node3D = _driver.current
	if veh == null:  # seated by the script (a switch into a car the player never entered): drive that one
		var ph: int = host.ped_vehicle(host.player_handle())
		veh = host.entity(ph) as Node3D if ph != 0 else null
	if veh == null:
		return true
	# the driver steers with the player's controls: while a script holds player control off (SET_PLAYER_CONTROL: a
	# shop's menu, its waypoint drive in and out of the garage) the car is the script's and the drive waits
	if not host.player_control:
		return false
	var at := _gta_pos(veh, false)
	var d := Vector2(to.x - at.x, to.y - at.y)
	# GET_ENTITY_SPEED reads the speed the host keeps for script-moved entities: the scripted drive is one
	var vh: int = host.ped_vehicle(host.player_handle())
	if vh != 0:
		host.entity_state(vh)["speed"] = 0.0 if d.length() < 1.0 else speed
	if d.length() < 1.0:
		return true
	var step := d.normalized() * minf(speed * delta, d.length())
	var np := Vector3(at.x + step.x, at.y + step.y, lerpf(at.z, to.z, minf(1.0, speed * delta / d.length())))
	NativesWorld.set_gpos(veh, NativesWorld.to_godot(np.x, np.y, np.z))
	NativesWorld.set_gyaw(veh, atan2(-d.x, d.y))
	_set_player(np + Vector3(0, 0, 0.5))
	return false

func tick(delta: float) -> void:
	# a control released last frame is no longer "just released" (the game's edge flags last one frame; left set, the
	# selector read INPUT_CHARACTER_WHEEL's release every frame and kept its wheel up, which holds every phone call)
	for c in _released:
		var st: Array = host.controls.get(c, [false, false, false])
		if not st[0] and st[2]:
			host.controls[c] = [false, false, false]
	_released.clear()
	# aiming is held across frames
	if _aim_left > 0.0:
		_aim_left -= delta
		var c := NativesAim.centre(host, _aim_target)
		var o: Vector3 = NativesWorld.gpos(host.player) + Vector3(0, NativesWorld.PED_ROOT_HEIGHT + 0.5, 0)
		if host.player is AimingPlayer and c != Vector3.INF:
			(host.player as AimingPlayer).ray = [o, (c - o).normalized()]
		host.controls[AIM] = [true, false, false]
		if _aim_left <= 0.0:
			host.controls[AIM] = [false, false, true]
			if host.player is AimingPlayer:
				(host.player as AimingPlayer).ray = []
	if steps.is_empty():
		return
	var s: Array = steps[0]
	var done := false
	match s[0]:
		"chase":
			done = (s[2] as Callable).call()
			var th: int = (s[1] as Callable).call()
			var veh := _driver.current
			if not done and th != 0 and host.entity(th) != null and veh != null:
				var tp := _gta_pos(host.entity(th), false)
				if s[4] != Vector3.INF and Vector2(tp.x - s[4].x, tp.y - s[4].y).length() > 0.05:
					s[5] = Vector2(tp.x - s[4].x, tp.y - s[4].y).normalized()
				s[4] = tp
				# behind the target along its own heading (scripts measure "behind" as an offset in its frame), at its speed
				var ty := NativesWorld.gyaw(host.entity(th))
				var dir := Vector2(-sin(ty), cos(ty))
				var mine: int = host.ped_vehicle(host.player_handle())
				if mine != 0:
					host.entity_state(mine)["speed"] = float(host.entity_state(th).get("speed", 0.0))
				if dir != Vector2.ZERO:
					var np := Vector3(tp.x - dir.x * float(s[3]), tp.y - dir.y * float(s[3]), tp.z)
					NativesWorld.set_gpos(veh, NativesWorld.to_godot(np.x, np.y, np.z))
					NativesWorld.set_gyaw(veh, atan2(-dir.x, dir.y))
					_set_player(np + Vector3(0, 0, 0.5))
		"walk":
			var at := player_pos()
			var d := Vector2(s[1].x - at.x, s[1].y - at.y)
			if d.length() < 0.3:
				done = true
			else:
				var step := d.normalized() * minf(float(s[2]) * delta, d.length())
				_set_player(Vector3(at.x + step.x, at.y + step.y, s[1].z))
		"walk_fn":
			var wd: Vector3 = (s[1] as Callable).call()
			if wd != Vector3.INF:
				var wat := player_pos()
				var wv := Vector2(wd.x - wat.x, wd.y - wat.y)
				if wv.length() < 2.0:
					done = true
				else:
					var wstep := wv.normalized() * minf(float(s[2]) * delta, wv.length() - 2.0)
					_set_player(Vector3(wat.x + wstep.x, wat.y + wstep.y, wd.z + 1.0))
		"enter":
			var h: int = (s[1] as Callable).call() if s[1] is Callable else (_static_handle(s[1]) if s[1] is Array else int(s[1]))
			if h < 0:
				var best := INF
				for k in host.entity_handles():
					if host.entity_kind(k) != "vehicle":
						continue
					var dd := _gta_pos(host.entity(k), false).distance_to(player_pos())
					if dd < best and dd < 30.0:
						best = dd
						h = k
			if h > 0 and host.entity(h) != null:
				_driver.current = host.entity(h)
				_note("entered vehicle %d" % h)
			else:
				_note("no vehicle to enter")
			done = true
		"exit":
			_driver.current = null
			done = true
		"drive":
			done = _drive_step(s[1], float(s[2]), delta)
		"drive_fn":
			var dp: Vector3 = (s[1] as Callable).call()
			done = dp != Vector3.INF and _drive_step(dp, float(s[2]), delta)
		"route":
			var r := WaypointRoute.get_route(s[1])
			if r == null:
				_note("no route %s" % s[1])
				done = true
			elif host.player_control:  # held while a script has player control off (as _drive_step)
				s[3] = minf(float(s[3]) + float(s[2]) * delta, r.length())
				var p: Vector3 = r.at_distance(float(s[3]))["pos"]
				_drive_step(p, 1000.0, 1.0)
				done = float(s[3]) >= r.length()
		"aim":
			_aim_target = int(s[1].call()) if s[1] is Callable else int(s[1])
			_aim_left = float(s[2])
			_note("aiming at %d for %.1f s" % [_aim_target, s[2]])
			done = true
		"place":
			host.move_entity(int(s[1]), NativesWorld.to_godot(s[2].x, s[2].y, s[2].z))
			_note("placed %d at %s" % [s[1], str(s[2])])
			done = true
		"press":
			var c: int = s[1]
			var k: int = s[3]
			if k < int(s[2]):
				host.controls[c] = [true, k == 0, false]
			else:
				host.controls[c] = [false, false, true]
				_released.push_back(c)
				_note("pressed %d" % c)
				done = true
			s[3] = k + 1
		"wait":
			s[1] = int(s[1]) - 1
			done = int(s[1]) <= 0
		"ahead":
			done = (s[3] as Callable).call()
			var vn: Node3D = host.entity(_static_handle(s[1]))
			if not done and vn != null:
				var vp: Vector3 = _gta_pos(vn, false)
				var yaw := NativesWorld.gyaw(vn)
				var fwd := Vector2(-sin(yaw), cos(yaw))
				_set_player(Vector3(vp.x + fwd.x * float(s[2]), vp.y + fwd.y * float(s[2]), vp.z + 0.5))
				NativesWorld.set_gyaw(host.player, yaw + PI)
		"until":
			done = (s[1] as Callable).call()
		"fight":
			done = (s[1] as Callable).call()
			if not done:
				_fight_step(s, delta)
			else:
				host.controls[AIM] = [false, false, true]
				host.controls[ATTACK] = [false, false, true]
		"follow":
			done = (s[2] as Callable).call()
			var fh: int = _static_handle(s[1]) if s[1] is Array else (int((s[1] as Callable).call()) if s[1] is Callable else int(s[1]))
			var pn: Node3D = host.entity(fh)
			if not done and pn != null:
				var at: Vector3 = player_pos()
				var dst: Vector3 = _gta_pos(pn, true)
				var d: Vector2 = Vector2(dst.x - at.x, dst.y - at.y)
				if d.length() > float(s[3]):
					var pace: float = WALK if d.length() < 10.0 else WALK * 2.5
					var fstep: Vector2 = d.normalized() * minf(pace * delta, d.length() - float(s[3]))
					_set_player(Vector3(at.x + fstep.x, at.y + fstep.y, dst.z))
	if done:
		_note("step done: %s" % s[0])
		steps.pop_front()

## One frame of the fight: the nearest hostile ped, aimed at and shot at the step's pace.
func _fight_step(s: Array, delta: float) -> void:
	var c: ScriptCombat = host.combat
	var me := player_pos()
	var best := 0
	var bd := float(s[2])
	for k in host.entity_handles():
		if not host.is_ped(k) or k == host.player_handle() or c.is_dead(k):
			continue
		var st: Dictionary = host.entity_state(k)
		var hostile: bool = c.hates(k, host.player_handle()) or int(st.get("combat", {}).get("target", 0)) == host.player_handle()
		if not hostile:
			continue
		var d := _gta_pos(host.entity(k), true).distance_to(me)
		if d < bd:
			bd = d
			best = k
	if best == 0:
		host.controls[AIM] = [false, false, false]
		return
	host.controls[AIM] = [true, false, false]
	_aim_target = best
	s[4] = float(s[4]) - delta
	if float(s[4]) > 0.0:
		host.controls[ATTACK] = [false, false, false]
		return
	s[4] = float(s[3])
	host.controls[ATTACK] = [true, true, false]
	var info := WeaponData.get_info("WEAPON_PISTOL")
	c.damage(best, ScriptCombat.damage_at(info, bd) if not info.is_empty() else 26.0, host.player_handle(), PISTOL)
	if c.is_dead(best):
		_note("shot %d dead (%.1f m)" % [best, bd])
