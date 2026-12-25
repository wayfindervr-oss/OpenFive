class_name GtaEngineAudio
extends Node3D
## A vehicle's engine from the game's own data (gamedata/audio/engines.json and
## vehicle_sounds.json, converter/gta5/audio_engine.py):
##
## * Granular engine: the GranularSound's six banks (engine / exhaust x accel /
##   decel / idle). Each bank is a recorded rev sweep cut into grains of one
##   engine cycle (start sample, cycle Hz). For the current revs the voice walks
##   the grain table to the grain nearest the target cycle frequency (following
##   the bank's granular loops while the revs hold), resamples it by target /
##   grain Hz and joins at cycle boundaries; a jump to a grain that is not the
##   next one in the recording is cross-faded (the old read head runs on past
##   its grain end, which is contiguous audio). Accel and decel banks are
##   cross-faded by the throttle, the idle banks by the revs near idle.
## * GranularEngineAudioSettings volumes: engine / exhaust pre + post submix,
##   accel / decel / idle, revs and throttle ranges, clutch attenuation, idle
##   post volumes; gear-change wobble; rev limiter (grains to play / skip).
## * VehicleEngineAudioSettings / CarAudioSettings sounds: ignition + engine
##   startup when the engine starts, engine shutdown when it stops, the
##   transmission whine loop (pitch range gear_trans_min..max over the revs,
##   +gt_throttle_volume with the throttle), door / handbrake one-shots.
##
## Revs (GTA's 0.2 idle .. 1.0 redline): from the vehicle's gearbox
## (GtaVehicle.rev_frac = speed / the gear's top speed), held up by the
## throttle while the clutch slips pulling away, smoothed (the engine cannot
## jump: rise / fall rates), so a gear change is heard as a rev drop.
## Kinematic (traffic) vehicles get their speed from their motion and an
## automatic gear choice from the handling's gear top speeds.
## The synthesis runs on one shared synth thread (every engine), which keeps each engine's
## generator FILL_S ahead of playback whatever the main thread does (round 12: a WorkerThreadPool task
## started from _process left the 80 ms buffer to run dry on every main-thread hitch - the dark
## broadband gaps 4-5 times a second in the population rows and on the headset recording).
## Inferred parts (no public description of the game's engine model) are marked
## INFERRED; FORMATS.md "Audio round 5" has the measurements.

const Bank := preload("res://scripts/audio/gta_audio_bank.gd")
const StreamKeeper := preload("res://scripts/audio/stream_keeper.gd")
const Graph := preload("res://scripts/audio/sound_graph.gd")
const MIX_RATE := 48000.0
const BUFFER_S := 0.25            ## generator capacity (the reserve against a starved synth thread)
const FILL_S := 0.09              ## how far ahead of playback the synth thread keeps each engine (the revs' latency)
const TOPUP_MIN := 256            ## frames: the smallest block the synth thread renders
const PASS_US := 4000             ## synth thread: pause between passes
const IDLE_RPM := 0.2            ## GTA's idle revs
const IDLE_BLEND := 0.1          ## INFERRED: revs (0..1 above idle) over which the idle banks fade out
const RISE_PER_S := 1.0          ## FITTED (capture 2026-10-13: the game's rpm 0.2 -> 0.4 in 0.2 s at launch): fastest rise per s
const FALL_PER_S := 0.8          ## FITTED (the game's 1-2 shift: 0.80 -> 0.48 in 0.4 s): fastest fall per s
const LAUNCH_REVS := 0.2         ## FITTED (the game holds 0.35-0.40 while pulling away at full throttle)
const THROTTLE_PER_S := 7.0      ## INFERRED: throttle smoothing
const XF_MAX := 256              ## longest grain-jump cross-fade (samples)
## FITTED (capture 2026-10-13, absolute category levels): round 7 -0.6 dB; round 9 (log-replayed revs,
## rev banks under the idle loops, start sounds -8 dB, the small room) the three car rows came out
## -3.5 / -0.2 / -3.4 LUFS against the game: +2.4 dB
const TRIM_DB := 1.8
const FADE_PER_S := 4.0
## round 13: -8 -> -16 (the start's 0.8 s after ignition, three drive rows: peak / RMS -8.0 / -21.9 dBFS
## against the game's -16.9 / -28.6 (tailgater), -8.4 / -24.1 vs -18.0 / -30.1 (infernus); at -16 within
## 1-2 dB on all three; critic r12: "start transients too hot")
const START_TRIM_DB := -16.0
## FITTED (capture 2026-10-13, Legion 14:00 with the step-5 traffic): traffic engines at the
## max_rolloff_npc reference (3 m) made the plaza 10 dB too quiet between cars and a car passing
## +25 dB over the game's swells (-45 .. -36 dB in 2 s windows): a 15 m reference and -8 dB
const NPC_UNIT := 15.0
const NPC_TRIM_DB := -8.0
## FITTED (round 12, Legion 14:00 row): a traffic car standing at the lights next to the plaza held
## the row's 20-100 Hz at +20 dB over the game for the whole minute (the headset recording's steady
## 65 Hz hum on foot in Legion too) once the engines stopped dropping out (synth thread): a standing
## NPC engine is this much down, faded in over the last NPC_IDLE_SPEED m/s
const NPC_IDLE_DB := -14.0
const NPC_IDLE_SPEED := 2.0
const IDLE_REV_DUCK := 0.0        ## INFERRED: how far the rev banks duck under the idle loops (0 = not at all)
## The engine's stereo: its two emitters (engine bay, tailpipes) carry different banks, so their pan
## difference alone decorrelates the channels (Godot's 3D pan at 1.0: a 6 dB side difference -> about
## 0.8, the game's idle / drive rows 0.79-0.84). Round 8's Haas widening is gone: a 7 ms channel delay
## turns the 40-70 Hz idle into anti-phase (idle row correlation 0.03 against 0.79).
const ENGINE_PANNING := 1.0
## FITTED: the rest of the width from a small room's early reflections (a channel delay, tried at
## 2 and 7 ms, comb-filters the low-mid and flips the 40-70 Hz idle out of phase)
const ENGINE_ROOM_WET := 0.3
const ENGINE_ROOM_SIZE := 0.15          ## engine on / off fade

