extends Node
## Pause menu round (11-30): the checks of test_pause_layer.gd (the launcher), loaded once the autoloads are in (GameUi's
## scripts name the Game autoload, which a --script main loop does not know while it is being compiled). See the
## launcher for what is checked.

const TOLERANCE := 0
const BUDGET_MS := 1.0
## [frame after the menu opened, input or "" (a shot)]: the MAP tab idle, BRIEF, STATS, into STATS' column, two rows down
## (a shot is taken at rest: the panel not asked to draw for SETTLE frames and SETTLE_MS of wall clock, the clock the
## menus' tweens run on (getTimer), or SETTLE_MAX frames on)
const SCRIPT := [[60, "shot"], [110, "tab_right"], [150, "shot"], [200, "tab_right"], [240, "shot"], [290, "accept"],
	[300, "down"], [330, "down"], [370, "shot"]]
const SETTLE := 9
const SETTLE_MS := 150   ## and this long on the wall clock (the tweens' clock: Avm1 GetTime)
const SETTLE_MAX := 48
const MAP_IDLE := [20, 100]     ## frames measured as the MAP tab idle
const TAB_IDLE := [120, 170]    ## BRIEF idle
const CLOSED_FRAMES := 90

var fails := 0
var root: Window
var clock: Node

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _ready() -> void:
	# (a real 72 frames a second besides the fixed 1/72 s step: bench_clock.gd's pace_fps)
	root = get_tree().root
	clock = (load("res://scripts/ui/tools/bench_clock.gd") as GDScript).new()
	root.add_child.call_deferred(clock)
	_run.call_deferred()

func _switch(old: bool) -> void:
	OS.set_environment("QC_OLD_PAUSE_LAYER", "1" if old else "")
	GameUi._old_pause_layer = -1
	GfxRenderer.text_cache = not old and OS.get_environment("QC_OLD_TEXT_EMIT") != "1"
	GfxRenderer.text_keep = GfxRenderer.text_cache and OS.get_environment("QC_OLD_TEXT_KEEP") != "1"
	GfxPanel3D.OLD_COPY_FOLLOW = old

func _run() -> void:
	_synthetic()
	if GfxLibrary.has_movie("pause_menu_sp_content") and GfxLibrary.has_movie("minimap_main_map") \
			and DisplayServer.get_name() != "headless":
		QuestPrefs.ARGS_OVERRIDE = "user://pause_layer_test_args.txt"
		QuestPrefs.CFG_OVERRIDE = "user://pause_layer_test_prefs.cfg"
		Engine.set_meta("pause_menu_no_quit", true)
		GameUi.force_vr = true
		var now: Dictionary = await _pass(false)
		var old: Dictionary = await _pass(true)
		_compare(old, now)
	else:
		print("skip: the game-file part (no gamedata/ui, or no renderer)")
	_switch(false)
	print("[test_pause_layer] %s (%d failed)" % ["PASS" if fails == 0 else "FAIL", fails])
	get_tree().quit(0 if fails == 0 else 1)

func _synthetic() -> void:
	_switch(false)
	var p := GfxPanel3D.make(Node2D.new(), Vector2i(64, 36), Vector2(1.6, 0.9))
	GameUi.configure_menu_panel(p)
	check(p.layer_ok and p.layer_copy and p.skip_viewports,
		"the pause / save menu asks for a composition layer, from a copy of its viewport")
	var m := p.quad.material_override as StandardMaterial3D
	m.no_depth_test = true
	m.render_priority = GameUi.MENU_PRIORITY   # (as _show_pause_backdrop sets it in VR)
	GfxPanel3D.eye_cover_priority = 100
	check(p._wanted_mode() == 1, "an overlay over the backdrop shell (priority %d over its 100): a layer while paused" % GameUi.MENU_PRIORITY)
	GfxPanel3D.eye_cover_priority = -1000
	p.free()
	_switch(true)
	var o := GfxPanel3D.make(Node2D.new(), Vector2i(64, 36), Vector2(1.6, 0.9))
	GameUi.configure_menu_panel(o)
	check(not o.layer_ok and not o.layer_copy and not o.skip_viewports, "QC_OLD_PAUSE_LAYER=1: in the eye buffer, as before")
	o.free()
	_switch(false)

func _ms() -> float:
	return float(clock.get("proc_ms")) + float(clock.get("phys_prev_ms"))

