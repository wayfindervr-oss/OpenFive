extends SceneTree
## Probe (vehicles round): a plane's ground run, every second: airspeed, forward airspeed, lift, wheel contacts,
## pitch. Run: Godot --headless --path . --script res://scripts/tests/probe_plane_run.gd -- <model>

func _init() -> void:
	var m := "mammatus"
	for a in OS.get_cmdline_user_args():
		m = a
	var floor_body := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(2000, 1, 8000)
	cs.shape = box
	cs.position.y = -0.5
	floor_body.add_child(cs)
	root.add_child(floor_body)
	var v := GtaVehicle.new()
	root.add_child(v)
	v.spawn(m)
	v.position = Vector3(0, 2.0, 3800)
	v.rider = true
	for i in 72 * 5:
		await physics_frame
	v.throttle = 1.0
	for s in 30:
		for i in 72:
			await physics_frame
		var lv := v.global_basis.inverse() * v.linear_velocity
		var contacts := v.wheels.filter(func(w): return w["contact"]).size()
		print("%s t %d: speed %.1f, vf %.1f, up %.2f, y %.2f, pitch %.1f deg, contacts %d/%d, brake %.2f hb %s spin %.2f" % [m, s + 1,
			v.speed, -lv.z, lv.y, v.global_position.y, rad_to_deg(asin(clampf(-v.global_basis.z.y, -1, 1))), contacts, v.wheels.size(), v.brake, v.handbrake, v.rotor_spin])
	quit(0)
