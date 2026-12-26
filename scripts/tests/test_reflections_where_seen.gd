extends SceneTree
## Cheaper reflections (12-25) (FORMATS "Cheaper reflections (12-25)"), on an engine with patch 0038:
##  (1) reflections are read only where they reach the pixel: every car drawn from the driver's eye (three headings) and
##      from outside (two views), the stock path (the probe's mark: a disabled ambient's colour at 1) against the new one:
##      no pixel may differ. (On an engine without the patch both are the stock path: said, and not a pass.)
##  (2) GtaVehicleModel.seat_glass: from the seat the windows' reflection goes, and back out every pixel is as before; a car
##      dented, repainted or refreshed while seated too.
## A room of coloured boxes under a bright sky stands round the car, so the probe and the sky's radiance both hold a picture.
## Godot(qc32e) --path . --position -30000,-30000 --resolution 320x180 --rendering-method mobile
##   --script res://scripts/tests/test_reflections_where_seen.gd    [QC_TEST_ONLY=tailgater,..] [QC_SAVE=<folder>] [QC_SIZE=640]

const CARS := ["tailgater", "buffalo2", "landstalker", "emperor", "infernus", "bus", "police", "dukes", "bati", "maverick"]
var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

## [pixels that differ, the largest channel difference in levels]
func _diff(a: Image, b: Image) -> Array:
	var da := a.get_data()
	var db := b.get_data()
	if da == db:
		return [0, 0]
	var n := 0
	var top := 0
	var bpp := da.size() / (a.get_width() * a.get_height())
	for i in range(0, da.size(), bpp):
		var m := 0
		for c in 3:
			m = maxi(m, absi(da[i + c] - db[i + c]))
		if m > 0:
			n += 1
			top = maxi(top, m)
	return [n, top]

## the reflection values of every glass surface, all LODs
func _glass_values(model: Node) -> Dictionary:
	var out := {}
	for e: Array in model._glass_surfaces():
		var mat: ShaderMaterial = e[0]
		var k := "%s#%d" % [e[1], out.size()]
		if String(e[1]).begins_with("merge:"):
			var row := []
			for i: int in e[2]:
				row.append([mat.get_shader_parameter("slot_data")[i * 11 + 5].w, mat.get_shader_parameter("slot_data")[i * 11 + 3].z])
			out[k] = row
		else:
			out[k] = [mat.get_shader_parameter("spec_refl"), mat.get_shader_parameter("reflective_k")]
	return out

