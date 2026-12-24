class_name PtfxInstance
extends Node3D
## One playing effect (ptxEffectInst): the effect rule's clock, and per event emitter one
## GPUParticles3D whose particles shader (ptfx_gpu.gd) runs the game's keyframed behaviours and whose
## draw pass is the sprite shader (ptfx_shader.gd): one compute dispatch + one draw call per event.
## The CPU only advances the effect clock and sets each emitter's uniforms once per frame.
## Simulation is in GTA world space (z up, metres); drawing converts to Godot (x, z, -y).
##
## What follows the data (converter/gta5/ptfx.py; FORMATS.md "Particle effects"):
## * effect: duration / playback rate (min..max), loops (-1 = forever), zoom (% min..max, x the
##   caller's scale and the event's zoom), colour tint, distance fade / cull;
## * evolutions (fx round 4): every evolved prop (effect, emitter, domain and behaviour keyframes) blends
##   from its base curve towards the evolved one by the evolution's value: "lod" from the camera distance
##   between the culling block's lodEvoMin..lodEvoMax, the rest from `evolutions` (scripts, vehicles);
## * emitter: one-shot bursts (spawnRateOverTime = particle count) or a rate per second (+ per metre the
##   effect moves), particle life, playback-rate / speed / size / acceleration / dampening scalars;
##   creation and target domains (box, sphere, cylinder: position, rotation, outer and inner size),
##   world- or effect-space; velocity = target point - creation point (point-relative targets: the
##   target point itself), x speed;
## * particle: Acceleration, Dampening, Velocity, Wind, Noise, Rotation, Size, Colour (+ emissive),
##   AnimateTexture, Collision (the ground plane under the effect), Sprite (camera-facing or
##   velocity-aligned, U / V flips), blend set (normal / additive), lit or unlit.
## Gaps: models, trails, lights, decals, fog volumes, liquids, spawned effects, MatrixWeight (particles
## stay in world space), soft particles and the lit shader's per-pixel lighting (Quest budget).

const GODOT := Basis(Vector3(1, 0, 0), Vector3(0, 0, -1), Vector3(0, 1, 0))  ## GTA -> Godot (columns: images of x, y, z)
const MAX_PER_EMITTER := 400
## CPU budget (headset): beyond FAR_STEP_M the effect clock and its uniforms
## advance every FAR_STEP_FRAMES frames with the accumulated time (the
## particles themselves simulate on the GPU every frame); a distance-culled
## effect keeps its clock and emission state but skips the uniform work
const FAR_STEP_M := 40.0
const FAR_STEP_FRAMES := 2
const EVO_STEP := 0.05   ## evolution values apply in steps of this (re-evaluation / curve re-bake granularity)
const SOFT_DIST := 0.25   ## m: the soft cut's fade (fitted on the Arcadius close row)
const DOMAIN_KIND := {"box": 0.0, "sphere": 1.0, "cylinder": 2.0, "attractor": 1.0}

var def: PtfxLibrary.EffectDef
var xform := Transform3D.IDENTITY   ## effect matrix in GTA world space
var user_scale := 1.0
var looped := false
var follow: Node3D = null            ## entity the effect is attached to (its Godot transform x follow_offset)
var follow_offset := Transform3D.IDENTITY
var evolutions := {}                 ## evolution values: name (lower) -> 0..1 (scripts, vehicles ...)
var colour := Color(1, 1, 1, 1)      ## SET_PARTICLE_FX_*_COLOUR / _ALPHA
var ground_z := -1e9                 ## GTA z of the collision plane (manager probes it)
var light_scale := Vector3.ONE       ## lit particles: the ambient part (manager, per frame)
var sun_scale := Vector3.ZERO        ## lit particles: the direct (sun / moon) part
var unlit_scale := 1.0               ## unlit particles: emissive scale x pre-exposure
var sun_dir := Vector3.UP            ## Godot world, towards the sun / moon
## local lights reaching the effect (PtfxManager.local_lights): count + 3 x MAX_LIGHTS vec4
var light_n := 0
var light_pos := PackedVector4Array()
var light_col := PackedVector4Array()
var light_dir := PackedVector4Array()
var wind := Vector3.ZERO             ## GTA world wind (m/s)
var finished := false
var handle := 0
var weapon := false                  ## a weapon effect (weapon_fx)
## A weapon effect's one-shot burst: at most this many particles (INFERRED, combat round 3; the rifle's flash core
## bursts 16-18). The pistol's first-person core requests 303 of its additive sprites: stacked, they drew a white
## blob where the bar's pistol flash is a small orange flame
const WEAPON_BURST_MAX := 18.0

var _t := 0.0                        ## effect clock (s)
var _dur := 1.0
var _pb := 1.0
var _loop := 0
var _emitting := true
var _zoom := 1.0
var _tint := Color.WHITE
var _rng := RandomNumberGenerator.new()
var _em: Array = []                  ## [_Emitter]
var _prev_origin := Vector3.INF
var _vel := Vector3.ZERO
var _lod := 0.0
var _fade := 1.0
var _culled := false
var _quiet := 0.0                    ## seconds since anything last emitted
var _max_life := 0.0
var _has_evo := false                ## the effect or one of its events has evolved props
var _vals := {}                      ## evolution values this frame (quantised; _evo_frame)
var _ekey := ""
var _zoom_evo := 1.0                 ## evolved / base zoomScalar

class _Emitter:
	var ev: PtfxLibrary.EventDef
	var node: GPUParticles3D
	var shown := true                    ## drawn (not culled): the renderer instance's visibility (show_emitter)
	var proc: ShaderMaterial
	var mat: ShaderMaterial
	var rate_max := 1.0                  ## particles per second the node's amount was sized for
	var life := 1.0                      ## the node's slot lifetime (longest particle life)
	var fired_loop := -1
	var pb := 1.0
	var zoom := 1.0
	var bias := 0.5
	var active := false
	var constant := false                ## every emitter / domain curve has one key
	var static_ok := false
	var static_zoom := -1.0
	var static_evo: Variant = "-"
	var beh_evo := false                 ## some evolution moves a behaviour prop of this rule
	var last := {}                      ## uniform -> value last set (only changes are sent)
	## perf round 72 on High (11): the evolutions the emitter-level values can read (every evolved prop of the event
	## and the effect but the effect rule's own), and those the behaviour curves can read (ptxu_ props)
	var static_names := PackedStringArray()
	var beh_names := PackedStringArray()
	var beh_key: Variant = null
	## drive perf round (11-08): every curve the emitter-level values sample at the emitter's ratio (the six props and the
	## two domains' four) has one key; and the evolutions whose evolved curves for those values have more than one
	var static_base_const := false
	var static_multi := PackedStringArray()
	## drive perf round (11-08, KEYS): the kept lookups (PtfxInstance._keep_emitter)
	var k_ok := false
	var k_rt: PtfxCurve
	var k_rd: PtfxCurve
	var k_rt_ev: Variant = null
	var k_rt_def: Variant = null
	var k_rd_ev: Variant = null
	var k_rd_def: Variant = null
	var k_soft := false
	var k_softness := 0.0
	var k_amb := 0.0
	var k_dir := 0.0
	var k_sev: Array = []      ## STATIC_FULL's per-evolution curves: the event's
	var k_sdef: Array = []     ## and the effect's
	var k_sprops: Array = []   ## STATIC_PROPS' base curves

	## (main-thread round 9) a deferred step's writes (PtfxInstance._ops; null: written at once), and the node's amount
	## ratio and emitting as it held them when the step was queued
	var sink = null
	var m_ratio := 1.0
	var m_emitting := false

	func put(m: ShaderMaterial, k: String, v: Variant) -> void:
		if last.get(k) != v:
			last[k] = v
			if sink != null:
				sink.append([0, m, k, v])   # (PtfxInstance.OP_PARAM)
			else:
				m.set_shader_parameter(k, v)

