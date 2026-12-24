extends SceneTree
## Countryside scenario peds (10-31): the base-only scenario regions' people points (mountchiliad, raton_canyon,
## cassidy_creek, harmony, route68, grapeseed, sawmill, the countryside_* ...) added to the island tiles
## (`population.py scenario-delta`). Headless, two parts:
##   * data: every tile read before and after the delta is mounted: each tile's own rows unchanged and first (the
##     city's points the same), the scenario points within 300 m of four countryside routes and five city spots
##     before / after, and the memory and parse time of the changed tiles' scenario rows (PopData.with_tiles);
##   * runtime: the Population (peds only, 14:00) along the routes, camera at 15 m/s with a 15 s stop at each waypoint:
##     the scenario peds that appear (people, not animals) and the cost of PedPopulation._refresh_sc_cand.
## Env: QC_POP_TILES_PCK the island tiles (default <repo>/build/questcity_population_tiles_r15.pck: the pack of
## build/pop_tiles), QC_POP_SCEN_PCK the delta (default <repo>/build/pop_scen_country.pck), QC_SCEN_MODE=before:
## the runtime part without the delta (the "before" drive; the data part then only reports).
## Skips without the tiles pack. Run (window-less, fixed step):
##   Godot --headless --fixed-fps 30 --path . --script res://scripts/tests/test_scenario_country.gd

const ROUTES := {
	# the 10-30 session's drive north of Mount Chiliad, past Raton Canyon and Cassidy Creek (test_animals_forest)
	"chiliad_raton": [Vector3(-224.0, 4222.0, 44.0), Vector3(-361.7, 4000.4, 49.5), Vector3(-654.0, 4012.2, 127.6),
		Vector3(-849.0, 4069.0, 163.0), Vector3(-1073.2, 4273.3, 101.7), Vector3(-1369.0, 4294.0, 2.0),
		Vector3(-1445.0, 4228.0, 49.0), Vector3(-1717.3, 4320.5, 66.1), Vector3(-1930.0, 4440.0, 38.0)],
	# Route 68 through Harmony
	"route68_harmony": [Vector3(232.0, 2580.0, 45.0), Vector3(380.0, 2600.0, 43.0), Vector3(605.0, 2745.0, 41.0),
		Vector3(980.0, 2675.0, 39.0), Vector3(1120.0, 2650.0, 37.0), Vector3(1185.0, 2700.0, 37.0), Vector3(1478.0, 2724.0, 36.6)],
	# Grapeseed's farms
	"grapeseed": [Vector3(1862.0, 5009.0, 52.0), Vector3(2018.0, 4986.0, 41.0), Vector3(2160.0, 4790.0, 41.0),
		Vector3(2320.0, 4745.0, 36.0), Vector3(2500.0, 4868.0, 37.0)],
	# the Paleto forest sawmill
	"sawmill": [Vector3(-840.0, 5403.0, 34.0), Vector3(-575.0, 5320.0, 69.0), Vector3(-500.0, 5285.0, 79.6)],
}
## city spots: Legion Square, Grove Street, the Vespucci canals, Mirror Park, Hawick (the last three in base-only city
## regions the countryside scope leaves out)
const CITY := {"legion": Vector3(195.0, -934.0, 30.0), "grove": Vector3(100.0, -1940.0, 20.0),
	"vespucci_canals": Vector3(-1100.0, -1000.0, 2.0), "mirror_park": Vector3(1100.0, -600.0, 57.0),
	"hawick": Vector3(250.0, -100.0, 70.0)}
const R := 300.0
const SPEED := 15.0
const STOP_S := 15.0
const NOT_PEOPLE := ["WORLD_DOG_", "WORLD_CAT_", "WORLD_RATS_"]

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

static func people(t: String) -> bool:
	for p in NOT_PEOPLE:
		if t.begins_with(p):
			return false
	return true

func _init() -> void:
	_run.call_deferred()

