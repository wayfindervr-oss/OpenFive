extends SceneTree
## Headless checks of main-thread round 9 (11-16; converter/FORMATS.md "Main-thread round 9 (11-16)"). Synthetic, no
## game files.
##  * an effect's emitter-level values from the kept lookups (PtfxInstance._static_kept; QC_OLD_PTFX_STATIC): two
##    instances of a made-up effect (two events, multi-key domain and emitter curves, event- and effect-level evolutions
##    with one and several keys) with the same random draws, stepped side by side over 4,000 frames of moving speed /
##    throttle / damage evolutions, the camera distance (lod), zoom and position: every uniform each emitter was sent,
##    and its emission state, the same after every frame.
## Run: Godot --headless --path . --script res://scripts/core/tests/test_main_thread9_1116.gd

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
	_ptfx_static()
	_ptfx_deferred()
	await _ptfx_tree()
	print("main-thread round 9 tests: %d failed" % fails)
	quit(1 if fails > 0 else 0)

# -- the effect's emitter-level values -----------------------------------------------------------------------------------

## A piecewise-linear curve of `n` keys with random values (rows [t, 1 / (t - t_prev), 0, 0, x, y, z, w]).
static func _curve(rng: RandomNumberGenerator, n: int, lo: float, hi: float) -> PtfxCurve:
	if n <= 1:
		return PtfxCurve.constant(Vector4(rng.randf_range(lo, hi), rng.randf_range(lo, hi), rng.randf_range(lo, hi), rng.randf_range(lo, hi)))
	var rows: Array = []
	var tp := 0.0
	for k in n:
		var t := 0.0 if k == 0 else (1.0 if k == n - 1 else clampf(tp + rng.randf_range(0.05, 0.5), tp + 0.01, 0.99))
		rows.append([t, 0.0 if k == 0 else 1.0 / maxf(t - tp, 1e-4), 0.0, 0.0, rng.randf_range(lo, hi), rng.randf_range(lo, hi),
			rng.randf_range(lo, hi), rng.randf_range(lo, hi)])
		tp = t
	return PtfxCurve.from_keys(rows)

static func _domain(rng: RandomNumberGenerator) -> PtfxLibrary.DomainDef:
	var d := PtfxLibrary.DomainDef.new()
	d.kind = ["box", "sphere", "cylinder"][rng.randi() % 3]
	d.world_space = rng.randf() < 0.5
	d.position = _curve(rng, rng.randi_range(1, 3), -1.0, 1.0)
	d.rotation = _curve(rng, rng.randi_range(1, 2), -40.0, 40.0)
	d.size_outer = _curve(rng, rng.randi_range(1, 3), 0.1, 2.0)
	d.size_inner = _curve(rng, 1, 0.0, 0.1)
	return d

const EVOS := ["speed", "throttle", "damage", "temp"]

## {full prop name: {evolution: curve}} for a few of `fulls`, one or several keys.
static func _evo(rng: RandomNumberGenerator, fulls: Array, share: float) -> Dictionary:
	var out := {}
	for f in fulls:
		if rng.randf() >= share:
			continue
		var per := {}
		for e in EVOS:
			if rng.randf() < 0.5:
				per[e] = _curve(rng, rng.randi_range(1, 3), 0.0, 3.0)
		if not per.is_empty():
			out[f] = per
	return out

