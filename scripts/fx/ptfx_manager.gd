class_name PtfxManager
extends Node3D
## Every playing particle effect (the game's ptfx manager): started by scripts (GRAPHICS natives,
## natives_ptfx.gd), by cutscene events (cutscene_ptfx.gd) and by the map's ambient entity effects
## (ptfx_ambient.gd). Handles are ints (0 = none), like the game's.
##
## One per scene tree: PtfxManager.of(node) finds or creates /root/PtfxManager.
## Per frame it hands every instance the scene's light (sun + sky ambient, the environment's
## pre-exposure) and the weather's wind, and enforces the Quest budget: at most MAX_INSTANCES live
## effects and MAX_PARTICLES particles (new effects are refused beyond it, oldest ambient first).

const MAX_INSTANCES := 64
const MAX_PARTICLES := 4000
const GODOT := PtfxInstance.GODOT

var instances := {}          ## handle -> PtfxInstance
## combat round 5: finished weapon effects kept per effect rule (PtfxInstance.park / reuse), at most SPARE_PER_RULE
var _spare := {}             ## EffectDef -> [PtfxInstance]
const SPARE_PER_RULE := 4
var current_asset := ""      ## USE_PARTICLE_FX_ASSET (applies to the next start call)
var next_colour := Color(1, 1, 1, 1)  ## SET_PARTICLE_FX_NON_LOOPED_COLOUR / _ALPHA
var stats := {"started": 0, "missing": 0, "refused": 0}
var missing := {}            ## "list|effect" -> count (not exported / unknown)
var env: Node = null         ## QuestEnvironment (optional)
var weather: Node = null     ## QuestWeather (optional)
var _next := 1
var _light := Vector3.ONE          ## ambient part (lit particles)
var _sun := Vector3.ZERO           ## direct part: the sun / moon colour x energy (linear); the sprite shader shades it
var _sun_dir := Vector3.UP        ## Godot world, towards the sun / moon
var _lights_due := false
var _qw: Node = null            ## QuestWorld (found with env / weather)
var light_stats := {"queries": 0, "cells": 0, "candidates": 0, "us": 0}
var _unlit := 1.0
var _wind := Vector3.ZERO
var _light_t := 0.0

static var _instance: PtfxManager

static func of(n: Node) -> PtfxManager:
	if _instance != null and is_instance_valid(_instance):
		return _instance
	var tree: SceneTree = n.get_tree() if n != null and n.is_inside_tree() else Engine.get_main_loop() as SceneTree
	var root: Window = tree.root if tree != null else null
	var m: PtfxManager = root.get_node_or_null("PtfxManager") as PtfxManager if root != null else null
	if m == null:
		m = PtfxManager.new()
		m.name = "PtfxManager"
		if root != null:
			root.add_child.call_deferred(m)  # the root may be busy setting up its children (captures add from _ready)
		# else (headless harnesses running the VM from SceneTree._init, no main loop yet): an unparented
		# manager keeps handles and state; nothing is drawn or simulated until it is in a tree
	_instance = m
	return m

## Starts an effect. at: Godot transform of the effect (its basis carries the rotation; scale goes
## through `scale`). Returns the handle (0 when the effect does not exist or the budget is full).
# -- Main-thread round 9 (11-16): the continuous effects' steps on a thread (PtfxInstance.step_deferred) ----------------
## The batch opens in the manager's _process; each instance's _process queues its step (PtfxInstance._process_inst);
## the PtfxKick node (the root's next child after the manager: run after the manager's whole subtree) hands the batch to
## the thread; join_batch takes it back and makes the steps' writes in the queued order: the PtfxJoin node (priority
## 998, after the frame's priority-0 nodes, the traffic's join and the bodies, before the frame budget's slack and the
## light field) or any call below that reads or changes an effect, first thing. A batch the thread has not started by
## then is stepped on the main thread. QC_OLD_PTFX_INLINE=1 (PtfxInstance.OLD_INLINE): no batch.
var batched := not PtfxInstance.OLD_INLINE   ## (set before the manager enters the tree; tests run both side by side)
var batch_open := false
var batch: Array = []                ## [PtfxInstance] queued this frame, in their _process order
var _out: Array = []                 ## the batch handed to the thread
var _bstate := 0                     ## 0 none out, 1 handed over, 2 the thread is on it, 3 done
var _bmx := Mutex.new()
var _bgo: Semaphore
var _bdone: Semaphore
var _bth: Thread
var _bquit := false
var _kick: Node = null
var _joiner: Node = null
var batch_stats := {"batches": 0, "steps": 0, "on_main": 0, "early": 0}   ## (measurement, tests)
const JOIN_PRIORITY := 999   ## (with the frame budget's slack: after it in the tree, the manager comes later than the budget's nodes)

