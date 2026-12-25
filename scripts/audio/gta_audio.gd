class_name GtaAudio
extends Node
## Audio bootstrap (added by main.gd, see scripts/audio/proposals/main_audio.patch):
## mounts the audio pack, starts world ambience around the listener, the radio
## on request (`--radio=radio_18_90s_rock`), engine sound on vehicles, and the car radio
## with the game's station switching:
##
## * Car radio: a station plays while the player is in a vehicle; each vehicle keeps its
##   station (the pause menu's favourite, else one at random, on first entry; then the
##   player's last pick in that vehicle).
## * Switching (seated in a vehicle). Headset: flick the RIGHT thumbstick right / left =
##   next / previous station (the game's next / previous order: RadioStationSettings
##   wheel_position; quick-select display of the game's radio wheel: icon + name); hold
##   the right thumbstick out (0.3 s) = the radio wheel opens, the stick's direction picks
##   a station, letting go tunes to it (the game's hold-to-open wheel). The right stick is
##   free while seated (turning is off; steering is the left stick). Desktop: "." / ","
##   next / previous, hold Q for the wheel ("." / "," move the pick, release Q tunes).
## * The wheel: GtaRadioWheel (hud.gfx's own HUD_RADIO_STATIONS_WHEEL) on a panel 1.2 m
##   ahead of the head in VR, locked to the vehicle cabin while shown (the game draws it flat
##   at the screen centre).
## * Traffic engines: the NPC granular banks on the nearest running traffic vehicles
##   (TRAFFIC_ENGINES = 2 within 35 m), as the game plays NPC engines.
## * Round 6: every engine gets its GtaVehicleSfx (tyre roll / skids by surface, suspension,
##   impacts, horn, NPC road noise); GtaFootsteps for the player and the nearest peds;
##   GtaWeatherAudio (rain, wind) from the weather node; the retune sound (RADIO_SOUNDSET
##   change_station, its dat10 synth rendered by the converter) on every station change.
##   Horn: hold the LEFT thumbstick click while seated (the game's pad horn is L3 too);
##   desktop: hold J.
## * Self Radio (GtaSelfRadio, RADIO_19_USER): the player's own MP3s (GtaUserMusic), on the
##   wheel after the game's stations once a scan found music; Auto-Scan for Music (on by
##   default here) scans at start. Skip track (Sequential / Random modes): flick the RIGHT
##   thumbstick up / down = next / previous track; desktop "=" / "-" (the PC game's keys).

const Bank := preload("res://scripts/audio/gta_audio_bank.gd")
const Radio := preload("res://scripts/audio/radio_station.gd")
const Ambience := preload("res://scripts/audio/ambient_zones.gd")
const EngineAudio := preload("res://scripts/audio/engine_granular.gd")
const Wheel := preload("res://scripts/audio/radio_wheel.gd")
const VehicleSfx := preload("res://scripts/audio/vehicle_sfx.gd")
const EngineDistant := preload("res://scripts/audio/engine_distant.gd")
const Footsteps := preload("res://scripts/audio/footsteps.gd")
const WeatherAudio := preload("res://scripts/audio/weather_audio.gd")
const Voice := preload("res://scripts/audio/sound_voice.gd")
const SelfRadio := preload("res://scripts/audio/self_radio.gd")
const UserMusic := preload("res://scripts/audio/user_music.gd")
const PACK_CANDIDATES := [
	"user://questcity_audio.pck",
	"/sdcard/Android/data/com.questcity.game/files/questcity_audio.pck",
]
const RADIO_OFF := "MO_RADOFF"
const FLICK_S := 0.3             ## stick out shorter than this: next / previous; longer: the wheel
const STICK_OUT := 0.65
const STICK_IN := 0.3
const TRAFFIC_ENGINES := 2       ## Quest budget: ~23 ms CPU per second of audio each (worker threads, desktop)
const TRAFFIC_RANGE := 35.0
## the cheap distant-engine loops (GtaEngineDistant) on the next cars out to TRAFFIC_DISTANT_RANGE
const TRAFFIC_DISTANT := 12
const TRAFFIC_DISTANT_RANGE := 150.0

var listener: Node3D = null
var radio: Node = null
var ambience: Node3D = null
var _engines: Dictionary = {}
## Session-wide radio clock: every station keeps running while not tuned in, as in the game.
static var radio_epoch_offset_ms := randi() % (6 * 3600 * 1000)

## station key (radio_01_class_rock ..) the radio plays, "" = off
var station := ""
var wheel: Wheel = null
var wheel_panel: Node3D = null
var _driver: Node = null
var _player: Node = null
var _vehicle_station: Dictionary = {}   # GtaVehicle -> station key ("" = radio off)
var _stick_t := -1.0
var _stick_pick := -1
var _key_wheel := false
var _traffic: Node = null
var _traffic_t := 0.0
var _hook_t := 0.0

static func radio_clock_ms() -> int:
	return Time.get_ticks_msec() + radio_epoch_offset_ms

## Phantom sounds round: a small delta over the 8 GB audio pack (today ambient.json with the emitters' alarm field;
## converter/gta5/audio_ambient.py --patch-alarms, then pack_dir.gd --src), mounted over it when present.
const DELTA_CANDIDATES := [
	"user://questcity_audio_delta.pck",
	"/sdcard/Android/data/com.questcity.game/files/questcity_audio_delta.pck",
]

static func mount_pack() -> bool:
	if Bank.available() and not OS.has_feature("template"):
		return true  # running from the project: gamedata/audio is already in res://
	for p in PACK_CANDIDATES:
		if FileAccess.file_exists(p) and ProjectSettings.load_resource_pack(p):
			print("[audio] mounted ", p)
			for dp in DELTA_CANDIDATES:
				if FileAccess.file_exists(dp) and ProjectSettings.load_resource_pack(dp):
					print("[audio] mounted ", dp)
					break
			return true
	print("[audio] no audio pack (build it with scripts/audio/pack_audio.gd)")
	return false

## The listed stations in the game's wheel order (RadioStationSettings wheel_position).
## Stability round 14: the list is built once per Self Radio state. It parsed radio.json (1.1 MB) at every call, and
## _follow_playing calls it every frame while the wheel or its quick-select display is up (through _current_index):
## the 10-21 headset session's "audio" 80-90 ms in every frame for minutes, 375-410 ms at each station step.
static var _wheel_cache: Array = []
static var _wheel_cache_self := false

