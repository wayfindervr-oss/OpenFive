extends SceneTree
## Records what our audio runtime outputs (Master bus, via AudioEffectRecord) to a WAV,
## for the numeric comparison with the real game (converter/gta5/audio_capture.py).
## Runs in real time with the Dummy driver (no sound card needed):
##   _tools\godot\Godot_v4.7.2-stable_win64_console.exe --headless --audio-driver Dummy --path . ^
##       --script res://scripts/audio/audio_render.gd -- --radio=radio_18_90s_rock --at=332000 --seconds=20 ^
##       --out=build/audio_render/radio.wav
##   ... -- --radio=radio_18_90s_rock --force=1a2b3c4d --at=93000   (song from the capture log, 93 s in)
##   ... -- --ambience=195,-934,30 --minute=840 --seconds=60 --out=build/audio_render/amb_legion.wav
##   ... -- --engine=tailgater --sweep --seconds=12 --out=build/audio_render/engine_tailgater.wav
##   ... -- --drive=tailgater --seconds=30 --out=build/audio_render/drive_tailgater.wav
##       (a GtaVehicle on a flat floor, engine started at 1.5 s, the DRIVE input script below:
##       idle, full throttle through the gears, lift off, cruise, brake, idle, a rev blip;
##       --engine-script=res://... renders with another engine script, e.g. the previous one;
##       --place=<x>,<y>,<heading>: at that GTA spot, tyres on the game's surface there;
##       --no-sfx: the engine only, without the round-6 tyre / body sounds)
##   ... -- --drive=tailgater --script=idle   (engine started at 1.5 s, then idling: aud_veh_*_idle rows)
##   ... -- --engine=tailgater --idle / --rev=<0..1> [--engine-dist=<m>]   (held revs at a distance)
##   ... -- --line=ss_ac/arm1:ARM1_DEAA_01[:phone]   (one scripted speech line, GtaSpeechPlayer)
##   ... -- --ambience=... --weather=RAIN [--wind=<m/s>]   (+ rain / wind: GtaWeatherAudio, the
##       weather's Rain / WindMin..Max from the game's weather.xml via the timecycle)
##   ... -- --walk=<x>,<y>,<z feet | g = the surface grid's>,<heading> [--character=michael]   (first-person walk at
##       1.5 m/s along the GTA heading: footsteps on the surfaces under it, GtaFootsteps)

const Radio := preload("res://scripts/audio/radio_station.gd")
const Ambience := preload("res://scripts/audio/ambient_zones.gd")
const StreamKeeper := preload("res://scripts/audio/stream_keeper.gd")
const EngineAudio := preload("res://scripts/audio/engine_granular.gd")
const WeatherAudio := preload("res://scripts/audio/weather_audio.gd")
const Footsteps := preload("res://scripts/audio/footsteps.gd")
const WALK_SPEED := 1.5   ## the capture's TASK_GO_STRAIGHT_TO_COORD move blend 1 (walk), INFERRED speed

var _rec: AudioEffectRecord
var _until := 0
var _start := 0
var _out := "build/audio_render/out.wav"
var _engine: Node = null
var _sweep := false
var _seconds := 10.0
# audio clock: a silent generator stream; frames it has consumed = time the mixer has rendered
var _clock_pb: AudioStreamGeneratorPlayback
var _pushed := 0
var _buf_frames := 0
var _clock_player: AudioStreamPlayer
var _drive: Node = null          # --drive: the GtaVehicle
var _drive_log: Array = []
var _hold_revs := -1.0
var _drive_script: Array = DRIVE
var _pre_ms := 0
var _recording := false
var _walker: Node3D = null
var _walk_dir := Vector3.ZERO
var _walk_from := Vector3.ZERO
var _cam: Camera3D = null
var _footsteps: Node = null
var _place: PackedStringArray = []
## --rpm-log=<capture row _log.csv>: the engine replays the game's own rpm / throttle / speed
## (50 ms rows) at recording time; before the recording, the first row
var _rpm_log: Array = []
## --population[=<engines>]: the step-5 peds and traffic around the listener (the game build's
## Population, its random seeds re-drawn per run), the traffic heard through GtaAudio.update_traffic
## (NPC engines + road noise on the <engines> nearest cars, default TRAFFIC_ENGINES_RENDER)
var _pop: Node = null
var _pop_engines := 0
var _pop_t := 0.0
var _pop_seeded := false
var _dbg_last := -999999
var _engines_data: Dictionary = {}
const TRAFFIC_ENGINES_RENDER := 8
const TRAFFIC_RANGE_RENDER := 150.0
var args_has_no_sfx := false   ## --no-sfx: engine only (the round-5 comparison)
## --drive input script: [t_start s, throttle, brake] (engine started at 1.5 s)
const DRIVE := [[0.0, 0.0, 0.0], [4.0, 1.0, 0.0], [14.0, 0.0, 0.0], [17.0, 0.5, 0.0], [21.0, 0.0, 1.0],
	[25.0, 0.0, 0.0], [27.0, 1.0, 0.0], [27.6, 0.0, 0.0]]

