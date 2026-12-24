extends SceneTree
## Main-thread round 5 (11-11) checks that need the UI movies (skips without gamedata/ui):
##  * the advance walk left out in a movie where nothing plays (GfxPlayer._advance_levels, QC_OLD_GFX_ADV_IDLE): over
##    the weapon HUD's whole stimulus script (weapon, ammo, wanted stars and their flash, the wheel opened / pointed /
##    closed, aiming), the phone and the radar's movies, every walk left out is checked against a fresh scan of the
##    whole movie: none had a clip to advance;
##  * the weapon HUD's movie asleep while nothing of it shows (WeaponHud._process, QC_OLD_HUD_SLEEP): two HUDs stepped
##    together through the script, one kept awake: while the other sleeps the awake one shows nothing and draws
##    nothing; every call wakes the sleeper in the same frame; both show and hide alike.
## Run: Godot --headless --path . --script res://scripts/tests/test_main_thread5_gfx.gd   (about a minute: the sleep
## part runs its 1900 frames in real time)

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

## Under --script the UI classes' env-read static switches are not initialised: set as the game has them.
func _game_statics() -> void:
	Avm1.NULL = RefCounted.new()
	Avm1._use_native = -1
	GfxPlayer.native_enter = true
	GfxPlayer.native_advance = true
	GfxPlayer.calls_dirty = false
	GfxDisplayObject.hidden_skip = true
	GfxDisplayObject.skip_same = true
	GfxRenderer.native_gfx = ClassDB.class_exists("GfxRenderNative")
	GfxRadar.retained = true
	GfxRadar.fg_kept = true
	GfxRadar.skip_behind_loading = true
	GfxPlayer.OLD_ADV_IDLE = false
	WeaponHud.OLD_HUD_SLEEP = false

func _stim(h: Node, f: int) -> bool:
	match f:
		20: h.set_weapon("WEAPON_PISTOL")
		24: h.set_ammo(60, 12, 12)
		70: h.set_ammo(59, 11, 12)
		110: h.set_wanted(2)
		150: h.flash_wanted(5000)
		260: h.stop_flash_wanted()
		300:
			h.set_wheel([{"name": "WEAPON_PISTOL", "ammo": 59, "clip": 11, "clip_size": 12, "selected": true, "equipped": true},
				{"name": "WEAPON_UNARMED", "ammo": -1, "clip": -1, "clip_size": 0, "selected": true, "equipped": false}])
			h.open_wheel(0)
		340: h.point(4)
		380: h.point(0)
		420: h.close_wheel()
		470: h.set_aiming(true)
		560: h.set_aiming(false)
		600: h.set_wanted(0)
		1200: h.set_ammo(58, 10, 12)     # after a long rest
		1700: h.set_wanted(1)
		1760: h.set_wanted(0)
		_: return false
	return true

func _hud() -> Node:
	var h: Node = (load("res://scripts/combat/weapon_hud.gd") as GDScript).new()
	root.add_child(h)
	return h

func _own(n: Node) -> void:
	n.set_process(false)
	for c in n.get_children():
		_own(c)

func _run() -> void:
	if not GfxLibrary.has_movie("hud"):
		print("skip: no gamedata/ui")
		quit(0)
		return
	_game_statics()
	await _advance_idle()
	await _phases()
	await _hud_sleep()
	print("main-thread round 5 gfx tests: %d failed" % fails)
	quit(1 if fails > 0 else 0)

# -- the advance walk left out -------------------------------------------------------------------------------------