## Loop randomisation (GranularEngineAudioSettings loop_rand_rate / loop_rand_pitch, INFERRED
## reading): the read heads' pitch wanders within +-loop_rand_pitch / 2, re-aimed every
## RAND_PITCH_S (random), and the idle banks walk their cycles in a random order (each jump
## cross-faded), so a held idle never repeats a cycle pattern.
const RAND_PITCH_S := Vector2(0.25, 1.0)
## INFERRED: the transmission whine is the drive train's: silent with the wheels still, full by this road speed (m/s)
const TRANS_FULL_SPEED := 4.0
## FITTED (round 12, tailgater drive row, full throttle 8-14 s): with the whine at its header pitch
## (-1200 cents, now inside its 440 Hz low-pass) the 200-250 Hz bands came out +15 / +10 dB over the
## game at full throttle / lift; the game's drive-train whine sits under the engine's harmonics
const TRANS_TRIM_DB := -15.0

## Inputs when no GtaVehicle drives the node (tests, audio_render): revs 0..1 above idle.
var revs := 0.0
## road speed (m/s) for the plain inputs (no GtaVehicle): drives the transmission whine
var road_speed := 0.0
## A logged engine to replay (audio_render --rpm-log: the capture row's own rpm / throttle /
## speed, 50 ms steps): log_rpm >= 0 overrides the revs (GTA 0.2 idle .. 1.0; 0 = engine off).
var log_rpm := -1.0
var log_throttle := 0.0
var log_speed := 0.0
var throttle := 0.0
var running := true
var volume_db := 0.0
var engine: Dictionary = {}
var model := ""
var npc := false
## last computed state (diagnostics / tests)
var rpm := IDLE_RPM
var throttle_smooth := 0.0
var limiter := false

var _player: AudioStreamPlayer3D
var _playback: AudioStreamGeneratorPlayback
var _voices: Array = []
var _lo := 0.0
var _hi := 1.0
var _idle_hz := 15.0
var _set: Dictionary = {}
var _hz := 0.0                   ## rev-bank target cycle Hz (main thread)
var _hz_idle := 0.0
var _limit_play := 0
var _limit_skip := 0
var _fade := 0.0                 ## 0..1 engine on
var _was_running := false
var _gear := 0
var _wobble_t := 99.0
var _prev_pos := Vector3.ZERO
var _est_speed := 0.0
var _have_pos := false
var _sounds: Dictionary = {}     ## vehicle_sounds.json (shared)
var _trans: AudioStreamPlayer3D = null
var _trans_base_db := 0.0
var _trans_base_pitch := 1.0      ## the whine wave's own header pitch (-1200 cents on the tailgater)
var _rng := RandomNumberGenerator.new()
var _rp := 1.0                    ## loop randomisation: current pitch factor
var _rp_target := 1.0
var _rp_t := 0.0
var _speed := 0.0
## CPU used by the synthesis tasks (Âµs), for the perf budget
var synth_us := 0
## The state the synth thread reads: written by update_state (main thread) under _mtx, copied by
## the synth thread at the start of each block (fixed arrays: no allocation per frame).
var _mtx := Mutex.new()
var _gain_next := PackedFloat32Array()
var _gain_pub := PackedFloat32Array()
var _gain_work := PackedFloat32Array()
var _pub_hz := 0.0
var _pub_hz_idle := 0.0
var _pub_limiter := false
var _pub_silent := true
var _lim_work := false
var _cap := 0
var _registered := false

static var _sthread: Thread = null
static var _slist: Array = []
static var _slist_mtx := Mutex.new()
static var _srun := false

static var _vs_cache: Dictionary = {}
static var _pcm_cache: Dictionary = {}   # bank file -> PackedFloat32Array

## Stability round 7 (memory): a model's engine banks are dropped with its vehicle template
## (GtaVehicleModel.evict): the float copies of banks no other prepared model uses, and its distant loop.
## Engines already playing keep their own references.
static var _model_files: Dictionary = {}   # model -> [bank files]

static func evict_model(model_name: String) -> void:
	if _prep_tasks.has(model_name) or not _prepared.has(model_name):
		return
	_prepared.erase(model_name)
	var files: Array = _model_files.get(model_name, [])
	_model_files.erase(model_name)
	var keep := {}
	for m in _model_files:
		for f in _model_files[m]:
			keep[f] = true
	for f in files:
		if not keep.has(f):
			_bank_tables.erase(f)
			_pcm_cache.erase(f)
	load("res://scripts/audio/engine_distant.gd").drop_loop(model_name)

## The engines' float PCM held for the models prepared so far (MB; perf log column pcm_mb).
static func pcm_cache_mb() -> float:
	var n := 0
	for f in _pcm_cache:
		n += (_pcm_cache[f] as PackedFloat32Array).size()
	return n * 4.0 / 1048576.0

static func load_engines() -> Dictionary:
	var m: Variant = Bank.load_json("engines.json")
	return m if m is Dictionary else {}

static func vehicle_sounds() -> Dictionary:
	if _vs_cache.is_empty():
		var d: Variant = Bank.load_json("vehicle_sounds.json")
		_vs_cache = d if d is Dictionary else {"": null}
	return _vs_cache

## A bank's float samples and grain tables (no shared state but Bank's locked caches: a worker may call it).
static func bank_tables(b: Dictionary) -> Dictionary:
	var pcm := Bank.pcm(b["file"])
	var g := PackedFloat32Array()
	for gr in b["grains"]:
		g.append(float(gr[0]))
		g.append(float(gr[1]))
	var count := g.size() / 2
	var loop_next := PackedInt32Array()
	var loop_lo := PackedFloat32Array()
	var loop_hi := PackedFloat32Array()
	loop_next.resize(count)
	loop_lo.resize(count)
	loop_hi.resize(count)
	loop_next.fill(-1)
	for lp in b.get("loops", []):
		var lo := INF
		var hi := -INF
		for j in lp:
			if int(j) < count:
				lo = minf(lo, g[int(j) * 2 + 1])
				hi = maxf(hi, g[int(j) * 2 + 1])
		for q in lp.size():
			var jj: int = int(lp[q])
			if jj < count:
				loop_next[jj] = int(lp[(q + 1) % lp.size()])
				loop_lo[jj] = lo
				loop_hi[jj] = hi
	return {"pcm": pcm, "g": g, "n": count, "loop_next": loop_next, "loop_lo": loop_lo, "loop_hi": loop_hi}

