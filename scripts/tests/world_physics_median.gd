extends Node
## Playtest regression (2026-10-22, release 830d06d): driving the freeway beside the centre divider, every median
## lamppost the car passed "broke" and dented the car (12 m/s at the same corner every ~3 s, engine health to 0).
## The cause: BreakableProps tested the whole prop's box, and a median lamp's 5 m arms (prop_streetlight_03c/03d)
## made that box cover the lane beside the pole. With the real props layer (res://gamedata/quest/layers/props) and
## the playtest's own stretch of freeway: a car at 30 m/s passing each median lamp under its arms, both sides, takes
## no hit and breaks nothing; driven straight at a pole it still breaks it. Skips without the exported layer.
## Case `median` of test_world_physics.gd (QC_TEST_ONLY=median).

var cases: Node
var fails := 0
const ROOT := "res://gamedata/quest/layers/props"
const LAMPS := ["prop_streetlight_03c", "prop_streetlight_03d"]
## the playtest's freeway (Godot x / z: GTA x, -GTA y), from the session's perf CSV (t 326 .. 353 s)
const SPOTS := [Vector3(950, 79, -227), Vector3(1064, 84, -348), Vector3(1178, 82, -461)]
const V := 30.0
const PER_SPOT := 2

func check(cond: bool, what: String) -> void:
	cases.check(cond, what)
	if not cond:
		fails += 1

func run(c: Node) -> int:
	cases = c
	var car_model: String = c.call("_car_model")
	if car_model.is_empty() or not FileAccess.file_exists(ROOT + "/index.json"):
		print("skip  median (no vehicle or props layer exported)")
		return 0
	var bp := BreakableProps.new()
	bp.root = ROOT
	var cam: Camera3D = c.get("cam")
	bp.camera = cam
	add_child(bp)
	var car := GtaVehicle.new()
	add_child(car)
	car.spawn(car_model)
	car.wait_for_ground = false
	var drv := Driver.new()
	drv.car = car
	add_child(drv)
	var passes := 0
	var lamps_seen := 0
	var hits_total := 0
	var last_lamp: Array = []
	for spot in SPOTS:
		cam.global_position = spot
		car.global_position = spot + Vector3(0, 40, 0)
		var lamps: Array = await _lamps_near(bp, spot)
		for lp in lamps.slice(0, PER_SPOT):
			lamps_seen += 1
			last_lamp = lp
			var xf: Transform3D = lp[0]
			for off in [1.7, 2.6, 4.0, -1.7, -2.6, -4.0]:
				var b0 := int(bp.stats["breaks"]) + int(bp.stats["knocks"])
				var h0 := car.body_health
				await _pass(drv, car, cam, xf, off)
				passes += 1
				var nb := int(bp.stats["breaks"]) + int(bp.stats["knocks"]) - b0
				var dh := h0 - car.body_health
				if nb > 0 or dh > 0.5:
					hits_total += 1
					print("     median: %s at %s, %.1f m beside the pole: %d broken, body -%.0f" % [lp[1], xf.origin, off, nb, dh])
	print("     median: %d lamps (%s), %d passes at %.0f m/s beside the poles under the arms, %d with a hit" % [lamps_seen, "/".join(LAMPS), passes, V, hits_total])
	check(lamps_seen > 0, "median: the playtest's freeway has median lamps in the props layer (%d)" % lamps_seen)
	check(hits_total == 0, "median: a car passing a median lamp under its arms takes no phantom hit (%d of %d passes)" % [hits_total, passes])
	# and straight at the pole it still breaks
	if not last_lamp.is_empty():
		var b0 := int(bp.stats["breaks"]) + int(bp.stats["knocks"])
		await _pass(drv, car, cam, last_lamp[0], 0.0)
		var nb := int(bp.stats["breaks"]) + int(bp.stats["knocks"]) - b0
		check(nb > 0, "median: driven straight at the pole at %.0f m/s it breaks (%d)" % [V, nb])
	drv.queue_free()
	car.queue_free()
	bp.queue_free()
	return fails

## The median lamps within 120 m of `spot`: [[placement transform, name]] nearest first.
func _lamps_near(bp: BreakableProps, spot: Vector3) -> Array:
	var tsz := 128.0
	var want := Vector2i(int(floor(spot.x / tsz)), int(floor(spot.z / tsz)))
	for i in 900:
		await get_tree().process_frame
		if bp._tiles.has(want) and bp._tile_tasks.is_empty():
			break
		OS.delay_msec(5)
	var out: Array = []
	for k in bp._tiles:
		var rows: PackedFloat32Array = bp._tiles[k]["rows"]
		for i in rows.size() / 13:
			var o := i * 13
			var a := int(rows[o])
			if a >= bp._names.size() or not LAMPS.has(bp._names[a]):
				continue
			var p := Vector3(rows[o + 10], rows[o + 11], rows[o + 12])
			if p.distance_to(spot) > 120.0:
				continue
			var xf := Transform3D(Vector3(rows[o + 1], rows[o + 2], rows[o + 3]), Vector3(rows[o + 4], rows[o + 5], rows[o + 6]),
				Vector3(rows[o + 7], rows[o + 8], rows[o + 9]), p).orthonormalized()
			out.append([xf, bp._names[a], p.distance_to(spot)])
	out.sort_custom(func(x, y): return x[2] < y[2])
	return out

## One pass: the car along the lamp's road (its fragment x axis: the arms reach along z) at V, `off` m beside the
## pole (along the arms), from 25 m before to 15 m past.
func _pass(drv: Driver, car: GtaVehicle, cam: Camera3D, lamp: Transform3D, off: float) -> void:
	var dir := lamp.basis.x
	dir.y = 0.0
	dir = dir.normalized()
	var side := lamp.basis.z
	side.y = 0.0
	side = side.normalized()
	var base := lamp.origin + side * off + Vector3.UP * (0.05 - car.hull_min.y)
	drv.start = base - dir * 25.0
	drv.dir = dir
	drv.v = V
	drv.t = 0.0
	drv.active = true
	cam.global_position = lamp.origin + Vector3.UP * 2.0
	for i in int(40.0 / V * 72.0) + 2:
		await get_tree().physics_frame
	drv.active = false
	# (apart from the last pass: a gap so the props node's car history restarts)
	car.global_position = lamp.origin + Vector3(0, 60, 0)
	for i in 3:
		await get_tree().physics_frame

## Drives the car kinematically (the props node reads its motion from its positions): along `dir` at `v` from `start`.
class Driver extends Node:
	var car: GtaVehicle
	var start := Vector3.ZERO
	var dir := Vector3.FORWARD
	var v := 30.0
	var t := 0.0
	var active := false
	func _ready() -> void:
		process_physics_priority = -20
	func _physics_process(dt: float) -> void:
		if not active or not is_instance_valid(car):
			return
		t += dt
		car.global_transform = Transform3D(Basis.looking_at(dir, Vector3.UP), start + dir * v * t)
		car.linear_velocity = dir * v
		car.angular_velocity = Vector3.ZERO
