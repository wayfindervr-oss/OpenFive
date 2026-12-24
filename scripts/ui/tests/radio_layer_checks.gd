extends Node
## Text layers round (12-01): the checks of test_radio_layer.gd (the launcher), loaded once the autoloads are in (the
## audio scripts name the Game autoload, which a --script main loop does not know while it is being compiled).
## See the launcher for what is checked.

const Wheel := preload("res://scripts/audio/radio_wheel.gd")

const TOLERANCE := 0
const BUDGET_MS := 1.0
## Frames after the wheel is up where an image is due; it is taken when the wheel is at rest (as test_wheel_layer: the
## panel not asked to draw for SETTLE frames and SETTLE_MS of wall clock, the component's tweens running on getTimer),
## or SETTLE_MAX frames on. 20 - 320: the wheel held open, the pick moved every PICK_EVERY frames; 380 - 440: a quick
## select (the next station's icon and name, the ring hidden).
const SHOT_AT := [20, 80, 140, 200, 260, 320, 380, 440]
const SETTLE := 9
const SETTLE_MS := 150
const SETTLE_MAX := 38
const PICK_EVERY := 60
const QUICK_AT := 360
const RUN_FRAMES := 480
const CLOSED_FRAMES := 120

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

var root: Window
var clock: Node

func _ready() -> void:
	# (a real 72 frames a second besides the fixed 1/72 s step: bench_clock.gd's pace_fps)
	root = get_tree().root
	clock = (load("res://scripts/ui/tools/bench_clock.gd") as GDScript).new()
	root.add_child.call_deferred(clock)
	_run.call_deferred()

## QC_OLD_TEXT_LAYERS=1 or not, for everything that reads it (the static read once at start set as the switch sets it)
func _switch(old: bool) -> void:
	OS.set_environment("QC_OLD_TEXT_LAYERS", "1" if old else "")
	GfxPanel3D._old_text_layers = -1
	GfxPanel3D._old_fade_layers = -1

func _run() -> void:
	_synthetic()
	var names := GtaAudio.wheel_station_names() if GfxLibrary.has_movie("hud") else PackedStringArray()
	if names.size() > 4 and DisplayServer.get_name() != "headless":
		# (the new pass first: the caches it fills are then warm for the old one only)
		var now: Dictionary = await _pass(false, names)
		var old: Dictionary = await _pass(true, names)
		_compare(old, now)
	else:
		print("skip: the game-file part (no gamedata/ui hud movie or radio stations, or no renderer)")
	_switch(false)
	print("[test_radio_layer] %s (%d failed)" % ["PASS" if fails == 0 else "FAIL", fails])
	get_tree().quit(0 if fails == 0 else 1)

