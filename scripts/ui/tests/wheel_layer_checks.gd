extends Node
## Weapon wheel round (11-30): the checks of test_wheel_layer.gd (the launcher), loaded once the autoloads are in (the
## weapons' scripts name the Game autoload, which a --script main loop does not know while it is being compiled).
## See the launcher for what is checked.

class Rig extends Node3D:
	var head: Node3D
	var right_hand: Node3D
	var left_hand: Node3D
	var body: Node = null
	var seated := false
	var frozen := false

const TOLERANCE := 0
const BUDGET_MS := 1.0
## Frames after the wheel is up where an image is due; it is taken when the wheel is at rest: the panel not asked to
## draw for SETTLE frames and SETTLE_MS of wall clock (the movie's tweens, the highlight and the stats bars, run on
## getTimer, the wall clock: mid-tween, two runs show the same animation at different points), or SETTLE_MAX frames on.
const SHOT_AT := [20, 80, 140, 200, 260, 320, 380, 440]
const SETTLE := 9
const SETTLE_MS := 150   ## and this long on the wall clock (the tweens' clock: Avm1 GetTime)
const SETTLE_MAX := 38
const BROWSE_EVERY := 60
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

## QC_OLD_WHEEL=1 or not, for everything that reads it (the statics read once at start set here as the switch sets them)
func _switch(old: bool) -> void:
	OS.set_environment("QC_OLD_WHEEL", "1" if old else "")
	WeaponHud._old_wheel = -1
	GfxRenderer.text_cache = not old and OS.get_environment("QC_OLD_TEXT_EMIT") != "1"
	GfxRenderer.text_keep = GfxRenderer.text_cache and OS.get_environment("QC_OLD_TEXT_KEEP") != "1"
	GfxPanel3D.OLD_COPY_FOLLOW = old

func _run() -> void:
	_synthetic()
	if GfxLibrary.has_movie("hud") and FileAccess.file_exists("res://gamedata/weapons/weapons.json") \
			and DisplayServer.get_name() != "headless":
		# (the new pass first: the caches it fills, the icons' textures among them, are then warm for the old one only)
		var now: Dictionary = await _pass(false)
		var old: Dictionary = await _pass(true)
		_compare(old, now)
	else:
		print("skip: the game-file part (no gamedata/ui + gamedata/weapons, or no renderer)")
	_switch(false)
	print("[test_wheel_layer] %s (%d failed)" % ["PASS" if fails == 0 else "FAIL", fails])
	get_tree().quit(0 if fails == 0 else 1)

func _synthetic() -> void:
	_switch(false)
	var p := GfxPanel3D.make(Node2D.new(), Vector2i(64, 36), Vector2(1.0, 0.5625))
	WeaponHud.configure_panel(p)
	var m := p.quad.material_override as StandardMaterial3D
	check(p.layer_ok and p.layer_copy, "the weapon HUD asks for a composition layer, from a copy of its viewport")
	check(m.no_depth_test and m.render_priority == WeaponHud.PANEL_PRIORITY and p._wanted_mode() == 1,
		"an overlay (no depth test), priority %d: over the radar's 80, under the script screen's 90" % WeaponHud.PANEL_PRIORITY)
	GfxPanel3D.eye_cover_priority = 100
	check(p._wanted_mode() == 0, "under the pause backdrop: back in the eye buffer")
	GfxPanel3D.eye_cover_priority = -1000
	check(p.viewport.msaa_2d == Viewport.MSAA_4X, "its own viewport keeps 4x MSAA (the copy draws into the swapchain)")
	root.add_child(p)
	GfxPanel3D.emulate_layers = true
	p._emulate_update()
	check(p.emulating and p._copy_vp != null and not p.quad.visible and p.layer_source() == p._copy_vp,
		"layer emulation (desktop): the copy made and drawn, the eye quad hidden")
	p.visible = false
	p._emulate_update()
	check(not p.emulating and p.quad.visible and p._copy_vp.render_target_update_mode == SubViewport.UPDATE_DISABLED,
		"hidden: the copy sleeps, the quad back")
	GfxPanel3D.emulate_layers = false
	p.queue_free()
	_switch(true)
	var o := GfxPanel3D.make(Node2D.new(), Vector2i(64, 36), Vector2(1.0, 0.5625))
	WeaponHud.configure_panel(o)
	var om := o.quad.material_override as StandardMaterial3D
	check(not o.layer_ok and not o.layer_copy and not om.no_depth_test and om.render_priority == 0 and o._wanted_mode() == 0,
		"QC_OLD_WHEEL=1: in the eye buffer, depth-tested, priority 0, as before")
	o.free()
	_switch(false)

