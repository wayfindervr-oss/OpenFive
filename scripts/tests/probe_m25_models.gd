extends SceneTree
## Missions round 25 probe: the three ped models round 24's lester1 run never saw ready.
func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	for m in (OS.get_cmdline_user_args()[0].split(",") if not OS.get_cmdline_user_args().is_empty() else ["a_m_y_business_02", "g_m_y_strpunk_01", "ig_tonya", "s_f_y_shop_low"]):
		var t0 := Time.get_ticks_msec()
		var ok := false
		var frames := 0
		while Time.get_ticks_msec() - t0 < 20000:
			ClipFeed.pump()
			if ScriptPed.prefetch(m):
				ok = true
				break
			frames += 1
			await process_frame
		var paths := ScriptPed.outfit_textures(m)
		var stuck := []
		for p in paths:
			if not PedMaterials._textures.has(p) and not ScriptPed._tex_absent.has(p):
				stuck.append("%s st=%d exists=%s" % [p.get_file(), ClipFeed.state(p), ResourceLoader.exists(p)])
		print("[m25] %s ready=%s frames=%d textures=%d stuck=%s parts_task=%s" % [m, ok, frames, paths.size(), str(stuck), ScriptPed._part_tasks.has(m)])
	quit(0)
