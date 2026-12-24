extends SceneTree
## Perf round 72 on High (8) (converter/FORMATS.md "Perf round 72 on High (8)"): a movie is dirty only when something it
## draws changed (GfxPlayer.calls_dirty / QC_GFX_CALL_DIRTY=1 and GfxDisplayObject.hidden_skip / QC_GFX_HIDDEN_MARK=1:
## before). Proof by rendering: every engine frame of each scenario the movie's whole render of its current state
## (a second renderer, recorded) must equal what the movie last rendered on its own dirty flag (its renderer, recorded):
## triangles, colours, uvs, textures, materials and groups in order. A display write that did not mark the movie would
## show as a difference on the frame it happened. Beside it a second player of the same movie runs the old way (every
## handler call / frame dirties it) in lockstep: its renders must equal the precise player's (where both render) and the
## render counts are reported. Scenarios: hud.gfx as the weapon HUD has it (weapon, ammo, wanted stars and their flash,
## the wheel open / pointed / closed), the radar (minimap + minimap_main_map as GfxRadar assembles them: poses, bars, the
## wanted flash, the air bar), cellphone_ifruit (theme, time, sleep, home grid, d-pad), minimap_main_map alone, and
## synthetic clips whose onEnterFrame handler takes one write path per movie frame (display properties, visibility,
## drawing API including a stroke flushed by a later moveTo, text, text format and colours, Color / Transform objects,
## attach / remove / duplicate / swap, setMask on and off, blend mode, frame changes; writes inside a hidden clip, a
## hidden clip that holds a setMask mask, a timeline-mask's hidden child).
## Also (2) the onEnterFrame index (perf round 72 (8)): see _index_cases.
## Needs gamedata/ui (skips without) and the AVM1 library's renderer (its op record).
## Run: Godot --headless --path . --script res://scripts/tests/test_perf72_high8.gd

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
	if not GfxLibrary.has_movie("minimap"):
		print("skip: no gamedata/ui")
		quit(0)
		return
	_game_statics()
	if ClassDB.class_exists("Avm1Native") and ClassDB.class_has_method("Avm1Native", "set_skip_same"):
		_nat_probe = ClassDB.instantiate("Avm1Native")
	else:
		print("note: AVM1 library without set_skip_same (rebuild it): its _alpha / _visible sets mark always")
	_precise(true)
	if not GfxRenderer.native_gfx:
		print("skip: no native renderer (its op record)")
		quit(0)
		return
	if _only == "" or _only == "movies":
		await _movies()
	if _only == "" or _only == "synthetic":
		await _synthetic_paths()
	if _only == "" or _only == "radar":
		await _radar()
	if _only == "" or _only == "index":
		await _index_cases()
	_precise(true)
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)

## Under --script the UI classes' env-read static switches are not initialised: set them as the game has them.
func _game_statics() -> void:
	var env := func(k: String) -> String: return OS.get_environment(k)
	Avm1.NULL = RefCounted.new()
	Avm1._use_native = -1
	GfxPlayer.native_enter = env.call("QC_NATIVE_ENTER") != "0"
	GfxPlayer.native_advance = env.call("QC_ADVANCE_NATIVE") != "0"
	GfxRenderer.native_gfx = env.call("QC_NATIVE_GFX") != "0" and ClassDB.class_exists("GfxRenderNative")
	GfxRenderer.map_cull = env.call("QC_MAP_CULL") != "0"
	GfxRenderer.masks_enabled = not OS.has_environment("QC_UI_NOMASK")
	GfxRenderer.cpu_clip = env.call("QC_UI_CPU_CLIP") != "0"
	GfxRenderer.clip_fast = env.call("QC_UI_CLIP_FAST") != "0" and env.call("QC_FRONTLOAD") != "0"
	GfxRenderer.rect_snap = env.call("QC_RECT_SNAP") != "0"
	GfxRenderer.image_snap = env.call("QC_IMAGE_SNAP") != "0"
	GfxRenderer.text_snap = env.call("QC_TEXT_SNAP") if OS.has_environment("QC_TEXT_SNAP") else "floor"
	GfxRenderer.text_align_floor = env.call("QC_TEXT_ALIGN_FLOOR") != "0"
	GfxRenderer.text_snap_dy = float(env.call("QC_TEXT_SNAP_DY")) if OS.has_environment("QC_TEXT_SNAP_DY") else 0.45
	GfxRenderer.text_hint = env.call("QC_TEXT_HINT") != "0"
	GfxRadar.retained = env.call("QC_RADAR_RETAINED") != "0"
	GfxRadar.fg_kept = env.call("QC_RADAR_FG_KEPT") != "0"
	GfxRadar.skip_behind_loading = env.call("QC_RADAR_LOADING") != "1"
	_precise(true)

## The switches of this round: true = the new marks (the default), false = before.
func _precise(on: bool) -> void:
	if _both_precise:
		on = true
	GfxPlayer.calls_dirty = not on
	GfxDisplayObject.hidden_skip = on
	GfxDisplayObject.skip_same = on
	if _nat_probe != null:
		_nat_probe.set_skip_same(on)

## (QC8_BOTH_PRECISE=1: both players the new way: separates nondeterminism from the switches in the lockstep check)
var _both_precise := OS.get_environment("QC8_BOTH_PRECISE") == "1"
var _nat_probe: Object = null
var _only := OS.get_environment("QC8_ONLY")

# -- the render record ------------------------------------------------------------------------------------------------

