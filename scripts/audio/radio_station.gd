class_name GtaRadioStation
extends Node
## One GTA V radio station rebuilt from the game's metadata (gamedata/audio/radio.json,
## converter/gta5/audio_radio.py). The sequencer below is a line-by-line port of
## audio_radio.schedule(): same rules, same xorshift32 generator, so a station
## produces the same programme in the converter and in the game (checked by
## scripts/audio/audio_selftest.gd against the converter's test vector).
##
## Stations run in "station time" (ms since the session's radio epoch), so a
## station is mid-song when tuned in, like the game. Music plays on one player,
## DJ talk-over on a second one with the music ducked; waves still encrypted at
## convert time have no file and play as silence of the right length.

signal segment_started(kind: String, name: String)

const Bank := preload("res://scripts/audio/gta_audio_bank.gd")

var station: Dictionary = {}
var news: Array = []
var rules: Dictionary = {}
var seed := 1
var hour := 12
## Set before generating: the first song is this track sound (hash), not a random pick.
var forced_sound := -1
## Set before generating (capture alignment): the track sounds that follow the first song, in order.
var forced_after: Array = []
var bus := AudioBuses.bus("Music")
var volume_db := 0.0
## Positional output (e.g. a static emitter or a parked car); null = 2D (in-car).
var emitter: Node3D = null
## world radios: the distance (m) where the level starts to fall (inverse distance beyond)
var emitter_unit_size := 10.0
## world radios: Godot 3D pan strength of the emitter players
var emitter_panning := 1.0

var segments: Array = []        # generated so far, sorted by start
var _gen_t := 0                 # sequencer clock (ms)
var _rng := 0
var _recent: Dictionary = {}
var _last: Dictionary = {}
var _songs_to_ads := 0
var _epoch_ms := 0

static func load_manifest() -> Dictionary:
	var m: Variant = Bank.load_json("radio.json")
	return m if m is Dictionary else {}

func setup(manifest: Dictionary, station_key: String, p_seed: int = 1, p_hour: int = 12) -> bool:
	for s in manifest.get("stations", []):
		if s["key"] == station_key:
			station = s
	if station.is_empty():
		return false
	news = manifest.get("globals", {}).get("news", [])
	rules = manifest.get("rules", {})
	seed = p_seed
	hour = p_hour
	_reset()
	return true

func _reset() -> void:
	segments.clear()
	_gen_t = 0
	_rng = (seed ^ Bank.joaat(station["key"])) & 0xFFFFFFFF
	if _rng == 0:
		_rng = 0x9E3779B9
	_recent.clear()
	_last.clear()
	var r: Array = rules["songs_between_ads"]
	_songs_to_ads = _range(int(r[0]), int(r[1]))

# -- xorshift32 (identical to audio_radio.Rng) --------------------------------
func _next() -> int:
	var x := _rng
	x ^= (x << 13) & 0xFFFFFFFF
	x ^= x >> 17
	x ^= (x << 5) & 0xFFFFFFFF
	_rng = x & 0xFFFFFFFF
	return _rng

func _frac() -> float:
	return float(_next()) / 4294967296.0

func _range(lo: int, hi: int) -> int:
	return lo + _next() % (hi - lo + 1)

func _pick(items: Array, key: String) -> Variant:
	if items.is_empty():
		return null
	var recent: Array = _recent.get(key, [])
	var pool: Array = []
	for i in items.size():
		if not recent.has(i):
			pool.append(i)
	if pool.is_empty():
		pool = range(items.size())
	var k: int = pool[_next() % pool.size()]
	recent.append(k)
	var keep := mini(int(rules["history"]), items.size() - 1)
	while recent.size() > keep:
		recent.pop_front()
	_recent[key] = recent
	return items[k]

func _due(kind: String) -> bool:
	return _gen_t - int(_last.get(kind, -1000000000)) >= int(rules["min_gap_ms"].get(kind, 0))

func _dj_line(kinds: Array) -> Variant:
	var dj: Dictionary = station.get("dj", {})
	for k in kinds:
		var lines: Array = dj.get(k, [])
		var base: String = k.split(":")[0]
		if not lines.is_empty() and _due(base):
			var w: Variant = _pick(lines, "dj:" + k)
			_last[base] = _gen_t
			return w
	return null

