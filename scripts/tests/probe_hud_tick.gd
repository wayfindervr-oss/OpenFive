extends SceneTree
## Perf round 72 on High (3) probe: where the weapon HUD's hud.gfx tick goes (gfx.tick.hud@weapons, 0.8 ms a frame on
## the desktop, ~3 ms on the headset): timers, the action queue, services, loads, the frame walk; the clips that
## play or run onEnterFrame. Run: Godot --headless --path . --script res://scripts/tests/probe_hud_tick.gd

var _hud: Node
var _f := 0
var _t := {"timers": 0, "queue": 0, "services": 0, "loads": 0, "frame_enter": 0, "frame_advance": 0, "n_frame": 0}

func _init() -> void:
	if not GfxLibrary.has_movie("hud"):
		print("[probe_hud] skip: no gamedata/ui")
		quit(0)
		return
	_hud = (load("res://scripts/combat/weapon_hud.gd") as GDScript).new()
	root.add_child(_hud)

func _count(c: GfxSprite, acc: Dictionary, vm: Object) -> void:
	acc["clips"] += 1
	if c.playing and c.total > 1:
		acc["playing"] += 1
		var vis := true
		var o: GfxDisplayObject = c
		while o != null:
			vis = vis and o.visible
			o = o.parent
		if vis:
			acc["playing_vis"] += 1
		elif (acc["hidden_names"] as Array).size() < 12:
			(acc["hidden_names"] as Array).append("%s(%d)" % [c.target_path(), c.total])
	if c.as_obj != null and c.as_obj.get_member(vm, "onEnterFrame") is AsFunction:
		acc["enter"] += 1
		var v2 := true
		var o2: GfxDisplayObject = c
		while o2 != null:
			v2 = v2 and o2.visible
			o2 = o2.parent
		(acc["hidden_names"] as Array).append("enter:%s(visible %s)" % [c.target_path(), v2])
	for ch in c.children:
		if ch is GfxSprite:
			_count(ch, acc, vm)

func _process(_d: float) -> bool:
	_f += 1
	var p: GfxPlayer = _hud.get("player")
	if p == null:
		return _f > 10
	p.paused = true   # stepped here
	if _f == 20:
		var acc := {"clips": 0, "playing": 0, "playing_vis": 0, "enter": 0, "hidden_names": []}
		for l in p.levels.values():
			_count(l, acc, p.vm)
		print("[probe_hud] ", acc, " native vm: ", p.vm._native != null, " native_enter: ", GfxPlayer.native_enter)
	if _f == 21 and OS.get_environment("QC_PROBE_NO_HANDLERS") == "1":
		for path in ["weaponWheel.CONTENT.wheelMC.weaponTextLabelOutline", "weaponWheel.CONTENT.wheelMC.weaponTextLabel"]:
			var o: Variant = p.get_value_path(path)
			if o is AsObject:
				p.vm.set_member(o, "onEnterFrame", null)
				print("[probe_hud] removed the handler of ", path)
	if _f == 21 and p.vm._native != null:
		p.vm._native.set_profile(1)
	if _f > 20:
		var t0 := Time.get_ticks_usec()
		p._time_ms += 1000.0 / 72.0
		p.vm.tick_timers(p._time_ms)
		var t1 := Time.get_ticks_usec()
		p.run_queue()
		var t2 := Time.get_ticks_usec()
		p.services.flush()
		var t3 := Time.get_ticks_usec()
		p._process_loads()
		var t4 := Time.get_ticks_usec()
		_t["timers"] += t1 - t0
		_t["queue"] += t2 - t1
		_t["services"] += t3 - t2
		_t["loads"] += t4 - t3
		p._acc += 1.0 / 72.0
		if p._acc >= 1.0 / p.fps:
			p._acc -= 1.0 / p.fps
			var a := Time.get_ticks_usec()
			if GfxPlayer.native_enter and p.vm._native != null:
				p.vm._native.enter_frame_walk(p.levels.values(), p, p._clip_events)
			else:
				for l in p.levels.values():
					p._enter_frame(l)
			var b := Time.get_ticks_usec()
			for l in p.levels.values():
				p._advance(l)
			p.run_queue()
			_t["frame_enter"] += b - a
			_t["frame_advance"] += Time.get_ticks_usec() - b
			_t["n_frame"] += 1
	if _f >= 20 + 720:
		var n := 720.0
		print("[probe_hud] per 72 Hz frame (ms): timers %.3f queue %.3f services %.3f loads %.3f | per movie frame (%d): enter walk %.3f advance %.3f" % [
			_t["timers"] / n / 1000.0, _t["queue"] / n / 1000.0, _t["services"] / n / 1000.0, _t["loads"] / n / 1000.0,
			_t["n_frame"], _t["frame_enter"] / float(_t["n_frame"]) / 1000.0, _t["frame_advance"] / float(_t["n_frame"]) / 1000.0])
		if p.vm._native != null:
			var st: Dictionary = p.vm._native.stats()
			var pr: Dictionary = st["profile"]
			var keys: Array = pr.keys()
			keys.sort_custom(func(a, b): return pr[a][2] > pr[b][2])
			for key in keys.slice(0, 25):
				print("[probe_hud] nprof %-60s calls %6d incl %8.1f ms excl %8.1f ms" % [key, pr[key][0], pr[key][1] / 1000.0, pr[key][2] / 1000.0])
		quit(0)
	return false