## The triangles of a recorded render, in order, with each batch's material and the groups it sits in; consecutive
## batches with the same key joined (as test_perf72_high7).
func _flat(rec: Array) -> Array:
	var mat := {}
	var out: Array = []
	for e in rec:
		match str(e[0]):
			"m":
				mat[int(e[1])] = [e[2], e[3], e[4]]
			"g":
				out.append(["g", e[2], e[3]])
			"t":
				var key := [mat.get(int(e[1]), []), e[5]]
				if not out.is_empty() and str(out[-1][0]) == "t" and out[-1][1] == key:
					var pv: PackedVector2Array = out[-1][2]
					pv.append_array(e[2])
					out[-1][2] = pv
					var pc: PackedColorArray = out[-1][3]
					pc.append_array(e[3])
					out[-1][3] = pc
					var pu: PackedVector2Array = out[-1][4]
					pu.append_array(e[4])
					out[-1][4] = pu
				else:
					out.append(["t", key, (e[2] as PackedVector2Array).duplicate(), (e[3] as PackedColorArray).duplicate(),
						(e[4] as PackedVector2Array).duplicate()])
	return out

func _estr(e: Array) -> String:
	if e.is_empty() or str(e[0]) != "t":
		return str(e)
	return "t %s verts %d first %s last %s" % [e[1], (e[2] as PackedVector2Array).size(), (e[2] as PackedVector2Array)[0], (e[2] as PackedVector2Array)[-1]]

func _first_diff(a: Array, b: Array) -> String:
	for j in maxi(a.size(), b.size()):
		var ea: Array = a[j] if j < a.size() else []
		var eb: Array = b[j] if j < b.size() else []
		if ea != eb:
			return "entry %d of %d / %d: %s | %s" % [j, a.size(), b.size(), _estr(ea), _estr(eb)]
	return "-"

## One recorded render of `p` by `r` (its pixel transform as the player's own render has it).
func _rec_render(p: GfxPlayer, r: GfxRenderer) -> Array:
	r._nat.set_record(true)
	r.pixel_xform = p.get_global_transform_with_canvas()
	r.render(p)
	var rec: Array = r._nat.take_record()
	r._nat.set_record(false)
	return _flat(rec)

## A shadow renderer (its own canvas item) for whole renders of a player's current state.
func _shadow() -> GfxRenderer:
	var r := GfxRenderer.new()
	r.parent_item = RenderingServer.canvas_item_create()
	return r

## Steps a precise player `p` and a before player `q` of the same movie together. Each engine frame: stim(f) (with
## the precise switches while it acts on p's side, the before ones on q's), both tick, each renders when dirty. Checks:
## p's last render equals a whole render of p's current state every frame; q's renders equal p's where both render.
## stim: func(f: int, which: int) acting on side `which` (0 precise, 1 before).
class Run:
	var label := ""
	var frames := 0
	var p_renders := 0
	var q_renders := 0
	var shadow_bad := -1
	var shadow_msg := ""
	var lock_bad := -1
	var lock_msg := ""
	var compared := 0
	var own_p := -1
	var own_q := -1

func _lockstep(label: String, p: GfxPlayer, q: GfxPlayer, frames: int, stim: Callable, dt := 1.0 / 72.0,
		before_tick := Callable()) -> Run:
	var run := Run.new()
	run.label = label
	run.frames = frames
	var sh := _shadow()
	var p_last: Array = []
	var q_last: Array = []
	p.paused = true
	if q != null:
		q.paused = true
	p.dirty = true
	if q != null:
		q.dirty = true
	for f in frames:
		for side in (2 if q != null else 1):
			var pl: GfxPlayer = p if side == 0 else q
			_precise(side == 0)
			stim.call(f, side)
			if before_tick.is_valid():
				before_tick.call(f, side)
			pl.tick(dt)
			if pl.dirty:
				pl.dirty = false
				var rec := _rec_render(pl, pl.renderer)
				if side == 0:
					p_last = rec
					run.p_renders += 1
				else:
					q_last = rec
					run.q_renders += 1
		_precise(true)
		var whole := _rec_render(p, sh)
		if whole != p_last and run.shadow_bad < 0:
			run.shadow_bad = f
			run.shadow_msg = _first_diff(p_last, whole)
		if q != null:
			run.compared += 1
			if q_last != p_last and run.lock_bad < 0:
				run.lock_bad = f
				run.lock_msg = _first_diff(p_last, q_last)
	sh.free_items()
	RenderingServer.free_rid(sh.parent_item)
	_precise(true)
	return run

func _report(run: Run, lock_required := true) -> void:
	check(run.shadow_bad < 0, "%s: every frame the movie's last render equals a whole render of its state (%d frames)%s" % [
		run.label, run.frames, "" if run.shadow_bad < 0 else " FIRST DIFFERENCE frame %d: %s" % [run.shadow_bad, run.shadow_msg]])
	if lock_required:
		check(run.lock_bad < 0, "%s: the same output as the before player every frame%s" % [run.label,
			"" if run.lock_bad < 0 else " (first difference frame %d: %s)" % [run.lock_bad, run.lock_msg]])
	elif run.lock_bad >= 0:
		print("     (info) %s: the before player's output drifted from frame %d (wall-clock tweens)" % [run.label, run.lock_bad])
	print("     %s: renders %d before -> %d now, over %d frames%s" % [run.label, run.q_renders, run.p_renders, run.frames,
		"" if run.own_q < 0 else " (the movie's own part: %d -> %d)" % [run.own_q, run.own_p]])

# -- 1. the game's movies ---------------------------------------------------------------------------------------------

func _hud_stim(huds: Array) -> Callable:
	return func(f: int, side: int) -> void:
		var h: Node = huds[side]
		match f:
			20:
				h.set_weapon("WEAPON_PISTOL")
			24:
				h.set_ammo(60, 12, 12)
			70:
				h.set_ammo(59, 11, 12)
			110:
				h.set_wanted(2)
			150:
				h.flash_wanted(5000)
			260:
				h.stop_flash_wanted()
			300:
				h.set_wheel([{"name": "WEAPON_PISTOL", "ammo": 59, "clip": 11, "clip_size": 12, "selected": true, "equipped": true},
					{"name": "WEAPON_UNARMED", "ammo": -1, "clip": -1, "clip_size": 0, "selected": true, "equipped": false}])
				h.open_wheel(0)
			340:
				h.point(4)
			380:
				h.point(0)
			420:
				h.close_wheel()
			470:
				h.set_aiming(true)
			560:
				h.set_aiming(false)
			600:
				h.set_wanted(0)

