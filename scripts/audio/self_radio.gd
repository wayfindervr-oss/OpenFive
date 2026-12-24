class_name GtaSelfRadio
extends Node
## GTA V's Self Radio (RADIO_19_USER, "Self Radio" in the game's text): the PC game's
## station of the player's own music (GtaUserMusic), played the way the game's Audio
## setting "Self Radio Mode" (PREF_UR_PLAYMODE, pausemenu.xml MENU_OPTION_DISPLAY_UR_PLAYMODE:
## MO_URRADIO "Radio", MO_URSEQ "Sequential", MO_URRAND "Random") says. Rockstar's support
## page describes the modes:
##  * Sequential: "Plays through audio files as they appear in your folder, can skip songs";
##  * Random ("Shuffle" on the page): "Plays through audio files randomly, can skip songs";
##  * Radio: "Plays through audio files randomly with radio adverts and DJ banter in between
##    tracks, cannot skip songs".
## Here (INFERRED where the page says nothing):
##  * Radio: random order as Random, an advert break of 1-3 adverts every 2-4 songs and the
##    news every >= 10 minutes (the same rules as the game's stations, radio.json "rules";
##    adverts from every station's advert lists, the global news); no DJ lines: the game's
##    data has no DJ for this station (no RadioStationSettings, no bank), so the "DJ banter"
##    has nothing to play from (gap, FORMATS.md);
##  * Random: a random pick avoiding the last min(10, n - 1) tracks (the stations' rule);
##    previous goes back through what played;
##  * the station keeps running while tuned away, like every station (a session clock that
##    starts the first time it is tuned in): tuning back in lands where the programme is now;
##  * user tracks play at the radio's level (0 dB, no loudness normalisation), as the game plays them, with the
##    optional Self Radio Volume Match off. On (the default since the user's 10-30 request, an OPTIONAL MODE: FORMATS
##    "Optional modes (not 1:1)") each track plays at the stations' mean playback loudness (track_gain_db: the track's
##    loudness measured once by the library scan, GtaUserMusic "lufs", against STATION_LUFS measured from the stations'
##    own waves by scripts/audio/tools/station_loudness.gd).
## Music streams from disk (GtaMp3Stream: chunks decoded on worker threads, flat memory).

signal segment_started(kind: String, name: String)

const Lib := preload("res://scripts/audio/user_music.gd")
const Stream := preload("res://scripts/audio/mp3_stream.gd")
const Bank := preload("res://scripts/audio/gta_audio_bank.gd")
const KEY := "radio_19_user"
const NAME := "RADIO_19_USER"
const WHEEL_POSITION := 19000   ## after RADIO_18_90S_ROCK (18000): the station number (INFERRED)
const MODE_RADIO := 0
const MODE_SEQUENTIAL := 1
const MODE_RANDOM := 2
const PREF_MODE := "PREF_UR_PLAYMODE"
const PREF_AUTOSCAN := "PREF_UR_AUTOSCAN"
const PREV_RESTART_MS := 3000   ## previous within the first 3 s of a track goes one back, else restarts it (INFERRED)
## The stations' mean playback loudness (LUFS: GtaLoudness over every station song's waves + their headroom gain, as
## GtaRadioStation plays them). MEASURED 10-31 on the installed game's 315 songs of 17 stations (station_loudness.gd:
## -9.74; per station -8.2 .. -11.3). gamedata/audio/radio_loudness.json (that tool's `--write`) overrides it.
const STATION_LUFS := -9.74
## a quiet track is raised at most this much (headroom against the master limiter), a loud one cut at most this much
const MAX_BOOST_DB := 6.0
const MAX_CUT_DB := 20.0
const GROUP := &"qc_self_radio"

## Session state of the station (it runs on while tuned away).
static var state: Dictionary = {}

var library: Lib
var mode := MODE_RADIO
var bus := AudioBuses.bus("Music")
var volume_db := 0.0
var hour := 12
## radio clock (ms); GtaAudio passes its session clock
var clock := Callable()
var music_player: AudioStreamPlayer
var ad_player: AudioStreamPlayer
var stream: Stream
var _manifest: Dictionary = {}

## The Volume Match row (QuestPrefs.PREF_SR_LEVEL, on by default).
static func level_on() -> bool:
	return QuestPrefs.get_prefs().get_value(QuestPrefs.PREF_SR_LEVEL, 1) == 1

static var _station_lufs_read := false
static var _station_lufs := STATION_LUFS

static func station_lufs() -> float:
	if not _station_lufs_read:
		_station_lufs_read = true
		_station_lufs = STATION_LUFS
		var p := "res://gamedata/audio/radio_loudness.json"
		if FileAccess.file_exists(p):
			var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(p))
			if d is Dictionary and (d as Dictionary).has("station_lufs"):
				_station_lufs = float(d["station_lufs"])
	return _station_lufs