class PtfxKick extends Node:
	var m: PtfxManager
	func _process(_dt: float) -> void:
		if is_instance_valid(m):
			m.kick_batch()

class PtfxJoin extends Node:
	var m: PtfxManager
	var _n := 0
	func _process(_dt: float) -> void:
		if is_instance_valid(m):
			m.join_batch(false)
		# (the root's FrameBudgetSlack runs at the same priority: kept before this node, so its frame-end jobs run while
		# the steps are out)
		_n += 1
		if _n % 60 == 1:
			var p := get_parent()
			var sl := p.get_node_or_null("FrameBudgetSlack") if p != null else null
			if sl != null and sl.get_index() > get_index():
				p.move_child.call_deferred(self, sl.get_index())

func _ready() -> void:
	if not batched:
		return
	_joiner = PtfxJoin.new()
	_joiner.name = "PtfxJoin"
	_joiner.m = self
	_joiner.process_priority = JOIN_PRIORITY
	_kick = PtfxKick.new()
	_kick.name = "PtfxKick"
	_kick.m = self
	_place_kick.call_deferred()

func _place_kick() -> void:
	var p := get_parent()
	if p == null or not is_instance_valid(_kick):
		return
	p.add_child(_kick)
	p.move_child(_kick, get_index() + 1)
	p.add_child(_joiner)   # (the root's last child: after the budget's slack at the same priority)

func _exit_tree() -> void:
	join_batch()
	if _bth != null:
		_bquit = true
		_bgo.post()
		_bth.wait_to_finish()
		_bth = null
	if _kick != null and is_instance_valid(_kick):
		if _kick.is_inside_tree():
			_kick.get_parent().remove_child(_kick)
		_kick.queue_free()
	_kick = null
	if _joiner != null and is_instance_valid(_joiner):
		if _joiner.is_inside_tree():
			_joiner.get_parent().remove_child(_joiner)
		_joiner.queue_free()
	_joiner = null

## (the manager's _process) the batch opens when the kick node is a later sibling at the same priority: it runs after this
## whole subtree, every instance's _process
func _open_batch() -> void:
	batch_open = _bstate == 0 and _kick != null and is_instance_valid(_kick) and _kick.is_inside_tree() \
		and _kick.get_parent() == get_parent() and _kick.get_index() > get_index() \
		and _kick.process_priority == process_priority and can_process()
	batch.clear()

## (PtfxKick) the queued steps to the thread
func kick_batch() -> void:
	batch_open = false
	if batch.is_empty():
		return
	var t0 := Time.get_ticks_usec()
	if _bth == null:
		_bgo = Semaphore.new()
		_bdone = Semaphore.new()
		_bquit = false
		_bth = Thread.new()
		_bth.start(_batch_main)
	_out = batch
	batch = []
	_bmx.lock()
	_bstate = 1
	_bmx.unlock()
	_bgo.post()
	FrameProbe.add("ptfx.kick", Time.get_ticks_usec() - t0)