func _phone_stim(ps: Array) -> Callable:
	return func(f: int, side: int) -> void:
		var p: GfxPlayer = ps[side]
		match f:
			5:
				p.call_method("SET_THEME", [1.0])
				p.call_method("SET_SLEEP_MODE", [false])
				p.call_method("SET_TITLEBAR_TIME", [12.0, 45.0, "MON"])
				p.call_method("SET_SOFT_KEYS", [1.0, true, 4.0])
				p.call_method("DISPLAY_DATA_SLOT", [1.0])
			60, 100, 140:
				p.call_method("SET_INPUT_EVENT", [4.0])   # right
			180:
				p.call_method("SET_INPUT_EVENT", [2.0])   # down
			220:
				p.call_method("SET_TITLEBAR_TIME", [12.0, 46.0, "MON"])
			300:
				p.call_method("SET_THEME", [2.0])

func _movies() -> void:
	# hud.gfx, set up by the weapon HUD
	var huds: Array = []
	for i in 2:
		var h: Node2D = (load("res://scripts/combat/weapon_hud.gd") as GDScript).new()
		root.add_child(h)
		huds.append(h)
	await process_frame
	var hp: GfxPlayer = huds[0].player
	var hq: GfxPlayer = huds[1].player
	if hp == null or hq == null:
		check(false, "hud: weapon HUD players made")
	else:
		for h in huds:
			h.set_process(false)
		# (the lockstep comparison is informational here: the HUD's tweens read getTimer, the wall clock, so two players
		# drift apart by a frame now and then whatever the switches; QC8_BOTH_PRECISE=1 shows it with both the new way)
		_report(_lockstep("hud (weapon HUD)", hp, hq, 650, _hud_stim(huds)), false)
	for h in huds:
		h.queue_free()
	await process_frame
	# the phone
	if GfxLibrary.has_movie("cellphone_ifruit"):
		var ps: Array = []
		for i in 2:
			var gp := GfxPlayer.new()
			root.add_child(gp)
			gp.load_movie("cellphone_ifruit")
			ps.append(gp)
		_report(_lockstep("cellphone_ifruit", ps[0], ps[1], 400, _phone_stim(ps)))
		for gp in ps:
			gp.queue_free()
		await process_frame
	# minimap_main_map and minimap alone (their own handlers, no game calls)
	for movie in ["minimap_main_map", "minimap"]:
		var ms: Array = []
		for i in 2:
			var gp := GfxPlayer.new()
			root.add_child(gp)
			gp.load_movie(movie)
			ms.append(gp)
		_report(_lockstep(movie + " (alone)", ms[0], ms[1], 300, func(_f: int, _s: int) -> void: pass))
		for gp in ms:
			gp.queue_free()
		await process_frame

# -- 2. the radar as GfxRadar assembles it ----------------------------------------------------------------------------

func _pose(rd: GfxRadar, i: int) -> void:
	# still for stretches (the movies' own dirtiness shows there), then turning
	if i < 120 or (i >= 200 and i < 300):
		rd.heading = 30.0
	else:
		rd.heading = 30.0 + (i % 200) * 1.3
	rd.world_pos = Vector2(195.0, -934.0) + (Vector2(i * 0.2, i * 0.1) if i >= 300 else Vector2.ZERO)
	rd.player_heading = rd.heading
	match i:
		40:
			rd.health = 61.0
		60:
			rd.ability = 40.0
		90:
			rd.wanted_flash = true
		200:
			rd.wanted_flash = false
		230:
			rd.air = 80.0
		250:
			rd.air = 60.0
		270:
			rd.air = -1.0
		320:
			rd.set_blips([["radar_waypoint", Vector2(230.0, -900.0), "HUD_COLOUR_YELLOW", false, 1.0]])

