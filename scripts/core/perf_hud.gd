extends CanvasLayer
class_name PerfHud
## Frame-time monitor. On desktop shows an overlay; in all modes logs a
## once-per-second line `[perf] fps=.. frame_ms=.. worst_ms=.. draws=.. prims=..`
## that tools/perf_check.ps1 parses (and `adb logcat -s godot` shows on Quest).

const TARGET_FPS := 72

## The FPS counter (Settings > Display "FPS Counter"; user request 10-28: on by default, `--no-fps-counter` turns it off;
## FORMATS "VR differences (allowed)" > "FPS counter"). In the headset a small readout at the top left of the view;
## on desktop the overlay label. Never in captures (the critic must not see anything that labels our build).
static var counter_on := true
static var _inst: PerfHud
var _vr_label: Label3D

static func set_counter(on: bool) -> void:
	counter_on = on
	if _inst:
		_inst._show_counter()

## the Game autoload, looked up at run time (no compile-time dependency: QuestPrefs uses this class in headless tests)
func _game(key: String, fallback: Variant) -> Variant:
	var g := get_node_or_null("/root/Game")
	return g.get(key) if g != null else fallback

func _show_counter() -> void:
	var visible_now := counter_on and str(_game("capture_name", "")).is_empty()
	if _label:
		_label.visible = visible_now
	if bool(_game("is_xr", false)) and visible_now and _vr_label == null:
		var p = get_parent().get("player")
		var head: Node3D = p.get("head") if p else null
		if head:
			_vr_label = Label3D.new()
			_vr_label.name = "FpsCounter"
			_vr_label.position = Vector3(-0.17, 0.13, -0.6)
			_vr_label.pixel_size = 0.0005
			_vr_label.font_size = 28
			_vr_label.outline_size = 6
			_vr_label.no_depth_test = true
			_vr_label.shaded = false
			_vr_label.double_sided = false
			_vr_label.render_priority = 120
			_vr_label.outline_render_priority = 119
			_vr_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
			_vr_label.text = "-- fps"
			head.add_child(_vr_label)
	if _vr_label:
		_vr_label.visible = visible_now

var _label: Label
var _accum := 0.0
var _frames := 0
var _worst := 0.0
var _last_us := 0

func _ready() -> void:
	_inst = self
	counter_on = not "--no-fps-counter" in OS.get_cmdline_user_args() + LaunchGuard.file_args()
	# slow-frame breakdown ([spike] lines; scripts/core/frame_probe.gd)
	FrameProbe.install(get_parent())
	# passive perf log of normal play (scripts/core/perf_log.gd; `--no-perf-log` turns it off)
	var PerfLog := preload("res://scripts/core/perf_log.gd")
	if PerfLog.wanted():
		var pl: Node = PerfLog.new()
		pl.name = "PerfLog"
		get_parent().add_child.call_deferred(pl)
	# the Quest memory budget (scripts/core/mem_budget.gd; `--no-mem-budget` turns it off)
	# (QC_MEM_TRIM=0: off too, with the traffic's own model trims: the memory curve before stability round 7)
	if not "--no-mem-budget" in OS.get_cmdline_user_args() + LaunchGuard.file_args() and OS.get_environment("QC_MEM_TRIM") != "0":
		var mb := MemBudget.new()
		mb.name = "MemBudget"
		get_parent().add_child.call_deferred(mb)
	# No overlay in captures: the critic must not see anything that labels our build.
	if not bool(_game("is_xr", false)) and str(_game("capture_name", "")).is_empty():
		_label = Label.new()
		_label.position = Vector2(8, 8)
		_label.add_theme_color_override("font_outline_color", Color.BLACK)
		_label.add_theme_constant_override("outline_size", 4)
		add_child(_label)
	_show_counter.call_deferred()

func _process(_delta: float) -> void:
	# Wall-clock frame time, not `delta`: under OpenXR the process delta is the runtime's predicted display period
	# (it read a steady 36 fps on the 10-29 headset session while the perf log's wall clock measured 15-20 fps).
	var now := Time.get_ticks_usec()
	var dt := (now - _last_us) / 1e6 if _last_us > 0 else 0.0
	_last_us = now
	if dt <= 0.0:
		return
	_accum += dt
	_frames += 1
	_worst = maxf(_worst, dt)
	if _accum < 1.0:
		return
	var fps := _frames / _accum
	var draws := Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME)
	var prims := Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME)
	var line := "[perf] fps=%.1f frame_ms=%.2f worst_ms=%.2f draws=%d prims=%d" % [
		fps, 1000.0 * _accum / _frames, 1000.0 * _worst, draws, prims]
	# (the GPU governor's scale / last GPU ms / far-shadow share, only while it runs: scripts/core/gpu_governor.gd)
	var gov: Variant = Engine.get_meta(&"qc_gpu_governor") if Engine.has_meta(&"qc_gpu_governor") else null
	print(line + (str((gov as Object).call("perf_line")) if gov != null and is_instance_valid(gov) else ""))
	if _label:
		_label.text = line.trim_prefix("[perf] ").replace(" ", "\n")
		_label.modulate = Color.WHITE if fps >= TARGET_FPS - 1 else Color.RED
	if _vr_label and _vr_label.visible:
		_vr_label.text = "%d fps  %.1f ms" % [roundi(fps), 1000.0 * _accum / _frames]
		_vr_label.modulate = Color(0.55, 1.0, 0.55) if fps >= TARGET_FPS - 1 else (Color(1.0, 0.85, 0.3) if fps >= 60.0 else Color(1.0, 0.4, 0.35))
	_accum = 0.0
	_frames = 0
	_worst = 0.0
