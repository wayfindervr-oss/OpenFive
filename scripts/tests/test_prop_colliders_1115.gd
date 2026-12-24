extends SceneTree
## Prop collision (11-15): PropColliders on a synthetic layer (no game data). A pole and a foot-only pole (the props
## layer's: cars break it), a scaled box, a map capsule; a walking capsule (CharacterBody3D, the player's 0.3 x 1.8 m)
## and a car-sized RigidBody driven into them. Headless:
##   Godot --headless --path . --script res://scripts/tests/test_prop_colliders_1115.gd

## (scratch on E:, never user:// on C:; QC_TEST_DIR overrides)
var DIR := OS.get_environment("QC_TEST_DIR") if OS.has_environment("QC_TEST_DIR") else ProjectSettings.globalize_path("res://_tools/tmp/propcol1115/synth")
var fails := 0
var _pc: PropColliders
var _floor: StaticBody3D
var _cam: Camera3D

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _initialize() -> void:
	_run.call_deferred()

static func _f(a: Array) -> PackedByteArray:
	return PackedFloat32Array(a).to_byte_array()

func _layer() -> String:
	var d := DIR
	DirAccess.make_dir_recursive_absolute(d + "/t")
	# archetypes: 0 a pole (capsule r 0.15, 8 m), 1 a 1 m box as a mesh (12 triangles), 2 a ped-only box
	var cube := []
	var c := [Vector3(-0.5, 0, -0.5), Vector3(0.5, 0, -0.5), Vector3(0.5, 0, 0.5), Vector3(-0.5, 0, 0.5),
		Vector3(-0.5, 1, -0.5), Vector3(0.5, 1, -0.5), Vector3(0.5, 1, 0.5), Vector3(-0.5, 1, 0.5)]
	for t in [[0, 1, 2], [0, 2, 3], [4, 6, 5], [4, 7, 6], [0, 4, 5], [0, 5, 1], [1, 5, 6], [1, 6, 2], [2, 6, 7], [2, 7, 3], [3, 7, 4], [3, 4, 0]]:
		for i in t:
			var v: Vector3 = c[i]
			cube.append_array([v.x, v.y, v.z])
	var fa := FileAccess.open(d + "/tris.bin", FileAccess.WRITE)
	fa.store_buffer(_f(cube))
	fa.close()
	var idx := {"version": 1, "tile": 64.0, "archetypes": [
		{"name": "pole", "shapes": [{"kind": "capsule", "xf": [1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 4, 0], "radius": 0.15, "half": 3.85, "m": 3}]},
		{"name": "cube", "shapes": [{"kind": "mesh", "xf": [1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0], "o": 0, "n": 12, "m": 3}]},
		{"name": "pedbox", "shapes": [{"kind": "box", "xf": [1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0.5, 0], "size": [1, 1, 1], "m": 1}]}]}
	var fj := FileAccess.open(d + "/index.json", FileAccess.WRITE)
	fj.store_string(JSON.stringify(idx))
	fj.close()
	# placements (archetype, flags, basis columns, origin) and one map capsule (kind, mask, a, b, r)
	var pl := [
		[0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1, 6, 0, 0],      # pole at x 6
		[0, 1, 1, 0, 0, 0, 1, 0, 0, 0, 1, -6, 0, 0],     # foot-only pole at x -6
		[1, 0, 2, 0, 0, 0, 2, 0, 0, 0, 2, 0, 0, 20],     # the cube at scale 2 at z 20 (2 m wide)
		[2, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, -20]]    # ped-only box at z -20
	var q := [[2, 3, 0, 0.0, 6, 0, 3.0, 6, 0.2]]   # map capsule post at (0, 6): 3 m tall, r 0.2
	var b := PackedByteArray("QPC1".to_ascii_buffer())
	var hdr := PackedByteArray()
	hdr.resize(8)
	hdr.encode_u32(0, pl.size())
	hdr.encode_u32(4, q.size())
	b.append_array(hdr)
	for r in pl:
		b.append_array(_f(r))
	for r in q:
		b.append_array(_f(r))
	var ft := FileAccess.open(d + "/t/0_0.bin", FileAccess.WRITE)
	ft.store_buffer(b)
	ft.close()
	# (the tiles with negative coordinates: the same file content split by origin is not needed, cells hold any origin)
	for k in ["-1_0", "0_-1", "-1_-1"]:
		var f2 := FileAccess.open(d + "/t/%s.bin" % k, FileAccess.WRITE)
		var e := PackedByteArray("QPC1".to_ascii_buffer())
		var z := PackedByteArray()
		z.resize(8)
		e.append_array(z)
		f2.store_buffer(e)
		f2.close()
	return d