static func wheel_stations() -> Array:
	var self_radio := UserMusic.get_library().has_station()
	if not _wheel_cache.is_empty() and _wheel_cache_self == self_radio:
		return _wheel_cache
	var out: Array = []
	for s in manifest().get("stations", []):
		if not bool(s.get("hidden", false)) and str(s["key"]).begins_with("radio_"):
			out.append(s)
	# Self Radio: no RadioStationSettings in the data (the game makes it in code), listed only
	# while the player's music folder has music (as in the game)
	if self_radio:
		out.append({"key": SelfRadio.KEY, "name": SelfRadio.NAME, "wheel": SelfRadio.WHEEL_POSITION})
	out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return int(a.get("wheel", 0)) < int(b.get("wheel", 0)))
	_wheel_cache = out
	_wheel_cache_self = self_radio
	_wheel_keys = PackedStringArray()
	return out

## The radio wheel's entries: radio off first (the wheel's top), then the stations.
static func wheel_station_names() -> PackedStringArray:
	var out := PackedStringArray([RADIO_OFF])
	for s in wheel_stations():
		out.append(str(s.get("name", str(s["key"]).to_upper())))
	return out

static var _wheel_keys := PackedStringArray()

static func wheel_station_keys() -> PackedStringArray:
	var st := wheel_stations()
	if not _wheel_keys.is_empty():
		return _wheel_keys
	var out := PackedStringArray([""])
	for s in st:
		out.append(str(s["key"]))
	_wheel_keys = out
	return out

## radio.json, parsed once (on a worker from _ready: its first parse on the main thread is ~80 ms on the headset).
static var _manifest_task := -1
static var _manifest_out: Dictionary = {}

static func manifest() -> Dictionary:
	if _radio_manifest.is_empty():
		if _manifest_task >= 0:
			if WorkerThreadPool.is_task_completed(_manifest_task):
				FrameProbe.wait_task(_manifest_task, "radio_manifest")
				_radio_manifest = _manifest_out
			else:
				TaskReaper.adopt([_manifest_task] as Array[int])   # (still queued: read here rather than wait)
			_manifest_task = -1
		if _radio_manifest.is_empty():
			_radio_manifest = Radio.load_manifest()
	return _radio_manifest

static func _warm_manifest() -> void:
	if not _radio_manifest.is_empty() or _manifest_task >= 0:
		return
	_manifest_task = LoaderWatch.add_task(func() -> void: _manifest_out = Radio.load_manifest(), false, "radio manifest")

func _ready() -> void:
	if not mount_pack():
		return
	_warm_manifest()
	_prefetch_retune.call_deferred()
	var args := OS.get_cmdline_user_args()
	if not "--no-ambience" in args:
		ambience = Ambience.new()
		ambience.name = "Ambience"
		ambience.listener = listener
		add_child(ambience)
	for a in args:
		if a.begins_with("--radio="):
			tune(a.trim_prefix("--radio="))
	_engines = EngineAudio.load_engines()
	_setup_user_music()
	footsteps = Footsteps.new()
	footsteps.name = "Footsteps"
	add_child(footsteps)
	weather_audio = WeatherAudio.new()
	weather_audio.name = "Weather"
	add_child(weather_audio)

var footsteps: Node = null
var weather_audio: Node = null
var _ped_t := 0.0

## The game clock: QuestWorld.weather.game_minutes (scripts/world/quest_weather.gd) when the
## streamed world is up; `clock_minutes` lets a caller drive it otherwise.
var clock_minutes := -1.0

func game_minute() -> int:
	if clock_minutes >= 0.0:
		return int(clock_minutes) % 1440
	var w := get_parent().get_node_or_null("QuestWorld") if get_parent() != null else null
	var weather: Variant = w.get("weather") if w != null else null
	if weather != null and is_instance_valid(weather):
		return int(float(weather.get("game_minutes"))) % 1440
	return 14 * 60

## World ambience only while the streamed world is up: not under the loading
## screen (at start, the baby cry and birds played over it), paused again
## during a fast travel's loading screen.
var _amb_live := true

func _world_up() -> bool:
	var w := get_parent().get_node_or_null("QuestWorld") if get_parent() != null else null
	if w == null:
		return true   # no streamed world (placeholder scene): always on
	var pl := get_parent().get_node_or_null("Player")
	return bool(w.get("loaded")) and (pl == null or pl.get_node_or_null("LoadingScreen") == null)

## Phantom sounds round: the weather's beds too (the 10-21 recording: a -54 dBFS wind hiss, stuttering with the
## loading hitches, under the whole loading screen: the game plays only its loading music there).
func _set_ambience_live(on: bool) -> void:
	if on == _amb_live:
		return
	_amb_live = on
	for n in [ambience, weather_audio]:
		if n == null:
			continue
		n.process_mode = Node.PROCESS_MODE_INHERIT if on else Node.PROCESS_MODE_DISABLED
		for pl in n.find_children("*", "AudioStreamPlayer3D", true, false) + n.find_children("*", "AudioStreamPlayer", true, false):
			pl.stream_paused = not on

func _process(delta: float) -> void:
	var t0 := Time.get_ticks_usec()
	_process_body(delta)
	FrameProbe.add("audio", Time.get_ticks_usec() - t0)

func _process_body(delta: float) -> void:
	var m := game_minute()
	_set_ambience_live(_world_up())
	if ambience != null:
		ambience.minute_of_day = m
	if radio != null:
		radio.hour = m / 60  # DJ time-of-day lines (applies to songs scheduled from now on)
	_hook(delta)
	if wheel == null and not OLD_WHEEL_LATE and not _world_up() and GfxLibrary.has_movie("hud") \
			and (_manifest_task < 0 or WorkerThreadPool.is_task_completed(_manifest_task)):   # (its station list: manifest())
		_ensure_wheel()
	_radio_input(delta)
	_swap_player_engine()
	_place_wheel()
	_follow_playing()
	_warm_tick(delta)
	_traffic_t -= delta
	if _traffic_t <= 0.0:
		_traffic_t = 0.25
		var te := Time.get_ticks_usec()
		_update_traffic_engines()
		if listener != null:
			EngineAudio.arbitrate(listener.global_position, _seated_vehicle())
		FrameProbe.add("audio.engines", Time.get_ticks_usec() - te)
	var tw := Time.get_ticks_usec()
	_update_world(delta)
	FrameProbe.add("audio.world", Time.get_ticks_usec() - tw)
	_diag_t -= delta
	if _diag_t <= 0.0:
		_diag_t = DIAG_S
		var td := Time.get_ticks_usec()
		print(diag_line())
		for w in diag_warnings():
			print(w)
		FrameProbe.add("audio.diag", Time.get_ticks_usec() - td)