## The radar: its foreground (minimap) and main (minimap_main_map) movies. GfxRadar._process does what the game frame
## does (poses, bars, the blip placement, the kept map); the players are stepped here. The kept map's triangles are
## drawn outside the movie's renderer: the whole render leaves the map layer's custom draw out, as the kept render does.
func _radar() -> void:
	for keep in [false, true]:
		var rds: Array[GfxRadar] = []
		for k in 2:
			var vp := SubViewport.new()
			vp.size = Vector2i(764, 544)
			root.add_child(vp)
			var rd := GfxRadar.new()
			rd.keep_fg = keep
			rd.scale = Vector2(4, 4)
			rd.health = 49.0
			vp.add_child(rd)
			rds.append(rd)
		await process_frame
		for rd in rds:
			rd.set_process(false)
			rd.fg.paused = true
			rd.main.paused = true
			rd.fg.dirty = true          # (the first frame renders both parts in the record)
			rd.fg._place_split = false
			rd.main.dirty = true
		var tag := "kept fg" if keep else "whole fg"
		# the foreground: with the placed blips its output is the kept own part + this frame's placed part
		var run := Run.new()
		run.label = "radar minimap (%s)" % tag
		if keep:
			run.own_p = 0
			run.own_q = 0
		run.frames = 420
		var mrun := Run.new()
		mrun.label = "radar minimap_main_map (%s)" % tag
		mrun.frames = 420
		var sh := _shadow()
		var own: Array = [[], []]
		var placed: Array = [[], []]
		var mlast: Array = [[], []]
		for i in 420:
			for k in 2:
				_precise(k == 0)
				var rd := rds[k]
				_pose(rd, i)
				rd._process(1.0 / 72.0)
				# foreground
				var p := rd.fg
				p.tick(1.0 / 72.0)
				p.renderer._nat.set_record(true)
				if p._place_renderer != null:
					p._place_renderer._nat.set_record(true)
				var rc := p.renderer.render_count
				var pr := p.place_renders
				var any := false
				if p.place_from != null:
					p.renderer.pixel_xform = p.get_global_transform_with_canvas()
					if p._place_renderer == null:
						p._place_ensure()
						p._place_renderer._nat.set_record(true)
					any = p._render_placed()
				elif p.dirty:
					p.dirty = false
					p.renderer.pixel_xform = p.get_global_transform_with_canvas()
					p.renderer.render(p)
					any = true
				var rec: Array = p.renderer._nat.take_record()
				p.renderer._nat.set_record(false)
				var prec: Array = []
				if p._place_renderer != null:
					prec = p._place_renderer._nat.take_record()
					p._place_renderer._nat.set_record(false)
				if any:
					if k == 0:
						run.p_renders += 1
					else:
						run.q_renders += 1
					if p.place_from == null:
						own[k] = rec
						placed[k] = []
					else:
						if p.place_renders == pr and p.renderer.render_count != rc:
							own[k] = rec
							if k == 0:
								run.own_p += 1
							else:
								run.own_q += 1
						placed[k] = prec
				# main
				var m := rd.main
				m.tick(1.0 / 72.0)
				if m.dirty:
					m.dirty = false
					var mr := _rec_render(m, m.renderer)
					mlast[k] = mr
					if k == 0:
						mrun.p_renders += 1
					else:
						mrun.q_renders += 1
			_precise(true)
			var f0: Array = own[0].duplicate()
			f0.append_array(placed[0])
			var f1: Array = own[1].duplicate()
			f1.append_array(placed[1])
			var p0 := _flat(f0)
			var whole := _rec_render(rds[0].fg, sh)
			if whole != p0 and run.shadow_bad < 0:
				run.shadow_bad = i
				run.shadow_msg = _first_diff(p0, whole)
			if _flat(f1) != p0 and run.lock_bad < 0:
				run.lock_bad = i
				run.lock_msg = _first_diff(p0, _flat(f1))
			# main: the whole render without the map layer's custom draw (drawn by the kept map outside the record)
			var ls: GfxSprite = rds[0]._layer_sprite
			var cd: Callable = ls.custom_draw if ls != null else Callable()
			if ls != null and rds[0].kept:
				ls.custom_draw = Callable()
			var mwhole := _rec_render(rds[0].main, sh)
			if ls != null:
				ls.custom_draw = cd
			if rds[0].kept and mwhole != mlast[0] and mrun.shadow_bad < 0:
				mrun.shadow_bad = i
				mrun.shadow_msg = _first_diff(mlast[0], mwhole)
			if rds[0].kept and mlast[1] != mlast[0] and mrun.lock_bad < 0:
				mrun.lock_bad = i
				mrun.lock_msg = _first_diff(mlast[0], mlast[1])
		_report(run)
		if rds[0].kept:
			_report(mrun)
		sh.free_items()
		RenderingServer.free_rid(sh.parent_item)
		for rd in rds:
			rd.get_parent().queue_free()
		await process_frame
	_precise(true)

# -- 3. synthetic write paths -----------------------------------------------------------------------------------------

## One write per movie frame, by index; nothing in between, so a path that does not mark shows on its own frame.
var _ops: Array[String] = []

func _num(v: Avm1, o: Variant, k: String) -> float:
	return Avm1.to_number(v.get_member(o, k))

## Builds the synthetic clips under `p`'s root (the same in both players) and returns the handler.
func _synth_setup(p: GfxPlayer) -> Dictionary:
	var vm := p.vm
	var r := p.root_clip()
	var ro := r.as_object()
	var d := r.next_highest_depth() - GfxDisplayObject.DEPTH_OFFSET
	var mk := func(parent: Variant, nm: String, depth: int) -> Variant:
		return vm.call_method_on(parent, "createEmptyMovieClip", [nm, float(depth)])
	var box := func(c: Variant, col: float, w: float, h: float) -> void:
		vm.call_method_on(c, "beginFill", [col, 100.0])
		vm.call_method_on(c, "moveTo", [0.0, 0.0])
		vm.call_method_on(c, "lineTo", [w, 0.0])
		vm.call_method_on(c, "lineTo", [w, h])
		vm.call_method_on(c, "lineTo", [0.0, h])
		vm.call_method_on(c, "lineTo", [0.0, 0.0])
		vm.call_method_on(c, "endFill", [])
	var s := {}
	s["a"] = mk.call(ro, "qcA", d + 1)
	box.call(s["a"], 0xff8000, 40.0, 30.0)
	vm.set_member(s["a"], "_x", 50.0)
	vm.set_member(s["a"], "_y", 40.0)
	s["b"] = mk.call(ro, "qcB", d + 2)
	box.call(s["b"], 0x0080ff, 20.0, 20.0)
	vm.set_member(s["b"], "_x", 70.0)
	vm.set_member(s["b"], "_y", 50.0)
	s["draw"] = mk.call(ro, "qcDraw", d + 3)
	vm.call_method_on(ro, "createTextField", ["qcText", float(d + 4), 10.0, 100.0, 200.0, 40.0])
	s["text"] = vm.get_member(ro, "qcText")
	vm.set_member(s["text"], "text", "QC")
	vm.set_member(s["text"], "border", true)
	vm.set_member(s["text"], "background", true)
	# a hidden container with content, and a hidden container holding a setMask mask
	s["hid"] = mk.call(ro, "qcHidden", d + 5)
	s["hidc"] = mk.call(s["hid"], "inner", 1)
	box.call(s["hidc"], 0x00ff00, 30.0, 30.0)
	vm.set_member(s["hid"], "_visible", false)
	s["mhid"] = mk.call(ro, "qcMaskHolder", d + 6)
	s["mask"] = mk.call(s["mhid"], "m", 1)
	box.call(s["mask"], 0xffffff, 25.0, 25.0)
	vm.set_member(s["mhid"], "_visible", false)
	s["masked"] = mk.call(ro, "qcMasked", d + 7)
	box.call(s["masked"], 0xff00ff, 60.0, 60.0)
	vm.set_member(s["masked"], "_x", 150.0)
	vm.call_method_on(s["masked"], "setMask", [s["mask"]])
	# a sprite with a timeline-mask child: a hidden clip under a clip-depth mask still draws as mask geometry
	s["tm"] = mk.call(ro, "qcTM", d + 8)
	s["tmmask"] = mk.call(s["tm"], "mk", 1)
	s["tmmaskc"] = mk.call(s["tmmask"], "c", 1)
	box.call(s["tmmaskc"], 0xffffff, 30.0, 30.0)
	s["tmbody"] = mk.call(s["tm"], "body", 2)
	box.call(s["tmbody"], 0x804000, 50.0, 50.0)
	vm.set_member(s["tm"], "_x", 220.0)
	var tmd: GfxDisplayObject = (s["tmmask"] as AsObject).display()
	tmd.clip_depth = (s["tmbody"] as AsObject).display().depth
	vm.set_member(s["tmmaskc"], "_visible", false)
	s["handler"] = mk.call(ro, "qcHandler", d + 9)
	s["n"] = 0
	s["dup"] = null
	s["kid"] = null
	return s

