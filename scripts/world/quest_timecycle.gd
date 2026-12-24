extends RefCounted
## The game's timecycle for every weather type (converter/environment.py ->
## res://gamedata/env/environment.json): 13 keyframes per variable, one per
## time.xml <sample>: 00 05 06 07 10 12 16 17 18 19 20 21 22 h, each held for
## its `duration` (4 h for the 00 h key) and then blended linearly into the
## next; the 22 h key blends into the 00 h key at 24 h (CodeWalker's
## Timecycle.SetTime). Plus the weather types, the weather cycle,
## visualsettings.dat, lightning and particle settings.
## environment.json files written before round 4 label the same 13 keys
## 00 .. 13 .. 24 h (wrong): their hours are replaced by the time.xml layout.
## A "frame" is a Dictionary variable -> value, the input of
## gta_environment.apply_values().

const ENV_JSON := "res://gamedata/env/environment.json"

var doc: Dictionary = {}
var hours: PackedFloat32Array
var durations: PackedFloat32Array
## time.xml's sample layout (hours, durations): used when environment.json has
## no "sample_durations" (written before round 4)
const TIME_XML_HOURS := [0.0, 5.0, 6.0, 7.0, 10.0, 12.0, 16.0, 17.0, 18.0, 19.0, 20.0, 21.0, 22.0]
const TIME_XML_DURATIONS := [4.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0]
var var_names: PackedStringArray
## weather name -> Array of PackedFloat32Array (one per variable)
var keys: Dictionary = {}
## the URBAN region's keys (round 6), same layout; empty when the json has none
var keys_urban: Dictionary = {}
## 0..1: how much of the URBAN region applies (set by the environment from
## the camera position and environment.json "urban_zones")
var urban := 0.0
var urban_zones: Array = []
## Round 6b: the sky keeps the GLOBAL keys inside the URBAN region. The URBAN
## sky (sky_hdr 18 against 32 at 12:00 CLEAR) made Legion's 14:00 sky 40-50
## levels darker than the game's, which is as bright there as anywhere
## (bar/reference legion_square vs the other 7 main poses). Test hook:
## QC_URBAN_SKY=1 blends the sky too.
const URBAN_GLOBAL_PREFIX := "sky_"
var _urban_global: Array[bool] = []
## step 2 round 13: weathers whose sky does take the URBAN keys. SNOW / BLIZZARD's URBAN sky (sky_hdr 3.25,
## cloud HDR 3 at 12:00 against GLOBAL's 32 / 18) is the reference session's dark grey deck: the Legion
## blizzard 12:00 frame (sky 136,132,128) matches the URBAN keys, the GLOBAL ones drew a white sheet (232)
var urban_sky_weathers: Array = ["SNOW", "BLIZZARD"]
## weather name -> its weather.xml entry (params, particle setting names)
var types: Dictionary = {}

func load_file(path := ENV_JSON) -> bool:
	# test hook: QC_ENV_JSON=<res path> loads another environment.json (e.g.
	# the URBAN-region variant of round 6), desktop only
	if OS.has_environment("QC_ENV_JSON") and not OS.has_feature("template"):
		path = OS.get_environment("QC_ENV_JSON")
	if not FileAccess.file_exists(path):
		push_warning("quest_timecycle: %s missing (run converter/environment.py)" % path)
		return false
	var d = JSON.parse_string(FileAccess.get_file_as_string(path))
	if not d is Dictionary:
		push_error("quest_timecycle: cannot parse " + path)
		return false
	return load_doc(d)

