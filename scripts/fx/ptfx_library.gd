class_name PtfxLibrary
extends RefCounted
## The game's particle assets as the runtime uses them (gamedata/ptfx, converter/gta5/ptfx_export.py):
## per-effect bundles (an effect rule with its emitter and particle rules), the particle textures,
## the texture-sheet grids (ptxclipregions.dat) and the ambient entity-effect table (entityfx.dat).
##
## Keyframe props are compiled into PtfxCurve (a 33-sample table over the key's 0..1 axis, or a
## constant), so the per-particle evaluation is two reads and a lerp. Everything is cached:
## an effect is parsed once per session, a texture loaded once.

const ROOT := "res://gamedata/ptfx"
const BLEND_NORMAL := 0
const BLEND_ADD := 1

static var _index: Dictionary = {}
static var _effects: Dictionary = {}   ## "list|effect" -> EffectDef (or null when missing)
static var _textures: Dictionary = {}  ## name -> Texture2D (or null)

## Effects compiled so far (the `[mem] objects` line).
static func effects_count() -> int:
	return _effects.size()

static func exists() -> bool:
	return FileAccess.file_exists(ROOT + "/index.json")

static func index() -> Dictionary:
	if _index.is_empty() and exists():
		var d = JSON.parse_string(FileAccess.get_file_as_string(ROOT + "/index.json"))
		_index = d if d is Dictionary else {"lists": {}}
	return _index

static func has_list(list_name: String) -> bool:
	return index().get("lists", {}).has(list_name.to_lower())

## The dictionary that defines an effect: the requested one, else core (the game resolves shared
## effects there), else any dictionary that has it.
## Cached per (prefer, effect): the scan lowers every effect name of a list (964 in core) and ran on every start,
## several per shot (combat round 5).
static var _found: Dictionary = {}
static func find_list(effect: String, prefer := "") -> String:
	var key := prefer + "|" + effect
	_lock.lock()
	var hit: Variant = _found.get(key)
	_lock.unlock()
	if hit != null:
		return hit
	var out := _find_list(effect, prefer)
	if not _index.is_empty():
		_lock.lock()
		_found[key] = out
		_lock.unlock()
	return out

static func _find_list(effect: String, prefer := "") -> String:
	var lists: Dictionary = index().get("lists", {})
	var e := effect.to_lower()
	for l in [prefer.to_lower(), "core"]:
		if l != "" and lists.has(l) and _has_effect(lists[l], e):
			return l
	for l in lists:
		if _has_effect(lists[l], e):
			return l
	return ""

static func _has_effect(l: Dictionary, e: String) -> bool:
	for n in l.get("effects", []):
		if String(n).to_lower() == e:
			return true
	return false

static func grid(texture: String) -> Array:
	return index().get("grids", {}).get(texture.to_lower(), [1, 1, []])

static func ambient_tag(tag: String) -> Dictionary:
	return index().get("entityfx", {}).get(tag.to_upper(), {})

## A compiled effect (null when the dictionary or effect is not exported).
static func effect(list_name: String, effect_name: String) -> EffectDef:
	var l := list_name.to_lower()
	var e := effect_name.to_lower()
	var key := l + "|" + e
	_lock.lock()
	var have := _effects.has(key)
	var cached: EffectDef = _effects.get(key)
	_lock.unlock()
	if have:
		return cached
	var p := "%s/%s/%s.json" % [ROOT, l, e]
	var def: EffectDef = null
	if FileAccess.file_exists(p):
		var b = JSON.parse_string(FileAccess.get_file_as_string(p))
		if b is Dictionary:
			def = _compile(b, effect_name, l)
	_lock.lock()
	if _effects.has(key):
		def = _effects[key]   # (the warm-up worker got there first: one instance)
	else:
		_effects[key] = def
	_lock.unlock()
	return def

