class_name GtaAmbience
extends Node3D
## World ambience from the game's audio zones (gamedata/audio/ambient.json,
## converter/gta5/audio_ambient.py): ambient zones -> rules -> one-shot or
## looping sounds around the listener, plus static emitters at fixed points.
##
## Rules (inferred; FORMATS.md "Audio: ambience"): a zone is active while the
## listener is inside its activation box/sphere; each active rule within its
## minutes of the day fires every repeat interval (+ random variance) and
## places its sound at a random bearing between min_dist and max_dist from
## the listener (or at the rule's own position when it has one), spawn_height
## metres up. Game-variable conditions are not evaluated yet.
## Static emitters within max_dist play their sound (or radio station) looped.

const Bank := preload("res://scripts/audio/gta_audio_bank.gd")
const Graph := preload("res://scripts/audio/sound_graph.gd")
const Radio := preload("res://scripts/audio/radio_station.gd")
const Voice := preload("res://scripts/audio/sound_voice.gd")
const Twin := preload("res://scripts/audio/twin_loop.gd")
const Weather := preload("res://scripts/audio/weather_audio.gd")
const TICK := 0.25
const MAX_VOICES := 16
const MIN_SPAWN_DIST := 3.0
const EMITTER_ROOM_WET := 0.7
const EMITTER_ROOM_SIZE := 0.6
const EMITTER_PANNING := 0.3
const ROLLOFF_REF_M := 1.15      ## FITTED (round 7, Grove's house radio: StaticEmitter rolloff 200 -> 2.3 m)

var listener: Node3D = null
var minute_of_day := 12 * 60
var bus := AudioBuses.bus("SFX")

var data: Dictionary = {}
var _timer := 0.0
var _next_fire: Dictionary = {}   # rule hash -> seconds (engine time)
var _active_zones: Array = []
var _emitters: Dictionary = {}    # hash -> Node
var _rng := RandomNumberGenerator.new()
var _now := 0.0
var _voices := 0

static func gta_to_godot(g: Array) -> Vector3:
	return Vector3(float(g[0]), float(g[2]), -float(g[1]))

static func godot_to_gta(p: Vector3) -> Vector3:
	return Vector3(p.x, -p.z, p.y)

func _ready() -> void:
	var d: Variant = Bank.load_json("ambient.json")
	data = d if d is Dictionary else {}
	# every run differs (the game never repeats a bed sample-aligned): rule picks, spawn points,
	# loop start points
	_rng.randomize()

static func inside(zone: Dictionary, p: Vector3) -> bool:
	var a: Dictionary = zone["act"]
	var c: Array = a["centre"]
	var d := p - Vector3(float(c[0]), float(c[1]), float(c[2]))
	var sz: Array = a["size"]
	var sc: Array = a["scale"]
	if zone["shape"] == "sphere":
		var r := float(sz[0]) * (float(sc[0]) if float(sc[0]) != 0.0 else 1.0)
		return d.length_squared() <= r * r
	var ang := deg_to_rad(float(a["rot"]))
	var lx := d.x * cos(-ang) - d.y * sin(-ang)
	var ly := d.x * sin(-ang) + d.y * cos(-ang)
	var hx := float(sz[0]) * (float(sc[0]) if float(sc[0]) != 0.0 else 1.0) * 0.5
	var hy := float(sz[1]) * (float(sc[1]) if float(sc[1]) != 0.0 else 1.0) * 0.5
	var hz := float(sz[2]) * (float(sc[2]) if float(sc[2]) != 0.0 else 1.0) * 0.5
	return absf(lx) <= hx and absf(ly) <= hy and absf(d.z) <= hz

# -- phantom sounds round: what the game keeps off until a script turns it on -------------------------------------
## (the 10-21 / 10-22 headset recordings: Barry's clown honks and alien calls at Legion Square, where every session
## starts; 11 prison-break klaxons heard for minutes on the drive past Bolingbroke; FORMATS "Audio: phantom sounds round")
## * AmbientZone flags, tristate pair 1 (bits 2-3): 1 = active from the start, 0 = off until a script enables it.
##   INFERRED from the data: 848 zones have 1; the 39 with 0 are all mission set pieces (Barry 1 / 2's hallucinations
##   and Barry 3's birds at Legion Square, the FIB raid's creaks and explosions, North Yankton, the O'Neil farm fire,
##   the prison break, Zancudo, the docks heist, Humane Labs).
## * StaticEmitter alarm (its AlarmSettings, dat151 field "alarm"): the emitter is an alarm's (the prison's, Zancudo's,
##   Humane Labs', the banks', the FIB building's, Central LS Medical's) and sounds only while that alarm is started
##   (INFERRED: a script's START_ALARM; 71 of 441 emitters). Without the field (an ambient.json exported before this
##   round) an emitter whose waves live in the script banks (script/: loaded by REQUEST_SCRIPT_AUDIO_BANK only) is
##   taken for one: 55 of the 71 (the other 16 are synth alarms, off only with the field).
## Scripts turn them on with set_zone_enabled / set_emitter_enabled (the game's SET_AMBIENT_ZONE_STATE /
## SET_STATIC_EMITTER_ENABLED / START_ALARM).
var zone_overrides: Dictionary = {}      ## zone hash -> bool
var emitter_overrides: Dictionary = {}   ## emitter hash -> bool
var _emitter_alarm: Dictionary = {}      ## emitter hash -> bool (an alarm's), cached

static func zone_enabled_by_default(z: Dictionary) -> bool:
	return ((int(z.get("flags", 0)) >> 2) & 3) != 0

func zone_on(z: Dictionary) -> bool:
	var h: String = z.get("hash", "")
	if zone_overrides.has(h):
		return bool(zone_overrides[h])
	return zone_enabled_by_default(z)

func set_zone_enabled(zone_hash: String, on: bool) -> void:
	zone_overrides[zone_hash] = on

func set_emitter_enabled(emitter_hash: String, on: bool) -> void:
	emitter_overrides[emitter_hash] = on

## True when the emitter belongs to an alarm (off until the alarm starts).
func emitter_is_alarm(e: Dictionary) -> bool:
	var h: String = e["hash"]
	if _emitter_alarm.has(h):
		return _emitter_alarm[h]
	var al := false
	if e.has("alarm"):
		al = str(e["alarm"]) != "00000000" and not str(e["alarm"]).is_empty()
	elif str(e.get("radio_station", "00000000")) == "00000000":
		al = _uses_script_bank(str(e["sound"]), 0)
	_emitter_alarm[h] = al
	return al

