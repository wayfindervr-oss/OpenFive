extends SceneTree
## Headless check of the particle runtime on the exported data (gamedata/ptfx):
## every listed effect compiles, plays, emits, ends (non-looped) and stays inside the budget;
## prints the CPU cost per simulated frame.
## Run: Godot --headless --path . --script res://scripts/fx/tests/test_ptfx.gd [-- effect=list:name ...]

var _fails := 0

func _initialize() -> void:
	_main.call_deferred()

## Runs once the tree is up (emitters are created only inside the tree).
func _main() -> void:
	await process_frame
	if not PtfxLibrary.exists():
		print("[test_ptfx] SKIP: gamedata/ptfx missing (python -m gta5.ptfx_export)")
		quit(0)
		return
	var effects := ["cut_armenian1:cs_ped_foot_dusty", "core:ent_amb_fountain_rodeo", "core:ent_amb_fountain_double",
		"core:ent_amb_steam_vent_round", "core:exp_grd_grenade", "core:ent_amb_fly_swarm"]
	for a in OS.get_cmdline_user_args():
		if a.begins_with("effect="):
			effects = [a.trim_prefix("effect=")]
	var cam := Camera3D.new()
	root.add_child(cam)
	cam.position = Vector3(0, 1.7, 6)
	for spec in effects:
		_run(String(spec).get_slice(":", 0), String(spec).get_slice(":", 1))
	_evolutions()
	_world_tables()
	print("[test_ptfx] %s (%d failures)" % ["PASS" if _fails == 0 else "FAIL", _fails])
	quit(1 if _fails > 0 else 0)

func _check(ok: bool, what: String) -> void:
	if not ok:
		_fails += 1
		print("  FAIL ", what)

func _run(list: String, effect: String) -> void:
	var t0 := Time.get_ticks_usec()
	var def := PtfxLibrary.effect(list, effect)
	var t_load := (Time.get_ticks_usec() - t0) / 1000.0
	_check(def != null, "%s:%s compiles" % [list, effect])
	if def == null:
		return
	var inst := PtfxInstance.new()
	root.add_child(inst)
	inst.setup(def, Transform3D.IDENTITY, 1.0, def.loops == -1)
	_check(inst.is_inside_tree() and inst.get_child_count() > 0, "%s builds its emitters in the tree" % effect)
	var peak := 0
	var t_sim := 0.0
	var frames := 0
	for f in 300:  # 10 s at 30 fps
		var t1 := Time.get_ticks_usec()
		inst._process(1.0 / 30.0)
		t_sim += (Time.get_ticks_usec() - t1) / 1000.0
		frames += 1
		peak = maxi(peak, inst.particle_count())
		if inst.finished:
			break
	print("  %s:%s  loops %d dur %.2f events %d  load %.1f ms  peak %d particles  %.3f ms/frame  draws %d  ended %s  gaps %s" % [
		list, effect, def.loops, def.duration.x, def.events.size(), t_load, peak, t_sim / frames, inst.draw_calls(),
		inst.finished, _gaps(def)])
	_check(peak > 0, "%s emits" % effect)
	_check(peak <= PtfxInstance.MAX_PER_EMITTER * def.events.size(), "%s within the emitter cap" % effect)
	if def.loops == 0:
		_check(inst.finished, "%s ends" % effect)
	inst.queue_free()

