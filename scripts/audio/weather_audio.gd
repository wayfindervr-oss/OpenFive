class_name GtaWeatherAudio
extends Node
## Weather sounds from the game's data (world_audio.json):
## * rain: rain_heavy_master looped (its TwinLoops), rain_puddle_master's drops retriggered every
##   90 ms on wet ground (its SequentialOverlapSounds), around the listener,
##   level from the weather's rain amount (QuestWorld.weather.rain 0..1; INFERRED: linear in
##   amplitude); inside a vehicle the rain is heard through the roof (INFERRED stand-in: the
##   same loops low-passed at 1.2 kHz and 6 dB down; the game's own interior rain routing is
##   code);
## * wind: the current weather type's WeatherAudioSettings (its bed sound and wind sounds),
##   blended with the next type's during a transition; level = the settings' strength x the
##   weather's wind amount (INFERRED: 0.35 + 0.65 x wind);
## * thunder: THUNDER_SOUNDS (world_audio.json named thunder_roll / thunder_strike): in a
##   thunderstorm a roll every THUNDER_GAP_S (random) and now and then a strike (INFERRED timing:
##   the game's lightning scheduling is code), heard flat (2D: the sounds' own two tracks).
## Driven by `cur` / `nxt` / `blend` / `rain` / `wind` / `wetness` (set from the weather
## node by GtaAudio, or directly by audio_render).

const Voice := preload("res://scripts/audio/sound_voice.gd")
const FADE_PER_S := 0.5
const RAIN_SPREAD := 0.5          ## FITTED: the twin pairs at +-0.5 (0.3: L/R correlation 0.95 at Legion, the game's 0.86)
## FITTED (capture 2026-10-13, rain Legion 14:00): the bed came out +4.5 LUFS over the game
const RAIN_TRIM_DB := -4.5
const DROP_SPREAD := 0.35         ## puddle drops: random pan within this
const THUNDER_GAP_S := Vector2(9.0, 28.0)
const STRIKE_CHANCE := 0.3

var cur := "clear"
var nxt := "clear"
var blend := 0.0
var rain := 0.0
var wind := 0.0
var wetness := 0.0
var inside := false                  ## the listener is in a vehicle

var _sounds: Dictionary = {}
var _weather: Dictionary = {}
var _named: Dictionary = {}
var _loops: Dictionary = {}          ## key -> {players: Array, gain: float (smoothed)}
var _rng := RandomNumberGenerator.new()

func _ready() -> void:
	_sounds = Voice.table("world_sounds.json")
	var w := Voice.table("world_audio.json")
	_weather = w.get("weather", {})
	_named = w.get("named", {})
	_rng.randomize()
	_thunder_t = _rng.randf_range(2.0, THUNDER_GAP_S.x)

## The sound's own ParameterTransformSound volume curve (the first one under its wrappers): the
## game drives its input with the rain level; here the weather's rain amount is that input
## (INFERRED: the variable's name is not public). Output type 0 read as linear gain between the
## output's min and max. Without a transform: the amount itself.
## (out_type: which of the transform's outputs - 0 volume, 5 the low-pass position; -1 when absent)
static func transform_gain(sounds: Dictionary, h: String, x: float, out_type: int = 0) -> float:
	var key := h
	for depth in 6:
		var s: Variant = sounds.get(key)
		if s == null:
			break
		if s["type"] == "ParameterTransformSound" and not s.get("transforms", []).is_empty():
			var t: Dictionary = s["transforms"][0]
			var lo := float(t["in"][0])
			var hi := float(t["in"][1])
			var u := clampf((x - lo) / maxf(hi - lo, 0.0001), 0.0, 1.0)
			for o in t["outputs"]:
				if int(o["type"]) != out_type:
					continue
				var pts: Array = o["points"]
				var y := float(pts.back()[1]) if not pts.is_empty() else u
				for i in range(1, pts.size()):
					if u <= float(pts[i][0]):
						var a: Array = pts[i - 1]
						var b: Array = pts[i]
						y = lerpf(float(a[1]), float(b[1]), (u - float(a[0])) / maxf(float(b[0]) - float(a[0]), 0.0001))
						break
				return lerpf(float(o["out"][0]), float(o["out"][1]), y)
			return u if out_type == 0 else -1.0
		var kids: Array = s.get("children", [])
		if kids.is_empty():
			break
		key = kids[0] if kids[0] is String else "%08x" % int(kids[0])
	return x if out_type == 0 else -1.0

func _want() -> Dictionary:
	var want := {}
	var r := clampf(rain, 0.0, 1.0)
	if r > 0.01:
		var h := str(_named.get("rain_heavy_master", ""))
		want["rain"] = [h, transform_gain(_sounds, h, r)]
	for pair in [[cur, 1.0 - blend], [nxt, blend]]:
		var ws: Dictionary = _weather.get(String(pair[0]).to_lower(), {})
		var g := float(pair[1]) * float(ws.get("strength", 0.0)) * (0.35 + 0.65 * clampf(wind, 0.0, 1.0))
		if g <= 0.001:
			continue
		var sounds: Array = [ws.get("bed", "")] + Array(ws.get("wind", []))
		for h in sounds:
			if str(h).is_empty():
				continue
			var key := "wind_" + str(h)
			var prev: float = want.get(key, ["", 0.0])[1]
			want[key] = [str(h), prev + g]
	return want