func _uses_script_bank(h: String, depth: int) -> bool:
	var s: Variant = data["sounds"].get(h)
	if not (s is Dictionary) or depth > 16:
		return false
	if str(s["type"]) == "SimpleSound":
		return str(s.get("file", "")).begins_with("script/")
	var kids: Array = (s as Dictionary).get("children", []).duplicate()
	if s.has("start_sound"):
		kids.push_front(s["start_sound"])
	for k in kids:
		if _uses_script_bank(k if k is String else "%08x" % int(k), depth + 1):
			return true
	return false

func emitter_on(e: Dictionary) -> bool:
	var h: String = e["hash"]
	if emitter_overrides.has(h):
		return bool(emitter_overrides[h])
	return not emitter_is_alarm(e)

static func in_minutes(mins: Array, m: int) -> bool:
	var a := int(mins[0])
	var b := int(mins[1])
	if a == b:
		return true
	return (m >= a and m < b) if a < b else (m >= a or m < b)

func _process(delta: float) -> void:
	var t0 := Time.get_ticks_usec()
	_process_body(delta)
	FrameProbe.at("amb.done")
	FrameProbe.add("ambient_zones", Time.get_ticks_usec() - t0)

var _t_rules := 0

func _process_body(delta: float) -> void:
	_now += delta
	_timer -= delta
	if _timer > 0.0 or listener == null or data.is_empty():
		return
	# (main-thread round 11-10: the tick (rules, beds, emitters: 2-6 ms) waits for a frame with room, at most 4 frames;
	# QC_OLD_FRAME_BUDGET=1: on its TICK)
	# freeway main thread (11-12): under lasting pressure the tick is handed to the frame's end (FrameBudget.slack: run
	# in a frame that has the time, within the same 4 frames). QC_OLD_BUDGET_SLACK=1: asked here, as before.
	if FrameBudget.slack(&"ambient_zones", FrameBudget.LOW, 4, _slack_tick):
		return
	if not FrameBudget.allow(&"ambient_zones", FrameBudget.LOW, 4):
		return
	_tick()
	FrameBudget.done(&"ambient_zones")

## (the frame's end) the tick that was due
func _slack_tick() -> void:
	if listener == null or not is_instance_valid(listener) or data.is_empty():
		return
	var t0 := Time.get_ticks_usec()
	_tick()
	FrameProbe.add("ambient_zones", Time.get_ticks_usec() - t0)

func _tick() -> void:
	_timer = TICK
	_t_rules = Time.get_ticks_usec()
	var p := godot_to_gta(listener.global_position)
	_active_zones.clear()
	for z in _near(p, "zones"):
		if inside(z, p) and zone_on(z):
			_active_zones.append(z)
	_bed_want.clear()
	for z in _active_zones:
		for rh in _zone_rules(z):
			var r: Dictionary = data["rules"].get(rh, {})
			if r.is_empty() or not in_minutes(r["minutes"], minute_of_day):
				continue
			if _is_bed(rh, r):
				_bed_want[rh] = true
				continue
			# AmbientRule max_local: the rule's own instances alive at once
			var lim := int(r.get("max_local", 0))
			if lim > 0 and int(_rule_live.get(rh, 0)) >= lim:
				continue
			var due: float = _next_fire.get(rh, -1.0)
			if due < 0.0:
				_next_fire[rh] = _now + _rng.randf() * maxf(float(r["repeat_s"][0]), 1.0)
				continue
			if _now >= due:
				if not _fire(r, p, rh, true):
					continue   # its files are loading: tried again at the next tick
				_next_fire[rh] = _now + maxf(float(r["repeat_s"][0]) + _rng.randf() * float(r["repeat_s"][1]), 1.0)
	var ts := Time.get_ticks_usec()
	FrameProbe.add("amb.rules", ts - _t_rules)
	_update_beds()
	var t1 := Time.get_ticks_usec()
	FrameProbe.add("amb.beds", t1 - ts)
	_update_emitters(p)
	var t2 := Time.get_ticks_usec()
	FrameProbe.add("amb.emitters", t2 - t1)
	_update_directional()
	var t3 := Time.get_ticks_usec()
	FrameProbe.add("amb.directional", t3 - t2)
	_update_ocean(p)
	FrameProbe.add("amb.ocean", Time.get_ticks_usec() - t3)

## Rule beds (round 13). A rule that places its sound at its own position (explicit spawn) and re-fires
## within BED_REPEAT_S, or whose sound loops, is a continuous bed: one instance while the rule may play
## (its zone active, its minutes), looped, gone when not. Until round 12 such rules fired like one-shots:
## their loops were never freed (they piled up to MAX_VOICES and then blocked every other ambience
## voice) and LSIA's AIRPORT_IDLE_JETS (explicit, every 5 s, a 1.2 s wave under an endless envelope)
## played nothing at all. Explicit rules are always eligible (not part of num_rules_to_play's pick:
## INFERRED, the game's airport rows hold the jets in all five captures).
## Level: the explicit beds are the zone's far set pieces (jets 450-650 m out): Godot's inverse law at
## the ambience's rolloff reference (1.15 m x volume_curve_scale) put them 40 dB under the game;
## reference BED_UNIT_M x volume_curve_scale / 100 instead (FITTED, LSIA rows before the engine start).
const BED_REPEAT_S := 10.0
var BED_UNIT_M := 40.0
var _beds: Dictionary = {}        # rule hash -> players
var _bed_want: Dictionary = {}
var _bed_kind: Dictionary = {}    # rule hash -> bool (is a bed), cached
var _bed_unit_env := -1.0

func _is_bed(rh: String, r: Dictionary) -> bool:
	if _bed_kind.has(rh):
		return _bed_kind[rh]
	var bed := int(r.get("explicit_spawn", 0)) == 1 and float(r["repeat_s"][0]) <= BED_REPEAT_S
	if not bed:
		for v in Graph.resolve(data["sounds"], r["sound"], _rng):
			if bool(v["loop"]):
				bed = true
				break
	_bed_kind[rh] = bed
	return bed

