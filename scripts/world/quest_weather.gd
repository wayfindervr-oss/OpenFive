extends Node
## Game clock and weather state, driven by the game's own data
## (scripts/world/quest_timecycle.gd, from weather.xml and the w_*.xml timecycles).
##
## Clock: absolute game minutes; GTA V runs one game minute per 2 real
## seconds (minutes_per_second 0.5), adjustable for testing.
## Weather: either the game's weather cycle (weather.xml WeatherCycles: types
## with TimeMult units, run in order and wrapped; position from the game clock)
## or a forced type (fast travel / script / test) reached with a transition.
## Each entry's last `transition_minutes` blend into the next entry.
## Engine constants not in the data (FORMATS.md, "Environment"): one cycle
## unit = environment.json cycle_unit_minutes (60 game minutes), transition
## 60 game minutes, wetness and drying rates below.
##
## Command line: --time=HH:MM  --weather=<type or GTA.Weather name>
##               --timescale=<game minutes per real second>  --freeze-time

signal frame_changed

const GTA_NAMES := {
	"EXTRASUNNY": "EXTRASUNNY", "CLEAR": "CLEAR", "CLOUDS": "CLOUDS", "SMOG": "SMOG", "FOGGY": "FOGGY",
	"OVERCAST": "OVERCAST", "RAINING": "RAIN", "RAIN": "RAIN", "THUNDERSTORM": "THUNDER", "THUNDER": "THUNDER",
	"CLEARING": "CLEARING", "NEUTRAL": "NEUTRAL", "SNOWING": "SNOW", "SNOW": "SNOW", "BLIZZARD": "BLIZZARD",
	"SNOWLIGHT": "SNOWLIGHT", "CHRISTMAS": "XMAS", "XMAS": "XMAS", "HALLOWEEN": "HALLOWEEN",
}

## wetness rises to the rain amount in this many game minutes, and dries at
## timecycle water_drying_speed_mult x 1/DRY_MINUTES per game minute
const WET_MINUTES := 20.0
const DRY_MINUTES := 120.0

var tc  # quest_timecycle.gd
var game_minutes := 14.0 * 60.0
var minutes_per_second := 0.5
var frozen := false
## Held behind the loading screen (QuestWorld: the world's first load, a fast travel, a respawn): no clock, no weather
## transition, no wetting or drying. GTA V's clock does not run while its loading screen is up; ours ran 14:00 ->
## 19:00 over the headset's 12-minute load (10-28 (2)) and the player arrived at dusk.
var load_hold := false
var forced := ""          # "" = the weather cycle
var _from := "CLEAR"      # forced transition source
var _forced_t := 1.0      # 0..1 progress of the forced transition
var transition_minutes := 60.0
var unit_minutes := 60.0

var cur := "CLEAR"
var nxt := "CLEAR"
var blend := 0.0
## blended weather.xml parameters
var rain := 0.0
var snow := 0.0
var wind := 0.0
## step 1 round 29: the wind now (gusting between WindMin and WindMax), its compass heading (deg, towards) and a
## script override (SET_WIND_DIRECTION; < 0 = the drifting default)
var wind_now := 0.0
var wind_heading := 225.0
var wind_heading_set := -1.0
var fog := 0.0
var lightning := 0.0
var sun_amount := 1.0
var wetness := 0.0
var snow_cover := 0.0
## the game's ground-snow pass (FORCE_SNOW_PASS: on in the holiday event, off in
## story mode): white cover on upward faces, snow-topped foliage, snow tracks.
## Independent of the weather type (XMAS alone gives falling snow and slush).
var snowpass := false
var _last_emit := -1e9

## `args`: the command line (quest_world adds the headset's arguments file).
func setup(timecycle, args := PackedStringArray()) -> void:
	tc = timecycle
	transition_minutes = float(tc.doc.get("transition_minutes", 60.0))
	unit_minutes = float(tc.doc.get("cycle_unit_minutes", 60.0))
	# default: 14:00 Clear (the fidelity references' state); `--weather=cycle`
	# runs the game's weather cycle. Scripted captures freeze the clock unless
	# they ask for a time scale, so their frames do not depend on load time.
	set_weather("CLEAR", 0.0)
	var capture := false
	var scaled := false
	for a in args:
		capture = capture or a.begins_with("--capture=")
		scaled = scaled or a.begins_with("--timescale=")
	if capture and not scaled:
		frozen = true
	for a in args:
		if a.begins_with("--time="):
			var p := a.trim_prefix("--time=").split(":")
			set_time(int(p[0]), int(p[1]) if p.size() > 1 else 0)
		elif a == "--weather=cycle":
			use_cycle()
		elif a.begins_with("--weather="):
			set_weather(a.trim_prefix("--weather="), 0.0)
		elif a.begins_with("--timescale="):
			minutes_per_second = float(a.trim_prefix("--timescale="))
		elif a == "--snowpass":
			set_snowpass(true)
		elif a == "--freeze-time":
			frozen = true
	_update(true)
	print("[weather] %02d:%02d %s (%s), %.2f game min/s%s" % [int(hour()), int(fposmod(game_minutes, 60.0)),
		cur, "forced" if forced != "" else "cycle", minutes_per_second, " frozen" if frozen else ""])