static func texture(name: String) -> Texture2D:
	var n := name.to_lower()
	_lock.lock()
	var have := _textures.has(n)
	var cached: Texture2D = _textures.get(n)
	_lock.unlock()
	if have:
		return cached
	# stability round 12: a texture the warm-up worker is loading right now is waited for (a few ms), not loaded a
	# second time on the main thread
	_lock.lock()
	var busy := _tex_busy.has(n)
	if not busy:
		_tex_busy[n] = true
	_lock.unlock()
	if busy:
		var t0 := Time.get_ticks_usec()
		while true:
			_lock.lock()
			var done := _textures.has(n)
			cached = _textures.get(n)
			_lock.unlock()
			if done or Time.get_ticks_usec() - t0 > 5000000:
				break
			OS.delay_usec(250)
		FrameProbe.add("wait.ptfx_tex", Time.get_ticks_usec() - t0)
		return cached
	var t1 := Time.get_ticks_usec()
	var tex: Texture2D = _load_texture(n)
	FrameProbe.add("ptfx.tex_load", Time.get_ticks_usec() - t1)
	_lock.lock()
	if _textures.has(n):
		tex = _textures[n]
	else:
		_textures[n] = tex
	_tex_busy.erase(n)
	_lock.unlock()
	return tex

static var _tex_busy: Dictionary = {}   ## names being loaded (by the worker or the main thread)
## QC_PTFX_OLD=1: the textures decoded from the raw PNGs and no world warm-up (the behaviour before stability round 12,
## for before / after runs)
static var _raw_only := OS.get_environment("QC_PTFX_OLD") == "1"

## The particle texture: the imported resource when the pack has one (VRAM-compressed ETC2 / ASTC on the headset,
## S3TC on the desktop, mipmaps made at import: nothing to decode at run time), else the raw PNG decoded here
## (packs made with pack_dir.gd --raw before stability round 12: a 2048 px sheet decoded and its mipmaps built on
## the CPU, hundreds of ms on the headset, and uploaded uncompressed).
static func _load_texture(n: String) -> Texture2D:
	if n == "" or n == "(null)":
		return null
	var p := "%s/tex/%s.png" % [ROOT, n]
	if not _raw_only and ResourceLoader.exists(p) and _imported_ok(p):
		# (the warm-up runs on a pool task: a load there keeps its load token for the session, memory round 11-02)
		var r := LoaderWatch.load_off_pool(p, "Texture2D")
		if r is Texture2D:
			return r
	if FileAccess.file_exists(p):
		var img := Image.load_from_file(p)
		if img != null and not img.is_empty():
			img.generate_mipmaps()
			return ImageTexture.create_from_image(img)
	return null

## An import with mipmaps (converter/gta5/ptfx_export.py writes VRAM + mipmaps imports): an older desktop import
## (lossless, no mipmaps) keeps the raw path, which builds them. On an exported pack the .import is the remap only.
static func _imported_ok(p: String) -> bool:
	if not FileAccess.file_exists(p + ".import"):
		return true   # (an exported pack: the remap is resolved by the loader)
	var txt := FileAccess.get_file_as_string(p + ".import")
	return "mipmaps/generate=true" in txt or not ("mipmaps/generate" in txt)

## Combat round 5: the effects' caches are shared with warm(), which compiles effects and decodes their textures on
## a worker (the first shot's flash / case / impact effects parsed their JSON and decoded their PNGs on the main
## thread: 10s-100s of ms on the headset).
static var _lock := Mutex.new()
static var _warm_q: Array = []        ## [list, effect] for the worker
static var _warm_task := -1

## Compiles the effects (and the ones they spawn) and loads their particle textures on a worker thread, ahead of
## their first start. Effects already compiled are skipped.
static func warm(list_name: String, names: Array) -> void:
	if not exists():
		return
	index()   # (parsed here: the worker only reads it)
	_lock.lock()
	for n in names:
		var nm := str(n)
		if nm == "":
			continue
		var lst := list_name if list_name != "" else ""
		if not _effects.has(lst.to_lower() + "|" + nm.to_lower()):
			_warm_q.append([lst, nm])
	var start := not _warm_q.is_empty() and (_warm_task < 0 or WorkerThreadPool.is_task_completed(_warm_task))
	_lock.unlock()
	if start:
		if _warm_task >= 0:
			FrameProbe.wait_task(_warm_task, "ptfx_library")   # (complete: no wait)
		# low priority (stability round 12): a long high-priority task holds a worker the physics server's island
		# solve (a high-priority group task) waits for; with the pool full the physics step stalled for seconds
		_warm_task = LoaderWatch.add_task(_warm_worker, false, "ptfx warm")

## The effects a drive and a fight start without warning, warmed when the world is in (stability round 12: the
## 10-20 session's 12 s frame after a crash and gunfire, an emperor's petrol-tank fire and explosion decoding their
## sheets on the main thread): every vehicle effect of vfxvehicleinfo (smoke, leaks, tank and wreck fires, tyre
## bursts), the vehicle explosions, the fires they start.
static var _world_warmed := false
static func warm_world() -> void:
	if _world_warmed or not exists() or _raw_only:
		return
	_world_warmed = true
	warm("", warm_names())