# -- phantom sounds round: the device log's view of what plays ----------------------------------------------------
## Every DIAG_S s: `[audio] voices ...` (the pooled one-shots, the ambience's voices by kind, the engines, the radios,
## the nearest emitters) and a `[audio] WARNING` for a sound that outlives its source (an engine left running on a car
## nobody is in, an engine or tyre loop on a pooled / hidden traffic car, an ambience loop count that only grows).
const DIAG_S := 10.0
var _diag_t := DIAG_S
var _warned: Dictionary = {}   ## warning key -> true (each once)
var _hidden_seen: Dictionary = {}

func diag_line() -> String:
	var pool := Voice.pool_report()
	var amb: Dictionary = ambience.call("voice_report") if ambience != null and ambience.has_method("voice_report") else {}
	var full := 0
	var player_eng := 0
	var distant := 0
	if _traffic != null and is_instance_valid(_traffic):
		for c in _traffic.get_children():
			if c.get_node_or_null("EngineAudio") != null:
				full += 1
			if c.get_node_or_null("EngineDistant") != null:
				distant += 1
	for v in _left:
		if is_instance_valid(v) and v.get_node_or_null("EngineAudio") != null:
			player_eng += 1
	var seated := _seated_vehicle()
	var tops: Array = ambience.call("top_emitters", 3) if ambience != null and ambience.has_method("top_emitters") else []
	var ts := PackedStringArray()
	for t in tops:
		ts.append("%s %.0f m %s" % [t[0], t[1], t[2]])
	return "[audio] voices: one-shots 3d %d/%d 2d %d/%d (steals %d, dropped %d, enveloped %d; busy %s); ambience zones %d one-shots %d beds %d emitters %d +%d radios, dir %d, ocean %d; engines traffic %d distant %d, left cars %d%s; radio %s; emitters [%s]" % [
		int(pool["3d"]), Voice.POOL_3D, int(pool["2d"]), Voice.POOL_2D, int(pool["steals"]), int(pool.get("dropped", 0)), int(pool["timed"]), str(pool.get("busy", "")),
		int(amb.get("zones", 0)), int(amb.get("one_shots", 0)), int(amb.get("beds", 0)), int(amb.get("emitters", 0)),
		int(amb.get("emitter_radios", 0)), int(amb.get("dir", 0)), int(amb.get("ocean", 0)), full, distant, player_eng,
		(", in " + str(seated.get("model_name"))) if seated != null else "", station if not station.is_empty() else "off",
		", ".join(ts)]

func diag_warnings() -> Array:
	var out: Array = []
	var lp := listener.global_position if listener != null else Vector3.ZERO
	for v in _left.duplicate():
		if not is_instance_valid(v):
			_left.erase(v)
			continue
		if v == _seated_vehicle():
			continue
		if v is GtaVehicle and (v as GtaVehicle).engine_running():
			var key := "left|%d" % v.get_instance_id()
			if not _warned.has(key):
				_warned[key] = true
				out.append("[audio] WARNING engine left running on %s %.0f m away (nobody in it)" % [str(v.get("model_name")), (v as Node3D).global_position.distance_to(lp)])
	if _traffic != null and is_instance_valid(_traffic):
		# (seen at two ticks running: the traffic layer frees them within 0.25 s of the car going back to its pool)
		var seen := {}
		for c in _traffic.get_children():
			if c is Node3D and not (c as Node3D).visible:
				for n in ["EngineAudio", "VehicleSfx", "EngineDistant"]:
					var x := c.get_node_or_null(n)
					if x != null and not x.is_queued_for_deletion():
						var key := "hidden|%d|%s" % [x.get_instance_id(), n]
						seen[key] = true
						if _hidden_seen.has(key) and not _warned.has(key):
							_warned[key] = true
							out.append("[audio] WARNING %s outlives its car: %s is pooled / hidden" % [n, c.name])
		_hidden_seen = seen
	var amb: Dictionary = ambience.call("voice_report") if ambience != null and ambience.has_method("voice_report") else {}
	if int(amb.get("one_shots", 0)) >= Ambience.MAX_VOICES and not _warned.has("amb_full"):
		_warned["amb_full"] = true
		out.append("[audio] WARNING ambience one-shot count at its cap (%d): a leak blocks the zones' one-shots" % int(amb["one_shots"]))
	return out

func tune(station_key: String) -> bool:
	var t_tune := Time.get_ticks_usec()
	if radio != null:
		_park(radio)
		radio = null
	station = ""
	if station_key.is_empty():
		return true   # radio off
	if station_key.to_lower() == SelfRadio.KEY:
		return _tune_self_radio()
	# a vehicle the player re-tuned keeps that station (main.gd tunes on entry too)
	var v: Node = _driver.get("current") if _driver != null else null
	if v != null and _vehicle_station.has(v) and str(_vehicle_station[v]) != station_key.to_lower():
		station_key = str(_vehicle_station[v])
		if station_key.is_empty():
			return true
	var key := station_key.to_lower()
	var r := _station_node(key)
	if r == null:
		return false
	_settle_warm(key)
	r.name = "Radio"
	r.volume_db = Bank.radio_db(_seated_vehicle() != null)
	add_child(r)
	# the segment playing now starts once its file is read on a worker (at its offset in the station clock), as the
	# world radios do: arming it at once read the song (MBs from the audio pack) on the main thread at every entry
	r.lazy_arm = true
	r.prefetch_high = true
	r.start(radio_clock_ms())
	radio = r
	station = key
	_tune_t = Time.get_ticks_msec()
	_tune_heard = false
	_warm_around(key)
	FrameProbe.add("audio.tune", Time.get_ticks_usec() - t_tune)
	return true

# -- stability round 14: the car radio at once, as in the game ------------------------------------------------------
## (the 10-21 playtest: "playing music slows the game down"; the user: "the radio must feel instant"). A station the
## player can tune to next is ready before he does: its programme generated to now and the files due in the next
## 15 s read on a worker at high priority. The stations kept so (GtaRadioStation nodes off the tree, their clock and
## programme intact): the one playing, its wheel neighbours, the station the next car will have (picked ahead), and
## the last ones played, at most STATIONS_KEPT (each holds the 1-3 songs it read: ~5-10 MB each, in the bank's cache).
const STATIONS_KEPT := 5
const WARM_EVERY_S := 8.0
var _stations: Dictionary = {}     ## station key -> GtaRadioStation (in the tree only while it plays)
var _station_used: Dictionary = {} ## key -> msec last tuned or warmed
var _warm_tasks: Dictionary = {}   ## key -> WorkerThreadPool task preparing it
var _warm_t := 0.0
var _next_pick := ""               ## the station the next car the player enters gets (picked now: warmed ahead)
var _tune_t := 0
var _tune_heard := true
var tune_latency_ms := -1          ## the last tune -> its first segment playing (the device log prints it)