func _add(tr: Dictionary, kind: String) -> void:
	segments.append({"start": _gen_t, "kind": kind, "file": tr.get("file", ""), "dur": int(tr["duration_ms"]),
		"name": String(tr["container"]).get_slice("/", 1), "duck": 0.0, "text_id": int(tr.get("text_id", 0))})
	_gen_t += int(tr["duration_ms"])

func _add_dj(at: int, w: Dictionary, dur: int) -> void:
	segments.append({"start": at, "kind": "dj", "file": w.get("file", ""), "dur": dur, "name": w["name"],
		"duck": float(rules["dj_duck_db"])})

## Any of the station's tracks (or a news item) by its track sound hash, with "_kind".
func _find_sound(h: int) -> Dictionary:
	var tracks: Dictionary = station.get("tracks", {})
	for kind in tracks:
		for tr in tracks[kind]:
			if tr is Dictionary and int(tr.get("sound", -1)) == h:
				var d: Dictionary = (tr as Dictionary).duplicate()
				d["_kind"] = kind
				return d
	for tr in news:
		if tr is Dictionary and int(tr.get("sound", -1)) == h:
			var d2: Dictionary = (tr as Dictionary).duplicate()
			d2["_kind"] = "news"
			return d2
	return {}

## One sequencer step: a song plus whatever follows it (port of the loop body).
func _generate_step() -> bool:
	var tracks: Dictionary = station.get("tracks", {})
	var music: Array = tracks.get("music", [])
	if music.is_empty():
		return false
	var ads: Array = tracks.get("advert", [])
	var idents: Array = tracks.get("ident", [])
	var solos: Array = tracks.get("dj_solo", [])
	var talk := (int(station["flags"]) & 3) == 1
	var song: Dictionary = {}
	if forced_sound < 0 and not forced_after.is_empty():
		# capture alignment: what the game played next (the log's later track sounds), in order
		var tr: Dictionary = _find_sound(int(forced_after.pop_front()))
		if not tr.is_empty():
			_add(tr, String(tr.get("_kind", "music")))
			segments.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a["start"] < b["start"])
			return true
	if forced_sound >= 0:
		# capture alignment: the real game's log names the song playing (track sound hash)
		for m in music:
			if int(m["sound"]) == forced_sound:
				song = m
		forced_sound = -1
	if song.is_empty():
		song = _pick(music, "music")
	var start := _gen_t
	var stem: String = String(song["container"]).get_slice("/", 1)
	if song.get("intro") != null and _frac() < float(rules["p_dj_intro"]):
		var mh: Array = rules["morning_hours"]
		var eh: Array = rules["evening_hours"]
		var tod := ""
		if hour >= int(mh[0]) and hour < int(mh[1]):
			tod = "morning"
		elif hour >= int(eh[0]) and hour < int(eh[1]):
			tod = "evening"
		var kinds: Array = ["intro:" + stem]
		if tod != "":
			kinds.append(tod)
		kinds.append("general")
		var w: Variant = _dj_line(kinds)
		if w != null and int(w["rate"]) > 0:
			var win: int = int(song["intro"][1]) - int(song["intro"][0])
			var dur: int = int(w["samples"]) * 1000 / int(w["rate"])
			if dur <= win:
				_add_dj(start + int(song["intro"][1]) - dur, w, dur)
	_add(song, "music")
	if not forced_after.is_empty():
		segments.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a["start"] < b["start"])
		return true   # the logged sequence decides what follows
	_songs_to_ads -= 1
	var next_is_ads := not ads.is_empty() and _songs_to_ads <= 0
	var next_is_news := not news.is_empty() and talk and _due("news")
	if song.get("outro") != null and _frac() < float(rules["p_dj_outro"]):
		var kinds2: Array = []
		if next_is_news:
			kinds2.append("to_news")
		if next_is_ads:
			kinds2.append("to_ad")
		kinds2.append("general")
		var w2: Variant = _dj_line(kinds2)
		if w2 != null and int(w2["rate"]) > 0:
			var win2: int = int(song["outro"][1]) - int(song["outro"][0])
			var dur2: int = int(w2["samples"]) * 1000 / int(w2["rate"])
			if dur2 <= win2:
				_add_dj(start + int(song["outro"][0]), w2, dur2)
	if next_is_news:
		_add(_pick(news, "news"), "news")
		_last["news"] = _gen_t
	if next_is_ads:
		var apb: Array = rules["ads_per_break"]
		var n := mini(_range(int(apb[0]), int(apb[1])), int(rules["max_back_to_back"]["advert"]))
		for i in n:
			_add(_pick(ads, "advert"), "advert")
		var sba: Array = rules["songs_between_ads"]
		_songs_to_ads = _range(int(sba[0]), int(sba[1]))
	if not solos.is_empty() and _due("dj_solo") and _frac() < float(rules["p_dj_solo_after_song"]):
		_add(_pick(solos, "dj_solo"), "dj_solo")
		_last["dj_solo"] = _gen_t
	elif not idents.is_empty() and _frac() < float(rules["p_ident_after_song"]):
		_add(_pick(idents, "ident"), "ident")
	segments.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a["start"] < b["start"])
	return true