func setup(effect: PtfxLibrary.EffectDef, at_gta: Transform3D, scale := 1.0, is_looped := false) -> void:
	def = effect
	xform = at_gta
	user_scale = scale
	looped = is_looped
	if test_seed != 0:
		_rng.seed = test_seed   # (tests: the same random draws every run, scripts/capture/ptfx_exhaust_perf.gd)
		test_seed += 1
	else:
		_rng.randomize()
	_dur = maxf(0.001, lerpf(def.duration.x, def.duration.y, _rng.randf()))
	_pb = lerpf(def.playback.x, def.playback.y, _rng.randf())
	var zk := def.zoom.at(0.0)
	_zoom = lerpf(zk.x, zk.y, _rng.randf()) / 100.0
	if def.random_offset != Vector3.ZERO:
		xform.origin += Vector3(_rng.randf_range(-1, 1) * def.random_offset.x, _rng.randf_range(-1, 1) * def.random_offset.y,
			_rng.randf_range(-1, 1) * def.random_offset.z)
	_has_evo = not def.evo.is_empty()
	for ev in def.events:
		_has_evo = _has_evo or not (ev.evo as Dictionary).is_empty()
		var e := _Emitter.new()
		e.ev = ev
		e.bias = _rng.randf()
		e.pb = lerpf(ev.playback.x, ev.playback.y, _rng.randf())
		e.zoom = lerpf(ev.zoom.x, ev.zoom.y, _rng.randf())
		_em.append(e)
	if is_inside_tree():
		_build_all()

## Combat round 5: a finished weapon effect waits hidden for its next start (PtfxManager's spares) ...
func park() -> void:
	visible = false
	process_mode = Node.PROCESS_MODE_DISABLED
	for e in _em:
		var x: _Emitter = e
		if x.node != null:
			x.node.emitting = false
			x.active = false

## ... and restarts from its first frame with fresh random draws, keeping its emitter nodes and materials.
func reuse(at_gta: Transform3D, scale := 1.0, is_looped := false) -> void:
	xform = at_gta
	user_scale = scale
	looped = is_looped
	follow = null
	follow_offset = Transform3D.IDENTITY
	evolutions = {}
	colour = Color(1, 1, 1, 1)
	finished = false
	_t = 0.0
	_loop = 0
	_emitting = true
	_quiet = 0.0
	_prev_origin = Vector3.INF
	_vel = Vector3.ZERO
	_acc_dt = 0.0
	_skip = 0
	_dur = maxf(0.001, lerpf(def.duration.x, def.duration.y, _rng.randf()))
	_pb = lerpf(def.playback.x, def.playback.y, _rng.randf())
	var zk := def.zoom.at(0.0)
	_zoom = lerpf(zk.x, zk.y, _rng.randf()) / 100.0
	if def.random_offset != Vector3.ZERO:
		xform.origin += Vector3(_rng.randf_range(-1, 1) * def.random_offset.x, _rng.randf_range(-1, 1) * def.random_offset.y,
			_rng.randf_range(-1, 1) * def.random_offset.z)
	for e in _em:
		var x: _Emitter = e
		x.fired_loop = -1
		x.active = false
		x.bias = _rng.randf()
		x.pb = lerpf(x.ev.playback.x, x.ev.playback.y, _rng.randf())
		x.zoom = lerpf(x.ev.zoom.x, x.ev.zoom.y, _rng.randf())
	process_mode = Node.PROCESS_MODE_INHERIT
	visible = true

## Emitter nodes (GPU particles, materials, curve textures) are made only once the instance is in the
## scene tree: headless harnesses run the scripts from SceneTree._init, before any tree exists; there a
## started effect keeps its handle and clock but creates and draws nothing.
func _enter_tree() -> void:
	if def != null:
		_build_all()

func _build_all() -> void:
	# diagnostics: QC_FX_EVENT=<particle rule name> draws only that event emitter
	var only := OS.get_environment("QC_FX_EVENT")
	for e in _em:
		var x: _Emitter = e
		if x.node == null and x.ev.particle.draw_kind == "sprite" and (only == "" or x.ev.particle.name == only):
			_build(x)

## A weapon effect (combat round 3: muzzle flashes, cases, tracers, the peds' flashes; FORMATS.md "Combat & police
## round 3"). Against the bar's first-person flash frames (15 and 27 ms after the shot):
## * the first emission happens now, in the frame the shot is fired (not at the instance's first _process), and the
##   particles start one frame old (age0): they are first drawn a frame after they are emitted;
## * velocity-aligned particles span their 3D velocity (ptfx_shader.gd align3d): the flare along the barrel, seen
##   from behind the gun, is its bright head at the muzzle, where it drew a 0.5-1 m streak up the view;
## * the emissive intensity adds in the map's emissive units (emis_add) instead of scaling the sun-lit colour: by
##   day the cores drew white-yellow where the game's are orange;
## * the glow rules that carry the flash's light (a Light behaviour: muz_*_glow_lit*) are not drawn. Their light is
##   the weapon's FlashFxLight omni (HeldWeapon); as sprites they drew a 0.4-0.9 m white disc over the view by day
##   where every bar frame shows none (the game's soft-particle fade, softness 5 m, against the gun and hand behind
##   them is not reproduced: no scene depth on the Quest path).
func weapon_fx() -> void:
	weapon = true
	for e in _em:
		var x: _Emitter = e
		if x.node != null and x.ev.particle.unsupported.has("Light"):
			x.node.queue_free()
			x.node = null
			continue
		if x.mat != null:
			x.mat.set_shader_parameter("align3d", 1.0)
			x.mat.set_shader_parameter("emis_add", 1.0)
			var sa := x.ev.particle.super_alpha
			if sa > 1.0 and x.proc != null:
				# superalpha above 1 as the exponent of the texture's alpha (ptfx_shader.gd super_pow): as a multiplier
				# the shotgun core's 3.8 lifted the sheet's faint margin to opaque, a red square round the flash
				x.mat.set_shader_parameter("super_pow", sa)
				var fm: Variant = x.proc.get_shader_parameter("f_misc")
				if fm is Vector4:
					x.proc.set_shader_parameter("f_misc", Vector4(fm.x, fm.y, 1.0, fm.w))
		if x.proc != null:
			x.proc.set_shader_parameter("age0", get_process_delta_time())
	if is_inside_tree():
		_step(0.0)

## Stops emitting; the instance ends when its particles have died (STOP_PARTICLE_FX_LOOPED).
func stop() -> void:
	_emitting = false

## Particle slots in use (GPU particles: the emitters' amounts x their current ratio).
func particle_count() -> int:
	var n := 0
	for e in _em:
		var x: _Emitter = e
		if x.node != null and x.active:
			n += int(x.node.amount * x.node.amount_ratio)
	return n

func draw_calls() -> int:
	var n := 0
	for e in _em:
		var x: _Emitter = e
		if x.node != null and x.node.visible and x.shown and x.active:
			n += 1
	return n

## Play-session hitches (11-10 night): an emitter's node shown again (an effect back in view, a muzzle flash's next
## shot) through Node3D.visible made GPUParticles3D ask the renderer `particles_is_inactive` (its
## NOTIFICATION_VISIBILITY_CHANGED), a call that waits for the render thread's frame in flight: 18 in a desktop drive,
## and the perf log's 50-110 forced synchronous frames a window while shooting on foot (11-10, 20:44). The emitter is
## shown and hidden at the renderer instead (the instance's visibility: what Node3D.visible sets), and on show the
## particles are asked to process without the question (the engine asks so as not to wake an inactive system; a
## request for one that is inactive does nothing). The node's own `visible` stays true. QC_OLD_PTFX_SHOW=1: as before.
static var OLD_PTFX_SHOW := OS.get_environment("QC_OLD_PTFX_SHOW") == "1"
static var shows_direct := 0   ## (tests, measurement) emitters shown or hidden at the renderer