func _advance_idle() -> void:
	GfxPlayer.adv_check = true
	GfxPlayer.adv_wrong = 0
	GfxPlayer.adv_skips = 0
	GfxPlayer.adv_scans = 0
	var h := _hud()
	h.set("sleep_on", false)
	for i in 3:
		await process_frame
	_own(h)
	var p: GfxPlayer = h.get("player")
	check(p != null and p.vm._native != null, "the weapon HUD's movie runs on the native AVM1 core")
	var dt := 1.0 / 45.0
	for f in 700:
		_stim(h, f)
		p._process(dt)
	var frames := p.movie_frames
	var hud_skips := GfxPlayer.adv_skips
	check(GfxPlayer.adv_wrong == 0, "weapon HUD, 700 frames of its script: no walk left out had a clip to advance (%d left out of %d movie frames, %d scans)" % [
		hud_skips, frames, GfxPlayer.adv_scans])
	check(hud_skips * 2 > frames, "the walk is left out in most movie frames of the script (%d of %d)" % [hud_skips, frames])
	# as before with the switch
	GfxPlayer.OLD_ADV_IDLE = true
	var s0 := GfxPlayer.adv_skips
	for f in 60:
		p._process(dt)
	check(GfxPlayer.adv_skips == s0, "QC_OLD_GFX_ADV_IDLE: walked every movie frame")
	GfxPlayer.OLD_ADV_IDLE = false
	h.queue_free()
	# the phone and the radar's movies, bare and as GfxRadar assembles them
	for movie in ["cellphone_ifruit", "minimap", "minimap_main_map"]:
		if not GfxLibrary.has_movie(movie):
			continue
		var gp := GfxPlayer.new()
		root.add_child(gp)
		gp.load_movie(movie)
		gp.set_process(false)
		var k0 := GfxPlayer.adv_skips
		for f in 300:
			gp._process(dt)
		print("     %s: %d of %d advance walks left out" % [movie, GfxPlayer.adv_skips - k0, gp.movie_frames])
		gp.queue_free()
	var rd := GfxRadar.new()
	root.add_child(rd)
	await process_frame
	_own(rd)
	var k1 := GfxPlayer.adv_skips
	for f in 300:
		rd.world_pos = Vector2(100.0 + f * 0.4, -900.0 + f * 0.1)
		rd.heading = f * 0.7
		if f == 100:
			rd.health = 60.0
		if f == 150:
			rd.wanted_flash = true
		if f == 220:
			rd.wanted_flash = false
		rd._process(dt)
		rd.main._process(dt)
		rd.fg._process(dt)
	print("     the radar (both movies): %d of %d advance walks left out" % [GfxPlayer.adv_skips - k1, rd.main.movie_frames + rd.fg.movie_frames])
	check(GfxPlayer.adv_wrong == 0, "the phone, the radar's movies bare and assembled (poses, a bar change, the wanted flash): no walk left out had a clip to advance")
	rd.queue_free()
	GfxPlayer.adv_check = false
	await process_frame

# -- the movies' frames out of step ---------------------------------------------------------------------------------

## Three players made in the same frame, 300 display frames at 45 a second: [frames with 0, 1, 2, 3 movie frames run
## in them (after the first ten), each player's movie frames].
func _phase_run(old: bool) -> Array:
	GfxPlayer.OLD_PHASE = old
	var ps: Array = []
	for i in 3:
		var gp := GfxPlayer.new()
		root.add_child(gp)
		gp.load_movie("minimap")
		gp.set_process(false)
		ps.append(gp)
	var hist := [0, 0, 0, 0]
	for f in 310:
		var n := 0
		for gp: GfxPlayer in ps:
			var m0 := gp.movie_frames
			gp._process(1.0 / 45.0)
			n += gp.movie_frames - m0
		if f >= 10:
			hist[clampi(n, 0, 3)] += 1
	var totals: Array = []
	for gp: GfxPlayer in ps:
		totals.append(gp.movie_frames)
		gp.queue_free()
	return [hist, totals]

func _phases() -> void:
	var inst := FrameProbe.installed
	var old_was := GfxPlayer.OLD_PHASE
	FrameProbe.installed = true   # (as in the game: the tests' players stay in step otherwise)
	var a := _phase_run(true)
	var b := _phase_run(false)
	FrameProbe.installed = false
	var c := _phase_run(false)
	FrameProbe.installed = inst
	GfxPlayer.OLD_PHASE = old_was
	print("     display frames with 0 / 1 / 2 / 3 of three movies' frames: in step %s, out of step %s; movie frames each %s -> %s" % [a[0], b[0], a[1], b[1]])
	check(int(a[0][3]) >= 190 and int(a[0][0]) >= 90, "in step (as before): every movie's frame in the same two display frames of three")
	check(int(b[0][2]) >= 295 and int(b[0][3]) == 0 and int(b[0][0]) == 0, "out of step: two of the three movies' frames in every display frame")
	var same_n := true
	for i in 3:
		same_n = same_n and absi(int(a[1][i]) - int(b[1][i])) <= 1
	check(same_n, "each movie runs as many frames as before (within one)")
	check(c[0] == a[0], "outside the game (no FrameProbe) the players stay in step")
	await process_frame

