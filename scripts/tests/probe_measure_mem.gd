extends SceneTree
## Memory round 3 (10-31): does the Self Radio loudness pass (GtaUserMusic.measure_file, the Volume Match) hold memory?
## Measures the synthetic fixture MP3 N times and prints Godot's static memory before / after / peak.
## Run: Godot --headless --path . --script res://scripts/tests/probe_measure_mem.gd

const FIX := "res://scripts/audio/tests/fixtures/level_loud.mp3"

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	var Lib: GDScript = load("res://scripts/audio/user_music.gd")
	var Info: GDScript = load("res://scripts/audio/mp3_info.gd")
	var p := ProjectSettings.globalize_path(FIX)
	var info: Dictionary = Info.info(p, true)
	Lib.measure_file(p, info)   # (first call: the decoder's tables)
	var s0 := OS.get_static_memory_usage()
	var pk0 := OS.get_static_memory_peak_usage()
	var t0 := Time.get_ticks_msec()
	var n := 46
	for i in n:
		Lib.measure_file(p, info)
	var s1 := OS.get_static_memory_usage()
	print("[probe_measure] %d tracks measured in %d ms: static %.1f -> %.1f MB (%+.2f), peak %.1f -> %.1f MB, file %.2f MB" % [
		n, Time.get_ticks_msec() - t0, s0 / 1048576.0, s1 / 1048576.0, (s1 - s0) / 1048576.0, pk0 / 1048576.0,
		OS.get_static_memory_peak_usage() / 1048576.0, FileAccess.get_file_as_bytes(p).size() / 1048576.0])
	quit(0)
