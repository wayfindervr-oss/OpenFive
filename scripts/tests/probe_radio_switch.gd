extends SceneTree
## Stability round 14: the car radio's switch latency (tune -> its segment playing) and the tune's main-thread cost,
## with the pool's low-priority threads busy (the headset streams the world on them all the time).
##   cold      a station never warmed (as every tune was before: its song read at normal priority)
##   warm      a wheel neighbour of the station playing (warmed by GtaAudio on a worker since the last tune)
##   Godot --headless --path . --script res://scripts/tests/probe_radio_switch.gd [-- --busy=0]

var audio: Node
var _f := 0
var _phase := 0
var _busy: Array[int] = []
var _keys := PackedStringArray()
var _t0 := 0
var _results: Array = []

func _initialize() -> void:
	var A: GDScript = load("res://scripts/audio/gta_audio.gd")
	if not A.mount_pack():
		print("SKIP no audio pack")
		quit(0)
		return
	audio = A.new()
	audio.name = "Audio"
	root.add_child(audio)
	_keys = A.wheel_station_keys()
	if not "--busy=0" in OS.get_cmdline_user_args():
		# the world's streaming: low-priority work on every low-priority thread, for the whole run
		for i in 64:
			_busy.append(WorkerThreadPool.add_task(func() -> void: OS.delay_msec(400), false))

func _tune(key: String, label: String) -> void:
	var t := Time.get_ticks_usec()
	audio.tune(key)
	_results.append([label, key, (Time.get_ticks_usec() - t) / 1000.0])
	audio.set("tune_latency_ms", -1)
	_t0 = Time.get_ticks_msec()

func _process(_d: float) -> bool:
	if audio == null:
		return true
	_f += 1
	match _phase:
		0:
			if _f == 5:
				_tune(_keys[3], "cold")
				_phase = 1
		1, 3:
			# (measured here, not read from GtaAudio: the probe runs on the code before round 14 too)
			var lat := -1
			var r: Node = audio.get("radio")
			if r != null:
				for p in r.find_children("*", "AudioStreamPlayer", true, false):
					if (p as AudioStreamPlayer).playing:
						lat = Time.get_ticks_msec() - _t0
			if lat >= 0 or Time.get_ticks_msec() - _t0 > 15000:
				_results[-1].append(lat)
				if _phase == 1:
					_phase = 2
					_t0 = Time.get_ticks_msec()
				else:
					_phase = 4
		2:
			if Time.get_ticks_msec() - _t0 > 3000:   # the neighbours warmed meanwhile
				_tune(_keys[4], "warm")
				_phase = 3
		4:
			for r in _results:
				print("%-5s %-28s tune %.2f ms on the main thread, on the air after %d ms" % [r[0], r[1], r[2], r[3]])
			for t in _busy:
				WorkerThreadPool.wait_for_task_completion(t)
			quit(0)
			return true
	return false
