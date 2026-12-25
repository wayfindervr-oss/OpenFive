extends Node
## The cases of test_small_freezes_1224.gd (see there).

const REL := "test/qc_gun_1224.glb"

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func run() -> int:
	var was := FrameProbe.installed
	FrameProbe.installed = true   # (as in the game: frames to spread over)
	var only := OS.get_environment("QC_CASE")   # (one case alone)
	if only in ["", "guns"]:
		_cache_use()
		await _guns()
	if only in ["", "lod"]:
		await _ped_lod()
	if only in ["", "movies"]:
		await _movies()
	FrameProbe.installed = was
	if only in ["", "menu"]:
		await _menu()
	if only in ["", "wheel"]:
		await _wheel()
	return fails

# -- the peds' guns ---------------------------------------------------------------------------------------------------

## A model confirmed by models_ready is not the next one the cache drops.
func _cache_use() -> void:
	for old in [true, false]:
		HeldWeapon.OLD_GUN_ARM = old
		for i in 3:
			var k := "test/lru_%d.glb" % i
			HeldWeapon._models[k] = Node3D.new()
			HeldWeapon._models_used[k] = Time.get_ticks_msec() - 90000 + i * 1000
		HeldWeapon.models_ready(["test/lru_0.glb"])
		HeldWeapon._trim_to(HeldWeapon._models.size() - 1, 60000)
		check(HeldWeapon._models.has("test/lru_0.glb") != old, "%s: a model just confirmed is %s by the next trim" % [
			"old" if old else "new", "dropped" if old else "kept"])
		for i in 3:
			var k := "test/lru_%d.glb" % i
			if HeldWeapon._models.has(k):
				(HeldWeapon._models[k] as Node).free()
			HeldWeapon._models.erase(k)
			HeldWeapon._models_used.erase(k)

func _ped() -> AmbientPed:
	var p := AmbientPed.new()
	var sk := Skeleton3D.new()
	sk.add_bone("PH_R_Hand")
	p.add_child(sk)
	p.skeleton = sk
	p.model = "qc_test"
	return p

func _forget_gun() -> void:
	if HeldWeapon._models.has(REL):
		(HeldWeapon._models[REL] as Node).free()
	HeldWeapon._models.erase(REL)
	HeldWeapon._packs.erase(REL)
	HeldWeapon._models_used.erase(REL)
	HeldWeapon._failed.erase(REL)