func _update_beds() -> void:
	if _bed_unit_env < 0.0:
		_bed_unit_env = float(OS.get_environment("QC_BED_UNIT")) if OS.has_environment("QC_BED_UNIT") else 0.0
		if _bed_unit_env > 0.0:
			BED_UNIT_M = _bed_unit_env
	for rh in _beds.keys():
		if not _bed_want.has(rh):
			for pl in _beds[rh]:
				if is_instance_valid(pl):
					pl.queue_free()
			_beds.erase(rh)
	for rh in _bed_want:
		if _beds.has(rh):
			continue
		var r: Dictionary = data["rules"][rh]
		var vv: Variant = _voices_when_ready("bed|" + rh, func() -> Array:
			return Graph.resolve(data["sounds"], r["sound"], _rng, 0, 0.0, 0.0, 0.0, false, str(r.get("category", "0")).hex_to_int()))
		if vv == null:
			continue
		var voices: Array = vv
		# the far-bed law for the explicit set pieces made continuous here (their sound does not loop by
		# itself: the jets); sounds that loop on their own keep the ambience rolloff
		var explicit := int(r.get("explicit_spawn", 0)) == 1 and voices.all(func(x: Dictionary) -> bool: return not bool(x["loop"]))
		var rp: Array = r["position"]
		var pos := godot_to_gta(listener.global_position)
		if absf(float(rp[0])) + absf(float(rp[1])) > 0.01:
			pos = Vector3(float(rp[0]), float(rp[1]), float(rp[2]))
		else:
			var dist := lerpf(maxf(float(r["min_dist"]), MIN_SPAWN_DIST), maxf(float(r["max_dist"]), MIN_SPAWN_DIST), _rng.randf())
			var ang := _rng.randf() * TAU
			pos += Vector3(cos(ang) * dist, sin(ang) * dist, float(r["spawn_height"]))
		var made: Array = []
		var far := gta_to_godot([pos.x, pos.y, pos.z]).distance_to(listener.global_position)
		for v in voices:
			if bool(v.get("synth", false)) and not explicit:
				# a looping rule's dat10 synth layers read game variables we do not drive: rendered at their
				# defaults they play flat out (LSIA: +8..10 dB at 50-200 Hz over the game's whole bed with
				# them; the vehicles' tyre / road synths were dropped for the same reason in round 6)
				continue
			v["loop"] = true
			v["rand_start"] = true   # critic r13: every render opened on the same bed samples (block-aligned repeats, r 0.65-0.92)
			if explicit and far > 100.0:
				# the distance low-pass curve carried on past its last point (0.78 at 100 m), floored at
				# 0.5 (1.55 kHz): the game's jets 450-650 m out keep their 1.25 kHz whine and lose the top
				# (3.15 / 8 kHz 16 / 28 dB under it in the rows; INFERRED extension, FITTED floor)
				var y := maxf(1.0 - 0.22 * (far - 5.0) / 95.0, 0.5)
				v["lpf"] = minf(float(v.get("lpf", 24000.0)), pow(2.0, round(log(100.0 * pow(239.0, y)) / log(2.0) * 6.0) / 6.0))
			var pl := _play_at(v, gta_to_godot([pos.x, pos.y, pos.z]), maxf(float(r["max_dist"]), 1.0) * (4.0 if explicit else 1.0))
			if pl != null:
				_voices -= 1   # beds are counted apart from the one-shots' MAX_VOICES
				pl.unit_size = (BED_UNIT_M if explicit else ROLLOFF_REF_M) * float(v.get("rolloff", 1.0))
				if explicit:
					# far set pieces arrive diffuse (the rows: L-R +0.9 dB with the jets east of the car;
					# one point source gave 5 dB): the emitters' gentle pan (INFERRED as there)
					pl.panning_strength = EMITTER_PANNING
				made.append(pl)
		Twin.attach_all(made)
		_beds[rh] = made

## The sea (ambient.json "shore": ShoreLineOceanAudioSettings polylines + OCEAN_BEACH_SOUNDSET):
## within OCEAN_RANGE m of the nearest ocean shoreline, OCEAN_LEFT / OCEAN_RIGHT loop at the
## shore OCEAN_SPREAD m either side of its nearest point (at sea level), level from their own
## ParameterTransform curve over the distance to the shore (its input range is 0..175: read as
## metres, INFERRED); WAVE_BREAK_LEFT / _RIGHT break there in turn every OCEAN_WAVE_S
## (+- OCEAN_WAVE_VAR; INFERRED: the beds' own synth swells at 0.09 Hz = 11.1 s).
const OCEAN_RANGE := 175.0
const OCEAN_SPREAD := 25.0
const OCEAN_WAVE_S := 11.1
const OCEAN_WAVE_VAR := 3.0
## INFERRED: the sea's distance fall-off is its own curve (above); Godot's inverse-distance law only
## starts beyond this reference distance (m)
const OCEAN_UNIT := 60.0
## FITTED (round 12, Vespucci 14:00 / 23:00 rows, 195 m from the nearest ocean polyline): the game
## hears the sea there as a dull, swelling rumble 18-20 dB over our silence (20-3150 Hz, a drop above
## 3.15 kHz). The curve's input is read as distance x this (the polylines are the waterline; the
## game's distance is INFERRED to be shorter, e.g. to the beach), and the curve's second output
## (type 5) as the bed's low-pass on the categories' log scale (100 Hz .. 23.9 kHz)
const OCEAN_DIST_SCALE := 1.0
var _ocean: Dictionary = {}      # slot -> players
var _ocean_wave_t := 0.0
var _ocean_side := 0

## Freeway main thread (11-12): the scan below walked every segment of every ocean shoreline (120 polylines, 1,413
## segments on this install, each read out of nested Arrays) at every tick, wherever the listener was: the tick's
## `amb.ocean` part, 1.1-1.25 ms of each 2-3 ms tick on the headset's freeway. The polylines are now kept as packed
## points with their bounding boxes (built at the first ask); a polyline whose box is farther than the best distance
## found so far cannot hold a nearer segment and is left out (by a margin wider than the arithmetic's rounding), the
## others are scanned in the same order with the same arithmetic on the same 32-bit points: the same answer to the bit.
## QC_OLD_SHORE_SCAN=1: every segment, as before.
static var OLD_SHORE_SCAN := OS.get_environment("QC_OLD_SHORE_SCAN") == "1"
var _shore_pts: Array[PackedVector2Array] = []
var _shore_box := PackedFloat64Array()   ## min x, min y, max x, max y per polyline
var _shore_of: Variant = null            ## the Array the packed copy was made from
var shore_scanned := 0                   ## (tests, measurement) polylines scanned by the last ask