## The world's effects warm_world() prepares: the vehicles' (vehicle_fx.json), the explosions', the fires' (the
## frontload round's warm pass draws them once too).
static func warm_names() -> Array:
	var names := {}
	var vf := "res://gamedata/ptfx/vehicle_fx.json"
	if FileAccess.file_exists(vf):
		var d = JSON.parse_string(FileAccess.get_file_as_string(vf))
		if d is Dictionary:
			for info in (d.get("infos", {}) as Dictionary).values():
				if info is Dictionary:
					for k in info:
						if String(k).ends_with("PtFxName") and str(info[k]) != "":
							names[str(info[k])] = true
	for tag in ["EXP_TAG_CAR", "EXP_TAG_BIKE", "EXP_TAG_BOAT", "EXP_TAG_PLANE", "EXP_TAG_HELI", "EXP_TAG_TRUCK",
			"EXP_TAG_GRENADE", "EXP_TAG_PETROL_PUMP", "EXP_TAG_ROCKET"]:
		var vfx: Dictionary = WeaponData.explosion(tag).get("vfx", {})
		for n in vfx.get("fx", []) + vfx.get("air", []):
			names[str(n)] = true
	for n in CombatFire.EFFECTS:
		names[str(n)] = true
	return names.keys()

static func _warm_worker() -> void:
	while true:
		_lock.lock()
		if _warm_q.is_empty():
			_lock.unlock()
			return
		var it: Array = _warm_q.pop_front()
		_lock.unlock()
		var lst := str(it[0])
		if lst == "":
			lst = find_list(str(it[1]), "core")
		if lst == "":
			continue
		var d := effect(lst, str(it[1]))
		if d != null:
			_warm_textures(d, 0)

static func _warm_textures(d: EffectDef, depth: int) -> void:
	for ev in d.events:
		var x := ev as EventDef
		if x.particle != null and x.particle.texture != "":
			texture(x.particle.texture)
	if depth < 2:
		for k in d.spawned:
			if d.spawned[k] != null:
				_warm_textures(d.spawned[k], depth + 1)

# -- compiled structures ------------------------------------------------------------------------------

class EffectDef:
	var name := ""
	var list := ""
	var loops := 0
	var duration := Vector2(1, 1)
	var playback := Vector2(1, 1)
	var pre_update := 0.0
	var random_offset := Vector3.ZERO
	var cull: Dictionary = {}
	var zoom: PtfxCurve          ## % (x min, y max)
	var tint_min: PtfxCurve      ## rgba
	var tint_max: PtfxCurve
	var tint_max_enable := false
	var evo: Dictionary = {}     ## evolved prop (full name) -> {evolution name (lower): PtfxCurve}
	var events: Array = []       ## [EventDef]
	var spawned: Dictionary = {} ## effect name -> EffectDef (particles' spawn-at-ratio / on-collision effects)

class EventDef:
	var index := 0                ## the event's place in the effect (draw order)
	var start := 0.0
	var end := 1.0
	var playback := Vector2(1, 1)
	var zoom := Vector2(1, 1)
	var tint := [Color.WHITE, Color.WHITE]
	var emitter: EmitterDef
	var particle: ParticleDef
	var evo: Dictionary = {}      ## evolved prop (full name) -> {evolution name (lower): PtfxCurve}

class DomainDef:
	var kind := "box"             ## box | sphere | cylinder | attractor
	var world_space := false
	var point_relative := false
	var position: PtfxCurve
	var rotation: PtfxCurve       ## degrees (x, y, z)
	var size_outer: PtfxCurve
	var size_inner: PtfxCurve

class EmitterDef:
	var name := ""
	var one_shot := false
	var creation: DomainDef
	var target: DomainDef
	var props: Dictionary = {}    ## spawnRateOverTime, particleLife, ... -> PtfxCurve