static func show_emitter(n: GPUParticles3D, on: bool) -> void:
	if OLD_PTFX_SHOW or not n.is_inside_tree():
		n.visible = on
		return
	shows_direct += 1
	RenderingServer.instance_set_visible(n.get_instance(), on and n.is_visible_in_tree())
	if on:
		RenderingServer.particles_request_process(n.get_base())

func set_follow(n: Node3D, offset_godot: Transform3D) -> void:
	follow = n
	follow_offset = offset_godot

static func to_godot_xform(g: Transform3D) -> Transform3D:
	return Transform3D(GODOT * g.basis * GODOT.inverse(), GODOT * g.origin)

static func to_gta_xform(t: Transform3D) -> Transform3D:
	var inv := GODOT.inverse()
	return Transform3D(inv * t.basis * GODOT, inv * t.origin)

# -- emitters -----------------------------------------------------------------------------------------
static func _curve_max(c: PtfxCurve) -> float:
	if c == null or c.is_empty():
		return 0.0
	var m := -INF
	for i in PtfxCurve.SAMPLES + 1:
		var v := c.at(float(i) / PtfxCurve.SAMPLES)
		m = maxf(m, maxf(v.x, v.y))
	return m

static var _stamp_next := 0
## (tests only) non-zero: each new instance's random draws are seeded from it (then it counts up), not randomized
static var test_seed := 0
## Drive perf round (11-08; the bench's city drive: the PtfxManager subtree 3-4.7 ms a frame on the headset, ~20 traffic
## exhausts). The emitter-level values (_static_values) are held while the evolutions they read and the zoom stay (the
## round-11 rule) only for an emitter all of whose curves have one key (`constant`): veh_exhaust_car is not (its
## inheritVelocity and spawn rate, which _static_values never reads, and its target domain's throttle / temp curves),
## so every exhaust re-evaluated them every frame. They are a function of those evolutions and the zoom alone when every
## curve they sample at the emitter's ratio has one key (static_base_const) and every evolved curve of theirs with more
## than one key has no weight this frame (its evolution at 0: a rails car's throttle, the temperature); then they are
## held the same way. Held values are the ones the evaluation would send again: the same uniforms on the same frames.
## QC_OLD_PTFX_HOLD=1: held only for `constant` emitters, as before.
static var OLD_PTFX_HOLD := OS.get_environment("QC_OLD_PTFX_HOLD") == "1"
static var static_stats := PackedInt64Array([0, 0])   ## (measurement) emitter-frames held / evaluated
const STATIC_PROPS := ["particleLife", "speedScalar", "sizeScalar", "accnScalar", "dampeningScalar", "playbackRateScalar"]

## Every one of `names` has no weight in this frame's evolutions (absent or <= 0: _evolved_in leaves its curve out).
func _unweighted(names: PackedStringArray) -> bool:
	for nm in names:
		if float(_vals.get(nm, 0.0)) > 0.0:
			return false
	return true
static var _old_evo_rate := OS.get_environment("QC_OLD_PTFX_EVO_RATE") == "1"

## The largest value an emitter prop's evolved curves reach (event-level and effect-level evolutions).
func _evo_curve_max(x: _Emitter, prop: String) -> float:
	var full := "ptxEmitterRule:m_%sKFP" % prop
	var m := 0.0
	for d in [x.ev.evo, def.evo]:
		var per = (d as Dictionary).get(full)
		if per is Dictionary:
			for nm in per:
				m = maxf(m, _curve_max(per[nm]))
	return m

func _build(x: _Emitter) -> void:
	var ev := x.ev
	var em := ev.emitter
	var p := ev.particle
	var pbc: PtfxCurve = em.props["playbackRateScalar"]
	var pb_min := maxf(0.05, (pbc.at(0.0).x if not pbc.is_empty() else 1.0) * x.pb)
	var life_max := _curve_max(em.props["particleLife"]) if not em.props["particleLife"].is_empty() else 1.0
	x.life = maxf(0.05, life_max) / pb_min
	_max_life = maxf(_max_life, x.life)
	var rate_max := _curve_max(em.props["spawnRateOverTime"])
	var dist_max := _curve_max(em.props["spawnRateOverDist"])
	# vehicle effects round (11-05): an emitter whose base rates are nil and whose evolutions give the rate (the tyre
	# smoke: wheel_fric_* spawn over distance by "friction", over time by "spin") had a pool of one particle; its
	# pool is sized from the evolved rates' maxima. Emitters with a base rate are unchanged. QC_OLD_PTFX_EVO_RATE=1: off
	if not _old_evo_rate:
		if rate_max <= 0.0:
			rate_max = _evo_curve_max(x, "spawnRateOverTime")
		if dist_max <= 0.0:
			dist_max = _evo_curve_max(x, "spawnRateOverDist")
	var amount := 1
	if em.one_shot:
		amount = maxi(1, ceili(rate_max))
	else:
		x.rate_max = maxf(rate_max * _pb * x.pb, 0.001)
		if dist_max > 0.0:
			x.rate_max += dist_max * 10.0  # up to 10 m/s of effect motion
		amount = clampi(ceili(x.rate_max * x.life), 1, MAX_PER_EMITTER)
	var n := GPUParticles3D.new()
	n.name = p.name
	n.amount = mini(amount, MAX_PER_EMITTER)
	n.lifetime = x.life
	n.one_shot = em.one_shot
	n.explosiveness = 1.0 if em.one_shot else 0.0
	n.local_coords = false
	n.fixed_fps = 0
	n.interpolate = false
	n.emitting = false
	n.draw_order = GPUParticles3D.DRAW_ORDER_VIEW_DEPTH if p.sort != 0 else GPUParticles3D.DRAW_ORDER_INDEX
	n.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var r := 30.0 * maxf(1.0, _zoom * user_scale)
	n.visibility_aabb = AABB(Vector3(-r, -r, -r), Vector3(r, r, r) * 2.0)
	n.draw_pass_1 = PtfxShader.quad()
	x.proc = ShaderMaterial.new()
	PtfxGpu.setup_material(x.proc, p)
	n.process_material = x.proc
	x.mat = PtfxShader.material(p)
	x.mat.set_shader_parameter("align_mode", float(p.align))
	# the effect's events draw in their order (INFERRED: the grenade's smoke events come before its additive
	# fireball, which drew under the smoke when Godot sorted the emitters by distance)
	x.mat.render_priority = clampi(1 + int(ev.index), 1, 100)
	# a per-emitter stamp shared by the process and draw materials (ptfx_shader.gd: no drawing of
	# particle memory this emitter has not processed yet); exact in float up to 2^24
	_stamp_next = _stamp_next % 4000000 + 1
	x.proc.set_shader_parameter("stamp", float(_stamp_next))
	x.mat.set_shader_parameter("stamp", float(_stamp_next))
	n.material_override = x.mat
	if def.pre_update > 0.0 and not em.one_shot:
		n.preprocess = def.pre_update
	x.node = n
	add_child(n)
	_analyse(x)

