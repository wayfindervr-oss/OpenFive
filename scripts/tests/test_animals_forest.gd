extends SceneTree
## Vehicles and wildlife round (10-31), the user's "no wildlife on the mountain forest roads" (10-30 18:16 session: the
## drive over the north of Mount Chiliad, GTA (-300, 3980) -> (-1720, 4320), 17:26-18:29, no animal at all). Headless:
##   * the data: the animal points within 300 m of that stretch, by type (the export read only the update's 62 scenario
##     regions; mountchiliad.ymt, raton_canyon.ymt, cassidy_creek.ymt and the countryside regions are base-only);
##   * the runtime: a camera driven along the stretch at 15 m/s at 18:00 (heading along the road), AmbientAnimals
##     spawning out of view; which species appear, how many at once (MAX_LAND, MAX_SAME_TYPE), and the update's cost.
## QC_ANIMAL_POINTS=<path> reads another export's points (a rebuilt one before it is in the pack).
## Run: Godot --headless --path . --script res://scripts/tests/test_animals_forest.gd

## the 10-30 perf log's positions on the stretch (GTA x, y, z), 673-854 s
const ROUTE := [Vector3(-301.4, 3980.6, 49.5), Vector3(-361.7, 4000.4, 49.5), Vector3(-550.7, 3958.9, 100.8),
	Vector3(-654.0, 4012.2, 127.6), Vector3(-770.4, 4050.3, 152.8), Vector3(-921.7, 4123.9, 152.9),
	Vector3(-1073.2, 4273.3, 101.7), Vector3(-1326.5, 4170.8, 63.2), Vector3(-1507.8, 4222.1, 61.8),
	Vector3(-1717.3, 4320.5, 66.1)]
const WILD := ["WORLD_DEER_GRAZING", "WORLD_COYOTE_WANDER", "WORLD_COYOTE_REST", "WORLD_COYOTE_HOWL",
	"WORLD_MOUNTAIN_LION_WANDER", "WORLD_MOUNTAIN_LION_REST", "WORLD_BOAR_GRAZING"]

var fails := 0
var pop
var animals
var cam: Camera3D
var player: Node3D

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	if not AnimalData.exists() or not FileAccess.file_exists(AnimalData.points_path()):
		print("skip  (animals not exported: converter/animals.py export)")
		quit(0)
		return
	print("     points: %s" % AnimalData.points_path())
	var t0 := Time.get_ticks_msec()
	AnimalData.warm()
	while not AnimalData.points_ready() and Time.get_ticks_msec() - t0 < 30000:
		await process_frame
	print("     %d animal points on the island" % AnimalData.points().size())
	# -- the data along the stretch ----------------------------------------------------------------------------------
	var by := {}
	var seen := {}
	for g in ROUTE:
		var p := AnimalData.to_godot(g.x, g.y, g.z)
		for k in AnimalData.near(p, 300.0):
			if seen.has(k):
				continue
			seen[k] = true
			var tn := AnimalData.type_name(AnimalData.points()[k])
			by[tn] = int(by.get(tn, 0)) + 1
	print("     points within 300 m of the stretch: %s" % [by])
	var wild := 0
	for tn in WILD:
		wild += int(by.get(tn, 0))
	check(int(by.get("WORLD_DEER_GRAZING", 0)) >= 10, "deer points along the stretch (%d)" % int(by.get("WORLD_DEER_GRAZING", 0)))
	check(int(by.get("WORLD_MOUNTAIN_LION_WANDER", 0)) + int(by.get("WORLD_MOUNTAIN_LION_REST", 0)) >= 5, "mountain lion points along it")
	check(int(by.get("WORLD_COYOTE_WANDER", 0)) + int(by.get("WORLD_COYOTE_REST", 0)) >= 5, "coyote points along it")
	# -- the runtime ---------------------------------------------------------------------------------------------------
	var AA: GDScript = load("res://scripts/population/ambient_animals.gd")
	var AP: GDScript = load("res://scripts/population/ambient_ped.gd")
	pop = load("res://scripts/population/ped_population.gd").new()
	pop.name = "Peds"
	var pd := PopData.new()
	pd.pop = PopData.population_doc()
	pop.data = pd
	root.add_child(pop)
	# (static initialisers are skipped in a headless --script run: AmbientAnimals.enabled, AmbientPed.packed_clone)
	AA.set("enabled", true)
	AP.set("packed_clone", true)
	animals = AA.new()
	animals.pop = pop
	pop.animals = animals
	pop.add_child(animals)
	cam = Camera3D.new()
	root.add_child(cam)
	player = Node3D.new()
	root.add_child(player)
	pop.player_node = player
	pop.camera = cam
	await process_frame
	pop.hour = 18.0
	# the wild species' outfits and clips built up front (the running game loads them on workers ahead of need)
	for m in ["a_c_deer", "a_c_coyote", "a_c_mtlion", "a_c_boar", "a_c_rabbit_01"]:
		var info: Dictionary = AnimalData.model(m)
		AP.library(str(info.get("move", "")))
		if not (info.get("attack", {}) as Dictionary).is_empty():
			AP.library(str(info["attack"]["dict"]))
		if str(info.get("getup", "")) != "":
			AP.library(str(info["getup"]))
		for o in pop.data.pop["peds"].get(m, {}).get("outfits", []):
			AP._template(str(o["dir"]), m)
	for tn in WILD + ["WORLD_RABBIT_EATING"]:
		var ti: Dictionary = AnimalData.type_info(tn)
		for key in ["base", "enter", "exit", "idles"]:
			for e in ti.get(key, []):
				AP.library(str(e["dict"]))
	var species := {}
	var peak := 0
	var peak_wild := 0
	var us := 0
	var steps := 0
	var dt := 1.0 / 30.0
	for i in ROUTE.size() - 1:
		var a: Vector3 = AnimalData.to_godot(ROUTE[i].x, ROUTE[i].y, ROUTE[i].z)
		var b: Vector3 = AnimalData.to_godot(ROUTE[i + 1].x, ROUTE[i + 1].y, ROUTE[i + 1].z)
		var n := int(a.distance_to(b) / (15.0 * dt))
		for s in n:
			var at := a.lerp(b, float(s) / float(maxi(n, 1)))
			cam.global_position = at + Vector3.UP * 1.2
			cam.look_at(b + Vector3.UP * 1.2)
			player.global_position = at
			pop._new_left = 1
			var tu := Time.get_ticks_usec()
			animals.update(dt, cam.global_position)
			us += Time.get_ticks_usec() - tu
			steps += 1
			var land := 0
			var wl := 0
			for p in animals.brains:
				var br = animals.brains[p]
				species[br.model] = true
				if not br.bird:
					land += 1
				if br.type_name in WILD:
					wl += 1
			peak = maxi(peak, land)
			peak_wild = maxi(peak_wild, wl)
	print("     drive: %d steps, species seen %s, land animals at once up to %d (wild %d), stats %s, %.3f ms per update" % [
		steps, species.keys(), peak, peak_wild, animals.stats, float(us) / 1000.0 / float(maxi(steps, 1))])
	check(species.has("a_c_deer") or species.has("a_c_coyote") or species.has("a_c_mtlion") or species.has("a_c_boar"),
		"wild animals (deer / coyote / mountain lion / boar) appear along the drive (%s)" % [species.keys()])
	check(peak <= AA.MAX_LAND, "at most MAX_LAND land animals at once (%d)" % peak)
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)
