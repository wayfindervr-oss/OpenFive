extends SceneTree
## Loader jam and vehicle-entry freeze (10-30), synthetic (no game files; converter/FORMATS.md section of that name):
##  * ClipFeed: warm-up files fed to the loader threads a few at a time (LOADING_IN_FLIGHT behind the loading screen,
##    PLAY_IN_FLIGHT in play), urgent ones at once, each its own threaded request (no pool job holds a thread), taken
##    when in; now() never waits on the loader queue (queued: read here; in flight with every loader thread held: read
##    past it);
##  * XrView: the planes / in-frustum / unproject maths against Camera3D's own (the same Projection::
##    get_projection_planes and unproject the XR camera uses, from a cached projection);
##  * loader jam 11-01: with every low-priority loader thread held, LoaderWatch's critical lane still loads (capped,
##    the rest to the low FIFO), car entry's audio-bank read (GtaAudioBank.stream of a prefetch still queued) returns
##    at once, the [loader] line names each owner's depth; PckDir reads a pack's directory and the binary clips pack is
##    mounted over a newer text pack with the same clips, not over one whose clips differ.
## The game-files repro of the jam itself: tools/load_jam.ps1 (scripts/capture/load_jam.gd).
## Run: Godot --headless --path . --script res://scripts/tests/test_load_jam.gd

var fails := 0

func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
	print("[test_load_jam] %s %s" % ["ok  " if ok else "FAIL", what])

func _init() -> void:
	_run.call_deferred()

func _frames(n: int) -> void:
	for i in n:
		await process_frame

func _clip(path: String, len_s: float) -> void:
	var a := Animation.new()
	a.length = len_s
	a.add_track(Animation.TYPE_VALUE)
	a.track_set_path(0, NodePath(".:position"))
	for k in 400:
		a.track_insert_key(0, k * 0.005, Vector3(k, 0, 0))
	ResourceSaver.save(a, path)

## With QC_ANIMS_BIN_PCK=<questcity_anims_bin.pck> (converter/godot/anims_bin.gd + pack_dir.gd --src) and the game
## files: the remapped binary clips load under their .tres paths and equal the text ones (every track's keys).
func _binary_clips() -> void:
	var pck := OS.get_environment("QC_ANIMS_BIN_PCK")
	var probe := ["res://gamedata/anims/veh@std@ds@base/sit.tres", "res://gamedata/anims/veh@std@ds@enter_exit/get_in.tres",
		"res://gamedata/weapons/anims/dam_ko_shot/ko_back_01.tres"]
	if pck == "" or not FileAccess.file_exists(pck) or not ResourceLoader.exists(probe[0]):
		print("[test_load_jam] (binary clips: SKIP, no QC_ANIMS_BIN_PCK or no game files)")
		return
	var text := {}
	var t_text := 0
	for p: String in probe:
		var t0 := Time.get_ticks_usec()
		text[p] = ResourceLoader.load(p, "Animation", ResourceLoader.CACHE_MODE_IGNORE)
		t_text += Time.get_ticks_usec() - t0
	check(ProjectSettings.load_resource_pack(pck), "binary clips pack mounted")
	var t_bin := 0
	for p: String in probe:
		check(FileAccess.file_exists(p + ".remap"), "%s has its remap" % p.get_file())
		var t0 := Time.get_ticks_usec()
		var b := ResourceLoader.load(p, "Animation", ResourceLoader.CACHE_MODE_IGNORE) as Animation
		t_bin += Time.get_ticks_usec() - t0
		var a := text[p] as Animation
		var same := a != null and b != null and a.length == b.length and a.get_track_count() == b.get_track_count()
		if same:
			for ti in a.get_track_count():
				same = same and a.track_get_path(ti) == b.track_get_path(ti) and a.track_get_type(ti) == b.track_get_type(ti) \
					and a.track_get_key_count(ti) == b.track_get_key_count(ti)
				if same and a.track_get_key_count(ti) > 0:
					var k := a.track_get_key_count(ti) - 1
					same = same and a.track_get_key_time(ti, k) == b.track_get_key_time(ti, k) \
						and str(a.track_get_key_value(ti, k)) == str(b.track_get_key_value(ti, k))
		check(same, "%s: the binary clip equals the text one (%d tracks)" % [p.get_file(), a.get_track_count() if a else -1])
	print("[test_load_jam] text %.1f ms, binary %.1f ms for the %d clips" % [t_text / 1000.0, t_bin / 1000.0, probe.size()])

