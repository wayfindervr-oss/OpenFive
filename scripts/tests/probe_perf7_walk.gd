extends SceneTree
## Perf round 72 on High (7) probe (MEASUREMENT ONLY): the movies' frame walk (GfxPlayer._frame: onEnterFrame walk +
## advance walk + queue) before / after, per movie frame, for the HUD movies that run in play: the weapon HUD's hud.gfx
## (weapon_hud.gd), minimap, minimap_main_map, cellphone_ifruit. Blocks of 30 movie frames alternate between the old
## walk (Avm1Native.set_enter_fast(false), the GDScript advance) and the new, 20 blocks each.
## Run: Godot --headless --path . --script res://scripts/tests/probe_perf7_walk.gd

func _initialize() -> void:
	_run.call_deferred()

func _statics() -> void:
	GfxPlayer.native_enter = true
	Avm1.NULL = RefCounted.new()
	Avm1._use_native = -1
	GfxPlayer.native_advance = true
	GfxRenderer.native_gfx = ClassDB.class_exists("GfxRenderNative")

func _run() -> void:
	_statics()
	if not GfxLibrary.has_movie("hud"):
		print("[probe7] skip: no gamedata/ui")
		quit(0)
		return
	for movie in ["hud", "minimap", "minimap_main_map", "cellphone_ifruit"]:
		var n: Node
		if movie == "hud":
			n = (load("res://scripts/combat/weapon_hud.gd") as GDScript).new()
		else:
			var gp := GfxPlayer.new()
			gp.load_movie(movie)
			n = gp
		root.add_child(n)
		for i in 12:
			await process_frame
		var p: GfxPlayer = n if n is GfxPlayer else n.get("player")
		p.paused = true
		var us := [0, 0]
		var cnt := [0, 0]
		var ue := [0, 0]
		var ua := [0, 0]
		var clips := _count(p.root_clip())
		for blk in 40:
			var mode := blk % 2
			p.vm._native.set_enter_fast(mode == 1)
			p._adv_native = mode
			for f in 30:
				var t0 := Time.get_ticks_usec()
				p.vm._native.enter_frame_walk(p.levels.values(), p, p._clip_events)
				var t1 := Time.get_ticks_usec()
				if mode == 1:
					p.vm._native.advance_walk_levels(p.levels.values())
				else:
					for l in p.levels.values():
						p._advance(l)
				var t2 := Time.get_ticks_usec()
				p.run_queue()
				us[mode] += Time.get_ticks_usec() - t0
				ue[mode] += t1 - t0
				ua[mode] += t2 - t1
				cnt[mode] += 1
		print("[probe7] %-18s clips %4d  frame walk per movie frame: before %.3f ms, after %.3f ms" % [movie, clips,
			us[0] / 1000.0 / cnt[0], us[1] / 1000.0 / cnt[1]])
		print("[probe7]    enter walk %.3f -> %.3f ms, advance walk %.3f -> %.3f ms" % [ue[0] / 1000.0 / cnt[0], ue[1] / 1000.0 / cnt[1],
			ua[0] / 1000.0 / cnt[0], ua[1] / 1000.0 / cnt[1]])
		n.queue_free()
		await process_frame
	quit(0)

func _count(c: GfxSprite) -> int:
	var k := 1
	for ch in c.children:
		if ch is GfxSprite:
			k += _count(ch)
	return k