func _batch_main() -> void:
	Thread.set_thread_safety_checks_enabled(false)   # (the steps touch no node: their writes wait in _ops)
	ThreadTune.here("ptfx", ThreadTune.MAIN_NICE)
	while true:
		_bgo.wait()
		if _bquit:
			return
		_bmx.lock()
		var go := _bstate == 1
		if go:
			_bstate = 2
		_bmx.unlock()
		if not go:
			continue   # (taken by the main thread meanwhile, or a stale wake-up)
		var t0 := Time.get_ticks_usec()
		for inst in _out:
			(inst as PtfxInstance).step_deferred()
		_bus = Time.get_ticks_usec() - t0
		_bmx.lock()
		_bstate = 3
		_bmx.unlock()
		_bdone.post()

var _bus := 0

## (main thread) the batch out on the thread taken back and its writes made. `early`: a call into the manager (counted).
func join_batch(early: bool = true) -> void:
	if _bstate == 0:
		return
	var t0 := Time.get_ticks_usec()
	_bmx.lock()
	var st := _bstate
	if st == 1:
		_bstate = 0   # (not started: stepped here)
	_bmx.unlock()
	if st == 1:
		for inst in _out:
			(inst as PtfxInstance).step_deferred()
		batch_stats["on_main"] += 1
	else:
		# (asked, not blocked on: a thread that has died (a script error in a step ends its function) would never post;
		# then the effects go back to stepping in place for the rest of the session)
		while not _bdone.try_wait():
			if _bth == null or not _bth.is_alive():
				push_error("[ptfx] the steps' thread has stopped: the effects step in place from now on")
				batched = false
				_bstate = 0
				for inst in _out:
					if is_instance_valid(inst):
						(inst as PtfxInstance)._ops.clear()
				_out = []
				return
			OS.delay_usec(20)
		FrameProbe.add("w.ptfx.steps", _bus)   # (the thread's time: not the main thread's)
		_bmx.lock()
		_bstate = 0
		_bmx.unlock()
	var t1 := Time.get_ticks_usec()
	for inst in _out:
		if is_instance_valid(inst):
			(inst as PtfxInstance).apply_ops()
	batch_stats["batches"] += 1
	batch_stats["steps"] += _out.size()
	if early:
		batch_stats["early"] += 1
	_out = []
	if int(batch_stats["batches"]) % 900 == 0:
		FrameProbe.say("[ptfx] batches %d, steps %d, stepped on the main thread %d (the thread not started at the join), joined early %d" % [
			batch_stats["batches"], batch_stats["steps"], batch_stats["on_main"], batch_stats["early"]])
	FrameProbe.add("ptfx.join", t1 - t0)
	FrameProbe.add("ptfx.apply", Time.get_ticks_usec() - t1)

func start(list_name: String, effect: String, at: Transform3D, scale := 1.0, looped := false,
		attach: Node3D = null, attach_offset := Transform3D.IDENTITY) -> int:
	join_batch()
	var t0 := Time.get_ticks_usec()
	var h := _start(list_name, effect, at, scale, looped, attach, attach_offset)
	FrameProbe.add("ptfx.start", Time.get_ticks_usec() - t0)   # (main-thread round 9, measurement: every start, wherever called)
	return h

