extends SceneTree
## Memory in play (11-11), synthetic:
##  * VmaCfgGuard: the renderer allocator's A/B file (user://qc_vma.cfg) is parsed as the engine patch parses it, what
##    it changes against the project is named, a fresh file is kept, one older than two days is renamed to .expired,
##    `keep=1` and QC_OLD_VMA_CFG=1 keep it.
##  * InteriorLightsPack: an entry's lights packed and decoded give the same values and types, count() without a
##    decode, entries that keep "lights" (prototypes, the tests') read as before, QC_OLD_INTERIOR_LIGHTS=1 packs
##    nothing; with the game's interiors.json (skipped without it): every entry's lights equal after the pack, the
##    sizes before / after and the slowest decode; ScriptHost.streamed_interiors() carries no lights.
##  * FrameProbe's pipeline-counter thread stops and joins (the quit), and starts again when asked.
## Run: Godot --headless --path . --script res://scripts/core/tests/test_mem_play_1111.gd

const Guard := preload("res://scripts/core/vma_cfg_guard.gd")
const LightsPack := preload("res://scripts/world/interior_lights_pack.gd")
const MemDeep := preload("res://scripts/core/mem_deep.gd")
var fails := 0

func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
	print("[test_mem_play] %s %s" % ["ok  " if ok else "FAIL", what])

func _initialize() -> void:
	_vma_cfg()
	_interior_lights()
	_pipe_sampler()
	print("[test_mem_play] %s (%d failures)" % ["PASS" if fails == 0 else "FAIL", fails])
	quit(1 if fails > 0 else 0)

func _write(path: String, text: String) -> void:
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(text)
	f.close()

func _vma_cfg() -> void:
	var cfg := Guard.parse("block_mb=256\nfree_empty=0\n")
	check(int(cfg.get("block_mb", -1)) == 256 and cfg.get("free_empty", true) == false and not cfg.has("keep"), "the 11-01 session A file parses: %s" % [cfg])
	check(Guard.differs(cfg, 64, true) == "block 256 MB instead of 64, empty blocks kept instead of freed", "named against the project: %s" % Guard.differs(cfg, 64, true))
	check(Guard.differs(Guard.parse("block_mb=64\nfree_empty=1"), 64, true) == "", "a file that sets the project's values changes nothing")
	check(Guard.differs(Guard.parse("block_mb=16\n"), 64, true) == "block 16 MB instead of 64", "block_mb=16 alone: %s" % Guard.differs(Guard.parse("block_mb=16\n"), 64, true))
	check(Guard.parse("block_mb=16\r\nkeep=1\r\n").get("keep", false) == true, "keep=1 read (CRLF lines too)")
	var dir := ProjectSettings.globalize_path("res://build/test_mem_play_1111")   # (the checkout's build folder: gitignored, not on C:)
	DirAccess.make_dir_recursive_absolute(dir)
	var p := dir + "/qc_vma.cfg"
	for f in ["qc_vma.cfg", "qc_vma.cfg.expired"]:
		if FileAccess.file_exists(dir + "/" + f):
			DirAccess.remove_absolute(dir + "/" + f)
	check(Guard.check(p) == "", "no file: nothing")
	_write(p, "block_mb=256\nfree_empty=0\n")
	var now := int(Time.get_unix_time_from_system())
	check(Guard.check(p, now + 3600, false) == "kept" and FileAccess.file_exists(p), "an hour old: kept")
	check(Guard.check(p, now + 3 * 86400, true) == "kept" and FileAccess.file_exists(p), "three days old with QC_OLD_VMA_CFG=1: kept")
	check(Guard.check(p, now + 3 * 86400, false) == "expired" and not FileAccess.file_exists(p) and FileAccess.file_exists(p + ".expired"),
		"three days old: renamed to .expired")
	check(FileAccess.get_file_as_string(p + ".expired") == "block_mb=256\nfree_empty=0\n", "the expired copy keeps its lines")
	_write(p, "block_mb=16\nkeep=1\n")
	check(Guard.check(p, now + 30 * 86400, false) == "kept" and FileAccess.file_exists(p), "thirty days old with keep=1: kept")
	_write(p, "block_mb=16\n")
	check(Guard.check(p, now + 30 * 86400, false) == "expired" and not FileAccess.file_exists(p), "a second expiry replaces the earlier .expired copy")
	DirAccess.remove_absolute(p + ".expired")
	DirAccess.remove_absolute(dir)

func _light(i: int) -> Dictionary:
	return {"pos": [1.5 * i, -2.25, 3.0], "color": [255, 240, 200], "intensity": 2.5 + i, "falloff": 6.0, "type": "point",
		"flags": 1024 + i, "hours": 16777215, "name": "l%d" % i, "nested": {"a": [1, 2.0, "x"], "on": true}}