## Every tile's scenario rows (res://gamedata/population/areas/<tile>.json as mounted now).
func _read_tiles(names: Array) -> Dictionary:
	var out := {}
	for n in names:
		var t := FileAccess.get_file_as_string("res://gamedata/population/areas/%s.json" % n)
		var a = JSON.parse_string(t) if not t.is_empty() else null
		out[n] = (a as Dictionary).get("scenarios", []) if a is Dictionary else []
	return out

## People points within R of a GTA position, by type (from the tiles' rows).
static func _near(rows_by_tile: Dictionary, g: Vector3, seen: Dictionary) -> Dictionary:
	var by := {}
	for n in rows_by_tile:
		for s in rows_by_tile[n]:
			if not people(str(s[0])):
				continue
			var dx := float(s[1]) - g.x
			var dy := float(s[2]) - g.y
			if dx * dx + dy * dy > R * R:
				continue
			var k := "%s@%d,%d,%d" % [s[0], roundi(float(s[1]) * 10.0), roundi(float(s[2]) * 10.0), roundi(float(s[3]) * 10.0)]
			if seen.has(k):
				continue
			seen[k] = true
			by[s[0]] = int(by.get(s[0], 0)) + 1
	return by

static func _total(by: Dictionary) -> int:
	var n := 0
	for k in by:
		n += int(by[k])
	return n

func _route_counts(rows: Dictionary) -> Dictionary:
	var out := {}
	for rn in ROUTES:
		var seen := {}
		var by := {}
		for g in ROUTES[rn]:
			var b := _near(rows, g, seen)
			for k in b:
				by[k] = int(by.get(k, 0)) + int(b[k])
		out[rn] = by
	for cn in CITY:
		out[cn] = _near(rows, CITY[cn], {})
	return out

## Static memory and time of a PopData holding the named tiles (the scenario rows are part of it).
func _measure(names: Array) -> Array:
	var m0 := Performance.get_monitor(Performance.MEMORY_STATIC)
	var t0 := Time.get_ticks_usec()
	var d := PopData.new().with_tiles(names)
	var us := Time.get_ticks_usec() - t0
	var m1 := Performance.get_monitor(Performance.MEMORY_STATIC)
	var n := d.scenarios.size()
	d = null
	return [m1 - m0, us, n]