func load_doc(d: Dictionary) -> bool:
	doc = d
	if d.has("sample_durations"):
		hours = PackedFloat32Array(d["sample_hours"])
		durations = PackedFloat32Array(d["sample_durations"])
	else:
		hours = PackedFloat32Array(TIME_XML_HOURS)
		durations = PackedFloat32Array(TIME_XML_DURATIONS)
	var_names = PackedStringArray(d["vars"])
	_urban_global.clear()
	var urban_sky := OS.get_environment("QC_URBAN_SKY") == "1" and not OS.has_feature("template")
	for n in var_names:
		_urban_global.append(not urban_sky and n.begins_with(URBAN_GLOBAL_PREFIX))
	keys.clear()
	keys_urban.clear()
	for w in d["timecycle"]:
		var rows: Array = []
		for r in d["timecycle"][w]["keys"]:
			rows.append(PackedFloat32Array(r))
		keys[w] = rows
		if d["timecycle"][w].has("keys_urban"):
			var ur: Array = []
			for r in d["timecycle"][w]["keys_urban"]:
				ur.append(PackedFloat32Array(r))
			keys_urban[w] = ur
	urban_zones = d.get("urban_zones", [])
	types.clear()
	for t in d.get("weather_types", []):
		types[t["name"]] = t
	return true

func has_weather(w: String) -> bool:
	return keys.has(w)

func weathers() -> Array:
	return keys.keys()

## (key, next key, blend) at `hour` (time.xml rule, see the top).
static func segment(hour: float, hrs: PackedFloat32Array, dur: PackedFloat32Array) -> Vector3:
	var h := fposmod(hour, 24.0)
	var n := hrs.size()
	for i in n:
		var last := i == n - 1
		var nh: float = hrs[0] + 24.0 if last else hrs[i + 1]
		if (h >= hrs[i] and h < nh) or last:
			if last and h < hrs[i]:
				h += 24.0
			var d: float = dur[i] if i < dur.size() else 0.0
			var rng := (nh - hrs[i]) - d
			var t := (h - (hrs[i] + d)) / rng if rng > 1e-6 else 1.0
			return Vector3(i, 0 if last else i + 1, clampf(t, 0.0, 1.0))
	return Vector3.ZERO

## Value of one variable's keyframes at `hour` (0..24, wraps).
static func sample_keys(k: PackedFloat32Array, hrs: PackedFloat32Array, hour: float, dur := PackedFloat32Array()) -> float:
	if k.size() == 0:
		return 0.0
	if k.size() != hrs.size():
		return k[0]
	var s := segment(hour, hrs, dur)
	return k[int(s.x)] * (1.0 - s.z) + k[int(s.y)] * s.z

## Every variable of weather `w` at `hour`.
func sample(w: String, hour: float) -> Dictionary:
	var rows: Array = keys.get(w, keys.get("CLEAR", []))
	# the keyframe hours are shared: find the segment once
	var s := segment(hour, hours, durations)
	var a := int(s.x)
	var b := int(s.y)
	var t := s.z
	var out := {}
	var urows: Array = keys_urban.get(w, []) if urban > 0.0 else []
	var usky := urban_sky_weathers.has(w)
	for i in var_names.size():
		var k: PackedFloat32Array = rows[i]
		var val: float = k[a] * (1.0 - t) + k[b] * t if k.size() > maxi(a, b) else (k[0] if k.size() > 0 else 0.0)
		if i < urows.size() and (usky or not (_urban_global[i] if i < _urban_global.size() else false)):
			var ku: PackedFloat32Array = urows[i]
			if ku.size() > maxi(a, b):
				val = lerpf(val, ku[a] * (1.0 - t) + ku[b] * t, urban)
		out[var_names[i]] = val
	return out

## Urban weight at a GTA (x, y): 1 inside an urban popzone box, fading to 0
## over `fade` metres outside it.
func urban_weight(gx: float, gy: float, fade := 60.0) -> float:
	var best := 0.0
	for z in urban_zones:
		var dx := maxf(maxf(float(z[0]) - gx, gx - float(z[2])), 0.0)
		var dy := maxf(maxf(float(z[1]) - gy, gy - float(z[3])), 0.0)
		best = maxf(best, 1.0 - clampf(sqrt(dx * dx + dy * dy) / fade, 0.0, 1.0))
	return best

## time.xml sun / moon orbit settings (defaults: the values documented in
## FORMATS.md, used when environment.json predates round 4).
func sun_info(key: String, def: float) -> float:
	return float(doc.get("time", {}).get("sun", {}).get(key, def))

func moon_info(key: String, def: float) -> float:
	return float(doc.get("time", {}).get("moon", {}).get(key, def))