## Memory round 10-31 (the clothes store's 48.7 s frame): a script's clip dictionary streams through ClipFeed;
## ClipDicts.ready (HAS_ANIM_DICT_LOADED) is false until every clip is in, nothing is read on the main thread, and
## REMOVE_ANIM_DICT lets the clips go (also those still coming in).
func _script_dicts(dir: String) -> void:
	var clips := {}
	var files: Array = []
	for i in 5:
		var p := "%s/d%02d.tres" % [dir, i]
		_clip(p, 2.0 + i)
		clips["clip_%d" % i] = {"file": p, "length": 2.0 + i}
		files.append(p)
	var clips2 := {}
	var files2: Array = []
	for i in 3:
		var p := "%s/e%02d.tres" % [dir, i]
		_clip(p, 1.0)
		clips2["e_%d" % i] = {"file": p, "length": 1.0}
		files2.append(p)
	ClipDicts.reset()
	ClipDicts._loaded = true
	ClipDicts._index = {"qc_test@shop": {"clips": clips}, "qc_test@gone": {"clips": clips2}}
	var now0: int = ClipFeed.stats["now"]
	ClipDicts.request("QC_TEST@SHOP", 77)
	check(not ClipDicts.ready("qc_test@shop"), "a requested dictionary is not loaded at once")
	check(files.all(func(p: String) -> bool: return ClipFeed.state(p) != ClipFeed.NONE), "its clips are in the feed")
	ClipFeed.pump()
	check(ClipFeed._inflight.size() <= ClipFeed.PLAY_IN_FLIGHT, "fed a few at a time (%d in flight)" % ClipFeed._inflight.size())
	var t0 := Time.get_ticks_msec()
	var frames := 0
	while not ClipDicts.ready("qc_test@shop") and Time.get_ticks_msec() - t0 < 10000:
		ClipFeed.pump()
		frames += 1
		await process_frame
	check(ClipDicts.ready("qc_test@shop") and frames > 0, "loaded once every clip has streamed in (%d frames)" % frames)
	var lib := ClipDicts.library("qc_test@shop")
	check(lib.get_animation_list().size() == 5 and is_equal_approx(lib.get_animation("clip_4").length, 6.0),
		"the library holds every clip (%d)" % lib.get_animation_list().size())
	check(ClipFeed.stats["now"] == now0, "nothing read on the main thread (ClipFeed.now %d -> %d)" % [now0, ClipFeed.stats["now"]])
	ClipDicts.release("qc_test@shop", 12)
	check(ClipDicts._anims.has("qc_test@shop/clip_0"), "another owner's release leaves it")
	ClipDicts.release("qc_test@shop", 77)
	check(not ClipDicts._anims.has("qc_test@shop/clip_0") and not ClipDicts._libs.has("qc_test@shop") and ClipDicts.requested_count() == 0,
		"REMOVE_ANIM_DICT by its owner lets the clips go")
	# released while still streaming: nothing is kept for it when its files come in
	ClipDicts.request("qc_test@gone", 5)
	ClipFeed.pump()
	ClipDicts.release_all(5)
	await _pump_until(files2, 10000)
	for i in 30:
		ClipFeed.pump()
		await process_frame
	check(files2.all(func(p: String) -> bool: return ClipFeed.state(p) == ClipFeed.NONE) and ClipFeed._discard.is_empty(),
		"a dictionary released while streaming leaves nothing in the feed")
	check(not ClipDicts.ready("qc_test@nothing"), "an unknown dictionary is never loaded")
	ClipDicts.reset()

