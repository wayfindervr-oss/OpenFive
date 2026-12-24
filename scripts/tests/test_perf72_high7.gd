extends SceneTree
## Perf round 72 on High (7) (converter/FORMATS.md "Perf round 72 on High (7)"): main-thread cuts that change nothing
## anyone sees or meets, each against its own "before" switch:
##  1. The movies' frame walk (GfxPlayer._frame): the native onEnterFrame walk's member lookup without the GDScript
##     child_by_name call (Avm1Native.set_enter_fast / QC_ENTER_FAST=0) and the advance walk in the native core
##     (QC_ADVANCE_NATIVE=0). Two players of the same movie, one each way, stepped together: every frame the same calls
##     (clip path, handler / clip event, function name) in the same order, the same display tree after it (every
##     clip's frame, playing, visibility, matrix) and the same dirty flag. Movies: hud (the weapon HUD's, set up by
##     weapon_hud.gd), minimap, minimap_main_map, cellphone_ifruit, plus synthetic clips: a child named onEnterFrame
##     (it hides the prototype's handler; the clip's own handler still wins), a handler on the prototype only, a handler
##     that removes a sibling during the walk.
##  2. The radar foreground's placed blips (GfxPlayer.place_from; QC_RADAR_FG_KEPT=0): two radars (whole render every
##     frame vs the movie's own part kept), driven through the same poses with script blips, the wanted flash and bar
##     changes: every frame the triangles both send to the canvas (vertices, colours, uvs, texture, material, groups, in
##     order) are the same; the kept radar re-renders its own part only on its own changes.
## Needs gamedata/ui (skips without) and the AVM1 library (part 1 skips without).
## Run: Godot --headless --path . --script res://scripts/tests/test_perf72_high7.gd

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
	await _walks()
	await _radar_fg()
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)

## Under --script the UI classes' env-read static switches are not initialised (the "Compile Error: Game" retry): set
## them as the game has them, so both sides of every comparison run the shipping paths.
func _game_statics() -> void:
	var env := func(k: String) -> String: return OS.get_environment(k)
	Avm1.NULL = RefCounted.new()   # (the native core checks the Variant layout with it: without it, the slow API path)
	Avm1._use_native = -1   # (re-read: QC_NATIVE_AVM1 and the library)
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

# -- 1. the frame walk ------------------------------------------------------------------------------------------------

func _snapshot(c: GfxDisplayObject, out: Array) -> void:
	var s := "%s|%s|%s" % [c.target_path() if c.parent != null or c.is_level_root() else c.name, c.visible, c.matrix]
	if c is GfxSprite:
		var sp: GfxSprite = c
		s += "|%d/%d|%s|%s" % [sp.cur, sp.total, sp.playing, sp.removed]
		out.append(s)
		for ch in sp.children:
			_snapshot(ch, out)
	else:
		out.append(s)

func _tree(p: GfxPlayer) -> Array:
	var out: Array = []
	var keys := p.levels.keys()
	keys.sort()
	for k in keys:
		_snapshot(p.levels[k], out)
	return out

var _calls := {}

func _fn(tag: String, removes: String = "") -> AsFunction:
	var f := AsFunction.new()
	f.fname = tag.get_slice(":", 1)   # (the same name in both players; the count is per player)
	f.native_fn = func(vm: Variant, this: Variant, _args: Array) -> Variant:
		_calls[tag] = int(_calls.get(tag, 0)) + 1
		if removes != "" and this is AsClip:
			var me: GfxDisplayObject = (this as AsClip).target
			var par: GfxSprite = me.parent
			var v: GfxDisplayObject = par.child_by_name(removes) if par != null else null
			if v is GfxSprite:
				(v as GfxSprite).remove_clip()
		return null
	return f

## Synthetic clips under the root (the same in both players).
func _synthetic(p: GfxPlayer, key: String) -> void:
	var root := p.root_clip()
	var d := root.next_highest_depth()
	var a := root.create_empty("qcOwn", d)
	p.vm.set_member(a.as_object(), "onEnterFrame", _fn(key + ":own"))
	var b := root.create_empty("qcHidden", d + 1)
	b.create_empty("onEnterFrame", b.next_highest_depth())
	var proto := AsObject.new(p.vm.object_proto)
	proto.props["onEnterFrame"] = _fn(key + ":proto_hidden")
	b.as_object().proto = proto
	var c := root.create_empty("qcProto", d + 2)
	var proto2 := AsObject.new(p.vm.object_proto)
	proto2.props["onEnterFrame"] = _fn(key + ":proto")
	c.as_object().proto = proto2
	var e := root.create_empty("qcBoth", d + 3)
	e.create_empty("onEnterFrame", e.next_highest_depth())
	p.vm.set_member(e.as_object(), "onEnterFrame", _fn(key + ":both"))
	var r := root.create_empty("qcRemover", d + 4)
	r.create_empty("inner", 1)
	p.vm.set_member(r.as_object(), "onEnterFrame", _fn(key + ":remover", "qcVictim"))
	var v := root.create_empty("qcVictim", d + 5)
	p.vm.set_member(v.as_object(), "onEnterFrame", _fn(key + ":victim"))