## Evolutions: veh_exhaust_car's events evolve their emitter props by speed / temp / throttle / LOD and
## their behaviours (a per-emitter curve texture is re-baked when the values move).
func _evolutions() -> void:
	var def := PtfxLibrary.effect("core", "veh_exhaust_car")
	if def == null:
		print("  evolutions: SKIP (core:veh_exhaust_car missing)")
		return
	var ev: PtfxLibrary.EventDef = def.events[1]
	_check(ev.evo.has("ptxEmitterRule:m_spawnRateOverTimeKFP"), "exhaust event 1 evolves its spawn rate")
	_check((ev.evo["ptxEmitterRule:m_spawnRateOverTimeKFP"] as Dictionary).has("temp"), "exhaust spawn rate has a temp curve")
	var inst := PtfxInstance.new()
	root.add_child(inst)
	inst.setup(def, Transform3D.IDENTITY, 1.0, true)
	var x = inst._em[1]
	var base: Vector4 = ev.emitter.props["spawnRateOverTime"].at(0.0)
	inst.evolutions = {"temp": 1.0}
	inst._process(1.0 / 30.0)
	var hot := inst._evo(x, "spawnRateOverTime", base, 0.0)
	_check(is_equal_approx(hot.x, 6.4459228515625), "temp 1 gives the evolved spawn rate (%s)" % hot)
	inst.evolutions = {"temp": 0.5}
	inst._process(1.0 / 30.0)
	var half := inst._evo(x, "spawnRateOverTime", base, 0.0)
	_check(is_equal_approx(half.x, lerpf(base.x, 6.4459228515625, 0.5)), "temp 0.5 blends halfway (%s)" % half)
	# (perf round 72 on High (11): with PtfxInstance.fast the emitter values follow the evolutions they read)
	var ti: int = (x.static_names as PackedStringArray).find("temp")
	var at_half: bool = (ti >= 0 and x.static_evo is PackedFloat64Array and float(x.static_evo[ti]) == 0.5) if PtfxInstance.fast \
		else String(x.static_evo).contains("temp=0.5")
	_check(x.beh_evo and at_half, "behaviour curves re-baked at the new values (%s)" % [x.static_evo])
	var peak := 0
	inst.evolutions = {"temp": 1.0, "throttle": 1.0, "speed": 0.3}
	for f in 90:
		inst._process(1.0 / 30.0)
		peak = maxi(peak, inst.particle_count())
	_check(peak > 0, "evolved exhaust emits")
	print("  evolutions: exhaust spawn base %.2f, temp 0.5 %.2f, temp 1 %.2f, peak %d" % [base.x, half.x, hot.x, peak])
	inst.queue_free()

## Vehicle and weather tables (gta5/ptfx_world.py) and their runtimes.
func _world_tables() -> void:
	_check(PtfxVehicle.joaat("veh_exhaust_car") == 4278361511, "joaat matches the game's hash")
	var inf := PtfxVehicle.info_for("VFXVEHICLEINFO_CAR_GENERIC")
	if inf.is_empty():
		print("  vehicle fx: SKIP (gamedata/ptfx/vehicle_fx.json missing)")
	else:
		_check(String(inf.get("exhaustPtFxName", "")) == "veh_exhaust_car", "CAR_GENERIC exhausts veh_exhaust_car")
	var w := PtfxWeather.new()
	root.add_child(w)
	_check(w.get_child_count() == 2, "weather ground layers built")
	var s := w.system_for("RAIN")   # no timecycle here: {}
	_check(s.is_empty(), "no system without a timecycle")
	# a stand-in weather / timecycle in RAIN: the system resolves and draws
	var env_p := "res://gamedata/env/environment.json"
	if FileAccess.file_exists(env_p):
		var doc: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(env_p))
		var types := {}
		for t in doc.get("weather_types", []):
			types[t["name"]] = t
		w.timecycle = {"types": types, "doc": doc}
		var wx := _Wx.new()
		root.add_child(wx)
		w.weather = wx
		s = w.system_for("RAIN")
		_check(s.get("name", "") == "RAINSTORM_GROUND", "RAIN uses RAINSTORM_GROUND (%s)" % s.get("name", ""))
		w._process(1.0 / 30.0)
		print("  weather ground: %s, %d particles drawn (no camera here: 0 expected)" % [s.get("name", ""), w.drawn])
		wx.queue_free()
	w.queue_free()

class _Wx extends Node:
	var cur := "RAIN"
	var nxt := "RAIN"
	var blend := 0.0

func _gaps(def: PtfxLibrary.EffectDef) -> String:
	var g := PackedStringArray()
	for ev in def.events:
		for u in (ev as PtfxLibrary.EventDef).particle.unsupported:
			if not u in g:
				g.append(u)
	return ",".join(g)
