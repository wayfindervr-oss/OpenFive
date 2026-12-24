extends SceneTree
## Water round 10-27 (PlayerSwim, the floor guard's below-world rule, cars in the water). Synthetic world: a sea
## (surface 0 m for x > 0, from a stub "QuestWorld" node's water_height_at) over a flat seabed at -12 m, a beach ramp
## rising out of it at x 60..120, a quay (a 0.6 m ledge over the surface) at x < -40 by the deep water... Checks:
##   * a rig put on the seabed is taken by the swim (under water), drifts up with no input and surfaces; held under,
##     its air runs out over max_air_s() and it drowns (PlayerHealth damage);
##   * at the surface it is held with the eyes EYE_ABOVE_SURFACE over the water and swims at the game's speeds;
##   * the jump input dives (under water), a fall from 10 m into the sea is braked and comes up, never through the
##     seabed;
##   * swimming up the beach stands the rig up (on foot again);
##   * GfxRadar-like air: whole percents, -1 when full (the bar hidden);
##   * a car (when exported) driven into the sea floats, then sinks, and its engine drowns.
## Run: Godot --headless --path . --script res://scripts/tests/test_swim.gd

class Rig extends CharacterBody3D:
	var head: Node3D
	var body = null
	var climbing := false
	var airborne := false
	var swim := PlayerSwim.new()

class Water extends Node3D:
	func water_height_at(at: Vector3) -> float:
		return 0.0 if at.x > -40.0 else NAN

class Radar extends Node:
	var air := -1.0

## QuestWorld with its world building left out: the floor guard's below-world rule alone.
class GuardWorld extends "res://scripts/world/quest_world.gd":
	func _ready() -> void:
		pass
	func _physics_process(_d: float) -> void:
		pass
	func _process(_d: float) -> void:
		pass

class StubStreamer extends Node3D:
	var root := "user://swim_test"
	var cells := {}   # Vector2i -> true: squares with collision
	func has_collision_cell(p: Vector3) -> bool:
		return cells.has(Vector2i(floori(p.x / 64.0), floori(-p.z / 64.0)))

var fails := 0
const DT := 1.0 / 72.0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

func _box(at: Vector3, size: Vector3, rot := Basis()) -> void:
	var b := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var bs := BoxShape3D.new()
	bs.size = size
	cs.shape = bs
	b.add_child(cs)
	root.add_child(b)
	b.global_transform = Transform3D(rot, at)

func _rig(at: Vector3) -> Rig:
	var r := Rig.new()
	var shape := CollisionShape3D.new()
	var cap := CapsuleShape3D.new()
	cap.radius = 0.3
	cap.height = 1.8
	shape.shape = cap
	shape.position.y = 0.9
	r.add_child(shape)
	var cam := Node3D.new()
	cam.position.y = 1.65
	r.add_child(cam)
	r.head = cam
	root.add_child(r)
	r.global_position = at
	return r

## Physics steps of the rig: the swim first, else Player's fall (gravity) and move.
func _steps(r: Rig, n: int, input := Vector2.ZERO, sprint := false) -> void:
	for i in n:
		if not r.swim.step(r, DT, input, sprint):
			if not r.is_on_floor():
				r.velocity.y -= 9.8 * DT
			else:
				r.velocity.y = 0.0
			r.velocity.x = -r.head.global_basis.z.x * input.y * -3.2
			r.velocity.z = -r.head.global_basis.z.z * input.y * -3.2
			r.move_and_slide()
		await physics_frame