## Perf round 2: a traffic model's engine banks prepared on a worker (the 16-bit to float decode and the grain
## tables of every bank, and the distant engine's loop): on the main thread a model's first traffic engine cost
## 20-76 ms on the desktop proxy. Call each update; true once the model is ready (setup and
## GtaEngineDistant.setup then only read the caches).
static var _bank_tables: Dictionary = {}   # bank file -> bank_tables()
static var _prep_tasks: Dictionary = {}    # model -> WorkerThreadPool task
static var _prep_out: Dictionary = {}      # model -> {"banks": {file: tables}, "distant": loop}
static var _prep_lock := Mutex.new()
static var _prepared: Dictionary = {}      # model -> true

static func prepare_model(engines: Dictionary, model_name: String) -> bool:
	if _prepared.has(model_name):
		return true
	if not _prep_tasks.has(model_name):
		var e: Dictionary = engines.get(model_name, {})
		var banks: Array = []
		var mf: Array = []
		for src in [e, e.get("npc", {})]:
			for role in (src as Dictionary).get("banks", {}):
				var b: Dictionary = src["banks"][role]
				mf.append(b["file"])
				Bank.headroom_db(b["file"])   # the waves table loaded here (main thread), not on the worker
				if not _bank_tables.has(b["file"]):
					banks.append(b)
		_model_files[model_name] = mf
		if banks.is_empty() and e.is_empty():
			_prepared[model_name] = true
			return true
		_prep_tasks[model_name] = LoaderWatch.add_task(func() -> void:
			var out := {}
			for b in banks:
				if not out.has(b["file"]):
					out[b["file"]] = bank_tables(b)
			var dist: Dictionary = load("res://scripts/audio/engine_distant.gd").cut_with(engines, model_name, out, false)
			_prep_lock.lock()
			_prep_out[model_name] = {"banks": out, "distant": dist}
			_prep_lock.unlock(), false, "engine banks " + model_name)
		return false
	var task: int = _prep_tasks[model_name]
	if not WorkerThreadPool.is_task_completed(task):
		return false
	FrameProbe.wait_task(task, "engine_granular")
	_prep_tasks.erase(model_name)
	_prep_lock.lock()
	var res: Dictionary = _prep_out.get(model_name, {})
	_prep_out.erase(model_name)
	_prep_lock.unlock()
	var got: Dictionary = res.get("banks", {})
	for f in got:
		if not _bank_tables.has(f):
			_bank_tables[f] = got[f]
			_pcm_cache[f] = got[f]["pcm"]
	load("res://scripts/audio/engine_distant.gd").store_loop(model_name, res.get("distant", null))
	_prepared[model_name] = true
	return true

## `use_npc`: the NPC banks (traffic; what the game plays on vehicles the player is not in).
func setup(engines: Dictionary, p_model: String, use_npc: bool = false) -> bool:
	model = p_model
	engine = engines.get(p_model, {})
	if engine.is_empty() or engine.has("error"):
		return false
	npc = use_npc and engine.has("npc")
	if npc:
		_was_running = true   # traffic is already running: no ignition when it streams in
		_fade = 1.0
	var src: Dictionary = engine["npc"] if npc else engine
	var clocks: Array = src["clocks"]
	_lo = float(clocks[0][0])
	_hi = float(clocks[0][1])
	_idle_hz = float(clocks[1][0]) if clocks.size() > 1 else _lo
	_set = engine.get("settings", {})
	_limit_play = int(_set.get("rev_limiter_grains_play", 0))
	_limit_skip = int(_set.get("rev_limiter_grains_skip", 0))
	_rng.randomize()   # every engine differs (start-up variation, idle cycle order, loop pitch wander)
	for role in src["banks"]:
		var b: Dictionary = src["banks"][role]
		# one float copy per bank and its grain tables, shared by every vehicle of the model (read-only in the
		# synthesis); prepared on a worker for traffic (prepare_model), else here
		var tb: Dictionary = _bank_tables.get(b["file"], {})
		var mfl: Array = _model_files.get_or_add(p_model, [])
		if not mfl.has(b["file"]):
			mfl.append(b["file"])
		if tb.is_empty():
			tb = bank_tables(b)
			_bank_tables[b["file"]] = tb
			_pcm_cache[b["file"]] = tb["pcm"]
		var pcm: PackedFloat32Array = tb["pcm"]
		if pcm.is_empty():
			continue
		var g: PackedFloat32Array = tb["g"]
		var count: int = tb["n"]
		var loop_next: PackedInt32Array = tb["loop_next"]
		var loop_lo: PackedFloat32Array = tb["loop_lo"]
		var loop_hi: PackedFloat32Array = tb["loop_hi"]
		var r := String(role)
		_voices.append({"role": r, "pcm": pcm, "grains": g, "n": count,
			"kind": "idle" if r.ends_with("idle") else ("decel" if r.ends_with("decel") else "accel"),
			"exhaust": r.begins_with("exhaust"), "base_db": float(b["volume_mb"]) / 100.0 + Bank.headroom_db(b["file"]),
			"gi": 0, "pos": 0.0, "xf_p": 0.0, "xf_step": 1.0, "xf_left": 0, "xf_len": 1, "lim": 0, "gain": 0.0,
			"loop_next": loop_next, "loop_lo": loop_lo, "loop_hi": loop_hi})
	if _voices.is_empty():
		return false
	_make_native()
	_gain_next.resize(_voices.size())
	_gain_pub.resize(_voices.size())
	_gain_work.resize(_voices.size())
	_gain_next.fill(0.0)
	_gain_pub.fill(0.0)
	# two emitters, as the game's engine and exhaust submixes are: the engine banks at the engine
	# bay, the exhaust banks at the tailpipes (the model's "engine" bone and the middle of its
	# "exhaust", "exhaust_2" ... bones when it has them, else 1.4 m ahead / 2.1 m behind and 0.45 m right of the vehicle origin; INFERRED)
	_player = _make_player("Engine")
	_player_ex = _make_player("Exhaust")
	_place_emitters()
	if is_inside_tree():
		_start()
	return true

var _player_ex: AudioStreamPlayer3D
var _playback_ex: AudioStreamGeneratorPlayback
var _out_ex := PackedVector2Array()