## What the emitter's frames read of its rule (the evolutions its values follow, its constant curves); _build's tail,
## a function of its own for the synthetic tests (main-thread round 9).
func _analyse(x: _Emitter) -> void:
	var em := x.ev.emitter
	for d in [x.ev.evo, def.evo]:
		for k in d:
			if String(k).begins_with("ptxu_"):
				x.beh_evo = true
			for nm in d[k]:
				if String(k).begins_with("ptxu_") and not x.beh_names.has(String(nm)):
					x.beh_names.append(String(nm))
				if not String(k).begins_with("ptxEffectRule:") and not x.static_names.has(String(nm)):
					x.static_names.append(String(nm))
	x.constant = true
	for c in em.props.values():
		if (c as PtfxCurve).keys > 1:
			x.constant = false
	for d in [em.creation, em.target]:
		if d != null:
			for c in [d.position, d.rotation, d.size_outer, d.size_inner]:
				if (c as PtfxCurve).keys > 1:
					x.constant = false
	# (drive perf round 11-08) what _static_values samples at the ratio: its six props, the domains' curves, and the
	# evolved curves of those (event-level and effect-level)
	x.static_base_const = true
	var full_names: Array = []
	for pr in STATIC_PROPS:
		full_names.append("ptxEmitterRule:m_%sKFP" % pr)
		var pc: PtfxCurve = em.props.get(pr)
		if pc != null and pc.keys > 1:
			x.static_base_const = false
	for dk in [[em.creation, "ptxCreationDomain"], [em.target, "ptxTargetDomain"]]:
		var dd: PtfxLibrary.DomainDef = dk[0]
		for part in ["position", "rotation", "sizeOuter", "sizeInner"]:
			full_names.append("%s:m_%sKFP" % [dk[1], part])
		if dd != null:
			for c in [dd.position, dd.rotation, dd.size_outer, dd.size_inner]:
				if (c as PtfxCurve).keys > 1:
					x.static_base_const = false
	for d in [x.ev.evo, def.evo]:
		for full in full_names:
			var per: Variant = (d as Dictionary).get(full)
			if per is Dictionary:
				for nm in per:
					if (not (per[nm] is PtfxCurve) or (per[nm] as PtfxCurve).keys > 1) and not x.static_multi.has(String(nm)):
						x.static_multi.append(String(nm))

## Main-thread round 9 (11-16, measurement): QC_R9_DIAG=1 times the parts of every instance's frame (follow, camera and
## cull, step; in the step the uniforms and their emitter-level evaluation); PtfxManager adds them as `ptfx.i.*` sections.
static var DIAG := OS.get_environment("QC_R9_DIAG") == "1"
static var diag_us := PackedInt64Array([0, 0, 0, 0, 0, 0])   ## follow, cam+cull, step, uniforms, static eval, instances

func _process(delta: float) -> void:
	if DIAG:
		var t0 := Time.get_ticks_usec()
		_process_inst(delta)
		diag_us[5] += 1
		diag_us[2] += Time.get_ticks_usec() - t0   # (whole; the manager subtracts the parts)
		return
	_process_inst(delta)

func _process_inst(delta: float) -> void:
	if finished:
		return
	var tdf := Time.get_ticks_usec() if DIAG else 0
	if follow != null:
		if not is_instance_valid(follow):
			follow = null
			stop()
		else:
			xform = to_gta_xform(follow.global_transform * follow_offset)
	if DIAG:
		var tn := Time.get_ticks_usec()
		diag_us[0] += tn - tdf
		tdf = tn
	var cam := get_viewport().get_camera_3d() if is_inside_tree() else null
	if cam != null:
		_cull(GODOT.inverse() * cam.global_position)
	if DIAG:
		diag_us[1] += Time.get_ticks_usec() - tdf
	_acc_dt += delta
	_skip += 1
	if _cam_d > FAR_STEP_M and _skip < FAR_STEP_FRAMES and not _was_culled_change():
		return
	# main-thread round 11-10 (FrameBudget): under pressure an effect well behind the view (more than ~105 degrees off the
	# camera's axis, further than UNSEEN_M) advances every UNSEEN_STEP_FRAMES frames with the accumulated time, as the
	# far ones always do. In view, near, or with room in the frame: every frame. QC_OLD_PTFX_BUDGET=1: as before.
	if cam != null and _skip < UNSEEN_STEP_FRAMES and _cam_d > UNSEEN_M and not OLD_BUDGET and not _was_culled_change() 			and FrameBudget.pressed():
		var to: Vector3 = (GODOT * xform.origin) - cam.global_position
		if to.dot(-cam.global_basis.z) < -0.25 * _cam_d:
			unseen_holds += 1
			return
	_skip = 0
	var sdt := minf(_acc_dt, 0.1)
	_acc_dt = 0.0
	var mgr := get_parent() as PtfxManager
	if mgr != null and mgr.batch_open and _deferrable():
		# (main-thread round 9) the step on the manager's thread: queued, the nodes' state it reads taken now
		for e in _em:
			var x: _Emitter = e
			if x.node != null:
				x.m_ratio = x.node.amount_ratio
				x.m_emitting = x.node.emitting
		_dt_q = sdt
		mgr.batch.append(self)
		return
	_step(sdt)

## -- Main-thread round 9 (11-16): the effects' steps beside the main thread ------------------------------------------
## The steps of the effects whose emitters all emit continuously (an exhaust, a smoke, a fire: not a one-shot burst, not
## a weapon's) are queued by their _process and run together on PtfxManager's thread while the frame goes on; the
## uniforms and node writes they make are kept in order (`_ops`) and made on the main thread late in the same frame
## (PtfxManager.join_batch: the PtfxJoin node at priority 998, or first thing in any call into the manager that reads or
## changes an effect). A step reads only the instance's own data (its clock, evolutions, transform, the light the manager
## handed it, the emitters' amount ratio and emitting as the nodes held them when it was queued) and writes nodes only
## through `_ops`: the same arithmetic in the same order, the same values reach the same uniforms and nodes in the same
## frame, before it is drawn. QC_OLD_PTFX_INLINE=1: every step in the instance's _process, as before.
static var OLD_INLINE := OS.get_environment("QC_OLD_PTFX_INLINE") == "1"
var _dt_q := 0.0
var _defer := false          ## the step in progress writes into _ops (the manager's thread)
var _ops: Array = []         ## [kind, target, a, b] in the step's order (OP_*)
var _cont := -1              ## every emitter continuous (1) or not (0); -1: not worked out yet
const OP_PARAM := 0          ## target ShaderMaterial, a uniform, b value
const OP_RATIO := 1          ## target GPUParticles3D, a amount_ratio
const OP_EMIT := 2           ## target GPUParticles3D, a emitting
const OP_POS := 3            ## target GPUParticles3D, a position
const OP_SHOW := 4           ## target GPUParticles3D, a shown (show_emitter)

func _deferrable() -> bool:
	if weapon or OLD_PTFX_SHOW:
		return false
	if _cont < 0:
		_cont = 1
		for e in _em:
			var x: _Emitter = e
			if x.ev.emitter.one_shot:
				_cont = 0
	return _cont == 1

## (the manager's thread, or the main thread when the thread had not started) the queued step, its writes into _ops
func step_deferred() -> void:
	_defer = true
	for e in _em:
		(e as _Emitter).sink = _ops
	_step(_dt_q)
	for e in _em:
		(e as _Emitter).sink = null
	_defer = false

## (main thread) the queued step's writes, in their order
func apply_ops() -> void:
	for op in _ops:
		var t: Object = op[1]
		if not is_instance_valid(t):
			continue
		match int(op[0]):
			OP_PARAM:
				(t as ShaderMaterial).set_shader_parameter(op[2], op[3])
			OP_RATIO:
				(t as GPUParticles3D).amount_ratio = op[2]
			OP_EMIT:
				(t as GPUParticles3D).emitting = op[2]
			OP_POS:
				(t as GPUParticles3D).position = op[2]
			OP_SHOW:
				show_emitter(t as GPUParticles3D, op[2])
	_ops.clear()