## The write of frame n (the handler's n-th call).
func _synth_op(p: GfxPlayer, s: Dictionary, n: int) -> String:
	var vm := p.vm
	var ro := p.root_clip().as_object()
	var a: Variant = s["a"]
	var ops := ["x", "y", "xscale", "yscale", "rotation", "alpha", "hide", "show", "width", "height",
		"draw_box", "line_pending", "move_flush", "line_style_flush", "clear", "fill_flush",
		"text", "html", "textColor", "textFormat", "border", "borderColor", "background", "backgroundColor",
		"text_width", "text_visible", "setRGB", "colorTransform", "matrix", "blendMode", "attach", "kid_x", "remove_kid",
		"duplicate", "remove_dup", "swap", "mask_off", "mask_on", "hidden_inner_x", "hidden_inner_draw", "hidden_show",
		"hidden_hide", "mask_holder_x", "mask_x", "tm_hidden_child_x", "tm_hidden_child_draw", "same_x", "nothing"]
	var op: String = ops[n % ops.size()]
	var k := float(n)
	match op:
		"x": vm.set_member(a, "_x", 50.0 + fmod(k, 7.0))
		"y": vm.set_member(a, "_y", 40.0 + fmod(k, 5.0))
		"xscale": vm.set_member(a, "_xscale", 100.0 + fmod(k, 9.0))
		"yscale": vm.set_member(a, "_yscale", 100.0 + fmod(k, 11.0))
		"rotation": vm.set_member(a, "_rotation", fmod(k, 13.0))
		"alpha": vm.set_member(a, "_alpha", 50.0 + fmod(k, 17.0))
		"hide": vm.set_member(s["b"], "_visible", false)
		"show": vm.set_member(s["b"], "_visible", true)
		"width": vm.set_member(s["b"], "_width", 20.0 + fmod(k, 6.0))
		"height": vm.set_member(s["b"], "_height", 20.0 + fmod(k, 4.0))
		"draw_box":
			vm.call_method_on(s["draw"], "beginFill", [float(0x10 * (n % 16)), 100.0])
			vm.call_method_on(s["draw"], "moveTo", [300.0, 10.0])
			vm.call_method_on(s["draw"], "lineTo", [330.0, 10.0])
			vm.call_method_on(s["draw"], "lineTo", [330.0, 30.0])
			vm.call_method_on(s["draw"], "endFill", [])
		"line_pending":
			vm.call_method_on(s["draw"], "lineStyle", [2.0, 0xffffff, 100.0])
			vm.call_method_on(s["draw"], "moveTo", [300.0, 60.0])
			vm.call_method_on(s["draw"], "lineTo", [340.0, 70.0 + fmod(k, 3.0)])
		"move_flush":
			vm.call_method_on(s["draw"], "moveTo", [300.0, 90.0])   # (the pending stroke goes into the draws here)
		"line_style_flush":
			vm.call_method_on(s["draw"], "lineTo", [320.0, 95.0])
			# (next frame's op flushes it)
		"clear":
			vm.call_method_on(s["draw"], "lineStyle", [1.0, 0xff0000, 100.0])   # (flushes the last stroke, then)
			vm.call_method_on(s["draw"], "clear", [])
		"fill_flush":
			vm.call_method_on(s["draw"], "beginFill", [0x00ffff, 100.0])
			vm.call_method_on(s["draw"], "moveTo", [300.0, 100.0])
			vm.call_method_on(s["draw"], "lineTo", [320.0, 100.0])
			vm.call_method_on(s["draw"], "lineTo", [320.0, 120.0])
			vm.call_method_on(s["draw"], "beginFill", [0xff00ff, 100.0])   # (ends the first fill: it goes into the draws)
		"text": vm.set_member(s["text"], "text", "QC %d" % n)
		"html":
			vm.set_member(s["text"], "html", true)
			vm.set_member(s["text"], "htmlText", "<font color='#ff0000'>QC</font> %d" % n)
		"textColor": vm.set_member(s["text"], "textColor", float(0x00ff00 + n))
		"textFormat":
			var tf: Variant = vm.construct(vm.get_member(vm.global, "TextFormat"), [])
			vm.set_member(tf, "size", 14.0 + float(n % 4))
			vm.call_method_on(s["text"], "setTextFormat", [tf])
		"border": vm.set_member(s["text"], "border", true)   # (on from the set-up: the colours below change alone)
		"borderColor": vm.set_member(s["text"], "borderColor", float(0x0000ff + n))
		"background": vm.set_member(s["text"], "background", true)
		"backgroundColor": vm.set_member(s["text"], "backgroundColor", float(0x202020 + n))
		"text_width": vm.set_member(s["text"], "_width", 180.0 + fmod(k, 10.0))
		"text_visible": vm.set_member(s["text"], "_visible", n % 2 == 0)
		"setRGB":
			var c: Variant = vm.construct(vm.get_member(vm.global, "Color"), [a])
			vm.call_method_on(c, "setRGB", [float(0x112233 + n)])
		"colorTransform":
			var tr: Variant = vm.get_member(s["b"], "transform")
			var ct: Variant = vm.construct(vm.get_member(vm.get_member(vm.get_member(vm.global, "flash"), "geom"), "ColorTransform"),
				[1.0, 0.5, 0.5, 1.0, float(n % 30), 0.0, 0.0, 0.0])
			vm.set_member(tr, "colorTransform", ct)
		"matrix":
			var tr2: Variant = vm.get_member(s["b"], "transform")
			var mx: Variant = vm.construct(vm.get_member(vm.get_member(vm.get_member(vm.global, "flash"), "geom"), "Matrix"),
				[1.0, 0.0, 0.0, 1.0, 70.0 + fmod(k, 3.0), 50.0])
			vm.set_member(tr2, "matrix", mx)
		"blendMode": vm.set_member(s["b"], "blendMode", 8.0 if n % 2 == 0 else 1.0)
		"attach":
			s["kid"] = vm.call_method_on(a, "createEmptyMovieClip", ["kid", 5.0])
			vm.call_method_on(s["kid"], "beginFill", [0xffff00, 100.0])
			vm.call_method_on(s["kid"], "moveTo", [0.0, 0.0])
			vm.call_method_on(s["kid"], "lineTo", [10.0, 0.0])
			vm.call_method_on(s["kid"], "lineTo", [10.0, 10.0])
			vm.call_method_on(s["kid"], "endFill", [])
		"kid_x":
			if s["kid"] != null:
				vm.set_member(s["kid"], "_x", 5.0 + fmod(k, 4.0))
		"remove_kid":
			if s["kid"] != null:
				vm.call_method_on(s["kid"], "removeMovieClip", [])
				s["kid"] = null
		"duplicate":
			s["dup"] = vm.call_method_on(s["b"], "duplicateMovieClip", ["qcDup", 900.0])
			if s["dup"] != null:
				vm.set_member(s["dup"], "_x", 120.0)
		"remove_dup":
			if s["dup"] != null:
				vm.call_method_on(s["dup"], "removeMovieClip", [])
				s["dup"] = null
		"swap": vm.call_method_on(a, "swapDepths", [s["b"]])
		"mask_off": vm.call_method_on(s["masked"], "setMask", [null])
		"mask_on": vm.call_method_on(s["masked"], "setMask", [s["mask"]])
		"hidden_inner_x": vm.set_member(s["hidc"], "_x", fmod(k, 9.0))
		"hidden_inner_draw":
			vm.call_method_on(s["hidc"], "beginFill", [0x123456, 100.0])
			vm.call_method_on(s["hidc"], "moveTo", [0.0, 0.0])
			vm.call_method_on(s["hidc"], "lineTo", [5.0, 0.0])
			vm.call_method_on(s["hidc"], "lineTo", [5.0, 5.0])
			vm.call_method_on(s["hidc"], "endFill", [])
		"hidden_show": vm.set_member(s["hid"], "_visible", true)
		"hidden_hide": vm.set_member(s["hid"], "_visible", false)
		"mask_holder_x": vm.set_member(s["mhid"], "_x", fmod(k, 7.0))      # (moves the mask: what it masks changes)
		"mask_x": vm.set_member(s["mask"], "_y", fmod(k, 5.0))
		"tm_hidden_child_x": vm.set_member(s["tmmaskc"], "_x", fmod(k, 6.0))   # (mask geometry, hidden or not)
		"tm_hidden_child_draw":
			vm.call_method_on(s["tmmaskc"], "beginFill", [0xffffff, 100.0])
			vm.call_method_on(s["tmmaskc"], "moveTo", [30.0, 0.0])
			vm.call_method_on(s["tmmaskc"], "lineTo", [40.0 + fmod(k, 3.0), 0.0])
			vm.call_method_on(s["tmmaskc"], "lineTo", [40.0, 20.0])
			vm.call_method_on(s["tmmaskc"], "endFill", [])
		"same_x": vm.set_member(a, "_x", _num(vm, a, "_x"))
		_: pass
	return op

