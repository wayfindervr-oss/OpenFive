extends SceneTree
## Headless checks of Self Radio (scripts/audio/self_radio.gd, mp3_stream.gd, mp3_info.gd,
## user_music.gd) on synthetic MP3s only (scripts/audio/tests/fixtures, made by
## scripts/audio/tools/make_self_radio_fixture.py: tones, no one's music):
##  * header / tag reading (ID3v2 UTF-16 title, LAME delay, mono VBR);
##  * the chunked stream gives exactly the samples of a one-piece decode (many joins);
##  * a 30-minute file (the fixture's frames repeated, written on the fly to user://) streams
##    with flat memory (decoder queue and process memory checked while it plays), seeking works;
##  * the library scan: odd file names, the 3-track minimum, Sequential / Random order, the
##    station plays a file through its player, the radio wheel lists RADIO_19_USER.
## Run: Godot --headless --path . --script res://scripts/tests/test_self_radio.gd

const FIX := "res://scripts/audio/tests/fixtures/"
const Mp3Info := preload("res://scripts/audio/mp3_info.gd")
const Mp3Stream := preload("res://scripts/audio/mp3_stream.gd")

var fails := 0
var _got := PackedVector2Array()

func _take(piece: PackedVector2Array) -> void:
	_got.append_array(piece)

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _initialize() -> void:
	_run.call_deferred()

func _abs(p: String) -> String:
	return ProjectSettings.globalize_path(p)

func _run() -> void:
	_test_info()
	_test_stream_equal(FIX + "tone_a_44k_stereo.mp3", 7)
	_test_stream_equal(FIX + "tone_b_48k_mono.mp3", 5)
	_test_full_walk()
	await _test_realtime()
	await _test_startup()
	await _test_long()
	if has_method("_test_library"):
		await call("_test_library")
	print("test_self_radio: ", "PASS" if fails == 0 else "FAIL (%d)" % fails)
	quit(1 if fails > 0 else 0)

func _test_info() -> void:
	var a := Mp3Info.info(_abs(FIX + "tone_a_44k_stereo.mp3"))
	check(not a.is_empty(), "tone A parsed")
	check(int(a.get("rate", 0)) == 44100 and int(a.get("channels", 0)) == 2 and int(a.get("spf", 0)) == 1152, "tone A: 44.1 kHz stereo layer III")
	check(str(a.get("artist", "")) == "QuestCity Test Artist", "ID3v2 artist: %s" % a.get("artist"))
	check(str(a.get("title", "")) == "Tone A (Déjà vu)", "ID3v2 UTF-16 title: %s" % a.get("title"))
	check(bool(a.get("exact", false)) and int(a.get("delay", 0)) > 0, "Info frame count and LAME delay (%d frames, delay %d, padding %d)" % [a.get("frames"), a.get("delay"), a.get("padding")])
	check(absi(int(a.get("duration_ms", 0)) - 6000) <= 30, "tone A length %d ms (6000)" % a.get("duration_ms"))
	var b := Mp3Info.info(_abs(FIX + "tone_b_48k_mono.mp3"))
	check(int(b.get("rate", 0)) == 48000 and int(b.get("channels", 0)) == 1, "tone B: 48 kHz mono")
	check(absi(int(b.get("duration_ms", 0)) - 3000) <= 30, "tone B length %d ms (3000)" % b.get("duration_ms"))
	check(str(b.get("title", "x")) == "", "tone B: no tag")

