extends SceneTree
## Headless check of the 12-24 slowdown fix (FORMATS "Long sessions"), synthetic (no game data): handles whose node was
## freed by others go DEAD_KEEP_S later, map placements stay out of the task loops, living ones and attachments stay.
## Run: Godot --headless --path . --script res://scripts/script_vm/tests/test_handle_sweep.gd   (QC_OLD_HANDLES=1 fails)
const NativesWaypoints := preload("res://scripts/script_vm/natives/natives_waypoints.gd")
const NativesAttach := preload("res://scripts/script_vm/natives/natives_attach.gd")
var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

func _node() -> Node3D:
	var n := Node3D.new()
	root.add_child(n)
	return n

func _loops_us(host: ScriptHost) -> float:
	var best := INF
	for i in 20:
		var t := Time.get_ticks_usec()
		NativesWaypoints.advance(host, 0.02)
		NativesAttach.tick(host, 0.02)
		best = minf(best, Time.get_ticks_usec() - t)
	return best

func _run() -> void:
	ScriptHost.OLD_HANDLES = OS.get_environment("QC_OLD_HANDLES") == "1"   # (a --script run reads no static env)
	var host := ScriptHost.new(false, "res://scripts/script_vm/tests/fixtures")
	host.story_log = false
	host.read_input = false
	root.add_child(host)
	host.set_process(false)
	host.install_natives()
	var keep := host.register_entity(_node(), "ped", 1)
	host.entity_state(keep)["health"] = 150.0
	var car := host.register_entity(_node(), "vehicle", 2)
	var box := host.register_entity(_node(), "object", 3)
	host.entity(box).position = Vector3(5, 0, 0)
	host.entity_state(box)["attach"] = {"parent": car}
	var t_few := _loops_us(host)
	var gone: Array[int] = []
	for i in 300:
		var h := host.register_entity(_node(), "ped", 1)
		host.entity_state(h)["mission"] = true
		gone.push_back(h)
	for i in 300:   # what map_object() does for a placement
		var m := Node3D.new()
		var h := host.register_entity(m, "object", 4)
		host.entity_state(h)["ambient"] = true
		host._map_handles[h] = true
	host._active_n = -1
	for h in gone:
		host._entities[h].free()
	host.entity(gone[0])   # (a script asks after one: its handle is erased there already)
	host.sweep_handles(2.0)
	check(host._state.has(gone[0]) and host._state.has(gone[1]), "a ped just gone keeps its state for the grace time")
	for i in 20:
		host.sweep_handles(2.0)
	var left := gone.filter(func(h: int) -> bool: return host._state.has(h) or host._entities.has(h))
	check(left.is_empty(), "300 peds freed by the population: %d handles left" % left.size())
	check(host.entity(keep) != null and float(host.entity_state(keep)["health"]) == 150.0, "a living ped keeps its handle and state")
	check(host.entity(car) != null and host.entity_state(box).has("attach"), "a living attachment stays")
	check(host.active_handles().has(keep) and host.active_handles().has(car), "the living are in the task loops")
	check(host.active_handles().size() < 10, "the task loops go over %d handles" % host.active_handles().size())
	var h2 := host.register_entity(_node(), "ped", 1)
	host.entity_state(h2)
	check(host.active_handles().has(h2), "a new ped joins the task loops at once")
	host.delete_entity(h2)
	check(not host.active_handles().has(h2), "a deleted one leaves them")
	host.entity(car).free()
	NativesAttach.tick(host, 0.02)
	check(not host.entity_state(box).has("attach"), "the parent gone: the child is let go")
	var t_many := _loops_us(host)
	check(t_many < t_few * 3.0 + 60.0, "the loops: %.0f us with 3 entities, %.0f us after 600 more came and went" % [t_few, t_many])
	# an ended script's entities go to the population; a claimed one and a running script's stay the scripts'
	var ped := host.own(host.register_entity(_node(), "ped", 1), 990001)
	var claimed := host.own(host.register_entity(_node(), "ped", 1), 990001)
	host.own(claimed, 0)
	host._owners.erase(claimed)
	host.entity_state(claimed)
	host.sweep_handles(2.0)
	check(host.entity_state(ped).get("mission", true) == false, "the ended script's ped is released")
	check(host.entity_state(claimed).get("mission", true) == true, "a ped of no ended script is not")
	for i in 5000:
		host.give_task(keep, ["goto", i])
		if i == 4990:
			host.give_task(keep, ["sequence", 7, [], false])
	var tl: Array = host.entity_state(keep)["tasks"]
	check(tl.size() <= 9 and tl[-1] == ["goto", 4999] and tl.any(func(t: Array) -> bool: return t[0] == "sequence"), "5,000 tasks given: %d kept, the newest and the sequence among them" % tl.size())
	print("[test_handle_sweep] %s (%d failed)" % ["PASS" if fails == 0 else "FAIL", fails])
	quit(0 if fails == 0 else 1)