## The gain (dB) a user track plays at: the stations' loudness minus the track's (Volume Match on and the track
## measured), within -MAX_CUT_DB .. +MAX_BOOST_DB; else 0 (the game's own level).
static func track_gain_db(t: Dictionary, on := true) -> float:
	if not on or not t.has("lufs") or not is_finite(float(t["lufs"])) or float(t["lufs"]) <= -70.0:
		return 0.0   # (off, not measured yet, or nothing above the absolute gate: the track's own level)
	return clampf(station_lufs() - float(t["lufs"]), -MAX_CUT_DB, MAX_BOOST_DB)

## Every Self Radio in the tree re-levels the track it plays (the row changed, a track's loudness came in).
static func apply_level_all() -> void:
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null:
		return
	var on := level_on()
	if on:
		Lib.get_library().measure_pending()   # (the row turned on: tracks not yet measured)
	for n in tree.get_nodes_in_group(GROUP):
		if n.has_method("_apply_level"):
			n.call("_apply_level", on)

func _apply_level(on: bool) -> void:
	var seg: Dictionary = state.get("seg", {})
	if music_player == null or seg.get("kind", "") != "music" or library == null:
		return
	var i := int(seg.get("track", -1))
	if i >= 0 and i < library.tracks.size():
		music_player.volume_db = volume_db + track_gain_db(library.tracks[i], on)

static func mode_pref() -> int:
	return QuestPrefs.get_prefs().get_value(PREF_MODE, MODE_RADIO)

static func reset_state() -> void:
	state = {}

func _now() -> int:
	return int(clock.call()) if clock.is_valid() else Time.get_ticks_msec()

func setup(lib: Lib, p_mode: int, manifest: Dictionary = {}) -> bool:
	library = lib
	mode = p_mode
	_manifest = manifest
	if library == null or not library.has_station():
		return false
	add_to_group(GROUP)
	music_player = AudioStreamPlayer.new()
	music_player.name = "Music"
	music_player.bus = bus
	add_child(music_player)
	ad_player = AudioStreamPlayer.new()
	ad_player.name = "Advert"
	ad_player.bus = bus
	add_child(ad_player)
	ad_player.finished.connect(_segment_done)
	stream = Stream.new()
	stream.name = "Stream"
	stream.player = music_player
	add_child(stream)
	stream.finished.connect(_segment_done)
	var sig := _signature()
	if state.get("sig", "") != sig or int(state.get("mode", -1)) != mode:
		_new_state(sig)
	return true

func _signature() -> String:
	var parts := PackedStringArray([library.folder, str(library.tracks.size())])
	for t in library.tracks:
		parts.append(str(t["rel"]))
	return str(hash(" | ".join(parts)))

func _new_state(sig: String) -> void:
	var seed := randi()
	state = {"sig": sig, "mode": mode, "rng": seed if seed != 0 else 0x9E3779B9, "seg": {}, "start": -1,
		"recent": [], "history": [], "songs_to_ads": 0, "last_news": -1000000000, "pending": []}
	var r: Array = _rules().get("songs_between_ads", [2, 4])
	state["songs_to_ads"] = _range(int(r[0]), int(r[1]))

func _rules() -> Dictionary:
	return _manifest.get("rules", {})

# -- xorshift32 (as the stations) --------------------------------------------------
func _next() -> int:
	var x: int = state["rng"]
	x ^= (x << 13) & 0xFFFFFFFF
	x ^= x >> 17
	x ^= (x << 5) & 0xFFFFFFFF
	state["rng"] = x & 0xFFFFFFFF
	return state["rng"]

func _range(lo: int, hi: int) -> int:
	return lo + _next() % maxi(hi - lo + 1, 1)

# -- the programme -------------------------------------------------------------------
func _track_seg(i: int) -> Dictionary:
	var t: Dictionary = library.tracks[i]
	return {"kind": "music", "track": i, "dur": int(t["duration_ms"]), "name": str(t["rel"])}

func _pick_random() -> int:
	var n := library.tracks.size()
	var recent: Array = state["recent"]
	var pool: Array = []
	for i in n:
		if not recent.has(i):
			pool.append(i)
	if pool.is_empty():
		pool = range(n)
	var k: int = pool[_next() % pool.size()]
	recent.append(k)
	while recent.size() > mini(int(_rules().get("history", 10)), n - 1):
		recent.pop_front()
	return k

func _adverts() -> Array:
	var out: Array = []
	var seen := {}
	for s in _manifest.get("stations", []):
		for a in s.get("tracks", {}).get("advert", []):
			if str(a.get("file", "")).is_empty() or seen.has(int(a["sound"])):
				continue
			seen[int(a["sound"])] = true
			out.append(a)
	return out

