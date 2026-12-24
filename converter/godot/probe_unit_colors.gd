extends SceneTree
## Debug probe (calibration only): the pack's per-vertex data on the faces near a
## point. For each listed unit, the vertices within QC_R m of (QC_X, QC_Y, QC_Z)
## (Godot axes) on upward faces (normal y > 0.7): their COLOR (tint, sRGB) and
## CUSTOM1.x (texture layer) histogram per surface.
##   Godot --headless --path . --script res://converter/godot/probe_unit_colors.gd
##     QC_UNITS=a,b  QC_X= QC_Y= QC_Z= QC_R=  [QC_RES_OVERRIDE=<dir>]  [QC_UP=0 for every face]

func _init() -> void:
	var c := Vector3(float(OS.get_environment("QC_X")), float(OS.get_environment("QC_Y")), float(OS.get_environment("QC_Z")))
	var r := float(OS.get_environment("QC_R"))
	var up_only := OS.get_environment("QC_UP") != "0"
	var ov := OS.get_environment("QC_RES_OVERRIDE")
	for u in OS.get_environment("QC_UNITS").split(",", false):
		var p := "res://gamedata/quest/m/%s.res" % u
		if not ov.is_empty() and FileAccess.file_exists(ov.path_join(u + ".res")):
			p = ov.path_join(u + ".res")
		var mesh: ArrayMesh = load(p)
		if mesh == null:
			continue
		for s in mesh.get_surface_count():
			var a := mesh.surface_get_arrays(s)
			var v: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
			var n: PackedVector3Array = a[Mesh.ARRAY_NORMAL]
			var col = a[Mesh.ARRAY_COLOR]
			var c1 = a[Mesh.ARRAY_CUSTOM1]
			if col == null or (col as PackedColorArray).is_empty():
				continue
			var hist := {}
			var cnt := 0
			for i in v.size():
				if v[i].distance_to(c) > r:
					continue
				if up_only and n[i].y < 0.7:
					continue
				var cc: Color = col[i]
				var k := "%d,%d,%d" % [roundi(cc.r * 255), roundi(cc.g * 255), roundi(cc.b * 255)]
				hist[k] = int(hist.get(k, 0)) + 1
				cnt += 1
			if cnt == 0:
				continue
			var keys := hist.keys()
			keys.sort_custom(func(x, y): return hist[x] > hist[y])
			var top := []
			for k in keys.slice(0, 8):
				top.append("%s x%d" % [k, hist[k]])
			print("[probe] %s s%d %s verts=%d mat=%s colors: %s" % [u, s, mesh.surface_get_name(s), cnt, mesh.surface_get_material(s).resource_path if mesh.surface_get_material(s) else "-", ", ".join(top)])
	quit()