func _pass(old: bool) -> Dictionary:
	_switch(old)
	GfxPanel3D.emulate_layers = not old
	var tag := "old" if old else "new"
	var holder := Node3D.new()
	root.add_child(holder)
	holder.global_position = Vector3(195.0, 30.0, 934.0)
	var cam := Camera3D.new()
	holder.add_child(cam)
	cam.position = Vector3(0, 1.65, 0)
	cam.current = true
	var ui := GameUi.new()
	ui.player = holder
	holder.add_child(ui)
	for i in 60:
		await get_tree().process_frame
	var res := {"shots": [], "closed_ms": 0.0, "map_ms": 0.0, "tab_ms": 0.0, "rest": []}
	var closed := 0.0
	for i in CLOSED_FRAMES:
		await get_tree().process_frame
		closed += _ms()
	res["closed_ms"] = closed / CLOSED_FRAMES
	ui.pause_input("start")
	var map_sum := 0.0
	var tab_sum := 0.0
	var last := int(SCRIPT[-1][0]) + SETTLE_MAX + 1
	var si := 0
	var due := -1
	var last_draw_ms := Time.get_ticks_msec()
	var shot_frames: Array = []
	for f in range(1, last + 1):
		while si < SCRIPT.size() and int(SCRIPT[si][0]) == f:
			if str(SCRIPT[si][1]) == "shot":
				due = f
			else:
				ui.pause_input(str(SCRIPT[si][1]))
			si += 1
		await get_tree().process_frame
		var ms := _ms()
		if f > MAP_IDLE[0] and f <= MAP_IDLE[1]:
			map_sum += ms
		if f > TAB_IDLE[0] and f <= TAB_IDLE[1]:
			tab_sum += ms
		var since := Engine.get_process_frames() - ui.pause_panel._ask_frame
		if since == 1:
			last_draw_ms = Time.get_ticks_msec()
		var quiet := since >= SETTLE and Time.get_ticks_msec() - last_draw_ms >= SETTLE_MS
		if due > 0 and (quiet or f - due >= SETTLE_MAX):
			due = -1
			shot_frames.append([f, since])
			(res["rest"] as Array).append(quiet)
			await RenderingServer.frame_post_draw
			var p := ui.pause_panel
			var tex := p._copy_vp.get_texture() if p.emulating else p.viewport.get_texture()
			var img := tex.get_image()
			img.convert(Image.FORMAT_RGBA8)
			(res["shots"] as Array).append(img)
			if p.emulating:
				var own := p.viewport.get_texture().get_image()
				own.convert(Image.FORMAT_RGBA8)
				res["copy_same"] = int(res.get("copy_same", 0)) + (1 if own.get_data() == img.get_data() else 0)
	res["map_ms"] = map_sum / (MAP_IDLE[1] - MAP_IDLE[0])
	res["tab_ms"] = tab_sum / (TAB_IDLE[1] - TAB_IDLE[0])
	check(ui.pause_open and ui.pause_panel != null, "%s: the pause menu open" % tag)
	if not old:
		check(ui.pause_panel.emulating and not ui.pause_panel.quad.visible, "new: the menu drawn by the layer's copy (emulated)")
		check(int(res.get("copy_same", 0)) == (res["shots"] as Array).size(),
			"new: the layer's copy the same as the panel's own image in %d of %d frames" % [int(res.get("copy_same", 0)),
			(res["shots"] as Array).size()])
	print("[test_pause_layer] %s: closed %.3f ms, MAP idle %.3f ms, BRIEF idle %.3f ms a frame of main-thread time; panel draws asked %d; images at %s; kept text %d hits, %d builds" % [
		tag, res["closed_ms"], res["map_ms"], res["tab_ms"], ui.pause_panel.draws_asked, shot_frames,
		GfxRenderer.text_kept_hits, GfxRenderer.text_kept_builds])
	ui.pause_input("start")
	for i in 5:
		await get_tree().process_frame
	holder.queue_free()
	GfxPanel3D.emulate_layers = false
	for i in 3:
		await get_tree().process_frame
	return res

func _compare(old: Dictionary, now: Dictionary) -> void:
	var a: Array = old["shots"]
	var b: Array = now["shots"]
	var want := 0
	for s in SCRIPT:
		if str(s[1]) == "shot":
			want += 1
	check(a.size() == want and b.size() == want, "%d / %d images" % [a.size(), b.size()])
	var worst := 0
	var differing := 0
	var covered := 0
	var compared := 0
	for i in mini(a.size(), b.size()):
		var da := (a[i] as Image).get_data()
		var db := (b[i] as Image).get_data()
		if da.size() != db.size():
			worst = 255
			continue
		var dw := 0
		var dn := 0
		for k in da.size():
			var d := absi(int(da[k]) - int(db[k]))
			if d > 0:
				dn += 1
				dw = maxi(dw, d)
		# an image taken mid-animation in either pass is not compared: the movies' tweens run on the wall clock
		# (getTimer), so the same animation is at a different point in two runs
		var at_rest := bool(old["rest"][i]) and bool(now["rest"][i])
		print("[test_pause_layer] image %d: worst %d%s" % [i, dw, "" if at_rest else " (mid-animation in a pass: not compared)"])
		if not at_rest:
			continue
		compared += 1
		differing += dn
		worst = maxi(worst, dw)
		for k in range(3, da.size(), 4):
			if da[k] > 0:
				covered += 1
	check(covered > 10000, "the menu drawn (%d covered pixels over the images)" % covered)
	check(compared >= 2, "%d images at rest in both passes" % compared)
	check(worst <= TOLERANCE, "the image the headset shows at rest: the same as before (%d bytes differ, worst %d of 255)" % [differing, worst])
	for k in ["map_ms", "tab_ms"]:
		var cost: float = float(now[k]) - float(now["closed_ms"])
		check(cost <= BUDGET_MS, "the open menu's main thread (%s): +%.3f ms a frame over the closed HUD (budget %.1f; before +%.3f)" % [
			k, cost, BUDGET_MS, float(old[k]) - float(old["closed_ms"])])
