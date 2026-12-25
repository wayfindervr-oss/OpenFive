class_name GtaSoundVoice
extends RefCounted
## Plays a dat54 sound (a hash of world_sounds.json / vehicle_sounds.json / ambient.json
## "sounds") through the sound graph (sound_graph.gd): every voice it resolves to as an
## AudioStreamPlayer3D at a point (or a 2D AudioStreamPlayer), with the voice's header
## volume, dat22 category level, pitch, predelay and low / high-pass bus. One-shots free
## themselves; looping voices are returned so the caller can drive volume / pitch / stop.

const Bank := preload("res://scripts/audio/gta_audio_bank.gd")
const Graph := preload("res://scripts/audio/sound_graph.gd")
const Twin := preload("res://scripts/audio/twin_loop.gd")

static var _tables: Dictionary = {}

static func table(name: String) -> Dictionary:
	if not _tables.has(name):
		var d: Variant = Bank.load_json(name)
		_tables[name] = d if d is Dictionary else {}
	return _tables[name]

## Returns the players made (each has meta "base_db": its own level before `extra_db`).
## `at`: a global position (Vector3), a Node3D to follow (the player becomes its child), or
## null for a 2D voice.
static func play(sounds: Dictionary, h: String, parent: Node, at: Variant = null, loop: bool = false,
		extra_db: float = 0.0, unit_size: float = 4.0, rng: RandomNumberGenerator = null, group := "SFX") -> Array:
	var out: Array = []
	if h.is_empty() or parent == null or not parent.is_inside_tree():
		return out
	if rng == null:
		rng = RandomNumberGenerator.new()
		rng.randomize()
	for v in Graph.resolve(sounds, h, rng):
		if Graph.one_shot and float(v["volume_db"]) + extra_db < -70.0:
			continue   # one-shot SFX: an inaudible layer (the silent wrappers at -100 dB) costs a voice for nothing
		if loop:
			v["loop"] = true
		elif not end_loop(v):
			continue
		var p := _voice(v, parent, at, extra_db, unit_size, group)
		if p != null:
			if v.get("synth", false):
				p.set_meta("synth", true)
			out.append(p)
	Twin.attach_all(out)
	return out

## (12-24) A play that was not asked to loop has nobody to stop it (every such caller lets its players go): a voice the
## graph loops all the same (a prop's or a body's impact under an envelope, the respawn's Whoosh) lives as long as its
## envelope; false = it has none and is not played (as in the one-shot mode). QC_OLD_ONE_SHOT_LOOPS=1: for ever.
static func end_loop(v: Dictionary) -> bool:
	if Graph.OLD_LOOPS or not bool(v["loop"]) or v.has("life_s"):
		return true
	if not v.has("env_s"):
		return false
	v["life_s"] = v["env_s"]
	v["rel_s"] = v.get("env_rel", 0.05)
	return true

## The ticker ends and frees the looping player `p` after the voice's life. (The ticker comes with the pool, which
## clears the list as it is made: a loop started before any pooled voice was never ended.)
static func time_loop(p: Node, v: Dictionary) -> void:
	if not Graph.OLD_LOOPS:
		_ensure_pool(p)
	_time_voice(p, v)

## Marks a looping player for the twin-loop controller (its pair, its length, its source voice).
static func twin_meta(p: Node, v: Dictionary, voice: Node = null) -> void:
	if not v.has("twin"):
		return
	p.set_meta("twin", v["twin"])
	var inf: Dictionary = Bank.info(String(v["file"]))
	var len_s := float(inf.get("samples", 0)) / maxf(float(inf.get("rate", 48000)), 1.0)
	if len_s <= 0.0 and p.get("stream") != null:
		len_s = (p.get("stream") as AudioStream).get_length()
	p.set_meta("length_s", len_s)
	if voice != null:
		p.set_meta("voice", voice)

## One-shot WAV voices (footsteps, puddle drops, impacts, bumps, the retune blip) reuse a fixed pool
## of players instead of a node per event: POOL_3D positional + POOL_2D flat, under one holder
## node at the scene root. A free player is one that has finished; when all are busy the one that
## started first is taken over (the oldest drop / step is the least audible).
## Round 13: 48 / 24 (a burst of rifle fire holds ~3 shots x 6-10 layers for their 0.2-0.5 s envelopes,
## plus casings, impacts and the echo; idle players cost nothing in the mixer).
const POOL_3D := 48
const POOL_2D := 24
const MAX_DIST := 80.0
static var _holder: Node = null
static var _pool3: Array = []
static var _pool2: Array = []
static var pool_steals := 0
## Voices with an envelope life (the graph's one-shot mode): [player, seconds left, release s, base volume
## dB], walked by the holder's ticker (sfx_ticker.gd); fixed arrays, reused slots.
static var _timed: Array = []
static var timed_peak := 0
## The next play()'s max distance (m) for 3D voices: weapons are heard further than the 80 m default.
static var max_dist := MAX_DIST

