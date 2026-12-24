extends SceneTree
## Traffic variety round (10-26): the road traffic draws from every exported road model of the game's car popgroups
## (not population.json "vehicles" only), at most MODELS_MAX resident, each group of the slot represented, rotated
## over time; every model has a driver's seated clip. No scene: TrafficPopulation's model set logic on the data.
## Run: Godot --headless --path . --script res://scripts/tests/test_traffic_models.gd
## (QC_POP_TILES_PCK=<build/questcity_population_tiles.pck> for the island's 65 schedules)

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	if OS.has_environment("QC_POP_TILES_PCK"):
		for p in OS.get_environment("QC_POP_TILES_PCK").split("|", false):
			ProjectSettings.load_resource_pack(p)
	if not PopData.exists() or not FileAccess.file_exists("res://gamedata/vehicles/index.json"):
		print("skip  (gamedata not exported)")
		quit(0)
		return
	var doc := PopData.population_doc()
	var data := PopData.new()
	data.pop = doc
	var tr := TrafficPopulation.new()
	tr.setup(data, null, null, 5)
	var old: Array = doc.get("vehicles", [])
	check(tr.available.size() > old.size() + 30, "available road models %d (population.json vehicles %d)" % [tr.available.size(), old.size()])
	for m in ["blista2", "jester", "panto", "felon", "pony", "akuma"]:
		check(m in tr.available, "%s in the traffic (popgroup model, exported)" % m)
	for m in ["dinghy2", "squalo", "bmx", "scorcher"]:
		check(not (m in tr.available), "%s not road traffic (boat / bicycle)" % m)
	var hex := 0
	for g in doc.get("car_groups", {}):
		for m in doc["car_groups"][g]:
			if str(m).begins_with("0x"):
				hex += 1
	check(hex == 0, "car_groups names resolved (%d hashes left)" % hex)
	var no_seat := []
	for m in tr.available:
		var ds: Dictionary = doc.get("driver_seats", {}).get(m, {})
		var clips: Dictionary = doc.get("clips", {}).get(str(ds.get("dict", "")), {})
		if ds.is_empty() or clips.is_empty():
			no_seat.append(m)
	check(no_seat.is_empty(), "every road model has a driver clip (missing %s)" % [no_seat])
	# (--script runs: the class statics are not initialised when an autoload-dependent script failed to compile)
	if TrafficPopulation.MODELS_MAX <= 0:
		TrafficPopulation.MODELS_MAX = 14
	print("MODELS_MAX %d" % TrafficPopulation.MODELS_MAX)
	var total_seen := {}
	for sn in doc.get("schedules", {}):
		data.schedule_name = sn
		tr._resident = {}
		tr._retired = {}
		tr._res_key = ""
		tr._w_key = ""
		tr.hour = 14.0
		tr._refresh_resident()
		var w := tr._schedule_weights()
		if w.is_empty():
			continue
		check(tr._resident.size() <= TrafficPopulation.MODELS_MAX and tr._resident.size() == mini(TrafficPopulation.MODELS_MAX, w.size()),
			"%s: %d resident of %d" % [sn, tr._resident.size(), w.size()])
		# every group of the slot with an exported model holds one
		var miss := []
		for g in data.slot(14.0).get("cars", []):
			if float(g[1]) <= 0.0:
				continue
			var any_w := false
			var any_r := false
			for m in doc["car_groups"].get(g[0], []):
				any_w = any_w or w.has(m)
				any_r = any_r or tr._resident.has(m)
			if any_w and not any_r:
				miss.append(g[0])
		check(miss.size() == 0 or tr._resident.size() >= TrafficPopulation.MODELS_MAX and miss.size() <= 1, "%s: slot groups represented (missing %s)" % [sn, miss])
		# 20 rotations (10 minutes of play): more models over time, never more than the cap
		var seen := tr._resident.duplicate()
		for i in 20:
			tr._rotate()
			tr._retired = {}
			if tr._resident.size() > TrafficPopulation.MODELS_MAX:
				check(false, "%s: %d resident after a rotation" % [sn, tr._resident.size()])
			for m in tr._resident:
				seen[m] = true
		for m in seen:
			total_seen[m] = true
		if w.size() > TrafficPopulation.MODELS_MAX:
			check(seen.size() > TrafficPopulation.MODELS_MAX, "%s: %d models over 20 rotations (of %d)" % [sn, seen.size(), w.size()])
	print("models over every schedule's rotations: %d" % total_seen.size())
	tr.free()
	print("%d failures" % fails)
	quit(1 if fails > 0 else 0)