## Streams the file with tiny chunks (a join every `frames` frames) into a sink and compares
## with the one-piece decode of the same decoder (after the same start / end trims).
func _test_stream_equal(res_path: String, frames: int) -> void:
	var p := _abs(res_path)
	var inf := Mp3Info.info(p)
	var whole := Mp3Stream.decode_whole(p)
	var s := Mp3Stream.new()
	s.chunk_frames = frames
	_got = PackedVector2Array()
	s.sink = _take
	s.player = AudioStreamPlayer.new()
	root.add_child(s)
	s.open(p, inf)
	s.play(0)
	var guard := 0
	while not s.is_done() and guard < 100000:
		s.pump()
		OS.delay_msec(1)
		guard += 1
	s.player.free()
	s.queue_free()
	var ref := whole
	var got := _got
	var expect := int(inf["samples"]) - (int(inf["delay"]) + Mp3Info.DECODER_DELAY + maxi(int(inf["padding"]) - Mp3Info.DECODER_DELAY, 0) if int(inf["delay"]) > 0 else 0)
	check(ref.size() == expect, "%s: one-piece decode %d samples = frames x spf - delay - padding (%d)" % [res_path.get_file(), ref.size(), expect])
	var diff := 0
	var maxd := 0.0
	for i in mini(ref.size(), got.size()):
		var d := (ref[i] - got[i]).abs()
		var m := maxf(d.x, d.y)
		if m > 1e-6:
			diff += 1
		maxd = maxf(maxd, m)
	check(got.size() == ref.size(), "%s: streamed %d samples, one-piece %d (raw %d)" % [res_path.get_file(), got.size(), ref.size(), whole.size()])
	check(diff == 0, "%s: chunk joins every %d frames bit-identical (%d differing, max %.6f)" % [res_path.get_file(), frames, diff, maxd])

## A VBR file without its Xing frame: the quick read estimates, the full scan walks the frames.
func _test_full_walk() -> void:
	var src := _abs(FIX + "tone_b_48k_mono.mp3")
	var inf := Mp3Info.info(src)
	var f := FileAccess.open(src, FileAccess.READ)
	f.seek(int(inf["first"]))
	var b := f.get_buffer(int(inf["end"]) - int(inf["first"]))
	f.close()
	DirAccess.make_dir_recursive_absolute("user://selfradio_test")
	var p := ProjectSettings.globalize_path("user://selfradio_test/vbr_no_xing.mp3")
	var w := FileAccess.open(p, FileAccess.WRITE)
	w.store_buffer(b)
	w.close()
	var quick := Mp3Info.info(p, false)
	var full := Mp3Info.info(p, true)
	check(not bool(quick["exact"]) and not bool(quick["cbr"]), "VBR without a Xing frame: estimated by the quick read (%d frames)" % quick["frames"])
	check(bool(full["exact"]) and int(full["frames"]) == int(inf["frames"]) and (full["walk_toc"] as Array).size() == 101, "full scan walks it: %d frames (%d in the Xing header)" % [full["frames"], inf["frames"]])

## Real playback through the generator (Dummy driver, real time): the 6 s 44.1 kHz file must
## take 6 s (the generator at the file's rate) and end with `finished`.
func _test_realtime() -> void:
	var p := _abs(FIX + "tone_a_44k_stereo.mp3")
	var s := Mp3Stream.new()
	s.player = AudioStreamPlayer.new()
	root.add_child(s.player)
	root.add_child(s)
	s.open(p, Mp3Info.info(p))
	var t0 := Time.get_ticks_msec()
	s.play(0)
	while not s.is_done() and Time.get_ticks_msec() - t0 < 12000:
		await process_frame
	var dt := (Time.get_ticks_msec() - t0) / 1000.0
	check(s.is_done() and dt > 5.9 and dt < 7.5, "6.0 s track plays in real time and finishes: %.2f s" % dt)
	s.player.queue_free()
	s.queue_free()

# ---------------------------------------------------------------------------
# a 30-minute file: flat memory, every sample in place, seeking

const LONG_REPEATS := 300   # x 231 frames x 1152 / 44100 = 30.2 min

var _peak_mem := 0
var _clicks: PackedInt64Array = PackedInt64Array()
var _seen := 0
var _in_click := false

func _take_long(piece: PackedVector2Array) -> void:
	for i in piece.size():
		var hot := piece[i].x > 0.8
		if hot and not _in_click:
			_clicks.append(_seen + i)
		_in_click = hot
	_seen += piece.size()
	_peak_mem = maxi(_peak_mem, OS.get_static_memory_usage())

func _make_long() -> String:
	var dir := "user://selfradio_test"
	DirAccess.make_dir_recursive_absolute(dir)
	var src := _abs(FIX + "tone_a_44k_stereo.mp3")
	var inf := Mp3Info.info(src)
	var f := FileAccess.open(src, FileAccess.READ)
	f.seek(int(inf["first"]))
	var frames := f.get_buffer(int(inf["end"]) - int(inf["first"]))
	f.close()
	var p := ProjectSettings.globalize_path(dir + "/long_30min.mp3")
	if FileAccess.file_exists(p) and FileAccess.get_size(p) == frames.size() * LONG_REPEATS:
		return p
	var w := FileAccess.open(p, FileAccess.WRITE)
	for r in LONG_REPEATS:
		w.store_buffer(frames)
	w.close()
	return p