class ParticleDef:
	var name := ""
	var blend := BLEND_NORMAL
	var lit := true
	var texture := ""
	var technique := ""
	var rgb_technique := false
	var frames := Vector2i(0, 0)
	var grid := Vector2i(1, 1)
	var sort := 0
	var vars: Dictionary = {}     ## shader var name -> float (first key / x)
	## keyframed shader vars (type 7) as curves over the particle's life: superalpha among them (the muzzle
	## glow's 0.59 -> 0.013 over its first 10 % of life)
	var var_curves: Dictionary = {}
	var b: Dictionary = {}        ## behaviour kind -> {"params": {}, curves...}
	var spawn_at_ratio: Dictionary = {}
	var spawn_on_collision: Dictionary = {}
	var draw_kind := "sprite"     ## sprite | trail | model | none
	var unsupported: PackedStringArray = []
	# resolved behaviours (null curve = behaviour absent): the per-frame loop reads these only
	var acc_min: PtfxCurve
	var acc_max: PtfxCurve
	var acc_space := 0
	var d_min: PtfxCurve
	var d_max: PtfxCurve
	var d_space := 0
	var wind_inf: PtfxCurve
	var n_min: PtfxCurve
	var n_max: PtfxCurve
	var collide := false
	var bounce: PtfxCurve
	var kill := 0
	var rest := 0.0
	var a0_min: PtfxCurve
	var a0_max: PtfxCurve
	var r_min: PtfxCurve
	var r_max: PtfxCurve
	var accumulate := true
	var w_min: PtfxCurve
	var w_max: PtfxCurve
	var tblr: PtfxCurve        ## Size: top / bottom / left / right extent scalars (x y z w)
	var tblr_vel: PtfxCurve    ## Size: the same, stretched by speed
	var proportional := true
	var c_min: PtfxCurve
	var c_max: PtfxCurve
	var c_max_on := false
	var c_prop := true
	var emissive: PtfxCurve
	var animate := false
	var an_rate: PtfxCurve
	var last_frame := 0.0
	var scaled := false
	var loop_mode := 0
	var blend_frames := false
	var align := 0
	var flip_u := 0.0
	var flip_v := 0.0
	var super_alpha := 1.0

	func curve(kind: String, n: String) -> PtfxCurve:
		var e: Dictionary = b.get(kind, {})
		var c = e.get(n)
		return c if c is PtfxCurve and not (c as PtfxCurve).is_empty() else null

	func param(kind: String, n: String, d: float) -> float:
		return float(b.get(kind, {}).get("params", {}).get(n, d))

	func resolve() -> void:
		acc_min = curve("Acceleration", "xyzMin")
		acc_max = curve("Acceleration", "xyzMax")
		acc_space = int(param("Acceleration", "referenceSpace", 0))
		d_min = curve("Dampening", "xyzMin")
		d_max = curve("Dampening", "xyzMax")
		d_space = int(param("Dampening", "referenceSpace", 0))
		wind_inf = curve("Wind", "influence")
		n_min = curve("Noise", "velNoiseMin")
		n_max = curve("Noise", "velNoiseMax")
		collide = b.has("Collision")
		bounce = curve("Collision", "bounciness")
		kill = int(param("Collision", "killChance", 0))
		rest = param("Collision", "restSpeed", 0.0)
		a0_min = curve("Rotation", "initialAngleMin")
		a0_max = curve("Rotation", "initialAngleMax")
		r_min = curve("Rotation", "angleMin")
		r_max = curve("Rotation", "angleMax")
		accumulate = int(param("Rotation", "accumulateAngle", 1)) != 0
		w_min = curve("Size", "whdMin")
		w_max = curve("Size", "whdMax")
		tblr = curve("Size", "tblrScalar")
		tblr_vel = curve("Size", "tblrVelScalar")
		proportional = int(param("Size", "isProportional", 1)) != 0
		c_min = curve("Colour", "rgbaMin")
		c_max = curve("Colour", "rgbaMax")
		c_max_on = int(param("Colour", "rgbaMaxEnable", 0)) != 0 and c_max != null
		c_prop = int(param("Colour", "rgbaProportional", 1)) != 0
		emissive = curve("Colour", "emissiveIntensity")
		animate = b.has("AnimateTexture")
		an_rate = curve("AnimateTexture", "animRate")
		last_frame = param("AnimateTexture", "lastFrameId", float(frames.y))
		scaled = int(param("AnimateTexture", "isScaledOverParticleLife", 0)) != 0
		loop_mode = int(param("AnimateTexture", "loopMode", 0))
		blend_frames = int(param("AnimateTexture", "doFrameBlending", 0)) != 0
		align = int(param("Sprite", "alignmentMode", 0))
		flip_u = param("Sprite", "flipChanceU", 0.0)
		flip_v = param("Sprite", "flipChanceV", 0.0)
		super_alpha = float(vars.get("superalpha", 2.0))  # ptfx_sprite.fxc default (FX round 5)
		if acc_max == null: acc_max = acc_min
		if d_max == null: d_max = d_min
		if n_max == null: n_max = n_min
		if a0_max == null: a0_max = a0_min
		if r_max == null: r_max = r_min
		if w_max == null: w_max = w_min