## Generates the programme up to `t_ms`.
func generate_until(t_ms: int) -> void:
	while _gen_t <= t_ms:
		if not _generate_step():
			return

# -- playback ----------------------------------------------------------------
## Segments are armed PREROLL_MS before they are due: a fresh player starts a
## two-entry AudioStreamPlaylist [silence of exactly (start - now), segment], so a
## segment's first sample lands on its scheduled time whatever the frame timing
## (critic round 2: starting segments from _process put an ident 64 ms late).
## Only what is already running at tune-in is started mid-way (seek).
const PREROLL_MS := 300

## Optional clock override returning engine ms (the offline renderer drives the
## station from the audio clock instead of wall time).
var clock := Callable()
var _started := false
var _armed: Dictionary = {}   # segment key -> AudioStreamPlayer(3D) or null (no audio)

## Starts playback with the station clock at `station_ms_now` (the radio runs on
## a session-wide clock, so every station is somewhere in its programme).
func start(station_ms_now: int = 0) -> void:
	_epoch_ms = _now() - station_ms_now
	_started = true
	_update(station_time_ms())

func _now() -> int:
	return clock.call() if clock.is_valid() else Time.get_ticks_msec()

## The song playing now (station clock): its now-playing text id (the AWC "trackid"
## marker: GXT "<id>A" artist, "<id>S" title in trackid.gxt2), 0 when no song is on.
func now_playing_text_id() -> int:
	var t := station_time_ms()
	for s in segments:
		if s["kind"] == "music" and int(s["start"]) <= t and t < int(s["start"]) + int(s["dur"]):
			return int(s.get("text_id", 0))
	return 0

func station_time_ms() -> int:
	return _now() - _epoch_ms

static func _key(s: Dictionary) -> String:
	return "%d|%s|%s" % [int(s["start"]), s["kind"], s["name"]]

func _make_player() -> Node:
	var p: Node
	if emitter != null:
		var p3 := AudioBuses.setup_3d(AudioStreamPlayer3D.new())
		p3.unit_size = emitter_unit_size
		p3.panning_strength = emitter_panning
		p3.max_db = 0.0
		emitter.add_child(p3)
		p = p3
	else:
		var p2 := AudioStreamPlayer.new()
		add_child(p2)
		p = p2
	p.set("bus", bus)
	return p

static func _silence(ms: int) -> AudioStreamWAV:
	var rate := int(AudioServer.get_mix_rate())
	var w := AudioStreamWAV.new()
	w.format = AudioStreamWAV.FORMAT_16_BITS
	w.mix_rate = rate
	var d := PackedByteArray()
	d.resize(maxi(int(ms * rate / 1000), 1) * 2)
	w.data = d
	return w