func _synthetic_paths() -> void:
	var ps: Array[GfxPlayer] = []
	var ss: Array = []
	for i in 2:
		var gp := GfxPlayer.new()
		root.add_child(gp)
		gp.load_movie("minimap_main_map")
		ps.append(gp)
	for i in 2:
		_precise(i == 0)
		var s := _synth_setup(ps[i])
		ss.append(s)
		var me := i
		var fn := AsFunction.new()
		fn.fname = "qcWrite"
		fn.native_fn = func(_vm: Variant, _this: Variant, _args: Array) -> Variant:
			var sd: Dictionary = ss[me]
			var op := _synth_op(ps[me], sd, int(sd["n"]))
			if me == 0:
				_ops.append(op)
			sd["n"] = int(sd["n"]) + 1
			return null
		ps[i].vm.set_member(s["handler"], "onEnterFrame", fn)
	_precise(true)
	_ops.clear()
	# 30 Hz movie frames over 72 Hz engine frames: each op stands alone for 2-3 engine frames
	var run := _lockstep("synthetic write paths", ps[0], ps[1], 900, func(_f: int, _s: int) -> void: pass)
	_report(run)
	var kinds := {}
	for o in _ops:
		kinds[o] = true
	check(kinds.size() >= 45, "synthetic: every write path ran (%d kinds over %d writes)" % [kinds.size(), _ops.size()])
	check(run.p_renders < run.q_renders, "synthetic: fewer renders than before (%d < %d)" % [run.p_renders, run.q_renders])
	for gp in ps:
		gp.queue_free()
	await process_frame

