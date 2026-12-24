extends SceneTree
## (traffic round 11-02 b) Dumps the population lanes and nodes within QC_LA_R m of a GTA point (QC_LA_AT=x,y):
## each node's YND key, position, flags, special, junction box; each lane's from / to, index, count, its ends (GTA).
## Run: Godot --headless --path . --script res://scripts/tests/probe_lanes_at.gd (QC_POP_TILES_PCK as test_traffic_overlap)

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	var pck := OS.get_environment("QC_POP_TILES_PCK") if OS.has_environment("QC_POP_TILES_PCK") \
		else ProjectSettings.globalize_path("res://build/questcity_population_tiles.pck")
	for p in pck.split("|", false):
		if FileAccess.file_exists(p):
			ProjectSettings.load_resource_pack(p, true)
	if not PopData.tiles_exist():
		print("skip  (no population tiles)")
		quit(0)
		return
	var f := (OS.get_environment("QC_LA_AT") if OS.has_environment("QC_LA_AT") else "255,-946").split(",")
	var r := float(OS.get_environment("QC_LA_R")) if OS.has_environment("QC_LA_R") else 40.0
	var at := PopData.gta(float(f[0]), float(f[1]), 0.0)
	var base := PopData.new()
	base.pop = PopData.population_doc()
	var data := base.with_tiles(PopData.tiles_near(at, 300.0))
	var keys := {}
	for k in data._node_key:
		keys[int(data._node_key[k])] = k
	var nodes := {}
	for l in data.lane_from.size():
		for n in [data.lane_from[l], data.lane_to[l]]:
			var p := data.node_pos[n]
			if Vector2(p.x - at.x, p.z - at.z).length() < r:
				nodes[n] = true
	for n in nodes:
		var p := data.node_pos[n]
		var ls: Variant = data.light_of_stop.get(n)
		print("node %d %s (%.1f, %.1f, %.1f) flags %d special %d speed %d light %s box %s" % [n, keys.get(n, "?"), p.x, -p.z, p.y,
			data.node_flags[n], data.node_special[n], data.node_speed[n], ls, data.junc_box.get(n, "-")])
	for l in data.lane_from.size():
		var a := data.node_pos[data.lane_from[l]]
		var b := data.node_pos[data.lane_to[l]]
		if Vector2(a.x - at.x, a.z - at.z).length() < r or Vector2(b.x - at.x, b.z - at.z).length() < r:
			var la := data.lane_a[l]
			var lb := data.lane_b[l]
			var d := (lb - la).normalized()
			print("lane %d %s -> %s idx %d/%d (%.1f, %.1f) -> (%.1f, %.1f) hdg %.0f len %.1f" % [l, keys.get(data.lane_from[l], "?"),
				keys.get(data.lane_to[l], "?"), data.lane_index[l], data.lane_count[l], la.x, -la.z, lb.x, -lb.z,
				rad_to_deg(atan2(d.x, -d.z)), la.distance_to(lb)])
	quit(0)