static func _time_voice(p: Node, v: Dictionary) -> void:
	if not v.has("life_s"):
		return
	var life := float(v["life_s"]) / maxf(float(v["pitch_scale"]), 0.05) + float(v.get("delay_s", 0.0))
	for e in _timed:
		if e[0] == null:
			e[0] = p
			e[1] = life
			e[2] = float(v.get("rel_s", 0.05))
			e[3] = float(p.get("volume_db"))
			return
	_timed.append([p, life, float(v.get("rel_s", 0.05)), float(p.get("volume_db"))])
	timed_peak = maxi(timed_peak, _timed.size())

static func tick(delta: float) -> void:
	for e in _timed:
		var p: Variant = e[0]
		if p == null:
			continue
		if not is_instance_valid(p):
			e[0] = null
			continue
		e[1] = float(e[1]) - delta
		var left := float(e[1])
		var rel := float(e[2])
		if left <= 0.0:
			if (p as Node).has_meta("pending"):
				(p as Node).remove_meta("pending")
			p.call("stop")
			if not (p as Node).has_meta("started") and (p as Node).get_parent() != _holder:
				(p as Node).queue_free()   # a non-pooled voice
			e[0] = null
		elif left < rel and rel > 0.0:
			p.set("volume_db", float(e[3]) + linear_to_db(maxf(left / rel, 0.001)))

static func _ensure_pool(parent: Node) -> bool:
	if _holder != null and is_instance_valid(_holder) and _holder.is_inside_tree():
		return true
	if _holder != null and is_instance_valid(_holder):
		return false   # added, entering the tree next frame
	var tree := parent.get_tree()
	if tree == null:
		return false
	_holder = preload("res://scripts/audio/sfx_ticker.gd").new()
	_holder.name = "GtaSoundPool"
	_timed.clear()
	_pool3.clear()
	_pool2.clear()
	for i in POOL_3D:
		var p3 := AudioBuses.setup_3d(AudioStreamPlayer3D.new())
		p3.max_db = 0.0
		p3.max_distance = 80.0
		_holder.add_child(p3)
		_pool3.append(p3)
	for i in POOL_2D:
		var p2 := AudioStreamPlayer.new()
		_holder.add_child(p2)
		_pool2.append(p2)
	tree.root.add_child.call_deferred(_holder)
	return false

static var _use := 0

## Diagnostics: the pooled players playing now [3d, 2d], the take-overs so far and the enveloped voices alive.
static func pool_report() -> Dictionary:
	var a := 0
	var b := 0
	var busy := {}   # stability round 20: what holds the 3D pool (file -> players)
	for p in _pool3:
		if is_instance_valid(p) and (p.call("is_playing") or p.has_meta("pending")):
			a += 1
			var f := String(p.get_meta("file", "?")).get_file()
			busy[f] = int(busy.get(f, 0)) + 1
	for p in _pool2:
		if is_instance_valid(p) and (p.call("is_playing") or p.has_meta("pending")):
			b += 1
	var timed := 0
	for e in _timed:
		if e[0] != null:
			timed += 1
	var top: Array = []
	for f in busy:
		top.append([int(busy[f]), f])
	top.sort_custom(func(x, y): return x[0] > y[0])
	var tops := PackedStringArray()
	for t in top.slice(0, 4):
		tops.append("%s x%d" % [t[1], t[0]])
	return {"3d": a, "2d": b, "steals": pool_steals, "dropped": pool_dropped, "timed": timed, "busy": ", ".join(tops)}

## Stability round 20: the pool's take-over rule. The desktop soak ran the 3D pool full with ~125 take-overs a
## second (peds' footsteps and melee layers 50-80 m away replacing each other). The game limits its voices by
## priority: a new sound only takes a voice from one that is less audible. Here each started voice keeps its
## estimated level (header + gain dB, less Godot's inverse-distance law at its distance), lowered by AGE_DB_PER_S
## a second it has played (INFERRED: the game's own priority rules are code); a full pool gives the new sound the
## least audible voice only if the new one is louder, else the new one is dropped. No wave holds more than
## MAX_SAME voices (its oldest is reused). A 3D one-shot beyond the pool's max distance is not started at all
## (Godot plays it silent there).
const AGE_DB_PER_S := 6.0
const MAX_SAME := 4
const STEAL_MARGIN_DB := 3.0   ## a take-over needs the new sound this much louder than the voice it replaces
static var pool_dropped := 0