func _station_node(key: String) -> Node:
	if _stations.has(key):
		_station_used[key] = Time.get_ticks_msec()
		return _stations[key]
	var r := Radio.new()
	# radio.json (1.1 MB) parsed once, not at every tune: each entry into a vehicle parsed it on the main thread
	if not r.setup(manifest(), key, 1, game_minute() / 60):
		r.free()
		return null
	_stations[key] = r
	_station_used[key] = Time.get_ticks_msec()
	_trim_stations()
	return r

## A station off the air: out of the tree, players stopped, programme kept.
func _park(r: Node) -> void:
	if r is Radio and _stations.values().has(r):
		(r as Radio).suspend()
		if r.get_parent() == self:
			remove_child(r)
	else:
		r.queue_free()

## The warm-up of `key` finished before it plays (its worker touches the station's programme).
func _settle_warm(key: String) -> void:
	if _warm_tasks.has(key):
		FrameProbe.wait_task(int(_warm_tasks[key]), "radio_warm")   # (high priority, a few ms of generation)
		_warm_tasks.erase(key)

func _warm(key: String) -> void:
	if key.is_empty() or key == SelfRadio.KEY or key == station or _warm_tasks.has(key):
		return
	var r: Node = _station_node(key)
	if r == null:
		return
	# (every station runs on the session's radio clock: tune() starts them at radio_clock_ms())
	_warm_tasks[key] = LoaderWatch.add_task(r.prepare.bind(radio_clock_ms() + 1500), true, "radio warm " + key)

## The stations next to `key` on the wheel and the next car's, warmed; finished warm-ups collected.
func _warm_around(key: String) -> void:
	var keys := wheel_station_keys()
	var i := keys.find(key)
	if i >= 0:
		for d in [-1, 1]:
			var k := keys[posmod(i + d, keys.size())]
			if k.is_empty():
				k = keys[posmod(i + 2 * d, keys.size())]   # (past "radio off")
			_warm(k)
	_warm(_next_pick)

func _warm_tick(delta: float) -> void:
	for k in _warm_tasks.keys():
		if WorkerThreadPool.is_task_completed(int(_warm_tasks[k])):
			FrameProbe.wait_task(int(_warm_tasks[k]), "radio_warm")
			_warm_tasks.erase(k)
	if radio != null and not _tune_heard and radio.has_method("playing_now") and radio.playing_now():
		_tune_heard = true
		tune_latency_ms = Time.get_ticks_msec() - _tune_t
		print("[audio] %s on the air %d ms after the tune" % [station, tune_latency_ms])
	_warm_t -= delta
	if _warm_t > 0.0:
		return
	_warm_t = WARM_EVERY_S
	if _next_pick.is_empty():
		_next_pick = _pick_station()
	if station != "" and _seated_vehicle() != null:
		_warm_around(station)   # (the neighbours' songs move on with the clock)
	else:
		_warm(_next_pick)

## The pause menu's favourite, else a random station (the game's pick for a car the player had not been in).
func _pick_station() -> String:
	var keys := wheel_station_keys()
	if keys.size() < 2:
		return ""
	var fav := QuestPrefs.get_prefs().favourite_radio()
	return fav if fav in keys and not fav.is_empty() else keys[1 + randi() % maxi(keys.size() - 1, 1)]

func _trim_stations() -> void:
	while _stations.size() > STATIONS_KEPT:
		var oldest := ""
		for k in _stations:
			if k == station or _warm_tasks.has(k) or k == _next_pick:
				continue
			if oldest.is_empty() or int(_station_used.get(k, 0)) < int(_station_used.get(oldest, 0)):
				oldest = k
		if oldest.is_empty():
			return
		var r: Node = _stations[oldest]
		_stations.erase(oldest)
		_station_used.erase(oldest)
		if r.get_parent() == null:
			r.free()
		else:
			r.queue_free()

## Gives a GtaVehicle its engine (reads the vehicle's rev_frac / throttle itself).
## `npc`: the NPC banks (traffic).
func attach_engine(vehicle: Node3D, model: String, npc: bool = false) -> bool:
	if _engines.is_empty():
		_engines = EngineAudio.load_engines()
	return attach_engine_to(vehicle, model, npc, _engines)

static func attach_engine_to(vehicle: Node3D, model: String, npc: bool, engines: Dictionary) -> bool:
	var old := vehicle.get_node_or_null("EngineAudio")
	if old != null:
		old.name = "EngineAudioOld"
		old.queue_free()
	var e := EngineAudio.new()
	e.name = "EngineAudio"
	e.process_mode = Node.PROCESS_MODE_ALWAYS   # traffic cars run with processing off
	vehicle.add_child(e)
	if not e.setup(engines, model, npc):
		e.queue_free()
		return false
	var old_sfx := vehicle.get_node_or_null("VehicleSfx")
	if old_sfx != null:
		old_sfx.name = "VehicleSfxOld"
		old_sfx.queue_free()
	var fx := VehicleSfx.new()
	fx.name = "VehicleSfx"
	fx.process_mode = Node.PROCESS_MODE_ALWAYS
	vehicle.add_child(fx)
	fx.setup(vehicle, model, npc)
	return true

## Footsteps, weather and the horn: their inputs from the scene each frame.
func _update_world(delta: float) -> void:
	var parent := get_parent()
	if parent == null:
		return
	var w := parent.get_node_or_null("QuestWorld")
	var weather: Variant = w.get("weather") if w != null else null
	if weather_audio != null:
		if weather != null and is_instance_valid(weather):
			weather_audio.set("cur", str(weather.get("cur")))
			weather_audio.set("nxt", str(weather.get("nxt")))
			weather_audio.set("blend", float(weather.get("blend")))
			weather_audio.set("rain", float(weather.get("rain")))
			weather_audio.set("wind", float(weather.get("wind")))
			weather_audio.set("wetness", float(weather.get("wetness")))
		weather_audio.set("inside", _seated_vehicle() != null)
	if footsteps != null:
		if _player != null:
			footsteps.set("player", _player)
		var ui := parent.get_node_or_null("GameUi")
		if ui != null and "character" in ui:
			footsteps.set("character", str(ui.get("character")))
		footsteps.set("wetness", float(weather.get("wetness")) if weather != null and is_instance_valid(weather) else 0.0)
		_ped_t -= delta
		if _ped_t <= 0.0 and listener != null:
			_ped_t = 0.5
			var pop := parent.get_node_or_null("Population")
			var pp: Variant = pop.get("peds") if pop != null and "peds" in pop else null
			var near: Array = []
			if pp != null and "peds" in pp:
				for ped in pp.get("peds"):
					if is_instance_valid(ped) and ped.visible:
						var d: float = (ped as Node3D).global_position.distance_to(listener.global_position)
						if d < Footsteps.PED_RANGE:
							near.append([d, ped])
			near.sort_custom(func(a: Array, b: Array) -> bool: return a[0] < b[0])
			footsteps.set("peds", near.slice(0, Footsteps.MAX_PEDS).map(func(x: Array) -> Node: return x[1]))
	# the horn: left thumbstick click (VR) or J (desktop) while seated
	var v := _seated_vehicle()
	if v != null:
		var fx := v.get_node_or_null("VehicleSfx")
		if fx != null:
			var on := Input.is_key_pressed(KEY_J)
			var lh: Variant = _player.get("left_hand") if _player != null else null
			if lh is XRController3D:
				on = on or (lh as XRController3D).is_button_pressed("primary_click")
			on = on and not FrontendState.gameplay_input_blocked()
			# vehicle weapons and siren round (11-07): in a vehicle with sirens a tap toggles them, a hold is the horn
			fx.set("horn", _siren.update(v as Node3D, str(v.get("model_name")), on, delta))