func _make_player(nm: String) -> AudioStreamPlayer3D:
	var gen := AudioStreamGenerator.new()
	gen.mix_rate = MIX_RATE
	gen.buffer_length = BUFFER_S
	var p := AudioBuses.setup_3d(AudioStreamPlayer3D.new())
	p.stream = gen
	StreamKeeper.guard(p)   # stability round 20: the generator outlives the playback's fade when the car goes
	p.name = nm
	p.bus = AudioBuses.room(AudioBuses.bus("SFX"), ENGINE_ROOM_WET, ENGINE_ROOM_SIZE)
	p.panning_strength = ENGINE_PANNING
	# INFERRED: CarAudioSettings max_rolloff_player / _npc as the distance (m) at which
	# the engine starts to fall off (inverse distance beyond it)
	var car: Dictionary = engine.get("car", {})
	p.unit_size = float(car.get("max_rolloff_npc" if npc else "max_rolloff_player", 3.0 if npc else 6.0))
	if npc:
		p.unit_size = NPC_UNIT
	p.max_distance = 120.0
	p.max_db = 0.0
	add_child(p)
	return p

func _place_emitters() -> void:
	var front := Vector3(0.0, 0.4, -1.4)
	var rear := Vector3(0.45, 0.25, 2.1)
	var host := get_parent()
	var m: Variant = host.get("model") if host != null and "model" in host else null
	if m != null and m.has_method("bone_index") and m.get("skeleton") != null:
		var sk: Skeleton3D = m.get("skeleton")
		var bi: int = m.call("bone_index", "engine")
		if bi >= 0:
			front = (host as Node3D).to_local(sk.global_transform * sk.get_bone_global_rest(bi).origin)
		# every tailpipe (exhaust, exhaust_2 ...): the exhaust emitter at their middle
		var sum := Vector3.ZERO
		var cnt := 0
		for k in range(1, 17):
			var bx: int = m.call("bone_index", "exhaust" if k == 1 else "exhaust_%d" % k)
			if bx >= 0:
				sum += (host as Node3D).to_local(sk.global_transform * sk.get_bone_global_rest(bx).origin)
				cnt += 1
		if cnt > 0:
			rear = sum / float(cnt)
	if not npc:
		# round 13: the player's car is heard from the driver's seat line (both emitters moved across by
		# the seat's x): the game's in-car rows are balanced (L-R -0.8 .. +0.6 dB) where ours, with the
		# listener 0.4 m left of the engine / exhaust, leaned 3-4 dB right (critic r12: a "lean")
		var sx := seat_x(host)
		front.x += sx
		rear.x += sx
	_player.position = front
	_player_ex.position = rear

## The driver seat's x in the vehicle frame (seat_dside_f; -0.4 m when the model has none): FITTED use.
static func seat_x(host: Node) -> float:
	var m: Variant = host.get("model") if host != null and "model" in host else null
	if m != null and m.has_method("bone_index") and int(m.call("bone_index", "seat_dside_f")) >= 0:
		return float((m.call("bone_position", "seat_dside_f") as Vector3).x)
	return -0.4

func _ready() -> void:
	if _player != null and _playback == null:
		_place_emitters.call_deferred()
		_start()

func _start() -> void:
	_player.play()
	_playback = _player.get_stream_playback() if _player.has_stream_playback() else null
	_player_ex.play()
	_playback_ex = _player_ex.get_stream_playback() if _player_ex.has_stream_playback() else null
	if _playback != null and _playback_ex != null:
		_cap = mini(_playback.get_frames_available(), _playback_ex.get_frames_available())
		_register()

func _exit_tree() -> void:
	_unregister()

# ---------------------------------------------------------------------------
# the synth thread (shared by every engine)

## Long sessions, round 2 (12-24): who synthesises. Every registered engine did, wherever it was: six cars left behind
## 7 km away cost the synth thread 280 ms of every second (~45 each on the headset), and six updates a frame here. Now
## GtaAudio asks each 0.25 s: the player's own car, then the nearest running engines within HEAR_M (the players' own
## max_distance: nothing is heard beyond it), ENGINES_MAX in all. The others fade out over 1 / FADE_PER_S and then cost
## nothing until they are near again (no ignition then: they never stopped). QC_OLD_ENGINE_CAP=1: all of them.
static var OLD_CAP := OS.get_environment("QC_OLD_ENGINE_CAP") == "1"
const ENGINES_MAX := 4          ## the player's, the traffic's 2 (GtaAudio.TRAFFIC_ENGINES), the police's 1
const HEAR_M := 120.0
const HEAR_HYST_M := 8.0
var allowed := true
var _asleep := false            ## not allowed and faded out: nothing runs
var _us0 := 0                   ## synth_us at the last minute line
static var _gone_us := {}       ## "model" -> us of engines that went since the last minute line

static func arbitrate(lp: Vector3, seated: Node = null) -> void:
	if OLD_CAP:
		return
	var rows: Array = []
	for e in _slist:   # (only this thread changes the list)
		var host: Node = e.get_parent()
		if not (host is Node3D) or not host.is_inside_tree():
			continue
		var d := 0.0 if host == seated else (host as Node3D).global_position.distance_to(lp)
		var in_range: bool = d < (HEAR_M if e.allowed else HEAR_M - HEAR_HYST_M)
		var fx: Node = host.get_node_or_null("VehicleSfx")
		if fx != null:
			fx.set("far", not in_range)
		if not in_range:
			e.allowed = false
		elif host is GtaVehicle and not e._host_running(host):
			e.allowed = true   # (off: costs nothing, takes no place; its shutdown sound plays out)
		else:
			rows.append([-1.0 if host == seated else d - (2.0 if e.allowed else 0.0), e])
	rows.sort_custom(func(a: Array, b: Array) -> bool: return a[0] < b[0])
	for i in rows.size():
		rows[i][1].allowed = i < ENGINES_MAX

func _host_running(v: GtaVehicle) -> bool:
	return v.engine_running() or (npc and v.freeze and not v.wrecked())

## Main thread: true while this engine has nothing to do (out of earshot or off, faded out and published silent).
func _sleeping() -> bool:
	var host := get_parent()
	if OLD_CAP or log_rpm >= 0.0 or not (host is GtaVehicle):
		return false
	var on := _host_running(host)
	if allowed:
		if _asleep:
			_asleep = false
			_have_pos = false
			_was_running = on   # (it ran, or stopped, unheard: no ignition, no shutdown now)
			if on:
				_start_transmission()
		return not on and not _was_running and _fade <= 0.0 and rpm <= IDLE_RPM + 0.001 and _pub_silent
	if not _asleep and _fade <= 0.0 and _pub_silent:
		_asleep = true
		if _trans != null:
			if is_instance_valid(_trans):
				_trans.queue_free()
			_trans = null
	return _asleep