static func _level_db(base: float, at: Variant, unit_size: float, listener: Vector3, has_listener: bool) -> float:
	if at == null or not has_listener:
		return base
	var pos: Vector3 = (at as Node3D).global_position if at is Node3D else at
	var d := pos.distance_to(listener)
	return base - 20.0 * log(maxf(d / maxf(unit_size, 0.01), 1.0)) / log(10.0)

static func _acquire(positional: bool, level: float = 0.0, file: String = "") -> Node:
	var pool: Array = _pool3 if positional else _pool2
	var now := Time.get_ticks_msec() / 1000.0
	var weakest: Node = null
	var w_lvl := INF
	var same: Node = null
	var same_t := INF
	var same_n := 0
	for p in pool:
		if not p.call("is_playing") and not p.has_meta("pending"):
			return p
		var t: float = p.get_meta("started", 0.0)
		if not file.is_empty() and String(p.get_meta("file", "")) == file:
			same_n += 1
			if t < same_t:
				same_t = t
				same = p
		var lvl := float(p.get_meta("lvl", 0.0)) - AGE_DB_PER_S * maxf(now - t, 0.0)
		if lvl < w_lvl:
			w_lvl = lvl
			weakest = p
	if same_n >= MAX_SAME and same != null:
		if float(same.get_meta("lvl", 0.0)) - AGE_DB_PER_S * maxf(now - same_t, 0.0) + STEAL_MARGIN_DB >= level:
			pool_dropped += 1
			return null
		pool_steals += 1
		return same
	if weakest != null and w_lvl + STEAL_MARGIN_DB < level:
		pool_steals += 1
		return weakest
	pool_dropped += 1
	return null

static func _pooled(v: Dictionary, at: Variant, extra_db: float, unit_size: float, bus: String, base: float) -> Node:
	var file := String(v["file"])
	var lst := Vector3.ZERO
	var has_lst := false
	if at != null and _holder != null and is_instance_valid(_holder):
		var cam := _holder.get_viewport().get_camera_3d() if _holder.is_inside_tree() else null
		if cam != null:
			lst = cam.global_position
			has_lst = true
			var pos: Vector3 = (at as Node3D).global_position if at is Node3D else at
			if pos.distance_to(lst) > max_dist:
				pool_dropped += 1
				return null   # silent at that distance
	var level := _level_db(base + extra_db, at, unit_size, lst, has_lst)
	var s := Bank.stream(file)
	if s == null:
		return null
	var p := _acquire(at != null, level, file)
	if p == null:
		return null
	p.set_meta("lvl", level)
	for e in _timed:
		if e[0] == p:
			e[0] = null
	p.remove_meta("pending")
	FrameProbe.at("voice.stop " + String(v["file"]))
	p.call("stop")
	p.set("stream", s)
	p.set_meta("file", String(v["file"]))
	p.set("bus", bus)
	p.set_meta("base_db", base)
	p.set_meta("pan", float(v.get("pan", 0.0)) if at == null else 0.0)
	p.set("volume_db", base + extra_db)
	p.set("pitch_scale", maxf(float(v["pitch_scale"]), 0.05))
	if at != null:
		(p as AudioStreamPlayer3D).unit_size = unit_size
		(p as AudioStreamPlayer3D).max_distance = max_dist
		(p as Node3D).global_position = (at as Node3D).global_position if at is Node3D else at
	p.set_meta("started", Time.get_ticks_msec() / 1000.0)
	# phantom sounds round: each use of a pooled player is numbered; a predelayed start only plays the use that
	# scheduled it (a player taken over before its predelay ran out replayed the new sound from its start when the
	# old timer fired: a doubled shot / step / impact)
	_use += 1
	p.set_meta("use", _use)
	_time_voice(p, v)
	var delay := float(v.get("delay_s", 0.0))
	if delay > 0.0:
		p.set_meta("pending", true)
		var wp: WeakRef = weakref(p)   # (a WeakRef, not the node: a lambda whose captured node was freed logs "Lambda capture at index 0 was freed" when it runs; 10-20 headset log)
		var use := _use
		p.get_tree().create_timer(delay).timeout.connect(func() -> void:
			var q = wp.get_ref()
			if q != null and int(q.get_meta("use", -1)) == use:
				q.remove_meta("pending")
				q.call("play"))
	else:
		FrameProbe.at("voice.play")
		p.call("play")
	FrameProbe.at("voice.done")
	return p