func _test_long() -> void:
	var p := _make_long()
	var inf := Mp3Info.info(p)
	var secs := float(inf.get("duration_ms", 0)) / 1000.0
	check(absf(secs - 1810.29) < 1.0, "30-minute file: %.1f s from the CBR header (%d MB)" % [secs, FileAccess.get_size(p) >> 20])
	var s := Mp3Stream.new()
	s.player = AudioStreamPlayer.new()
	root.add_child(s)
	s.sink = _take_long
	s.open(p, inf)
	Mp3Stream.decode_usec = 0
	Mp3Stream.decoded_rate_sum = 0.0
	Mp3Stream.peak_queued_frames = 0
	var base := OS.get_static_memory_usage()
	_peak_mem = base
	var t0 := Time.get_ticks_msec()
	s.play(0)
	while not s.is_done():
		s.pump()
		OS.delay_usec(200)
	var wall := Time.get_ticks_msec() - t0
	var per_s := float(Mp3Stream.decode_usec) / 1000.0 / maxf(Mp3Stream.decoded_rate_sum, 0.001)
	print("     long file: %.0f s of audio decoded in %d ms wall, decode %.2f ms CPU per second of audio, peak queue %.2f s, static memory +%.1f MB (base %.1f MB)" % [
		Mp3Stream.decoded_rate_sum, wall, per_s, Mp3Stream.peak_queued_frames / 44100.0, (_peak_mem - base) / 1048576.0, base / 1048576.0])
	check(_seen == LONG_REPEATS * 231 * 1152, "every sample of 30 minutes streamed (%d of %d)" % [_seen, LONG_REPEATS * 231 * 1152])
	check(_peak_mem - base < 24 * 1048576, "memory flat while streaming: peak +%.1f MB" % ((_peak_mem - base) / 1048576.0))
	check(Mp3Stream.peak_queued_frames < 44100 * 20, "decoded queue bounded: %.1f s" % (Mp3Stream.peak_queued_frames / 44100.0))
	# the fixture's 6 clicks repeat every 231 frames: each must sit on its exact sample
	var rep := 231 * 1152
	var first: Array = []
	for c in _clicks:
		if c < rep:
			first.append(c)
	var bad := 0
	var n_ok := 0
	for c in _clicks:
		var off := int(c) % rep
		if first.has(off):
			n_ok += 1
		else:
			bad += 1
	check(first.size() == 6 and n_ok >= LONG_REPEATS * 6 - 2 and bad <= 2, "clicks on their exact samples across all chunk joins: %d of %d (%d off; first repeat %s)" % [n_ok, LONG_REPEATS * 6, bad, str(first)])
	# seek: 25 minutes in, the next click within a frame of where it belongs
	_clicks = PackedInt64Array()
	_seen = 0
	_in_click = false
	s.play(25 * 60 * 1000)
	var guard := 0
	while _clicks.is_empty() and guard < 20000:
		s.pump()
		OS.delay_usec(200)
		guard += 1
	s.stop()
	if not _clicks.is_empty():
		var at_ms := 25 * 60 * 1000 + _clicks[0] * 1000.0 / 44100.0
		# where the click really is: the repeat / click grid of the file
		var best := 1e12
		for r in range(LONG_REPEATS):
			for o in first:
				best = minf(best, absf(at_ms - (r * rep + int(o)) * 1000.0 / 44100.0))
		check(best < 60.0, "seek to 25:00 lands within %.1f ms (one frame is 26 ms)" % best)
	else:
		check(false, "seek to 25:00 produced audio")
	s.player.free()
	s.queue_free()

# ---------------------------------------------------------------------------
# the library, the station, the wheel, the Audio page

const UserMusic := preload("res://scripts/audio/user_music.gd")
const SelfRadio := preload("res://scripts/audio/self_radio.gd")
const GtaAudioScript := preload("res://scripts/audio/gta_audio.gd")

var clock_ms := 1000000

func _now() -> int:
	return clock_ms