## Once a minute (VehicleUpkeep): the engines on the synth thread and what they cost there (its wall time: on a
## crowded headset more than the CPU it used). `owner`: GtaVehicle -> String.
static func minute_report(lp: Vector3, owner: Callable = Callable()) -> String:
	var rows: Array = []
	var sum := 0
	var live := 0
	for e in _slist:
		var us: int = e.synth_us - e._us0
		e._us0 = e.synth_us
		sum += us
		if not e._pub_silent:
			live += 1
		var host: Node = e.get_parent()
		if us <= 0:
			continue
		var who: String = str(owner.call(host)) if owner.is_valid() and host is GtaVehicle else "-"
		rows.append([us, "%s %s %.0f m" % [e.model, who, (host as Node3D).global_position.distance_to(lp) if host is Node3D else 0.0]])
	for m in _gone_us:
		sum += int(_gone_us[m])
		rows.append([_gone_us[m], "%s (gone)" % m])
	_gone_us.clear()
	rows.sort_custom(func(a: Array, b: Array) -> bool: return a[0] > b[0])
	var parts := PackedStringArray()
	for r in rows.slice(0, 5):
		parts.append("%.0f ms %s" % [int(r[0]) / 1000.0, r[1]])
	return "[engines] %d synthesising of %d, %.0f ms in the last minute: %s" % [live, _slist.size(), sum / 1000.0, "; ".join(parts)]

func _register() -> void:
	if _registered:
		return
	_registered = true
	_slist_mtx.lock()
	_slist.append(self)
	var start := not _srun
	_srun = true
	_slist_mtx.unlock()
	if start:
		if _sthread != null and _sthread.is_started():
			_sthread.wait_to_finish()
		_sthread = Thread.new()
		_sthread.start(_synth_loop, Thread.PRIORITY_HIGH)

func _unregister() -> void:
	if not _registered:
		return
	_registered = false
	_slist_mtx.lock()   # waits for a pass in progress: after this the thread never touches this engine
	_slist.erase(self)
	if synth_us > _us0:
		_gone_us[model] = int(_gone_us.get(model, 0)) + synth_us - _us0
	var stop := _slist.is_empty()
	if stop:
		_srun = false
	_slist_mtx.unlock()
	if stop and _sthread != null and _sthread.is_started():
		_sthread.wait_to_finish()
		_sthread = null

static func _synth_loop() -> void:
	while true:
		_slist_mtx.lock()
		if not _srun:
			_slist_mtx.unlock()
			return
		for e in _slist:
			e._top_up()
		_slist_mtx.unlock()
		OS.delay_usec(PASS_US)

## Synth thread: tops the engine's two generators up to FILL_S ahead of playback.
func _top_up() -> void:
	var avail := mini(_playback.get_frames_available(), _playback_ex.get_frames_available())
	var n := avail - (_cap - int(FILL_S * MIX_RATE))
	if n < TOPUP_MIN:
		return
	_mtx.lock()
	var silent := _pub_silent
	_mtx.unlock()
	if silent:
		return   # engine off and faded out: the generators run dry (silence) until it starts
	var parts := synth_split(n)
	_playback.push_buffer(parts[0])
	_playback_ex.push_buffer(parts[1])

# ---------------------------------------------------------------------------
# state (main thread)

## Reads the host vehicle (or the plain inputs) and advances revs / throttle by dt.
func update_state(dt: float) -> void:
	var host := get_parent()
	var thr := throttle
	var target := IDLE_RPM + (1.0 - IDLE_RPM) * clampf(revs, 0.0, 1.0)
	var clutch := false
	_speed = road_speed
	if log_rpm >= 0.0:
		# a logged engine: the game's own (already smoothed) rpm, throttle and speed
		if host is GtaVehicle:
			_speed = absf((host as GtaVehicle).speed)
		running = log_rpm > 0.05 or (_was_running and log_rpm > 0.0)
		if log_rpm > 0.05:
			target = clampf(log_rpm, IDLE_RPM, 1.0)
		thr = log_throttle
		_speed = log_speed
		limiter = log_rpm >= 0.995 and thr > 0.5
	elif host is GtaVehicle:
		var v := host as GtaVehicle
		running = v.engine_running()
		var gear := v.gear
		var rf := v.rev_frac
		thr = v.throttle if gear >= 0 else v.brake
		if v.freeze:
			# kinematic (traffic on rails): speed from the motion, an automatic gear
			var p := v.global_position
			if _have_pos and dt > 0.0:
				_est_speed = lerpf(_est_speed, p.distance_to(_prev_pos) / dt, clampf(dt * 4.0, 0.0, 1.0))
			_prev_pos = p
			_have_pos = true
			running = true if OLD_CAP else _host_running(v)   # (12-24: the traffic's; a player's car that is held is as it was)
			gear = 0
			if v.hd != null:
				while gear < v.hd.gears - 1 and _est_speed > v.hd.gear_top_speed(gear) * 0.9:
					gear += 1
				rf = _est_speed / maxf(v.hd.gear_top_speed(gear), 0.1)
			thr = clampf(0.3 + (rf - 0.5), 0.0, 1.0) if _est_speed > 0.5 else 0.0
		_speed = absf(v.speed) if not v.freeze else _est_speed
		if gear != _gear:
			_gear = gear
			_wobble_t = 0.0
		# the game's rpm is the gear's speed fraction itself, floored at idle (capture 2026-10-13
		# tailgater drive, 2nd gear: rpm / speed = 0.0402 at 14.5 m/s and 0.0401 at 24.0 m/s, a line
		# through zero; round 10 mapped 0.2 + 0.8 x the fraction)
		target = clampf(maxf(rf, IDLE_RPM), IDLE_RPM, 1.0)
		if gear <= 0:
			# pulling away: the clutch slips and the revs follow the throttle until the wheels catch up
			target = maxf(target, IDLE_RPM + LAUNCH_REVS * thr)
		clutch = v.shift_t > 0.0
		if clutch:
			thr = 0.0   # no drive while the clutch is out
		limiter = rf >= 0.995 and thr > 0.5
	else:
		limiter = revs >= 0.995 and throttle > 0.5
	# INFERRED: CarAudioSettings revs_inc_smooth / revs_dec_smooth scale the rates when set
	var car: Dictionary = engine.get("car", {})
	var up := RISE_PER_S * (float(car.get("revs_inc_smooth", 0)) / 100.0 if float(car.get("revs_inc_smooth", 0)) > 0.0 else 1.0)
	var down := FALL_PER_S * (float(car.get("revs_dec_smooth", 0)) / 100.0 if float(car.get("revs_dec_smooth", 0)) > 0.0 else 1.0)
	if log_rpm >= 0.0:
		up = 8.0     # the log is already the game's smoothed rpm: follow its 50 ms steps
		down = 8.0
	rpm = move_toward(rpm, target, (up if target > rpm else down) * dt)
	throttle_smooth = move_toward(throttle_smooth, clampf(thr, 0.0, 1.0), THROTTLE_PER_S * dt)
	_wobble_t += dt
	_fade = move_toward(_fade, 1.0 if running and allowed else 0.0, FADE_PER_S * dt)
	if running and not _was_running:
		_on_start()
	elif not running and _was_running:
		_on_stop()
	_was_running = running
	var rev01 := clampf((rpm - IDLE_RPM) / (1.0 - IDLE_RPM), 0.0, 1.0)
	# gear-change wobble (INFERRED: gear_wobble_length in 1/100 s, speed in Hz, pitch / volume as fractions)
	var wob := 0.0
	var wl := float(_set.get("gear_wobble_length", 0)) / 100.0
	if wl > 0.0 and _wobble_t < wl:
		var spd := maxf(float(_set.get("gear_wobble_speed", 0.0)), 8.0)
		wob = sin(TAU * spd * _wobble_t) * (1.0 - _wobble_t / wl)
	# loop randomisation: a slow random wander of the read pitch
	_rp_t -= dt
	if _rp_t <= 0.0:
		_rp_t = _rng.randf_range(RAND_PITCH_S.x, RAND_PITCH_S.y)
		var amt := float(engine.get("loop_rand_pitch", 0.0)) * 0.5
		_rp_target = 1.0 + _rng.randf_range(-amt, amt)
	_rp = lerpf(_rp, _rp_target, clampf(dt / 0.3, 0.0, 1.0))
	_hz = (_lo + rev01 * (_hi - _lo)) * (1.0 + wob * float(_set.get("gear_wobble_pitch", 0.0))) * _rp
	_hz_idle = (_idle_hz + (_hz / _rp - _lo)) * _rp
	_compute_gains(rev01, clutch, wob)
	_update_transmission(rev01)
	_mtx.lock()
	for i in _gain_next.size():
		_gain_pub[i] = _gain_next[i]
	_pub_hz = _hz
	_pub_hz_idle = _hz_idle
	_pub_limiter = limiter
	_pub_silent = _fade <= 0.0 and not (running and allowed)
	_mtx.unlock()