func _shore_pack(ocean: Array) -> void:
	_shore_of = ocean
	_shore_pts.clear()
	_shore_box.clear()
	for o in ocean:
		var pts: Array = o["points"]
		var pk := PackedVector2Array()
		var lo := Vector2(INF, INF)
		var hi := Vector2(-INF, -INF)
		for e in pts:
			var v := Vector2(float(e[0]), float(e[1]))
			pk.append(v)
			lo = lo.min(v)
			hi = hi.max(v)
		_shore_pts.append(pk)
		_shore_box.append_array(PackedFloat64Array([lo.x, lo.y, hi.x, hi.y]))

func nearest_shore(p: Vector3) -> Array:
	var ocean: Array = data.get("shore", {}).get("ocean", [])
	if OLD_SHORE_SCAN:
		return _nearest_shore_all(p, ocean)
	if not is_same(_shore_of, ocean):
		_shore_pack(ocean)
	var best := INF
	var bp := Vector2.ZERO
	var bt := Vector2.RIGHT
	var q := Vector2(p.x, p.y)
	shore_scanned = 0
	for oi in _shore_pts.size():
		if best < INF:
			var o4 := oi * 4
			var dx := maxf(maxf(_shore_box[o4] - q.x, q.x - _shore_box[o4 + 2]), 0.0)
			var dy := maxf(maxf(_shore_box[o4 + 1] - q.y, q.y - _shore_box[o4 + 3]), 0.0)
			# (the box's distance is a lower bound of every segment's; 0.1 % and 1 cm under it for the 32-bit rounding)
			if sqrt(dx * dx + dy * dy) * 0.999 - 0.01 > best:
				continue
		shore_scanned += 1
		var pk := _shore_pts[oi]
		for i in range(pk.size() - 1):
			var a := pk[i]
			var b := pk[i + 1]
			var ab := b - a
			var t := clampf((q - a).dot(ab) / maxf(ab.length_squared(), 0.0001), 0.0, 1.0)
			var c := a + ab * t
			var d := q.distance_to(c)
			if d < best:
				best = d
				bp = c
				bt = ab.normalized()
	return [best, bp, bt]

func _nearest_shore_all(p: Vector3, ocean: Array) -> Array:
	var best := INF
	var bp := Vector2.ZERO
	var bt := Vector2.RIGHT
	var q := Vector2(p.x, p.y)
	for o in ocean:
		var pts: Array = o["points"]
		for i in range(pts.size() - 1):
			var a := Vector2(float(pts[i][0]), float(pts[i][1]))
			var b := Vector2(float(pts[i + 1][0]), float(pts[i + 1][1]))
			var ab := b - a
			var t := clampf((q - a).dot(ab) / maxf(ab.length_squared(), 0.0001), 0.0, 1.0)
			var c := a + ab * t
			var d := q.distance_to(c)
			if d < best:
				best = d
				bp = c
				bt = ab.normalized()
	return [best, bp, bt]

func _update_ocean(p: Vector3) -> void:
	var sh: Dictionary = data.get("shore", {})
	if sh.is_empty():
		return
	var ns := nearest_shore(p)
	var dist: float = ns[0] * OCEAN_DIST_SCALE
	var slots := ["ocean_left", "ocean_right"]
	if dist > OCEAN_RANGE:
		for k in _ocean.keys():
			for pl in _ocean[k]:
				if is_instance_valid(pl):
					pl.queue_free()
					_voices -= 1
		_ocean.clear()
		return
	var c: Vector2 = ns[1]
	var t: Vector2 = ns[2]
	for i in slots.size():
		var h := str(sh["sounds"].get(slots[i], ""))
		if h.is_empty():
			continue
		var at2 := c + t * OCEAN_SPREAD * (-1.0 if i == 0 else 1.0)
		var at := gta_to_godot([at2.x, at2.y, 0.0])
		if not _ocean.has(slots[i]):
			var vv: Variant = _voices_when_ready("ocean|" + h, func() -> Array: return Graph.resolve(data["sounds"], h, _rng, 0, 0.0, 0.0, 0.0, true))
			if vv == null:
				continue
			var ps: Array = []
			for v in vv:
				v["loop"] = true
				var pl := _play_at(v, at, OCEAN_RANGE * 2.0)
				if pl != null:
					pl.unit_size = OCEAN_UNIT
					pl.set_meta("lpf0", float(v.get("lpf", 24000.0)))
					pl.set_meta("hpf0", float(v.get("hpf", 0.0)))
					ps.append(pl)
			Twin.attach_all(ps)
			_ocean[slots[i]] = ps
		var g := Weather.transform_gain(data["sounds"], h, dist)
		var lp := Weather.transform_gain(data["sounds"], h, dist, 5)
		var lp_hz := 24000.0
		if lp >= 0.0:
			lp_hz = 100.0 * pow(239.0, clampf(lp, 0.0, 1.0))
			lp_hz = pow(2.0, round(log(lp_hz) / log(2.0) * 6.0) / 6.0)   # 1/6-octave steps share a bus
		for pl in _ocean[slots[i]]:
			if is_instance_valid(pl):
				if lp >= 0.0:
					var bus_name := AudioBuses.filtered("SFX", minf(float(pl.get_meta("lpf0", 24000.0)), lp_hz), float(pl.get_meta("hpf0", 0.0)))
					if pl.bus != bus_name:
						pl.bus = bus_name
				pl.global_position = at
				pl.set_meta("gain_db", linear_to_db(maxf(g, 0.0001)))
				Twin.apply(pl)
	_ocean_wave_t -= TICK
	if _ocean_wave_t <= 0.0:
		_ocean_wave_t = OCEAN_WAVE_S + _rng.randf_range(-OCEAN_WAVE_VAR, OCEAN_WAVE_VAR)
		_ocean_side = 1 - _ocean_side
		var hb := str(sh["sounds"].get("wave_break_left" if _ocean_side == 0 else "wave_break_right", ""))
		# frontload round: the wave's files read on a worker first (_voices_when_ready); Graph.resolve + Bank.stream
		# here read them on the main thread (the headset's amb.ocean / amb.stream frames of 24-27 ms). A wave whose
		# files are still loading breaks at the next WAVE tick instead (INFERRED: the game's wave timing is code).
		var wv: Variant = null
		if not hb.is_empty() and _voices < MAX_VOICES and not FrameProbe.frontload:
			wv = Graph.resolve(data["sounds"], hb, _rng)   # (QC_FRONTLOAD=0: as before)
		elif not hb.is_empty() and _voices < MAX_VOICES:
			wv = _voices_when_ready("wave|" + hb, func() -> Array: return Graph.resolve(data["sounds"], hb, _rng))
			if wv == null:
				_ocean_wave_t = TICK   # try again at the next tick, same side
				_ocean_side = 1 - _ocean_side
		if wv != null:
			var gb := Weather.transform_gain(data["sounds"], hb, dist)
			var at2 := c + t * OCEAN_SPREAD * (-1.0 if _ocean_side == 0 else 1.0)
			for v in wv:
				v["volume_db"] = float(v["volume_db"]) + linear_to_db(maxf(gb, 0.0001))
				var pb := _play_at(v, gta_to_godot([at2.x, at2.y, 0.0]), OCEAN_RANGE * 2.0)
				if pb != null:
					pb.unit_size = OCEAN_UNIT

