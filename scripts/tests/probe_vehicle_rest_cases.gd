extends RefCounted
## See probe_vehicle_rest.gd.

const DEFAULT := "bus,emperor,pounder,tailgater,taxi,asea,police3,mule,sandking,bagger,bati,blazer,phantom,dominator,huntley,regina,rhino,ruffian,buzzard,duster,lazer,caddy"

func run(t: SceneTree) -> void:
	var models := DEFAULT
	var slope := 0.0
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--models="):
			models = a.trim_prefix("--models=")
		elif a.begins_with("--slope="):
			slope = float(a.trim_prefix("--slope="))
	var f := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var bx := BoxShape3D.new()
	bx.size = Vector3(1000, 2, 200)
	cs.shape = bx
	f.add_child(cs)
	f.rotation.x = deg_to_rad(slope)
	f.position = -f.basis.y
	t.root.add_child(f)
	var cars: Array = []
	var x := -200.0
	for m in models.split(","):
		if not GtaVehicleModel.exists(m):
			continue
		var v := GtaVehicle.new()
		t.root.add_child(v)
		v.spawn(m)
		v.global_transform = Transform3D(f.basis, Vector3(x, 1.0, 0))
		v.handbrake = true
		cars.append(v)
		x += 18.0
	var at := {}
	for i in 15 * Engine.physics_ticks_per_second:
		await t.physics_frame
		for v in cars:
			if v.resting and not at.has(v):
				at[v] = i
	for v in cars:
		print("%s %-10s %s v %.4f w %.4f up %.3f contacts %d rotor %.2f thr %.2f water %.1f" % ["rest" if v.resting else "AWAKE", v.model_name,
			("after %.1f s" % (float(at[v]) / Engine.physics_ticks_per_second)) if at.has(v) else "never", v.linear_velocity.length(), v.angular_velocity.length(),
			v.global_basis.y.y, v.wheels.filter(func(w: Dictionary) -> bool: return w["contact"]).size(), v.rotor_spin, v.throttle, v.water_t])
	for v in cars:
		v.free()
	f.free()