# -- the weapon HUD asleep -------------------------------------------------------------------------------------------

func _hud_sleep() -> void:
	var a := _hud()   # kept awake
	var b := _hud()   # sleeps
	a.set("sleep_on", false)
	for i in 3:
		await process_frame
	_own(a)
	_own(b)
	var pa: GfxPlayer = a.get("player")
	var pb: GfxPlayer = b.get("player")
	var dt := 1.0 / 45.0
	var slept_frames := 0
	var a_showed_while_b_slept := 0
	var a_drew_while_b_slept := 0
	var show_diff := 0
	var late_wake := 0
	var a_tr: Array = []
	var b_tr: Array = []
	var was_a := false
	var was_b := false
	var clock_stopped := true
	# (in real time, 45 frames a second: the movie's own fade-outs read getTimer, the wall clock)
	var fps_was := Engine.max_fps
	Engine.max_fps = 45
	for f in 1900:
		await process_frame
		var called := false
		for h in [a, b]:
			called = _stim(h, f) or called
		var ra0 := pa.renderer.render_count
		var tb0 := pb._time_ms
		var b_was_asleep := pb.asleep
		a._process(dt)
		pa._process(dt)
		b._process(dt)
		pb._process(dt)
		var sa: bool = a.is_showing()
		var sb: bool = b.is_showing()
		if sa != was_a:
			a_tr.append(f)
			was_a = sa
		if sb != was_b:
			b_tr.append(f)
			was_b = sb
		if sa != sb:
			show_diff += 1
		if pb.asleep:
			slept_frames += 1
			if sa:
				a_showed_while_b_slept += 1
			if pa.renderer.render_count != ra0:
				a_drew_while_b_slept += 1
			clock_stopped = clock_stopped and pb._time_ms == tb0
		if called and b_was_asleep and pb.asleep:
			late_wake += 1
	Engine.max_fps = fps_was
	var tr_ok := a_tr.size() == b_tr.size()
	if tr_ok:
		for i in a_tr.size():
			tr_ok = tr_ok and absi(int(a_tr[i]) - int(b_tr[i])) <= 2
	print("     HUD asleep in %d of 1900 frames (%d times); shown / hidden at frames %s (awake) %s (sleeping); frames the two differ %d" % [
		slept_frames, int(b.get("sleeps")), a_tr, b_tr, show_diff])
	check(int(b.get("sleeps")) >= 3 and slept_frames > 600, "the movie sleeps in the script's rests (%d times, %d frames)" % [int(b.get("sleeps")), slept_frames])
	check(int(a.get("sleeps")) == 0 and not pa.asleep, "a HUD with the sleep off never sleeps")
	check(a_showed_while_b_slept == 0, "while it sleeps the awake HUD shows nothing")
	check(a_drew_while_b_slept == 0, "while it sleeps the awake HUD's movie draws nothing")
	check(late_wake == 0, "every call wakes it in the same frame")
	check(tr_ok, "both HUDs show and hide alike (the same changes, within 2 frames: the movies' tweens read the wall clock)")
	check(clock_stopped, "the sleeping movie's clock stands still")
	# what counts as a call on a shown clip
	var wheel_label: Variant = pb.get_value_path("weaponWheel.CONTENT.wheelMC.weaponTextLabel")
	var icon: Variant = pb.get_value_path("weaponIcon")
	var n0 := pb.shown_calls
	if wheel_label is AsObject and (wheel_label as AsObject).display() != null:
		pb._note_call((wheel_label as AsObject).display())
	check(pb.shown_calls == n0, "a handler under the hidden weapon wheel is not a call on a shown clip")
	b.set_weapon("WEAPON_PISTOL")
	if icon is AsObject and (icon as AsObject).display() != null:
		pb._note_call((icon as AsObject).display())
	check(pb.shown_calls == n0 + 1, "a handler on the shown weapon icon is")
	# the switch
	WeaponHud.OLD_HUD_SLEEP = true
	var s0 := int(b.get("sleeps"))
	for f in 200:
		b._process(dt)
		pb._process(dt)
	check(int(b.get("sleeps")) == s0 and not pb.asleep, "QC_OLD_HUD_SLEEP: the movie ticks every frame")
	WeaponHud.OLD_HUD_SLEEP = false
	a.queue_free()
	b.queue_free()
	await process_frame