## The game's retune sound (RADIO_SOUNDSET change_station: a dat10 synth, rendered by the
## converter to synth/change_station.wav), 2D, at its header volume and category level.
var _retune_stream: AudioStream
## the horn button's siren toggle in emergency vehicles (PlayerSiren, vehicle weapons and siren round 11-07)
var _siren := PlayerSiren.new()

func _prefetch_retune() -> void:
	var r: Dictionary = Voice.table("world_audio.json").get("radio", {}).get("change_station", {})
	if not r.is_empty():
		Bank.prefetch(str(r["file"]), true)

func _retune_sound() -> void:
	if not is_inside_tree():
		return
	var r: Dictionary = Voice.table("world_audio.json").get("radio", {}).get("change_station", {})
	if r.is_empty():
		return
	# (kept: read at _ready on a worker, never again from the pack at a station change)
	if _retune_stream == null:
		_retune_stream = Bank.stream(str(r["file"]))
	var s := _retune_stream
	if s == null:
		return
	var p := AudioStreamPlayer.new()
	p.stream = s
	p.bus = AudioBuses.bus("SFX")
	p.volume_db = float(r.get("volume_mb", 0.0)) / 100.0 + Bank.category_db(str(r.get("category", "")))
	add_child(p)
	p.finished.connect(p.queue_free)
	p.play()

# ---------------------------------------------------------------------------
# the car radio and the station switching

## Hooks the vehicle driver (made by main.gd after this node) once it exists.
func _hook(delta: float) -> void:
	if _driver != null:
		return
	_hook_t -= delta
	if _hook_t > 0.0 or get_parent() == null:
		return
	_hook_t = 1.0
	_driver = get_parent().get_node_or_null("VehicleDriver")
	_player = get_parent().get_node_or_null("Player")
	if _driver == null:
		return
	_driver.connect("entered", _on_entered)
	_driver.connect("exited", _on_exited)

func _on_entered(v: Node) -> void:
	if not _vehicle_station.has(v):
		# the pick made ahead (warmed while on foot: _warm_tick), then a new one for the next car
		_vehicle_station[v] = _next_pick if not _next_pick.is_empty() else _pick_station()
		_next_pick = _pick_station()
	var tt := Time.get_ticks_usec()
	tune(str(_vehicle_station[v]))
	FrameProbe.add("audio.enter_tune", Time.get_ticks_usec() - tt)
	# the player's vehicle plays the player banks (the game swaps NPC engines on entry). The banks are decoded on a
	# worker first (EngineAudio.prepare_model) and the engine swapped once they are in (_swap_player_engine): decoding
	# them here, on the main thread, held the frame for 0.1-2.4 s on the desktop (police3: 2.36 s) and tens of seconds
	# on the headset, which froze getting in until the runtime closed the app (the 10-18 "freezes then crashes";
	# the abort in the log is Godot's shutdown afterwards).
	_pending_engine = v
	_swap_player_engine()
	var e := v.get_node_or_null("EngineAudio")
	if e != null:
		e.call("play_sound", "door_open")
		var we: WeakRef = weakref(e)   # (a WeakRef, not the node: a lambda whose captured node was freed logs "Lambda capture at index 0 was freed" when it runs; 10-20 headset log)
		get_tree().create_timer(0.9).timeout.connect(func() -> void:
			var q = we.get_ref()
			if q != null:
				q.call("play_sound", "door_close"))

static var _radio_manifest: Dictionary = {}

## The vehicle the player got into whose player engine is not attached yet (its banks still decoding on a worker).
var _pending_engine: Node = null

## Swaps the pending vehicle's engine for the player banks once they are prepared (never decodes on this thread).
func _swap_player_engine() -> void:
	var v := _pending_engine
	if v == null:
		return
	if not is_instance_valid(v) or _seated_vehicle() != v:
		_pending_engine = null
		return
	var e := v.get_node_or_null("EngineAudio")
	var model := str(e.get("model")) if e != null else (str(v.get("model_name")) if "model_name" in v else "")
	if model.is_empty() or (e != null and not bool(e.get("npc"))):
		_pending_engine = null
		return
	if _engines.is_empty():
		_engines = EngineAudio.load_engines()
	if not EngineAudio.prepare_model(_engines, model):
		return   # next frame
	_pending_engine = null
	var ta := Time.get_ticks_usec()
	attach_engine(v as Node3D, model, false)
	FrameProbe.add("audio.player_engine", Time.get_ticks_usec() - ta)

func _on_exited(v: Node) -> void:
	_pending_engine = null
	if radio != null:
		_park(radio)
		radio = null
	station = ""
	if wheel != null and wheel.shown:
		wheel.hide_wheel()
	var e := v.get_node_or_null("EngineAudio") if is_instance_valid(v) else null
	if e != null:
		e.call("play_sound", "door_open")
		var we: WeakRef = weakref(e)   # (a WeakRef, not the node: a lambda whose captured node was freed logs "Lambda capture at index 0 was freed" when it runs; 10-20 headset log)
		get_tree().create_timer(0.8).timeout.connect(func() -> void:
			var q = we.get_ref()
			if q != null:
				q.call("play_sound", "door_close"))
	engine_off_on_exit(v)
	var hfx := v.get_node_or_null("VehicleSfx") if is_instance_valid(v) else null
	if hfx != null:
		hfx.set("horn", false)   # (12-24: held while getting out, it went on for good)
	if is_instance_valid(v) and not _left.has(v):
		_left.append(v)

