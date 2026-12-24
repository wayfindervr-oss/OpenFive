extends SceneTree
## Random events (11-15): the ped tasks the encounters give (natives_waypoints._install_ped_tasks), on synthetic peds in
## a headless host (no game data): flee, wander, go to an entity, turn to face, a timed pause inside a sequence, aim.
##
##     Godot --headless --path . --script res://scripts/script_vm/tests/test_re_tasks.gd

const NW := preload("res://scripts/script_vm/natives/natives_waypoints.gd")
const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")
const DT := 1.0 / 30.0

var failures := 0

## the native VM's side of re_task_scope: thread 7 runs a random event, 8 a story mission
class _FakeVm:
	func thread_name(tid: int) -> String:
		return "re_Muggings" if tid == 7 else "franklin0"

func check(ok: bool, what: String) -> void:
	print(("  ok  " if ok else "  FAIL ") + what)
	if not ok:
		failures += 1

func _initialize() -> void:
	_run.call_deferred()

func _run() -> void:
	if NW.old_re_tasks():
		print("[test_re_tasks] QC_OLD_RE_TASKS=1: nothing to test")
		quit(0)
		return
	_flee()
	_pause_in_sequence()
	_turn()
	_go_to_entity()
	_wander_and_aim()
	_scope()
	print("%d failure(s)" % failures)
	quit(1 if failures else 0)

func _ped(host: ScriptHost, at: Vector3) -> Array:
	var ped := Node3D.new()
	var h := host.register_entity(ped, "ped", 1)
	host.move_entity(h, NativesWorld.to_godot(at.x, at.y, at.z))
	return [ped, h]

func _gta(ped: Node3D) -> Vector3:
	var g: Array = NativesWorld.to_gta(ped.position + Vector3(0, NativesWorld.PED_ROOT_HEIGHT, 0))
	return Vector3(g[0], g[1], g[2])

func _steps(host: ScriptHost, seconds: float) -> void:
	for f in int(seconds / DT):
		NW.advance(host, DT)

func _flee() -> void:
	var host := ScriptHost.new(false)
	var p: Array = _ped(host, Vector3(0, 0, 5))
	# TASK_SMART_FLEE_COORD(ped, 0, -5, 5, safe 20 m, -1): runs away from the point until 20 m from it
	NW._give(host, p[1], ["flee", 0, Vector3(0, -5, 5), 20.0, -1, NW.K_FLEE_COORD])
	_steps(host, 1.0)
	check(NW.task_status(host, p[1], NW.K_FLEE_COORD) == NW.ST_PERFORMING, "flee: performing while near the point")
	var y1: float = _gta(p[0]).y
	check(y1 > 2.0, "flee: runs away from the point (%.2f m after 1 s)" % y1)
	_steps(host, 10.0)
	var d: float = Vector2(_gta(p[0]).x, _gta(p[0]).y + 5.0).length()
	check(d >= 20.0 and d < 26.0, "flee: stops once the safe distance is reached (%.1f m from the point)" % d)
	check(NW.task_status(host, p[1], NW.K_FLEE_COORD) == NW.ST_FINISHED, "flee: finished at the safe distance")
	host.free()
	(p[0] as Node3D).free()

func _pause_in_sequence() -> void:
	var host := ScriptHost.new(false)
	var p: Array = _ped(host, Vector3(0, 0, 5))
	# OPEN_SEQUENCE_TASK; TASK_PAUSE(0, 1500); TASK_GO_STRAIGHT_TO_COORD(0, 0, 5, 5, walk); CLOSE; PERFORM
	var id: int = host.open_sequence()
	NW._give(host, 0, ["pause", 1500, NW.K_PAUSE])
	NW._give(host, 0, ["goto", Vector3(0, 5, 5), 1.0, -1, NW.ARRIVE_RADIUS, NW.NO_HEADING, NW.TASK_STRAIGHT])
	host.close_sequence(id)
	host.give_task(p[1], ["sequence", id, (host.sequences[id]["tasks"] as Array).duplicate()])
	_steps(host, 1.0)
	check(_gta(p[0]).distance_to(Vector3(0, 0, 5)) < 1e-3, "sequence: the pause holds the ped for its 1.5 s")
	check(NW.task_status(host, p[1], NW.K_PAUSE) == NW.ST_PERFORMING, "sequence: TASK_PAUSE performing")
	_steps(host, 6.0)
	check(_gta(p[0]).distance_to(Vector3(0, 5, 5)) < 0.05, "sequence: then the walk to the point (%s)" % str(_gta(p[0])))
	check(NW.task_status(host, p[1], NW.TASK_SEQUENCE) == NW.ST_FINISHED, "sequence: finished")
	host.free()
	(p[0] as Node3D).free()

func _turn() -> void:
	var host := ScriptHost.new(false)
	var p: Array = _ped(host, Vector3(0, 0, 5))
	NativesWorld.set_gyaw(p[0], 0.0)   # facing north
	# TASK_TURN_PED_TO_FACE_COORD(ped, 10, 0, 5, 0): turns to face east, done once facing it
	NW._give(host, p[1], ["turn", 0, Vector3(10, 0, 5), 0, NW.K_TURN_COORD])
	NW.advance(host, DT)
	check(NW.task_status(host, p[1], NW.K_TURN_COORD) == NW.ST_PERFORMING, "turn: performing while turning")
	_steps(host, 1.0)
	# GTA heading of east is -90 (270): Godot yaw -PI/2
	var yaw: float = NativesWorld.gyaw(p[0])
	check(absf(angle_difference(yaw, -PI / 2.0)) < deg_to_rad(6.0), "turn: faces east (yaw %.1f deg)" % rad_to_deg(yaw))
	check(NW.task_status(host, p[1], NW.K_TURN_COORD) == NW.ST_FINISHED, "turn: finished once facing")
	check(_gta(p[0]).distance_to(Vector3(0, 0, 5)) < 1e-3, "turn: on the spot")
	host.free()
	(p[0] as Node3D).free()

