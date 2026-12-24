extends SceneTree
## Headless checks for the audio runtime (no GTA data is needed in the repo; skips when
## gamedata/audio is missing):
##   _tools\godot\Godot_v4.7.2-stable_win64_console.exe --headless --path . --script res://scripts/audio/audio_selftest.gd
## 1. the radio sequencer reproduces the converter's schedule (radio_testvec.json),
## 2. every exported radio file referenced by the manifest loads,
## 3. the granular engine renders a rev sweep (energy, no NaN) and its CPU cost,
## 4. car radio switching: next / previous follow the game's wheel order, radio off, the
##    vehicle keeps the player's pick.

const Bank := preload("res://scripts/audio/gta_audio_bank.gd")
const Radio := preload("res://scripts/audio/radio_station.gd")
const EngineAudio := preload("res://scripts/audio/engine_granular.gd")
const Audio := preload("res://scripts/audio/gta_audio.gd")

class DriverStub extends Node:
	signal entered(v: Node)
	signal exited(v: Node)
	var current: Node = null

var failures := 0

func _init() -> void:
	if not Bank.available():
		print("audio_selftest: SKIP (no gamedata/audio)")
		quit(0)
		return
	_test_radio()
	_test_files()
	_test_engine()
	_test_ambient()
	_test_adpcm()
	_test_speech()
	_test_radio_switch()
	_test_round6()
	print("audio_selftest: %s" % ("PASS" if failures == 0 else "FAIL (%d)" % failures))
	quit(1 if failures else 0)

func _test_radio_switch() -> void:
	var names := Audio.wheel_station_names()
	var keys := Audio.wheel_station_keys()
	_check(names.size() == keys.size() and names[0] == "MO_RADOFF", "radio wheel: radio off first")
	var main := Node.new()
	main.name = "Main"
	root.add_child(main)
	var drv := DriverStub.new()
	drv.name = "VehicleDriver"
	main.add_child(drv)
	var a := Audio.new()
	a.name = "Audio"
	main.add_child(a)
	a._hook(1.0)
	var car := Node3D.new()
	main.add_child(car)
	drv.current = car
	drv.entered.emit(car)
	var first: String = a.station
	_check(first in keys and not first.is_empty(), "car radio: a station on entry")
	var i0 := keys.find(first)
	a.step_station(1)
	_check(a.station == keys[posmod(i0 + 1, keys.size())], "car radio: next follows the wheel order")
	a.step_station(-1)
	a.step_station(-1)
	_check(a.station == keys[posmod(i0 - 1, keys.size())], "car radio: previous")
	a.select_station(0)
	_check(a.station == "" and a.radio == null, "car radio: radio off")
	a.select_station(5)
	drv.current = null
	drv.exited.emit(car)
	_check(a.radio == null, "car radio: off on exit")
	drv.current = car
	drv.entered.emit(car)
	_check(a.station == keys[5], "car radio: the vehicle keeps the player's pick")
	print("radio switch: %d wheel entries, %s -> next %s, kept %s" % [names.size(), first, keys[posmod(i0 + 1, keys.size())], keys[5]])
	main.free()

## Round 6: the surface grid, footstep / tyre / weather sounds resolve to decoded audio, the retune wave.
func _test_round6() -> void:
	var Surfaces = load("res://scripts/audio/surfaces.gd")
	Surfaces.sync = true
	var Voice = load("res://scripts/audio/sound_voice.gd")
	var Graph = load("res://scripts/audio/sound_graph.gd")
	if not Bank.load_json("world_audio.json") is Dictionary:
		print("round6: skipped (no world_audio.json)")
		return
	var t0 := Time.get_ticks_usec()
	var names := []
	for p in [Vector3(190, -950, 30), Vector3(-1628, -1120, 5), Vector3(-1600, -1040, 13), Vector3(100, -1940, 21)]:
		names.append(str(Surfaces.at(p).get("name", "?")))
	var us := Time.get_ticks_usec() - t0
	_check(names[0] == "CONCRETE" and names[1] == "SAND_LOOSE" and names[2] == "WOOD_SOLID_MEDIUM", "surfaces: %s" % [names])
	var sounds: Dictionary = Voice.table("world_sounds.json")
	var w: Dictionary = Voice.table("world_audio.json")
	var rng := RandomNumberGenerator.new()
	var count := func(h: String) -> int:
		var n := 0
		for v in Graph.resolve(sounds, h, rng):
			if Bank.info(v["file"]).size() > 0 or FileAccess.file_exists(Bank.ROOT + "/" + v["file"]):
				n += 1
		return n
	var shoe: Dictionary = w["shoes"]["shoe_trainers"]
	_check(count.call(shoe["walk"]) > 0 and count.call(shoe["run"]) > 0, "footsteps: trainers walk / run resolve to audio")
	var sand: Dictionary = Surfaces.material_named("SAND_LOOSE")
	_check(count.call(str(sand["footstep_set"]["walk"])) > 0, "footsteps: sand surface layer")
	var tarmac: Dictionary = Surfaces.material_named("TARMAC")
	_check(count.call(str(tarmac["skid"])) > 0 and count.call(str(tarmac["tyre_bump"])) > 0, "tyres: tarmac skid / bump")
	_check(count.call(str(w["named"]["rain_heavy_master"])) > 0, "weather: rain_heavy_master")
	_check(count.call(str(w["weather"]["thunder"]["bed"])) > 0, "weather: thunder-type wind bed")
	_check(Bank.stream(str(w["radio"]["change_station"]["file"])) != null, "radio: change_station synth wave")
	print("round6: surfaces %s (%.2f ms for 4 lookups incl. tile loads), shoes %d, weather types %d" % [names, us / 1000.0, w["shoes"].size(), w["weather"].size()])