func _run() -> void:
	var water := Water.new()
	water.name = "QuestWorld"
	root.add_child(water)
	var health := PlayerHealth.new()
	root.add_child(health)
	var radar := Radar.new()
	radar.add_to_group(GfxRadar.GROUP)
	root.add_child(radar)
	_box(Vector3(0, -12.5, 0), Vector3(400, 1, 400))                        # the seabed at -12 m
	# the beach: a 1:6 ramp from -12 m at x 60 up to +6 m at x ~170 (facing -x)
	var ang := atan(1.0 / 6.0)
	_box(Vector3(115, -3.0, 0), Vector3(120, 1, 40), Basis(Vector3(0, 0, 1), ang))
	await physics_frame

	# -- on the seabed: under, drifts up, surfaces --------------------------------------------------------------------
	var r := _rig(Vector3(20, -11.9, 0))
	await _steps(r, 2)
	check(r.swim.state == PlayerSwim.State.UNDER, "a rig on the seabed 12 m down is under water (%s)" % PlayerSwim.State.keys()[r.swim.state])
	r.swim.lung_stat = 100.0   # (50 s of air: it comes up before drowning)
	var t := 0.0
	while r.swim.state == PlayerSwim.State.UNDER and t < 60.0:
		await _steps(r, 36)
		t += 0.5
	check(r.swim.state == PlayerSwim.State.SURFACE, "with no input it drifts up and surfaces (%.1f s)" % t)
	check(absf(t - (12.0 - 1.53) / PlayerSwim.IDLE_RISE) < 6.0, "at about IDLE_RISE (%.1f s for 10.5 m)" % t)
	check(r.swim.air < 1.0 and r.swim.air > 0.0, "air spent under water (%.2f)" % r.swim.air)
	await _steps(r, 72 * 2)
	var eye := r.global_position.y + PlayerSwim.EYE_HEIGHT
	check(absf(eye - PlayerSwim.EYE_ABOVE_SURFACE) < 0.05, "at the surface the eyes are %.2f m over the water (%.3f)" % [PlayerSwim.EYE_ABOVE_SURFACE, eye])
	await _steps(r, 72 * 4)
	check(r.swim.air >= 0.99 and radar.air == -1.0, "the air refills at the surface and the bar hides (%.2f, bar %.0f)" % [r.swim.air, radar.air])

	# -- surface speeds ---------------------------------------------------------------------------------------------
	r.global_position = Vector3(20, r.global_position.y, 0)
	r.head.rotation = Vector3.ZERO   # facing -z
	await _steps(r, 72)
	var z0 := r.global_position.z
	await _steps(r, 72 * 2, Vector2(0, -1))
	var v_run := (z0 - r.global_position.z) / 2.0
	check(absf(v_run - r.swim.speed("run")) < 0.35, "full stick swims at the run speed (%.2f m/s, clip %.2f)" % [v_run, r.swim.speed("run")])
	z0 = r.global_position.z
	await _steps(r, 72 * 2, Vector2(0, -1), true)
	var v_spr := (z0 - r.global_position.z) / 2.0
	check(v_spr > v_run + 0.5, "sprint swims faster (%.2f m/s, clip %.2f)" % [v_spr, r.swim.speed("sprint")])
	print("  speeds: walk %.2f run %.2f sprint %.2f glide %.2f dive %.2f dive sprint %.2f m/s" % [r.swim.speed("walk"),
		r.swim.speed("run"), r.swim.speed("sprint"), r.swim.speed("glide"), r.swim.speed("dive"), r.swim.speed("dive_sprint")])

	# -- dive, look down, the seabed holds ---------------------------------------------------------------------------
	r.global_position = Vector3(20, r.global_position.y, 0)
	r.swim.dive_queued = true
	await _steps(r, 2)
	check(r.swim.state == PlayerSwim.State.UNDER, "the jump input dives")
	r.head.rotation = Vector3(-PI / 3.0, 0, 0)   # looking 60 deg down
	await _steps(r, 72 * 8, Vector2(0, -1))
	check(r.global_position.y > -12.05 and r.global_position.y < -9.0, "swimming down along the view reaches the seabed, not through it (%.2f)" % r.global_position.y)

	# -- held under: the air runs out, it drowns ---------------------------------------------------------------------
	r.swim.lung_stat = 0.0
	r.swim.air = 1.0
	health.health = PlayerHealth.MAX
	for i in 72 * 12:
		r.swim._breathe(r, DT, true)
	check(r.swim.air == 0.0 and r.swim.drowned_s > 1.5, "out of air after max_air_s (%.0f s at stat 0)" % r.swim.max_air_s())
	check(health.health < PlayerHealth.MAX - 20.0, "drowning costs health (%.0f)" % health.health)
	check(radar.air == 0.0, "the bar at 0 %%")
	health.health = PlayerHealth.MAX
	r.swim.air = 1.0
	r.queue_free()
	await physics_frame

	# -- a 10 m fall into the sea ------------------------------------------------------------------------------------
	var f := _rig(Vector3(30, 10.0, 0))
	var lowest := 99.0
	var came_up := false
	for i in 72 * 20:
		await _steps(f, 1)
		lowest = minf(lowest, f.global_position.y)
		if f.swim.state == PlayerSwim.State.SURFACE:
			came_up = true
			break
	check(f.swim.active() and came_up, "a fall into the sea comes up to the surface")
	check(lowest > -6.0 and lowest < -1.6, "the water brakes the fall (lowest feet %.2f m)" % lowest)
	f.queue_free()
	await physics_frame

	# -- out on the beach --------------------------------------------------------------------------------------------
	var b := _rig(Vector3(40, -1.53, 0))
	b.head.rotation = Vector3(0, -PI / 2.0, 0)   # facing +x, up the beach
	await _steps(b, 4)
	check(b.swim.state == PlayerSwim.State.SURFACE, "deep water off the beach: swimming")
	var tb := 0.0
	while b.swim.active() and tb < 30.0:
		await _steps(b, 36, Vector2(0, -1))
		tb += 0.5
	check(not b.swim.active(), "swimming up the beach stands the rig up (%.1f s, at x %.1f y %.2f)" % [tb, b.global_position.x, b.global_position.y])
	b.queue_free()
	await physics_frame

	await _under_floor()
	await _guard()
	await _car()
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)