func audio_ms() -> int:
	if _clock_pb == null:
		return 0
	var queued := _buf_frames - _clock_pb.get_frames_available()
	return int(float(_pushed - queued) * 1000.0 / AudioServer.get_mix_rate())

func _init() -> void:
	var args := {}
	for a in OS.get_cmdline_user_args():
		var kv := a.trim_prefix("--").split("=", true, 1)
		args[kv[0]] = kv[1] if kv.size() > 1 else "1"
	_seconds = float(args.get("seconds", "10"))
	load("res://scripts/audio/surfaces.gd").sync = true   # offline: tiles load at once (deterministic)
	_out = args.get("out", _out)
	_rec = AudioEffectRecord.new()
	AudioBuses.ensure_limiter()   # the recording is taken after the master limiter, as heard
	AudioServer.add_bus_effect(0, _rec)
	var cam := Camera3D.new()
	root.add_child.call_deferred(cam)
	var gen := AudioStreamGenerator.new()
	gen.mix_rate = AudioServer.get_mix_rate()
	gen.buffer_length = 0.25
	_clock_player = AudioStreamPlayer.new()
	_clock_player.stream = gen
	StreamKeeper.guard(_clock_player)
	_clock_player.volume_db = -80.0
	root.add_child.call_deferred(_clock_player)
	if args.has("radio"):
		var r := Radio.new()
		root.add_child.call_deferred(r)
		r.setup(Radio.load_manifest(), args["radio"], int(args.get("seed", "1")), int(args.get("hour", "12")))
		# the game's radio level (category chain; --incar: in a vehicle; --raw: the samples as stored)
		if not args.has("raw"):
			r.volume_db = load("res://scripts/audio/gta_audio_bank.gd").radio_db(args.has("incar"))
		r.clock = audio_ms
		if args.has("force"):  # --force=<track sound hash hex>  (from the capture's _radio.csv)
			r.forced_sound = ("0x" + String(args["force"])).hex_to_int()
			# --force-seq=<hash>,<hash>...: what the game played after it (the log's later tracks)
			if args.has("force-seq"):
				for hx in String(args["force-seq"]).split(",", false):
					r.forced_after.append(("0x" + hx).hex_to_int())
			r._reset()
		# the station runs through the pre-roll, so the recording starts at --at
		r.start.call_deferred(maxi(int(args.get("at", "0")) - int(float(args.get("preroll", "0")) * 1000.0), 0))
	if args.has("ambience"):
		var p: PackedStringArray = args["ambience"].split(",")
		cam.position = Ambience.gta_to_godot([float(p[0]), float(p[1]), float(p[2])])
		var amb := Ambience.new()
		amb.listener = cam
		amb.minute_of_day = int(args.get("minute", "840"))
		root.add_child.call_deferred(amb)
	_cam = cam
	if args.has("weather"):
		var wa: Node = WeatherAudio.new()
		var wn := String(args["weather"]).to_upper()
		var tc: Object = load("res://scripts/world/quest_timecycle.gd").new()
		var rain := 0.0
		var wind := 0.0
		if tc.call("load_file"):
			rain = float(tc.call("param", wn, "Rain", 0.0))
			wind = lerpf(float(tc.call("param", wn, "WindMin", 0.0)), float(tc.call("param", wn, "WindMax", 0.0)), 0.5)
		if args.has("wind"):
			wind = clampf(float(args["wind"]) / 12.0, 0.0, 1.0)   # SET_WIND_SPEED m/s, 12 = the game's maximum
		wa.set("cur", wn.to_lower())
		wa.set("nxt", wn.to_lower())
		wa.set("rain", rain)
		wa.set("wind", wind)
		wa.set("wetness", 1.0 if rain > 0.0 else 0.0)
		root.add_child.call_deferred(wa)
		print("audio_render: weather %s rain %.2f wind %.2f" % [wn, rain, wind])
	if args.has("walk"):
		var q: PackedStringArray = String(args["walk"]).split(",")
		_walker = Node3D.new()
		var fz := float(q[2]) if q[2] != "g" else float(load("res://scripts/audio/surfaces.gd").height_at(float(q[0]), float(q[1])))
		var start := Ambience.gta_to_godot([float(q[0]), float(q[1]), fz])
		var hd := deg_to_rad(float(q[3]))
		_walk_dir = Ambience.gta_to_godot([-sin(hd), cos(hd), 0.0]).normalized()
		_walk_from = start
		_walker.position = start
		root.add_child.call_deferred(_walker)
		var fs: Node = Footsteps.new()
		_footsteps = fs
		fs.set("player", _walker)
		fs.set("character", String(args.get("character", "michael")))
		root.add_child.call_deferred(fs)
	var eng_script: Script = load(args["engine-script"]) if args.has("engine-script") else EngineAudio
	if args.has("engine"):
		var e: Node = eng_script.new()
		root.add_child.call_deferred(e)
		e.setup.call_deferred(EngineAudio.load_engines(), args["engine"], args.has("npc"))
		_engine = e
		_sweep = args.has("sweep")
		if args.has("idle"):
			_hold_revs = 0.0
		if args.has("rev"):
			_hold_revs = float(args["rev"])
		# the engine at the listening spot (the --ambience point when given), the listener behind it
		var base := cam.position
		e.position = base
		cam.position = base + Vector3(0, 0, float(args.get("engine-dist", "5")))
		if args.has("seat"):
			# --seat: the listener at the driver's head of a car at the engine node (as --drive's:
			# the engine emitter ahead of it, the exhaust behind; a parked car with the player in it)
			cam.position = base + Vector3(-0.4, 1.1, 0.2)
	if args.get("script", "") == "idle":
		_drive_script = [[0.0, 0.0, 0.0]]
	if args.has("line"):
		var lp: PackedStringArray = String(args["line"]).split(":")
		var sp: Node = load("res://scripts/audio/speech_player.gd").new()
		root.add_child.call_deferred(sp)
		(func() -> void:
			var secs: float = sp.call("play_line", {"awc": lp[0], "filename": lp[1], "phone": lp.size() > 2 and lp[2] == "phone"})
			print("audio_render: line %s %.2f s" % [lp[1], secs])).call_deferred()
	args_has_no_sfx = args.has("no-sfx")
	if args.has("population"):
		var pop: Node = load("res://scripts/population/population.gd").new()
		pop.name = "Population"
		pop.set("camera", cam)
		pop.set("run_while_loading", true)
		pop.set("hour_override", float(args.get("minute", "840")) / 60.0)
		root.add_child.call_deferred(pop)
		_pop = pop
		# --population: the game build's traffic tiers; --population=<n>: n full engines within 150 m
		_pop_engines = int(args["population"]) if String(args["population"]) != "1" else 0
		_engines_data = EngineAudio.load_engines()
	if args.has("rpm-log"):
		_load_rpm_log(String(args["rpm-log"]))
	if args.has("place"):
		_place = String(args["place"]).split(",")
	if args.has("sfx"):
		_parse_sfx(String(args["sfx"]))
	if args.has("drive"):
		_setup_drive(args["drive"], eng_script, cam)
	# --preroll=<s>: the scene runs this long before the recording starts (ambience rules have
	# fired, loops are running, an engine already started has settled), as the capture rows start
	# a few seconds after their setup; every scripted timeline counts from the recording's start
	_pre_ms = int(float(args.get("preroll", "0")) * 1000.0)
	_start = 0
	_until = int(_seconds * 1000.0)