static func _curve(kfps: Dictionary, name: String) -> PtfxCurve:
	var k = kfps.get(name)
	return PtfxCurve.from_keys(k["keys"] if k is Dictionary else [], int(k.get("rnd", 0)) if k is Dictionary else 0)

static func _domain(d) -> DomainDef:
	if not d is Dictionary:
		return null
	var o := DomainDef.new()
	o.kind = String(d.get("type", "box"))
	o.world_space = int(d.get("worldSpace", 0)) != 0
	o.point_relative = int(d.get("pointRelative", 0)) != 0
	var k: Dictionary = d.get("kfps", {})
	o.position = _curve(k, "position")
	o.rotation = _curve(k, "rotation")
	o.size_outer = _curve(k, "sizeOuter")
	o.size_inner = _curve(k, "sizeInner")
	return o

## An evolution list (effect- or event-level): for every evolved keyframe prop, its curve per evolution
## (names lower case; "lod" = the distance LOD evolution). The evolved curves share the base prop's axis
## (particle life, event window ...); every prop in the story data blends linearly (blend mode 1; 4 of
## 7,534 use 0, treated the same) from the base curve to the evolved one by the evolution's value.
static func _evo(ev) -> Dictionary:
	var out := {}
	if not ev is Dictionary:
		return out
	var names: Array = ev.get("names", [])
	for p in ev.get("props", []):
		var nm := String(p.get("name", ""))
		var per := {}
		for f in p.get("frames", []):
			var eid := int(f[0])
			if eid < 0 or eid >= names.size() or (f[2] as Array).is_empty():
				continue
			per[String(names[eid]).to_lower()] = PtfxCurve.from_keys(f[2], 0)
		if not per.is_empty():
			out[nm] = per
	return out

static func _compile(b: Dictionary, effect_name: String, list_name: String, depth := 0) -> EffectDef:
	var effects: Dictionary = b.get("effects", {})
	var ed = effects.get(effect_name)
	if ed == null:
		for k in effects:
			if String(k).to_lower() == effect_name.to_lower():
				ed = effects[k]
				effect_name = k
	if not ed is Dictionary:
		return null
	var e := EffectDef.new()
	e.name = effect_name
	e.list = list_name
	e.loops = int(ed.get("loops", 0))
	e.duration = _v2(ed.get("duration", [1, 1]))
	e.playback = _v2(ed.get("playback", [1, 1]))
	e.pre_update = float(ed.get("preUpdate", 0.0))
	var ro: Array = ed.get("randomOffset", [0, 0, 0])
	e.random_offset = Vector3(float(ro[0]), float(ro[1]), float(ro[2]))
	e.cull = ed.get("culling", {})
	var k: Dictionary = ed.get("kfps", {})
	e.zoom = _curve(k, "zoomScalar")
	if e.zoom.is_empty():
		e.zoom = PtfxCurve.constant(Vector4(100, 100, 0, 0))
	e.tint_min = _curve(k, "colourTintMin")
	e.tint_max = _curve(k, "colourTintMax")
	e.tint_max_enable = int(ed.get("tintMaxEnable", 0)) != 0
	e.evo = _evo(ed.get("evolutions"))
	for ev in ed.get("events", []):
		var em = b.get("emitters", {}).get(ev.get("emitter", ""))
		var pr = b.get("particles", {}).get(ev.get("particle", ""))
		if not em is Dictionary or not pr is Dictionary:
			continue
		var x := EventDef.new()
		x.index = int(ev.get("index", e.events.size()))
		x.start = float(ev.get("start", 0.0))
		x.end = float(ev.get("end", 1.0))
		x.playback = _v2(ev.get("playback", [1, 1]))
		x.zoom = _v2(ev.get("zoom", [1, 1]))
		var t: Array = ev.get("tint", [0xFFFFFFFF, 0xFFFFFFFF])
		x.tint = [_argb(int(t[0])), _argb(int(t[1]))]
		x.emitter = _emitter(String(ev["emitter"]), em)
		x.particle = _particle(String(ev["particle"]), pr)
		x.evo = _evo(ev.get("evolutions"))
		e.events.append(x)
		if depth < 2:
			for key in ["spawnAtRatio", "spawnOnCollision"]:
				var s = pr.get(key)
				if s is Dictionary and not e.spawned.has(s["effect"]):
					e.spawned[s["effect"]] = _compile(b, String(s["effect"]), list_name, depth + 1)
	return e