## Phantom sounds round (the 10-21 / 10-22 recordings: the tailgater's 44 Hz idle heard from inside the Harmony clothes
## store, the premier's 32 Hz idle for the whole 80 s walk along the tracks and still at -52 dBFS 60 m away): a car the
## player got out of kept engine_on (set by the first throttle) and idled for the rest of the session, a full player
## engine on its synth thread. The game switches the engine off when the player gets out (holding the exit button
## leaves it running: there is no such input here; INFERRED, a capture row is proposed); bailing out of a car still
## rolling faster than EXIT_RUNNING_MS leaves it running (INFERRED). The engine's own shutdown sound plays
## (engine_granular _on_stop) and the next throttle starts it again with its ignition.
const EXIT_RUNNING_MS := 3.0
var _left: Array = []   ## vehicles the player got out of (diagnostics: an engine left running on one is logged)

static func engine_off_on_exit(v: Node) -> void:
	if is_instance_valid(v) and v is GtaVehicle and absf((v as GtaVehicle).speed) < EXIT_RUNNING_MS:
		(v as GtaVehicle).engine_on = false

func _seated_vehicle() -> Node:
	return _driver.get("current") if _driver != null else null

func _current_index() -> int:
	var keys := wheel_station_keys()
	var i := keys.find(station)
	return maxi(i, 0)

## Tunes the wheel entry `index` (0 = radio off) in the current vehicle.
func select_station(index: int) -> void:
	var keys := wheel_station_keys()
	if keys.is_empty():
		return
	index = posmod(index, keys.size())
	var v := _seated_vehicle()
	if v != null:
		_vehicle_station[v] = keys[index]
	if keys[index] != station:
		_retune_sound()
	tune(keys[index])

## Next (+1) / previous (-1) station with the game's quick-select display.
func step_station(dir: int) -> void:
	if _seated_vehicle() == null:
		return
	var i := posmod(_current_index() + dir, wheel_station_keys().size())
	select_station(i)
	_ensure_wheel()
	if wheel != null:
		wheel.quick(i)
		_show_playing()

## The wheel's now-playing lines: the song's artist / title from the game's text
## (trackid.gxt2 "<id>A" / "<id>S"); nothing while an advert / DJ / ident plays.
func _show_playing() -> void:
	if wheel == null:
		return
	if radio is SelfRadio:
		# the player's track: its ID3 artist / title, else the file name (INFERRED)
		var np: Array = radio.now_playing()
		if np.size() == 2:
			wheel.set_playing(str(np[0]), str(np[1]))
		return
	var id: int = radio.now_playing_text_id() if radio != null and radio.has_method("now_playing_text_id") else 0
	if id > 0:
		wheel.set_playing(GfxText.raw("%dA" % id, ["trackid"]), GfxText.raw("%dS" % id, ["trackid"]))
	else:
		wheel.set_playing("", "")   # (no song: no lines, not the last station's)

## While the wheel shows the station that plays: its now-playing lines follow the song (a station just tuned arms its
## segment on a worker, so at the quick select there was no song yet and the lines stayed empty).
var _shown_track := -1

func _follow_playing() -> void:
	if wheel == null or not wheel.shown or radio == null or radio is SelfRadio or not radio.has_method("now_playing_text_id"):
		_shown_track = -1
		return
	if wheel.selected != _current_index():
		return
	var id: int = radio.now_playing_text_id()
	if id != _shown_track:
		_shown_track = id
		_show_playing()

## (12-24) The wheel is built behind the loading screen, hidden and its movie paused (_process_body): its first opening
## made it in the frame (a second hud movie: 132-138 ms on the headset, once a session). QC_OLD_WHEEL_LATE=1: as before,
## as it also is without a loading screen.
static var OLD_WHEEL_LATE := OS.get_environment("QC_OLD_WHEEL_LATE") == "1"

func _ensure_wheel() -> void:
	if wheel != null:
		_fit_wheel()
		if wheel.stations != wheel_station_names():
			wheel.set_stations(wheel_station_names())
		return
	wheel = Wheel.new()
	wheel.name = "RadioWheel"
	wheel.vibrate.connect(func(intensity: float, seconds: float) -> void:
		var hand: Variant = _player.get("right_hand") if _player != null else null
		if hand is XRController3D:
			(hand as XRController3D).trigger_haptic_pulse("haptic", 0.0, clampf(intensity / 255.0, 0.05, 1.0), seconds, 0.0))
	var xr := bool(get_node_or_null("/root/Game").get("is_xr")) if get_node_or_null("/root/Game") != null else false
	if xr:
		wheel_panel = make_wheel_panel(wheel)
		add_child(wheel_panel)
	else:
		var layer := CanvasLayer.new()
		layer.layer = 50
		add_child(layer)
		layer.add_child(wheel)
		_fit_wheel()
	wheel.set_stations(wheel_station_names())

## The desktop's wheel over the window as it is now (it may have been resized since the load).
func _fit_wheel() -> void:
	if wheel_panel != null:
		return
	var vs := get_viewport().get_visible_rect().size if get_viewport() != null else Vector2(1280, 720)
	var s := vs.y / 720.0
	wheel.scale = Vector2(s, s)
	wheel.position = Vector2((vs.x - 720.0 * s) * 0.5, 0.0)

## The VR panel the wheel is drawn on (720 x 720 px on WHEEL_SIZE_M), drawn over the world, as the game draws the wheel
## over the screen: at 1.2 m the 0.8 m panel reaches behind the windscreen, the dashboard and the pillars (the 10-20
## playtest: "the radio icon disappeared after a while inside the car"; the ring's lower half was always under the
## dashboard). Text layers round (12-01): a composition layer from a copy of its antialiased viewport, as the pause
## menu (GfxPanel3D.text_layer; QC_OLD_TEXT_LAYERS=1: in the eye buffer, as before). test_radio_layer builds it here.
static func make_wheel_panel(w: Node2D) -> GfxPanel3D:
	var p := GfxPanel3D.make(w, Vector2i(720, 720), Vector2(WHEEL_SIZE_M, WHEEL_SIZE_M))
	p.name = "RadioWheelPanel"
	var wm := p.quad.material_override as StandardMaterial3D
	wm.no_depth_test = true
	wm.render_priority = Material.RENDER_PRIORITY_MAX
	p.text_layer()
	return p

## VR: the wheel's panel is locked to the vehicle cabin. Each time it appears it is set
## WHEEL_AHEAD_M ahead of the eyes, facing them, as a child of the player rig, which the
## driver seats in the cabin every frame (vehicle visual transform x seat): the engine carries
## it with the car like the dashboard, in step with the camera whatever order the nodes
## process in. (Until the 10-18 playtest it chased the head in world space with a per-frame
## lerp of 0.25 and snapped when more than 0.5 m behind: in a car at speed it fell ~1 m behind
## within a frame or two and snapped back, so the station name grew, shrank and jumped back
## and forth.)
const WHEEL_AHEAD_M := 1.2
## the panel's side (m): 0.5 m (24 deg) left the quick-select icon and station name too small to read in the
## headset (playtest 10-19); 0.8 m (37 deg) puts the name at a readable size (VR-forced: the game scales it to a TV)
const WHEEL_SIZE_M := 0.8
const WHEEL_DROP_M := 0.03
var _wheel_placed := false   ## placed for the current showing
var _placed_quick := -1      ## the wheel's quick_count it was placed for