func _synthetic() -> void:
	_switch(false)
	var p := GtaAudio.make_wheel_panel(Node2D.new())
	var m := p.quad.material_override as StandardMaterial3D
	check(p.layer_ok and p.layer_copy and p.skip_viewports,
		"the radio wheel asks for a composition layer, from a copy of its viewport, SubViewports out of the walk")
	check(m.no_depth_test and m.render_priority == Material.RENDER_PRIORITY_MAX and p._wanted_mode() == 1,
		"an overlay (no depth test) at the top priority: over the script screen, the HUD and the radar, as before")
	check(p.viewport.msaa_2d == Viewport.MSAA_4X and p.viewport.size == Vector2i(720, 720),
		"its own 720 px viewport keeps 4x MSAA (the copy draws into the swapchain)")
	root.add_child(p)
	GfxPanel3D.emulate_layers = true
	p._emulate_update()
	check(p.emulating and p._copy_vp != null and not p.quad.visible and p.layer_source() == p._copy_vp,
		"layer emulation (desktop): the copy made and drawn, the eye quad hidden")
	# a screen fade (the death fade, DeathFlow: priority 127 in front of the eyes) up: the layered panels back in the eye
	# buffer under it, the weapon HUD stage (the WASTED shard) among them; the fade gone: back on their layers
	var hud := GfxPanel3D.make(Node2D.new(), Vector2i(64, 36), Vector2(1.0, 0.5625))
	WeaponHud.configure_panel(hud)
	root.add_child(hud)
	hud._emulate_update()
	check(hud.emulating and p.emulating, "the weapon HUD stage and the radio wheel on their layers (emulated)")
	GfxPanel3D.set_fade(&"death", 0.4)
	p._emulate_update()
	hud._emulate_update()
	check(GfxPanel3D.fade_cover() and p._wanted_mode() == 0 and hud._wanted_mode() == 0 and not p.emulating
		and not hud.emulating and p.quad.visible and hud.quad.visible,
		"under the death fade: the layered panels drawn in the eye buffer, where the fade (priority 127) covers them")
	var ph0 := GfxPanel3D.make(Node2D.new(), Vector2i(64, 36), Vector2(0.06, 0.08))
	ph0.layer_ok = true
	ph0.text_layer()
	check(ph0._wanted_mode() == 0, "under the fade: the phone's underlay in the eye buffer too")
	ph0.free()
	GfxPanel3D.set_fade(&"death", 0.0)
	p._emulate_update()
	hud._emulate_update()
	check(not GfxPanel3D.fade_cover() and p.emulating and hud.emulating and not p.quad.visible,
		"the fade gone: back on their layers")
	GfxPanel3D.set_fade(&"cutscene", 1.0)
	GfxPanel3D.set_fade(&"loading", 0.5)
	GfxPanel3D.set_fade(&"cutscene", 0.0)
	check(GfxPanel3D.fade_cover(), "two fades: the panels stay under the one still up")
	GfxPanel3D.set_fade(&"loading", 0.0)
	OS.set_environment("QC_OLD_FADE_LAYERS", "1")
	GfxPanel3D._old_fade_layers = -1
	GfxPanel3D.set_fade(&"death", 0.4)
	check(not GfxPanel3D.fade_cover() and hud._wanted_mode() == 1, "QC_OLD_FADE_LAYERS=1: the layers stay up through a fade (before)")
	GfxPanel3D.set_fade(&"death", 0.0)
	OS.set_environment("QC_OLD_FADE_LAYERS", "")
	GfxPanel3D._old_fade_layers = -1
	hud.queue_free()
	p.visible = false
	p._emulate_update()
	check(not p.emulating and p.quad.visible and p._copy_vp.render_target_update_mode == SubViewport.UPDATE_DISABLED,
		"hidden: the copy sleeps, the quad back")
	GfxPanel3D.emulate_layers = false
	p.queue_free()
	# the phone and the script screens: the same treatment
	var ph := GfxPanel3D.make(Node2D.new(), Vector2i(512, 688), Vector2(0.06, 0.0806))
	ph.layer_ok = true
	check(ph.text_layer() and ph.layer_copy and ph.skip_viewports and ph._wanted_mode() == 2,
		"the phone: its underlay (hole punch, depth-tested in the hand) from a copy of its viewport")
	ph.free()
	if not GfxPanel3D.old_help_text():
		var holder := Node.new()
		root.add_child(holder)
		var s := GfxScreen.make(holder, true, null)
		check(s.panel.layer_copy and s.panel.skip_viewports, "the script screen: a copy layer, SubViewports out of the walk")
		holder.queue_free()
	_switch(true)
	var o := GtaAudio.make_wheel_panel(Node2D.new())
	var om := o.quad.material_override as StandardMaterial3D
	check(not o.layer_ok and not o.layer_copy and not o.skip_viewports and om.no_depth_test
		and om.render_priority == Material.RENDER_PRIORITY_MAX and o._wanted_mode() == 0,
		"QC_OLD_TEXT_LAYERS=1: the radio wheel in the eye buffer, as before")
	o.free()
	var oph := GfxPanel3D.make(Node2D.new(), Vector2i(512, 688), Vector2(0.06, 0.0806))
	oph.layer_ok = true
	check(not oph.text_layer() and oph.layer_ok and not oph.layer_copy, "QC_OLD_TEXT_LAYERS=1: the phone's layer straight from its viewport, as before")
	oph.free()
	_switch(false)