func _interior_lights() -> void:
	var was: bool = LightsPack.old
	LightsPack.old = false
	var ls: Array = []
	for i in 40:
		ls.append(_light(i))
	var ref: Array = ls.duplicate(true)
	var e := {"name": "a", "lights": ls}
	var empty := {"name": "b", "lights": []}
	var none := {"name": "c"}
	check(LightsPack.pack([e, empty, none, 5]) == 1, "one of three entries has lights to pack (a non-entry is passed over)")
	check(not e.has("lights") and e.has(LightsPack.KEY), "the packed entry holds no lights array")
	check(empty.has("lights") and not empty.has(LightsPack.KEY) and not none.has(LightsPack.KEY), "an empty list and an entry without lights stay as they are")
	check(LightsPack.count(e) == 40 and LightsPack.count(empty) == 0 and LightsPack.count(none) == 0, "count() without a decode")
	var d0: int = LightsPack.decodes
	var got: Array = LightsPack.lights(e)
	check(got == ref and LightsPack.decodes == d0 + 1, "the decoded lights equal the parsed ones")
	var same_types := true
	for i in got.size():
		for k in ref[i]:
			same_types = same_types and typeof(got[i][k]) == typeof(ref[i][k])
		same_types = same_types and typeof(got[i]["pos"][0]) == TYPE_FLOAT and typeof(got[i]["color"][0]) == TYPE_INT
	check(same_types, "with the same types (ints stay ints, floats floats)")
	got.sort_custom(func(a, b): return float(a["intensity"]) > float(b["intensity"]))
	check(LightsPack.lights(e) == ref, "a caller sorting its copy leaves the entry's lights in order")
	var plain := {"name": "p", "lights": [_light(1)]}
	check(LightsPack.lights(plain) == [_light(1)] and LightsPack.count(plain) == 1 and LightsPack.lights(none).is_empty(), "an unpacked entry reads as before")
	LightsPack.old = true
	var e2 := {"name": "o", "lights": [_light(2)]}
	check(LightsPack.pack([e2]) == 0 and e2.has("lights"), "QC_OLD_INTERIOR_LIGHTS=1 packs nothing")
	LightsPack.old = false
	# the game's file
	var path := "res://gamedata/quest/interiors.json"
	if not FileAccess.file_exists(path):
		print("[test_mem_play] skip the game's interiors.json (no game files)")
	else:
		var doc = JSON.parse_string(FileAccess.get_file_as_string(path))
		var ents: Array = doc["interiors"]
		var refs: Array = []
		for x in ents:
			refs.append((x.get("lights", []) as Array).duplicate(true))
		var before := MemDeep.size_of(ents)
		var n: int = LightsPack.pack(ents)
		var after := MemDeep.size_of(ents)
		var ok := true
		var worst := 0
		var worst_n := 0
		for i in ents.size():
			var t0 := Time.get_ticks_usec()
			var l: Array = LightsPack.lights(ents[i])
			var us := Time.get_ticks_usec() - t0
			if us > worst:
				worst = us
				worst_n = l.size()
			ok = ok and l == refs[i] and LightsPack.count(ents[i]) == (refs[i] as Array).size()
		check(ok and n > 0, "the game's %d interiors (%d with lights): every entry's lights equal after the pack" % [ents.size(), n])
		check(after[0] < before[0] * 0.4, "held %.1f MB in %dk allocations -> %.1f MB in %dk; the slowest decode %.2f ms (%d lights)" % [
			before[0] / 1048576.0, before[1] / 1000, after[0] / 1048576.0, after[1] / 1000, worst / 1000.0, worst_n])
	if FileAccess.file_exists(ScriptHost.STREAMED_INTERIORS):
		ScriptHost._streamed_interiors = null
		var si: Array = ScriptHost.streamed_interiors()
		var with := 0
		for x in si:
			if x is Dictionary and x.has("lights"):
				with += 1
		var sz := MemDeep.size_of(si)
		check(si.size() > 0 and with == 0, "ScriptHost.streamed_interiors(): %d entries, none carries lights (%.1f MB in %dk allocations)" % [si.size(), sz[0] / 1048576.0, sz[1] / 1000])
		check(si[0].has("rooms") and si[0].has("aabb") and si[0].has("xf") and si[0].has("centre"), "its entries keep rooms, aabb, xf and centre")
		ScriptHost._streamed_interiors = null
	else:
		print("[test_mem_play] skip ScriptHost's interiors (no game files)")
	LightsPack.old = was

func _pipe_sampler() -> void:
	if FrameProbe.OLD_PIPE_READ:
		print("[test_mem_play] skip the sampler thread (QC_OLD_PIPE_READ=1)")
		return
	FrameProbe.stop_pipe_sampler()
	FrameProbe.start_pipe_sampler()
	var n0: int = FrameProbe.pipe_samples
	OS.delay_msec(120)
	check(FrameProbe._pipe_th != null and FrameProbe.pipe_samples > n0, "the sampler thread runs (%d samples in 120 ms)" % (FrameProbe.pipe_samples - n0))
	var t0 := Time.get_ticks_msec()
	FrameProbe.stop_pipe_sampler()
	var n1: int = FrameProbe.pipe_samples
	OS.delay_msec(60)
	check(FrameProbe._pipe_th == null and FrameProbe.pipe_samples == n1 and Time.get_ticks_msec() - t0 < 1000, "stopped and joined: no sample after it")
	check(FrameProbe.pipelines_by_source().size() == 5, "the counters are still read (directly) without the thread")
	FrameProbe.start_pipe_sampler()
	OS.delay_msec(60)
	check(FrameProbe._pipe_th != null and FrameProbe.pipe_samples > n1, "it starts again when asked")
	if OS.get_environment("QC_STALL_WATCH") != "0":
		FrameProbe.start_watchdog()
		check(FrameProbe._wd != null, "the stall watchdog's thread runs")
		t0 = Time.get_ticks_msec()
		FrameProbe.stop_pipe_sampler()
		check(FrameProbe._wd == null and FrameProbe._pipe_th == null and Time.get_ticks_msec() - t0 < 500,
			"both threads stopped and joined in %d ms" % (Time.get_ticks_msec() - t0))
	FrameProbe.stop_pipe_sampler()