func _place_wheel() -> void:
	if wheel_panel == null or wheel == null:
		return
	wheel_panel.visible = wheel.shown
	if not wheel.shown:
		_wheel_placed = false
		return
	# each quick select (a flick of the stick) is a new display, placed where the player looks now: flicked again
	# and again, the first one's place stayed while the head turned away (the 10-20 playtest's lost radio icon)
	if _wheel_placed and wheel.quick_count == _placed_quick:
		return
	_placed_quick = wheel.quick_count
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return
	var xf := wheel_transform(cam.global_transform)
	var rig := _player as Node3D
	if rig != null and wheel_panel.get_parent() != rig:
		wheel_panel.get_parent().remove_child(wheel_panel)
		rig.add_child(wheel_panel)
	wheel_panel.global_transform = xf
	_wheel_placed = true

## The panel's transform for an eye transform: WHEEL_AHEAD_M along the view, WHEEL_DROP_M below
## its centre, upright, facing the eyes.
static func wheel_transform(eye: Transform3D) -> Transform3D:
	var pos := eye.origin + eye.basis * Vector3(0.0, -WHEEL_DROP_M, -WHEEL_AHEAD_M)
	var to_eye := eye.origin - pos
	var up := Vector3.UP if absf(to_eye.normalized().y) < 0.99 else eye.basis.y
	return Transform3D(Basis.looking_at(to_eye, up, true), pos)

func _radio_input(delta: float) -> void:
	if _seated_vehicle() == null or FrontendState.gameplay_input_blocked():
		_stick_t = -1.0   # (the pause menu has the sticks)
		return
	var pw: Node = _player.get_node_or_null("Weapons") if _player != null else null
	if pw != null and bool(pw.get("wheel_open")):
		_stick_t = -1.0   # (controls round 12-01: the weapon wheel seated has the right stick)
		_stick_pick = -1
		return
	var hand: Variant = _player.get("right_hand") if _player != null else null
	var g := get_node_or_null("/root/Game")
	if not (hand is XRController3D) or g == null or not bool(g.get("is_xr")):
		return
	var s: Vector2 = (hand as XRController3D).get_vector2("primary")
	if s.length() > STICK_OUT:
		if _stick_t < 0.0:
			_stick_t = 0.0
		_stick_t += delta
		if _stick_t >= FLICK_S:
			_ensure_wheel()
			var i := wheel.index_for_direction(s)
			if i >= 0 and (i != _stick_pick or not wheel.shown):
				_stick_pick = i
				wheel.select(i)
				if i == _current_index():
					_show_playing()
	elif s.length() < STICK_IN and _stick_t >= 0.0:
		if _stick_t < FLICK_S and absf(_last_y) > absf(_last_x):
			skip_track(1 if _last_y > 0.0 else -1)   # flick up / down: Self Radio next / previous track
		elif _stick_t < FLICK_S:
			step_station(1 if _last_x >= 0.0 else -1)
		elif _stick_pick >= 0:
			select_station(_stick_pick)
			wheel.hide_wheel()
		_stick_t = -1.0
		_stick_pick = -1
	if s.length() > STICK_OUT:
		_last_x = s.x
		_last_y = s.y

var _last_x := 0.0
var _last_y := 0.0

func _unhandled_input(event: InputEvent) -> void:
	if not (event is InputEventKey) or event.echo or _seated_vehicle() == null or FrontendState.gameplay_input_blocked():
		return
	var k: int = (event as InputEventKey).keycode
	if event.pressed:
		match k:
			KEY_PERIOD, KEY_COMMA:
				var d := 1 if k == KEY_PERIOD else -1
				if _key_wheel:
					_stick_pick = posmod((_stick_pick if _stick_pick >= 0 else _current_index()) + d, wheel_station_keys().size())
					wheel.select(_stick_pick)
				else:
					step_station(d)
			KEY_EQUAL, KEY_MINUS:
				skip_track(1 if k == KEY_EQUAL else -1)
			KEY_Q:
				_ensure_wheel()
				_key_wheel = true
				_stick_pick = _current_index()
				wheel.select(_stick_pick)
	elif k == KEY_Q and _key_wheel:
		_key_wheel = false
		if _stick_pick >= 0:
			select_station(_stick_pick)
		wheel.hide_wheel()
		_stick_pick = -1

# ---------------------------------------------------------------------------
# Self Radio

func _tune_self_radio() -> bool:
	var r := SelfRadio.new()
	r.name = "Radio"
	r.clock = radio_clock_ms
	# (vehicles and wildlife round 10-31) the radio's own level, as every station gets in tune(): the radio_front_end
	# category and the in-car trim. Self Radio played at 0 dB without them, louder than the stations whatever its tracks
	r.volume_db = Bank.radio_db(_seated_vehicle() != null)
	add_child(r)
	if not r.setup(UserMusic.get_library(), SelfRadio.mode_pref(), manifest()):
		r.queue_free()
		return false
	r.start()
	radio = r
	station = SelfRadio.KEY
	return true

## Skip track (Self Radio in Sequential / Random; the game cannot skip in Radio mode).
func skip_track(dir: int) -> void:
	if radio is SelfRadio and _seated_vehicle() != null and radio.skip(dir):
		if wheel != null and wheel.shown:
			_show_playing()

## The library at start: the stored one, then Auto-Scan for Music (a quick scan) when on;
## after any scan the wheel's list follows (Self Radio appears / goes) and the station
## restarts if its tracks changed. The mode row re-tunes the station when it plays.
func _setup_user_music() -> void:
	var lib := UserMusic.get_library()
	if not lib.scan_finished.is_connected(_on_user_music_scanned):
		lib.scan_finished.connect(_on_user_music_scanned)
	if not lib.loudness_measured.is_connected(_on_user_track_measured):
		lib.loudness_measured.connect(_on_user_track_measured)
	var prefs := QuestPrefs.get_prefs()
	prefs.hooks[SelfRadio.PREF_MODE] = func(_v: int) -> void:
		if station == SelfRadio.KEY:
			tune(SelfRadio.KEY)
	print("[audio] Self Radio: %d tracks from the stored scan (%s)" % [lib.tracks.size(), lib.folder])
	if prefs.get_value(SelfRadio.PREF_AUTOSCAN, 1) == 1:
		# a quick scan on a low-priority thread, started once start-up is past (the loading
		# screen streams the world); the wheel follows when it ends
		get_tree().create_timer(AUTOSCAN_DELAY_S).timeout.connect(func() -> void: lib.scan(false))
	else:
		# (the optional Volume Match: the stored tracks' loudness, measured once on a low-priority thread)
		get_tree().create_timer(AUTOSCAN_DELAY_S).timeout.connect(func() -> void:
			if SelfRadio.level_on():
				lib.measure_pending())