func _wait_physics(n: int) -> void:
	for i in n:
		await physics_frame

func _walker(at: Vector3) -> CharacterBody3D:
	var cb := CharacterBody3D.new()
	var cs := CollisionShape3D.new()
	var cap := CapsuleShape3D.new()
	cap.radius = 0.3
	cap.height = 1.8
	cs.shape = cap
	cs.position.y = 0.9
	cb.add_child(cs)
	root.add_child(cb)
	cb.global_position = at
	return cb

## Walks `cb` along `dir` at 1.5 m/s for `s` seconds; returns where it ended.
func _walk(cb: CharacterBody3D, dir: Vector3, s: float) -> Vector3:
	var n := int(s * 60.0)
	for i in n:
		cb.velocity = dir * 1.5 + Vector3.DOWN * 2.0
		cb.move_and_slide()
		await physics_frame
	return cb.global_position

func _car(at: Vector3, vel: Vector3) -> RigidBody3D:
	var rb := RigidBody3D.new()
	rb.mass = 1400.0
	rb.gravity_scale = 1.0
	rb.collision_layer = 1
	rb.collision_mask = 1
	var pm := PhysicsMaterial.new()
	pm.friction = 0.0
	rb.physics_material_override = pm   # (sliding: the floor does not stop it)
	var cs := CollisionShape3D.new()
	var bx := BoxShape3D.new()
	bx.size = Vector3(1.8, 1.2, 4.2)
	cs.shape = bx
	cs.position.y = 0.8
	rb.add_child(cs)
	root.add_child(rb)
	rb.global_position = at
	rb.linear_velocity = vel
	return rb