func _process(_d: float) -> bool:
	if _clock_pb == null:
		if not _clock_player.is_inside_tree():
			return false
		_clock_player.play()
		_clock_pb = _clock_player.get_stream_playback()
		_buf_frames = _clock_pb.get_frames_available()
	if _clock_pb != null:
		var n := _clock_pb.get_frames_available()
		if n > 0:
			var z := PackedVector2Array()
			z.resize(n)
			_clock_pb.push_buffer(z)
			_pushed += n
	var now := audio_ms() - _pre_ms   # recording time (negative during the pre-roll)
	if OS.has_environment("QC_DBG_PROG") and now / 2000 != _dbg_last:
		_dbg_last = now / 2000
		print("prog %d ms, wall %d ms, frames avail %d" % [now, Time.get_ticks_msec(), _clock_pb.get_frames_available() if _clock_pb != null else -1])
	if not _recording and now >= 0 and _clock_pb != null:
		_recording = true
		_rec.set_recording_active(true)
	if _walker != null and _walker.is_inside_tree():
		# walking starts after 1 s (the capture's settle), first-person listener at 1.6 m
		var t := maxf((now - _start) / 1000.0 - 1.0, 0.0)
		_walker.global_position = _walk_from + _walk_dir * WALK_SPEED * t
		_cam.global_position = _walker.global_position + Vector3(0, 1.6, 0)
	if _drive != null:
		_drive_inputs((now - _start) / 1000.0)
	while not _sfx.is_empty() and now >= int(_sfx[0][0]) and _cam != null and _cam.is_inside_tree():
		var t0 := Time.get_ticks_usec()
		_fire_sfx(_sfx.pop_front())
		_sfx_us += Time.get_ticks_usec() - t0
		_sfx_n += 1
		if OS.has_environment("QC_DBG_SFX_CPU"):
			print("sfx event %d: %.2f ms" % [_sfx_n, (Time.get_ticks_usec() - t0) / 1000.0])
	if _sfx_node != null:
		var pool: Node = root.get_node_or_null("GtaSoundPool")
		if pool != null:
			var n := 0
			for c in pool.get_children():
				if c.call("is_playing"):
					n += 1
			_play_peak = maxi(_play_peak, n)
	if _pop != null:
		_update_population(_d)
	if not _rpm_log.is_empty():
		_replay_rpm((now - _start) / 1000.0)
	if _engine != null and _hold_revs >= 0.0:
		_engine.set("revs", _hold_revs)
		_engine.set("throttle", 1.0 if _hold_revs > 0.0 else 0.0)
	if _engine != null and _sweep:
		# idle 2 s, rise to the limiter over 6 s, fall back over the rest
		var t := (now - _start) / 1000.0
		var r := 0.0
		if t > 2.0:
			r = clampf((t - 2.0) / 6.0, 0.0, 1.0) if t < 8.0 else clampf(1.0 - (t - 8.0) / maxf(_seconds - 8.0, 1.0), 0.0, 1.0)
		_engine.set("revs", r)
	if now < _until:
		return false
	_rec.set_recording_active(false)
	var wav := _rec.get_recording()
	var path := ProjectSettings.globalize_path("res://" + _out) if not _out.contains(":") else _out
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	if wav == null:
		push_error("audio_render: nothing recorded")
		return true
	wav.save_to_wav(path)
	print("audio_render: %.1f s -> %s" % [wav.get_length(), path])
	if _pop != null and _pop.get("traffic") != null:
		var n_cars := 0
		var n_eng := 0
		for c in (_pop.get("traffic") as Node).get_children():
			if c is GtaVehicle and c.visible:
				n_cars += 1
				if OS.has_environment("QC_DBG_POP"):
					print("  car ", c.model_name, " d ", (c as Node3D).global_position.distance_to(_cam.global_position), " pm ", c.process_mode, " eng ", _engines_data.has(str(c.model_name)))
				if c.get_node_or_null("EngineAudio") != null:
					n_eng += 1
				if c.get_node_or_null("EngineDistant") != null:
					n_eng += 1000   # (distant loops counted in thousands)
		print("audio_render: traffic %d cars, %d with engines at the end" % [n_cars, n_eng])
	if _footsteps != null:
		print("audio_render: %d footsteps" % int(_footsteps.get("steps")))
	var pool: Node = root.get_node_or_null("GtaSoundPool")
	if pool != null:
		var sv: Script = load("res://scripts/audio/sound_voice.gd")
		print("audio_render: one-shot pool %d players, %d take-overs, %d nodes under root, %d enveloped voices at most, playing at most %d" % [
			pool.get_child_count(), int(sv.pool_steals), root.get_child_count(), int(sv.timed_peak), _play_peak])
	if _sfx_us > 0:
		print("audio_render: SFX triggers %.2f ms CPU in all (%d events)" % [_sfx_us / 1000.0, _sfx_n])
	if _engine != null and "synth_us" in _engine:
		print("audio_render: engine synthesis %.1f ms CPU per second of audio" % [float(_engine.get("synth_us")) / 1000.0 / _seconds])
	if _drive != null:
		var f := FileAccess.open(path.get_basename() + "_drive.csv", FileAccess.WRITE)
		f.store_line("t,throttle,brake,speed,gear,rev_frac,engine_rpm,engine_throttle,synth_ms")
		for r in _drive_log:
			f.store_line(",".join(r))
		var eng: Node = _drive.get_node_or_null("EngineAudio")
		if eng != null and "synth_us" in eng:
			print("audio_render: engine synthesis %.1f ms CPU per second of audio" % [float(eng.get("synth_us")) / 1000.0 / _seconds])
	# Everything is written: leave without the engine's teardown. With a station's streams, the
	# population's pooled cars and the engines' worker tasks alive, Godot's shutdown either crashed
	# (SIGSEGV after the save) or hung for good - the round-10 "render hang" was this exit, not the
	# render (round 11: the radio_11 row recorded its 60 s in 81 s wall time, then never exited).
	print("audio_render: done")
	OS.kill(OS.get_process_id())
	return true

