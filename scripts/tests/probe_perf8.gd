extends SceneTree
## Perf round 72 on High (8) probe (MEASUREMENT ONLY): the HUD movies' main-thread work per engine frame at 72 fps
## (each player's _process: timers, the frame walk on movie frames, the render when dirty), before / after this round's
## switches: (a) the movie dirty only on display changes (calls_dirty, hidden_skip, skip_same), (b) the onEnterFrame index.
## Movies as they run in play: the weapon HUD's hud.gfx (weapon_hud.gd), the radar (GfxRadar: minimap + minimap_main_map,
## its own _process too, the head turning), cellphone_ifruit. Blocks of 72 engine frames alternate before / after, 16
## blocks each (idle HUD: no game calls).
## Run: Godot --headless --path . --script res://scripts/tests/probe_perf8.gd

func _initialize() -> void:
	_run.call_deferred()

var _nat: Object = null

func _mode(after: bool, index: bool) -> void:
	GfxPlayer.calls_dirty = not after
	GfxDisplayObject.hidden_skip = after
	GfxDisplayObject.skip_same = after
	if _nat != null:
		_nat.set_skip_same(after)
		_nat.set_enter_index(index)

func _run() -> void:
	GfxPlayer.native_enter = true
	Avm1.NULL = RefCounted.new()
	Avm1._use_native = -1
	GfxPlayer.native_advance = true
	GfxRenderer.native_gfx = ClassDB.class_exists("GfxRenderNative")
	GfxRenderer.map_cull = true
	GfxRenderer.masks_enabled = true
	GfxRenderer.cpu_clip = true
	GfxRenderer.clip_fast = true
	GfxRenderer.rect_snap = true
	GfxRenderer.image_snap = true
	GfxRenderer.text_snap = "floor"
	GfxRenderer.text_align_floor = true
	GfxRenderer.text_snap_dy = 0.45
	GfxRenderer.text_hint = true
	GfxRadar.retained = true
	GfxRadar.fg_kept = true
	GfxRadar.skip_behind_loading = true
	if not GfxLibrary.has_movie("hud"):
		print("[probe8] skip: no gamedata/ui")
		quit(0)
		return
	for what in ["hud", "radar", "cellphone_ifruit"]:
		var n: Node
		var players: Array[GfxPlayer] = []
		var rd: GfxRadar = null
		if what == "hud":
			n = (load("res://scripts/combat/weapon_hud.gd") as GDScript).new()
			root.add_child(n)
		elif what == "radar":
			var vp := SubViewport.new()
			vp.size = Vector2i(764, 544)
			root.add_child(vp)
			rd = GfxRadar.new()
			rd.scale = Vector2(4, 4)
			vp.add_child(rd)
			n = vp
		else:
			var gp := GfxPlayer.new()
			gp.load_movie(what)
			root.add_child(gp)
			n = gp
		for i in 12:
			await process_frame
		if what == "hud":
			players.append(n.get("player"))
			n.set_process(false)
		elif what == "radar":
			players.append(rd.main)
			players.append(rd.fg)
			rd.set_process(false)
		else:
			players.append(n)
		for p in players:
			p.set_process(false)
		_nat = players[0].vm._native
		if _nat == null or not _nat.has_method(&"set_enter_index"):
			print("[probe8] no round-8 library")
			quit(0)
			return
		# modes: 0 before, 1 precise dirty only, 2 precise + index
		var us := [0, 0, 0]
		var frames := [0, 0, 0]
		var renders := [0, 0, 0]
		var walk_us := [0, 0, 0]
		var walks := [0, 0, 0]
		for blk in 48:
			var mode := blk % 3
			_mode(mode >= 1, mode == 2)
			for f in 72:
				if rd != null:
					rd.heading = 30.0 + (blk * 72 + f) * 0.4   # (the head turning: the blips are placed every frame)
				var rc := 0
				for p in players:
					rc += p.renderer.render_count
				var t0 := Time.get_ticks_usec()
				if rd != null:
					rd._process(1.0 / 72.0)
				for p in players:
					p._process(1.0 / 72.0)
				us[mode] += Time.get_ticks_usec() - t0
				frames[mode] += 1
				for p in players:
					rc -= p.renderer.render_count
				renders[mode] -= rc
			# the walk alone, 30 movie frames (players[-1]: hud / the radar's minimap / the phone)
			var p0: GfxPlayer = players[players.size() - 1] if what != "radar" else players[1]
			for k in 30:
				var t1 := Time.get_ticks_usec()
				p0.vm._native.enter_frame_walk(p0.levels.values(), p0, p0._clip_events)
				walk_us[mode] += Time.get_ticks_usec() - t1
				walks[mode] += 1
		for m in 3:
			print("[probe8] %-16s %-22s %.3f ms a frame, renders %.1f a second, enter walk %.3f ms a movie frame" % [what,
				["before", "dirty on change", "dirty on change + index"][m], us[m] / 1000.0 / frames[m],
				renders[m] * 72.0 / frames[m], walk_us[m] / 1000.0 / walks[m]])
		_mode(true, true)
		n.queue_free()
		await process_frame
	quit(0)
