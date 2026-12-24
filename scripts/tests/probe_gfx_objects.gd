extends SceneTree
## Stability round 18 probe: ObjectDB growth of the other GFX movies the headset's `[objs]` lines named.
## QC_PROBE_GFX=dials (default): the car dashboard movie (VehicleDials' GfxPlayer) fed new SET_DASHBOARD_DIALS values
## every frame (Main/Vehicle_<model> bursts while driving); pause: the pause menu (GfxPauseMenu, Main/GameUi +10k a
## minute while open) open for QC_PROBE_FRAMES frames, then freed: the count after it should be back near the start.
## Skips without gamedata/ui.
## Run: Godot --headless --path . --script res://scripts/tests/probe_gfx_objects.gd

const STEP := 120

var _mode := "dials"
var _n := 1200
var _f := 0
var _o0 := 0
var _before := 0
var _node: Node
var _dials: GfxPlayer
var _freed_at := -1

func _init() -> void:
	if not GfxLibrary.has_movie("dashboard"):
		print("[probe_gfx_objects] skip: no gamedata/ui")
		quit(0)
		return
	if OS.has_environment("QC_PROBE_GFX"):
		_mode = OS.get_environment("QC_PROBE_GFX")
	if OS.has_environment("QC_PROBE_FRAMES"):
		_n = int(OS.get_environment("QC_PROBE_FRAMES"))
	_before = int(Performance.get_monitor(Performance.OBJECT_COUNT))
	var vp := SubViewport.new()
	vp.size = Vector2i(1280, 720)
	vp.disable_3d = true
	root.add_child(vp)
	if _mode == "pause":
		var pm := GfxPauseMenu.new()
		_node = pm
		vp.add_child(pm)
	else:
		_dials = GfxPlayer.new()
		_node = _dials
		vp.add_child(_dials)
		_dials.load_movie("dashboard")
		_dials.call_method("SET_VEHICLE_TYPE", [-1.0])

func _process(_d: float) -> bool:
	_f += 1
	if _dials != null and _freed_at < 0:
		var t := _f * 0.05
		var rpm := 0.5 + 0.5 * sin(t)
		_dials.call_method("SET_DASHBOARD_DIALS", [rpm, 40.0 + 30.0 * sin(t * 0.3), 0.6, 0.5, 0.0, 0.0, 0.5, 0.0, 0.5, float(1 + (_f / 90) % 5)])
	var oc := int(Performance.get_monitor(Performance.OBJECT_COUNT))
	if _f == 30:
		_o0 = oc
	if _f % STEP == 0:
		print("[probe_gfx_objects] %s frame %d: objects %d (%+d since frame 30)" % [_mode, _f, oc, oc - _o0])
	if _f == _n:
		print("[probe_gfx_objects] %s: %+.1f objects per 72 frames while running" % [_mode, float(oc - _o0) / float(_n - 30) * 72.0])
		_node.queue_free()
		_dials = null
		_freed_at = _f
	if _freed_at > 0 and _f == _freed_at + 30:
		print("[probe_gfx_objects] %s: freed: objects %d (%+d against before it was made)" % [_mode, oc, oc - _before])
		return true
	return false