static func _emitter(name: String, em: Dictionary) -> EmitterDef:
	var o := EmitterDef.new()
	o.name = name
	o.one_shot = int(em.get("oneShot", 0)) != 0
	var doms: Dictionary = em.get("domains", {})
	o.creation = _domain(doms.get("creation"))
	o.target = _domain(doms.get("target"))
	var k: Dictionary = em.get("kfps", {})
	for n in ["spawnRateOverTime", "spawnRateOverDist", "particleLife", "playbackRateScalar", "speedScalar",
			"sizeScalar", "accnScalar", "dampeningScalar", "matrixWeightScalar", "inheritVelocity"]:
		o.props[n] = _curve(k, n)
	return o

static func _particle(name: String, pr: Dictionary) -> ParticleDef:
	var o := ParticleDef.new()
	o.name = name
	o.blend = int(pr.get("blend", 0))
	o.lit = int(pr.get("lit", 1)) != 0
	o.technique = String(pr.get("technique", ""))
	o.rgb_technique = o.technique.begins_with("RGB_") or o.technique == "RGB"
	var f: Array = pr.get("texFrames", [0, 0])
	o.frames = Vector2i(int(f[0]), int(f[1]))
	o.sort = int(pr.get("sort", 0))
	for v in pr.get("vars", []):
		var vn := String(v.get("name", ""))
		if int(v.get("type", 0)) == 6:
			if String(v.get("texture", "")) != "" and (o.texture == "" or vn == "diffusetex2" or vn == "diffusetex"):
				if vn != "normalspecmap" and vn != "refractionmap":
					o.texture = String(v["texture"])
		elif v.get("value") is Array:
			o.vars[vn] = float(v["value"][0])
		elif v.get("keys") is Array and not (v["keys"] as Array).is_empty():
			o.vars[vn] = float(v["keys"][0][4])
			o.var_curves[vn] = PtfxCurve.from_keys(v["keys"], 0)
	if o.texture != "":
		var g := PtfxLibrary.grid(o.texture)
		o.grid = Vector2i(maxi(1, int(g[0])), maxi(1, int(g[1])))
	for bh in pr.get("behaviours", []):
		var kind := String(bh.get("kind", ""))
		var entry := {"params": bh.get("params", {})}
		var kf: Dictionary = bh.get("kfps", {})
		for kn in kf:
			entry[kn] = _curve(kf, kn)
		o.b[kind] = entry
	if not (pr.get("drawables", []) as Array).is_empty():
		o.draw_kind = "model"
	elif o.b.has("Trail"):
		o.draw_kind = "trail"
	elif not o.b.has("Sprite"):
		o.draw_kind = "none"
	# refraction sprites without a colour texture (heat haze over vents and
	# chimneys: *_refract techniques, only a normal map) only distort the
	# frame behind them; with refraction cut (Quest budget) they would draw as
	# flat grey quads (step 1 round 4, Forum Drive chimney), so not at all
	if o.draw_kind == "sprite" and o.texture == "" and (int(pr.get("refract", 0)) != 0 or o.technique.contains("refract")):
		o.draw_kind = "none"
	for kind in ["Light", "Decal", "Trail", "Model", "FogVolume", "River", "DecalPool", "Liquid", "ZCull", "Attractor"]:
		if o.b.has(kind):
			o.unsupported.append(kind)
	if pr.get("spawnAtRatio") is Dictionary:
		o.spawn_at_ratio = pr["spawnAtRatio"]
	if pr.get("spawnOnCollision") is Dictionary:
		o.spawn_on_collision = pr["spawnOnCollision"]
	o.resolve()
	return o

static func _v2(a) -> Vector2:
	return Vector2(float(a[0]), float(a[1])) if a is Array and a.size() >= 2 else Vector2.ONE

## ARGB u32 (the event emitters' colour tints) -> Color
static func _argb(c: int) -> Color:
	return Color8((c >> 16) & 0xFF, (c >> 8) & 0xFF, c & 0xFF, (c >> 24) & 0xFF)