static func _effect(rng: RandomNumberGenerator) -> PtfxLibrary.EffectDef:
	var def := PtfxLibrary.EffectDef.new()
	def.name = "test_exhaust"
	def.loops = -1
	def.duration = Vector2(1.5, 2.5)
	def.playback = Vector2(0.9, 1.1)
	def.zoom = _curve(rng, 2, 80.0, 120.0)
	def.tint_min = _curve(rng, 2, 0.5, 1.0)
	def.tint_max = _curve(rng, 1, 0.5, 1.0)
	def.cull = {"fadeDist": 30.0, "cullDist": 60.0, "distanceMode": 1, "lodEvoMin": 5.0, "lodEvoMax": 40.0, "emitWhenDistanceCulled": 1}
	var all_full: Array = PtfxInstance.STATIC_FULL.duplicate() + ["ptxEmitterRule:m_spawnRateOverTimeKFP", "ptxEmitterRule:m_spawnRateOverDistKFP"]
	def.evo = _evo(rng, all_full + ["ptxEffectRule:m_colourTintMinKFP", "ptxEffectRule:m_zoomScalarKFP"], 0.3)
	# the lod evolution on one effect-level domain prop at least
	def.evo["ptxCreationDomain:m_sizeOuterKFP"] = {"lod": _curve(rng, 2, 0.0, 2.0)}
	for i in 2:
		var ev := PtfxLibrary.EventDef.new()
		ev.index = i
		ev.start = 0.0
		ev.end = 1.0
		ev.playback = Vector2(0.8, 1.2)
		ev.zoom = Vector2(0.9, 1.1)
		var em := PtfxLibrary.EmitterDef.new()
		em.name = "em%d" % i
		em.creation = _domain(rng)
		em.target = _domain(rng) if i == 0 else null
		for pr in ["spawnRateOverTime", "spawnRateOverDist"] + PtfxInstance.STATIC_PROPS:
			em.props[pr] = _curve(rng, rng.randi_range(1, 3), 1.0, 60.0)
		ev.emitter = em
		var p := PtfxLibrary.ParticleDef.new()
		p.name = "p%d" % i
		p.lit = i == 0
		p.technique = "lit_soft" if i == 0 else "unlit"
		ev.particle = p
		ev.evo = _evo(rng, all_full, 0.4)
		def.events.append(ev)
	return def

static func _instance(def: PtfxLibrary.EffectDef, seed_v: int) -> PtfxInstance:
	PtfxInstance.test_seed = seed_v
	var inst := PtfxInstance.new()
	inst.setup(def, Transform3D(Basis(), Vector3(0, 5, 0)), 1.0, true)
	for e in inst._em:
		var x: PtfxInstance._Emitter = e
		x.node = GPUParticles3D.new()
		x.node.amount = 200
		x.proc = ShaderMaterial.new()
		x.mat = ShaderMaterial.new()
		x.rate_max = 80.0
		x.life = 2.0
		inst._analyse(x)
	return inst

static func _state(inst: PtfxInstance) -> Array:
	var out: Array = [inst._t, inst._loop, inst._emitting, inst.finished, inst._culled_prev]
	for e in inst._em:
		var x: PtfxInstance._Emitter = e
		out.append([x.last.duplicate(), x.node.emitting, x.node.amount_ratio, x.node.position, x.node.visible, x.shown,
			x.active, x.static_ok, x.static_zoom])
	return out

## One frame of made-up input for an effect: a car's exhaust evolutions, its place, the camera.
static func _drive_input(rng: RandomNumberGenerator, f: int, st: Dictionary) -> void:
	st["speed"] = clampf(float(st.get("speed", 0.5)) + rng.randf_range(-0.08, 0.08), 0.0, 1.0)
	st["throttle"] = 0.0 if (f / 60) % 3 == 0 else clampf(float(st.get("throttle", 0.0)) + rng.randf_range(-0.2, 0.2), 0.0, 1.0)
	st["ev"] = {"speed": st["speed"], "throttle": st["throttle"], "damage": clampf(f / 2000.0, 0.0, 1.0), "temp": 0.0}
	st["pos"] = Vector3(rng.randf_range(-3, 3), 5.0, f * 0.3)
	# (now and then out past the cull distance and back: the hide / show writes)
	st["cam"] = Vector3(0, 0, f * 0.3 - (rng.randf_range(70.0, 90.0) if (f / 45) % 4 == 3 else rng.randf_range(0.0, 50.0)))