var _acc_dt := 0.0
var _skip := 0
static var OLD_BUDGET := OS.get_environment("QC_OLD_PTFX_BUDGET") == "1"
const UNSEEN_M := 6.0
const UNSEEN_STEP_FRAMES := 3
static var unseen_holds := 0   ## (measurement) frames an unseen effect's step was held
var _cam_d := 0.0
var _culled_prev := false

## A cull state change is applied the same frame (hide / show without delay).
func _was_culled_change() -> bool:
	return _culled != _culled_prev

func _cull(cam_gta: Vector3) -> void:
	var c: Dictionary = def.cull
	var d := cam_gta.distance_to(xform.origin)
	_cam_d = d
	if KEYS:
		_cull_kept(d)
		return
	var fd := float(c.get("fadeDist", 0.0))
	var cd := float(c.get("cullDist", 0.0))
	_fade = 1.0
	_culled = false
	if cd > 0.0 and int(c.get("distanceMode", 0)) != 0:
		if d >= cd:
			_culled = true
			_fade = 0.0
		elif fd > 0.0 and fd < cd and d > fd:
			_fade = 1.0 - (d - fd) / (cd - fd)
	var l0 := float(c.get("lodEvoMin", 0.0))
	var l1 := float(c.get("lodEvoMax", 0.0))
	_lod = clampf((d - l0) / (l1 - l0), 0.0, 1.0) if l1 > l0 else 0.0

## Drive perf round (11-08; the city drive's ~20 exhausts): the effect's and its emitters' fixed lookups (the culling
## block's values, the tint / zoom / spawn-rate evolved-curve dictionaries, the lit and soft constants), made by name in
## dictionaries every frame of every effect (each a hash of a 20-40 character key), are read once (_keep) and kept: the
## same values in the same operations. QC_OLD_PTFX_KEYS=1: looked up every frame, as before.
static var KEYS := OS.get_environment("QC_OLD_PTFX_KEYS") != "1"
var _kept := false
var _k_fd := 0.0
var _k_cd := 0.0
var _k_mode := 0
var _k_l0 := 0.0
var _k_l1 := 0.0
var _k_emit_culled := 1
var _k_tint: Variant = null     ## def.evo's colourTintMin per-evolution curves (null: none)
var _k_zoom_has := false
var _k_zoom: Variant = null

func _keep() -> void:
	_kept = true
	var c: Dictionary = def.cull
	_k_fd = float(c.get("fadeDist", 0.0))
	_k_cd = float(c.get("cullDist", 0.0))
	_k_mode = int(c.get("distanceMode", 0))
	_k_l0 = float(c.get("lodEvoMin", 0.0))
	_k_l1 = float(c.get("lodEvoMax", 0.0))
	_k_emit_culled = int(c.get("emitWhenDistanceCulled", 1))
	_k_tint = def.evo.get("ptxEffectRule:m_colourTintMinKFP")
	_k_zoom_has = def.evo.has("ptxEffectRule:m_zoomScalarKFP")
	_k_zoom = def.evo.get("ptxEffectRule:m_zoomScalarKFP")

## _cull with the kept values (the same tests and arithmetic).
func _cull_kept(d: float) -> void:
	if not _kept:
		_keep()
	var fd := _k_fd
	var cd := _k_cd
	_fade = 1.0
	_culled = false
	if cd > 0.0 and _k_mode != 0:
		if d >= cd:
			_culled = true
			_fade = 0.0
		elif fd > 0.0 and fd < cd and d > fd:
			_fade = 1.0 - (d - fd) / (cd - fd)
	var l0 := _k_l0
	var l1 := _k_l1
	_lod = clampf((d - l0) / (l1 - l0), 0.0, 1.0) if l1 > l0 else 0.0

## _evolved_in with the prop's per-evolution curves already looked up (null: none).
static func _evolved_per(per: Variant, base: Vector4, t: float, vals: Dictionary) -> Vector4:
	if per == null:
		return base
	for nm in per:
		var w: float = vals.get(nm, 0.0)
		if w > 0.0:
			base = base.lerp((per[nm] as PtfxCurve).at(t), w)
	return base

## One frame of the effect clock: which emitters emit, at what rate, with which per-spawn values.
func _step(dt: float) -> void:
	if KEYS and not _kept:
		_keep()
	var o := xform.origin
	if _prev_origin != Vector3.INF and dt > 0.0:
		_vel = (o - _prev_origin) / dt
	_prev_origin = o
	var ratio := _t / _dur
	_evo_frame()
	var tk := def.tint_min.at(ratio) if not def.tint_min.is_empty() else Vector4.ONE
	if KEYS and fast:
		if not _kept:
			_keep()
		if not _vals.is_empty():
			tk = _evolved_per(_k_tint, tk, ratio, _vals)
		_zoom_evo = 1.0
		if _has_evo and _k_zoom_has:
			var z0 := def.zoom.at(ratio)
			var z1 := _evolved_per(_k_zoom, z0, ratio, _vals) if not _vals.is_empty() else z0
			_zoom_evo = (z1.x + z1.y) / maxf(z0.x + z0.y, 0.001)
	else:
		tk = _evolved(null, "ptxEffectRule:m_colourTintMinKFP", tk, ratio, _vals)
		_zoom_evo = 1.0
		if _has_evo and def.evo.has("ptxEffectRule:m_zoomScalarKFP"):
			var z0 := def.zoom.at(ratio)
			var z1 := _evolved(null, "ptxEffectRule:m_zoomScalarKFP", z0, ratio, _vals)
			_zoom_evo = (z1.x + z1.y) / maxf(z0.x + z0.y, 0.001)
	if def.tint_max_enable and not def.tint_max.is_empty():
		tk = tk.lerp(def.tint_max.at(ratio), 0.5)
	_tint = Color(tk.x, tk.y, tk.z, tk.w) * colour
	var any_emit := false
	for e in _em:
		var x: _Emitter = e
		if x.node == null:
			continue
		var on := _emit_state(x, ratio)
		any_emit = any_emit or on
		if not _culled:
			if DIAG:
				var tu := Time.get_ticks_usec()
				_uniforms(x, ratio)
				diag_us[3] += Time.get_ticks_usec() - tu
			else:
				_uniforms(x, ratio)
		if OLD_PTFX_SHOW:
			if x.node.visible == _culled:
				x.node.visible = not _culled
		elif x.shown == _culled:
			x.shown = not _culled
			if _defer:
				_ops.append([OP_SHOW, x.node, x.shown, null])
			else:
				show_emitter(x.node, x.shown)
	_culled_prev = _culled
	_t += dt * _pb
	if _t >= _dur:
		# a rule that loops forever runs forever only when started looped (START_PARTICLE_FX_LOOPED_*, a fire, a
		# smoke): started as a one-shot (an explosion's, a hit's) it plays one cycle and ends (until combat round 5 it
		# never ended: effects of the 10-18 grenades and molotovs piled up, a lasting slowdown)
		if (def.loops == -1 and looped) or (def.loops >= 0 and _loop < def.loops):
			_t = fmod(_t, _dur)
			_loop += 1
		else:
			_t = _dur
			_emitting = false
	_quiet = 0.0 if any_emit else _quiet + dt
	if not _emitting and _quiet > _max_life + 0.1:
		finished = true