# -- 4. the onEnterFrame index ----------------------------------------------------------------------------------------

## The index (Avm1Native, QC_ENTER_INDEX=0: the plain walk): two players of the same movie stepped together, one with
## the index, one with the plain walk; every frame the same handler / clip-event calls (clip path, function) in the same
## order and the same display tree after it. Synthetic clips under the root change, during the walk (from handlers) and
## between walks (from game code), everything the index depends on: handlers set / deleted on later and earlier clips and
## deep in subtrees that held none, a handler removing a later candidate and its own parent, clips attached deep with a
## handler, a child renamed to / from onEnterFrame, a __proto__ swapped to / from a prototype with a handler, a handler
## put on a shared prototype, swapDepths reordering two handlers.
var _icalls := {}

func _ifn(tag: String, act: Callable = Callable()) -> AsFunction:
	var f := AsFunction.new()
	f.fname = tag
	f.native_fn = func(vm: Variant, this: Variant, _args: Array) -> Variant:
		_icalls[tag] = int(_icalls.get(tag, 0)) + 1
		if act.is_valid():
			act.call(vm, this)
		return null
	return f

## The synthetic tree (the same in both players); `side` keys the handlers' counters.
func _idx_setup(p: GfxPlayer, side: int) -> Dictionary:
	var vm := p.vm
	var ro := p.root_clip().as_object()
	var d := p.root_clip().next_highest_depth() - GfxDisplayObject.DEPTH_OFFSET
	var mk := func(parent: Variant, nm: String, depth: int) -> Variant:
		return vm.call_method_on(parent, "createEmptyMovieClip", [nm, float(depth)])
	var s := {"side": side}
	s["first"] = mk.call(ro, "ixFirst", d + 1)
	s["deep"] = mk.call(ro, "ixDeep", d + 2)
	var cur: Variant = s["deep"]
	for i in 5:
		cur = mk.call(cur, "lvl%d" % i, 1)
		mk.call(cur, "side%d" % i, 2)
	s["leaf"] = cur
	s["mid"] = mk.call(ro, "ixMid", d + 3)
	s["victim"] = mk.call(ro, "ixVictim", d + 4)
	s["vchild"] = mk.call(s["victim"], "kid", 1)
	s["last"] = mk.call(ro, "ixLast", d + 5)
	s["named"] = mk.call(ro, "ixNamed", d + 6)
	s["namedkid"] = mk.call(s["named"], "notyet", 1)
	s["protoed"] = mk.call(ro, "ixProtoed", d + 7)
	s["shared_a"] = mk.call(ro, "ixSharedA", d + 8)
	s["shared_b"] = mk.call(s["deep"], "ixSharedB", 9)
	var sp := AsObject.new(vm.movieclip_proto)
	s["sp"] = sp
	(s["shared_a"] as AsObject).set_member(vm, "__proto__", sp)
	(s["shared_b"] as AsObject).set_member(vm, "__proto__", sp)
	var hp := AsObject.new(vm.movieclip_proto)
	hp.set_member(vm, "onEnterFrame", _ifn("%d:hproto" % side))
	s["hp"] = hp
	s["swap_a"] = mk.call(ro, "ixSwapA", d + 10)
	s["swap_b"] = mk.call(ro, "ixSwapB", d + 11)
	vm.set_member(s["swap_a"], "onEnterFrame", _ifn("%d:swap_a" % side))
	vm.set_member(s["swap_b"], "onEnterFrame", _ifn("%d:swap_b" % side))
	vm.set_member(s["mid"], "onEnterFrame", _ifn("%d:mid" % side))
	return s

## The schedule: frame -> what happens (during the walk: from ixFirst's / ixMid's handler; between walks: here).
func _idx_step(p: GfxPlayer, s: Dictionary, f: int) -> void:
	var vm := p.vm
	var side: int = s["side"]
	var mk := func(parent: Variant, nm: String, depth: int) -> Variant:
		return vm.call_method_on(parent, "createEmptyMovieClip", [nm, float(depth)])
	match f:
		5:   # between walks: a handler deep in a subtree that held none
			vm.set_member(s["leaf"], "onEnterFrame", _ifn("%d:leaf" % side))
		12:  # during the walk: ixFirst sets a handler on a later sibling (called this frame, as the plain walk does)
			vm.set_member(s["first"], "onEnterFrame", _ifn("%d:first" % side, func(v: Variant, _t: Variant) -> void:
				if not s.has("last_set"):
					s["last_set"] = true
					v.set_member(s["last"], "onEnterFrame", _ifn("%d:last" % side))))
		20:  # during the walk: ixMid attaches a clip with a handler deep under ixDeep (already walked: next frame)
			vm.set_member(s["mid"], "onEnterFrame", _ifn("%d:mid2" % side, func(v: Variant, _t: Variant) -> void:
				if not s.has("deep_added"):
					s["deep_added"] = true
					var nc: Variant = v.call_method_on(s["leaf"], "createEmptyMovieClip", ["added", 7.0])
					v.set_member(nc, "onEnterFrame", _ifn("%d:added" % side))
					# and one under a later sibling (walked this frame)
					var nc2: Variant = v.call_method_on(s["victim"], "createEmptyMovieClip", ["added2", 8.0])
					v.set_member(nc2, "onEnterFrame", _ifn("%d:added2" % side))))
		30:  # between walks: delete the deep handler
			vm.set_member(s["leaf"], "onEnterFrame", null)
		40:  # during the walk: ixMid removes ixVictim (a later candidate, with the handler added under it)
			vm.set_member(s["mid"], "onEnterFrame", _ifn("%d:mid3" % side, func(v: Variant, t: Variant) -> void:
				if not s.has("removed"):
					s["removed"] = true
					v.call_method_on(s["victim"], "removeMovieClip", [])))
		50:  # a child renamed to onEnterFrame hides ixNamed's prototype handler; renamed back later
			(s["named"] as AsObject).set_member(vm, "__proto__", s["hp"])
		60:
			vm.set_member(s["namedkid"], "_name", "onEnterFrame")
		70:
			vm.set_member(s["namedkid"], "_name", "back")
		80:  # __proto__ to / from a prototype with a handler
			(s["protoed"] as AsObject).set_member(vm, "__proto__", s["hp"])
		90:
			(s["protoed"] as AsObject).set_member(vm, "__proto__", vm.movieclip_proto)
		100: # a handler on a shared prototype (two clips, one deep)
			(s["sp"] as AsObject).set_member(vm, "onEnterFrame", _ifn("%d:shared" % side))
		110: # swapDepths reorders two handlers
			vm.call_method_on(s["swap_a"], "swapDepths", [s["swap_b"]])
		120: # between walks: attach a deep clip whose handler comes from its prototype
			var nc: Variant = mk.call(s["leaf"], "protoKid", 3)
			(nc as AsObject).set_member(vm, "__proto__", s["hp"])
		130: # the shared prototype's handler removed
			(s["sp"] as AsObject).set_member(vm, "onEnterFrame", null)
		140: # during the walk: a handler removes its own parent's subtree (ixDeep, with the leaf handlers)
			vm.set_member(s["first"], "onEnterFrame", _ifn("%d:first2" % side, func(v: Variant, _t: Variant) -> void:
				if not s.has("deep_gone"):
					s["deep_gone"] = true
					v.call_method_on(s["deep"], "removeMovieClip", [])))