func _check(ok: bool, what: String) -> void:
	if not ok:
		failures += 1
		print("  FAIL ", what)

func _test_radio() -> void:
	var man := Radio.load_manifest()
	var vec: Variant = Bank.load_json("radio_testvec.json")
	if man.is_empty() or not (vec is Dictionary):
		print("radio: skipped (no radio.json / radio_testvec.json)")
		return
	var tested := 0
	for st in man["stations"]:
		var key: String = st["key"]
		if not vec["stations"].has(key):
			continue
		var r := Radio.new()
		r.setup(man, key, int(vec["seed"]), int(vec["hour"]))
		var until := int(float(vec["minutes"]) * 60000.0)
		while r._gen_t < until:
			if not r._generate_step():
				break
		var want: Array = vec["stations"][key]
		var got: Array = []
		for s in r.segments:
			got.append([int(s["start"]), s["kind"], s["name"], int(s["dur"])])
		var key_of := func(a: Array) -> String: return "%012d|%s|%s|%d" % [a[0], a[1], a[2], a[3]]
		var ws := want.map(key_of)
		var gs := got.map(key_of)
		ws.sort()
		gs.sort()
		_check(ws == gs, "radio %s: GDScript schedule differs from converter (%d vs %d segments)" % [key, gs.size(), ws.size()])
		if ws != gs:
			for i in mini(ws.size(), gs.size()):
				if ws[i] != gs[i]:
					print("    first difference: want ", ws[i], " got ", gs[i])
					break
		tested += 1
		r.free()
	print("radio: %d station schedules compared" % tested)

func _test_files() -> void:
	var man := Radio.load_manifest()
	var n := 0
	var ok := 0
	for st in man.get("stations", []):
		for cat in st["tracks"]:
			for t in st["tracks"][cat]:
				if String(t.get("file", "")).is_empty():
					continue
				n += 1
				if Bank.is_source(t["file"]):
					var h: Dictionary = load("res://scripts/audio/adpcm_voice.gd").read_header(_head(Bank.ROOT + "/" + t["file"]))
					if not h.is_empty() and int(h["samples"]) > 0:
						ok += 1
					continue
				var s := Bank.stream(t["file"])
				if s != null and s.get_length() > 0.0:
					ok += 1
	_check(ok == n, "radio files: %d of %d load" % [ok, n])
	print("radio files: %d/%d load" % [ok, n])

func _test_adpcm() -> void:
	var a := Bank.ROOT + "/adpcm_test.adpcm"
	var b := Bank.ROOT + "/adpcm_test.s16"
	if not FileAccess.file_exists(a):
		print("adpcm: skipped (no adpcm_test.adpcm; audio_export.py adpcm-test)")
		return
	var src := FileAccess.get_file_as_bytes(a)
	var want := FileAccess.get_file_as_bytes(b)
	var Adpcm := load("res://scripts/audio/awc_adpcm.gd")
	var frames := src.size() / 2048
	var t0 := Time.get_ticks_usec()
	var got: PackedInt32Array = Adpcm.decode_frames(src, 0, frames)
	var us := Time.get_ticks_usec() - t0
	var bad := 0
	for i in got.size():
		if got[i] != want.decode_s16(i * 2):
			bad += 1
	_check(bad == 0 and got.size() * 2 == want.size(), "adpcm: %d of %d samples differ from the converter" % [bad, got.size()])
	var secs := float(got.size()) / 48000.0
	print("adpcm: %d samples bit-exact=%s, %.1f ms CPU per second of mono 48 kHz audio (GDScript)" % [got.size(), bad == 0, us / 1000.0 / secs])