static func _voice(v: Dictionary, parent: Node, at: Variant, extra_db: float, unit_size: float, group: String) -> Node:
	var file: String = v["file"]
	if file.is_empty():
		return null
	if not bool(v["loop"]) and not Bank.is_source(file) and _ensure_pool(parent):
		var b := AudioBuses.filtered(group, float(v.get("lpf", 24000.0)), float(v.get("hpf", 0.0)))
		if at == null and v.has("pan"):
			b = AudioBuses.panned(b, float(v["pan"]))
		return _pooled(v, at, extra_db, unit_size, b, float(v["volume_db"]) + Bank.headroom_db(file))
	var p: Node
	if at == null:
		p = AudioStreamPlayer.new()
	else:
		var p3 := AudioBuses.setup_3d(AudioStreamPlayer3D.new())
		p3.unit_size = unit_size
		p3.max_db = 0.0
		p3.max_distance = max_dist
		p = p3
	var base := float(v["volume_db"]) + Bank.headroom_db(file)
	p.set_meta("base_db", base)
	var bus := AudioBuses.filtered(group, float(v.get("lpf", 24000.0)), float(v.get("hpf", 0.0)))
	if at == null and v.has("pan"):
		bus = AudioBuses.panned(bus, float(v["pan"]))   # 2D: the stereo pair's own channels
	p.set("bus", bus)
	p.set_meta("pan", float(v.get("pan", 0.0)) if at == null else 0.0)
	p.set_meta("gain_db", extra_db)
	p.set("volume_db", base + extra_db)
	p.set("pitch_scale", maxf(float(v["pitch_scale"]), 0.05))
	p.set_meta("pitch0", maxf(float(v["pitch_scale"]), 0.05))   # the graph's own pitch (header cents): drive() scales it
	if at is Node3D:
		(at as Node3D).add_child(p)
	else:
		parent.add_child(p)
		if at is Vector3:
			(p as Node3D).global_position = at
	var looping: bool = v["loop"]
	if Bank.is_source(file):
		var voice: Node = Bank.source_voice(file, p)
		if voice == null:
			p.queue_free()
			return null
		voice.set("looping", looping)
		var wp: WeakRef = weakref(p)   # (a WeakRef, not the node: a lambda whose captured node was freed logs "Lambda capture at index 0 was freed" when it runs; 10-20 headset log)
		voice.finished.connect(func() -> void:
			var q = wp.get_ref()
			if q != null:
				q.queue_free())
		var off := 0.0
		if bool(v.get("rand_start", false)) and looping:
			var inf: Dictionary = Bank.info(file)
			off = randf() * float(inf.get("samples", 0)) / maxf(float(inf.get("rate", 48000)), 1.0)
		voice.play(off, float(v.get("delay_s", 0.0)))
		if looping:
			twin_meta(p, v, voice)
			if v.has("life_s") and not Graph.OLD_LOOPS:
				time_loop(p, v)
		return p
	var s := Bank.stream(file)
	if s == null:
		p.queue_free()
		return null
	if looping and s is AudioStreamWAV:
		s = s.duplicate()
		(s as AudioStreamWAV).loop_mode = AudioStreamWAV.LOOP_FORWARD
		(s as AudioStreamWAV).loop_end = int(Bank.info(file).get("samples", 0))
	elif looping and s is AudioStreamOggVorbis:
		s = s.duplicate()
		(s as AudioStreamOggVorbis).loop = true
	p.set("stream", s)
	if not looping:
		p.connect("finished", p.queue_free)
	var delay := float(v.get("delay_s", 0.0))
	if delay > 0.0 and parent.is_inside_tree():
		var wp2: WeakRef = weakref(p)   # (a WeakRef, not the node: a lambda whose captured node was freed logs "Lambda capture at index 0 was freed" when it runs; 10-20 headset log)
		parent.get_tree().create_timer(delay).timeout.connect(func() -> void:
			var q = wp2.get_ref()
			if q != null:
				q.call("play"))
	else:
		var from := 0.0
		if looping and bool(v.get("rand_start", false)):
			from = randf() * maxf(s.get_length() - 0.1, 0.0)
		p.call("play", from)
	if looping:
		twin_meta(p, v)
	if v.has("life_s"):
		time_loop(p, v)   # an enveloped loop (one-shot SFX): ended and freed by the ticker
	return p

## Sets a looping voice set's level (dB over each voice's own) and pitch (a factor on each voice's
## own graph pitch: until round 12 it replaced it, so a header pitch of -1200 cents was lost); 0 gain
## stops nothing (the loop keeps its place), it only silences.
static func drive(players: Array, gain: float, pitch: float = 1.0) -> void:
	for p in players:
		if is_instance_valid(p):
			p.set_meta("gain_db", linear_to_db(maxf(gain, 0.00001)))
			Twin.apply(p)
			p.set("pitch_scale", maxf(pitch * float(p.get_meta("pitch0", 1.0)), 0.05))

static func stop(players: Array) -> void:
	for p in players:
		if is_instance_valid(p):
			p.queue_free()
	players.clear()