## Loader jam 11-01 (converter/FORMATS.md "Loader jam 11-01: the binary clips pack turned off").
func _jam_1101(dir: String) -> void:
	# a collision-like resource for the critical lane, and plain ones for the low FIFO
	var crit: Array = []
	for i in 3:
		var p := "%s/k%02d.tres" % [dir, i]
		var sh := BoxShape3D.new()
		sh.size = Vector3(1 + i, 2, 3)
		ResourceSaver.save(sh, p)
		crit.append(p)
	var low := "%s/low.tres" % dir
	_clip(low, 7.0)
	var hold := [true]
	var busy: Array = []
	var n := maxi(int(ProjectSettings.get_setting("threading/worker_pool/max_threads", -1)), OS.get_processor_count()) * 2
	for i in n:
		busy.append(LoaderWatch.add_task(func() -> void:
			while hold[0]:
				OS.delay_msec(2), false, "test busy"))
	await _frames(3)
	check(LoaderWatch.request(low, "Animation") == OK, "a load on the low FIFO requested")
	var served0 := LoaderWatch.crit_served
	var over0 := LoaderWatch.crit_overflow
	for p: String in crit:
		LoaderWatch.request_critical(p)
	check(LoaderWatch.crit_served - served0 == LoaderWatch.CRITICAL_MAX and LoaderWatch.crit_overflow - over0 == 1,
		"critical lane: %d served, the one over the cap to the low FIFO (served +%d, overflow +%d)" % [
		LoaderWatch.CRITICAL_MAX, LoaderWatch.crit_served - served0, LoaderWatch.crit_overflow - over0])
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 3000 and not crit.slice(0, 2).all(func(p: String) -> bool:
			return LoaderWatch.status(p) == ResourceLoader.THREAD_LOAD_LOADED):
		await process_frame
	var crit_ms := Time.get_ticks_msec() - t0
	check(crit.slice(0, 2).all(func(p: String) -> bool: return LoaderWatch.status(p) == ResourceLoader.THREAD_LOAD_LOADED),
		"the critical loads are in while every low-priority thread is held (%d ms)" % crit_ms)
	check(LoaderWatch.status(low) == ResourceLoader.THREAD_LOAD_IN_PROGRESS and LoaderWatch.status(crit[2]) == ResourceLoader.THREAD_LOAD_IN_PROGRESS,
		"the low FIFO's loads (and the overflow) still wait behind the bulk")
	var k0 := LoaderWatch.take(crit[0]) as BoxShape3D
	check(k0 != null and k0.size.is_equal_approx(Vector3(1, 2, 3)) and LoaderWatch.status(crit[0]) != ResourceLoader.THREAD_LOAD_LOADED,
		"take() hands the critical load over and it leaves the lane")
	# the [loader] line: the lanes, the queued jobs by owner, the notes
	LoaderWatch.notes["clips"] = "binary"
	var line := LoaderWatch.report()
	check(line.contains("| lanes: crit ") and line.contains("queued jobs: test busy") and line.contains("clips binary"),
		"the [loader] line has the lanes, the queued jobs by owner and the notes")
	LoaderWatch.notes.erase("clips")
	check(LoaderWatch.owner_of("res://gamedata/quest/m/s39935c.res") == "world" and LoaderWatch.owner_of("res://gamedata/population/anims/move_m_generic/idle.tres") == "pop.anims" \
		and LoaderWatch.owner_of("res://gamedata/anims/veh@std@ds@enter_exit/get_in.tres") == "veh" and LoaderWatch.owner_of("res://gamedata/quest_extras/m/x.res") == "online" \
		and LoaderWatch.owner_of("res://gamedata/population/peds/a/tex/b.png") == "pop", "owners from the paths")
	# car entry's door sound: its prefetch is queued behind the held threads; stream() takes it over, no wait
	var snd := "qc_test_jam/door_open_%d.wav" % Time.get_ticks_usec()
	GtaAudioBank.prefetch(snd)
	var taken0 := GtaAudioBank.taken_over
	var ts := Time.get_ticks_usec()
	GtaAudioBank.stream(snd)
	var stream_ms := (Time.get_ticks_usec() - ts) / 1000.0
	check(stream_ms < 500.0 and GtaAudioBank.taken_over == taken0 + 1,
		"car entry's audio-bank read does not wait for the jammed queue (%.1f ms, taken over %d)" % [stream_ms, GtaAudioBank.taken_over - taken0])
	check(GtaAudioBank.is_ready(snd), "and the bank answers ready afterwards")
	hold[0] = false
	for id in busy:
		WorkerThreadPool.wait_for_task_completion(id)
	t0 = Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 5000 and (LoaderWatch.status(low) == ResourceLoader.THREAD_LOAD_IN_PROGRESS \
			or LoaderWatch.status(crit[2]) == ResourceLoader.THREAD_LOAD_IN_PROGRESS):
		await process_frame
	var a := LoaderWatch.take(low) as Animation
	check(a != null and is_equal_approx(a.length, 7.0) and LoaderWatch.take(crit[1]) != null and LoaderWatch.take(crit[2]) != null,
		"the queued loads finish once the bulk is done")
	GtaAudioBank.trim_pending()
	check(GtaAudioBank._orphans.is_empty(), "the taken-over prefetch's task released")

	# -- PckDir and the binary clips' mount check
	var txt_a := "%s/a.tres" % dir
	var txt_b := "%s/b.tres" % dir
	_clip(txt_a, 1.5)
	_clip(txt_b, 2.5)
	var ra := "res://gamedata/qc_test/anims/a.tres"
	var rb := "res://gamedata/qc_test/anims/b.tres"
	var md5a := FileAccess.get_md5(txt_a)
	var md5b := FileAccess.get_md5(txt_b)
	var man := "%s/sources.txt" % dir
	var mf := FileAccess.open(man, FileAccess.WRITE)
	mf.store_string("%s %s\n%s %s\n" % [ra, md5a, rb, md5b])
	mf.close()
	var pdir := ProjectSettings.globalize_path(dir)
	var bin := pdir.path_join("bin.pck")
	var bin_old := pdir.path_join("old").path_join("bin.pck")
	DirAccess.make_dir_recursive_absolute(bin_old.get_base_dir())
	DirAccess.make_dir_recursive_absolute(pdir.path_join("bad"))
	var pk := PCKPacker.new()
	pk.pck_start(bin)
	pk.add_file("res://gamedata/qc_test/anims/a.tres.remap", txt_a)
	pk.add_file(PckDir.ANIMS_BIN_MANIFEST, man)
	pk.flush()
	pk = PCKPacker.new()
	pk.pck_start(bin_old)
	pk.add_file("res://gamedata/qc_test/anims/a.tres.remap", txt_a)
	pk.flush()
	DirAccess.make_dir_recursive_absolute(pdir.path_join("sup"))
	for b in [pdir.path_join("bad").path_join("bin.pck"), pdir.path_join("sup").path_join("bin.pck")]:
		pk = PCKPacker.new()
		pk.pck_start(b)
		pk.add_file(PckDir.ANIMS_BIN_MANIFEST, man)
		pk.flush()
	var d := PckDir.read(bin)
	check(PckDir.last_ok and d.has(PckDir.ANIMS_BIN_MANIFEST) and d.has("res://gamedata/qc_test/anims/a.tres.remap"),
		"PckDir reads a pack's directory (%d files)" % d.size())
	check(str(d.get("res://gamedata/qc_test/anims/a.tres.remap", [0, 0, ""])[2]) == md5a, "with each file's MD5")
	check(PckDir.anims_bin_manifest(bin).get(rb, "") == md5b, "the binary pack's sources manifest read without mounting it")
	OS.delay_msec(1100)   # (file times in seconds: the text packs are newer)
	for where in [pdir, pdir.path_join("old"), pdir.path_join("bad"), pdir.path_join("sup")]:
		pk = PCKPacker.new()
		pk.pck_start(where.path_join("qc_text.pck"))
		pk.add_file(ra, txt_a)
		if where.ends_with("bad") or where.ends_with("sup"):
			pk.add_file(rb, txt_a)   # b re-exported: differs from the binaries' sources
		else:
			pk.add_file(rb, txt_b)
		pk.flush()
	pk = PCKPacker.new()
	pk.pck_start(pdir.path_join("sup").path_join("qc_text_delta.pck"))
	pk.add_file(rb, txt_b)   # the delta after it carries b as the binaries were made from
	pk.flush()
	var why_sup: String = PckDir.anims_bin_stale(pdir.path_join("sup").path_join("bin.pck"), ["qc_text.pck", "qc_text_delta.pck"])
	check(why_sup == "", "a base pack's clip superseded by its delta's is no difference (%s)" % why_sup)
	var why_same: String = PckDir.anims_bin_stale(bin, ["qc_text.pck"])
	var why_old: String = PckDir.anims_bin_stale(bin_old, ["qc_text.pck"])
	var why_bad: String = PckDir.anims_bin_stale(pdir.path_join("bad").path_join("bin.pck"), ["qc_text.pck"])
	check(why_same == "", "a newer text pack with the same clips leaves the binary clips mounted (%s)" % why_same)
	check(why_bad.contains("differ") and why_bad.contains("qc_test/anims/b.tres"), "one whose clip differs turns them off (%s)" % why_bad)
	check(why_old.contains("without a sources manifest"), "a binary pack without the manifest: the file-time rule (%s)" % why_old)
	_jam_done = true