func _go_to_entity() -> void:
	var host := ScriptHost.new(false)
	var p: Array = _ped(host, Vector3(0, 0, 5))
	var q: Array = _ped(host, Vector3(0, 12, 5))
	# TASK_GO_TO_ENTITY(ped, target, -1, 2.0, walk, 2.0, 0): walks to within 2 m of the target, then ends
	NW._give(host, p[1], ["follow", q[1], Vector3.ZERO, 1.0, -1, 2.0, false, NW.K_GO_TO_ENTITY])
	_steps(host, 2.0)
	check(NW.task_status(host, p[1], NW.K_GO_TO_ENTITY) == NW.ST_PERFORMING and _gta(p[0]).y > 1.0, "go to entity: walking")
	_steps(host, 12.0)
	var d: float = _gta(p[0]).distance_to(_gta(q[0]))
	check(d <= 2.1 and d >= 1.9, "go to entity: stops 2 m from the target (%.2f)" % d)
	check(NW.task_status(host, p[1], NW.K_GO_TO_ENTITY) == NW.ST_FINISHED, "go to entity: finished")
	# TASK_FOLLOW_TO_OFFSET_OF_ENTITY(ped, target, 2.5, 0, 0, walk, -1, 0.1, TRUE): to the target's right, kept
	NativesWorld.set_gyaw(q[0], 0.0)   # the target faces north: its right is east
	NW._give(host, p[1], ["follow", q[1], Vector3(2.5, 0, 0), 1.0, -1, 0.1, true, NW.K_FOLLOW_OFFSET])
	_steps(host, 8.0)
	check(_gta(p[0]).distance_to(Vector3(2.5, 12, 5)) < 0.4, "follow offset: beside the target (%s)" % str(_gta(p[0])))
	check(NW.task_status(host, p[1], NW.K_FOLLOW_OFFSET) == NW.ST_PERFORMING, "follow offset: persists")
	host.free()
	(p[0] as Node3D).free()
	(q[0] as Node3D).free()

func _wander_and_aim() -> void:
	var host := ScriptHost.new(false)
	var p: Array = _ped(host, Vector3(0, 0, 5))
	var q: Array = _ped(host, Vector3(-6, 0, 5))
	NW._give(host, p[1], ["wander", NW.K_WANDER])
	_steps(host, 8.0)
	check(_gta(p[0]).distance_to(Vector3(0, 0, 5)) > 3.0, "wander: walks about (%.1f m off)" % _gta(p[0]).distance_to(Vector3(0, 0, 5)))
	check(NW.task_status(host, p[1], NW.K_WANDER) == NW.ST_PERFORMING, "wander: has no end")
	# TASK_AIM_GUN_AT_ENTITY(ped, target, 1000, 0): faces the target for the duration
	NW._give(host, q[1], ["aim", p[1], 1000, NW.K_AIM_ENTITY])
	_steps(host, 0.5)
	var to: Vector3 = _gta(p[0]) - _gta(q[0])
	var want := atan2(-to.x, to.y)   # GTA heading of the direction, as a Godot yaw
	check(absf(angle_difference(NativesWorld.gyaw(q[0]), want)) < deg_to_rad(10.0), "aim: faces the target")
	_steps(host, 1.0)
	check(NW.task_status(host, q[1], NW.K_AIM_ENTITY) == NW.ST_FINISHED, "aim: ends after its duration")
	host.free()
	(p[0] as Node3D).free()
	(q[0] as Node3D).free()

## The tasks run in the random events' scripts only (the 11-15 regressions cj_: run in the story missions, franklin0's
## D outran Chop and trevor1-3 stalled); QC_RE_TASKS_ALL=1 everywhere.
func _scope() -> void:
	var all0 := OS.get_environment("QC_RE_TASKS_ALL")
	OS.set_environment("QC_RE_TASKS_ALL", "")
	check(NW.re_task_scope({"name": "re_prisonvanbreak"}) and NW.re_task_scope({"name": "RE_Muggings"}), "scope: the random events' scripts (re_*)")
	check(not NW.re_task_scope({"name": "franklin0"}) and not NW.re_task_scope({"name": "trevor1"}) and not NW.re_task_scope(null),
		"scope: not the story missions (or no script)")
	# the native VM passes the calling thread's id: the name comes from the VM (11-16: an int `t` errored in the bank)
	var fake_vm := _FakeVm.new()
	check(NW.re_task_scope(7, fake_vm) and not NW.re_task_scope(8, fake_vm) and not NW.re_task_scope(7),
		"scope: a native thread id resolves through the VM (re_ yes, story no, no VM no)")
	OS.set_environment("QC_RE_TASKS_ALL", "1")
	check(NW.re_task_scope({"name": "franklin0"}), "scope: QC_RE_TASKS_ALL=1 every script")
	OS.set_environment("QC_RE_TASKS_ALL", all0)
	var pins := FileAccess.get_file_as_string("res://scripts/script_vm/natives/natives_pins.gd")
	check(pins.contains("\"0x62A5310368A20EFA\": \"TASK_COMBAT_PED_RE\""), "scope: TASK_COMBAT_PED's inferred hash goes to the scoped TASK_COMBAT_PED_RE")