## Evolution values this frame: the owner's (SET_PARTICLE_FX_LOOPED_EVOLUTION, vehicle speed ...) and
## the distance LOD, each quantised to EVO_STEP (props are re-evaluated only when one of them moves).
func _evo_frame() -> void:
	if KEYS:
		_vals.clear()   # (drive perf round 11-08: refilled in the same order, not a new dictionary a frame; nothing keeps it)
	else:
		_vals = {}
	_ekey = ""
	if not _has_evo:
		return
	for nm in evolutions:
		_vals[nm] = snappedf(clampf(float(evolutions[nm]), 0.0, 1.0), EVO_STEP)
	_vals["lod"] = snappedf(_lod, EVO_STEP)
	if fast:
		return   # (the emitter-level values follow _evo_key of the evolutions they read: _ekey is not used)
	for nm in _vals:
		_ekey += "%s=%s;" % [nm, _vals[nm]]

## Perf round 72 on High (11) (the 10-30 drive: the PtfxManager subtree 2.3 ms a frame on the desktop, 15 traffic cars'
## exhausts, whose speed / throttle evolutions move every frame):
##  * the emitter-level values (domains, life, speed, size ... and the behaviour curve texture) are re-evaluated when
##    the evolutions THEY read move (_Emitter.static_names: every evolved prop of the event and the effect but the
##    effect rule's own, whose zoom is compared on its own), not when any evolution moves (the string _ekey);
##  * the behaviour curve texture is re-baked when the evolutions its ptxu_ props read move (beh_names), and a
##    texture baked for an event at those values is shared (_curve_cache: the same values give the same texture,
##    PtfxGpu.curves is a function of the rule, its evolved curves and these values);
##  * the prop names are formatted once, the QC_FX_NO_SOFT switch read once.
## The same values reach the same uniforms on the same frames. QC_PTFX_FAST=0: as before.
static var fast := OS.get_environment("QC_PTFX_FAST") != "0"
static var _no_soft := OS.get_environment("QC_FX_NO_SOFT") == "1"
static var _emitter_props := {}   ## prop -> "ptxEmitterRule:m_<prop>KFP"
static var _curve_cache := {}     ## EventDef -> {PackedFloat64Array (beh_names' values) -> ImageTexture}
static var _curve_cache_n := 0
const CURVE_CACHE_MAX := 512      ## textures of 33 x 16 RGBAF (8.4 KB): at most ~4 MB, then the cache starts again
static var curve_stats := {"bakes": 0, "hits": 0}

## The values of `names` in this frame's evolutions (as _evolved reads them: absent = 0).
func _evo_key(names: PackedStringArray) -> PackedFloat64Array:
	var k := PackedFloat64Array()
	k.resize(names.size())
	for i in names.size():
		k[i] = float(_vals.get(names[i], 0.0))
	return k

## The behaviour curve texture at this frame's evolutions (baked once per event and values).
func _beh_curves(x: _Emitter, key: PackedFloat64Array) -> ImageTexture:
	var per: Dictionary = _curve_cache.get(x.ev, {})
	var tex: ImageTexture = per.get(key)
	if tex != null:
		curve_stats["hits"] += 1
		return tex
	if _curve_cache_n >= CURVE_CACHE_MAX:
		_curve_cache.clear()
		_curve_cache_n = 0
		per = {}
	tex = PtfxGpu.curves(x.ev.particle, _beh_blend.bind(x, _vals))
	per[key] = tex
	_curve_cache[x.ev] = per
	_curve_cache_n += 1
	curve_stats["bakes"] += 1
	return tex

func _evolved_in(d: Dictionary, full: String, base: Vector4, t: float, vals: Dictionary) -> Vector4:
	var per = d.get(full)
	if per == null:
		return base
	for nm in per:
		var w: float = vals.get(nm, 0.0)
		if w > 0.0:
			base = base.lerp((per[nm] as PtfxCurve).at(t), w)
	return base

## A prop's value with the evolutions applied: from the base value towards each evolved curve (sampled
## at the same t: the evolved keys share the prop's axis) by that evolution's value, event-level
## evolutions first, then the effect's (blend mode 1, 7,530 of 7,534 story props; FORMATS.md).
func _evolved(x: _Emitter, full: String, base: Vector4, t: float, vals: Dictionary) -> Vector4:
	if vals.is_empty():
		return base
	if fast:
		if x != null:
			base = _evolved_in(x.ev.evo, full, base, t, vals)
		return _evolved_in(def.evo, full, base, t, vals)
	for d in ([x.ev.evo, def.evo] if x != null else [def.evo]):
		var per = (d as Dictionary).get(full)
		if per == null:
			continue
		for nm in per:
			var w: float = vals.get(nm, 0.0)
			if w > 0.0:
				base = base.lerp((per[nm] as PtfxCurve).at(t), w)
	return base

func _evo(x: _Emitter, prop: String, base: Vector4, t: float) -> Vector4:
	if fast:
		if _vals.is_empty():
			return base
		var full: String = _emitter_props.get(prop, "")
		if full == "":
			full = "ptxEmitterRule:m_%sKFP" % prop
			_emitter_props[prop] = full
		return _evolved(x, full, base, t, _vals)
	return _evolved(x, "ptxEmitterRule:m_%sKFP" % prop, base, t, _vals)

## Behaviour curves with the evolutions applied (a per-emitter curve texture; ptfx_gpu.gd).
func _beh_blend(c: PtfxCurve, nm: String, t: float, x: _Emitter, vals: Dictionary) -> Vector4:
	return _evolved(x, nm, c.at(t), t, vals)

## (drive perf round 11-08, KEYS) the emitter's spawn-rate curves and their per-evolution curves (event, effect)
func _keep_emitter(x: _Emitter) -> void:
	x.k_ok = true
	var em := x.ev.emitter
	x.k_rt = em.props["spawnRateOverTime"]
	x.k_rd = em.props["spawnRateOverDist"]
	x.k_rt_ev = x.ev.evo.get("ptxEmitterRule:m_spawnRateOverTimeKFP")
	x.k_rt_def = def.evo.get("ptxEmitterRule:m_spawnRateOverTimeKFP")
	x.k_rd_ev = x.ev.evo.get("ptxEmitterRule:m_spawnRateOverDistKFP")
	x.k_rd_def = def.evo.get("ptxEmitterRule:m_spawnRateOverDistKFP")
	var p := x.ev.particle
	x.k_soft = p.technique.ends_with("_soft")
	x.k_softness = maxf(float(p.vars.get("softness", SOFT_DIST)), SOFT_DIST)
	x.k_amb = float(p.vars.get("ambientmult", PtfxShader.DEFAULTS["ambientmult"]))
	x.k_dir = float(p.vars.get("directionalmult", PtfxShader.DEFAULTS["directionalmult"]))
	x.k_sev = []
	x.k_sdef = []
	for full in STATIC_FULL:
		x.k_sev.append(x.ev.evo.get(full))
		x.k_sdef.append(def.evo.get(full))
	x.k_sprops = []
	for pr in STATIC_PROPS:
		x.k_sprops.append(em.props[pr])

