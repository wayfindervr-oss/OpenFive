extends SceneTree
## Vehicles and wildlife round (10-31), the user's "helicopter rotors stay still until the helicopter is close overhead"
## (10-30 session, a Frogger). AmbientAirSea moves its aircraft on rails; the rotors turned only within 250 m, and the
## aircraft start 300-1,600 m out. Headless: a frogger on a route mover, the camera 1,200 m and 600 m away (vlow / low
## LOD): the main and tail rotors' bones turn between frames and the blurred disc (_fast) shows, the solid blades
## (_slow) do not; the cost of the far rotor update per frame.
## Run: Godot --headless --path . --script res://scripts/tests/test_rotors_far.gd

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
	if not FileAccess.file_exists("res://gamedata/vehicles/frogger/vehicle.json"):
		print("skip  (frogger not exported)")
		quit(0)
		return
	var AS: GDScript = load("res://scripts/vehicles/ambient_air_sea.gd")
	var air = AS.new()
	air.enabled = false
	root.add_child(air)
	var cam := Camera3D.new()
	root.add_child(cam)
	# (loaded at run time, after the autoloads: a compile-time reference compiles GtaVehicle's chain before the Game
	# autoload exists and its static initialisers are skipped)
	var v = load("res://scripts/vehicles/gta_vehicle.gd").new()
	air.add_child(v)
	check(v.spawn("frogger"), "frogger loads")
	v.freeze_mode = RigidBody3D.FREEZE_MODE_KINEMATIC
	v.freeze = true
	v.set_physics_process(false)
	v.set_process(false)
	await process_frame
	air._graphs = [{"nodes": PackedVector3Array([Vector3(0, 300, 0)]), "point": PackedInt32Array([0]), "out": [[]]}]   # (a one-node route: the mover flies on straight)
	var mv = AS.Mover.new()
	mv.car = v
	mv.model = "frogger"
	mv.air = true
	mv.to = -1
	mv.ended = true
	mv.v = 30.0
	mv.speed = 30.0
	mv.pos = Vector3(0, 300, 0)
	var m = v.model
	var sk: Skeleton3D = m.skeleton
	for far: float in [1200.0, 600.0]:
		var cp: Vector3 = mv.pos + Vector3(far, 0, 0)
		cam.global_position = cp
		air._move(mv, 1.0 / 30.0, cp)
		var bi := sk.find_bone("rotor_main_fast")
		var ti := sk.find_bone("rotor_rear_fast")
		var q0 := sk.get_bone_pose_rotation(bi)
		var t0 := sk.get_bone_pose_rotation(ti)
		var us := Time.get_ticks_usec()
		for k in 3:
			air._move(mv, 1.0 / 30.0, mv.pos + Vector3(far, 0, 0))
		us = Time.get_ticks_usec() - us
		var q1 := sk.get_bone_pose_rotation(bi)
		var t1 := sk.get_bone_pose_rotation(ti)
		check(q0.angle_to(q1) > 0.5, "%.0f m (%s): the main rotor turns between frames (%.2f rad in 3 frames)" % [far, m.lod, q0.angle_to(q1)])
		check(t0.angle_to(t1) > 0.5, "%.0f m: the tail rotor turns (%.2f rad)" % [far, t0.angle_to(t1)])
		check(sk.get_bone_pose_scale(bi).x > 0.5 and sk.get_bone_pose_scale(sk.find_bone("rotor_main_slow")).x < 0.01,
			"%.0f m: the blurred disc shows, the still blades do not" % far)
		print("     %.0f m: %.3f ms a mover step with its rotors" % [far, us / 3000.0])
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)