## The gun's model dropped by the cache before an officer / a fighter is armed. The worker is played by hand: `_pre_now`
## holds the model as being parsed, _store is its end.
func _guns() -> void:
	WeaponData._ensure()
	PedCombat.doc()
	var wdoc := WeaponData._doc
	var pdoc := PedCombat._doc
	WeaponData._doc = {"weapons": {"QC_GUN": {"glb": REL, "flags": ["Gun"], "group": "GROUP_PISTOL"}}}
	PedCombat._doc = {"models": {"qc_test": {"loadout": "L"}}, "loadouts": {"L": [{"weapon": "QC_GUN"}]}}
	HeldWeapon.stop_preload()
	var pd := PoliceDispatch.new()
	var pc := PedCombat.new()
	# as before: read in the call that arms the ped
	HeldWeapon.OLD_GUN_ARM = true
	HeldWeapon._pre_now = REL
	var n0 := HeldWeapon.main_parses
	var a := _ped()
	pd._arm(a, "QC_GUN")
	var b := _ped()
	pc.engage(b)
	check(HeldWeapon.main_parses - n0 == 2, "old: arming an officer and a fighter reads the model in the frame (%d reads)" % (HeldWeapon.main_parses - n0))
	pc.fighters.clear()
	a.free()
	b.free()
	# now
	_forget_gun()
	HeldWeapon.OLD_GUN_ARM = false
	HeldWeapon._pre_now = REL
	n0 = HeldWeapon.main_parses
	a = _ped()
	pd._arm(a, "QC_GUN")
	b = _ped()
	pc.engage(b)
	var f: Dictionary = pc.fighters[b]
	pc._arm_late(b, f)
	pd._late_step()
	check(HeldWeapon.main_parses == n0 and not a.has_meta("gun") and f["gun"] == null and pd._late_guns.size() == 1,
		"new: both wait for it, nothing read in the frame")
	check(str(a.get_meta("weapon")) == "QC_GUN" and str(f["weapon"]) == "QC_GUN" and float(f["gap"]) >= 0.2, "new: they count as armed, no shot yet")
	a.set_meta("fire_t", -1.0)
	pd._fire(a, 0.01)
	check(int(pd.stats["shots"]) == 0, "new: an officer does not fire before its gun is in its hand")
	await get_tree().process_frame
	HeldWeapon._pre_now = ""
	HeldWeapon._store(REL, Node3D.new())
	pc._arm_late(b, f)
	pd._late_step()
	check(a.get_meta("gun", null) is Node3D and not a.has_meta("gun_wait") and pd._late_guns.is_empty(), "new: the officer's gun is in its hand once read")
	check(f["gun"] is Node3D and not f.has("gun_due") and (f["gun"] as Node3D).visible != f.has("draw"), "new: the fighter's too (hidden while it draws)")
	check(HeldWeapon.main_parses == n0, "new: 0 reads in a frame")
	var c := _ped()
	pd._arm(c, "QC_GUN")
	check(c.get_meta("gun", null) is Node3D, "new: a model that is in: the gun in the call, as before")
	# never in: read in the frame at its limit; an officer freed meanwhile is let go
	_forget_gun()
	HeldWeapon._pre_now = REL
	var d := _ped()
	var e := _ped()
	pd._arm(d, "QC_GUN")
	pd._arm(e, "QC_GUN")
	e.free()
	for w in pd._late_guns:
		w[2] = 0
	pd._late_step()
	check(pd._late_guns.is_empty() and HeldWeapon.main_parses == n0 + 1 and not d.has_meta("gun_wait"), "new: past the limit it is read as before, nobody is left waiting")
	# a second caller of the model being parsed does not queue it again; `first` goes ahead of the queue
	HeldWeapon._pre_queue = ["test/other.glb"]
	HeldWeapon._pre_task = 1 << 30   # (no worker: the queue is looked at, not run)
	var task := HeldWeapon._pre_task
	HeldWeapon._pre_task = -1
	HeldWeapon.preload_models([])   # (starts one on the other model, which does not exist)
	check(task != HeldWeapon._pre_task, "the queue runs")
	HeldWeapon.stop_preload()
	HeldWeapon._failed.erase("test/other.glb")
	HeldWeapon._pre_now = ""
	HeldWeapon.OLD_GUN_ARM = false
	for x: Node in [a, b, c, d, pd, pc]:
		x.free()
	_forget_gun()
	WeaponData._doc = wdoc
	PedCombat._doc = pdoc

# -- script peds' LODs ------------------------------------------------------------------------------------------------

func _part(size: float) -> Node3D:
	var r := Node3D.new()
	var sk := Skeleton3D.new()
	sk.name = "Skeleton3D"
	sk.add_bone("SKEL_ROOT")
	r.add_child(sk)
	var mi := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = Vector3.ONE * size
	mi.mesh = bm
	sk.add_child(mi)
	return r