func _run() -> void:
	# unit: the tile and the shapes
	var d := _layer()
	var cells := PropColliders.parse_tile(FileAccess.get_file_as_bytes(d + "/t/0_0.bin"), 16.0)
	var np := 0
	var nq := 0
	for k in cells:
		np += (cells[k]["p"] as Array).size()
		nq += (cells[k]["q"] as PackedFloat32Array).size() / PropColliders.QROW
	check(np == 4 and nq == 1, "parse_tile: 4 placements, 1 primitive (%d, %d)" % [np, nq])
	var cube_cell: Dictionary = cells.get(Vector2i(0, 1), {})
	check(not cube_cell.is_empty() and ((cube_cell["p"] as Array)[0][3] as Vector2).is_equal_approx(Vector2(2, 2)), "parse_tile: the scale of a scaled placement")
	var cache := {}
	var qq := PackedFloat32Array([2, 3, 0, 0, 6, 0, 3, 6, 0.2])
	var ps := PropColliders.prim_shape(qq, 0, cache)
	check(ps[0] is CapsuleShape3D and is_equal_approx((ps[0] as CapsuleShape3D).height, 3.4) and (ps[1] as Transform3D).origin.is_equal_approx(Vector3(0, 1.5, 6)), "prim_shape: a capsule post (height 3 + 2 r, at its middle)")
	var box := PropColliders.make_shape({"kind": "box", "xf": [1, 0, 0, 0, 1, 0, 0, 0, 1, 1, 0.5, 0], "size": [1, 1, 1], "m": 3}, PackedByteArray(), Vector3(2, 3, 2))
	check((box[0] as BoxShape3D).size.is_equal_approx(Vector3(2, 3, 2)) and (box[1] as Transform3D).origin.is_equal_approx(Vector3(2, 1.5, 0)), "make_shape: a box scaled with its entity")

	# the scene: a floor, the camera at the origin, PropColliders on the synthetic layer
	_floor = StaticBody3D.new()
	var fs := CollisionShape3D.new()
	var fb := BoxShape3D.new()
	fb.size = Vector3(400, 1, 400)
	fs.shape = fb
	fs.position.y = -0.5
	_floor.add_child(fs)
	root.add_child(_floor)
	_cam = Camera3D.new()
	root.add_child(_cam)
	_cam.global_position = Vector3(0, 1.7, 0)
	OS.set_environment("QC_PROPCOL_ROOT", d)
	_pc = PropColliders.new()
	_pc.camera = _cam
	root.add_child(_pc)
	var wait := 0
	while _pc.active_cells() == 0 and wait < 300:
		await physics_frame
		wait += 1
	check(_pc.active_cells() > 0, "cells active near the camera (%d after %d steps)" % [_pc.active_cells(), wait])
	await _wait_physics(10)
	print("stats ", _pc.stats)

	# on foot: the pole, the foot-only pole, the map post, the ped-only box
	var w := _walker(Vector3(0, 0, 0))
	_pc.player = w
	_pc._player_mask()
	check((w.collision_mask & PropColliders.FOOT_LAYER) != 0, "the walker's mask has the foot layer")
	var e: Vector3 = await _walk(w, Vector3.RIGHT, 6.0)
	check(e.x < 6.0 - 0.3, "on foot: the pole blocks (stopped at x %.2f)" % e.x)
	w.global_position = Vector3.ZERO
	e = await _walk(w, Vector3.LEFT, 6.0)
	check(e.x > -6.0 + 0.3, "on foot: the foot-only pole blocks (x %.2f)" % e.x)
	w.global_position = Vector3.ZERO
	e = await _walk(w, Vector3.BACK, 6.0)
	check(e.z < 6.0 - 0.3, "on foot: the map's capsule post blocks (z %.2f)" % e.z)
	# moved by BreakableProps: the foot-only pole goes
	_pc.prop_moved(Vector3(-6, 0, 0), true)
	await _wait_physics(5)
	w.global_position = Vector3.ZERO
	e = await _walk(w, Vector3.LEFT, 6.0)
	check(e.x < -7.0, "on foot: a broken foot-only pole lets the walker through (x %.2f)" % e.x)
	_pc.prop_moved(Vector3(-6, 0, 0), false)
	await _wait_physics(5)
	w.global_position = Vector3.ZERO
	e = await _walk(w, Vector3.LEFT, 6.0)
	check(e.x > -6.0 + 0.3, "on foot: restored, it blocks again (x %.2f)" % e.x)

	# far placements: the cube at z 20 and the ped box at z -20 come in when the camera goes there
	_cam.global_position = Vector3(0, 1.7, 14)
	await _wait_physics(40)
	w.global_position = Vector3(0, 0, 15)
	e = await _walk(w, Vector3.BACK, 4.0)
	check(e.z < 20.0 - 1.0 - 0.25, "on foot: the scaled cube (2 m) blocks at its scaled face (z %.2f)" % e.z)
	_cam.global_position = Vector3(0, 1.7, -14)
	await _wait_physics(40)
	w.global_position = Vector3(0, 0, -15)
	e = await _walk(w, Vector3.FORWARD, 4.0)
	check(e.z > -20.0 + 0.5, "on foot: the ped-only box blocks the walker (z %.2f)" % e.z)
	w.queue_free()

	# cars: the pole stops one, the foot-only pole (the props layer's) does not, the ped-only box does not
	_cam.global_position = Vector3(0, 1.7, 0)
	await _wait_physics(40)
	var car := _car(Vector3(0, 0.2, 0), Vector3(6, 0, 0))
	car.rotation.y = PI * 0.5
	await _wait_physics(150)
	check(car.global_position.x < 6.0 - 0.15 - 2.0 and car.global_position.x > 2.5, "car: the pole stops it (x %.2f)" % car.global_position.x)
	car.queue_free()
	car = _car(Vector3(0, 0.2, 0), Vector3(-6, 0, 0))
	car.rotation.y = PI * 0.5
	await _wait_physics(150)
	check(car.global_position.x < -8.0, "car: the foot-only pole is not in its way (x %.2f)" % car.global_position.x)
	car.queue_free()
	_cam.global_position = Vector3(0, 1.7, -14)
	await _wait_physics(40)
	car = _car(Vector3(0, 0.2, -14), Vector3(0, 0, -6))
	await _wait_physics(150)
	check(car.global_position.z < -22.0, "car: the ped-only box is not in its way (z %.2f)" % car.global_position.z)
	car.queue_free()

	# bounded: the active cells stay within the radius
	var max_cells := 0
	for i in 60:
		_cam.global_position = Vector3(i * 5.0, 1.7, 0)
		await physics_frame
		max_cells = maxi(max_cells, _pc.active_cells())
	check(max_cells <= 40, "active cells stay bounded while moving (max %d)" % max_cells)
	print("stats ", _pc.stats)

	# QC_OLD_PROP_COLLISION=1: nothing
	OS.set_environment("QC_OLD_PROP_COLLISION", "1")
	var old := PropColliders.new()
	root.add_child(old)
	await _wait_physics(30)
	check(old.active_cells() == 0 and not old.is_physics_processing(), "QC_OLD_PROP_COLLISION=1: no colliders")
	OS.set_environment("QC_OLD_PROP_COLLISION", "")
	print("FAILS: %d" % fails)
	quit(1 if fails > 0 else 0)
