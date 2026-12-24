extends SceneTree
## Headless checks of main-thread round 5b (11-11; converter/FORMATS.md "Main-thread round 5b (11-11)"), no game files:
##  * the streamer's update in up to four frames (QC_OLD_STREAM_SLICES): the parts in their order, each pending flag in
##    turn, the whole update at once from a direct call and with the slicing off;
##  * the traffic lamps' refresh under the frame budget (QC_OLD_LIGHT_BUDGET): on its tick with room or with the gate
##    off, at most 3 frames late under pressure.
## Run: Godot --headless --path . --script res://scripts/core/tests/test_main_thread5b_1111.gd

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	_slices()
	await _lamps()
	print("main-thread round 5b tests: %d failed" % fails)
	quit(1 if fails > 0 else 0)

func _slices() -> void:
	var s = (load("res://scripts/world/streamer.gd") as GDScript).new()
	s._tree = null
	s._vel = Vector3(8.0, 0.0, 0.0)   # (the look-ahead pass on every update)
	var cam := Vector3(1, 0, 2)
	# as before: two halves
	s._slice_now = false
	s._update_inner(cam)
	check(s._b_pending and not s._a2_pending and not s._b2_pending, "slicing off: the tree pass and the display in one call, the second half pending")
	s._update_b(cam)
	check(not s._b_pending and not s._b2_pending and s.slices_n == 0, "slicing off: the second half whole")
	# sliced: four parts
	s._slice_now = true
	s._update_inner(cam)
	check(s._a2_pending and not s._b_pending and s._b_cam == cam, "sliced: after the tree pass the display is pending, not yet the second half")
	s._a2_pending = false
	s._update_display(s._b_cam, s._a2_show, Time.get_ticks_usec())
	check(s._b_pending and not s._a2_pending, "sliced: the display, then the second half pending")
	s._update_b(s._b_cam)
	check(not s._b_pending and s._b2_pending, "sliced: the look-ahead pass, then collision / requests / unloads pending")
	s._b2_pending = false
	s._update_b_rest(s._b_cam, Time.get_ticks_usec())
	check(not s._b_pending and not s._b2_pending and not s._a2_pending and s.slices_n == 2, "sliced: the update done in four parts")
	# no look-ahead pass (standing): three parts
	s._vel = Vector3.ZERO
	s._update_inner(cam)
	s._a2_pending = false
	s._update_display(s._b_cam, s._a2_show, Time.get_ticks_usec())
	s._update_b(s._b_cam)
	check(not s._b2_pending and not s._b_pending, "sliced, no look-ahead pass: the second half in one frame")
	# a caller that wants a whole update: what is pending runs first
	s._vel = Vector3(8.0, 0.0, 0.0)
	s._update_inner(cam)
	check(s._a2_pending, "sliced: pending again")
	s._slice_now = false
	s._update_inner(cam)
	check(s._b_pending and not s._a2_pending and not s._b2_pending, "a direct update finishes what was pending and runs whole")
	s.free()

func _lamp_delay(gate: int, budget_us: int) -> int:
	FrameBudget.reset()
	FrameBudget.enabled = true
	FrameBudget.budget_us = budget_us
	var l := TrafficLamps.new()
	l._gate = gate
	l.set_process(false)
	root.add_child(l)
	l._t = 0.5
	var due := -1
	var ran := -1
	for f in 40:
		await process_frame
		FrameBudget.frame_start_at(Time.get_ticks_usec() - 5000, Engine.get_process_frames())   # (the frame is 5 ms old at the ask)
		var was: float = l._t
		l._process(0.1)
		if due < 0 and was - 0.1 <= 0.0:
			due = f
		if due >= 0 and l._t > 0.0:
			ran = f
			break
	l.queue_free()
	FrameBudget.reset()
	FrameBudget.budget_us = 0
	return ran - due

func _lamps() -> void:
	var d_room := await _lamp_delay(1, 0)
	var d_off := await _lamp_delay(0, 1)
	var d_press := await _lamp_delay(1, 1)
	print("     lamps refresh: %d frames late without a budget, %d with the gate off, %d under pressure" % [d_room, d_off, d_press])
	check(d_room == 0, "no budget: the lamps' refresh on its tick")
	check(d_off == 0, "QC_OLD_LIGHT_BUDGET: on its tick under pressure")
	check(d_press >= 1 and d_press <= 3, "under pressure: at most 3 frames late (%d)" % d_press)