## rain_puddle_master is two SequentialOverlapSounds of randomised drop one-shots retriggered
## every `delay` ms (90): each tick plays the sound again (a fresh random drop per branch).
const PUDDLE_DELAY_S := 0.09
var _puddle_t := 0.0

func _puddles(delta: float) -> void:
	var h := str(_named.get("rain_puddle_master", ""))
	# the puddle sound's own volume curve over the rain amount (as the bed's), x the wetness
	var g := transform_gain(_sounds, h, clampf(rain, 0.0, 1.0)) * clampf(wetness, 0.0, 1.0)
	if g <= 0.01:
		return
	_puddle_t -= delta
	while _puddle_t <= 0.0:
		_puddle_t += PUDDLE_DELAY_S
		var db := linear_to_db(g) - (6.0 if inside else 0.0) + RAIN_TRIM_DB
		for p in Voice.play(_sounds, h, self, null, false, db, 4.0, _rng):
			if is_instance_valid(p):
				# each drop lands somewhere around the listener: a random place in the stereo field
				var pan := _rng.randf_range(-DROP_SPREAD, DROP_SPREAD)
				p.set("bus", AudioBuses.panned(AudioBuses.filtered("SFX", 1200.0 if inside else 24000.0, 0.0), pan))

var _thunder_t := 5.0

func _thunder(delta: float) -> void:
	if cur.to_lower() != "thunder" and not (nxt.to_lower() == "thunder" and blend > 0.5):
		return
	_thunder_t -= delta
	if _thunder_t > 0.0:
		return
	_thunder_t = _rng.randf_range(THUNDER_GAP_S.x, THUNDER_GAP_S.y)
	var key := "thunder_strike" if _rng.randf() < STRIKE_CHANCE else "thunder_roll"
	Voice.play(_sounds, str(_named.get(key, "")), self, null, false, -6.0 if inside else 0.0, 4.0, _rng)

func _process(delta: float) -> void:
	var t0 := Time.get_ticks_usec()
	_process_body(delta)
	FrameProbe.add("weather_audio", Time.get_ticks_usec() - t0)

func _process_body(delta: float) -> void:
	_puddles(delta)
	_thunder(delta)
	var want := _want()
	for key in want:
		if not _loops.has(key):
			var ps: Array = Voice.play(_sounds, want[key][0], self, null, true, -80.0, 4.0, _rng, "SFX")
			# a multitrack bed of several loops (the rain's four twin loops, the wind sets): spread
			# across the stereo field, alternately left / right at RAIN_SPREAD (INFERRED: the game's
			# multitrack routing is code; the captured rain is stereo, correlation 0.86 at Legion)
			# (a twin loop's two halves share one place: they take turns)
			if ps.size() > 1:
				var slot := {}
				for p in ps:
					var id: String = str((p.get_meta("twin") as Dictionary)["id"]) if p.has_meta("twin") else str(p.get_instance_id())
					if not slot.has(id):
						slot[id] = slot.size()
				for p in ps:
					if float(p.get_meta("pan", 0.0)) == 0.0:
						var id: String = str((p.get_meta("twin") as Dictionary)["id"]) if p.has_meta("twin") else str(p.get_instance_id())
						var pan := RAIN_SPREAD * (-1.0 if int(slot[id]) % 2 == 0 else 1.0) if slot.size() > 1 else 0.0
						# phantom sounds round: an odd number of places put one more on the left: the odd one out in the
						# middle (INFERRED, as the spread itself)
						if slot.size() % 2 == 1 and int(slot[id]) == slot.size() - 1:
							pan = 0.0
						p.set_meta("pan", pan)
						p.set("bus", AudioBuses.panned(str(p.get("bus")), pan))
			_loops[key] = {"players": ps, "gain": 0.0, "inside": false}
	for key in _loops.keys():
		var l: Dictionary = _loops[key]
		var target: float = want[key][1] if want.has(key) else 0.0
		var g: float = move_toward(float(l["gain"]), target, FADE_PER_S * delta)
		l["gain"] = g
		var through_roof: bool = inside and key == "rain"
		if through_roof != bool(l["inside"]):
			l["inside"] = through_roof
			for p in l["players"]:
				if is_instance_valid(p):
					p.set("bus", AudioBuses.panned(AudioBuses.filtered("SFX", 1200.0 if through_roof else 24000.0, 0.0), float(p.get_meta("pan", 0.0))))
		Voice.drive(l["players"], g * (0.5 if through_roof else 1.0) * (db_to_linear(RAIN_TRIM_DB) if key == "rain" else 1.0))
		if g <= 0.0 and not want.has(key):
			Voice.stop(l["players"])
			_loops.erase(key)
