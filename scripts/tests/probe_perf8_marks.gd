extends SceneTree
## Perf round 72 on High (8), MEASUREMENT ONLY: which display writes dirty a movie, per movie frame (GfxDisplayObject
## .trace_marks). hud.gfx as the weapon HUD has it, the radar's two movies, cellphone_ifruit; idle (no game calls).
## QC_GFX_CALL_DIRTY=1 / QC_GFX_HIDDEN_MARK=1: before.
## Run: Godot --headless --path . --script res://scripts/tests/probe_perf8_marks.gd

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	Avm1.NULL = RefCounted.new()
	Avm1._use_native = -1
	GfxPlayer.native_enter = true
	GfxPlayer.native_advance = true
	GfxRenderer.native_gfx = ClassDB.class_exists("GfxRenderNative")
	GfxRadar.retained = true
	GfxRadar.fg_kept = true
	GfxPlayer.calls_dirty = OS.get_environment("QC_GFX_CALL_DIRTY") == "1"
	GfxDisplayObject.hidden_skip = OS.get_environment("QC_GFX_HIDDEN_MARK") != "1"
	GfxDisplayObject.trace_marks = true
	var h: Node2D = (load("res://scripts/combat/weapon_hud.gd") as GDScript).new()
	root.add_child(h)
	var vp := SubViewport.new()
	vp.size = Vector2i(764, 544)
	root.add_child(vp)
	var rd := GfxRadar.new()
	rd.scale = Vector2(4, 4)
	vp.add_child(rd)
	var ph := GfxPlayer.new()
	root.add_child(ph)
	ph.load_movie("cellphone_ifruit")
	for i in 30:
		await process_frame
	var players := {"hud": h.player, "minimap": rd.fg, "minimap_main_map": rd.main, "cellphone_ifruit": ph}
	for nm in players:
		var p: GfxPlayer = players[nm]
		p.paused = true
	for nm in players:
		var p: GfxPlayer = players[nm]
		var counts := {}
		var dirty_frames := 0
		var same_out := 0
		var last: Array = []
		for f in 300:
			p.mark_log.clear()
			p.dirty = false
			p.tick(1.0 / 30.0)
			if p.dirty:
				dirty_frames += 1
				if p.renderer._nat != null:
					p.renderer._nat.set_record(true)
					p.renderer.render(p)
					var rec: Array = p.renderer._nat.take_record()
					p.renderer._nat.set_record(false)
					if rec == last:
						same_out += 1
					last = rec
			for e in p.mark_log:
				var k := "%s %s" % e
				counts[k] = int(counts.get(k, 0)) + 1
		print("%s: dirty %d of 300 movie frames (%d of them render the same ops as the render before)" % [nm, dirty_frames, same_out])
		var keys := counts.keys()
		keys.sort_custom(func(a, b): return counts[a] > counts[b])
		for k in keys.slice(0, 12):
			print("    %4d  %s" % [counts[k], k])
	quit(0)
