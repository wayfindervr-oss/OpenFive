extends SceneTree
## Probe: spawns QC_TEST_ONLY models (default cuban800,dinghy) and prints, per
## material key, the manifest's textures vs the textures bound on the material,
## and the paint colour (after the reference colour combination 1).

func _init() -> void:
	var models := ["cuban800", "dinghy", "bagger"]
	if OS.has_environment("QC_TEST_ONLY"):
		models = Array(OS.get_environment("QC_TEST_ONLY").split(","))
	for m in models:
		var car := GtaVehicle.new()
		root.add_child(car)
		car.spawn(m)
		if OS.get_environment("QC_COMBO") != "":
			car.model.set_colour_combination(int(OS.get_environment("QC_COMBO")) if OS.has_environment("QC_COMBO") else 1)
		var mats: Dictionary = car.model.manifest.get("materials", {})
		print("== %s colours %s" % [m, car.model.colours.keys()])
		for k in car.model.materials:
			var mat: ShaderMaterial = car.model.materials[k]
			var d: Dictionary = mats.get(k, {})
			var at = mat.get_shader_parameter("albedo_tex")
			var st = mat.get_shader_parameter("spec_tex")
			var nt = mat.get_shader_parameter("normal_tex")
			var got := [at.resource_path.get_file() if at else "-", st.resource_path.get_file() if st else "-", nt.resource_path.get_file() if nt else "-"]
			var want := [str(d.get("diffuse", "-")), str(d.get("spec", "-")), str(d.get("normal", "-"))]
			var bad := ""
			for i in 3:
				if want[i] != "-" and got[i] != want[i]:
					bad += " MISMATCH[%d]" % i
			print("  %s %s paint=%s col=%s got=%s want=%s%s" % [k, d.get("shader", ""), d.get("paint", ""), mat.get_shader_parameter("paint_color"), got, want, bad])
		car.queue_free()
	quit(0)
