extends SceneTree
## Visibility + headlights round (11-06) (FORMATS "Visibility + headlights round (11-06)"): the player's head lamp spot
## leaves its own vehicle out (VehicleHeadlight.OWN_VEHICLE_LAYER). Each car is drawn at night with its lamp on, from
## the driver's eye (GtaVehicle.driver_eye, three headings, the night references' pitch -6), with the spot paired with
## its own car (QC_OLD_HL_SELF=1's path) and without. The driver's frames must match exactly. A view from outside,
## low at the front corner, is only reported: there the grille and bumper ahead of the lamp do take the spot, which
## also shows the test can see the spot on the car (the player is never outside his own car with its lamp on in VR).
## Needs a real renderer (not --headless): Godot --path . --position -30000,-30000 --resolution 320x180
##   --rendering-method mobile --script res://scripts/tests/test_headlight_own_car.gd
## QC_TEST_ONLY=tailgater,asea limits the cars; QC_TEST_ALL=1 every car of gamedata/vehicles/index.json.

## (loaded at run time: a parse-time reference compiles the game scripts before the autoloads exist)
var VehicleHeadlight: GDScript
const OWN := 1 << 15   ## VehicleHeadlight.OWN_VEHICLE_LAYER
const CARS := ["tailgater", "premier", "buffalo2", "landstalker", "asea", "emperor", "sultan", "blista", "baller",
	"bison", "stanier", "taxi", "police", "ingot", "felon", "infernus", "bus", "mule", "pounder", "speedo", "sandking", "dukes"]
var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

func _diff(a: Image, b: Image) -> int:
	var n := 0
	for y in a.get_height():
		for x in a.get_width():
			if a.get_pixel(x, y) != b.get_pixel(x, y):
				n += 1
	return n

func _frame(vp: SubViewport) -> Image:
	for f in 6:
		await process_frame
	await RenderingServer.frame_post_draw
	return vp.get_texture().get_image()