func _run() -> void:
	var tiles_pck := OS.get_environment("QC_POP_TILES_PCK") if OS.has_environment("QC_POP_TILES_PCK") \
		else ProjectSettings.globalize_path("res://build/questcity_population_tiles_r15.pck")
	var scen_pck := OS.get_environment("QC_POP_SCEN_PCK") if OS.has_environment("QC_POP_SCEN_PCK") \
		else ProjectSettings.globalize_path("res://build/pop_scen_country.pck")
	var after := OS.get_environment("QC_SCEN_MODE") != "before"
	if not FileAccess.file_exists(tiles_pck):
		print("skip  (no island tiles pack %s)" % tiles_pck)
		quit(0)
		return
	print("     tiles %s: %s" % [tiles_pck, ProjectSettings.load_resource_pack(tiles_pck)])
	var doc0 = JSON.parse_string(FileAccess.get_file_as_string("res://gamedata/population/population.json"))
	var names: Array = (doc0 as Dictionary).get("tiles", {}).get("tiles", {}).keys()
	names.sort()
	var t0 := Time.get_ticks_msec()
	var before_rows := _read_tiles(names)
	print("     %d tiles read (%d ms)" % [names.size(), Time.get_ticks_msec() - t0])
	var before := _route_counts(before_rows)
	var have_delta := after and FileAccess.file_exists(scen_pck)
	if after and not have_delta:
		print("skip  (no scenario delta %s: population.py scenario-delta + pack_dir.gd)" % scen_pck)
		quit(0)
		return
	if have_delta:
		print("     delta %s: %s" % [scen_pck, ProjectSettings.load_resource_pack(scen_pck)])
		var after_rows := _read_tiles(names)
		var changed: Array = []
		var prefix_ok := true
		var added := 0
		for n in names:
			var a: Array = before_rows[n]
			var b: Array = after_rows[n]
			if b.size() != a.size():
				changed.append(n)
				added += b.size() - a.size()
			if b.size() < a.size() or b.slice(0, a.size()) != a:
				prefix_ok = false
				printerr("     tile %s: its own rows changed" % n)
		print("     %d tiles changed, %d rows added" % [changed.size(), added])
		check(prefix_ok, "every tile keeps its own scenario rows, first and unchanged")
		var aft := _route_counts(after_rows)
		print("     people's scenario points within %d m (before -> after):" % int(R))
		for k in before:
			print("       %-16s %4d -> %4d   %s" % [k, _total(before[k]), _total(aft[k]), aft[k]])
		for rn in ROUTES:
			check(_total(aft[rn]) > _total(before[rn]), "%s: more scenario points (%d -> %d)" % [rn, _total(before[rn]), _total(aft[rn])])
		for cn in CITY:
			check(_total(aft[cn]) == _total(before[cn]), "%s: city points unchanged (%d)" % [cn, _total(aft[cn])])
		# memory / parse: the changed tiles with and without their new rows. The pack mounted over cannot be
		# unmounted, so "without" is the same tiles' data minus the rows added (measured on the merged copy below).
		var ma := _measure(changed)
		print("     the %d changed tiles in one PopData: %d scenario points, static +%.2f MB, %.0f ms (worker)" % [
			changed.size(), ma[2], float(ma[0]) / 1048576.0, float(ma[1]) / 1000.0])
		# per-row cost: the added rows alone merged into an empty PopData
		var pd := PopData.new()
		var m0 := Performance.get_monitor(Performance.MEMORY_STATIC)
		var tu := Time.get_ticks_usec()
		for n in changed:
			var b: Array = after_rows[n]
			var a: Array = before_rows[n]
			pd._merge_tile({"roads": {"nodes": [], "links": [], "node_keys": []}, "walk": {"nodes": [], "edges": [], "crossings": []},
				"lights": [], "parked": [], "zones": [], "scenarios": b.slice(a.size())})
		var us := Time.get_ticks_usec() - tu
		var dm := Performance.get_monitor(Performance.MEMORY_STATIC) - m0
		print("     the %d added rows alone: static +%.2f MB (%.0f B a point), merge %.1f ms" % [pd.scenarios.size(),
			float(dm) / 1048576.0, float(dm) / maxf(pd.scenarios.size(), 1.0), float(us) / 1000.0])
		# the heaviest tile set the runtime can hold (TILE_MAX tiles around the camera): the most rows added within
		# TILE_LOAD_R + the ahead window of any changed tile, bounded by the 36 tiles with the most added rows
		var adds: Array = []
		for n in changed:
			adds.append((after_rows[n] as Array).size() - (before_rows[n] as Array).size())
		adds.sort()
		adds.reverse()
		var worst := 0
		for i in mini(36, adds.size()):
			worst += int(adds[i])
		print("     worst case held at once (the 36 tiles with the most added rows): %d points, ~%.2f MB" % [worst,
			float(worst) * float(dm) / maxf(pd.scenarios.size(), 1.0) / 1048576.0])
		pd = null
	await _drive("after" if have_delta else "before")
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)

