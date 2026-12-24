extends SceneTree
## Memory round 7 (11-02) probe (desktop, game files): Godot's static memory taken by the load's silent steps, one at a
## time: the scripts (main.gd's preload chain), the headset's packs mounted in the device's order (Godot's pack index:
## PackedData's file map and directory tree), the streamer's manifest. Static memory is Godot's own allocations
## (the debug template's, 16 B header each not counted); `allocs` is not available, the object count is.
## Run: Godot --headless --path . --script res://scripts/tests/probe_mem7_baseline.gd [-- --packs=<dir> --no-scripts]

const PACKS := ["questcity_anims_bin.pck", "questcity_yankton.pck", "questcity_ptfx.pck", "questcity_ui.pck",
	"questcity_chars.pck", "questcity_population.pck", "questcity_population_tiles.pck",
	"questcity_population_junctions.pck", "questcity_population_delta.pck", "questcity_env.pck",
	"questcity_gamedata.pck", "questcity_delta.pck", "questcity_delta2.pck", "questcity_lod_groups.pck",
	"questcity_story.pck", "questcity_story_layers.pck", "questcity_weapons.pck"]

var _last := 0

func _mb(b: int) -> float:
	return b / 1048576.0

func _step(what: String) -> void:
	var s := OS.get_static_memory_usage()
	print("[probe_mem7] %-48s static %8.1f MB (%+8.1f)  objects %d" % [what, _mb(s), _mb(s - _last),
		int(Performance.get_monitor(Performance.OBJECT_COUNT))])
	_last = s

func _initialize() -> void:
	var dir := ProjectSettings.globalize_path("res://build")
	var scripts := true
	var names: Array = PACKS
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--packs="):
			dir = a.substr(8)
		elif a == "--no-scripts":
			scripts = false
		elif a.begins_with("--only="):
			names = Array(a.substr(7).split(",", false))
	_last = OS.get_static_memory_usage()
	_step("start")
	if scripts:
		var m: Variant = load("res://scripts/main.gd")
		_step("main.gd and its preloads (%s)" % [m != null])
		var q: Variant = load("res://scripts/world/quest_world.gd")
		_step("quest_world.gd (%s)" % [q != null])
	for n: String in names:
		var p := dir.path_join(n)
		if not FileAccess.file_exists(p):
			print("[probe_mem7] (no %s)" % p)
			continue
		var t0 := Time.get_ticks_msec()
		var ok := ProjectSettings.load_resource_pack(p, true)
		_step("mount %s %s (%d ms)" % [n, ok, Time.get_ticks_msec() - t0])
	quit(0)