func _start(list_name: String, effect: String, at: Transform3D, scale: float, looped: bool,
		attach: Node3D, attach_offset: Transform3D) -> int:
	var l := list_name if list_name != "" else current_asset
	var lst := PtfxLibrary.find_list(effect, l)
	var def := PtfxLibrary.effect(lst, effect) if lst != "" else null
	if def == null:
		var k := "%s|%s" % [l, effect]
		missing[k] = missing.get(k, 0) + 1
		stats["missing"] += 1
		return 0
	if instances.size() >= MAX_INSTANCES or particle_count() >= MAX_PARTICLES:
		stats["refused"] += 1
		return 0
	var g := PtfxInstance.to_gta_xform(at.orthonormalized())
	var inst: PtfxInstance = null
	var spare: Array = _spare.get(def, [])
	if not spare.is_empty():
		# combat round 5: a finished weapon effect of the same rule is restarted instead of building its emitters,
		# materials and curve textures again (1-3 ms a start on the desktop, several per shot)
		inst = spare.pop_back()
		inst.reuse(g, scale, looped)
		stats["reused"] = int(stats.get("reused", 0)) + 1
	else:
		var tb := Time.get_ticks_usec()
		inst = PtfxInstance.new()
		inst.name = "fx_%d_%s" % [_next, effect]
		add_child(inst)
		inst.setup(def, g, scale, looped)
		FrameProbe.add("ptfx.start.build", Time.get_ticks_usec() - tb)   # (measurement)
	inst.colour = next_colour
	inst.light_scale = _light
	inst.sun_scale = _sun
	inst.unlit_scale = _unlit
	inst.sun_dir = _sun_dir
	_set_lights(inst)
	inst.wind = _wind
	if attach != null and attach.is_inside_tree():
		inst.set_follow(attach, attach_offset)
	inst.ground_z = _probe_ground(at.origin)
	inst.handle = _next
	instances[_next] = inst
	_next += 1
	stats["started"] += 1
	next_colour = Color(1, 1, 1, 1)
	return inst.handle

func exists(h: int) -> bool:
	return instances.has(h)

func stop(h: int) -> void:
	join_batch()
	var i: PtfxInstance = instances.get(h)
	if i != null:
		i.stop()

func remove(h: int) -> void:
	join_batch()
	var i: PtfxInstance = instances.get(h)
	if i != null:
		instances.erase(h)
		i.queue_free()

func remove_all() -> void:
	for h in instances.keys():
		remove(h)

func remove_in_range(p_godot: Vector3, r: float) -> void:
	join_batch()
	for h in instances.keys():
		var i: PtfxInstance = instances[h]
		if (GODOT * i.xform.origin).distance_to(p_godot) <= r:
			remove(h)

func remove_from(n: Node3D) -> void:
	join_batch()
	for h in instances.keys():
		if (instances[h] as PtfxInstance).follow == n:
			remove(h)

func set_evolution(h: int, evo: String, v: float) -> void:
	join_batch()
	var i: PtfxInstance = instances.get(h)
	if i != null:
		i.evolutions[evo.to_lower()] = v

func set_colour(h: int, c: Color, keep_alpha := true) -> void:
	join_batch()
	var i: PtfxInstance = instances.get(h)
	if i != null:
		i.colour = Color(c.r, c.g, c.b, i.colour.a if keep_alpha else c.a)

func set_alpha(h: int, a: float) -> void:
	join_batch()
	var i: PtfxInstance = instances.get(h)
	if i != null:
		i.colour.a = a

func set_fx_scale(h: int, s: float) -> void:
	join_batch()
	var i: PtfxInstance = instances.get(h)
	if i != null:
		i.user_scale = s

func set_fx_offset(h: int, offset_godot: Transform3D) -> void:
	join_batch()
	var i: PtfxInstance = instances.get(h)
	if i != null:
		if i.follow != null:
			i.follow_offset = offset_godot
		else:
			i.xform = PtfxInstance.to_gta_xform(offset_godot)

func particle_count() -> int:
	join_batch()
	var n := 0
	for i in instances.values():
		n += (i as PtfxInstance).particle_count()
	return n

func draw_calls() -> int:
	join_batch()
	var n := 0
	for i in instances.values():
		n += (i as PtfxInstance).draw_calls()
	return n

func status() -> String:
	return "ptfx %d fx, %d particles, %d draws, missing %d" % [instances.size(), particle_count(), draw_calls(), stats["missing"]]

func _process(delta: float) -> void:
	var t0 := Time.get_ticks_usec()
	_process_body(delta)
	FrameProbe.add("ptfx_manager", Time.get_ticks_usec() - t0)

