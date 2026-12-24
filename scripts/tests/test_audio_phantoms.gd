extends SceneTree
## Headless checks of the phantom sounds round (FORMATS "Audio: phantom sounds round") on synthetic data only:
##  * ambient zones: active only with their InitiallyEnabled tristate (flags bits 2-3) set, or a script's override;
##  * static emitters: an alarm's emitter (its "alarm" field, else waves in the script banks) stays silent until
##    enabled; a radio emitter is never taken for one;
##  * an emitter's every voice stops with it and leaves the ambience voice count where it was;
##  * a car the player gets out of switches its engine off (unless still rolling faster than EXIT_RUNNING_MS);
##  * the device-log line and its warnings are built without errors.
## Run: Godot --headless --path . --script res://scripts/tests/test_audio_phantoms.gd

const Ambience := preload("res://scripts/audio/ambient_zones.gd")
const Audio := preload("res://scripts/audio/gta_audio.gd")

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _initialize() -> void:
	_run.call_deferred()

func _zone(h: String, flags: int) -> Dictionary:
	return {"hash": h, "flags": flags, "shape": "box", "rules": [], "dir_ambiences": [], "num_rules_to_play": 0,
		"act": {"centre": [0.0, 0.0, 0.0], "size": [100.0, 100.0, 100.0], "scale": [1.0, 1.0, 1.0], "rot": 0}}

func _run() -> void:
	var amb: Node3D = Ambience.new()
	amb.data = {"zones": [], "rules": {}, "emitters": [], "directional": {}, "sounds": {
		"00000001": {"type": "WrapperSound", "header": {}, "children": [2]},
		"00000002": {"type": "SimpleSound", "header": {}, "children": [], "file": "script/alarm_klaxon_test.wav"},
		"00000003": {"type": "WrapperSound", "header": {}, "children": [4]},
		"00000004": {"type": "LoopingSound", "header": {}, "children": [5]},
		"00000005": {"type": "SimpleSound", "header": {}, "children": [], "file": "streamed_ambience/hum_test.wav"},
	}}
	# zones: 0xAA800424 (pair 1 = 1: on), 0xAA800420 (pair 1 = 0: a mission's, off)
	var on_z := _zone("0000000a", 0xAA800424)
	var off_z := _zone("0000000b", 0xAA800420)
	check(amb.zone_on(on_z), "a zone with InitiallyEnabled = 1 plays")
	check(not amb.zone_on(off_z), "a zone with InitiallyEnabled = 0 (mission set piece) is off")
	amb.set_zone_enabled("0000000b", true)
	check(amb.zone_on(off_z), "a script turns the mission zone on")
	amb.set_zone_enabled("0000000a", false)
	check(not amb.zone_on(on_z), "a script turns an ambient zone off")
	# emitters
	var e_alarm := {"hash": "000000e1", "sound": "00000003", "radio_station": "00000000", "alarm": "1234abcd"}
	var e_plain := {"hash": "000000e2", "sound": "00000003", "radio_station": "00000000", "alarm": "00000000"}
	var e_script_old := {"hash": "000000e3", "sound": "00000001", "radio_station": "00000000"}
	var e_plain_old := {"hash": "000000e4", "sound": "00000003", "radio_station": "00000000"}
	var e_radio_old := {"hash": "000000e5", "sound": "00000001", "radio_station": "fbdf3747"}
	check(not amb.emitter_on(e_alarm), "an emitter with AlarmSettings is silent until its alarm starts")
	check(amb.emitter_on(e_plain), "an emitter without an alarm plays")
	check(not amb.emitter_on(e_script_old), "no alarm field: waves in the script banks mark an alarm's emitter")
	check(amb.emitter_on(e_plain_old), "no alarm field: an ambience wave plays")
	check(amb.emitter_on(e_radio_old), "a radio emitter is never taken for an alarm")
	amb.set_emitter_enabled("000000e1", true)
	check(amb.emitter_on(e_alarm), "a script starts the alarm")
	# an emitter's voices all stop with it
	root.add_child(amb)
	var made: Array = []
	for i in 3:
		var p := AudioStreamPlayer3D.new()
		amb.add_child(p)
		made.append(p)
	amb._voices = 5 + 3
	amb._emitters["000000e2"] = made
	amb._stop_emitter("000000e2")
	await process_frame
	check(made.all(func(p) -> bool: return not is_instance_valid(p)), "every voice of a stopped emitter is freed (3 of 3)")
	check(amb._voices == 5, "the stopped emitter's voices leave the count (%d, want 5)" % amb._voices)
	var rep: Dictionary = amb.voice_report()
	check(rep.has("one_shots") and rep.has("emitters"), "voice_report: %s" % str(rep))
	# the engine off on exit
	var car := GtaVehicle.new()
	car.engine_on = true
	car.speed = 0.4
	Audio.engine_off_on_exit(car)
	check(not car.engine_on, "getting out of a standing car switches its engine off")
	car.engine_on = true
	car.speed = 9.0
	Audio.engine_off_on_exit(car)
	check(car.engine_on, "bailing out of a car rolling at 9 m/s leaves it running")
	car.free()
	# the device-log line without a world
	var a: Node = Audio.new()
	a.ambience = amb
	check(str(a.call("diag_line")).begins_with("[audio] voices:"), "diag_line: " + str(a.call("diag_line")))
	check(a.call("diag_warnings") is Array, "diag_warnings runs without a world")
	# its cost with a city's traffic (200 cars, half pooled, an engine on each): main thread, once per DIAG_S
	var traffic := Node.new()
	for i in 200:
		var c := Node3D.new()
		c.visible = i % 2 == 0
		var en := Node.new()
		en.name = "EngineAudio"
		c.add_child(en)
		traffic.add_child(c)
	a.set("_traffic", traffic)
	var t0 := Time.get_ticks_usec()
	a.call("diag_line")
	var w1: Array = a.call("diag_warnings")
	var w2: Array = a.call("diag_warnings")
	var us := Time.get_ticks_usec() - t0
	print("     diag line + 2 warning passes, 200 cars: %d us" % us)
	check(w1.is_empty() and w2.size() == 100, "a hidden car's engine is reported once it is seen twice (%d, %d)" % [w1.size(), w2.size()])
	check(us < 5000, "the diagnostics cost under 5 ms per 10 s on the desktop (%d us)" % us)
	traffic.free()
	a.free()
	amb.queue_free()
	await process_frame
	print("test_audio_phantoms: %s" % ("PASS" if fails == 0 else "FAIL (%d)" % fails))
	quit(0 if fails == 0 else 5)
