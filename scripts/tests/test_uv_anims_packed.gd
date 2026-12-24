extends SceneTree
## Drive perf round (11-08): QuestUvAnims' packed step (the slots' values in packed arrays, the rows written through a
## float buffer) against the dictionary step it replaced (QC_OLD_UV_ANIMS): the same texels after every frame of a
## 60 s run at uneven frame times, on the pack's uv_anims.json (skips without it) and on a synthetic table.
## Run: Godot --headless --path . --script res://scripts/tests/test_uv_anims_packed.gd

const UvAnims := preload("res://scripts/world/quest_uv_anims.gd")
var fails := 0

func _init() -> void:
	var tables: Array = [{"slots": [
		{"frames": 5, "duration": 0.5, "u": [0.0, 0.25, 0.5, 1.25, -0.5], "v": [0.0], "uv0": [1.0, 0.0], "uv1": [0.0, 1.0]},
		{"frames": 1, "duration": 0.0, "u": [0.3], "v": [0.7]},
		{"frames": 33, "duration": 1.1, "u": range(33).map(func(k): return k * 0.031), "v": range(33).map(func(k): return 1.0 - k * 0.017),
			"uv0": [0.9, 0.1], "uv1": [-0.05, 1.02]},
		{"frames": 3, "duration": 7.0}]}]
	if FileAccess.file_exists(UvAnims.PATH):
		tables.append(JSON.parse_string(FileAccess.get_file_as_string(UvAnims.PATH)))
	else:
		print("note  no %s: the synthetic table only" % UvAnims.PATH)
	for ti in tables.size():
		var a: Node = UvAnims.new()
		var b: Node = UvAnims.new()
		UvAnims.OLD = true
		a.load_table(tables[ti])
		UvAnims.OLD = false
		b.load_table(tables[ti])
		var same: bool = a._img.get_data() == b._img.get_data()
		var frames := 0
		var us_old := 0
		var us_new := 0
		var rng := RandomNumberGenerator.new()
		rng.seed = 3
		while frames < 2700 and same:
			var dt := 1.0 / 45.0 if frames % 7 != 0 else rng.randf_range(0.005, 0.06)
			UvAnims.OLD = true
			var t0 := Time.get_ticks_usec()
			a.step(dt)
			UvAnims.OLD = false
			var t1 := Time.get_ticks_usec()
			b.step(dt)
			us_old += t1 - t0
			us_new += Time.get_ticks_usec() - t1
			same = a._img.get_data() == b._img.get_data()
			frames += 1
		if same:
			print("ok   table %d (%d slots): the same texels after each of %d frames (desktop: %.1f us a frame before, %.1f after)" % [ti, (tables[ti]["slots"] as Array).size(), frames, float(us_old) / frames, float(us_new) / frames])
		else:
			fails += 1
			printerr("FAIL: table %d: texels differ at frame %d" % [ti, frames])
		a.free()
		b.free()
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)