## One pass: the wheel built on its VR panel ahead of a camera, opened and taken round, a quick select. Returns
## {shots: [Image], rest: [bool], closed_ms, open_ms, worst_ms, draw_closed_ms, draw_open_ms, draws}.
func _pass(old: bool, names: PackedStringArray) -> Dictionary:
	_switch(old)
	GfxPanel3D.emulate_layers = not old
	var holder := Node3D.new()
	root.add_child(holder)
	var cam := Camera3D.new()
	holder.add_child(cam)
	cam.position = Vector3(0, 1.65, 0)
	cam.current = true
	var w: GtaRadioWheel = Wheel.new()
	w.name = "RadioWheel"
	var panel := GtaAudio.make_wheel_panel(w)
	holder.add_child(panel)
	panel.position = Vector3(0, 1.62, -GtaAudio.WHEEL_AHEAD_M)
	w.set_stations(names)
	var res := {"shots": [], "rest": [], "shot_frames": [], "closed_ms": 0.0, "open_ms": 0.0, "worst_ms": 0.0}
	var tag := "old" if old else "new"
	check(w.player != null and w.wheel != null, "%s: hud.gfx's radio wheel attached" % tag)
	# the closed wheel (as _place_wheel: the panel shown only while the wheel shows)
	for i in 60:
		panel.visible = w.shown
		await get_tree().process_frame
	var closed := 0.0
	var dclosed := 0.0
	for i in CLOSED_FRAMES:
		panel.visible = w.shown
		await get_tree().process_frame
		closed += float(clock.get("proc_ms")) + float(clock.get("phys_prev_ms"))
		dclosed += float(clock.get("draw_ms"))
	res["closed_ms"] = closed / CLOSED_FRAMES
	res["draw_closed_ms"] = dclosed / CLOSED_FRAMES
	var draws0 := panel.draws_asked
	var open := 0.0
	var dopen := 0.0
	var worst := 0.0
	var due := -1
	var last_draw_ms := Time.get_ticks_msec()
	var n := names.size()
	var pick := 1
	for f in range(1, RUN_FRAMES + 1):
		if f == 1 or (f < QUICK_AT and f % PICK_EVERY == 0):
			pick = (pick + 3) % n
			w.select(pick)   # (the held stick's pick: GtaAudio._xr_stick)
		elif f == QUICK_AT:
			w.hide_wheel()
			w.quick((pick + 1) % n)   # (a flick: step_station's quick-select display)
		panel.visible = w.shown
		await get_tree().process_frame
		var ms := float(clock.get("proc_ms")) + float(clock.get("phys_prev_ms"))
		if f > 10:
			open += ms
			dopen += float(clock.get("draw_ms"))
			worst = maxf(worst, ms)
		if f in SHOT_AT:
			due = f
		var since := Engine.get_process_frames() - panel._ask_frame
		if since == 1:
			last_draw_ms = Time.get_ticks_msec()
		var quiet := since >= SETTLE and Time.get_ticks_msec() - last_draw_ms >= SETTLE_MS
		if due > 0 and (quiet or f - due >= SETTLE_MAX):
			due = -1
			(res["shot_frames"] as Array).append([f, since])
			(res["rest"] as Array).append(quiet)
			await RenderingServer.frame_post_draw
			var tex := panel._copy_vp.get_texture() if panel.emulating else panel.viewport.get_texture()
			var img := tex.get_image()
			img.convert(Image.FORMAT_RGBA8)
			(res["shots"] as Array).append(img)
			if panel.emulating:
				# the copy against the panel's own texture of the same frame (the layer must not lag behind)
				var own := panel.viewport.get_texture().get_image()
				own.convert(Image.FORMAT_RGBA8)
				res["copy_same"] = int(res.get("copy_same", 0)) + (1 if own.get_data() == img.get_data() else 0)
	res["open_ms"] = open / (RUN_FRAMES - 10)
	res["draw_open_ms"] = dopen / (RUN_FRAMES - 10)
	res["worst_ms"] = worst
	res["draws"] = panel.draws_asked - draws0
	if not old:
		check(panel.emulating and not panel.quad.visible, "new: the wheel drawn by the layer's copy (emulated)")
		check(int(res.get("copy_same", 0)) == (res["shots"] as Array).size(),
			"new: the layer's copy the same as the panel's own image in %d of %d frames" % [int(res.get("copy_same", 0)),
			(res["shots"] as Array).size()])
		# a fade over the open wheel (a cutscene cut): the wheel to the eye buffer under it, then back on its layer
		GfxPanel3D.set_fade(&"cutscene", 0.7)
		for i in 3:
			await get_tree().process_frame
		var under := not panel.emulating and panel.quad.visible
		GfxPanel3D.set_fade(&"cutscene", 0.0)
		for i in 3:
			await get_tree().process_frame
		check(under and panel.emulating and not panel.quad.visible,
			"new: under a fade the open wheel draws in the eye buffer (the fade over it), after it its layer again")
	else:
		check(not panel.emulating and panel.quad.visible and panel._copy_vp == null, "old: the wheel in the eye buffer, no copy")
	# hidden again (the stick let go): no copy drawn, no layer, the movie paused two frames on
	w.hide_wheel()
	for i in 6:
		panel.visible = w.shown
		await get_tree().process_frame
	if not old:
		check(not panel.emulating and panel._copy_vp.render_target_update_mode == SubViewport.UPDATE_DISABLED,
			"new: the wheel hidden: its copy sleeps (no layer submitted, none drawn)")
	check(w.player.paused, "%s: the hud movie paused once the wheel is hidden" % tag)
	print("[test_radio_layer] %s: closed %.3f ms, wheel open %.3f ms (worst %.2f) a frame of main-thread time; draw (desktop) closed %.3f, open %.3f ms; images at %s; panel draws asked %d in %d frames; kept text %d hits, %d builds" % [
		tag, res["closed_ms"], res["open_ms"], res["worst_ms"], res["draw_closed_ms"], res["draw_open_ms"],
		res["shot_frames"], res["draws"], RUN_FRAMES, GfxRenderer.text_kept_hits, GfxRenderer.text_kept_builds])
	holder.queue_free()
	GfxPanel3D.emulate_layers = false
	for i in 3:
		await get_tree().process_frame
	return res