## AmbientZone num_rules_to_play: the zone plays only that many of its rules at a time, picked by
## the rules' weights (without replacement); the pick is renewed every RULE_PICK_S (INFERRED: the
## game's re-pick timing is code). 0 = every rule.
const RULE_PICK_S := 120.0
var _picks: Dictionary = {}       # zone hash -> {rules: Array, until: float}
var _rule_live: Dictionary = {}   # rule hash -> instances alive

func _zone_rules(z: Dictionary) -> Array:
	# the pick is made among the rules that may play now (their minutes of the day)
	var all: Array = []
	var fixed: Array = []   # explicit-spawn rules: always eligible (round 13, see _update_beds)
	for rh in z["rules"]:
		var r: Dictionary = data["rules"].get(rh, {})
		if not r.is_empty() and in_minutes(r["minutes"], minute_of_day):
			if int(r.get("explicit_spawn", 0)) == 1:
				fixed.append(rh)
			else:
				all.append(rh)
	var n := int(z.get("num_rules_to_play", 0))
	if n <= 0 or n >= all.size():
		return fixed + all
	var pk: Dictionary = _picks.get(z["hash"], {})
	if not pk.is_empty() and _now < float(pk["until"]) and (pk["rules"] as Array).all(func(x) -> bool: return x in all):
		return fixed + pk["rules"]
	var pool := all.duplicate()
	var chosen: Array = []
	while chosen.size() < n and not pool.is_empty():
		var tot := 0.0
		for rh in pool:
			tot += maxf(float(data["rules"].get(rh, {}).get("weight", 1.0)), 0.0001)
		var x := _rng.randf() * tot
		for i in pool.size():
			x -= maxf(float(data["rules"].get(pool[i], {}).get("weight", 1.0)), 0.0001)
			if x <= 0.0 or i == pool.size() - 1:
				chosen.append(pool[i])
				pool.remove_at(i)
				break
	_picks[z["hash"]] = {"rules": chosen, "until": _now + RULE_PICK_S}
	return fixed + chosen

## DirectionalAmbience: the zones' continuous beds. Each has up to four looping sounds, one per
## compass direction (north, east, south, west, in that order), played DIR_DIST m from the
## listener in that world direction, so the bed turns with the head; a single sound plays at the
## listener. Level: the zone's directional volume (linear) x the ambience's instance volume scale,
## the loudest active zone's when several carry the same ambience.
const DIR_DIST := 12.0
const DIRS := [Vector3(0, 1, 0), Vector3(1, 0, 0), Vector3(0, -1, 0), Vector3(-1, 0, 0)]   # GTA x east, y north
var _dir_players: Dictionary = {}   # "dir|i" -> {players: Array, gain: float, offset: Vector3}

func _update_directional() -> void:
	var want := {}
	var dirs: Dictionary = data.get("directional", {})
	for z in _active_zones:
		for pair in z.get("dir_ambiences", []):
			var d: Dictionary = dirs.get(pair[0], {})
			if d.is_empty():
				continue
			var snds: Array = d["sounds"]
			var nz := 0
			for h in snds:
				if h != "00000000":
					nz += 1
			for i in snds.size():
				if snds[i] == "00000000":
					continue
				var key := "%s|%d" % [pair[0], i]
				var g := float(pair[1]) * float(d.get("volume_scale", 1.0))
				var off: Vector3 = DIRS[i] * DIR_DIST   # each sound from its compass direction (a lone one: north)
				if g > float(want.get(key, [0.0])[0]):
					want[key] = [g, snds[i], off]
	for key in want:
		if not _dir_players.has(key):
			var sh: String = want[key][1]
			var vv: Variant = _voices_when_ready("dir|" + key, func() -> Array: return Graph.resolve(data["sounds"], sh, _rng, 0, 0.0, 0.0, 0.0, true))
			if vv == null:
				continue
			var ps: Array = []
			for v in vv:
				v["loop"] = true
				var pl := _play_at(v, listener.global_position, 1000.0)
				if pl != null:
					ps.append(pl)
			Twin.attach_all(ps)
			_dir_players[key] = {"players": ps}
		var e: Dictionary = _dir_players[key]
		e["gain"] = want[key][0]
		e["offset"] = want[key][2]
		for pl in e["players"]:
			if is_instance_valid(pl):
				pl.set_meta("gain_db", linear_to_db(maxf(float(e["gain"]), 0.0001)))
				Twin.apply(pl)
	for key in _dir_players.keys():
		if not want.has(key):
			for pl in _dir_players[key]["players"]:
				if is_instance_valid(pl):
					pl.queue_free()
					_voices -= 1
			_dir_players.erase(key)

func _physics_process(_d: float) -> void:
	var t0 := Time.get_ticks_usec()
	_physics_process_body(_d)
	FrameProbe.add("ambient_zones.physics", Time.get_ticks_usec() - t0)

func _physics_process_body(_d: float) -> void:
	# the directional beds stay at their compass offsets around the moving listener
	if listener == null:
		return
	for e in _dir_players.values():
		var off: Vector3 = e.get("offset", Vector3.ZERO)
		for pl in e["players"]:
			if is_instance_valid(pl):
				pl.global_position = listener.global_position + gta_to_godot([off.x, off.y, off.z])

## Perf round 2: a sound's voices are resolved once and their files read on workers (Bank.prefetch) before any
## of them plays: Bank.stream / source_bytes read and decoded them on the main thread (the ambience's spikes
## of 26-123 ms on the desktop proxy). null while the files load (the same resolution is returned later).
var _resolved: Dictionary = {}

func _voices_when_ready(key: String, resolve: Callable) -> Variant:
	var vs: Variant = _resolved.get(key)
	if vs == null:
		var tr := Time.get_ticks_usec()
		vs = resolve.call()
		_resolved[key] = vs
		FrameProbe.add("amb.resolve", Time.get_ticks_usec() - tr)
	var ready := true
	for v in vs:
		var f: String = str(v.get("file", ""))
		if not Bank.is_ready(f):
			Bank.prefetch(f)
			ready = false
	if not ready:
		return null
	_resolved.erase(key)
	return vs