## --sfx=<event>[@<t s>][;<event>@<t s>...]: round-13 one-shot SFX at recording times (the listener is the
## camera: --ambience=<x,y,z> places it). Events (n = count, gap = s between them):
##   shot:<WEAPON>:<n>:<gap>          the player's own gun (flat); a gap at the weapon's rate is a burst
##   npcshot:<WEAPON>:<n>:<gap>:<m>   someone else's, m metres ahead
##   miss:<WEAPON>:<n>:<gap>:<m>      someone else's shot from m metres ahead missing the listener (whizz + impact)
##   reload:<WEAPON>[:empty]  dry:<WEAPON>  shell:<WEAPON>:<n>:<gap>  impact:<material|"">:<n>:<gap>:<WEAPON>
##   explosion:<EXP_TAG>:<m>
##   crash:<model>:<impact m/s>:<m>   door:<model>:open|close|boot_open|boot_close:<m>
##   scrape:<model>:<speed m/s>:<seconds>:<m>
var _sfx: Array = []
var _sfx_node: Node3D = null
var _sfx_us := 0
var _sfx_n := 0
var _play_peak := 0
var _scrape: Dictionary = {}

func _parse_sfx(spec: String) -> void:
	for part in spec.split(";", false):
		var t := 0.0
		var ev := part
		if part.contains("@"):
			ev = part.get_slice("@", 0)
			t = float(part.get_slice("@", 1))
		var f := ev.split(":")
		var n := int(f[2]) if f.size() > 2 and f[0] in ["shot", "npcshot", "miss", "shell", "impact"] else 1
		var gap := float(f[3]) if f.size() > 3 and f[0] in ["shot", "npcshot", "miss", "shell", "impact"] else 0.0
		for i in n:
			_sfx.append([int((t + gap * i) * 1000.0), f])
	_sfx.sort_custom(func(a: Array, b: Array) -> bool: return int(a[0]) < int(b[0]))
	# as the game does on equip (HeldWeapon.setup): the tables in, each weapon's waves prefetched
	WeaponAudio.load_async()
	for e in _sfx:
		var f: PackedStringArray = e[1]
		if f.size() > 1 and f[1].begins_with("WEAPON_"):
			WeaponAudio.warm(WeaponData.get_info(f[1]), f[1])

