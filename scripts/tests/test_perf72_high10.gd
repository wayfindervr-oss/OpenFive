extends SceneTree
## Perf round 72 on High (10) (converter/FORMATS.md "Perf round 72 on High (10): approved driving cuts"):
##  (1) The render thread: the project's Android default is Separate (`rendering/driver/threads/thread_model.android=2`),
##      the desktop's stays Safe; RenderThread.setting() never asks ProjectSettings for a missing key (the startup
##      hang: get_setting_with_override's "Property not found" warning under the ProjectSettings lock).
##  (2) Traffic AI once a frame: Population sums the frame's physics ticks and steps the traffic once in _process by
##      that simulated time (QC_TRAFFIC_PER_TICK=1: once per tick, as before); a frame without a tick steps nothing.
##      The far cars' re-place cadence (every 3 ticks' time) holds with one step covering 2 ticks.
##  (3) Far shadows: the far split ends at 150 m (near split 40 m); an HD car casts from its med body (shadows only),
##      every other LOD from itself; QC_VEH_SHADOW_HD=1 restores HD casting. (3b) needs a converted vehicle (skips).
## Run: Godot --headless --path . --script res://scripts/tests/test_perf72_high10.gd

var fails := 0

func check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
	print("[test_perf72_high10] %s %s" % ["ok  " if ok else "FAIL", what])

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	_render_thread()
	_traffic_per_frame()
	_far_place()
	_shadow_split()
	await _car_shadow_lod()
	print("[test_perf72_high10] %d failure(s)" % fails)
	quit(1 if fails > 0 else 0)

# -- (1) ----------------------------------------------------------------------------------------------------------

func _render_thread() -> void:
	var key := "rendering/driver/threads/thread_model.android"
	check(ProjectSettings.has_setting(key) and int(ProjectSettings.get_setting(key)) == 2,
		"project.godot: thread_model.android = 2 (Separate on the headset)")
	var src :=FileAccess.get_file_as_string("res://project.godot")
	check(not src.contains("\ndriver/threads/thread_model=2"), "project.godot: no plain thread_model=2 (the desktop and the editor stay Safe)")
	check(not OS.has_feature("android") or int(RenderThread.setting()) == 2, "RenderThread.setting() resolves the .android override on Android")
	# the missing-key path (the command line's `--render-thread`): no ProjectSettings warning, null
	var rt_src := FileAccess.get_file_as_string("res://scripts/core/render_thread.gd")
	var calls := rt_src.count("get_setting_with_override(")
	check(calls == 1 and rt_src.contains("if not ProjectSettings.has_setting(key):"),
		"RenderThread asks ProjectSettings only for a key it checked exists (%d call)" % calls)
	check(not RenderThread.describe().is_empty(), "RenderThread.describe() runs")
	# render_thread.ps1 writes / removes the feature-tagged key (a plain key would lose to the project's .android)
	var ps := FileAccess.get_file_as_string("res://tools/render_thread.ps1")
	check(ps.contains("driver/threads/thread_model.android=") and ps.contains("[switch]$Off") and ps.contains("[switch]$Default"),
		"tools/render_thread.ps1: -On / -Off write thread_model.android, -Default removes it")

# -- (2) ----------------------------------------------------------------------------------------------------------

class FakeTraffic extends TrafficPopulation:
	var steps: Array[float] = []
	func update(dt: float) -> void:
		steps.append(dt)

class FakeLights extends TrafficLights:
	var ticks := 0
	func advance(_dt: float) -> void:
		ticks += 1

func _traffic_per_frame() -> void:
	var pop := Population.new()
	pop.data = PopData.new()
	pop.lights = FakeLights.new()
	var tr := FakeTraffic.new()
	pop.traffic = tr
	root.add_child(tr)   # (can_process: in the tree)
	var tick := 1.0 / 72.0
	var was := Population.TRAFFIC_PER_TICK
	Population.TRAFFIC_PER_TICK = false
	# a 36 fps frame: two ticks, then the frame's process
	pop._physics_process_body(tick)
	pop._physics_process_body(tick)
	check(tr.steps.is_empty(), "per frame: no traffic step inside the ticks")
	pop._traffic_frame()
	check(tr.steps.size() == 1 and is_equal_approx(tr.steps[0], 2.0 * tick), "per frame: one step of the two ticks' time (%s)" % [tr.steps])
	# a frame with no tick (above 72 fps): nothing
	pop._traffic_frame()
	check(tr.steps.size() == 1, "per frame: a frame with no tick steps nothing")
	# 72 fps: one tick, one step of one tick
	pop._physics_process_body(tick)
	pop._traffic_frame()
	check(tr.steps.size() == 2 and is_equal_approx(tr.steps[1], tick), "per frame: at 72 fps one step of one tick")
	check((pop.lights as FakeLights).ticks == 3, "the traffic lights still advance every tick")
	# 18 fps with max_physics_steps 2 (the device's drive): the step is the physics time, not the frame's 55 ms
	pop._physics_process_body(tick)
	pop._physics_process_body(tick)
	pop._traffic_frame()
	check(is_equal_approx(tr.steps[2], 2.0 * tick), "per frame: below 36 fps the step follows the simulated time (2 ticks), not the wall clock")
	check(pop.traffic_steps == 3 and pop.traffic_ticks == 5, "counters: 3 steps over 5 ticks (%d / %d)" % [pop.traffic_steps, pop.traffic_ticks])
	# the switch back: once per tick
	Population.TRAFFIC_PER_TICK = true
	tr.steps.clear()
	pop._physics_process_body(tick)
	pop._physics_process_body(tick)
	pop._traffic_frame()
	check(tr.steps.size() == 2 and is_equal_approx(tr.steps[0], tick) and is_equal_approx(tr.steps[1], tick),
		"QC_TRAFFIC_PER_TICK=1: one step per tick, none in the frame")
	Population.TRAFFIC_PER_TICK = was
	tr.free()
	pop.free()