func _compare(old: Dictionary, now: Dictionary) -> void:
	var a: Array = old["shots"]
	var b: Array = now["shots"]
	check(a.size() == SHOT_AT.size() and b.size() == SHOT_AT.size(), "%d / %d images" % [a.size(), b.size()])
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
		var at_rest := bool(old["rest"][i]) and bool(now["rest"][i])
		print("[test_radio_layer] image %d: worst %d%s" % [i, dw, "" if at_rest else " (mid-animation in a pass: not compared)"])
		if not at_rest:
			continue
		compared += 1
		differing += dn
		worst = maxi(worst, dw)
		for k in range(3, da.size(), 4):
			if da[k] > 0:
				covered += 1
	check(covered > 1000, "the wheel drawn (%d covered pixels over the images)" % covered)
	check(compared >= 3, "%d images at rest in both passes" % compared)
	check(worst <= TOLERANCE, "the image the headset shows at rest: the same as before (%d bytes differ, worst %d of 255)" % [differing, worst])
	var cost: float = now["open_ms"] - now["closed_ms"]
	check(cost <= BUDGET_MS, "the open radio wheel's main thread: +%.3f ms a frame (budget %.1f; before +%.3f)" % [cost, BUDGET_MS,
		float(old["open_ms"]) - float(old["closed_ms"])])
