extends SceneTree
## Crowd-culling statistics of one cutscene, played standalone headless: per camera shot, how many of
## the cutscene's extras are drawn with and without culling (CutsceneRuntime.crowd_cull).
## Godot --headless --path . --script res://scripts/cutscene/tests/cut_crowd_stats.gd -- --cut=armenian_1_int

func _init() -> void:
	var cut := "armenian_1_int"
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--cut="):
			cut = a.get_slice("=", 1)
	var host := ScriptHost.new(true)
	host.player = Node3D.new()
	host.read_input = false
	host.install_natives()
	var rt: CutsceneRuntime = host.cutscene_runtime
	rt.request(cut)
	host.vm.frame += 1
	rt.start(0)
	rt.crowd_cull = true
	var extras := 0
	for id in rt.actors:
		if rt._is_extra(id):
			extras += 1
	var shot := 0
	var shown_sum := 0
	var all_sum := 0
	var frames := 0
	var peak_shown := 0
	var peak_all := 0
	var per_shot := []
	var s_shown := 0
	var s_all := 0
	var s_n := 0
	while rt.playing():
		rt.advance(1.0 / 30.0)
		if rt.cut_this_frame and s_n > 0:
			per_shot.push_back([shot, s_all / s_n, s_shown / s_n])
			shot += 1
			s_shown = 0
			s_all = 0
			s_n = 0
		var vis_all := 0
		for id in rt.actors:
			if rt._is_extra(id) and rt.anim_active(id, rt.t):
				vis_all += 1
		var shown := vis_all - rt.crowd_culled
		shown_sum += shown
		all_sum += vis_all
		peak_shown = maxi(peak_shown, shown)
		peak_all = maxi(peak_all, vis_all)
		s_shown += shown
		s_all += vis_all
		s_n += 1
		frames += 1
	print("%s: %d extras; mean drawn per frame %.1f of %.1f in the scene (peak %d of %d)" % [cut, extras,
		float(shown_sum) / frames, float(all_sum) / frames, peak_shown, peak_all])
	for r in per_shot:
		if r[1] > 0:
			print("  shot %d: extras in scene %d, in shot %d" % r)
	host.free()
	quit()
