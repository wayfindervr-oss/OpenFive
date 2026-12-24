extends SceneTree
## Stability round 14: the car radio's main-thread cost per frame (the 10-21 headset: "audio" 80-410 ms every frame
## while a station played and the wheel / quick select was up).
##   wheel keys   GtaAudio.wheel_station_keys() (called every frame by _follow_playing while the wheel shows)
##   station      a RadioStation playing (its _process: the schedule, prefetches, arming segments) over 10 s
##   Godot --headless --path . --script res://scripts/tests/probe_radio_cost.gd

var radio: Node
var _f := 0
var _worst := 0.0
var _sum := 0.0
var _n := 0
var Audio: GDScript
var _uw := 0.0
var _us := 0.0
var _vw := 0.0
var _vs := 0.0

func _initialize() -> void:
	Audio = load("res://scripts/audio/gta_audio.gd")
	if not Audio.mount_pack():
		print("SKIP no audio pack")
		quit(0)
		return
	var t := Time.get_ticks_usec()
	var m: Dictionary = Audio.Radio.load_manifest()
	print("radio.json parse %.1f ms" % ((Time.get_ticks_usec() - t) / 1000.0))
	t = Time.get_ticks_usec()
	Audio.wheel_station_keys()
	print("wheel_station_keys first %.1f ms" % ((Time.get_ticks_usec() - t) / 1000.0))
	t = Time.get_ticks_usec()
	for i in 100:
		Audio.wheel_station_keys()
	print("wheel_station_keys cached %.3f ms a call" % ((Time.get_ticks_usec() - t) / 100000.0))
	radio = Audio.Radio.new()
	root.add_child(radio)
	var keys: PackedStringArray = Audio.wheel_station_keys()
	radio.setup(m, keys[1] if keys.size() > 1 else "radio_01_class_rock", 1, 14)
	radio.lazy_arm = true
	radio.start(Audio.radio_clock_ms())

func _process(_d: float) -> bool:
	if radio == null:
		return true
	_f += 1
	# the last frame's whole process step (only the station and its voices run here)
	var ms := Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0
	var tv := Time.get_ticks_usec()
	var nv := 0
	for c in radio.find_children("*", "", true, false):
		if c.has_method("_feed"):
			c.process_mode = Node.PROCESS_MODE_DISABLED
			c._process(1.0 / 72.0)
			nv += 1
	var vm := (Time.get_ticks_usec() - tv) / 1000.0
	if _f > 30:
		_vw = maxf(_vw, vm)
		_vs += vm
	if _f == 30 + 719:
		print("voices (%d) alone: mean %.3f ms, worst %.2f ms" % [nv, _vs / 719.0, _vw])
	var tu := Time.get_ticks_usec()
	radio._update(radio.station_time_ms())   # (again: its own cost; idempotent within a frame)
	var um := (Time.get_ticks_usec() - tu) / 1000.0
	if _f > 30:
		_uw = maxf(_uw, um)
		_us += um
	if _f == 30 + 719:
		print("station _update alone: mean %.3f ms, worst %.2f ms" % [_us / 719.0, _uw])
	if ms > 5.0:
		print("frame %d: process %.1f ms (voices %.2f, update %.2f), armed %d" % [_f, ms, vm, um, (radio.get("_armed") as Dictionary).size()])
	if _f > 30:
		_worst = maxf(_worst, ms)
		_sum += ms
		_n += 1
	if _f >= 30 + 720:
		print("station %s: mean %.3f ms, worst %.2f ms a frame over %d frames" % [radio.get("station").get("key", "?"), _sum / _n, _worst, _n])
		quit(0)
		return true
	return false