func _compute_gains(rev01: float, clutch: bool, wob: float) -> void:
	var s := _set
	var have_decel := false
	for v in _voices:
		if v["kind"] == "decel":
			have_decel = true
	var idle_w := clampf(1.0 - rev01 / IDLE_BLEND, 0.0, 1.0)
	var a := clampf(throttle_smooth / 0.25, 0.0, 1.0) if have_decel else 1.0
	# the rev banks keep playing at idle (their lowest grains), the idle loops layered on top
	# (INFERRED: with the idle banks alone the game's idle row came out 10 dB under the capture)
	var w_acc := sqrt(a) * (1.0 - idle_w * IDLE_REV_DUCK)
	var w_dec := sqrt(1.0 - a) * (1.0 - idle_w * IDLE_REV_DUCK)
	# the GranularSound's own volume and its dat22 category chain (vehicles engines: -34 dB from
	# the root, i.e. -17 dB under the in-car radio)
	var hdr: Dictionary = engine.get("header", {})
	var master := float(s.get("master_volume", 0)) / 100.0 + float(hdr.get("volume", 0)) / 100.0 \
		+ Bank.category_db(int(hdr.get("category", 0)))
	for vi in _voices.size():
		var v: Dictionary = _voices[vi]
		var ex: bool = v["exhaust"]
		var p := "exhaust" if ex else "engine"
		var db: float = float(v["base_db"]) + master + TRIM_DB + volume_db + (NPC_TRIM_DB if npc else 0.0)
		if npc:
			db += NPC_IDLE_DB * clampf(1.0 - _speed / NPC_IDLE_SPEED, 0.0, 1.0)
		db += (float(s.get(p + "_vol_pre", 0)) + float(s.get(p + "_vol_post", 0))) / 100.0
		# (GranularEngineAudioSettings exhaust_proximity_vol_post, +6 dB on the tailgater, is not
		# applied: read as "the player's own car" it took the idle row's L/R correlation from 0.80
		# to 0.42 against the game's 0.79; its condition is code)
		# INFERRED: the revs / throttle volumes are the attenuation at zero revs / throttle
		db -= (float(s.get(p + "_revs_vol_pre", 0)) + float(s.get(p + "_revs_vol_post", 0))) / 100.0 * (1.0 - rev01)
		db -= (float(s.get(p + "_throttle_vol_pre", 0)) + float(s.get(p + "_throttle_vol_post", 0))) / 100.0 * (1.0 - throttle_smooth)
		if clutch:
			db -= float(s.get(p + "_clutch_atten_post", 0)) / 100.0
		db += wob * float(s.get("gear_wobble_volume", 0.0)) * 6.0
		var w := 0.0
		match String(v["kind"]):
			"accel":
				w = w_acc
				db += float(s.get("accel_vol_pre", 0)) / 100.0
			"decel":
				w = w_dec
				db += float(s.get("decel_vol_pre", 0)) / 100.0
			"idle":
				w = idle_w
				db += (float(s.get("idle_vol_pre", 0)) + float(s.get(p + "_idle_vol_post", 0))) / 100.0
		_gain_next[vi] = w * _fade * db_to_linear(db)
		if OS.has_environment("QC_DBG_ENG") and Engine.get_process_frames() % 120 == 0:
			print("eng %s w %.2f db %.1f base %.1f master %.1f rev01 %.2f thr %.2f" % [v["role"], w, db, float(v["base_db"]), master, rev01, throttle_smooth])

# ---------------------------------------------------------------------------
# synthesis (the synth thread; synth / synth_split also run directly in tests)

func _process(delta: float) -> void:
	if _playback == null or _sleeping():
		return
	update_state(delta)

## Main-thread round 4 (11-10): the grain loop (_render_voice / _next_grain below) as a native, QcEngineSynth in
## the script VM's library (scripts/script_vm/native/src/qc_engine_synth.cpp): the same arithmetic in the same order
## and types, the same buffers sample for sample (scripts/audio/tests/test_engine_synth_native.gd). The synth thread
## was 57-116 ms a second of GDScript on the headset. QC_OLD_ENGINE_SYNTH=1 (or a library without the class): the
## script's loop. The native holds the voices' playback state; the script's v["gi"] ... are then not used.
static var OLD_SYNTH := OS.get_environment("QC_OLD_ENGINE_SYNTH") == "1"
static var synth_total_us := 0   ## every engine's synthesis time (the synth thread's; captures read it)
var _native: RefCounted = null