func _copy(src: String, dst: String) -> void:
	DirAccess.make_dir_recursive_absolute(dst.get_base_dir())
	var w := FileAccess.open(dst, FileAccess.WRITE)
	w.store_buffer(FileAccess.get_file_as_bytes(_abs(src)))
	w.close()

func _test_library() -> void:
	QuestPrefs.CFG_OVERRIDE = "user://selfradio_test/prefs.cfg"
	QuestPrefs.ARGS_OVERRIDE = "user://selfradio_test/args.txt"
	UserMusic.CACHE_OVERRIDE = "user://selfradio_test/library.json"
	var music := ProjectSettings.globalize_path("user://selfradio_test/User Music")
	if DirAccess.dir_exists_absolute(music):
		for f in DirAccess.get_files_at(music):
			DirAccess.remove_absolute(music.path_join(f))
		for d in DirAccess.get_directories_at(music):
			for f in DirAccess.get_files_at(music.path_join(d)):
				DirAccess.remove_absolute(music.path_join(d).path_join(f))
	_copy(FIX + "tone_a_44k_stereo.mp3", music.path_join("Déjà vu Vol. 1.mp3"))
	_copy(FIX + "tone_b_48k_mono.mp3", music.path_join("ＳＰＡＣＥ　ＴＲＩＰ Chillwave - Synthwave.mp3"))
	var lib: UserMusic = UserMusic.new()
	lib.folder = music
	UserMusic._inst = lib
	check(lib.scan_now(false) == 2 and not lib.has_station(), "two tracks: no Self Radio (the game needs three)")
	check(not GtaAudioScript.wheel_station_names().has(SelfRadio.NAME), "wheel without RADIO_19_USER while the folder has < 3 tracks")
	_copy(FIX + "tone_a_44k_stereo.mp3", music.path_join("NEW WAVE ALTERNAT!VE.. MiX VOL 2.mp3"))
	_copy(FIX + "tone_b_48k_mono.mp3", music.path_join("sub/Ünïcode – ★.mp3"))
	var junk := FileAccess.open(music.path_join("MP3Report.txt"), FileAccess.WRITE)
	junk.store_string("not music")
	junk.close()
	var m4a := FileAccess.open(music.path_join("song.m4a"), FileAccess.WRITE)
	m4a.store_string("....ftypM4A ")
	m4a.close()
	var n := lib.scan_now(false)
	var rels: Array = lib.tracks.map(func(t: Dictionary) -> String: return str(t["rel"]))
	check(n == 4 and lib.has_station(), "four tracks found (%s)" % str(rels))
	check(rels == ["Déjà vu Vol. 1.mp3", "NEW WAVE ALTERNAT!VE.. MiX VOL 2.mp3", "sub/Ünïcode – ★.mp3", "ＳＰＡＣＥ　ＴＲＩＰ Chillwave - Synthwave.mp3"], "folder order (names without case, sub-folders in place)")
	check(lib.skipped == ["song.m4a"], "m4a reported as skipped: %s" % str(lib.skipped))
	check(UserMusic.display(lib.tracks[0]) == ["QuestCity Test Artist", "Tone A (Déjà vu)"] and UserMusic.display(lib.tracks[2]) == ["", "Ünïcode – ★"], "now-playing lines: ID3 artist / title, else the file name")
	var lib2: UserMusic = UserMusic.new()
	lib2.folder = music
	lib2.load_cache()
	check(lib2.tracks.size() == 4, "library kept across starts (%d tracks from the stored scan)" % lib2.tracks.size())
	var full := lib.scan_now(true)
	check(full == 4, "full scan: 4 tracks")
	var names := GtaAudioScript.wheel_station_names()
	check(names[names.size() - 1] == SelfRadio.NAME and names[names.size() - 2] == "RADIO_18_90S_ROCK", "wheel: RADIO_19_USER after RADIO_18_90S_ROCK (%d entries)" % names.size())
	check(GfxText.raw("RADIO_19_USER") == "Self Radio", "the wheel's name text: %s" % GfxText.raw("RADIO_19_USER"))
	await _test_station(lib)
	_test_menu(lib)

func _station(lib: UserMusic, mode: int) -> SelfRadio:
	var r: SelfRadio = SelfRadio.new()
	r.clock = _now
	root.add_child(r)
	r.setup(lib, mode, GtaAudioScript.Radio.load_manifest())
	return r

