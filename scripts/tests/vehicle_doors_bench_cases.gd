extends Node
## Doors round 11-30: the main thread's cost of the door physics (VehicleDoors), headless on a flat floor.
##  1. "closed": CARS tailgaters driving at ~12 m/s with every door shut (the traffic's case) for SEG_S: the mean and
##     p95 frame time (one physics tick a frame at --fixed-fps 72). Run once with QC_OLD_DOORS=1 and once without:
##     the two should match (a shut door costs nothing: no node, no per-tick work).
##  2. "open" (doors on only): OPEN_PARKED parked cars with both front doors left open (asleep after SLEEP_S) and
##     OPEN_DRIVING cars driving off with their driver's door open: VehicleDoors' own time per door per tick, awake
##     and asleep.
## Run: Godot --headless --path . --fixed-fps 72 --script res://scripts/tests/bench_vehicle_doors.gd
## Prints [bench] lines.

## The bench's body: bench_vehicle_doors.gd loads this at run time, after the autoloads.
const VehicleDoorsScript := preload("res://scripts/vehicles/vehicle_doors.gd")
const VT := preload("res://scripts/vehicles/vehicle_telemetry.gd")
const CARS := 16
const SEG_S := 10.0
const OPEN_PARKED := 6
const OPEN_DRIVING := 2

func _frames(n: int) -> void:
	for i in n:
		await get_tree().physics_frame

func run() -> void:
	if not FileAccess.file_exists("res://gamedata/vehicles/tailgater/vehicle.json"):
		print("skip  (gamedata vehicles not exported)")
		return
	var mode := "new" if VehicleDoorsScript.enabled else "old (QC_OLD_DOORS=1)"
	var floor_body := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(2000, 1, 4000)
	cs.shape = box
	cs.position = Vector3(0, -0.5, -1500)
	floor_body.add_child(cs)
	get_tree().root.add_child(floor_body)
	var cars: Array[GtaVehicle] = []
	for i in CARS:
		var c := GtaVehicle.new()
		get_tree().root.add_child(c)
		c.spawn("tailgater")
		await VT.place(get_tree(), c, Vector3(-60.0 + 8.0 * i, 0, 0), 0.2)
		c.engine_on = true
		cars.append(c)
	await _frames(72)
	var drive := func() -> void:
		for c in cars:
			if is_instance_valid(c):
				VT.hold_speed(c, 12.0)
				c.steer = VT.heading_hold(c, Vector3.FORWARD)
	var r := await _segment(drive, SEG_S)
	print("[bench] %s closed: %d cars driving, frame mean %.3f ms, p95 %.3f ms over %d frames; doors nodes %d" % [mode, CARS,
		r["mean"], r["p95"], r["n"], _door_nodes(cars)])
	# the same process, the door physics off / on in turns (VehicleDoors.enabled: what set_door consults), so the PC's
	# own swings do not land on one side only
	var keep: bool = VehicleDoorsScript.enabled
	var sums := {false: [], true: []}
	for k in 6:
		var on := k % 2 == 1
		VehicleDoorsScript.enabled = on
		var rk := await _segment(drive, 3.0)
		(sums[on] as Array).append(rk["mean"])
	VehicleDoorsScript.enabled = keep
	print("[bench] closed, alternating 3 s segments: doors off %s ms, doors on %s ms (frame means)" % [
		", ".join((sums[false] as Array).map(func(x): return "%.2f" % x)), ", ".join((sums[true] as Array).map(func(x): return "%.2f" % x))])
	if not VehicleDoorsScript.enabled:
		return
	# open doors: parked cars with both front doors open, and cars driving off with the driver's door open
	var parked: Array[GtaVehicle] = []
	for i in OPEN_PARKED:
		var c := GtaVehicle.new()
		get_tree().root.add_child(c)
		c.spawn("tailgater")
		await VT.place(get_tree(), c, Vector3(-60.0 + 8.0 * i, 0, 60), 0.2)
		c.handbrake = true
		parked.append(c)
	for c in parked:
		c.model.set_door("door_dside_f", 1.0)
		c.model.set_door("door_pside_f", 0.8)
	var driving: Array[GtaVehicle] = []
	for i in OPEN_DRIVING:
		var c := GtaVehicle.new()
		get_tree().root.add_child(c)
		c.spawn("tailgater")
		await VT.place(get_tree(), c, Vector3(-60.0 + 8.0 * i, 0, 120), 0.2)
		c.engine_on = true
		driving.append(c)
	await get_tree().process_frame
	for c in driving:
		c.model.set_door("door_dside_f", 1.0)
	await _frames(3)
	var all: Array[GtaVehicle] = []
	all.append_array(parked)
	all.append_array(driving)
	for c in all:
		var n: Node = VehicleDoorsScript.of(c)
		if n:
			n.set("usec", 0)
			n.set("ticks", 0)
	var drive2 := func() -> void:
		drive.call()
		for c in driving:
			c.throttle = 0.6
			c.steer = VT.heading_hold(c, Vector3.FORWARD)
	# the first second: every door awake (the parked ones settle, the driving ones swing shut)
	var r1 := await _segment(drive2, 1.0)
	var awake := _door_cost(all)
	for c in all:
		var n: Node = VehicleDoorsScript.of(c)
		if n:
			n.set("usec", 0)
			n.set("ticks", 0)
	var r2 := await _segment(drive2, 4.0)
	var later := _door_cost(all)
	print("[bench] open, first 1 s: %d open doors (%d parked cars x 2, %d driving x 1): VehicleDoors %.1f us a tick in all, %.1f us a door; frame mean %.3f ms" % [
		awake["doors"], OPEN_PARKED, OPEN_DRIVING, awake["per_tick"], awake["per_door"], r1["mean"]])
	print("[bench] open, next 4 s: %d doors still open (parked asleep), VehicleDoors %.1f us a tick in all, %.1f us a door; frame mean %.3f ms" % [
		later["doors"], later["per_tick"], later["per_door"], r2["mean"]])
	var shut := 0
	for c in driving:
		shut += 0 if VehicleDoorsScript.is_open(c, "door_dside_f") else 1
	print("[bench] the driving cars' doors shut: %d of %d" % [shut, OPEN_DRIVING])
	return