func _make_native() -> void:
	_native = null
	if OLD_SYNTH or not ClassDB.class_exists(&"QcEngineSynth"):
		return
	var nat: RefCounted = ClassDB.instantiate(&"QcEngineSynth")
	if nat == null:
		return
	for v in _voices:
		if int(nat.call(&"add_voice", v["pcm"], v["grains"], int(v["n"]), v["loop_next"], v["loop_lo"], v["loop_hi"],
				v["kind"] == "idle", bool(v["exhaust"]))) < 0:
			return   # (a bank the native refuses: this engine on the script's loop)
	nat.call(&"set_limiter", _limit_play, _limit_skip)
	_native = nat

## Renders n frames at the last published state: [engine banks, exhaust banks].
func synth_split(n: int) -> Array:
	var t0 := Time.get_ticks_usec()
	_mtx.lock()
	for i in _gain_pub.size():
		_gain_work[i] = _gain_pub[i]
	var hz := _pub_hz
	var hz_idle := _pub_hz_idle
	_lim_work = _pub_limiter
	_mtx.unlock()
	if _native != null:
		var parts: Array = _native.call(&"render", n, _gain_work, hz, hz_idle, _lim_work)
		synth_us += Time.get_ticks_usec() - t0
		synth_total_us += Time.get_ticks_usec() - t0
		return parts
	var be := PackedVector2Array()
	be.resize(n)
	var bx := PackedVector2Array()
	bx.resize(n)
	for vi in _voices.size():
		var v: Dictionary = _voices[vi]
		var g: float = _gain_work[vi]
		if g <= 0.00001:
			continue
		_render_voice(v, bx if bool(v["exhaust"]) else be, n, g, hz_idle if v["kind"] == "idle" else hz)
	synth_us += Time.get_ticks_usec() - t0
	synth_total_us += Time.get_ticks_usec() - t0
	return [be, bx]

## Both emitters summed (tests).
func synth(n: int) -> PackedVector2Array:
	var parts := synth_split(n)
	var a: PackedVector2Array = parts[0]
	var b: PackedVector2Array = parts[1]
	for i in n:
		a[i] += b[i]
	return a

func _render_voice(v: Dictionary, buf: PackedVector2Array, n: int, gain: float, target: float) -> void:
	var pcm: PackedFloat32Array = v["pcm"]
	var g: PackedFloat32Array = v["grains"]
	var count: int = v["n"]
	var gi: int = v["gi"]
	var pos: float = v["pos"]
	var xf_p: float = v["xf_p"]
	var xf_step: float = v["xf_step"]
	var xf_left: int = v["xf_left"]
	var xf_len: int = v["xf_len"]
	var lim: int = v["lim"]
	var idle: bool = v["kind"] == "idle"
	var last := pcm.size() - 2
	var g0 := g[gi * 2]
	var hz := g[gi * 2 + 1]
	var glen := (g[gi * 2 + 2] - g0) if gi + 1 < count else MIX_RATE / hz
	var step := target / hz
	# rev limiter: `play` grains at the top, then `skip` grains with the fuel cut (INFERRED: 15 % level)
	var cut := 1.0
	if _lim_work and not idle and _limit_play > 0 and lim >= _limit_play:
		cut = 0.15
	for k in n:
		var p := g0 + pos
		var i0 := int(p)
		var s := 0.0
		if i0 < last:
			var f := p - float(i0)
			s = pcm[i0] * (1.0 - f) + pcm[i0 + 1] * f
		if xf_left > 0:
			var j0 := int(xf_p)
			var t := float(xf_left) / float(xf_len)
			if j0 < last:
				var f2 := xf_p - float(j0)
				s = s * (1.0 - t) + (pcm[j0] * (1.0 - f2) + pcm[j0 + 1] * f2) * t
			xf_p += xf_step
			xf_left -= 1
		s *= gain * cut
		buf[k] += Vector2(s, s)
		pos += step
		if pos >= glen:
			pos -= glen
			var nxt := _next_grain(v, g, count, gi, target, idle)
			if nxt != gi + 1:
				# a jump in the recording: keep the old head running on (contiguous audio) and fade it out
				xf_p = g0 + glen + pos
				xf_step = step
				xf_len = mini(XF_MAX, maxi(int(glen * 0.25), 16))
				xf_left = xf_len
			gi = nxt
			g0 = g[gi * 2]
			hz = g[gi * 2 + 1]
			glen = (g[gi * 2 + 2] - g0) if gi + 1 < count else MIX_RATE / hz
			step = target / hz
			if _lim_work and not idle and _limit_play > 0:
				lim = (lim + 1) % (_limit_play + maxi(_limit_skip, 1))
				cut = 0.15 if lim >= _limit_play else 1.0
			else:
				lim = 0
				cut = 1.0
	v["gi"] = gi
	v["pos"] = pos
	v["xf_p"] = xf_p
	v["xf_step"] = xf_step
	v["xf_left"] = xf_left
	v["xf_len"] = xf_len
	v["lim"] = lim

## Idle banks just cycle. Rev banks: inside a granular loop whose frequency
## span covers the target, follow the loop; otherwise step one grain towards
## the target frequency (jumping straight there when far away).
static func _next_grain(v: Dictionary, g: PackedFloat32Array, count: int, gi: int, target: float, idle: bool) -> int:
	if idle:
		# the idle recording's cycles in a random order (never the same one twice running)
		var n := maxi(count - 1, 1)
		if n < 3:
			return (gi + 1) % n
		var r := randi() % (n - 1)
		return r if r < gi else r + 1
	var ln: PackedInt32Array = v["loop_next"]
	var llo: PackedFloat32Array = v["loop_lo"]
	var lhi: PackedFloat32Array = v["loop_hi"]
	if ln[gi] >= 0 and target >= llo[gi] - 0.5 and target <= lhi[gi] + 0.5:
		return ln[gi]
	var cur := g[gi * 2 + 1]
	var nx := g[mini(gi + 1, count - 2) * 2 + 1]
	# the next grain in the recording is as close to the target as this one: carry on (no jump)
	if absf(nx - target) <= absf(cur - target) + 0.25 and gi + 1 < count - 1:
		return gi + 1
	var best := 0
	var bd := INF
	for j in count - 1:
		var d := absf(g[j * 2 + 1] - target)
		if d < bd:
			bd = d
			best = j
	return best