const SLOTS := 4
func _ped_lod() -> void:
	var base := ScriptPed.PEDS_DIR.path_join("qc_test")
	var comps := {}
	for c in SLOTS:
		var dr := {"name": "s%d" % c, "glb": "s%d.glb" % c, "exported": true, "textures": [], "materials": {}, "lods": {}}
		ScriptPed._parts[base.path_join("s%d.glb" % c)] = _part(1.0)
		for l in ["med", "low"]:
			dr["lods"][l] = {"glb": "s%d_%s.glb" % [c, l]}
			ScriptPed._parts[base.path_join("s%d_%s.glb" % [c, l])] = _part(0.5)
		comps[str(c)] = {"drawables": [dr]}
	ScriptPed._manifests["qc_test"] = {"components": comps, "root_height": 1.0}
	var cam := Camera3D.new()
	add_child(cam)
	cam.current = true
	for old in [true, false]:
		ScriptPed.OLD_LOD_SPREAD = old
		var tag := "old" if old else "new"
		await get_tree().process_frame
		var n0 := ScriptPed.slot_builds
		var p := ScriptPed.new()
		p.setup("qc_test")
		p.position = Vector3(0, 0, -120)
		add_child(p)
		var first := p.lod
		for i in 10:
			await get_tree().process_frame
		var built := ScriptPed.slot_builds - n0
		check(p.lod == "low" and first == ("high" if old else "low") and built == SLOTS * (2 if old else 1),
			"%s: a ped created 120 m away: first drawn at the %s LOD, %d slot builds for %d slots" % [tag, first, built, SLOTS])
		p.free()
		# an actor enters the tree at the origin and is placed after: the high LOD, as before
		cam.position = Vector3(500, 0, 0)
		var act := ScriptPed.new()
		act.setup("qc_test")
		add_child(act)
		check(act.lod == "high", "%s: a ped not placed yet is built at the high LOD" % tag)
		act.free()
		cam.position = Vector3.ZERO
		# five at once come near, another system building in every frame
		var peds: Array[ScriptPed] = []
		for i in 5:
			var q := ScriptPed.new()
			q.setup("qc_test")
			q.position = Vector3(i, 0, -120)
			add_child(q)
			peds.append(q)
		for i in 60:
			await get_tree().process_frame
		var hog := func() -> void: FrameProbe.claim_heavy()
		get_tree().process_frame.connect(hog)
		for q in peds:
			q.position.z = -5.0
			q._lod_wait = 0.0
		var worst := 0
		var frames := 0
		while peds.any(func(q: ScriptPed) -> bool: return q.lod != "high") and frames < 400:
			var b0 := ScriptPed.slot_builds
			await get_tree().process_frame
			await get_tree().process_frame   # (two frames looked at together: the signal is before the nodes' own)
			worst = maxi(worst, ScriptPed.slot_builds - b0)
			frames += 2
		get_tree().process_frame.disconnect(hog)
		check(worst == SLOTS * 5 if old else worst <= SLOTS * 2, "%s: five peds near at once: at most %d slot builds in two frames" % [tag, worst])
		check(frames < 100, "%s: all five at the high LOD after %d frames, every frame taken by another build" % [tag, frames])
		for q in peds:
			q.free()
	cam.free()
	ScriptPed.OLD_LOD_SPREAD = false
	ScriptPed._manifests.erase("qc_test")
	for k: String in ScriptPed._parts.keys():
		if k.begins_with(base + "/"):
			(ScriptPed._parts[k] as Node).free()
			ScriptPed._parts.erase(k)

# -- the pause menu's movies ------------------------------------------------------------------------------------------

const NAMES := ["qc_a", "qc_b", "qc_c", "qc_missing"]

func _movies() -> void:
	var root0 := GfxLibrary.root
	for old in [true, false]:
		GfxLibrary.clear()
		GfxLibrary.root = "res://scripts/tests/fixtures/gfx_preload"
		GfxLibrary.OLD_MOVIE_PRELOAD = old
		GfxLibrary.preload_movies(NAMES)
		while GfxLibrary._movie_task >= 0 and not WorkerThreadPool.is_task_completed(GfxLibrary._movie_task):
			await get_tree().process_frame
		var n0 := GfxLibrary.movie_parses
		var ok := true
		for n in ["qc_a", "qc_b", "qc_c"]:
			var d := GfxLibrary.movie(n)
			ok = ok and d != null and d.name == n and d.export_id(n) == 1 and GfxLibrary.movie(n) == d
		check(ok and GfxLibrary.movie("qc_missing") == null, "%s: the movies read are right, a missing one is null" % ("old" if old else "new"))
		check(GfxLibrary.movie_parses - n0 == (3 if old else 0), "%s: %d of 3 movies parsed by their user" % ["old" if old else "new", GfxLibrary.movie_parses - n0])
	# asked for while the worker runs: no wait, nothing kept twice
	for i in 30:
		GfxLibrary.clear()
		GfxLibrary.preload_movies(NAMES)
		var d := GfxLibrary.movie("qc_c")
		GfxLibrary.end_movie_preload()
		if d == null or GfxLibrary.movie("qc_c") != d or not GfxLibrary._movie_out.is_empty():
			check(false, "a movie asked for while the worker runs stays the one its user got")
			break
	check(GfxLibrary._movie_task < 0, "the worker ends when asked")
	GfxLibrary.clear()
	GfxLibrary.root = root0