## The deferred step (PtfxInstance.step_deferred + apply_ops; QC_OLD_PTFX_INLINE) against the step in place, instance by
## instance: the same uniforms, node writes and clock after every frame.
func _ptfx_deferred() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 21116
	var frames := 0
	var differ := 0
	var ops := 0
	for rep in 8:
		var def := _effect(rng)
		var a := _instance(def, 7000 + rep)
		var b := _instance(def, 7000 + rep)
		var st := {}
		for f in 500:
			_drive_input(rng, f, st)
			for inst in [a, b]:
				inst.evolutions = (st["ev"] as Dictionary).duplicate()
				inst.xform = Transform3D(Basis(Vector3.UP, f * 0.01), st["pos"])
				inst._cull(st["cam"])
			a._step(1.0 / 45.0)
			for e in b._em:
				var x: PtfxInstance._Emitter = e
				x.m_ratio = x.node.amount_ratio
				x.m_emitting = x.node.emitting
			b._dt_q = 1.0 / 45.0
			b.step_deferred()
			ops += b._ops.size()
			b.apply_ops()
			frames += 1
			if _state(a) != _state(b):
				differ += 1
				if differ <= 3:
					printerr("  differ at rep %d frame %d:\n   %s\n   %s" % [rep, f, _state(a), _state(b)])
		for inst in [a, b]:
			for e in inst._em:
				(e as PtfxInstance._Emitter).node.free()
			inst.free()
	print("  ptfx deferred: %d frames, %d writes deferred (%.1f a frame)" % [frames, ops, float(ops) / frames])
	check(differ == 0, "an effect's step deferred: the same uniforms, node writes and clock as the step in place in every frame (%d differ)" % differ)

## A driver run first in the frame (priority -100): the inputs through the manager's calls, as the vehicles make them.
class FxDriver extends Node:
	var ms: Array = []           ## [PtfxManager] driven alike
	var handles: Array = []
	var cars: Array = []
	var rng := RandomNumberGenerator.new()
	var st := {}
	var f := 0
	var cam: Camera3D
	var input_fn: Callable
	func _process(_dt: float) -> void:
		if handles.is_empty():
			return   # (its frames count from the effects' first)
		input_fn.call(rng, f, st)
		cam.position = Godot_of(st["cam"])
		for i in handles.size():
			var c: Node3D = cars[i]
			c.position = Godot_of(st["pos"]) + Vector3(i * 1.5, 0, 0)
			for m in ms:
				for k in st["ev"]:
					(m as PtfxManager).set_evolution(handles[i], k, float(st["ev"][k]) * (1.0 if i % 2 == 0 else 0.5))
		f += 1
	static func Godot_of(g: Vector3) -> Vector3:
		return PtfxInstance.GODOT * g

## A recorder run last in the frame (priority 100000): every effect's state, after the manager's join.
class FxRecorder extends Node:
	var ma: PtfxManager          ## every step in place (old)
	var mb: PtfxManager          ## the batch (new)
	var state_fn: Callable
	var frames := 0
	var differ := 0
	var first := ""
	func _process(_dt: float) -> void:
		if ma.instances.is_empty():
			return
		frames += 1
		for h in ma.instances:
			var sa: Array = state_fn.call(ma.instances[h])
			var sb: Array = state_fn.call(mb.instances[h]) if mb.instances.has(h) else []
			if sa != sb:
				differ += 1
				if first == "":
					first = "frame %d effect %d:\n    old %s\n    new %s" % [frames, h, str(sa).left(900), str(sb).left(900)]
				return