func _test_station(lib: UserMusic) -> void:
	SelfRadio.reset_state()
	var r := _station(lib, SelfRadio.MODE_SEQUENTIAL)
	r.start()
	check(int(SelfRadio.state["seg"]["track"]) == 0, "Sequential starts at the folder's first file")
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 1500:
		await process_frame
	check(r.stream.played_samples > 30000 and r.music_player.playing, "the station plays the file through its player (%d samples pushed)" % r.stream.played_samples)
	check(r.now_playing() == ["QuestCity Test Artist", "Tone A (Déjà vu)"], "now playing: %s" % str(r.now_playing()))
	r.skip(1)
	check(int(SelfRadio.state["seg"]["track"]) == 1, "next track")
	r.skip(-1)
	check(int(SelfRadio.state["seg"]["track"]) == 0, "previous track")
	# tuned away 7 s: track 0 (6 s) has ended, 1 s into track 1
	r.queue_free()
	clock_ms += 7000
	var r2 := _station(lib, SelfRadio.MODE_SEQUENTIAL)
	r2.start()
	check(int(SelfRadio.state["seg"]["track"]) == 1 and absi(r2.position_ms() - 1000) < 50, "the station ran on while tuned away (track %d, %d ms in)" % [SelfRadio.state["seg"]["track"], r2.position_ms()])
	r2.queue_free()
	# Random: no repeat within the history
	SelfRadio.reset_state()
	var r3 := _station(lib, SelfRadio.MODE_RANDOM)
	var picks: Array = []
	for k in 4:
		picks.append(r3._pick_random())
	var uniq := {}
	for k in picks:
		uniq[k] = true
	check(uniq.size() == 4, "Random: four different tracks before a repeat (%s)" % str(picks))
	r3.queue_free()
	# Radio: no skipping; adverts / news between songs
	SelfRadio.reset_state()
	var r4 := _station(lib, SelfRadio.MODE_RADIO)
	r4._catch_up(clock_ms)
	check(not r4.skip(1), "Radio: no skipping (as the game)")
	var kinds := {}
	var seg: Dictionary = SelfRadio.state["seg"]
	var at := clock_ms
	for k in 30:
		at += int(seg["dur"])
		seg = r4._following(seg, at)
		kinds[seg["kind"]] = int(kinds.get(seg["kind"], 0)) + 1
	check(int(kinds.get("advert", 0)) > 0 and int(kinds.get("music", 0)) > 0, "Radio: songs with advert breaks (%s)" % str(kinds))
	r4.queue_free()
	SelfRadio.reset_state()

func _test_menu(lib: UserMusic) -> void:
	var pm := GfxPauseMenu.new()
	var rows: Array = pm.page_rows("MENU_UNIQUE_ID_SETTINGS_AUDIO")
	var labels: Array = rows.map(func(r: Dictionary) -> String: return str(r["label"]))
	var mode_row: Dictionary = {}
	for r in rows:
		if r["pref"] == "PREF_UR_PLAYMODE":
			mode_row = r
	check(labels.has("Self Radio Mode") and labels.has("Auto-Scan for Music") and labels.has("Perform Quick Scan for Music") and labels.has("Perform Full Scan for Music"), "Audio page rows: %s" % str(labels))
	check(mode_row.get("values", []) == ["Radio", "Sequential", "Random"], "Self Radio Mode values: %s" % str(mode_row.get("values")))
	lib.scanning = "quick"
	var rows2: Array = pm.page_rows("MENU_UNIQUE_ID_SETTINGS_AUDIO")
	var scanning_rows: Array = rows2.filter(func(r: Dictionary) -> bool: return str(r["label"]) == "Self Radio Scanning for Music...")
	check(scanning_rows.size() == 1 and str(scanning_rows[0]["item"].get("flags", "")).contains("InitiallyDisabled"), "while scanning: the greyed 'Scanning for Music...' row")
	lib.scanning = ""
	var prefs := QuestPrefs.get_prefs()
	prefs.set_value("PREF_UR_PLAYMODE", SelfRadio.MODE_RANDOM)
	var again := QuestPrefs.new()
	again.load_all()
	check(again.get_value("PREF_UR_PLAYMODE") == SelfRadio.MODE_RANDOM and SelfRadio.mode_pref() == SelfRadio.MODE_RANDOM, "Self Radio Mode persisted")
	prefs.set_value("PREF_UR_PLAYMODE", SelfRadio.MODE_RADIO)
	pm.free()