func _fire_sfx(e: Array) -> void:
	var f: PackedStringArray = e[1]
	if _sfx_node == null:
		_sfx_node = Node3D.new()
		_sfx_node.name = "SfxGun"
		root.add_child(_sfx_node)
	_sfx_node.global_position = _cam.global_position + Vector3(0.25, -0.2, -0.5)
	var ahead := func(m: float) -> Vector3: return _cam.global_position + Vector3(0, -0.3, -m)
	var info: Dictionary = WeaponData.get_info(f[1]) if f.size() > 1 and f[1].begins_with("WEAPON_") else {}
	match f[0]:
		"shot":
			WeaponAudio.play_fire(_sfx_node, info, _sfx_node.global_position, false, true)
		"npcshot":
			WeaponAudio.play_fire(root, info, ahead.call(float(f[4]) if f.size() > 4 else 15.0))
		"miss":
			var from: Vector3 = ahead.call(float(f[4]) if f.size() > 4 else 15.0) + Vector3(0, 0.3, 0)
			WeaponAudio.play_fire(root, info, from)
			WeaponAudio.npc_miss(_sfx_node, info, from, _cam.global_position, 0.8)
		"reload":
			WeaponAudio.play_reload(_sfx_node, f[1], WeaponData.reload_seconds(info) if WeaponData.reload_seconds(info) > 0.0 else 2.0,
				f.size() > 2 and f[2] == "empty")
		"dry":
			WeaponAudio.play_dry(_sfx_node, info)
		"shell":
			var p: Vector3 = _cam.global_position + Vector3(0.6, -1.6, -0.3)
			WeaponAudio.play_shell(_sfx_node, info, p, 0, 2.5)
			get_root_timer(0.18, func() -> void: WeaponAudio.play_shell(_sfx_node, info, p, 1, 1.2))
			get_root_timer(0.33, func() -> void: WeaponAudio.play_shell(_sfx_node, info, p, 2, 0.6))
		"impact":
			var wi: Dictionary = WeaponData.get_info(f[4]) if f.size() > 4 else {}
			WeaponAudio.play_impact(_sfx_node, wi, ahead.call(6.0), f[1])
		"explosion":
			WeaponAudio.play_explosion(_sfx_node, f[1], ahead.call(float(f[2]) if f.size() > 2 else 20.0))
		"crash":
			GtaVehicleSfx.play_crash_at(_sfx_node, f[1], ahead.call(float(f[3]) if f.size() > 3 else 4.0), float(f[2]), 0.0)
		"door":
			GtaVehicleSfx.play_car_sound_at(_sfx_node, f[1], f[2], ahead.call(float(f[3]) if f.size() > 3 else 2.0))
		"scrape":
			GtaVehicleSfx.play_scrape_test(_sfx_node, f[1], float(f[2]), float(f[3]), ahead.call(float(f[4]) if f.size() > 4 else 3.0))

