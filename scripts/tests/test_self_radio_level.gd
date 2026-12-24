extends SceneTree
## Vehicles and wildlife round (10-31): the optional Self Radio Volume Match (user 10-30: "all stations at the same
## volume"; FORMATS "Optional modes (not 1:1)"). Headless, on two synthetic MP3s (scripts/audio/tests/fixtures/
## level_loud.mp3 / level_quiet.mp3, made by scripts/audio/tools/make_self_radio_level_fixture.py: filtered noise 15 dB
## apart, no one's music):
##   * GtaLoudness from the MP3 (Godot's decoder) matches the fixture script's BS.1770 figure of the encoder's input
##     (-7.97 / -22.96 LUFS) within 0.7 dB;
##   * the library's loudness pass measures every track once on its thread and stores "lufs" in the library file;
##     a second pass has nothing to do;
##   * the gain: the loud track down to the stations' STATION_LUFS, the quiet one up by at most MAX_BOOST_DB; the row
##     off: 0 dB (the game's own level); the time a track takes.
## Run: Godot --headless --path . --script res://scripts/tests/test_self_radio_level.gd

const FIX := "res://scripts/audio/tests/fixtures/"
const EXPECT := {"level_loud.mp3": -7.97, "level_quiet.mp3": -22.96}

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	var Lib: GDScript = load("res://scripts/audio/user_music.gd")
	var SR: GDScript = load("res://scripts/audio/self_radio.gd")
	var Info: GDScript = load("res://scripts/audio/mp3_info.gd")
	var meas := {}
	for f in EXPECT:
		var p := ProjectSettings.globalize_path(FIX + f)
		var t0 := Time.get_ticks_msec()
		var l: float = Lib.measure_file(p, Info.info(p, true))
		meas[f] = l
		print("     %s: %.2f LUFS measured (the input's %.2f), %d ms" % [f, l, EXPECT[f], Time.get_ticks_msec() - t0])
		check(absf(l - float(EXPECT[f])) < 0.7, "%s: the runtime's loudness matches BS.1770 of the source (%.2f vs %.2f)" % [f, l, EXPECT[f]])
	var st: float = SR.station_lufs()
	var tl := {"lufs": meas["level_loud.mp3"]}
	var tq := {"lufs": meas["level_quiet.mp3"]}
	var gl: float = SR.track_gain_db(tl, true)
	var gq: float = SR.track_gain_db(tq, true)
	print("     stations %.2f LUFS: loud track %+.2f dB, quiet track %+.2f dB" % [st, gl, gq])
	check(absf(float(tl["lufs"]) + gl - st) < 0.05, "the loud track plays at the stations' loudness (%.2f)" % (float(tl["lufs"]) + gl))
	check(is_equal_approx(gq, SR.MAX_BOOST_DB), "the quiet track is raised by at most %.0f dB (%+.2f)" % [SR.MAX_BOOST_DB, gq])
	check(SR.track_gain_db(tl, false) == 0.0 and SR.track_gain_db({}, true) == 0.0, "row off, or not measured yet: 0 dB")
	# the library's pass
	var dir := ProjectSettings.globalize_path("user://qc_sr_level_test")
	DirAccess.make_dir_recursive_absolute(dir)
	for i in 3:
		DirAccess.copy_absolute(ProjectSettings.globalize_path(FIX + ("level_loud.mp3" if i != 1 else "level_quiet.mp3")), dir.path_join("track_%d.mp3" % i))
	Lib.CACHE_OVERRIDE = "user://qc_sr_level_test.json"
	var lib = Lib.new()
	lib.candidates = PackedStringArray([dir])
	lib.folder = dir
	check(lib.scan_now(false) == 3, "the scan finds the three tracks")
	check(lib.measure_pending(), "the loudness pass starts")
	var t1 := Time.get_ticks_msec()
	while lib.measuring > 0 and Time.get_ticks_msec() - t1 < 60000:
		await process_frame
	await process_frame
	var all := true
	for t in lib.tracks:
		all = all and t.has("lufs")
	check(all, "every track measured (%d in %.1f s)" % [lib.measured, (Time.get_ticks_msec() - t1) / 1000.0])
	var d: Variant = JSON.parse_string(FileAccess.get_file_as_string("user://qc_sr_level_test.json"))
	var stored := 0
	for t in (d as Dictionary).get("tracks", []):
		if (t as Dictionary).has("lufs"):
			stored += 1
	check(stored == 3, "the loudness is kept in the library file (%d of 3)" % stored)
	check(not lib.measure_pending(), "a second pass has nothing to do")
	lib.wait()
	Lib.CACHE_OVERRIDE = ""
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)