## A diver under a one-sided floor (the underside of a sea-floor trimesh, as with a pack missing a square's floor):
## out on top of it, not pressed under it until drowned.
func _under_floor() -> void:
	var b := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var sh := ConcavePolygonShape3D.new()
	sh.backface_collision = true
	sh.set_faces(PackedVector3Array([Vector3(200, -3, -30), Vector3(260, -3, -30), Vector3(200, -3, 30),
		Vector3(260, -3, -30), Vector3(260, -3, 30), Vector3(200, -3, 30)]))   # facing up (counter-clockwise from above)
	cs.shape = sh
	b.add_child(cs)
	root.add_child(b)
	await physics_frame
	var r := _rig(Vector3(230, -9.0, 0))
	r.swim.lung_stat = 100.0
	await _steps(r, 72 * 20)
	check(r.global_position.y > -3.1, "a diver rising under a one-sided floor ends on top of it (%.2f)" % r.global_position.y)
	r.queue_free()
	b.queue_free()
	await physics_frame

## The floor guard's below-world rule (QuestWorld._below_world / _recover_below_world): the 10-26 session's fall.
func _guard() -> void:
	DirAccess.make_dir_recursive_absolute("user://swim_test")
	var f := FileAccess.open("user://swim_test/water_quads.json", FileAccess.WRITE)
	f.store_string(JSON.stringify([[0.0, 1000.0, -500.0, 500.0, 0.0]]))   # GTA x 0..1000: the sea at 0 m
	f.close()
	var qw := GuardWorld.new()
	var st := StubStreamer.new()
	qw.streamer = st
	qw.add_child(st)
	root.add_child(qw)
	var rig := _rig(Vector3(-300, 40.0, 0))
	qw.player = rig
	qw._last_good = Vector3(-300, 40.0, 0)
	check(not qw._below_world(Vector3(-300, 39.0, 0)), "standing where it stood: not below the world")
	check(qw._below_world(Vector3(-300, -20.0, 0)), "60 m under its last spot over a square with no collision at all: below the world")
	st.cells[Vector2i(-5, 0)] = true
	check(not qw._below_world(Vector3(-300, -20.0, 0)), "... but not over a square with collision (a drop, a cliff: it lands)")
	check(not qw._below_world(Vector3(300, -150.0, 0)), "a diver 150 m down in the sea: not below the world")
	check(qw._below_world(Vector3(300, -520.0, 0)), "520 m down in the sea: below every sea floor")
	qw._recover_below_world(Vector3(300, -520.0, 0))
	check(absf(rig.global_position.y - (PlayerSwim.EYE_ABOVE_SURFACE - PlayerSwim.EYE_HEIGHT)) < 0.01 and rig.global_position.x == 300.0,
		"put back on the water's surface above it, swimming (%s)" % rig.global_position)
	check(qw._below_world(Vector3(-300, -600.0, 0)), "under -500 m anywhere: below the world")
	rig.queue_free()
	qw.queue_free()
	await physics_frame

## A car pushed into the sea: floats at first, sinks, its engine drowns (skipped without gamedata/vehicles).
func _car() -> void:
	if not FileAccess.file_exists("res://gamedata/vehicles/index.json") or not GtaVehicleModel.exists("blista"):
		print("skip  car in the water (gamedata/vehicles not exported)")
		return
	var car := GtaVehicle.new()
	root.add_child(car)
	if not car.spawn("blista"):
		check(false, "blista loads")
		return
	car.position = Vector3(20.0, 0.5, 40.0)
	car.wait_for_ground = false   # (dropped onto the water, not snapped to the seabed under it)
	car.freeze = false
	car.engine_on = true
	var y1 := 0.0
	for i in 72 * 2:
		await physics_frame
	y1 = car.global_position.y
	for i in 72 * 10:
		await physics_frame
	var y2 := car.global_position.y
	check(y1 > -2.5, "a car in the water floats at first (%.2f m after 2 s)" % y1)
	check(y2 < y1 - 3.0, "then sinks (%.2f m after 12 s)" % y2)
	check(car.drowned and not car.engine_running(), "its engine drowned")
	car.queue_free()