# ---------------------------------------------------------------------------
# the engine's other sounds (vehicle_sounds.json)

static func _start_trim() -> float:
	return float(OS.get_environment("QC_START_DB")) if OS.has_environment("QC_START_DB") else START_TRIM_DB

func _on_start() -> void:
	# FITTED (capture 2026-10-13, tailgater drive row: the start, 0.5 s RMS, -27.2 dB in the game
	# against -19.5 dB here): the start sounds 8 dB down
	play_sound("ignition", false, _start_trim())
	play_sound("engine_startup", false, _start_trim())
	rpm = IDLE_RPM + _rng.randf_range(0.18, 0.32)   # INFERRED: the start flare (varies per start), settles back at FALL_PER_S
	_start_transmission()

func _on_stop() -> void:
	play_sound("engine_shutdown")
	if _trans != null:
		_trans.queue_free()
		_trans = null

## One of the engine's sound slots (engines.json "sounds"): resolved through the dat54
## graph (sound_graph.gd) and played at the vehicle; returns the first voice.
## Frontload round: a role's sound resolved ahead (its variation picked, as play_sound would) and its files read on
## workers (Bank.prefetch), so the play_sound that follows neither resolves nor reads on the main thread (the doors at
## the player's entry: driver.enter.signal, 35-63 ms on the 10-22 headset). The pick is used once.
var _sound_picks: Dictionary = {}

func prepare_sound(role: String) -> void:
	var h: String = engine.get("sounds", {}).get(role, "")
	if h.is_empty() or _sound_picks.has(role) or not FrameProbe.frontload:
		return
	var vs: Array = Graph.resolve(vehicle_sounds(), h, _rng)
	_sound_picks[role] = vs
	for v in vs:
		var f := str(v.get("file", ""))
		if f != "" and not v.get("synth", false):
			Bank.prefetch(f)

func play_sound(role: String, loop: bool = false, extra_db: float = 0.0) -> AudioStreamPlayer3D:
	var h: String = engine.get("sounds", {}).get(role, "")
	if h.is_empty() or not is_inside_tree():
		return null
	var first: AudioStreamPlayer3D = null
	var picked: Variant = _sound_picks.get(role)
	_sound_picks.erase(role)
	for v in (picked as Array if picked != null else Graph.resolve(vehicle_sounds(), h, _rng)):
		if loop:
			v["loop"] = true
		# the vehicle graphs' synth layers (dat10, rendered since round 9) read revs / load through game
		# variables we do not drive: at their defaults the transmission whine's synth played flat out
		# (+13 LUFS on the drive rows once vehicle_sounds.json was re-exported with the renders)
		if v.get("synth", false):
			continue
		v["volume_db"] = float(v["volume_db"]) + extra_db
		var p := _voice(v)
		if p != null and first == null:
			first = p
	return first

func _voice(v: Dictionary) -> AudioStreamPlayer3D:
	var file: String = v["file"]
	if file.is_empty():
		return null
	var p := AudioBuses.setup_3d(AudioStreamPlayer3D.new())
	p.bus = AudioBuses.filtered("SFX", float(v.get("lpf", 24000.0)), float(v.get("hpf", 0.0)))
	p.max_db = 0.0   # GTA's attenuation plateaus at the sound's own level (Godot's default max is +3 dB)
	p.volume_db = float(v["volume_db"]) + Bank.headroom_db(file) + TRIM_DB + volume_db
	p.pitch_scale = float(v["pitch_scale"])
	p.unit_size = _player.unit_size if _player != null else 6.0
	add_child(p)
	if _player != null and not npc:
		p.position = _player.position   # the engine bay on the seat line (round 13: the start sat 3 dB right)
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
		voice.play(0.0, float(v.get("delay_s", 0.0)))
		return p
	var s := Bank.stream(file)
	if s == null:
		p.queue_free()
		return null
	if looping and s is AudioStreamWAV:
		s = s.duplicate()
		(s as AudioStreamWAV).loop_mode = AudioStreamWAV.LOOP_FORWARD
		(s as AudioStreamWAV).loop_end = int(Bank.info(file).get("samples", 0))
	p.stream = s
	if not looping:
		p.finished.connect(p.queue_free)
	p.play()
	return p

## Transmission whine: VehicleEngineAudioSettings gear_trans_loop (its wave layer; the
## ModularSynth layer of the graph is not synthesised), pitch from gear_trans_min_pitch to
## _max_pitch (cents) over the revs, + gt_throttle_volume (mB) with the throttle (INFERRED).
var _trans_muted := false   ## master_transmission_volume at -100 dB: never started again

func _start_transmission() -> void:
	if npc or _trans != null or _trans_muted:
		return
	_trans = play_sound("gear_trans_loop", true)
	if _trans != null:
		# + VehicleEngineAudioSettings master_transmission_volume (mB): 0 on the tailgater, -500 on the
		# infernus, -10000 on the bagger (no whine on the bike); it was not applied before round 12
		var mtv := float(engine.get("engine", {}).get("master_transmission_volume", 0)) / 100.0
		_trans_base_db = _trans.volume_db + TRANS_TRIM_DB + mtv
		if mtv <= -90.0:
			_trans.queue_free()
			_trans_muted = true
			_trans = null   # (no whine: the headset's "pitch_scale on Nil" below came from here)
			return
		_trans_base_pitch = _trans.pitch_scale

func _update_transmission(rev01: float) -> void:
	if _trans == null or not is_instance_valid(_trans):
		return
	var e: Dictionary = engine.get("engine", {})
	var lo := float(e.get("gear_trans_min_pitch", 0))
	var hi := float(e.get("gear_trans_max_pitch", 0))
	# on top of the wave's header pitch (round 11 replaced it: the whine played an octave high, a
	# 400-700 Hz tone over the cabin on the headset recording 2026-10-14)
	_trans.pitch_scale = maxf(_trans_base_pitch * pow(2.0, lerpf(lo, hi, rev01) / 1200.0), 0.05)
	var gt := float(e.get("gt_throttle_volume", 0)) / 100.0
	var drive := clampf(_speed / TRANS_FULL_SPEED, 0.0, 1.0)
	_trans.volume_db = _trans_base_db - gt * (1.0 - throttle_smooth) + linear_to_db(maxf(_fade * drive, 0.0001))