## Weather transition: frame of `a` blended into `b` by f (0..1).
## Perf round 72 on High (6): a transition's two weathers are sampled in one pass (one segment lookup, one Dictionary,
## each value lerped as it is made) instead of two samples and a third pass over the first; every value is the same
## arithmetic on the same operands (sample()'s per weather, then lerpf(a, b, f)), so the frame is the same to the bit.
## QC_TC_ONE_PASS=0: as before.
static var ONE_PASS := OS.get_environment("QC_TC_ONE_PASS") != "0"

func frame(a: String, b: String, f: float, hour: float) -> Dictionary:
	if ONE_PASS and f > 0.0 and a != b:
		return _frame_one_pass(a, b, f, hour)
	var fa := sample(a, hour)
	if f <= 0.0 or a == b:
		return fa
	var fb := sample(b, hour)
	for k in fa:
		fa[k] = lerpf(fa[k], fb.get(k, fa[k]), f)
	return fa

func _frame_one_pass(wa: String, wb: String, f: float, hour: float) -> Dictionary:
	var rows_a: Array = keys.get(wa, keys.get("CLEAR", []))
	var rows_b: Array = keys.get(wb, keys.get("CLEAR", []))
	var s := segment(hour, hours, durations)
	var a := int(s.x)
	var b := int(s.y)
	var t := s.z
	var out := {}
	var urows_a: Array = keys_urban.get(wa, []) if urban > 0.0 else []
	var urows_b: Array = keys_urban.get(wb, []) if urban > 0.0 else []
	var usky_a := urban_sky_weathers.has(wa)
	var usky_b := urban_sky_weathers.has(wb)
	var ng := _urban_global.size()
	for i in var_names.size():
		var ug: bool = _urban_global[i] if i < ng else false
		var k: PackedFloat32Array = rows_a[i]
		var va: float = k[a] * (1.0 - t) + k[b] * t if k.size() > maxi(a, b) else (k[0] if k.size() > 0 else 0.0)
		if i < urows_a.size() and (usky_a or not ug):
			var ku: PackedFloat32Array = urows_a[i]
			if ku.size() > maxi(a, b):
				va = lerpf(va, ku[a] * (1.0 - t) + ku[b] * t, urban)
		k = rows_b[i]
		var vb: float = k[a] * (1.0 - t) + k[b] * t if k.size() > maxi(a, b) else (k[0] if k.size() > 0 else 0.0)
		if i < urows_b.size() and (usky_b or not ug):
			var ku2: PackedFloat32Array = urows_b[i]
			if ku2.size() > maxi(a, b):
				vb = lerpf(vb, ku2[a] * (1.0 - t) + ku2[b] * t, urban)
		out[var_names[i]] = lerpf(va, vb, f)
	return out

## A timecycle modifier (timecycle_mods_*.xml, e.g. "lightning") applied with
## strength s: each listed variable moves towards the modifier's value.
## step 2 round 32: ar_weight = true takes each variable's second value as its own weight (lerp towards the first by
## s x the second, clamped to 0..1: the reading converter/environment.py parse_tc_modifiers documents); the lightning and
## room modifiers keep the round 6e rule (the first value at strength s)
func apply_modifier(fr: Dictionary, mod_name: String, s: float, var_weight := false) -> void:
	var m: Dictionary = doc.get("tc_modifiers", {}).get(mod_name, {})
	if s <= 0.0:
		return
	for k in m:
		if fr.has(k):
			var w := s * (clampf(float(m[k][1]), 0.0, 1.0) if var_weight and (m[k] as Array).size() > 1 else 1.0)
			fr[k] = lerpf(fr[k], float(m[k][0]), clampf(w, 0.0, 1.0))

## weather.xml parameter of a type (Sun, Cloud, WindMin, Rain, Snow, Fog, Lightning ...).
func param(w: String, p: String, def = 0.0):
	return types.get(w, {}).get("params", {}).get(p, def)

func vs(name: String, def := 0.0) -> float:
	return float(doc.get("visualsettings", {}).get(name, def))