static func canonical(name: String) -> String:
	var n := name.strip_edges().to_upper()
	return GTA_NAMES.get(n.replace("_", ""), n)

func hour() -> float:
	return fposmod(game_minutes / 60.0, 24.0)

func set_time(h: int, m: int) -> void:
	var day := floorf(game_minutes / 1440.0)
	game_minutes = day * 1440.0 + h * 60.0 + m
	_update(true)

## Force a weather type (GTA.Weather or weather.xml name); `minutes` = game
## minutes of transition from the current state (0 = at once).
func set_weather(name: String, minutes := -1.0) -> void:
	if name.to_lower().ends_with("+snowpass"):
		name = name.substr(0, name.length() - 9)
		set_snowpass(true)
	var w := canonical(name)
	if tc != null and not tc.has_weather(w):
		push_warning("quest_weather: no weather %s" % w)
		return
	_from = cur if blend < 0.5 else nxt
	forced = w
	var m := transition_minutes if minutes < 0.0 else minutes
	_forced_t = 1.0 if m <= 0.0 else 0.0
	_forced_rate = 0.0 if m <= 0.0 else 1.0 / m
	if m <= 0.0:
		_from = w
		wetness = _target_wet(w)
		snow_cover = 1.0 if snowpass else 0.0
	_update(true)

var _forced_rate := 0.0

func set_snowpass(on: bool) -> void:
	snowpass = on
	_update(true)

func use_cycle() -> void:
	forced = ""
	_update(true)

## (current, next, blend) of the weather cycle at an absolute game time
## (same rule as converter/environment.py weather_at()).
func cycle_at(minutes: float) -> Array:
	var cyc: Array = tc.doc.get("weather_cycle", [])
	if cyc.is_empty():
		return ["CLEAR", "CLEAR", 0.0]
	var total := 0.0
	for e in cyc:
		total += float(e[1]) * unit_minutes
	var t := fposmod(minutes, total)
	for i in cyc.size():
		var d := float(cyc[i][1]) * unit_minutes
		if t < d:
			var n: String = cyc[(i + 1) % cyc.size()][0]
			var tr := minf(transition_minutes, d)
			var f := 0.0
			if t > d - tr and n != cyc[i][0]:
				f = (t - (d - tr)) / tr
			return [cyc[i][0], n, clampf(f, 0.0, 1.0)]
		t -= d
	return [cyc[-1][0], cyc[0][0], 0.0]

func _target_wet(w: String) -> float:
	return float(tc.param(w, "Rain", 0.0)) if tc else 0.0

## The wetness the ground tends to: the weather's Rain, and while it snows its Snow
## (step 2 round 9: without the snow pass the game's SNOW / SNOWLIGHT / BLIZZARD rows
## show evenly damp, darkened ground (floor 111-124 against our dry 140-147, and as
## little mottle as the rain row), after a forward clock jump that dried the rain; the
## 03:00 Clear row right after BLIZZARD is dry, so snow wetness does not linger the way
## rain's does: the capture carries only the rain part)
## step 2 round 12: 1 -> 0. On the unsharpened 21:19 recapture the snow rows' ground is light (blizzard floor 161,
## snow 18:00 144) and our snow-wet floor was 99-127; at 0 blizzard MAD 38.7 -> 34.9 (0.5: the round's test t2),
## snow 18:00 MAD unchanged. The darkening the round 9 frames showed came with the rain carried into them
var SNOW_WET_K := float(OS.get_environment("QC_SNOW_WET_K")) if OS.has_environment("QC_SNOW_WET_K") and not OS.has_feature("template") else 0.0
func wet_target() -> float:
	return maxf(rain, snow * SNOW_WET_K)

func _process(delta: float) -> void:
	var t0 := Time.get_ticks_usec()
	_process_body(delta)
	FrameProbe.add("weather", Time.get_ticks_usec() - t0)