## The far cars' re-place rule (_drive: dist >= FAR_PLACE): per tick at the third tick, per frame at 2 ticks a frame
## every second frame (the same 3 ticks' time, rounded up to whole frames), at 1 tick a frame every third frame.
func _far_place() -> void:
	var tick := 1.0 / 72.0
	# [ticks a step, the steps a far car is re-placed at]
	for case in [[1, [3, 6, 9]], [2, [2, 4, 6, 8]]]:
		var dt := tick * int(case[0])
		var k := 0
		var acc := 0.0
		var placed: Array = []
		for step in range(1, 10):
			acc += dt
			k += 1
			if k >= 3 or acc >= TrafficPopulation.FAR_PLACE_S:
				placed.append(step)
				acc = 0.0
				k = 0
		check(placed == case[1], "far re-place at steps %s with %d tick(s) a step (want %s)" % [placed, case[0], case[1]])

# -- (3) ----------------------------------------------------------------------------------------------------------

const QuestEnv := preload("res://scripts/world/quest_environment.gd")
const ShadowCull := preload("res://scripts/world/shadow_cull.gd")

func _shadow_split() -> void:
	var env = QuestEnv.new()
	check(is_equal_approx(env.FAR_SHADOW_M, 150.0), "far split ends at 150 m (%s)" % env.FAR_SHADOW_M)
	check(is_equal_approx(env.QUEST_SHADOW_DISTANCE, 40.0), "near split ends at 40 m")
	var sun := DirectionalLight3D.new()
	sun.shadow_enabled = true
	env.sun = sun
	Engine.set_meta("quality", "high")
	env.apply_quest_budget()
	check(sun.directional_shadow_mode == DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS and is_equal_approx(sun.directional_shadow_max_distance, 150.0)
		and absf(sun.directional_shadow_split_1 - 40.0 / 150.0) < 0.001,
		"High: two splits, 40 / 150 m (max %s, split %s)" % [sun.directional_shadow_max_distance, sun.directional_shadow_split_1])
	var sc := ShadowCull.new()
	check(is_equal_approx(sc.range_m, 150.0), "ShadowCull's default range is the far split's")
	sc.free()
	sun.free()
	env.free()
	Engine.remove_meta("quality")

func _car_shadow_lod() -> void:
	var model := ""
	for m in ["tailgater", "asea"]:
		if FileAccess.file_exists("res://gamedata/vehicles/%s/manifest.json" % m) or DirAccess.dir_exists_absolute("res://gamedata/vehicles/" + m):
			model = m
			break
	if model == "":
		print("[test_perf72_high10] skip (3b): no converted vehicle")
		return
	var car := GtaVehicle.new()
	root.add_child(car)
	if not car.spawn(model):
		print("[test_perf72_high10] skip (3b): %s did not load" % model)
		car.free()
		return
	var m := car.model
	if not (m.body.has("hd") and m.body.has("med")):
		print("[test_perf72_high10] skip (3b): %s has no hd + med bodies" % model)
		car.free()
		return
	m.lod_override = "hd"
	var was := GtaVehicleModel.SHADOW_FROM_MED
	GtaVehicleModel.SHADOW_FROM_MED = true
	m.set_lod("hd")
	var hd := m.body["hd"] as MeshInstance3D
	var med := m.body["med"] as MeshInstance3D
	check(hd.visible and hd.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_OFF, "HD shown: the HD body casts no shadow")
	check(med.visible and med.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY, "HD shown: the med body casts, shadows only")
	check(m.shadow_body == "med", "shadow_body = med")
	for k in m.body:
		if k != "hd" and k != "med":
			check(not (m.body[k] as MeshInstance3D).visible, "HD shown: %s hidden" % k)
	m.set_lod("med")
	check(not hd.visible and med.visible and med.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_ON, "med shown: med draws and casts, HD hidden")
	m.set_lod("low")
	if m.body.has("low"):
		var low := m.body["low"] as MeshInstance3D
		check(low.visible and low.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_ON and not med.visible, "low shown: low casts, med hidden")
	m.set_lod("hd")
	GtaVehicleModel.SHADOW_FROM_MED = false
	m.set_lod("med")
	m.set_lod("hd")
	check(hd.visible and not med.visible, "QC_VEH_SHADOW_HD=1: HD shown alone")
	GtaVehicleModel.SHADOW_FROM_MED = was
	car.free()
	await process_frame