func _test_speech() -> void:
	if not FileAccess.file_exists(Bank.ROOT + "/speech.json"):
		print("speech: skipped (no speech.json; audio_speech.py)")
		return
	var SP := load("res://scripts/audio/speech_player.gd")
	var sp: Node = SP.new(null)
	sp._ready()
	var t: Array = sp.takes("arm1", "ARM1_DEAA")
	_check(t.size() == 3, "speech: ARM1_DEAA should have 3 takes, got %d" % t.size())
	var t1: Array = sp.takes("arm1", "ARM1_DPAA")
	_check(t1.size() >= 1, "speech: ARM1_DPAA missing")
	var row: Array = t1[0][1]
	var img: PackedByteArray = SP._qadp(sp._bank("arm1")["bytes"], row)
	var h: Dictionary = load("res://scripts/audio/adpcm_voice.gd").read_header(img)
	_check(int(h.get("samples", 0)) == int(row[2]) and img.size() == 32 + int(row[1]) * 2048, "speech: take image")
	var pcm: PackedInt32Array = load("res://scripts/audio/awc_adpcm.gd").decode_frames(img.slice(32), 0, int(row[1]))
	var e := 0.0
	for i in mini(pcm.size(), int(row[2])):
		e += float(pcm[i]) * float(pcm[i])
	_check(e > 0.0, "speech: take decodes to silence")
	var fbi: Array = sp.takes("fbi1aud_is_not_the_awc", "FBI1_AAAA")
	_check(fbi.size() >= 1, "speech: global id fallback")
	# headless with no tree: play_line must still return the exact length, and not crash
	var secs: float = sp.play_line({"awc": "arm1", "filename": "ARM1_DPAA", "phone": false, "headset": false, "ped": 0})
	_check(t1.size() == 1 and absf(secs - float(row[2]) / float(row[3])) < 1e-6, "speech: headless play_line length %f" % secs)
	print("speech: %d banks; ARM1_DEAA %d takes; ARM1_DPAA_01 %.3f s at %d Hz" % [sp._index.size(), t.size(), float(row[2]) / float(row[3]), row[3]])
	sp.free()

func _test_ambient() -> void:
	var Amb := load("res://scripts/audio/ambient_zones.gd")
	var Graph := load("res://scripts/audio/sound_graph.gd")
	var d: Variant = Bank.load_json("ambient.json")
	if not (d is Dictionary):
		print("ambient: skipped (no ambient.json)")
		return
	# Legion Square, street level (GTA coordinates)
	var p := Vector3(195.0, -934.0, 30.0)
	var zones := 0
	var rules := 0
	var voices := 0
	var playable := 0
	var rng := RandomNumberGenerator.new()
	rng.seed = 1
	for z in d["zones"]:
		if Amb.inside(z, p):
			zones += 1
			for rh in z["rules"]:
				var r: Dictionary = d["rules"].get(rh, {})
				if r.is_empty():
					continue
				rules += 1
				for v in Graph.resolve(d["sounds"], r["sound"], rng):
					voices += 1
					if not String(v["file"]).is_empty():
						playable += 1
	_check(zones > 0 and rules > 0 and voices > 0, "ambient: no zones/rules/voices at Legion Square")
	print("ambient: Legion Square -> %d zones, %d rules, %d voices resolved, %d with decoded audio" % [zones, rules, voices, playable])
	# round trip of the axis conversion
	var g := [195.0, -934.0, 30.0]
	_check(Amb.godot_to_gta(Amb.gta_to_godot(g)).is_equal_approx(Vector3(195, -934, 30)), "ambient: axis round trip")

func _test_engine() -> void:
	var engines := EngineAudio.load_engines()
	if engines.is_empty():
		print("engine: skipped (no engines.json)")
		return
	for model in engines:
		var e := EngineAudio.new()
		if not e.setup(engines, model):
			print("engine %s: no banks" % model)
			e.free()
			continue
		var n := 48000
		var t0 := Time.get_ticks_usec()
		var block := 512
		var energy := 0.0
		e.running = true
		for b in n / block:
			# a rev sweep at full throttle, the state advanced per block as the mixer would
			e.revs = float(b) / float(n / block)
			e.throttle = 1.0
			e.update_state(float(block) / 48000.0)
			var part: PackedVector2Array = e.synth(block)
			for k in block:
				energy += part[k].x * part[k].x
		var us := Time.get_ticks_usec() - t0
		_check(energy > 0.0 and not is_nan(energy), "engine %s renders silence/NaN" % model)
		print("engine %s: rms %.3f, %.1f ms CPU per second of audio" % [model, sqrt(energy / n), us / 1000.0])
		e.free()


func _head(path: String) -> PackedByteArray:
	var fa := FileAccess.open(path, FileAccess.READ)
	return fa.get_buffer(32) if fa != null else PackedByteArray()