## `wait`: the running game (false while the voices' files are still loading: the caller tries again).
func _fire(r: Dictionary, listener_gta: Vector3, rh: String = "", wait := false) -> bool:
	if _voices >= MAX_VOICES:
		return true
	# the rule's category is the sounds' category unless they set their own
	var resolve := func() -> Array: return Graph.resolve(data["sounds"], r["sound"], _rng, 0, 0.0, 0.0, 0.0, false, str(r.get("category", "0")).hex_to_int())
	var vv: Variant = _voices_when_ready("fire|" + rh, resolve) if wait and not rh.is_empty() else resolve.call()
	if vv == null:
		return false
	var voices: Array = vv
	if voices.is_empty():
		return true
	if not Graph.OLD_LOOPS:
		# (12-24) a rule whose sound picks between loops and one-shots (36 of the game's) was judged by one roll
		# (_is_bed): rolled as a one-shot, each loop it fired later stayed for ever, until MAX_VOICES of them silenced
		# every other one-shot (the long play: 12 of 12 after 9 min). A loop makes the rule a bed from here on: one
		# instance, gone with its zone; one under an envelope lives as long as that. QC_OLD_ONE_SHOT_LOOPS=1: as before
		for v in voices:
			if not Voice.end_loop(v):
				if not rh.is_empty():
					_bed_kind[rh] = true
				return true
	var pos := listener_gta
	var rp: Array = r["position"]
	if absf(float(rp[0])) + absf(float(rp[1])) > 0.01:
		pos = Vector3(float(rp[0]), float(rp[1]), float(rp[2]))
	else:
		# INFERRED: at least MIN_SPAWN_DIST m out (a source on the listener is heard dead centre, mono)
		var lo := maxf(float(r["min_dist"]), MIN_SPAWN_DIST)
		var dist := lerpf(lo, maxf(float(r["max_dist"]), lo), _rng.randf())
		var ang := _rng.randf() * TAU
		pos += Vector3(cos(ang) * dist, sin(ang) * dist, float(r["spawn_height"]))
	var longest := 0.0
	var made: Array = []
	for v in voices:
		var pl := _play_at(v, gta_to_godot([pos.x, pos.y, pos.z]), float(r["max_dist"]))
		if pl != null:
			# the sound's own rolloff: reference ROLLOFF_REF_M x volume_curve_scale / 100 (the law fitted on
			# the world radios in round 7; INFERRED for every positioned ambience voice). Godot's default
			# 10 m reference left the Sandy crickets +15..20 dB over the game's 4-12 kHz.
			pl.unit_size = ROLLOFF_REF_M * float(v.get("rolloff", 1.0))
			made.append(pl)
			if bool(v["loop"]) and v.has("life_s"):
				pl.tree_exiting.connect(func() -> void: _voices -= 1)
				Voice.time_loop(pl, v)
		var inf: Dictionary = Bank.info(v["file"])
		longest = maxf(longest, float(inf.get("samples", 0)) / maxf(float(inf.get("rate", 48000)), 1.0) + float(v.get("delay_s", 0.0)))
	Twin.attach_all(made)
	if not rh.is_empty() and not voices[0]["loop"] and is_inside_tree():
		_rule_live[rh] = int(_rule_live.get(rh, 0)) + 1
		get_tree().create_timer(maxf(longest, 0.1)).timeout.connect(func() -> void:
			_rule_live[rh] = maxi(int(_rule_live.get(rh, 1)) - 1, 0))
	return true

## The game's distance low-pass (every dat22 category names the same LinearCurve, 0x68baa914:
## 1.0 at 5 m -> 0.78 at 100 m). The curve's output is read as a log-frequency position between
## 100 Hz (0) and the categories' open cutoff 23.9 kHz (1): 1.0 -> 23.9 kHz, 0.78 -> 7.2 kHz
## (INFERRED mapping). Applied when a voice starts, from its distance to the listener; 1/6-octave
## steps share a bus.
static func lpf_at_distance(d: float) -> float:
	var y := lerpf(1.0, 0.78, clampf((d - 5.0) / 95.0, 0.0, 1.0))
	var hz := 100.0 * pow(239.0, y)
	return pow(2.0, round(log(hz) / log(2.0) * 6.0) / 6.0)

func distance_lpf(at: Vector3) -> float:
	return lpf_at_distance(at.distance_to(listener.global_position)) if listener != null else 24000.0

## The dat54 header reverb sends (small / medium / large environment reverb, 0..100; until round 12
## they were dropped, every ambience one-shot played dry): the voice's filtered bus goes through one
## of a few shared reverb buses under SFX - the largest send picks the room (size 0.3 / 0.55 / 0.85),
## the send level the wet (x REVERB_WET, quarter steps). INFERRED: the game's reverb is its listener's
## environment; this is a fixed outdoor stand-in per send size.
const REVERB_WET := 0.5
const REVERB_SIZES := [0.3, 0.55, 0.85]

static func voice_bus(v: Dictionary, lpf: float) -> String:
	var base := AudioBuses.bus("SFX")
	var rv: Vector3 = v.get("reverb", Vector3.ZERO)
	var k := 2 if rv.z > 0.0 else (1 if rv.y > 0.0 else (0 if rv.x > 0.0 else -1))
	if k >= 0:
		var send := maxf(rv.x, maxf(rv.y, rv.z))
		var wet := snappedf(clampf(send, 0.0, 1.0) * REVERB_WET, 0.125)
		if wet > 0.0:
			base = AudioBuses.room(base, wet, REVERB_SIZES[k])
	return AudioBuses.filtered(base, lpf, float(v.get("hpf", 0.0)))