func _drive(label: String) -> void:
	# (the packs were mounted after the autoloads looked: PopData's caches read again)
	PopData._exists_cache = -1
	PopData._doc_cache = null
	var cam := Camera3D.new()
	root.add_child(cam)
	cam.current = true
	var start: Vector3 = ROUTES["chiliad_raton"][0]
	cam.global_position = PopData.gta(start.x, start.y, start.z + 1.5)
	var pop := Population.new()
	pop.camera = cam
	pop.hour_override = 14.0
	pop.enable_traffic = false
	pop.create_lamps = false
	root.add_child(pop)
	var dt := 1.0 / 30.0
	print("     runtime (%s): density %.2f, tiles %s, exists %s, processing %s" % [label, pop.density, PopData.tiles_exist(),
		PopData.exists(), pop.is_processing()])
	for rn in ROUTES:
		var pts: Array = ROUTES[rn]
		var g0: Vector3 = pts[0]
		cam.global_position = PopData.gta(g0.x, g0.y, g0.z + 1.5)
		# the tiles around the start loaded first (a teleport)
		var w0 := Time.get_ticks_msec()
		while Time.get_ticks_msec() - w0 < 20000:
			await process_frame
			if pop.data != null and pop.area == "tiles" and pop.peds != null and pop.data.tiles_loaded.has(
					"t%d_%d" % [floori(g0.x / 500.0), floori(g0.y / 500.0)]):
				break
		print("       %s: tiles in %d ms (tile mode %s, area '%s', task %d, loaded %s)" % [rn, Time.get_ticks_msec() - w0,
			pop.tile_mode, pop.area, pop._tile_task, pop.data.tiles_loaded.keys() if pop.data != null else []])
		var used := {}
		var types := {}
		var peak := 0
		var peak_all := 0
		var sc_n := 0
		var refresh_us := 0
		var refreshes := 0
		for i in pts.size():
			var a: Vector3 = PopData.gta(pts[i].x, pts[i].y, pts[i].z + 1.5)
			var b: Vector3 = PopData.gta(pts[mini(i + 1, pts.size() - 1)].x, pts[mini(i + 1, pts.size() - 1)].y,
				pts[mini(i + 1, pts.size() - 1)].z + 1.5)
			var steps := int(STOP_S / dt) + (int(a.distance_to(b) / (SPEED * dt)) if i + 1 < pts.size() else 0)
			for s in steps:
				var f := clampf(float(s - int(STOP_S / dt)) / maxf(float(steps - int(STOP_S / dt)), 1.0), 0.0, 1.0)
				cam.global_position = a.lerp(b, f)
				if a.distance_to(b) > 1.0:
					cam.look_at(b + Vector3.FORWARD * 0.01)
				await process_frame
				if pop.peds == null or pop.data == null:
					continue
				var n := 0
				for p in pop.peds.peds:
					if is_instance_valid(p) and p.state == AmbientPed.SCENARIO and p.scenario_index >= 0 \
							and not str(p.model).begins_with("a_c_") and p.scenario_index < pop.data.scenarios.size():
						n += 1
						var sp: Dictionary = pop.data.scenarios[p.scenario_index]
						var k := "%s@%.1f,%.1f" % [sp["type"], (sp["pos"] as Vector3).x, (sp["pos"] as Vector3).z]
						if not used.has(k):
							used[k] = true
							types[sp["type"]] = int(types.get(sp["type"], 0)) + 1
				peak = maxi(peak, n)
				peak_all = maxi(peak_all, pop.peds.peds.size())
			# the candidate gather's cost at the waypoint (it runs after every 8 m of movement)
			if pop.peds != null and pop.data != null:
				var tu := Time.get_ticks_usec()
				pop.peds._sc_at = Vector3.INF
				pop.peds._refresh_sc_cand(cam.global_position)
				refresh_us += Time.get_ticks_usec() - tu
				refreshes += 1
				sc_n = maxi(sc_n, pop.data.scenarios.size())
		print("       %-16s scenario peds seen %d (at once up to %d; all peds up to %d), types %s; data %d points, refresh %.3f ms" % [
			rn, used.size(), peak, peak_all, types, sc_n, float(refresh_us) / 1000.0 / maxf(refreshes, 1.0)])
		if label == "after":
			check(used.size() > 0, "%s: scenario peds at the countryside's points" % rn)
	# (the population stays in the tree to the quit, as test_population's; its worker tasks finished first)
	pop.set_process(false)
	for i in 30:
		await process_frame