# ---------------------------------------------------------------------------
# start-up: the scan never blocks the main thread; the stored scan is used at the next start

func _test_startup() -> void:
	var dir := ProjectSettings.globalize_path("user://selfradio_test/startup_music")
	DirAccess.make_dir_recursive_absolute(dir)
	for f in DirAccess.get_files_at(dir):
		DirAccess.remove_absolute(dir.path_join(f))
	var srcs := [_abs(FIX + "tone_a_44k_stereo.mp3"), _abs(FIX + "tone_b_48k_mono.mp3"),
		ProjectSettings.globalize_path("user://selfradio_test/vbr_no_xing.mp3")]
	for i in 46:
		_copy_abs(srcs[i % 3], dir.path_join("NEW WAVE ALTERNAT!VE.. MiX VOL %d ＳＰＡＣＥ.mp3" % i))
	UserMusic.CACHE_OVERRIDE = "user://selfradio_test/startup_library.json"
	if FileAccess.file_exists(UserMusic.CACHE_OVERRIDE):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(UserMusic.CACHE_OVERRIDE))
	var lib: UserMusic = UserMusic.new()
	lib.candidates = PackedStringArray([dir])
	lib.folder = dir
	lib.load_cache()
	var read0 := Mp3Info.bytes_read
	var t0 := Time.get_ticks_usec()
	var started := lib.scan(false)
	var call_us := Time.get_ticks_usec() - t0
	check(started and call_us < 20000, "starting the scan costs the main thread %.2f ms (thread does the rest)" % (call_us / 1000.0))
	var max_gap := 0
	var last := Time.get_ticks_msec()
	var frames := 0
	while not lib.scanning.is_empty() and Time.get_ticks_msec() - t0 / 1000 < 60000:
		await process_frame
		var now := Time.get_ticks_msec()
		max_gap = maxi(max_gap, now - last)
		last = now
		frames += 1
	check(lib.tracks.size() == 46, "46 tracks found by the background scan (%d frames ran meanwhile, longest frame %d ms; scan %s ms)" % [frames, max_gap, lib.last_scan.get("ms")])
	check(max_gap < 100, "frames kept running during the scan (longest %d ms)" % max_gap)
	var per_file := float(Mp3Info.bytes_read - read0) / 46.0
	check(per_file <= 65536 + 128 + 1024, "quick scan reads only the headers: %.0f bytes per file" % per_file)
	var walked := lib.tracks.filter(func(t: Dictionary) -> bool: return not bool(t["exact"]))
	check(walked.size() > 0, "VBR files without a Xing frame are estimated, not walked, by the quick scan (%d)" % walked.size())
	check(FileAccess.file_exists(UserMusic.CACHE_OVERRIDE), "library stored")
	# the next start: the station is there from the stored scan, the quick scan reads nothing
	var lib2: UserMusic = UserMusic.new()
	lib2.candidates = PackedStringArray([dir])
	lib2.folder = dir
	lib2.load_cache()
	check(lib2.has_station() and lib2.tracks.size() == 46, "next start: 46 tracks from the stored scan before any scan")
	read0 = Mp3Info.bytes_read
	lib2.scan_now(false)
	check(int(lib2.last_scan.get("read", -1)) == 0 and int(lib2.last_scan.get("cached", 0)) == 46 and Mp3Info.bytes_read == read0, "next start's quick scan: 0 files read, 46 unchanged (%s)" % str(lib2.last_scan))
	# a folder that cannot be listed keeps the stored library
	lib2.candidates = PackedStringArray([dir + "_missing"])
	lib2.scan_now(false)
	check(lib2.tracks.size() == 46 and not str(lib2.last_scan.get("error", "")).is_empty(), "unlistable folder: library kept (%s)" % lib2.last_scan.get("error"))

func _copy_abs(src: String, dst: String) -> void:
	var w := FileAccess.open(dst, FileAccess.WRITE)
	w.store_buffer(FileAccess.get_file_as_bytes(src))
	w.close()