func _play_at(v: Dictionary, at: Vector3, max_dist: float) -> AudioStreamPlayer3D:
	if OS.has_environment("QC_DBG_AMB"):
		print("amb voice %s vol %.1f lpf %.0f hpf %.0f loop %s d %.1f" % [v["file"], float(v["volume_db"]), float(v.get("lpf", 24000.0)),
			float(v.get("hpf", 0.0)), str(v["loop"]), at.distance_to(listener.global_position) if listener != null else -1.0])
	if Bank.is_source(v["file"]):
		return _play_source_at(v, at, max_dist)
	var tsr := Time.get_ticks_usec()
	var s := Bank.stream(v["file"])
	FrameProbe.add("amb.stream", Time.get_ticks_usec() - tsr)
	if s == null:
		return null  # missing from the pack
	FrameProbe.at("amb.dup " + str(v["file"]))
	if v["loop"]:
		s = s.duplicate()  # the bank's stream is shared; looping is per voice
		if s is AudioStreamOggVorbis:
			(s as AudioStreamOggVorbis).loop = true
		elif s is AudioStreamWAV:
			var w := s as AudioStreamWAV
			w.loop_mode = AudioStreamWAV.LOOP_FORWARD
			w.loop_begin = 0
			w.loop_end = int(Bank.info(v["file"]).get("samples", 0))
	FrameProbe.at("amb.player")
	var p := AudioBuses.setup_3d(AudioStreamPlayer3D.new())
	p.stream = s
	FrameProbe.at("amb.bus")
	p.bus = voice_bus(v, minf(float(v.get("lpf", 24000.0)), distance_lpf(at)))
	FrameProbe.at("amb.add")
	p.max_db = 0.0
	p.volume_db = float(v["volume_db"]) + Bank.headroom_db(v["file"])
	p.set_meta("base_db", p.volume_db)
	p.pitch_scale = float(v["pitch_scale"])
	p.max_distance = maxf(max_dist, 1.0) * 1.5
	add_child(p)
	FrameProbe.at("amb.pos")
	p.global_position = at
	_voices += 1
	if not v["loop"]:
		var wp: WeakRef = weakref(p)   # (a WeakRef, not the node: a lambda whose captured node was freed logs "Lambda capture at index 0 was freed" when it runs; 10-20 headset log)
		p.finished.connect(func() -> void:
			_voices -= 1
			var q = wp.get_ref()
			if q != null:
				q.queue_free())
	FrameProbe.at("amb.play %s loop %s" % [str(v["file"]), str(v["loop"])])
	p.play(_rng.randf() * maxf(s.get_length() - 0.1, 0.0) if bool(v.get("rand_start", false)) and v["loop"] else 0.0)
	FrameProbe.at("amb.twin")
	if v["loop"]:
		Voice.twin_meta(p, v)
	FrameProbe.at("amb.played")
	return p

## Perf round 2: the zones and emitters near the listener from a GRID_M grid (built once): every zone's
## activation shape and every emitter tested at each TICK was 3.5-4 ms of main thread on the desktop proxy.
## Things wider than GRID_SPAN_MAX cells are tested always.
const GRID_M := 250.0
const GRID_SPAN_MAX := 64
var _grids := {}               ## "zones" / "emitters" -> {Vector2i: [items], "all": [items]}
var _emitter_by_hash := {}

func _near(p: Vector3, kind: String) -> Array:
	if not _grids.has(kind):
		_grids[kind] = _build_grid(kind)
	var g: Dictionary = _grids[kind]
	var out: Array = (g["all"] as Array).duplicate()
	var k := Vector2i(floori(p.x / GRID_M), floori(p.y / GRID_M))
	out.append_array(g.get(k, []))
	return out

func _build_grid(kind: String) -> Dictionary:
	var g := {"all": []}
	for it in data.get(kind, []):
		var cx := 0.0
		var cy := 0.0
		var r := 0.0
		if kind == "zones":
			var a: Dictionary = it["act"]
			var c: Array = a["centre"]
			var sz: Array = a["size"]
			var sc: Array = a["scale"]
			cx = float(c[0])
			cy = float(c[1])
			var sx := float(sz[0]) * (float(sc[0]) if float(sc[0]) != 0.0 else 1.0)
			if it["shape"] == "sphere":
				r = sx
			else:
				var sy := float(sz[1]) * (float(sc[1]) if float(sc[1]) != 0.0 else 1.0)
				r = 0.5 * sqrt(sx * sx + sy * sy)
		else:
			var c2: Array = it["position"]
			cx = float(c2[0])
			cy = float(c2[1])
			r = float(it["max_dist"])
			_emitter_by_hash[it["hash"]] = it
		var x0 := floori((cx - r) / GRID_M)
		var x1 := floori((cx + r) / GRID_M)
		var y0 := floori((cy - r) / GRID_M)
		var y1 := floori((cy + r) / GRID_M)
		if (x1 - x0 + 1) * (y1 - y0 + 1) > GRID_SPAN_MAX:
			(g["all"] as Array).append(it)
			continue
		for gx in range(x0, x1 + 1):
			for gy in range(y0, y1 + 1):
				var k := Vector2i(gx, gy)
				if not g.has(k):
					g[k] = []
				(g[k] as Array).append(it)
	return g

func _update_emitters(p: Vector3) -> void:
	var cand: Array = _near(p, "emitters")
	for h in _emitters:
		var e0: Variant = _emitter_by_hash.get(h)
		if e0 != null and not cand.has(e0):
			cand.append(e0)   # a started emitter is always checked (it stops when out of range)
	for e in cand:
		var c: Array = e["position"]
		var d := p.distance_to(Vector3(float(c[0]), float(c[1]), float(c[2])))
		var h: String = e["hash"]
		var want := d <= float(e["max_dist"]) and in_minutes(e["minutes"], minute_of_day) and emitter_on(e)
		if want and not _emitters.has(h):
			var started: Variant = _start_emitter(e)
			if started is bool:
				continue   # its files are loading (perf round 2): started at a later tick
			_emitters[h] = started
		elif not want and _emitters.has(h):
			_stop_emitter(h)

## Phantom sounds round: an emitter's every voice stops with it. Until now only its first player was freed: a stereo
## pair's or a twin loop's other voice kept playing at the emitter and another was added each time the listener came
## back in range (doubled loops), and its players stayed counted in _voices, which crept up to MAX_VOICES and then
## blocked every ambience one-shot for the rest of the session.
func _stop_emitter(h: String) -> void:
	var n: Variant = _emitters.get(h)
	_emitters.erase(h)
	if n is Array:
		for pl in n:
			if is_instance_valid(pl):
				pl.queue_free()
				_voices -= 1
	elif is_instance_valid(n) and n is Node:
		(n as Node).queue_free()

## Diagnostics (GtaAudio's periodic device-log line): what plays now.
func voice_report() -> Dictionary:
	var em := 0
	var radios := 0
	for v in _emitters.values():
		if v is Array:
			em += (v as Array).size()
		elif v is Node:
			radios += 1
	var beds := 0
	for v in _beds.values():
		beds += (v as Array).size()
	var dirs := 0
	for v in _dir_players.values():
		dirs += (v["players"] as Array).size()
	var oc := 0
	for v in _ocean.values():
		oc += (v as Array).size()
	return {"one_shots": _voices - em - dirs - oc, "beds": beds, "emitters": em, "emitter_radios": radios,
		"dir": dirs, "ocean": oc, "zones": _active_zones.size()}