func _player_of(n: Node) -> GfxPlayer:
	if n is GfxPlayer:
		return n
	var p: Variant = n.get("player")
	return p as GfxPlayer

func _walks() -> void:
	var probe := GfxPlayer.new()
	root.add_child(probe)
	probe.load_movie("minimap")
	if probe.vm._native == null or not probe.vm._native.has_method(&"advance_walk_levels"):
		print("skip walks: no AVM1 library with the round-7 walk")
		probe.queue_free()
		return
	probe.queue_free()
	for movie in ["hud", "minimap", "minimap_main_map", "cellphone_ifruit"]:
		if not GfxLibrary.has_movie(movie):
			print("skip %s: not exported" % movie)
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
		for i in 12:
			await process_frame
		var ps: Array[GfxPlayer] = []
		for n in nodes:
			ps.append(_player_of(n))
		if ps[0] == null or ps[1] == null:
			check(false, "walk %s: players made" % movie)
			continue
		for i in 2:
			ps[i].paused = true
			ps[i].log_walk = true
			ps[i].walk_log.clear()
			ps[i]._adv_native = i   # 0: the GDScript advance walk (before), 1: the native one
			_synthetic(ps[i], "%s%d" % [movie, i])
		_calls.clear()
		var same_log := true
		var same_tree := true
		var same_dirty := true
		var n_calls := 0
		var first_bad := ""
		for f in 150:
			for i in 2:
				ps[i].vm._native.set_enter_fast(i == 1)
				ps[i].dirty = false
				ps[i].tick(1.0 / 30.0)
			ps[1].vm._native.set_enter_fast(true)
			if ps[0].walk_log != ps[1].walk_log:
				if same_log:
					first_bad = "frame %d: %s | %s" % [f, str(ps[0].walk_log.slice(0, 6)), str(ps[1].walk_log.slice(0, 6))]
				same_log = false
			n_calls += ps[0].walk_log.size()
			ps[0].walk_log.clear()
			ps[1].walk_log.clear()
			if _tree(ps[0]) != _tree(ps[1]):
				same_tree = false
			if ps[0].dirty != ps[1].dirty:
				same_dirty = false
		var own0 := int(_calls.get(movie + "0:own", 0))
		check(same_log and n_calls > 0, "walk %s: the same calls in the same order over 150 movie frames (%d calls)%s" % [
			movie, n_calls, "" if same_log else " first difference " + first_bad])
		check(same_tree, "walk %s: the same display tree after every frame (advance walk)" % movie)
		check(same_dirty, "walk %s: the same dirty flag after every frame" % movie)
		for key in ["own", "proto", "both", "remover"]:
			check(int(_calls.get("%s0:%s" % [movie, key], -1)) == int(_calls.get("%s1:%s" % [movie, key], -2)) and int(_calls.get("%s0:%s" % [movie, key], 0)) > 0,
				"walk %s: synthetic handler '%s' called alike (%d)" % [movie, key, int(_calls.get("%s0:%s" % [movie, key], 0))])
		check(not _calls.has(movie + "0:proto_hidden") and not _calls.has(movie + "1:proto_hidden"),
			"walk %s: a child named onEnterFrame hides the prototype's handler in both" % movie)
		check(int(_calls.get(movie + "0:victim", 0)) == int(_calls.get(movie + "1:victim", 0)) and own0 > 0,
			"walk %s: a sibling removed during the walk is skipped alike (victim calls %d)" % [movie, int(_calls.get(movie + "0:victim", 0))])
		for n in nodes:
			n.queue_free()
		await process_frame
	var lib := GfxPlayer.new()
	root.add_child(lib)
	lib.load_movie("minimap")
	lib.vm._native.set_enter_fast(OS.get_environment("QC_ENTER_FAST") != "0")
	lib.queue_free()