## The segment after `seg` (consumes the generator: the programme is fixed once generated).
func _following(seg: Dictionary, at_ms: int) -> Dictionary:
	var n := library.tracks.size()
	var pending: Array = state["pending"]
	if not pending.is_empty():
		return pending.pop_front()
	if seg.is_empty():
		return _track_seg(0 if mode == MODE_SEQUENTIAL else _pick_random())
	if mode == MODE_SEQUENTIAL:
		var last := int(state.get("last_track", -1))
		return _track_seg((last + 1) % n)
	if mode == MODE_RADIO and seg["kind"] == "music":
		var rules := _rules()
		state["songs_to_ads"] = int(state["songs_to_ads"]) - 1
		var news: Array = _manifest.get("globals", {}).get("news", [])
		var gap := int(rules.get("min_gap_ms", {}).get("news", 600000))
		if not news.is_empty() and at_ms - int(state["last_news"]) >= gap:
			state["last_news"] = at_ms
			var nw: Dictionary = news[_next() % news.size()]
			pending.append({"kind": "news", "file": nw["file"], "dur": int(nw["duration_ms"]), "name": str(nw["container"])})
		var ads := _adverts()
		if not ads.is_empty() and int(state["songs_to_ads"]) <= 0:
			var apb: Array = rules.get("ads_per_break", [1, 3])
			for k in mini(_range(int(apb[0]), int(apb[1])), int(rules.get("max_back_to_back", {}).get("advert", 3))):
				var ad: Dictionary = ads[_next() % ads.size()]
				pending.append({"kind": "advert", "file": ad["file"], "dur": int(ad["duration_ms"]), "name": str(ad["container"])})
			var sba: Array = rules.get("songs_between_ads", [2, 4])
			state["songs_to_ads"] = _range(int(sba[0]), int(sba[1]))
		if not pending.is_empty():
			return pending.pop_front()
	return _track_seg(_pick_random())

func _enter(seg: Dictionary, start_ms: int) -> void:
	state["seg"] = seg
	state["start"] = start_ms
	if seg["kind"] == "music":
		state["last_track"] = int(seg["track"])
		var h: Array = state["history"]
		h.append(int(seg["track"]))
		while h.size() > 50:
			h.pop_front()

## Brings the programme up to the clock: segments that ended while tuned away are passed.
func _catch_up(now: int) -> void:
	if state.get("seg", {}).is_empty():
		_enter(_following({}, now), now)
		return
	var guard := 0
	while guard < 10000:
		var seg: Dictionary = state["seg"]
		var end := int(state["start"]) + maxi(int(seg["dur"]), 1)
		if end > now:
			return
		_enter(_following(seg, end), end)
		guard += 1

# -- playback ------------------------------------------------------------------------
func start() -> void:
	var now := _now()
	_catch_up(now)
	_play_current(now - int(state["start"]))

func _play_current(offset_ms: int) -> void:
	var seg: Dictionary = state["seg"]
	if stream != null:
		stream.stop()
	if ad_player != null:
		ad_player.stop()
	if seg["kind"] == "music":
		var t: Dictionary = library.tracks[int(seg["track"])]
		if stream.open(library.path_of(t), t):
			_fails = 0
			stream.play(maxi(offset_ms, 0))
			music_player.volume_db = volume_db + track_gain_db(t, level_on())
		else:
			_failed()
	else:
		var s := Bank.stream(str(seg["file"]))
		if s == null:
			_failed()
		else:
			ad_player.stream = s
			ad_player.volume_db = volume_db + Bank.headroom_db(str(seg["file"]))
			if ad_player.is_inside_tree():
				ad_player.play(maxf(offset_ms, 0) / 1000.0)
	segment_started.emit(str(seg["kind"]), str(seg.get("name", "")))

var _fails := 0

## A file that cannot be played (removed since the scan, unreadable): the next segment,
## unless nothing in the library plays.
func _failed() -> void:
	_fails += 1
	if _fails <= library.tracks.size() + 4:
		call_deferred("_segment_done")

## The playing segment ended (its real end: a length the scan estimated is not trusted):
## the next one starts now and the clock is re-anchored to it.
func _segment_done() -> void:
	var now := _now()
	var seg: Dictionary = state["seg"]
	_enter(_following(seg, now), now)
	_play_current(0)

func can_skip() -> bool:
	return mode != MODE_RADIO

## Next (+1) / previous (-1) track in Sequential / Random; nothing in Radio (as the game).
func skip(dir: int) -> bool:
	if not can_skip() or library.tracks.is_empty():
		return false
	var now := _now()
	var seg: Dictionary = state["seg"]
	var n := library.tracks.size()
	var target := -1
	if dir > 0:
		_enter(_following(seg, now), now)
		_play_current(0)
		return true
	if now - int(state["start"]) > PREV_RESTART_MS:
		target = int(seg.get("track", 0))
		var hh: Array = state["history"]
		if not hh.is_empty():
			hh.pop_back()   # re-entered below
	elif mode == MODE_SEQUENTIAL:
		target = posmod(int(seg.get("track", 0)) - 1, n)
	else:
		var h: Array = state["history"]
		if h.size() >= 2:
			h.pop_back()
			target = int(h.pop_back())
		else:
			target = int(seg.get("track", 0))
	_enter(_track_seg(target), now)
	_play_current(0)
	return true

## [artist, title] of the track playing, [] during an advert / the news.
func now_playing() -> Array:
	var seg: Dictionary = state.get("seg", {})
	if seg.get("kind", "") != "music":
		return []
	return Lib.display(library.tracks[int(seg["track"])])

## Compatibility with GtaRadioStation (the game's trackid text): none for user tracks.
func now_playing_text_id() -> int:
	return 0

func position_ms() -> int:
	return _now() - int(state.get("start", _now()))