## One pass: the weapons built, the wheel opened by the grip, the stick round the segments. Returns
## {shots: [Image], closed_ms, open_ms, worst_ms}.
func _pass(old: bool) -> Dictionary:
	_switch(old)
	GfxPanel3D.emulate_layers = not old
	var game := root.get_node_or_null("Game")
	game.set("is_xr", true)
	var rig := Rig.new()
	root.add_child(rig)
	rig.head = Node3D.new()
	rig.add_child(rig.head)
	rig.head.position = Vector3(0, 1.65, 0)
	rig.right_hand = Node3D.new()
	rig.add_child(rig.right_hand)
	rig.left_hand = Node3D.new()
	rig.add_child(rig.left_hand)
	var cam := Camera3D.new()
	rig.head.add_child(cam)
	cam.current = true
	var w := PlayerWeapons.attach(rig)
	var n := 0
	while n < 1200 and (n < 90 or not PlayerWeapons.startup_warm_done()):
		await get_tree().process_frame
		n += 1
	GfxText.raw("WT_UNARMED")   # (the game's text table is in by the time a player opens the wheel)
	check(w.hud_panel != null, "%s: the VR HUD panel" % ("old" if old else "new"))
	var res := {"shots": [], "closed_ms": 0.0, "open_ms": 0.0, "worst_ms": 0.0}
	if w.hud_panel == null:
		rig.queue_free()
		return res
	var closed := 0.0
	for i in CLOSED_FRAMES:
		await get_tree().process_frame
		closed += float(clock.get("proc_ms")) + float(clock.get("phys_prev_ms"))
	res["closed_ms"] = closed / CLOSED_FRAMES
	w._mouse_ptr = Vector2.ZERO
	w._on_button("grip_click", true)
	n = 0
	var stage_up := false
	while not w.wheel_open and n < 200:
		await get_tree().process_frame
		n += 1
		if not w.wheel_open:
			stage_up = stage_up or w.hud.is_showing()
	check(w.wheel_open and w.hud_panel.visible, "%s: the wheel opened by the grip" % ("old" if old else "new"))
	# (11-30 follow-up) the weapons sent during the hold do not put the HUD stage (and so its layer) up before the wheel
	check(not stage_up, "%s: the stage stays down through the grip hold (nothing else on it)" % ("old" if old else "new"))
	var open := 0.0
	var worst := 0.0
	var due := -1
	var last_draw_ms := Time.get_ticks_msec()
	res["shot_frames"] = []
	res["rest"] = []
	for f in range(1, RUN_FRAMES + 1):
		if f % BROWSE_EVERY == 0:
			var seg := (f / BROWSE_EVERY + 3) % 8
			w._mouse_ptr = Vector2(sin(seg * TAU / 8.0), cos(seg * TAU / 8.0))
			if (f / BROWSE_EVERY) % 2 == 1:
				w._on_button("ax_button", true)
		await get_tree().process_frame
		var ms := float(clock.get("proc_ms")) + float(clock.get("phys_prev_ms"))
		if f > 10:
			open += ms
			worst = maxf(worst, ms)
		if f in SHOT_AT:
			due = f
		var since := Engine.get_process_frames() - w.hud_panel._ask_frame
		if since == 1:
			last_draw_ms = Time.get_ticks_msec()
		var quiet := since >= SETTLE and Time.get_ticks_msec() - last_draw_ms >= SETTLE_MS
		if due > 0 and (quiet or f - due >= SETTLE_MAX):
			due = -1
			(res["shot_frames"] as Array).append([f, since])
			(res["rest"] as Array).append(quiet)
			await RenderingServer.frame_post_draw
			var p := w.hud_panel
			var tex := p._copy_vp.get_texture() if p.emulating else p.viewport.get_texture()
			var img := tex.get_image()
			img.convert(Image.FORMAT_RGBA8)
			(res["shots"] as Array).append(img)
			if p.emulating:
				# the copy against the panel's own texture of the same frame (the layer must not lag behind)
				var own := p.viewport.get_texture().get_image()
				own.convert(Image.FORMAT_RGBA8)
				res["copy_same"] = int(res.get("copy_same", 0)) + (1 if own.get_data() == img.get_data() else 0)
	res["open_ms"] = open / (RUN_FRAMES - 10)
	res["worst_ms"] = worst
	if not old:
		check(w.hud_panel.emulating and not w.hud_panel.quad.visible, "new: the wheel drawn by the layer's copy (emulated)")
		check(int(res.get("copy_same", 0)) == (res["shots"] as Array).size(),
			"new: the layer's copy the same as the panel's own image in %d of %d frames" % [int(res.get("copy_same", 0)),
			(res["shots"] as Array).size()])
	w._on_release("grip_click", true)
	for i in 5:
		await get_tree().process_frame
	print("[test_wheel_layer] %s: closed %.3f ms, wheel open %.3f ms (worst %.2f) a frame of main-thread time; images at %s; kept text %d hits, %d builds; panel draws asked %d" % [
		"old" if old else "new", res["closed_ms"], res["open_ms"], res["worst_ms"], res["shot_frames"],
		GfxRenderer.text_kept_hits, GfxRenderer.text_kept_builds, w.hud_panel.draws_asked])
	rig.queue_free()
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
		# an image taken mid-animation in either pass is not compared: the movies' tweens run on the wall clock
		# (getTimer), so the same animation is at a different point in two runs
		var at_rest := bool(old["rest"][i]) and bool(now["rest"][i])
		print("[test_wheel_layer] image %d: worst %d%s" % [i, dw, "" if at_rest else " (mid-animation in a pass: not compared)"])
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
	check(cost <= BUDGET_MS, "the open wheel's main thread: +%.3f ms a frame (budget %.1f; before +%.3f)" % [cost, BUDGET_MS,
		float(old["open_ms"]) - float(old["closed_ms"])])