func _arm(seg: Dictionary, t: int) -> void:
	var key := _key(seg)
	_armed[key] = null
	var file: String = seg["file"]
	var wait := int(seg["start"]) - t
	if Bank.is_source(file):
		# the game's own ADPCM, decoded on a worker thread; the pre-roll is pushed as exact silence
		var sp := _make_player()
		var v := Bank.source_voice(file, sp)
		if v == null:
			sp.queue_free()
			return
		v.play(maxf(-wait, 0) / 1000.0, maxf(wait, 0) / 1000.0)
		sp.set_meta("seg", seg)
		_armed[key] = sp
		segment_started.emit(seg["kind"], seg["name"])
		return
	var s := Bank.stream(file)
	if s == null:
		return  # missing: silence of the right length
	var p := _make_player()
	if wait > 0:
		var pl := AudioStreamPlaylist.new()
		pl.fade_time = 0.0
		pl.loop = false
		pl.stream_count = 2
		pl.set_list_stream(0, _silence(wait))
		pl.set_list_stream(1, s)
		p.set("stream", pl)
		p.call("play")
	else:
		p.set("stream", s)
		p.call("play", -wait / 1000.0)
	p.set_meta("seg", seg)
	_armed[key] = p
	segment_started.emit(seg["kind"], seg["name"])

func _process(_delta: float) -> void:
	if _started and not station.is_empty():
		_update(station_time_ms())

## Stability round 14: segments that ended over a minute ago are dropped (a station tuned 6 h into the session clock
## generated 250 segments, and every frame's _update walked them all).
func _prune(t: int) -> void:
	var n := 0
	while n < segments.size() and int(segments[n]["start"]) + int(segments[n]["dur"]) < t - 60000 \
			and not _armed.has(_key(segments[n])):
		n += 1
	if n > 0:
		for i in n:
			_pf.erase(_key(segments[i]))
		segments = segments.slice(n)

## True once one of its segments plays (GtaAudio's tune latency: the tune -> the station on the air).
func playing_now() -> bool:
	for k in _armed:
		var p: Node = _armed[k]
		if p != null and is_instance_valid(p) and bool(p.get("playing")):
			return true
	return false

## A station off the air (the car radio tuned elsewhere): its players go, its programme and clock stay (resume).
func suspend() -> void:
	for k in _armed:
		var p: Node = _armed[k]
		if p != null and is_instance_valid(p):
			p.queue_free()
	_armed.clear()
	_pf.clear()   # (asked again when it is back: the bank may have dropped them meanwhile)
	_started = false

## The programme generated to `station_ms` + 60 s and the files due within 15 s read ahead (any thread: a station
## off the air, warmed on a worker before the player can tune to it).
func prepare(station_ms: int) -> void:
	generate_until(station_ms + 60000)
	_prune(station_ms)
	for s in segments:
		var st: int = int(s["start"])
		if st > station_ms + 15000:
			break
		if st + int(s["dur"]) > station_ms:
			Bank.prefetch(s["file"], true)

## World radios (ambient emitters, perf round 2): a segment is armed only once its file is in (Bank.prefetch on a
## worker), late by that load at most (it then starts at its offset), never read on the main thread
var lazy_arm := false
## Stability round 14 (the car radio "instant, as in the game"): the segments' files read ahead of the pool's normal
## work (the car radio; world radios stay at normal priority)
var prefetch_high := false
var _pf: Dictionary = {}   ## segment key -> true: its file was asked for

func _update(t: int) -> void:
	generate_until(t + 60000)
	_prune(t)
	var duck := 0.0
	for s in segments:
		var st: int = int(s["start"])
		if st > t + 15000:
			break
		var end := st + int(s["dur"])
		if end <= t:
			continue
		var sk := _key(s)
		if not _pf.has(sk):
			_pf[sk] = true
			Bank.prefetch(s["file"], prefetch_high)  # worker-thread load, 15 s ahead (once a segment)
		if st <= t + PREROLL_MS and not _armed.has(_key(s)) and (not lazy_arm or Bank.is_ready(s["file"])):
			_arm(s, t)
		if s["kind"] == "dj" and st <= t:
			duck = float(s["duck"])
	for k in _armed.keys():
		var p: Node = _armed[k]
		if p == null or not is_instance_valid(p):
			continue
		var seg: Dictionary = p.get_meta("seg")
		if int(seg["start"]) + int(seg["dur"]) + 2000 < t:
			p.queue_free()
			_armed.erase(k)
			continue
		var dj: bool = seg["kind"] == "dj"
		p.set("volume_db", volume_db + Bank.headroom_db(seg["file"]) + (0.0 if dj else duck))