func _frame(vp: SubViewport, n := 6) -> Image:
	for f in n:
		await process_frame
	await RenderingServer.frame_post_draw
	var img := vp.get_texture().get_image()
	img.convert(Image.FORMAT_RGB8)
	return img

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
	var index: Dictionary = JSON.parse_string(f.get_as_text())
	var patched: bool = "qc32" in OS.get_executable_path()
	print("  engine %s: %s" % [OS.get_executable_path().get_file(), "patch 0038" if patched else "NOT known to have patch 0038"])
	var mats: GDScript = load("res://scripts/vehicles/vehicle_materials.gd")
	mats.set("use_gta_ambient", true)
	var cars: Array = CARS.duplicate()
	if OS.has_environment("QC_TEST_ONLY"):
		cars = Array(OS.get_environment("QC_TEST_ONLY").split(","))
	var px := int(OS.get_environment("QC_SIZE")) if OS.has_environment("QC_SIZE") else 400
	var vp := SubViewport.new()
	vp.size = Vector2i(px, px * 3 / 4)
	vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	vp.own_world_3d = true
	var we := WorldEnvironment.new()
	var env := Environment.new()
	env.background_mode = Environment.BG_SKY
	env.sky = Sky.new()
	env.sky.sky_material = ProceduralSkyMaterial.new()
	(env.sky.sky_material as ProceduralSkyMaterial).sky_top_color = Color(0.2, 0.45, 0.9)
	(env.sky.sky_material as ProceduralSkyMaterial).sky_horizon_color = Color(1.0, 0.8, 0.5)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	env.reflected_light_source = Environment.REFLECTION_SOURCE_SKY
	we.environment = env
	vp.add_child(we)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-50, 30, 0)
	sun.sky_mode = DirectionalLight3D.SKY_MODE_LIGHT_ONLY
	vp.add_child(sun)
	var cols := [Color.RED, Color.GREEN, Color.BLUE, Color.YELLOW, Color.WHITE, Color.MAGENTA]
	for i in 24:
		var b := MeshInstance3D.new()
		b.mesh = BoxMesh.new()
		(b.mesh as BoxMesh).size = Vector3(4, 3 + i % 5 * 2, 1)
		var sm := StandardMaterial3D.new()
		sm.albedo_color = cols[i % 6]
		sm.emission_enabled = true
		sm.emission = cols[i % 6]
		sm.emission_energy_multiplier = 0.6
		b.material_override = sm
		b.rotation.y = TAU * i / 24.0
		b.position = Vector3(0, 2, 0) + b.basis.z * 16.0
		vp.add_child(b)
	var ground := MeshInstance3D.new()
	ground.mesh = PlaneMesh.new()
	(ground.mesh as PlaneMesh).size = Vector2(80, 80)
	ground.position.y = -0.02
	vp.add_child(ground)
	var probe := ReflectionProbe.new()   # (as VehicleReflections sets its own up)
	probe.size = Vector3(80, 40, 80)
	probe.cull_mask = 0xFFFFF & ~(1 << 18)
	probe.reflection_mask = 1 << 18
	probe.max_distance = 400.0
	probe.ambient_mode = ReflectionProbe.AMBIENT_DISABLED
	probe.intensity = 0.3
	probe.position = Vector3(0, 1.2, 0)
	vp.add_child(probe)
	var cam := Camera3D.new()
	cam.fov = 95.0
	cam.near = 0.05
	vp.add_child(cam)
	cam.current = true
	root.add_child(vp)
	var save := OS.get_environment("QC_SAVE")
	var drawn := 0
	var total := [0, 0]
	var glass_cars := 0
	for m in cars:
		if not index.has(m):
			continue
		var v = (load("res://scripts/vehicles/gta_vehicle.gd") as GDScript).new()
		vp.add_child(v)
		if not v.spawn(m):
			v.queue_free()
			continue
		v.freeze = true
		var low := INF
		for w in v.wheels:
			low = minf(low, float((w["pos"] as Vector3).y) - float(w["radius"]))
		v.global_position = Vector3(0, -low if low < INF else 0.0, 0)
		for gi in v.model.find_children("*", "GeometryInstance3D", true, false):
			(gi as GeometryInstance3D).layers = 1 << 18
		var reflecting := 0
		for mi: MeshInstance3D in v.model.find_children("*", "MeshInstance3D", true, false):
			for s in mi.get_surface_override_material_count():
				var om := mi.get_surface_override_material(s) as ShaderMaterial
				if om != null and om.get_shader_parameter("probe_refl") != null:
					om.set_shader_parameter("probe_refl", 1.0)   # (as with the probe on)
					reflecting += 1
		drawn += 1
		var eye: Transform3D = v.driver_eye()
		var views: Array[Transform3D] = []
		for yaw in [-60.0, 0.0, 60.0]:
			views.append(Transform3D(Basis.from_euler(Vector3(deg_to_rad(-12.0), deg_to_rad(yaw), 0.0)), eye.origin))
		views.append(Transform3D(Basis.looking_at(Vector3(-4, -1.0, -5), Vector3.UP), Vector3(4, 2.2, 5)))
		views.append(Transform3D(Basis.looking_at(Vector3(3, -0.7, 6), Vector3.UP), Vector3(-3, 1.6, -6)))
		# until the picture stands still (the first car's pipelines and textures come in over some seconds)
		await _frame(vp, 20)
		for i in views.size():
			cam.global_transform = views[i]
			var last := await _frame(vp)
			for k in 120:
				var next := await _frame(vp, 12)
				var same: bool = _diff(last, next)[0] == 0
				last = next
				if same and k > 0:
					break
		var worst := [0, 0]
		var base: Array[Image] = []
		var noise := 0
		for i in views.size():
			cam.global_transform = views[i]
			probe.ambient_color = Color.WHITE
			var stock := await _frame(vp)
			probe.ambient_color = Color.BLACK
			var now := await _frame(vp)
			probe.ambient_color = Color.WHITE
			noise += _diff(stock, await _frame(vp))[0]
			probe.ambient_color = Color.BLACK
			base.append(now)
			var d := _diff(stock, now)
			worst = [worst[0] + d[0], maxi(worst[1], d[1])]
			if save != "":
				stock.save_png(save.path_join("%s_%d_stock.png" % [m, i]))
				now.save_png(save.path_join("%s_%d_now.png" % [m, i]))
		cam.global_transform = views[3]
		probe.intensity = 0.0
		var without: int = _diff(base[3], await _frame(vp))[0]
		probe.intensity = 0.3
		check(without > 100, "%s: the probe shows from outside (%d px change without it)" % [m, without])
		check(noise == 0, "%s: the stock path drawn twice is the same (%d reflecting surfaces)" % [m, reflecting])
		check(worst[0] == 0, "%s: no pixel differs from the stock path in %d views (%d px, at most %d levels)" % [m, views.size(), worst[0], worst[1]])
		total = [total[0] + worst[0], maxi(total[1], worst[1])]
		# (2) the windows from the seat
		if v.model.has_method("seat_glass"):
			var want := _glass_values(v.model)
			v.model.seat_glass(true)
			var on := _glass_values(v.model)
			v.model.seat_glass(false)
			check(want.is_empty() or on != want, "%s: seated, the glass values change" % m)
			check(_glass_values(v.model) == want, "%s: out again, the glass values of every LOD are back (%d)" % [m, want.size()])
			var n: int = v.model._glass_surfaces().size()
			v.model.seat_glass(true)
			var seen := 0
			for i in views.size():
				cam.global_transform = views[i]
				var img := await _frame(vp)
				if i < 3:
					seen += _diff(base[i], img)[0]
				if save != "":
					img.save_png(save.path_join("%s_%d_seat.png" % [m, i]))
			if n > 0:
				glass_cars += 1
				check(seen > 0, "%s: seated, the windows change (%d glass surfaces, %d px in 3 views)" % [m, n, seen])
			else:
				check(seen == 0, "%s: no window glass, nothing changes" % m)
			v.model.refresh_merged()
			v.model.seat_glass(false)
			var back := [0, 0]
			for i in views.size():
				cam.global_transform = views[i]
				var d := _diff(base[i], await _frame(vp))
				back = [back[0] + d[0], maxi(back[1], d[1])]
			check(back[0] == 0, "%s: out again, as before (%d px, at most %d levels)" % [m, back[0], back[1]])
			# damaged while seated: its own materials are copied again, and the reflection still comes back
			v.model.seat_glass(true)
			v.model._own_materials()
			v.model.seat_glass(false)
			back = [0, 0]
			for i in views.size():
				cam.global_transform = views[i]
				var d := _diff(base[i], await _frame(vp))
				back = [back[0] + d[0], maxi(back[1], d[1])]
			check(back[0] == 0, "%s: dented while seated, out again, as before (%d px, at most %d levels)" % [m, back[0], back[1]])
		if v.model.has_method("seat_glass"):
			v.model.seat_glass(true)
			for bone in ["door_dside_f", "door_pside_f"]:
				if v.model.bone_index(bone) >= 0:
					var part: Node = v.model.detach_part(bone, vp)
					if part != null:
						var dull := 0
						for mi: MeshInstance3D in part.find_children("*", "MeshInstance3D", true, false):
							for s in mi.get_surface_override_material_count():
								var pm := mi.get_surface_override_material(s) as ShaderMaterial
								if pm != null and pm.get_shader_parameter("spec_refl") == 0.0:
									dull += 1
						check(dull == 0, "%s: %s off while seated: its window reflects" % [m, bone])
						part.free()
			v.model.seat_glass(false)
		v.queue_free()
		await process_frame
	print("  %d vehicles, %d with window glass; the new path differs on %d px in all, at most %d levels" % [drawn, glass_cars, total[0], total[1]])
	check(drawn > 0, "vehicles drawn")
	check(patched, "the engine has patch 0038 (else (1) compares the stock path with itself)")
	print("test_reflections_where_seen: %d fail(s)" % fails)
	quit(1 if fails > 0 else 0)