## (main-thread round 9, measurement: QC_R9_DIAG=1) the instances' parts of the previous frame as sections
static func _diag_flush() -> void:
	var d := PtfxInstance.diag_us
	if d[5] == 0:
		return
	FrameProbe.add("ptfx.i.follow", d[0])
	FrameProbe.add("ptfx.i.cull", d[1])
	FrameProbe.add("ptfx.i.rest", d[2] - d[0] - d[1] - d[3])
	FrameProbe.add("ptfx.i.uniforms", d[3] - d[4])
	FrameProbe.add("ptfx.i.static", d[4])
	FrameProbe.add("ptfx.i.n", d[5] * 1000)   # (instances processed, read as "ms" = count)
	d.fill(0)
	PtfxInstance.diag_us = d

func _process_body(delta: float) -> void:
	join_batch()   # (a batch whose join node did not run: taken back before anything here reads the effects)
	if batched:
		_open_batch()
	if PtfxInstance.DIAG:
		_diag_flush()
	_light_t -= delta
	_lights_due = false
	if _light_t <= 0.0:
		_light_t = 0.25
		var tl := Time.get_ticks_usec()
		_update_light()
		FrameProbe.add("ptfx.light", Time.get_ticks_usec() - tl)
		_lights_due = true   # local lights re-picked every 0.25 s (and when an effect starts)
	var tli := 0
	for h in instances.keys():
		var i: PtfxInstance = instances[h]
		if i.finished:
			instances.erase(h)
			var sp: Array = _spare.get(i.def, [])
			if i.weapon and sp.size() < SPARE_PER_RULE:
				i.park()
				sp.append(i)
				_spare[i.def] = sp
			else:
				i.queue_free()
			continue
		i.light_scale = _light
		i.sun_scale = _sun
		i.unlit_scale = _unlit
		i.sun_dir = _sun_dir
		if _lights_due:
			var ts := Time.get_ticks_usec()
			_set_lights(i)
			tli += Time.get_ticks_usec() - ts
		i.wind = _wind
	if _lights_due:
		FrameProbe.add("ptfx.lights", tli)   # (main-thread round 7: the local lights' re-pick, every 0.25 s)

## Night particle ambient (fx round 4, fitted on the Arcadius jet core at 23:00, game (58, 53, 59)):
## natural x NAT_K at night, + the artificial ambient x ART_K. Least squares on two renders (natural
## only at 0.55: (54, 67, 92); + artificial at 0.28: (115, 86, 93)) gives 0.35 / 0.11 -> about
## (58, 51, 59) (not re-rendered yet: GPU quiet window). Local lights changed the core by < 3.
## By day the natural ambient is untouched (the 14:00 rows matched).
const NAT_K := 0.35
const ART_K := 0.11

static func _k(name: String, def: float) -> float:
	var s := OS.get_environment(name)
	return float(s) if s != "" else def