var _jam_done := false

const PckDir := preload("res://scripts/core/pck_dir.gd")

func _pump_until(paths: Array, limit_ms: int) -> int:
	var t0 := Time.get_ticks_msec()
	var worst := 0
	while paths.any(func(p: String) -> bool: return ClipFeed.pending(p)) and Time.get_ticks_msec() - t0 < limit_ms:
		ClipFeed.pump()
		worst = maxi(worst, ClipFeed._inflight.size())
		await process_frame
	return worst

func _run() -> void:
	var dir := "user://test_load_jam"
	DirAccess.make_dir_recursive_absolute(dir)
	var paths: Array = []
	for i in 12:
		var p := "%s/c%02d.tres" % [dir, i]
		_clip(p, 1.0 + i)
		paths.append(p)

	# -- the throttle behind the loading screen, then in play
	Engine.set_meta(&"qc_world_loading", true)
	ClipFeed.want(paths.slice(0, 6))
	check(ClipFeed._inflight.is_empty() and ClipFeed.backlog() == 6, "want() only queues (nothing on the loader threads yet)")
	ClipFeed.pump()
	check(ClipFeed._inflight.size() <= ClipFeed.LOADING_IN_FLIGHT, "behind the loading screen at most %d in flight (%d)" % [
		ClipFeed.LOADING_IN_FLIGHT, ClipFeed._inflight.size()])
	var worst := await _pump_until(paths.slice(0, 6), 10000)
	check(worst <= ClipFeed.LOADING_IN_FLIGHT, "never more than %d in flight while loading (worst %d)" % [ClipFeed.LOADING_IN_FLIGHT, worst])
	var ok := true
	for i in 6:
		var a := ClipFeed.take(paths[i]) as Animation
		ok = ok and a != null and is_equal_approx(a.length, 1.0 + i)
	check(ok, "the six files came in and were taken")
	check(ClipFeed.state(paths[0]) == ClipFeed.NONE, "a taken file leaves the feed")
	Engine.set_meta(&"qc_world_loading", false)
	ClipFeed.want(paths.slice(6, 12))
	ClipFeed.pump()
	check(ClipFeed._inflight.size() <= ClipFeed.PLAY_IN_FLIGHT and ClipFeed._inflight.size() > ClipFeed.LOADING_IN_FLIGHT,
		"in play up to %d in flight (%d)" % [ClipFeed.PLAY_IN_FLIGHT, ClipFeed._inflight.size()])
	await _pump_until(paths.slice(6, 12), 10000)
	for i in range(6, 12):
		ClipFeed.take(paths[i])

	# -- urgent: requested at once, ahead of the queue
	var u: Array = []
	for i in 3:
		var p := "%s/u%02d.tres" % [dir, i]
		_clip(p, 2.0)
		u.append(p)
	var q: Array = []
	for i in 3:
		var p := "%s/q%02d.tres" % [dir, i]
		_clip(p, 3.0)
		q.append(p)
	ClipFeed.want(q)
	ClipFeed.want(u, "Animation", true)
	check(u.all(func(p: String) -> bool: return ClipFeed.state(p) != ClipFeed.QUEUED), "urgent files requested at once")
	check(q.all(func(p: String) -> bool: return ClipFeed.state(p) == ClipFeed.QUEUED), "the others still queued")

	# -- now(): every loader thread held busy; a queued file and an in-flight one are read without waiting
	var hold := [true]
	var busy: Array = []
	var n := maxi(int(ProjectSettings.get_setting("threading/worker_pool/max_threads", -1)), OS.get_processor_count()) * 2
	for i in n:
		busy.append(WorkerThreadPool.add_task(func() -> void:
			while hold[0]:
				OS.delay_msec(2), false, "test busy"))
	await _frames(2)
	var f1 := "%s/n1.tres" % dir
	var f2 := "%s/n2.tres" % dir
	_clip(f1, 4.0)
	_clip(f2, 5.0)
	ClipFeed.want([f1])
	ClipFeed.want([f2], "Animation", true)
	var t0 := Time.get_ticks_msec()
	var a1 := ClipFeed.now(f1) as Animation
	var a2 := ClipDicts.load_now(f2)
	var ms := Time.get_ticks_msec() - t0
	check(a1 != null and is_equal_approx(a1.length, 4.0), "now() reads a queued file here")
	check(a2 != null and is_equal_approx(a2.length, 5.0), "ClipDicts.load_now reads a file in flight in the feed past the queue")
	check(ms < 2000, "neither waited on the held loader threads (%d ms)" % ms)
	check(ClipFeed.state(f1) == ClipFeed.NONE, "the queued file left the queue")
	hold[0] = false
	for id in busy:
		WorkerThreadPool.wait_for_task_completion(id)
	await _pump_until(u + q + [f2], 10000)
	check(ClipFeed.backlog() == 0, "the feed drained (%d left)" % ClipFeed.backlog())

	await _script_dicts(dir)
	await _jam_1101(dir)
	check(_jam_done, "the loader jam 11-01 checks all ran (no script error part way)")

	# -- XrView: Projection::get_projection_planes and unproject from a projection, against Camera3D's own
	var vp := SubViewport.new()
	vp.size = Vector2i(800, 600)
	root.add_child(vp)
	var cam := Camera3D.new()
	cam.fov = 70.0
	cam.near = 0.05
	cam.far = 900.0
	vp.add_child(cam)
	cam.global_transform = Transform3D(Basis(Vector3(0.2, 1, 0.1).normalized(), 0.7), Vector3(12, 3, -40))
	await _frames(1)
	var mine := XrView._planes(cam.get_camera_projection(), cam.get_camera_transform())
	var theirs := cam.get_frustum()
	var same := mine.size() == theirs.size()
	for i in mini(mine.size(), theirs.size()):
		same = same and (mine[i] as Plane).normal.is_equal_approx(theirs[i].normal) and absf((mine[i] as Plane).d - theirs[i].d) < 1e-3
	check(same, "frustum planes equal Camera3D.get_frustum's (%d planes)" % mine.size())
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	var agree := 0
	var inside := 0
	for i in 500:
		var p := cam.global_position + Vector3(rng.randf_range(-60, 60), rng.randf_range(-30, 30), rng.randf_range(-60, 60))
		var m := true
		for pl in mine:
			if (pl as Plane).is_point_over(p):
				m = false
		agree += 1 if m == cam.is_position_in_frustum(p) else 0
		inside += 1 if m else 0
	check(agree == 500 and inside > 20, "in-frustum agrees on 500 points (%d agree, %d inside)" % [agree, inside])
	var wp := cam.global_position - cam.global_basis.z * 30.0 + cam.global_basis.x * 4.0 + cam.global_basis.y * 2.0
	var l := cam.get_camera_transform().affine_inverse() * wp
	var c: Vector4 = cam.get_camera_projection() * Vector4(l.x, l.y, l.z, 1.0)
	var nd := Vector3(c.x, c.y, c.z) / c.w
	var sz := Vector2(vp.size)
	var uv := Vector2((nd.x * 0.5 + 0.5) * sz.x, (-nd.y * 0.5 + 0.5) * sz.y)
	check(uv.distance_to(cam.unproject_position(wp)) < 0.5, "unproject maths equal Camera3D.unproject_position's (%s vs %s)" % [uv, cam.unproject_position(wp)])
	check(XrView.in_frustum(cam, wp) == cam.is_position_in_frustum(wp) and XrView.frustum(cam).size() == 6,
		"a plain camera answers through its own methods")
	vp.queue_free()
	Engine.remove_meta(&"qc_world_loading")
	_binary_clips()
	print("[test_load_jam] %s" % ("PASS" if fails == 0 else "FAIL (%d)" % fails))
	quit(0 if fails == 0 else 1)