const AUTOSCAN_DELAY_S := 5.0

func _on_user_music_scanned(count: int) -> void:
	var lib := UserMusic.get_library()
	var st: Dictionary = lib.last_scan
	print("[audio] Self Radio: %d tracks in %s (%d skipped; scan %s ms, %s files listed, %s read, %s unchanged%s)" % [
		count, lib.folder, lib.skipped.size(), st.get("ms", "?"), st.get("files", "?"), st.get("read", "?"),
		st.get("cached", "?"), ("; " + str(st["error"])) if not str(st.get("error", "")).is_empty() else ""])
	if wheel != null and wheel.stations != wheel_station_names():   # (12-24: the wheel is there from the load on; the same list: nothing to draw)
		wheel.set_stations(wheel_station_names())
	if SelfRadio.level_on():
		lib.measure_pending()   # (the Volume Match: new tracks' loudness, on a low-priority thread)
	if station != SelfRadio.KEY:
		return
	if not lib.has_station():
		var v := _seated_vehicle()
		tune("")
		if v != null:
			_vehicle_station[v] = ""
	elif radio is SelfRadio and str(SelfRadio.state.get("sig", "")) != str(radio.call("_signature")):
		tune(SelfRadio.KEY)

## A user track's loudness came in (the Volume Match): the Self Radio playing it re-levels at once.
func _on_user_track_measured(_rel: String, _lufs: float) -> void:
	SelfRadio.apply_level_all()

func _exit_tree() -> void:
	UserMusic.get_library().wait()
	# (the lambda must not outlive this script in the static QuestPrefs: GameUi._exit_tree)
	QuestPrefs.get_prefs().hooks.erase(SelfRadio.PREF_MODE)
	_pending_engine = null
	# the stations kept off the tree (their warm-ups first: a worker writes their programme)
	for k in _warm_tasks:
		WorkerThreadPool.wait_for_task_completion(int(_warm_tasks[k]))
	_warm_tasks.clear()
	for k in _stations:
		var r: Node = _stations[k]
		if is_instance_valid(r) and r.get_parent() == null:
			r.free()
	_stations.clear()

# ---------------------------------------------------------------------------
# traffic engines

func _update_traffic_engines() -> void:
	if _engines.is_empty() or listener == null:
		return
	if _traffic == null or not is_instance_valid(_traffic):
		var pop := get_parent().get_node_or_null("Population") if get_parent() != null else null
		_traffic = pop.get("traffic") if pop != null and "traffic" in pop else null
		if _traffic == null:
			return
	update_traffic(_traffic, listener.global_position, _engines, TRAFFIC_ENGINES, TRAFFIC_RANGE, _seated_vehicle(),
		TRAFFIC_DISTANT, TRAFFIC_DISTANT_RANGE, true)

static var OLD_PARKED_ENGINES := OS.get_environment("QC_OLD_PARKED_ENGINES") == "1"

## The traffic layer (also audio_render's --population rows): the NPC engine + GtaVehicleSfx (NPC
## road noise, tyres) on the `max_n` nearest running traffic vehicles within `range_m`, and the cheap
## GtaEngineDistant loop on the next `distant_n` within `distant_range`; taken off the others.
## `exclude`: the player's own vehicle.
static func update_traffic(traffic: Node, lp: Vector3, engines: Dictionary, max_n: int, range_m: float, exclude: Node = null,
		distant_n: int = 0, distant_range: float = 0.0, spread := false) -> void:
	var near: Array = []
	var reach := maxf(range_m, distant_range)
	# (12-24) a parked car's engine is off: they took the engine slots from the cars driving by, and a synthesised idle
	# each (frozen = "running" for the traffic's). QC_OLD_PARKED_ENGINES=1: as before
	var parked := {}
	if not OLD_PARKED_ENGINES and "parked_cars" in traffic:
		for ag in traffic.get("parked_cars"):
			parked[ag.car] = true
	for c in traffic.get_children():
		# (traffic cars are moved by their manager with processing off: visible = in use)
		if not (c is GtaVehicle) or not c.visible or parked.has(c):
			continue
		var d := (c as Node3D).global_position.distance_to(lp)
		if d < reach and engines.has(str(c.model_name)):
			near.append([d, c])
	near.sort_custom(func(a: Array, b: Array) -> bool: return a[0] < b[0])
	var keep := {}
	var far := {}
	for i in near.size():
		if keep.size() < max_n and float(near[i][0]) < range_m:
			keep[near[i][1]] = true
		elif far.size() < distant_n and float(near[i][0]) < distant_range:
			far[near[i][1]] = true
	# spread (the running game, perf round 2): a model's banks are prepared on a worker first (EngineAudio.
	# prepare_model) and at most one engine of each kind is attached per call (each 0.25 s)
	var attach_left := 1 if spread else 1 << 30
	var distant_left := 1 if spread else 1 << 30
	for c in traffic.get_children():
		if not (c is GtaVehicle):
			continue
		var e := c.get_node_or_null("EngineAudio")
		var ready := not spread or ((keep.has(c) or far.has(c)) and EngineAudio.prepare_model(engines, str(c.model_name)))
		if keep.has(c) and e == null and ready and attach_left > 0:
			attach_left -= 1
			var ta := Time.get_ticks_usec()
			attach_engine_to(c, str(c.model_name), true, engines)
			FrameProbe.add("audio.engine_attach", Time.get_ticks_usec() - ta)
		elif not keep.has(c) and e != null and bool(e.get("npc")) and c != exclude:
			e.name = "EngineAudioOld"
			e.queue_free()
			var fx := c.get_node_or_null("VehicleSfx")
			if fx != null:
				fx.name = "VehicleSfxOld"
				fx.queue_free()
		var dn := c.get_node_or_null("EngineDistant")
		if far.has(c) and dn == null and ready and distant_left > 0:
			distant_left -= 1
			var ed: Node = EngineDistant.new()
			ed.name = "EngineDistant"
			ed.process_mode = Node.PROCESS_MODE_ALWAYS
			var td := Time.get_ticks_usec()
			c.add_child(ed)
			if not ed.setup(engines, str(c.model_name)):
				ed.queue_free()
			FrameProbe.add("audio.engine_distant", Time.get_ticks_usec() - td)
		elif not far.has(c) and dn != null:
			dn.name = "EngineDistantOld"
			dn.queue_free()