## The scene's light for lit particles: the sky's natural ambient (amb_up / amb_down of the sky
## material, already in exposed HDR units) plus half the sun (a camera-facing sprite's mean Lambert
## term); the game's sprites add directionalmult / ambientmult per rule (not applied yet: 1.0).
func _update_light() -> void:
	if env == null or weather == null:
		var qw := get_tree().root.find_child("QuestWorld", true, false)
		if qw != null:
			_qw = qw
			env = qw.get("env")
			weather = qw.get("weather")
	var sun: DirectionalLight3D = null
	var amb := Vector3(0.35, 0.35, 0.35)
	if env != null:
		sun = env.get("sun") as DirectionalLight3D
		var sky = env.get("sky_mat")
		if sky is ShaderMaterial:
			var up = (sky as ShaderMaterial).get_shader_parameter("amb_up")
			var dn = (sky as ShaderMaterial).get_shader_parameter("amb_down")
			if up is Vector3 and dn is Vector3:
				amb = (up + dn) * 0.5
			elif up is Color and dn is Color:
				amb = Vector3((up.r + dn.r) * 0.5, (up.g + dn.g) * 0.5, (up.b + dn.b) * 0.5)
		# the environment's sky-ambient scale, as the map and peds get it (env-round6 f26e1e2: 1 at night,
		# 0.7 by day under a cloud deck except in snow weathers, else 1).
		# Interiors (env.inside): not handled yet (the sky ambient stays).
		var nk = env.get("natural_amb_scale")
		if nk != null:
			amb *= float(nk)
		var pre = env.get("pre_exposure")
		# natural ambient x NAT_K + the timecycle's artificial exterior ambient (light_artificial_ext_*,
		# the city's orange light at night) x ART_K: the game's night jet is neutral-magenta (58, 53, 59)
		# where natural ambient alone made ours blue (58, 73, 99) (fx round 4; QC_FX_NAT_K / QC_FX_ART_K)
		# night: 1 when the sun is down (as the environment's night cut: clamp(-sun.y x 6))
		var night := 0.0
		if env.has_method("sun_direction"):
			night = clampf(-float((env.sun_direction() as Vector3).y) * 6.0, 0.0, 1.0)
		amb *= lerpf(1.0, _k("QC_FX_NAT_K", NAT_K), night)
		if env.has_method("vec") and env.has_method("v"):
			var art: Vector3 = (env.vec("light_artificial_ext_down_col") * env.v("light_artificial_ext_down_intensity")
				+ env.vec("light_artificial_ext_up_col") * env.v("light_artificial_ext_up_intensity")) * 0.5
			var hdr = env.get("HDR_SCALE")
			var ams = env.get("AMB_SCALE")
			art *= (float(hdr) if hdr != null else 0.028) * (float(ams) if ams != null else 1.0) * (float(pre) if pre != null else 1.0)
			amb += art * _k("QC_FX_ART_K", ART_K)   # zero by day: the timecycle's artificial ambient is night-only
		var es = env.get("EMISSIVE_SCALE")
		# unlit: the particle colour is GTA HDR; 1 HDR unit = the map emissive scale (0.028 pi) x pre-exposure
		_unlit = (float(es) if es != null else 0.028 * PI) * (float(pre) if pre != null else 1.0)
	else:
		sun = get_tree().root.find_child("*Sun*", true, false) as DirectionalLight3D
		_unlit = 1.0
	var s := Vector3.ZERO
	if sun != null and sun.visible:
		var sc := sun.light_color.srgb_to_linear()
		s = Vector3(sc.r, sc.g, sc.b) * sun.light_energy
		_sun_dir = sun.global_transform.basis.z.normalized()
	_light = amb
	_sun = s
	if weather != null and weather.get("wind") != null:
		# weather.xml WindMin..Max (0..1) x 12 m/s (quest_precipitation's scale), blowing along GTA +x
		_wind = Vector3(float(weather.get("wind")) * 12.0, 0.0, 0.0)

func _probe_ground(p: Vector3) -> float:
	if not is_inside_tree():
		return -1e9
	var space := get_world_3d().direct_space_state
	var q := PhysicsRayQueryParameters3D.create(p + Vector3(0, 1.0, 0), p + Vector3(0, -30.0, 0))
	var hit := space.intersect_ray(q)
	if hit.is_empty():
		return -1e9
	return -0.0 + (hit["position"] as Vector3).y  # Godot y = GTA z

# -- local lights -------------------------------------------------------------------------------------
const MAX_LIGHTS := 4
const LIGHT_CELL := 128.0   ## quest_lights.CELL
const LIGHT_F := 17         ## quest_lights.F (floats per light in lights.bin)
const LIGHT_REACH := 70.0   ## cells searched around the effect (99.9 % of LOD-light ranges are <= 68 m)

