extends SceneTree
## Stability round 18 probe: the headset's Player/HudRadar subtree grew ~75 objects/s (ObjectDB, net per minute,
## round 17's [objs] lines). Builds the HUD panel as GameUi._build_hud does (GfxRadar in a GfxPanel3D), moves the
## radar along a street and prints the ObjectDB count every STEP frames; a flat count = no leak. Skips without
## gamedata/ui. QC_PROBE_FRAMES (default 1200); QC_PROBE_BARS=1: the health bar changes every frame (the movie's tweens);
## QC_PROBE_STILL=1: the radar stands still; QC_PROBE_MODE=pause | tick | render (QC_PROBE_MOVIE=main | fg): one part
## alone; QC_PROBE_PROFILE=1: the AS calls. Round 18 before / after: +45 / +3 objects per 72 frames (+1534 / +0 with the
## bars moving).
## Run: Godot --headless --path . --script res://scripts/tests/probe_radar_objects.gd

const STEP := 120

var _radar: GfxRadar
var _f := 0
var _n := 1200
var _o0 := 0

func _init() -> void:
	if not GfxLibrary.has_movie("minimap_main_map"):
		print("[probe_radar_objects] skip: no gamedata/ui")
		quit(0)
		return
	if OS.has_environment("QC_PROBE_FRAMES"):
		_n = int(OS.get_environment("QC_PROBE_FRAMES"))
	_radar = GfxRadar.new()
	_radar.scale = Vector2(4, 4)
	var hud_root := Node2D.new()
	hud_root.add_child(_radar)
	var panel := GfxPanel3D.make(hud_root, Vector2i(764, 544), Vector2(0.28, 0.2))
	root.add_child(panel)

func _process(_d: float) -> bool:
	_f += 1
	if _radar == null:
		return true
	_radar.world_pos = Vector2(195.0 + _f * 0.2, -934.0 + _f * 0.07)
	_radar.heading = _f * 0.2
	_radar.player_heading = _f * 0.1
	if OS.get_environment("QC_PROBE_BARS") == "1":
		_radar.health = 100.0 - float(_f % 50)   # the bars redrawn through the movie every frame
	if OS.get_environment("QC_PROBE_STILL") == "1":
		_radar.world_pos = Vector2(195.0, -934.0)
		_radar.heading = 0.0
	var mode := OS.get_environment("QC_PROBE_MODE")
	if mode == "pause":   # no tick, no render: GfxRadar._process alone
		_radar.main.paused = true
		_radar.fg.paused = true
	elif mode == "tick":   # the movies tick, nothing renders
		_radar.main.paused = true
		_radar.fg.paused = true
		if OS.get_environment("QC_PROBE_MOVIE") != "fg":
			_radar.main.tick(1.0 / 72.0)
		if OS.get_environment("QC_PROBE_MOVIE") != "main":
			_radar.fg.tick(1.0 / 72.0)
	elif mode == "render":   # renders, no tick
		_radar.main.paused = true
		_radar.fg.paused = true
		_radar.main.renderer.render(_radar.main)
		_radar.fg.renderer.render(_radar.fg)
	var oc := int(Performance.get_monitor(Performance.OBJECT_COUNT))
	if _f == 30:
		_o0 = oc
	if _f % STEP == 0:
		print("[probe_radar_objects] frame %d: objects %d (%+d since frame 30)" % [_f, oc, oc - _o0])
	if _f == 30 and OS.get_environment("QC_PROBE_PROFILE") == "1":
		Avm1.profile = {}
	if _f >= _n:
		if Avm1.profile != null:
			print("[probe_radar_objects] AS calls: %s" % str(Avm1.profile))
		var per_s := float(oc - _o0) / float(_n - 30) * 72.0
		print("[probe_radar_objects] %+.1f objects per 72 frames" % per_s)
		return true
	return false
