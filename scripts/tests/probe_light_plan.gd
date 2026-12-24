extends SceneTree
## (traffic round 11-02 b) The lights of the junction nearest a GTA point (QC_LP_AT=x,y): its stop nodes (YND keys),
## their phases (the junctions.xml template's or the axis rule's) and each stop's state every second over a cycle.
## Run: Godot --headless --path . --script res://scripts/tests/probe_light_plan.gd (QC_POP_TILES_PCK as test_traffic_overlap)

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
	var f := (OS.get_environment("QC_LP_AT") if OS.has_environment("QC_LP_AT") else "255.5,-946").split(",")
	var at := PopData.gta(float(f[0]), float(f[1]), 0.0)
	var base := PopData.new()
	base.pop = PopData.population_doc()
	var data := base.with_tiles(PopData.tiles_near(at, 300.0))
	if OS.get_environment("QC_LP_LAMPS") == "1":
		# (the world lamps' data: lamps.json with the templates matched by position)
		data = PopData.new()
		data.load_lamps(at, 300.0)
	var tl := TrafficLights.new().setup(data)
	var keys := {}
	for k in data._node_key:
		keys[int(data._node_key[k])] = k
	var best := -1
	var bd := INF
	for li in data.lights.size():
		var jp := data.node_pos[int(data.lights[li]["junction"])]
		var d := Vector2(jp.x - at.x, jp.z - at.z).length()
		if d < bd:
			bd = d
			best = li
	var L: Dictionary = data.lights[best]
	print("light %d junction %s, template %s" % [best, keys.get(int(L["junction"])), tl._tpl[best] != null])
	if tl._tpl[best] != null:
		print("  durs %s cycle %.1f phase_of %s" % [tl._tpl[best]["durs"], tl._tpl[best]["cycle"], tl._tpl[best]["phase_of"]])
	for k in L["stops"].size():
		var s := int(L["stops"][k])
		var line := ""
		for t in 60:
			tl.time = float(t)
			line += ["G", "a", "."][tl.stop_state(s)]
		print("  stop %s axis phase %d: %s" % [keys.get(s), int(L["phase"][k]), line])
	quit(0)