func get_root_timer(s: float, cb: Callable) -> void:
	create_timer(s).timeout.connect(cb)

func _update_population(dt: float) -> void:
	_pop_t -= dt
	if _pop_t > 0.0:
		return
	_pop_t = 0.25
	var tr: Variant = _pop.get("traffic")
	if tr == null or not is_instance_valid(tr):
		return
	if not _pop_seeded:
		# the population's fixed seeds (traffic 23, peds 11) re-drawn: no two renders alike
		_pop_seeded = true
		(tr.get("rng") as RandomNumberGenerator).randomize()
		var pd: Variant = _pop.get("peds")
		if pd != null and "rng" in pd:
			(pd.get("rng") as RandomNumberGenerator).randomize()
	var ga: Script = load("res://scripts/audio/gta_audio.gd")
	if _pop_engines > 0:
		ga.update_traffic(tr, _cam.global_position, _engines_data, _pop_engines, TRAFFIC_RANGE_RENDER)
	else:
		# the game build's tiers (what the headset plays): full engines near, distant loops beyond
		ga.update_traffic(tr, _cam.global_position, _engines_data, ga.TRAFFIC_ENGINES, ga.TRAFFIC_RANGE, null,
			ga.TRAFFIC_DISTANT, ga.TRAFFIC_DISTANT_RANGE)

func _load_rpm_log(path: String) -> void:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		push_error("audio_render: no rpm log " + path)
		return
	var cols: PackedStringArray = []
	while not f.eof_reached():
		var line := f.get_line().strip_edges()
		if line.is_empty() or line.begins_with("#"):
			continue
		var c := line.split(",")
		if cols.is_empty():
			cols = c
			continue
		var row := {}
		for i in mini(c.size(), cols.size()):
			row[cols[i]] = c[i]
		_rpm_log.append([float(row.get("t_ms", "0")) / 1000.0, float(row.get("rpm", "0")),
			float(row.get("throttle", "0")), float(row.get("speed", "0"))])
	print("audio_render: rpm log %d rows" % _rpm_log.size())