# -- 2. the radar foreground ------------------------------------------------------------------------------------------

## The triangles of a recorded render, in order, with each batch's material and the groups it sits in; consecutive
## batches with the same key joined (the split cuts one batch in two at the placed part).
func _flat(rec: Array) -> Array:
	var mat := {}     # item index -> [blend, add, repeat]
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
					# (packed arrays are values: append to a copy and put it back)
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

func _pose(rd: GfxRadar, i: int) -> void:
	rd.metres_visible = 138.5 if i < 60 else 260.0
	rd.world_pos = Vector2(195.0 + i * 0.37, -934.0 + i * 0.21)
	rd.heading = 12.0 * sin(i * 0.11) + i * 1.7
	rd.player_heading = rd.heading + (0.0 if i % 3 == 0 else 25.0)
	if i == 10:
		rd.set_blips([["radar_waypoint", Vector2(230.0, -900.0), "HUD_COLOUR_YELLOW", false, 1.0],
			["radar_level", Vector2(800.0, -300.0), "", false, 1.0], ["radar_garage", Vector2(160.0, -960.0), "", true, 0.8]])
	if i == 30:
		rd.health = 61.0
	if i == 45:
		rd.wanted_flash = true
	if i == 70:
		rd.wanted_flash = false
	if i == 90:
		rd.set_blips([["radar_waypoint", Vector2(230.0, -900.0), "HUD_COLOUR_YELLOW", false, 1.0]])

func _radar_fg() -> void:
	if not GfxRenderer.native_gfx:
		print("skip radar fg: no native renderer (its op record)")
		return
	var rds: Array[GfxRadar] = []
	for k in 2:
		var vp := SubViewport.new()
		vp.size = Vector2i(764, 544)
		root.add_child(vp)
		var rd := GfxRadar.new()
		rd.keep_fg = k == 1
		rd.scale = Vector2(4, 4)
		rd.health = 49.0
		vp.add_child(rd)
		rd.fg.paused = true   # stepped here: tick, then the render, as its _process does
		rds.append(rd)
	await process_frame
	check(rds[1].fg.place_from != null and rds[0].fg.place_from == null, "radar fg: the kept radar places its blips")
	rds[1].fg._place_ensure()   # (so its first render is recorded too)
	for rd in rds:
		rd.fg.dirty = true
	var same := true
	var first_bad := -1
	var own_renders := 0
	var place_only := 0
	var frames := 150
	var kept_own: Array = []
	for i in frames:
		var flats: Array = []
		for k in 2:
			var rd := rds[k]
			_pose(rd, i)
			rd._process(1.0 / 72.0)
			var p := rd.fg
			p.renderer._nat.set_record(true)
			if k == 1:
				p._place_renderer._nat.set_record(true)
			var rc := p.renderer.render_count
			var pr := p.place_renders
			p.tick(1.0 / 72.0)
			p.paused = false
			p._process(0.0)
			p.paused = true
			var rec: Array = p.renderer._nat.take_record()
			p.renderer._nat.set_record(false)
			if k == 0:
				flats.append(_flat(rec))
				continue
			var prec: Array = p._place_renderer._nat.take_record()
			p._place_renderer._nat.set_record(false)
			if p.place_renders != pr:
				place_only += 1
			elif p.renderer.render_count != rc:
				own_renders += 1
				kept_own = rec   # the own part rendered this frame
			var both: Array = kept_own.duplicate()
			both.append_array(prec)
			flats.append(_flat(both))
		if flats[0] != flats[1]:
			if same:
				first_bad = i
				var fa: Array = flats[0]
				var fb: Array = flats[1]
				print("  radar fg pose %d: %d vs %d entries (own renders so far %d, place %d)" % [i, fa.size(), fb.size(), own_renders, place_only])
				for j in maxi(fa.size(), fb.size()):
					var ea: Array = fa[j] if j < fa.size() else []
					var eb: Array = fb[j] if j < fb.size() else []
					if ea != eb:
						print("  entry %d: %s | vs %s" % [j, _estr(ea), _estr(eb)])
						break
			same = false
	check(place_only > 0 and own_renders > 0, "radar fg: frames that render the placed blips alone: %d of %d (own part: %d)" % [
		place_only, frames, own_renders])
	check(same and not kept_own.is_empty(), "radar fg: every frame the same triangles in the same order (whole render vs kept own part + placed blips)%s" % (
		"" if same else " (first difference at pose %d)" % first_bad))
	for rd in rds:
		rd.get_parent().queue_free()
	await process_frame