func _process_body(delta: float) -> void:
	if tc == null or load_hold:
		return
	var dm := 0.0 if frozen else delta * minutes_per_second
	game_minutes += dm
	if forced != "" and _forced_t < 1.0:
		_forced_t = minf(1.0, _forced_t + dm * _forced_rate) if dm > 0.0 else minf(1.0, _forced_t + delta / 4.0)
	# wetness follows the rain; drying speed from the timecycle
	var target := wet_target()
	if wetness < target:
		wetness = minf(target, wetness + maxf(dm, delta / 60.0) / WET_MINUTES)
	elif wetness > target:
		var dry := float(_dry_mult) / DRY_MINUTES
		wetness = maxf(target, wetness - dm * dry)
	_update(false)

var _dry_mult := 1.0
const BUDGET_SKIP := 4

func _update(force: bool) -> void:
	if tc == null:
		return
	if forced != "":
		cur = _from
		nxt = forced
		blend = _forced_t
		if blend >= 1.0:
			cur = forced
			_from = forced
			blend = 0.0
	else:
		var c := cycle_at(game_minutes)
		cur = c[0]
		nxt = c[1]
		blend = c[2]
	rain = _p("Rain")
	snow = _p("Snow")
	wind = lerpf(_p("WindMin"), _p("WindMax"), 0.5)
	# step 1 round 29: the wind as the game's weather varies it: its speed between the weather's WindMin and WindMax
	# (gusts) and a heading that drifts, both smooth functions of the world clock (deterministic per world time;
	# no data file holds a direction: the game sets it at run time, SET_WIND_DIRECTION, which wind_heading_set
	# overrides). Read by the foliage (quest_environment gta_wind) and the precipitation.
	var gm := game_minutes
	var g := 0.5 + 0.35 * sin(gm * 0.71) + 0.15 * sin(gm * 2.3 + 1.7)
	wind_now = lerpf(_p("WindMin"), _p("WindMax"), clampf(g, 0.0, 1.0))
	if wind_heading_set < 0.0:
		wind_heading = fposmod(225.0 + 50.0 * sin(gm / 173.0) + 20.0 * sin(gm / 41.0 + 0.6), 360.0)
	else:
		wind_heading = wind_heading_set
	fog = _p("Fog")
	sun_amount = _p("Sun")
	lightning = lerpf(1.0 if tc.param(cur, "Lightning", false) else 0.0, 1.0 if tc.param(nxt, "Lightning", false) else 0.0, blend)
	# the ground-snow pass fades in / out over ~4 s of real time
	snow_cover = move_toward(snow_cover, 1.0 if snowpass else 0.0, get_process_delta_time() / 4.0) if not force else (1.0 if snowpass else 0.0)
	# the environment re-samples the timecycle at most every 0.2 s (a game
	# minute is 2 s), and always on a jump
	var now := Time.get_ticks_msec() / 1000.0
	# (main-thread round 11-10: the re-sample (1.4 ms) waits for a frame with room, at most BUDGET_SKIP frames: it reads
	# the clock it runs at, so a sample 20-90 ms later is the sample of that time. QC_OLD_FRAME_BUDGET=1: on its 0.2 s)
	# freeway main thread (11-12): under lasting pressure the re-sample is handed to the frame's end (FrameBudget.slack:
	# run in a frame that has the time, within the same BUDGET_SKIP frames; it samples the clock it runs at, and the
	# frame's render has its values as it has those of a re-sample at this node's turn). QC_OLD_BUDGET_SLACK=1: asked
	# here, as before.
	if not force and now - _last_emit > 0.2 and FrameBudget.slack(&"weather.env", FrameBudget.LOW, BUDGET_SKIP, _slack_emit):
		return
	if force or (now - _last_emit > 0.2 and FrameBudget.allow(&"weather.env", FrameBudget.LOW, BUDGET_SKIP)):
		_last_emit = now
		# (perf round 72 on High (3): the environment's re-sample apart in the frame's sections)
		var te := Time.get_ticks_usec()
		frame_changed.emit()
		FrameProbe.add("weather.env", Time.get_ticks_usec() - te)
		if not force:
			FrameBudget.done(&"weather.env")

## (the frame's end) the environment's re-sample that was due
func _slack_emit() -> void:
	if tc == null or load_hold:
		return
	_last_emit = Time.get_ticks_msec() / 1000.0
	var te := Time.get_ticks_usec()
	frame_changed.emit()
	FrameProbe.add("weather.env", Time.get_ticks_usec() - te)

func _p(name: String) -> float:
	var a = tc.param(cur, name, 0.0)
	var b = tc.param(nxt, name, 0.0)
	return lerpf(float(a), float(b), blend)

## The timecycle frame for now (weather blend + time of day).
func current_frame() -> Dictionary:
	var fr: Dictionary = tc.frame(cur, nxt, blend, hour())
	_dry_mult = fr.get("water_drying_speed_mult", 1.0)
	return fr