func _index_cases() -> void:
	var probe := GfxPlayer.new()
	root.add_child(probe)
	probe.load_movie("minimap")
	var nat: Object = probe.vm._native
	probe.queue_free()
	if nat == null or not nat.has_method(&"set_enter_index"):
		print("skip index: no AVM1 library with the round-8 index")
		return
	for movie in ["hud", "cellphone_ifruit", "minimap_main_map"]:
		if not GfxLibrary.has_movie(movie):
			continue
		var nodes: Array[Node] = []
		for i in 2:
			var n: Node
			if movie == "hud":
				n = (load("res://scripts/combat/weapon_hud.gd") as GDScript).new()
			else:
				var gp := GfxPlayer.new()
				gp.load_movie(movie)
				n = gp
			root.add_child(n)
			nodes.append(n)
		for i in 6:
			await process_frame
		var ps: Array[GfxPlayer] = []
		for n in nodes:
			ps.append(n if n is GfxPlayer else n.get("player"))
		var ss: Array = []
		for i in 2:
			ps[i].paused = true
			ps[i].log_walk = true
			ps[i].walk_log.clear()
			ss.append(_idx_setup(ps[i], i))
		_icalls.clear()
		var same := true
		var same_tree := true
		var first_bad := ""
		var calls := 0
		var v0 := 0
		var walks := 0
		var clips := 0
		for f in 160:
			for i in 2:
				_idx_step(ps[i], ss[i], f)
				ps[i].vm._native.set_enter_index(i == 0)
				if i == 0:
					v0 = int(ps[0].vm._native.enter_index_visited())
				ps[i].tick(1.0 / 30.0)
				if i == 0:
					walks += 1
					var vis := int(ps[0].vm._native.enter_index_visited()) - v0
					if f >= 150:
						clips = maxi(clips, vis)
			ps[1].vm._native.set_enter_index(OS.get_environment("QC_ENTER_INDEX") != "0")
			var l0: Array = []
			var l1: Array = []
			for e in ps[0].walk_log:
				l0.append([e[0], e[1], str(e[2]).substr(2) if e.size() > 2 else ""])
			for e in ps[1].walk_log:
				l1.append([e[0], e[1], str(e[2]).substr(2) if e.size() > 2 else ""])
			if l0 != l1:
				if same:
					first_bad = "frame %d: %s | %s" % [f, str(l0.slice(0, 8)), str(l1.slice(0, 8))]
				same = false
			calls += l0.size()
			ps[0].walk_log.clear()
			ps[1].walk_log.clear()
			if _idx_tree(ps[0]) != _idx_tree(ps[1]):
				same_tree = false
		check(same and calls > 0, "index %s: the same calls in the same order as the plain walk over 160 movie frames (%d calls)%s" % [
			movie, calls, "" if same else " first difference " + first_bad])
		check(same_tree, "index %s: the same display tree after every frame" % movie)
		var total := _count_sprites(ps[0].root_clip())
		check(clips < total, "index %s: the walk visits %d of %d clips at the end" % [movie, clips, total])
		for key in ["leaf", "first", "last", "added", "added2", "mid3", "hproto", "shared", "swap_a", "swap_b", "first2"]:
			var a := int(_icalls.get("0:" + key, -1))
			var b := int(_icalls.get("1:" + key, -2))
			check(a == b and a > 0, "index %s: '%s' called alike (%d / %d)" % [movie, key, a, b])
		for n in nodes:
			n.queue_free()
		await process_frame

func _count_sprites(c: GfxDisplayObject) -> int:
	if not (c is GfxSprite):
		return 0
	var n := 1
	for ch in (c as GfxSprite).children:
		n += _count_sprites(ch)
	return n

func _idx_tree(p: GfxPlayer) -> Array:
	var out: Array = []
	_idx_snap(p.root_clip(), out)
	return out

func _idx_snap(c: GfxDisplayObject, out: Array) -> void:
	out.append("%s|%s|%s" % [c.name, c.visible, c.removed])
	if c is GfxSprite:
		for ch in (c as GfxSprite).children:
			_idx_snap(ch, out)
