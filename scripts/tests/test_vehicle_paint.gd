extends SceneTree
## 11-01 evening headset ("some vehicles look overly bright": traffic cars flat and washed out). The traffic's repaint
## per spawn (TrafficPopulation._paint, also the parked cars) set paint_for() alone, without the build's FITTED
## paint_albedo, so every traffic / parked car's paint was 1 / 0.6 brighter in sRGB than the same colour built.
## Checks, on every material of a few exported models and colour sets: the paint the traffic now sets
## (VehicleMaterials.paint_param) is the paint the build sets (VehicleMaterials.build), and on paint slots it is the
## slot's colour x paint_albedo; and TrafficPopulation._paint calls paint_param.
## Skips the models that are not exported. Run: Godot --headless --path . --script res://scripts/tests/test_vehicle_paint.gd

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	var cols_sets := [
		{"primary": {"rgb": [240, 240, 240]}, "secondary": {"rgb": [240, 240, 240]}},
		{"primary": {"rgb": [150, 190, 60]}, "secondary": {"rgb": [8, 8, 8]}, "wheel": {"rgb": [65, 67, 71]}},
	]
	var pa: float = VehicleMaterials.tuning()["paint_albedo"]
	var any := false
	for model in ["landstalker", "tailgater", "bati"]:
		var path := "res://gamedata/vehicles/%s/vehicle.json" % model
		if not FileAccess.file_exists(path):
			print("skip  %s (not exported)" % model)
			continue
		any = true
		var man: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(path))
		var mats: Dictionary = man.get("materials", {})
		var tex_dir := "res://gamedata/vehicles/%s/tex" % model
		for ci in cols_sets.size():
			var cols: Dictionary = cols_sets[ci]
			var same := 0
			var paint := 0
			var bad: Array = []
			for key in mats:
				var built: Variant = VehicleMaterials.build(mats[key], tex_dir, cols).get_shader_parameter("paint_color")
				var tr := VehicleMaterials.paint_param(mats[key], cols)
				if built is Color and (built as Color).is_equal_approx(tr):
					same += 1
				else:
					bad.append(key)
				var raw := VehicleMaterials.paint_for(mats[key], cols)
				if VehicleMaterials.is_paint_slot(mats[key]) and raw != Color(1, 1, 1):
					paint += 1
					if not tr.is_equal_approx(Color(raw.r * pa, raw.g * pa, raw.b * pa)):
						bad.append(key + " (not x paint_albedo)")
			check(bad.is_empty() and paint > 0, "%s colours %d: the traffic's paint is the build's on all %d materials (%d painted)%s" % [
				model, ci, same, paint, "" if bad.is_empty() else ": " + str(bad)])
	if not any:
		print("skip  (no vehicle exported)")
	var src := FileAccess.get_file_as_string("res://scripts/population/traffic_population.gd")
	check(src.contains("VehicleMaterials.paint_param(") and not src.contains("VehicleMaterials.paint_for("),
		"TrafficPopulation._paint uses paint_param")
	print("vehicle paint tests: %d failed" % fails)
	quit(1 if fails > 0 else 0)