func _replay_rpm(t: float) -> void:
	var eng: Node = _engine
	if eng == null and _drive != null:
		eng = _drive.get_node_or_null("EngineAudio")
	if eng == null or not ("log_rpm" in eng):
		return
	var row: Array = _rpm_log[0]
	for r in _rpm_log:
		if float(r[0]) <= t:
			row = r
		else:
			break
	eng.set("log_rpm", float(row[1]))
	eng.set("log_throttle", float(row[2]))
	eng.set("log_speed", absf(float(row[3])))

func _setup_drive(model: String, eng_script: Script, cam: Camera3D) -> void:
	var floor_body := StaticBody3D.new()
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(4000, 1, 4000)
	shape.shape = box
	floor_body.add_child(shape)
	# --place=<x>,<y>,<heading>: the drive happens at that GTA spot (the capture row's), so the
	# surface under the tyres is the game's there; the floor sits at the surface grid's height
	var origin := Vector3.ZERO
	var yaw := 0.0
	if _place.size() >= 3:
		var gz: float = load("res://scripts/audio/surfaces.gd").height_at(float(_place[0]), float(_place[1]))
		origin = Ambience.gta_to_godot([float(_place[0]), float(_place[1]), 0.0 if is_nan(gz) else gz])
		yaw = deg_to_rad(float(_place[2]))
	floor_body.position = origin + Vector3(0, -0.5, 0)
	root.add_child.call_deferred(floor_body)
	var v := GtaVehicle.new()
	v.name = "Vehicle"
	_drive = v
	var spawn := func() -> void:
		root.add_child(v)
		if not v.spawn(model):
			push_error("audio_render: no vehicle " + model)
			return
		v.global_position = origin + Vector3(0, 1.0, 0)
		v.rotation.y = yaw   # GTA heading (0 north, + to the left) = Godot yaw about +Y
		var e: Node = eng_script.new()
		e.name = "EngineAudio"
		v.add_child(e)
		e.setup(EngineAudio.load_engines(), model)
		if not args_has_no_sfx:
			var fx: Node = load("res://scripts/audio/vehicle_sfx.gd").new()
			fx.name = "VehicleSfx"
			v.add_child(fx)
			fx.call("setup", v, model, false)
		# the listener sits at the driver's head (the player's view while driving)
		cam.reparent(v, false)
		cam.position = Vector3(-0.4, 1.1, 0.2)
		cam.make_current()   # the listener (a vehicle model can bring cameras of its own)
	spawn.call_deferred()

func _drive_inputs(t: float) -> void:
	var v := _drive as GtaVehicle
	if v == null or not v.is_inside_tree() or v.hd == null:
		return
	if OS.has_environment("QC_DBG_PAN") and _drive_log.size() == 40:
		var e: Node3D = v.get_node_or_null("EngineAudio")
		var vc := get_root().get_viewport().get_camera_3d()
		print("dbg cam ", vc.name, " ", vc.global_position, " fwd ", -vc.global_basis.z, " right ", vc.global_basis.x)
		print("dbg engine in cam ", vc.to_local(e.get_node("Engine").global_position), " exhaust in cam ", vc.to_local(e.get_node("Exhaust").global_position))
	var thr := 0.0
	var brk := 0.0
	for row in _drive_script:
		if t >= float(row[0]):
			thr = float(row[1])
			brk = float(row[2])
	if brk > 0.0 and absf(v.speed) < 0.5:
		brk = 0.0   # stopped: let go (brake at a standstill would select reverse)
	v.rider = t >= 1.5
	v.throttle = thr
	v.brake = brk
	v.steer = 0.0
	var eng: Node = v.get_node_or_null("EngineAudio")
	if _drive_log.size() < int(t * 20.0):
		_drive_log.append(["%.2f" % t, "%.2f" % thr, "%.2f" % brk, "%.2f" % v.speed, str(v.gear + 1), "%.3f" % v.rev_frac,
			"%.3f" % float(eng.get("rpm") if eng != null and "rpm" in eng else 0.0),
			"%.2f" % float(eng.get("throttle_smooth") if eng != null and "throttle_smooth" in eng else 0.0),
			"%.1f" % (float(eng.get("synth_us")) / 1000.0 if eng != null and "synth_us" in eng else 0.0)])