## The nearest playing emitters: [[hash, metres, kind]] (kind: "radio" / "loop").
func top_emitters(n: int = 3) -> Array:
	var out: Array = []
	if listener == null:
		return out
	var p := godot_to_gta(listener.global_position)
	for h in _emitters:
		var e: Variant = _emitter_by_hash.get(h)
		if e == null:
			continue
		var c: Array = e["position"]
		out.append([h, p.distance_to(Vector3(float(c[0]), float(c[1]), float(c[2]))), "radio" if _emitters[h] is Node else "loop"])
	out.sort_custom(func(a: Array, b: Array) -> bool: return a[1] < b[1])
	return out.slice(0, n)

## radio.json (the world radios' stations), parsed once on a worker: on the main thread at each radio
## emitter's start it was part of the ambience's 40-45 ms spikes (perf round 2)
var _radio_man: Variant = null
var _radio_task := -1

func _radio_manifest() -> Variant:
	if _radio_man != null:
		return _radio_man
	if _radio_task < 0:
		_radio_task = LoaderWatch.add_task(func() -> void: _radio_man = Radio.load_manifest(), false, "radio manifest")
		return null
	if not WorkerThreadPool.is_task_completed(_radio_task):
		return null
	FrameProbe.wait_task(_radio_task, "ambient_zones")
	return _radio_man

func _start_emitter(e: Dictionary) -> Variant:
	var at := gta_to_godot(e["position"])
	if e["radio_station"] != "00000000":
		var mv: Variant = _radio_manifest()
		if mv == null:
			return false   # radio.json is parsed on a worker (perf round 2): started at a later tick
		var man: Dictionary = mv
		for st in man.get("stations", []):
			if "%08x" % Bank.joaat(st["key"]) == e["radio_station"]:
				var holder := Node3D.new()
				add_child(holder)
				holder.global_position = at
				var r := Radio.new()
				r.emitter = holder
				# a world radio: the radio category chain (as the frontend radio, capture 2026-10-13) + the emitter volume
				r.volume_db = Bank.radio_db(false) + float(e["volume_mb"]) / 100.0
				# FITTED (capture 2026-10-13, Grove 14:00 / 23:00: a +20 dB house radio 25.8 m away, rolloff
				# 200, was the bed's loudest source, 12.8 dB over the game with Godot's 10 m reference):
				# reference distance 1.15 m x rolloff / 100
				r.emitter_unit_size = 1.15 * maxf(float(e.get("rolloff", 100)), 1.0) / 100.0
				# the emitter's own low / high-pass (StaticEmitter lpf / hpf, Hz: a radio behind walls)
				r.bus = AudioBuses.filtered("Music", float(e.get("lpf", 23900)), float(e.get("hpf", 0)))
				# FITTED (Grove 14:00 / 23:00, round 11): one point source at 25.8 m made the row
				# L/R +3.0 dB and correlation 0.97 against the game's +0.6 dB / 0.50 - a radio heard
				# through walls and yards arrives diffuse: a room on its bus and a gentle pan
				r.bus = AudioBuses.room(r.bus, EMITTER_ROOM_WET, EMITTER_ROOM_SIZE)
				r.emitter_panning = EMITTER_PANNING
				# stability round 7: armed only once a segment's file is in (Bank.prefetch on a worker), as the
				# other world radios (gta_audio.gd): armed at once, its song was read and parsed on the main thread
				# at the emitter's start (the desktop soak's 250-770 ms ambient_zones / amb.emitters frames)
				r.lazy_arm = true
				var tr := Time.get_ticks_usec()
				holder.add_child(r)
				r.setup(man, st["key"])
				r.start(Time.get_ticks_msec())
				FrameProbe.add("amb.radio", Time.get_ticks_usec() - tr)
				return holder
		return null
	var vv: Variant = _voices_when_ready("em|" + str(e["hash"]), func() -> Array: return Graph.resolve(data["sounds"], e["sound"], _rng))
	if vv == null:
		return false
	var voices: Array = vv
	var made: Array = []
	for v in voices:
		v["loop"] = true
		v["volume_db"] = float(v["volume_db"]) + float(e["volume_mb"]) / 100.0
		v["lpf"] = minf(float(v.get("lpf", 24000.0)), float(e.get("lpf", 23900)))
		v["hpf"] = maxf(float(v.get("hpf", 0.0)), float(e.get("hpf", 0)))
		var pl := _play_at(v, at, float(e["max_dist"]))
		if pl != null:
			pl.unit_size = ROLLOFF_REF_M * maxf(float(e.get("rolloff", 100)), 1.0) / 100.0
			made.append(pl)
	Twin.attach_all(made)
	return made   # (every voice: _stop_emitter frees them all)


## The game's own ADPCM (decoded on a worker thread), positioned like any voice.
func _play_source_at(v: Dictionary, at: Vector3, max_dist: float) -> AudioStreamPlayer3D:
	var p := AudioBuses.setup_3d(AudioStreamPlayer3D.new())
	p.bus = voice_bus(v, minf(float(v.get("lpf", 24000.0)), distance_lpf(at)))
	p.max_db = 0.0
	p.volume_db = float(v["volume_db"]) + Bank.headroom_db(v["file"])
	p.set_meta("base_db", p.volume_db)
	p.pitch_scale = float(v["pitch_scale"])
	p.max_distance = maxf(max_dist, 1.0) * 1.5
	add_child(p)
	p.global_position = at
	var voice: Node = Bank.source_voice(v["file"], p)
	if voice == null:
		p.queue_free()
		return null
	_voices += 1
	var looping: bool = v["loop"]
	voice.set("looping", looping)
	var wp: WeakRef = weakref(p)   # (a WeakRef, not the node: a lambda whose captured node was freed logs "Lambda capture at index 0 was freed" when it runs; 10-20 headset log)
	voice.finished.connect(func() -> void:
		_voices -= 1
		var q = wp.get_ref()
		if q != null:
			q.queue_free())
	var off := 0.0
	if bool(v.get("rand_start", false)) and looping:
		var inf: Dictionary = Bank.info(v["file"])
		off = _rng.randf() * float(inf.get("samples", 0)) / maxf(float(inf.get("rate", 48000)), 1.0)
	voice.play(off, float(v.get("delay_s", 0.0)))
	if looping:
		Voice.twin_meta(p, v, voice)
	return p