func _run() -> void:
	if RenderingServer.get_rendering_device() == null:
		print("SKIP: needs the RenderingDevice (run without --headless)")
		quit(0)
		return
	var f := FileAccess.open("res://gamedata/vehicles/index.json", FileAccess.READ)
	if f == null:
		print("SKIP: gamedata/vehicles not exported")
		quit(0)
		return
	VehicleHeadlight = load("res://scripts/vehicles/vehicle_headlight.gd")
	var index: Dictionary = JSON.parse_string(f.get_as_text())
	var cars: Array = CARS.duplicate()
	if OS.get_environment("QC_TEST_ALL") == "1":
		cars = []
		for m in index:
			if str(index[m].get("type", "")) == "VEHICLE_TYPE_CAR":
				cars.append(m)
	if OS.has_environment("QC_TEST_ONLY"):
		cars = Array(OS.get_environment("QC_TEST_ONLY").split(","))
	var vp := SubViewport.new()
	vp.size = Vector2i(320, 240)
	vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	vp.own_world_3d = true
	var we := WorldEnvironment.new()
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.01, 0.01, 0.02)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.04, 0.04, 0.05)
	we.environment = env
	vp.add_child(we)
	var ground := MeshInstance3D.new()
	var pm := PlaneMesh.new()
	pm.size = Vector2(120, 120)
	ground.mesh = pm
	ground.position = Vector3(0, -0.02, 0)
	ground.layers = 1 << 18   # (the spot keeps the map layers out: a vehicle-layer ground shows its beam)
	vp.add_child(ground)
	var cam := Camera3D.new()
	cam.fov = 90.0
	cam.near = 0.05
	cam.far = 300.0
	vp.add_child(cam)
	cam.current = true
	root.add_child(vp)
	var n_cars := 0
	var outside_lit := 0
	for m in cars:
		if not index.has(m):
			continue
		var v = (load("res://scripts/vehicles/gta_vehicle.gd") as GDScript).new()
		vp.add_child(v)
		if not v.spawn(m):
			v.queue_free()
			continue
		v.freeze = true
		var lowest := INF
		for w in v.wheels:
			lowest = minf(lowest, float((w["pos"] as Vector3).y) - float(w["radius"]))
		v.global_position = Vector3(0, -lowest if lowest < INF else 0.0, 0)
		v.lights = true
		# (as GtaVehicle._setup_probe in the game, where the reflection probe or map is on: VEHICLE_LAYER)
		for gi in v.model.find_children("*", "GeometryInstance3D", true, false):
			(gi as GeometryInstance3D).layers = 1 << 18
		var hl = VehicleHeadlight.new()
		hl.player = true
		VehicleHeadlight._own_skip = false
		hl.update(v)
		if hl.spot == null:
			print("  %s: no headlight bones, skipped" % m)
			hl.update(null)
			v.queue_free()
			await process_frame
			continue
		n_cars += 1
		var eye: Transform3D = v.driver_eye()
		var views: Array[Transform3D] = []
		for yaw in [-30.0, 0.0, 30.0]:
			views.append(Transform3D(Basis.from_euler(Vector3(deg_to_rad(-6.0), deg_to_rad(yaw), 0.0)), eye.origin))
		var aabb := AABB()
		for mi in v.model.find_children("*", "MeshInstance3D", true, false):
			var b := (mi as MeshInstance3D).global_transform * (mi as MeshInstance3D).get_aabb()
			aabb = b if aabb.size == Vector3.ZERO else aabb.merge(b)
		var front := Vector3(aabb.position.x - 1.2, aabb.position.y + 0.5, aabb.position.z - 1.6)
		views.append(Transform3D(Basis.looking_at(Vector3(aabb.get_center().x, aabb.position.y + 0.4, aabb.position.z) - front, Vector3.UP), front))
		var old_frames: Array[Image] = []
		for t in views:
			cam.global_transform = t
			old_frames.append(await _frame(vp))
		# the same arm again: the test's own noise (must be 0 for the comparison to mean anything)
		var noise := 0
		for i in 3:
			cam.global_transform = views[i]
			noise += _diff(old_frames[i], await _frame(vp))
		check(noise == 0, "%s: two frames of the old arm identical" % m)
		VehicleHeadlight._own_skip = true
		hl.update(v)
		var own := 0
		for mi in v.model.find_children("*", "GeometryInstance3D", true, false):
			if (mi as GeometryInstance3D).layers == OWN:
				own += 1
		var seat_diff := 0
		var save := OS.get_environment("QC_SAVE_HL_TEST")
		for i in 3:
			cam.global_transform = views[i]
			var img := await _frame(vp)
			seat_diff += _diff(old_frames[i], img)
			if save != "":
				old_frames[i].save_png(save.path_join("%s_%d_old.png" % [m, i]))
				img.save_png(save.path_join("%s_%d_new.png" % [m, i]))
		cam.global_transform = views[3]
		var out_diff := _diff(old_frames[3], await _frame(vp))
		if out_diff > 0:
			outside_lit += 1
		print("  %s: %d meshes on the own layer; driver's eye %d px differ; outside, front corner %d px" % [m, own, seat_diff, out_diff])
		check(own > 0, "%s: its meshes move to the own layer" % m)
		check(seat_diff == 0, "%s: the driver's frames identical with the spot off its own car" % m)
		hl.update(null)
		var back := 0
		for mi in v.model.find_children("*", "GeometryInstance3D", true, false):
			if (mi as GeometryInstance3D).layers == OWN:
				back += 1
		check(back == 0, "%s: the meshes go back to the vehicle layer when the lamp goes" % m)
		v.queue_free()
		await process_frame
	print("  %d cars; the outside view changed on %d (the grille / bumper ahead of the lamp)" % [n_cars, outside_lit])
	check(n_cars > 0, "cars drawn")
	print("test_headlight_own_car: %d fail(s)" % fails)
	quit(1 if fails > 0 else 0)
