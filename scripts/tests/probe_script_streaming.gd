extends SceneTree
## Memory round (10-31) probe, with the game files: the 10-29 session's clothes store and barber, streamed as the
## scripts now ask for them. REQUEST_ANIM_DICT of random@shop_clothes@low (11 clips, 3.9 MB of text) and
## misshair_shop@barbers (32 clips): frames until HAS_ANIM_DICT_LOADED, the longest main-thread step meanwhile, and
## that nothing was read on the main thread; HAS_MODEL_LOADED of s_f_y_shop_low / a_m_y_stbla_02: its textures
## streamed, then the ScriptPed built with every texture already in (no "not preloaded" read).
## Run: Godot --headless --path . --script res://scripts/tests/probe_script_streaming.gd

func _init() -> void:
	_run.call_deferred()

func _pump_until(cond: Callable, limit_ms: int) -> Array:
	var t0 := Time.get_ticks_msec()
	var worst := 0.0
	var frames := 0
	while not cond.call() and Time.get_ticks_msec() - t0 < limit_ms:
		var f0 := Time.get_ticks_usec()
		ClipFeed.pump()
		worst = maxf(worst, (Time.get_ticks_usec() - f0) / 1000.0)
		frames += 1
		await process_frame
	return [frames, Time.get_ticks_msec() - t0, worst, cond.call()]

func _run() -> void:
	if not ClipDicts.has_dict("random@shop_clothes@low"):
		print("[probe_streaming] SKIP (no gamedata/anims)")
		quit(0)
		return
	for d in ["random@shop_clothes@low", "misshair_shop@barbers"]:
		var now0: int = ClipFeed.stats["now"]
		var r0 := Time.get_ticks_usec()
		ClipDicts.request(d, 1)
		var req_ms := (Time.get_ticks_usec() - r0) / 1000.0
		var r: Array = await _pump_until(func() -> bool: return ClipDicts.ready(d), 60000)
		var lib := ClipDicts.library(d)
		print("[probe_streaming] %s: request %.1f ms, in after %d frames / %d ms (longest pump %.1f ms), ready %s, %d clips, main-thread reads %d" % [
			d, req_ms, r[0], r[1], r[2], r[3], lib.get_animation_list().size(), ClipFeed.stats["now"] - now0])
	for m in ["s_f_y_shop_low", "a_m_y_stbla_02"]:
		if not ScriptPed.exists(m):
			print("[probe_streaming] %s not exported" % m)
			continue
		var paths := ScriptPed.outfit_textures(m)
		var r: Array = await _pump_until(func() -> bool: return ScriptPed.prefetch(m), 60000)
		var missing := 0
		for p in paths:
			if not PedMaterials._textures.has(p) and ResourceLoader.exists(p):
				missing += 1
		var p := ScriptPed.new()
		p.setup(m)
		var b0 := Time.get_ticks_usec()
		root.add_child(p)
		var build_ms := (Time.get_ticks_usec() - b0) / 1000.0
		print("[probe_streaming] %s: %d textures in after %d frames / %d ms, %d not cached; CREATE_PED build %.1f ms" % [
			m, paths.size(), r[0], r[1], missing, build_ms])
		p.queue_free()
	quit(0)
