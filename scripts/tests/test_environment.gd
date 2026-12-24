extends SceneTree
## Headless checks of the runtime environment code on synthetic data
## (no game files): timecycle interpolation and weather blend
## (quest_timecycle.gd), the weather cycle (quest_weather.gd), the sun path
## (quest_environment.gd). Mirrors converter/tests/test_environment.py.
## Run: Godot --headless --path . --script res://scripts/tests/test_environment.gd

const Timecycle := preload("res://scripts/world/quest_timecycle.gd")
const Weather := preload("res://scripts/world/quest_weather.gd")
const QuestEnv := preload("res://scripts/world/quest_environment.gd")

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func near(a: float, b: float, eps := 1e-4) -> bool:
	return absf(a - b) <= eps

func _init() -> void:
	var keys := []
	for i in 13:
		keys.append(float(i))
	var doc := {
		"sample_hours": [0, 5, 6, 7, 10, 12, 16, 17, 18, 19, 20, 21, 22],
		"sample_durations": [4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
		"vars": ["k", "c"],
		"timecycle": {"CLEAR": {"keys": [keys, [1.0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1]]},
			"RAIN": {"keys": [keys, [3.0, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3]]}},
		"weather_types": [{"name": "CLEAR", "params": {"Rain": 0.0, "Lightning": false}},
			{"name": "RAIN", "params": {"Rain": 1.0, "Lightning": true}}],
		"weather_cycle": [["CLEAR", 3.0], ["RAIN", 1.0], ["CLEAR", 2.0]],
		"cycle_unit_minutes": 60.0, "transition_minutes": 60.0,
		"tc_modifiers": {"lightning": {"c": [9.0, 1.0]}},
	}
	var tc := Timecycle.new()
	tc.load_doc(doc)
	check(near(tc.sample("CLEAR", 2.5)["k"], 0.0), "00 h key held to 04 h")
	check(near(tc.sample("CLEAR", 4.5)["k"], 0.5), "04->05 half way")
	check(near(tc.sample("CLEAR", 11.0)["k"], 4.5), "10->12 half way")
	check(near(tc.sample("CLEAR", 14.0)["k"], 5.5), "12->16 half way")
	check(near(tc.sample("CLEAR", 23.0)["k"], 6.0), "22 h key half way back to 00 h")
	check(near(tc.sample("CLEAR", 28.5)["k"], 0.5), "wraps past 24 h")
	check(near(Timecycle.sample_keys(PackedFloat32Array(keys), tc.hours, 20.5, tc.durations), 10.5), "sample_keys")
	var old := doc.duplicate()
	old["sample_hours"] = [0, 5, 6, 7, 10, 13, 16, 17, 18, 19, 20, 21, 24]
	old.erase("sample_durations")
	var tco := Timecycle.new()
	tco.load_doc(old)
	check(near(tco.sample("CLEAR", 12.0)["k"], 5.0), "pre-round-4 json: keys relabelled with the time.xml hours")
	var ud := doc.duplicate(true)
	var ukeys := []
	for i in 13:
		ukeys.append(100.0)
	ud["timecycle"]["CLEAR"]["keys_urban"] = [ukeys, [1.0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1]]
	ud["urban_zones"] = [[0.0, 0.0, 10.0, 10.0]]
	var tcu := Timecycle.new()
	tcu.load_doc(ud)
	check(near(tcu.urban_weight(5.0, 5.0), 1.0) and near(tcu.urban_weight(40.0, 5.0), 0.5) and near(tcu.urban_weight(500.0, 5.0), 0.0), "urban weight: 1 inside a zone, fading over 60 m")
	tcu.urban = 0.5
	check(near(tcu.sample("CLEAR", 12.0)["k"], 52.5), "URBAN keys blended by the urban weight")
	check(near(tc.frame("CLEAR", "RAIN", 0.25, 12.0)["c"], 1.5), "weather blend")
	var fr := tc.sample("CLEAR", 12.0)
	tc.apply_modifier(fr, "lightning", 0.5)
	check(near(fr["c"], 5.0), "timecycle modifier at half strength")
	var w := Weather.new()
	w.tc = tc
	w.unit_minutes = 60.0
	w.transition_minutes = 60.0
	var c: Array = w.cycle_at(150.0)
	check(c[0] == "CLEAR" and c[1] == "RAIN" and near(c[2], 0.5), "cycle transition CLEAR->RAIN")
	c = w.cycle_at(190.0)
	check(c[0] == "RAIN" and c[1] == "CLEAR" and near(c[2], 10.0 / 60.0), "cycle transition RAIN->CLEAR")
	check(Weather.canonical("Christmas") == "XMAS" and Weather.canonical("ThunderStorm") == "THUNDER"
		and Weather.canonical("Snowing") == "SNOW" and Weather.canonical("Raining") == "RAIN", "GTA.Weather names")
	w.set_weather("Raining+snowpass", 0.0)
	check(w.cur == "RAIN" and w.snowpass and w.snow_cover == 1.0, "+snowpass suffix: the ground-snow pass on top of the weather")
	w.set_snowpass(false)
	w.set_weather("Raining", 0.0)
	check(w.cur == "RAIN" and not w.snowpass and w.snow_cover == 0.0, "snow cover only with the snow pass")
	var e := QuestEnv.new()
	e.hour = 14.0
	var be: Vector2 = QuestEnv.bearing_elevation(e.sun_direction())
	check(near(be.x, 203.3, 0.2) and near(be.y, 55.8, 0.2), "sun at 14:00 = 203 / 56 (round 1 shadow fit 205 / 55)")
	e.hour = 13.0
	be = QuestEnv.bearing_elevation(e.sun_direction())
	check(near(be.x, 180.0, 0.01) and near(be.y, 58.0, 0.01), "sun culminates at 13:00 in the south at 180 - sun_roll")
	e.hour = 19.5
	be = QuestEnv.bearing_elevation(e.sun_direction())
	check(near(be.x, 266.6, 0.3) and near(be.y, 5.4, 0.3), "sun at 19:30 = 267 / 5 (round 2 glow fit 260 / 4)")
	e.hour = 6.0
	be = QuestEnv.bearing_elevation(e.sun_direction())
	check(near(be.y, 0.0, 0.01) and near(be.x, 90.0, 0.01), "sunrise 06:00 due east")
	e.hour = 20.0
	check(near(QuestEnv.bearing_elevation(e.sun_direction()).y, 0.0, 0.01), "sunset 20:00")
	e.hour = 1.0
	check(e.sun_direction().y < 0.0 and e.light_direction().y > 0.0, "moon lights the night")
	e.hour = 10.0
	check(e.moon_direction().y < 0.0, "moon below the horizon by day")
	check(near(QuestEnv._window(22.0, 20.0, 6.0, 0.5), 1.0) and near(QuestEnv._window(12.0, 20.0, 6.0, 0.5), 0.0)
		and near(QuestEnv._window(20.25, 20.0, 6.0, 0.5), 0.5), "night window 20 -> 6 with fade")
	e.free()
	w.free()
	print("%d failure(s)" % fails)
	quit(1 if fails else 0)