func _emit_state(x: _Emitter, ratio: float) -> bool:
	var ev := x.ev
	var em := ev.emitter
	var inside := ratio >= ev.start and (ratio <= ev.end or ev.end <= ev.start)
	var kept := KEYS and fast and _kept
	if kept and not x.k_ok:
		_keep_emitter(x)
	var allowed := _emitting and inside and not (_culled and (_k_emit_culled if kept else int(def.cull.get("emitWhenDistanceCulled", 1))) == 0)
	var er := clampf((ratio - ev.start) / maxf(ev.end - ev.start, 0.0001), 0.0, 1.0)
	var rk: Vector4
	if kept:
		rk = x.k_rt.at(er)
		if not _vals.is_empty():
			rk = _evolved_per(x.k_rt_def, _evolved_per(x.k_rt_ev, rk, er, _vals), er, _vals)
	else:
		rk = _evo(x, "spawnRateOverTime", em.props["spawnRateOverTime"].at(er), er)
	if em.one_shot:
		if allowed and x.fired_loop != _loop:
			x.fired_loop = _loop
			var cnt := lerpf(rk.x, rk.y, _rng.randf())
			if weapon:
				cnt = minf(cnt, WEAPON_BURST_MAX)
			var ni := int(cnt) + (1 if _rng.randf() < cnt - int(cnt) else 0)
			if ni > 0:
				x.node.amount_ratio = clampf(float(ni) / x.node.amount, 0.0, 1.0)
				x.node.restart()
				x.node.emitting = true
				x.active = true
				return true
		return false
	var rate := lerpf(rk.x, rk.y, x.bias) * _pb * x.pb
	var dk: Vector4
	if kept:
		dk = x.k_rd.at(er)
		if not _vals.is_empty():
			dk = _evolved_per(x.k_rd_def, _evolved_per(x.k_rd_ev, dk, er, _vals), er, _vals)
	else:
		dk = _evo(x, "spawnRateOverDist", em.props["spawnRateOverDist"].at(er), er)
	if dk.x > 0.0 or dk.y > 0.0:
		rate += lerpf(dk.x, dk.y, x.bias) * _vel.length()
	var want := allowed and rate > 0.0
	if _defer:
		# (main-thread round 9: the same tests on the values the nodes held when the step was queued)
		if want:
			var ar := clampf(rate / x.rate_max, 0.0, 1.0)
			if absf(ar - x.m_ratio) > 0.02 or (ar == 1.0 and x.m_ratio != 1.0):
				_ops.append([OP_RATIO, x.node, ar, null])
			x.active = true
		if x.m_emitting != want:
			_ops.append([OP_EMIT, x.node, want, null])
		return want
	if want:
		var ar := clampf(rate / x.rate_max, 0.0, 1.0)
		if absf(ar - x.node.amount_ratio) > 0.02 or (ar == 1.0 and x.node.amount_ratio != 1.0):
			x.node.amount_ratio = ar
		x.active = true
	if x.node.emitting != want:
		x.node.emitting = want
	return want

## The per-spawn values at the emitter's current ratio, and the scene's light.
func _uniforms(x: _Emitter, ratio: float) -> void:
	var ev := x.ev
	var em := ev.emitter
	var p := ev.particle
	var er := clampf((ratio - ev.start) / maxf(ev.end - ev.start, 0.0001), 0.0, 1.0)
	var m := x.proc
	var zoom := _zoom * _zoom_evo * user_scale * x.zoom
	x.put(m, "fx_basis", xform.basis)
	x.put(m, "fx_origin", xform.origin)
	x.put(m, "zoom", zoom)
	x.put(m, "ground", ground_z)
	x.put(m, "wind", wind)
	# lit: ambient x the rule's ambientmult, sun x its directionalmult (shader variables of ptfx_sprite),
	# the local lights as they reach the effect (ptfx_shader.gd)
	# soft cut: soft rules fade over SOFT_DIST above the effect's own base plane (its origin, or the
	# ground under it when that is higher), where the game fades them against the depth buffer
	var kept := x.k_ok and KEYS and fast
	if (x.k_soft if kept else p.technique.ends_with("_soft")) and not (_no_soft if fast else OS.get_environment("QC_FX_NO_SOFT") == "1"):
		if weapon:
			# a weapon effect is held in the air: the scene behind it is the ground, and the fade runs over the
			# rule's own softness (the muzzle glows: 5 m)
			x.put(x.mat, "soft_y", ground_z)
			x.put(x.mat, "soft_dist", x.k_softness if kept else maxf(float(p.vars.get("softness", SOFT_DIST)), SOFT_DIST))
		else:
			x.put(x.mat, "soft_y", maxf(ground_z, xform.origin.z - 0.05))
			x.put(x.mat, "soft_dist", SOFT_DIST)
	if p.lit:
		x.put(x.mat, "amb_col", light_scale * (x.k_amb if kept else float(p.vars.get("ambientmult", PtfxShader.DEFAULTS["ambientmult"]))))
		x.put(x.mat, "sun_col", sun_scale * (x.k_dir if kept else float(p.vars.get("directionalmult", PtfxShader.DEFAULTS["directionalmult"]))))
		x.put(x.mat, "sun_dir", sun_dir)
		x.put(x.mat, "l_n", light_n)
		if light_n > 0:
			x.put(x.mat, "l_pos", light_pos)
			x.put(x.mat, "l_col", light_col)
			x.put(x.mat, "l_dir", light_dir)
	x.put(x.mat, "unlit_col", Vector3.ONE * unlit_scale)
	var tint: Color = _tint * (ev.tint[0] as Color)
	x.put(m, "tint", Vector4(tint.r, tint.g, tint.b, tint.a * _fade))
	if _defer:
		_ops.append([OP_POS, x.node, GODOT * xform.origin, null])
	else:
		x.node.position = GODOT * xform.origin  # the instance node stays at the origin
	# emitter-level values: only re-evaluated while one of their curves varies (or the LOD evolution moves)
	if fast:
		var skey := _evo_key(x.static_names)
		if x.static_ok and x.static_zoom == zoom and x.static_evo is PackedFloat64Array and x.static_evo == skey:
			static_stats[0] += 1
			return
		static_stats[1] += 1
		var tse := Time.get_ticks_usec() if DIAG else 0
		x.static_ok = x.constant or (not OLD_PTFX_HOLD and x.static_base_const and _unweighted(x.static_multi))
		x.static_zoom = zoom
		if x.beh_evo:
			var bkey := _evo_key(x.beh_names)
			if not (x.beh_key is PackedFloat64Array and x.beh_key == bkey):
				x.beh_key = bkey
				x.put(x.proc, "curves", _beh_curves(x, bkey))
		x.static_evo = skey
		if kept and not OLD_STATIC_KEPT:
			_static_kept(x, m, em, er, zoom)
		else:
			_static_values(x, m, em, er, zoom)
		if DIAG:
			diag_us[4] += Time.get_ticks_usec() - tse
		return
	if x.static_ok and x.static_zoom == zoom and x.static_evo is String and x.static_evo == _ekey:
		return
	x.static_ok = x.constant
	x.static_zoom = zoom
	if x.beh_evo and not (x.static_evo is String and x.static_evo == _ekey):
		# evolutions move this rule's behaviours: a curve texture of its own at these values
		x.put(x.proc, "curves", PtfxGpu.curves(p, _beh_blend.bind(x, _vals)))
	x.static_evo = _ekey
	_static_values(x, m, em, er, zoom)