## The whole frame in a tree: the manager with its kick and join nodes, instances processed by the engine, the inputs
## set first in the frame through the manager's calls; the batch (new) against every step in place (QC_OLD_PTFX_INLINE):
## every effect's state the same at the end of every frame.
func _ptfx_tree() -> void:
	var cam := Camera3D.new()
	root.add_child(cam)
	cam.current = true
	var ms: Array = []
	for batched in [false, true]:
		var m := PtfxManager.new()
		m.name = "PtfxManagerB" if batched else "PtfxManagerA"
		m.batched = batched
		root.add_child(m)
		ms.append(m)
	var drv := FxDriver.new()
	drv.ms = ms
	drv.cam = cam
	drv.rng.seed = 41116
	drv.input_fn = func(r: RandomNumberGenerator, fr: int, s: Dictionary) -> void: _drive_input(r, fr, s)
	drv.process_priority = -100
	root.add_child(drv)
	var rec := FxRecorder.new()
	rec.ma = ms[0]
	rec.mb = ms[1]
	rec.state_fn = func(inst: PtfxInstance) -> Array: return _state(inst)
	rec.process_priority = 100000
	root.add_child(rec)
	await process_frame   # (the kick node placed)
	var rng := RandomNumberGenerator.new()
	rng.seed = 31116
	for i in 6:
		var def := _effect(rng)
		var car := Node3D.new()
		root.add_child(car)
		drv.cars.append(car)
		for m in ms:
			var inst := _instance(def, 9000 + i)
			inst.name = "fx_test_%d" % i
			for e in inst._em:
				inst.add_child((e as PtfxInstance._Emitter).node)
			(m as PtfxManager).add_child(inst)   # (its emitters' nodes are made: _build_all leaves them)
			inst.set_follow(car, Transform3D(Basis(), Vector3(0, 0.3, 2.1)))
			inst.handle = 100 + i
			(m as PtfxManager).instances[inst.handle] = inst
		drv.handles.append(100 + i)
	for f in 400:
		await process_frame
	var sa: Dictionary = (ms[0] as PtfxManager).batch_stats.duplicate()
	var sb: Dictionary = (ms[1] as PtfxManager).batch_stats.duplicate()
	if rec.first != "":
		printerr("  tree differ at " + rec.first)
	print("  ptfx tree: %d frames compared, batch stats new %s, old %s" % [rec.frames, sb, sa])
	check(rec.frames >= 390 and rec.differ == 0, "the frame with the batch on the manager's thread: every effect's state the same as with every step in place (%d of %d frames differ)" % [rec.differ, rec.frames])
	check(int(sb["steps"]) > 1000 and int(sa["steps"]) == 0, "the new manager batched its steps, the old none")
	for n in [drv, rec, cam] + ms + drv.cars:
		root.remove_child(n)
		n.free()

func _ptfx_static() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 91116
	var frames := 0
	var differ := 0
	var evals := [0, 0]
	var us := [0, 0]
	for rep in 8:
		var def := _effect(rng)
		var a := _instance(def, 5000 + rep)
		var b := _instance(def, 5000 + rep)
		var cam := Vector3(0, 0, 0)
		var speed := 0.5
		var throttle := 0.0
		for f in 500:
			# a car's exhaust: speed and throttle moving, now and then at rest (throttle 0: the held values), damage rising
			speed = clampf(speed + rng.randf_range(-0.08, 0.08), 0.0, 1.0)
			throttle = 0.0 if (f / 60) % 3 == 0 else clampf(throttle + rng.randf_range(-0.2, 0.2), 0.0, 1.0)
			var ev := {"speed": speed, "throttle": throttle, "damage": clampf(f / 2000.0, 0.0, 1.0), "temp": 0.0}
			var pos := Vector3(rng.randf_range(-3, 3), 5.0, f * 0.3)
			cam = Vector3(0, 0, f * 0.3 - rng.randf_range(0.0, 70.0))
			var us_f := rng.randf_range(0.9, 1.1) if rng.randf() < 0.05 else 1.0
			for k in 2:
				var inst: PtfxInstance = a if k == 0 else b
				PtfxInstance.OLD_STATIC_KEPT = k == 1
				inst.evolutions = ev.duplicate()
				inst.xform = Transform3D(Basis(Vector3.UP, f * 0.01), pos)
				inst.user_scale = us_f if f % 97 == 0 else inst.user_scale
				inst._cull(cam)
				var s0 := PtfxInstance.static_stats[1]
				var t0 := Time.get_ticks_usec()
				inst._step(1.0 / 45.0)
				us[k] += Time.get_ticks_usec() - t0
				evals[k] += PtfxInstance.static_stats[1] - s0
			frames += 1
			if _state(a) != _state(b):
				differ += 1
				if differ <= 3:
					printerr("  differ at rep %d frame %d: %s | %s" % [rep, f, _state(a), _state(b)])
		for inst in [a, b]:
			for e in inst._em:
				(e as PtfxInstance._Emitter).node.free()
			inst.free()
	PtfxInstance.OLD_STATIC_KEPT = OS.get_environment("QC_OLD_PTFX_STATIC") == "1"
	print("  ptfx: %d frames, emitter-level evaluations new %d / old %d, step %.1f / %.1f us" % [frames, evals[0], evals[1],
		float(us[0]) / frames, float(us[1]) / frames])
	check(differ == 0, "an effect's emitter-level values from the kept lookups: the same uniforms and emission as by name in every frame (%d differ)" % differ)
	check(evals[0] == evals[1] and evals[0] > frames / 4, "the same frames re-evaluated, and enough of them (%d)" % evals[0])