## The real menu: what its first opening parses itself, and its time (printed, not checked).
func _menu() -> void:
	if not GfxLibrary.has_movie("pause_menu_sp_content"):
		print("skip menu: no gamedata/ui")
		return
	var first := GfxPauseMenu.new()   # (what stays in memory whatever clear() drops: not timed below)
	add_child(first)
	first.free()
	for old in [true, false]:
		GfxLibrary.clear()
		GfxLibrary.OLD_MOVIE_PRELOAD = old
		GfxLibrary.movie("minimap")   # (the radar has these)
		GfxLibrary.movie("font_lib_efigs_pc")
		GfxLibrary.font("$Font2")
		GfxText.raw("MO_ON")
		var mem := OS.get_static_memory_usage()
		GfxLibrary.preload_movies(GfxPauseMenu.OPENING_MOVIES)
		while GfxLibrary._movie_task >= 0 and not WorkerThreadPool.is_task_completed(GfxLibrary._movie_task):
			await get_tree().process_frame
		mem = OS.get_static_memory_usage() - mem
		var n0 := GfxLibrary.movie_parses
		var t0 := Time.get_ticks_usec()
		var m := GfxPauseMenu.new()
		m.vr = true
		add_child(m)
		var ms := (Time.get_ticks_usec() - t0) / 1000.0
		var n := GfxLibrary.movie_parses - n0
		check(n == (6 if old else 0), "%s: the pause menu's first opening parses %d movies itself (%.0f ms; %.1f MB made ahead)" % [
			"old" if old else "new", n, ms, mem / 1048576.0])
		check(m._ready_done and m.tab_screens.size() == 10, "%s: the menu is complete (%d tabs)" % ["old" if old else "new", m.tab_screens.size()])
		m.free()
		await get_tree().process_frame
	GfxLibrary.end_movie_preload()

# -- the radio wheel --------------------------------------------------------------------------------------------------

class FakeWorld extends Node3D:
	var loaded := false
	var weather: Node = null

## GtaAudio without its ambience, footsteps and engines, and without the stations' warm-up (with it a --script run
## crashes in the engine's shutdown, wheel or no wheel).
class BareAudio extends GtaAudio:
	func _ready() -> void:
		_warm_manifest()

	func _warm_tick(_delta: float) -> void:
		pass

func _wheel() -> void:
	if not GfxLibrary.has_movie("hud") or not GtaAudio.mount_pack():
		print("skip wheel: no gamedata/ui or audio")
		return
	for old in [true, false]:
		var tag := "old" if old else "new"
		GtaAudio.OLD_WHEEL_LATE = old
		var main := Node3D.new()
		var w := FakeWorld.new()
		w.name = "QuestWorld"
		main.add_child(w)
		var ears := Node3D.new()
		main.add_child(ears)
		var au := BareAudio.new()
		au.name = "Audio"
		au.listener = ears
		main.add_child(au)
		add_child(main)
		for i in 200:
			await get_tree().process_frame
			if au.wheel != null:
				break
		for i in 5:
			await get_tree().process_frame
		w.loaded = true
		for i in 5:
			await get_tree().process_frame
		var at_load := au.wheel
		check((at_load == null) == old, "%s: when the world is in, the wheel is %s" % [tag, "not built" if at_load == null else "built"])
		if at_load != null:
			check(not at_load.shown and at_load.player.paused and not at_load.is_processing() and at_load.stations == GtaAudio.wheel_station_names(),
				"%s: hidden, its movie paused, no work a frame, %d stations" % [tag, at_load.stations.size()])
		var t0 := Time.get_ticks_usec()
		au._ensure_wheel()
		var ms := (Time.get_ticks_usec() - t0) / 1000.0
		check((au.wheel == at_load) != old, "%s: the first opening %s (%.1f ms)" % [tag, "builds it in the frame" if old else "takes it as it is", ms])
		au.wheel.select(1)
		await get_tree().process_frame
		check(au.wheel.shown and not au.wheel.player.paused and au.wheel.is_processing(), "%s: it opens and its movie runs" % tag)
		au.wheel.hide_wheel()
		for i in 5:
			await get_tree().process_frame
		check(not au.wheel.shown and au.wheel.player.paused, "%s: closed, paused again" % tag)
		au.wheel.quick(2)
		au.wheel._hide_t = 0.01
		for i in 200:
			await get_tree().process_frame
			if not au.wheel.shown:
				break
		check(not au.wheel.shown, "%s: a quick select hides by itself" % tag)
		main.queue_free()
		await get_tree().process_frame
	GtaAudio.OLD_WHEEL_LATE = false