## The emitter-level values (domains, life, speed, size, acceleration, dampening, playback) at the emitter's ratio.
func _static_values(x: _Emitter, m: ShaderMaterial, em: PtfxLibrary.EmitterDef, er: float, zoom: float) -> void:
	_domain(x, m, "cre", em.creation, er, "ptxCreationDomain")
	_domain(x, m, "tgt", em.target, er, "ptxTargetDomain")
	var lc: PtfxCurve = em.props["particleLife"]
	var lk := _evo(x, "particleLife", lc.at(er), er) if not lc.is_empty() else Vector4(1, 1, 0, 0)
	x.put(m, "life_range", Vector2(lk.x, lk.y))
	var sc: PtfxCurve = em.props["speedScalar"]
	var sk := _evo(x, "speedScalar", sc.at(er), er) if not sc.is_empty() else Vector4(1, 1, 0, 0)
	x.put(m, "speed_range", Vector2(sk.x, sk.y))
	var zc: PtfxCurve = em.props["sizeScalar"]
	var zk := _evo(x, "sizeScalar", zc.at(er), er) if not zc.is_empty() else Vector4(100, 100, 0, 0)
	x.put(m, "size_scale", Vector2(zk.x, zk.y) / 100.0 * zoom)
	var ac: PtfxCurve = em.props["accnScalar"]
	var ak := _evo(x, "accnScalar", ac.at(er), er) if not ac.is_empty() else Vector4(100, 100, 100, 0)
	x.put(m, "accn_scale", Vector3(ak.x, ak.y, ak.z) / 100.0)
	var dc: PtfxCurve = em.props["dampeningScalar"]
	var dk := _evo(x, "dampeningScalar", dc.at(er), er) if not dc.is_empty() else Vector4(100, 100, 100, 0)
	x.put(m, "damp_scale", Vector3(dk.x, dk.y, dk.z) / 100.0)
	var pc: PtfxCurve = em.props["playbackRateScalar"]
	var pk := _evo(x, "playbackRateScalar", pc.at(er), er) if not pc.is_empty() else Vector4.ONE
	x.put(m, "pb", pk.x * x.pb)

## (drive perf round 11-08, KEYS) _static_values with the emitter's kept curves and per-evolution curves (_keep_emitter:
## STATIC_FULL's order) and constant uniform names: the same values put in the same order.
## Main-thread round 9 (11-16): written in that round but never called (the evaluation formatted eight prop names and
## looked up the per-evolution curves by name at every re-evaluation, ~40 % of an exhaust's frames on the freeway); now
## the fast path's evaluation for an emitter whose lookups are kept (_keep_emitter). QC_OLD_PTFX_STATIC=1: by name.
static var OLD_STATIC_KEPT := OS.get_environment("QC_OLD_PTFX_STATIC") == "1"
const CRE_U := ["cre_kind", "cre_pos", "cre_rot", "cre_outer", "cre_inner"]
const TGT_U := ["tgt_kind", "tgt_pos", "tgt_rot", "tgt_outer", "tgt_inner"]
const STATIC_FULL := ["ptxCreationDomain:m_positionKFP", "ptxCreationDomain:m_rotationKFP", "ptxCreationDomain:m_sizeOuterKFP",
	"ptxCreationDomain:m_sizeInnerKFP", "ptxTargetDomain:m_positionKFP", "ptxTargetDomain:m_rotationKFP",
	"ptxTargetDomain:m_sizeOuterKFP", "ptxTargetDomain:m_sizeInnerKFP", "ptxEmitterRule:m_particleLifeKFP",
	"ptxEmitterRule:m_speedScalarKFP", "ptxEmitterRule:m_sizeScalarKFP", "ptxEmitterRule:m_accnScalarKFP",
	"ptxEmitterRule:m_dampeningScalarKFP", "ptxEmitterRule:m_playbackRateScalarKFP"]

## _evolved(x, STATIC_FULL[i], base, t, _vals) with the kept curves.
func _evp(x: _Emitter, i: int, base: Vector4, t: float) -> Vector4:
	if _vals.is_empty():
		return base
	return _evolved_per(x.k_sdef[i], _evolved_per(x.k_sev[i], base, t, _vals), t, _vals)

func _domain_kept(x: _Emitter, m: ShaderMaterial, u: Array, d: PtfxLibrary.DomainDef, er: float, i0: int) -> void:
	if d == null:
		x.put(m, u[0], Vector4(-1, 0, 0, 0))
		return
	x.put(m, u[0], Vector4(DOMAIN_KIND.get(d.kind, 1.0), 1.0 if d.world_space else 0.0,
		1.0 if d.point_relative else 0.0, 0.0))
	var pk := _evp(x, i0, d.position.at(er), er)
	x.put(m, u[1], Vector3(pk.x, pk.y, pk.z))
	var rk := _evp(x, i0 + 1, d.rotation.at(er), er)
	x.put(m, u[2], Basis.from_euler(Vector3(deg_to_rad(rk.x), deg_to_rad(rk.y), deg_to_rad(rk.z)), EULER_ORDER_XYZ))
	var so := _evp(x, i0 + 2, d.size_outer.at(er), er)
	var si := _evp(x, i0 + 3, d.size_inner.at(er), er)
	x.put(m, u[3], Vector3(so.x, so.y, so.z))
	x.put(m, u[4], Vector3(si.x, si.y, si.z))

func _static_kept(x: _Emitter, m: ShaderMaterial, em: PtfxLibrary.EmitterDef, er: float, zoom: float) -> void:
	_domain_kept(x, m, CRE_U, em.creation, er, 0)
	_domain_kept(x, m, TGT_U, em.target, er, 4)
	var pc: Array = x.k_sprops
	var lc: PtfxCurve = pc[0]
	var lk := _evp(x, 8, lc.at(er), er) if not lc.is_empty() else Vector4(1, 1, 0, 0)
	x.put(m, "life_range", Vector2(lk.x, lk.y))
	var sc: PtfxCurve = pc[1]
	var sk := _evp(x, 9, sc.at(er), er) if not sc.is_empty() else Vector4(1, 1, 0, 0)
	x.put(m, "speed_range", Vector2(sk.x, sk.y))
	var zc: PtfxCurve = pc[2]
	var zk := _evp(x, 10, zc.at(er), er) if not zc.is_empty() else Vector4(100, 100, 0, 0)
	x.put(m, "size_scale", Vector2(zk.x, zk.y) / 100.0 * zoom)
	var ac: PtfxCurve = pc[3]
	var ak := _evp(x, 11, ac.at(er), er) if not ac.is_empty() else Vector4(100, 100, 100, 0)
	x.put(m, "accn_scale", Vector3(ak.x, ak.y, ak.z) / 100.0)
	var dc: PtfxCurve = pc[4]
	var dk := _evp(x, 12, dc.at(er), er) if not dc.is_empty() else Vector4(100, 100, 100, 0)
	x.put(m, "damp_scale", Vector3(dk.x, dk.y, dk.z) / 100.0)
	var bc: PtfxCurve = pc[5]
	var bk := _evp(x, 13, bc.at(er), er) if not bc.is_empty() else Vector4.ONE
	x.put(m, "pb", bk.x * x.pb)

func _domain(x: _Emitter, m: ShaderMaterial, pre: String, d: PtfxLibrary.DomainDef, er: float, owner: String) -> void:
	if d == null:
		x.put(m, pre + "_kind", Vector4(-1, 0, 0, 0))
		return
	x.put(m, pre + "_kind", Vector4(DOMAIN_KIND.get(d.kind, 1.0), 1.0 if d.world_space else 0.0,
		1.0 if d.point_relative else 0.0, 0.0))
	var pk := _evolved(x, owner + ":m_positionKFP", d.position.at(er), er, _vals)
	x.put(m, pre + "_pos", Vector3(pk.x, pk.y, pk.z))
	var rk := _evolved(x, owner + ":m_rotationKFP", d.rotation.at(er), er, _vals)
	x.put(m, pre + "_rot", Basis.from_euler(Vector3(deg_to_rad(rk.x), deg_to_rad(rk.y), deg_to_rad(rk.z)), EULER_ORDER_XYZ))
	var so := _evolved(x, owner + ":m_sizeOuterKFP", d.size_outer.at(er), er, _vals)
	var si := _evolved(x, owner + ":m_sizeInnerKFP", d.size_inner.at(er), er, _vals)
	x.put(m, pre + "_outer", Vector3(so.x, so.y, so.z))
	x.put(m, pre + "_inner", Vector3(si.x, si.y, si.z))
