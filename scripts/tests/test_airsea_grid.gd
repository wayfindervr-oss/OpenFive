extends SceneTree
## Drive perf round (11-08): AmbientAirSea's start scan by grid cell (_start_grid) against the scan of every start it
## replaced (QC_OLD_AIRSEA_GRID): the same candidates in the same order for cameras all over the island (on the city's
## streets, the coast, the sea, the desert, off the map), both kinds wanted and the boats alone, at several hours, a
## camera looking down the street (some starts in view). Skips without gamedata/vehicles/ambient_chains.json.
## Run: Godot --headless --path . --script res://scripts/tests/test_airsea_grid.gd

var fails := 0

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	if not FileAccess.file_exists(AmbientAirSea.PATH):
		print("skip  (no %s)" % AmbientAirSea.PATH)
		quit(0)
		return
	var a := AmbientAirSea.new()
	var cam := Camera3D.new()
	root.add_child(cam)
	cam.far = 4000.0
	a.camera = cam
	a._load_doc()
	a._index()
	var rng := RandomNumberGenerator.new()
	rng.seed = 11
	var cases := 0
	var nonempty := 0
	for i in 400:
		var g := Vector3(rng.randf_range(-4000, 4500), 30.0, rng.randf_range(-4200, 8000))
		if i < 40:
			g = Vector3(rng.randf_range(-800, 500), 30.0, rng.randf_range(-1400, 200))   # (the city)
		cam.global_position = PopData.gta(g.x, g.y, g.z)
		cam.rotation = Vector3(0.0, rng.randf_range(-PI, PI), 0.0)
		a.hour = float(i % 24)
		for wants in [[true, true], [false, true], [true, false]]:
			AmbientAirSea.OLD_GRID = true
			var before := a._candidates(cam.global_position, wants[0], wants[1])
			AmbientAirSea.OLD_GRID = false
			var after := a._candidates(cam.global_position, wants[0], wants[1])
			cases += 1
			if not before.is_empty():
				nonempty += 1
			if before != after:
				fails += 1
				printerr("FAIL: at GTA %s wants %s: %d candidates before, %d after" % [g, wants, before.size(), after.size()])
	if fails == 0:
		print("ok   the same candidates in the same order in %d scans (%d with candidates; %d starts, %d grid cells)" % [
			cases, nonempty, a._starts.size(), a._start_grid.size()])
	a.free()
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)