## The local lights that reach an effect, for its lit particles: the map's LOD lights on at the hour
## (quest_lights.gd's data: position, direction, colour, intensity, falloff = range, cone angles),
## ranked by their light at the effect's origin, at most MAX_LIGHTS. Energy as quest_lights' real
## lights (intensity x ENERGY_SCALE x pre-exposure), colour linear.
func _set_lights(inst: PtfxInstance) -> void:
	var t0 := Time.get_ticks_usec()
	inst.light_n = 0
	if OS.get_environment("QC_FX_NO_LOCAL") == "1":  # diagnostics: cost / look without local lights
		return
	var ml = _qw.get("lights") if _qw != null and is_instance_valid(_qw) else null
	if ml == null or int(ml.get("count")) == 0 or weather == null:
		return
	var data: PackedFloat32Array = ml.get("data")
	var grid: Dictionary = ml.get("_grid")
	var escale := float(ml.get("ENERGY_SCALE")) * (float(env.get("pre_exposure")) if env != null and env.get("pre_exposure") != null else 1.0)
	var hb := int(floor(float(weather.hour()))) % 24
	var p := PtfxInstance.GODOT * inst.xform.origin
	# re-picked only when the hour, the exposure (5 %) or the effect's position (1 m) changed: a static
	# effect queries once per game hour (round 3: every 0.25 s cost 150-200 us per effect)
	var key := "%d|%d|%d,%d,%d" % [hb, int(escale * 20.0 / maxf(float(ml.get("ENERGY_SCALE")), 1e-6)), int(p.x), int(p.y), int(p.z)]
	if inst.get_meta("lights_key", "") == key:
		inst.light_n = int(inst.get_meta("lights_n", 0))
		return
	inst.set_meta("lights_key", key)
	var reach := LIGHT_REACH
	var c0 := Vector2i(int(floor((p.x - reach) / LIGHT_CELL)), int(floor((p.z - reach) / LIGHT_CELL)))
	var c1 := Vector2i(int(floor((p.x + reach) / LIGHT_CELL)), int(floor((p.z + reach) / LIGHT_CELL)))
	var cand := []
	for cx in range(c0.x, c1.x + 1):
		for cz in range(c0.y, c1.y + 1):
			var ids = grid.get(Vector2i(cx, cz))
			if ids == null:
				continue
			light_stats["cells"] += 1
			for i in ids:
				var b: int = i * LIGHT_F
				if not ((int(data[b + 15]) >> hb) & 1):
					continue
				var lp := Vector3(data[b], data[b + 1], data[b + 2])
				var rng := maxf(data[b + 10], 0.5)
				var d := p.distance_to(lp)
				if d > rng + 2.0:   # +2 m: the effect's own extent
					continue
				var nd := pow(minf(d / rng, 1.0), 4.0)
				var score := data[b + 9] * (1.0 - nd) * (1.0 - nd) / maxf(d * d, 1.0)
				cand.append([-score, b, rng])
	light_stats["candidates"] += cand.size()
	cand.sort_custom(func(a, c): return a[0] < c[0])
	var pos := PackedVector4Array()
	var col := PackedVector4Array()
	var dir := PackedVector4Array()
	pos.resize(MAX_LIGHTS)
	col.resize(MAX_LIGHTS)
	dir.resize(MAX_LIGHTS)
	var n := mini(cand.size(), MAX_LIGHTS)
	for k in n:
		var b: int = cand[k][1]
		var c := Color(data[b + 6], data[b + 7], data[b + 8]).srgb_to_linear()
		var e := data[b + 9] * escale
		var typ := (int(data[b + 16]) & 0xFF) >> 2 & 7
		var outer := -2.0
		var inner := 1.0
		if typ == 2:
			outer = cos(deg_to_rad(clampf(data[b + 13], 1.0, 89.0)))
			inner = cos(deg_to_rad(clampf(data[b + 12], 0.5, 89.0)))
		var d3 := Vector3(data[b + 3], data[b + 4], data[b + 5])
		d3 = d3.normalized() if d3.length() > 0.1 else Vector3.DOWN
		pos[k] = Vector4(data[b], data[b + 1], data[b + 2], cand[k][2])
		col[k] = Vector4(c.r * e, c.g * e, c.b * e, outer)
		dir[k] = Vector4(d3.x, d3.y, d3.z, inner)
	inst.light_n = n
	inst.set_meta("lights_n", n)
	inst.light_pos = pos
	inst.light_col = col
	inst.light_dir = dir
	light_stats["queries"] += 1
	light_stats["us"] += Time.get_ticks_usec() - t0