func _door_nodes(cars: Array[GtaVehicle]) -> int:
	var n := 0
	for c in cars:
		n += 1 if VehicleDoorsScript.of(c) != null else 0
	return n

func _door_cost(cars: Array[GtaVehicle]) -> Dictionary:
	var us := 0
	var ticks := 0
	var doors := 0
	for c in cars:
		var n: Node = VehicleDoorsScript.of(c)
		if n == null:
			continue
		us += int(n.get("usec"))
		ticks = maxi(ticks, int(n.get("ticks")))
		for b in VehicleDoorsScript.SIDE_DOORS:
			doors += 1 if VehicleDoorsScript.is_open(c, b) else 0
	var per_tick := float(us) / float(maxi(ticks, 1))
	return {"per_tick": per_tick, "per_door": per_tick / float(maxi(doors, 1)), "doors": doors}

func _segment(inputs: Callable, sim_s: float) -> Dictionary:
	var n := int(sim_s * 72.0)
	var times: Array[float] = []
	var t_last := Time.get_ticks_usec()
	for i in n:
		inputs.call()
		await get_tree().process_frame
		var now := Time.get_ticks_usec()
		times.append((now - t_last) / 1000.0)
		t_last = now
	var s := 0.0
	for t in times:
		s += t
	var sorted := times.duplicate()
	sorted.sort()
	return {"mean": s / float(maxi(times.size(), 1)), "p95": sorted[int(sorted.size() * 0.95)] if not sorted.is_empty() else 0.0, "n": times.size()}
