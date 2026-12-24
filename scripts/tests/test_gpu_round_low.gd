extends SceneTree
## GPU round (low preset), FORMATS "GPU round (low preset)": the rules the round added, on synthetic data.
##   * streamer.cast_lod_levels(max_level, min_h): LOD cell units under min_h m tall do not cast; HD units, units
##     already casting, levels over max_level and units without bounds are left as they were.
##   * quest_environment.far_lod_cast_min_h(): 8 m on low, 0 on the other presets, a QC_TUNE value wins.
##   * quest_lights: the light volumes are hidden in full daylight only while no interior light is within reach
##     (_extra_in_reach), and the volume shader still reads the depth / screen textures (the reason for the rule).
## Run: Godot --headless --path . --script res://scripts/tests/test_gpu_round_low.gd

const Streamer := preload("res://scripts/world/streamer.gd")
const QuestEnv := preload("res://scripts/world/quest_environment.gd")
const QuestLights := preload("res://scripts/world/quest_lights.gd")

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

func _box(lo: Vector3, hi: Vector3) -> Array:
	return [lo.x, lo.y, lo.z, hi.x, hi.y, hi.z]

func _run() -> void:
	# --- flat LOD casters ---
	var s = Streamer.new()
	s.u_id = PackedStringArray(["c100", "c101", "c102", "c103", "s5c", "c104", "c105"])
	s.u_level = PackedByteArray([1, 2, 1, 3, 0, 1, 1])
	s.u_shadow = PackedByteArray([0, 0, 0, 0, 0, 1, 0])
	var a: Array = []
	a += _box(Vector3(0, 0, 0), Vector3(100, 2, 100))     # c100 flat road (2 m)
	a += _box(Vector3(0, 0, 0), Vector3(100, 30, 100))    # c101 tall block
	a += _box(Vector3(0, 10, 0), Vector3(100, 17.9, 100)) # c102 7.9 m: under 8
	a += _box(Vector3(0, 0, 0), Vector3(100, 1, 100))     # c103 level 3: not a far caster at all
	a += _box(Vector3(0, 0, 0), Vector3(10, 1, 10))       # s5c HD core: the pack's own flag
	a += _box(Vector3(0, 0, 0), Vector3(10, 1, 10))       # c104 already casting
	a += [NAN, NAN, NAN, NAN, NAN, NAN]                   # c105 no bounds: kept casting
	s.u_aabb = PackedFloat32Array(a)
	var n: int = s.cast_lod_levels(2, 8.0)
	check(n == 2, "min_h 8: two LOD units cast (the tall one and the one without bounds), got %d" % n)
	check(s.flat_skipped == 2, "two flat LOD units left out, got %d" % s.flat_skipped)
	check(s.u_shadow[0] == 0 and s.u_shadow[2] == 0, "flat units do not cast")
	check(s.u_shadow[1] == 1 and s.u_shadow[6] == 1, "the tall unit and the unit without bounds cast")
	check(s.u_shadow[3] == 0 and s.u_shadow[4] == 0 and s.u_shadow[5] == 1, "level 3, HD and already-casting units unchanged")
	s.u_shadow = PackedByteArray([0, 0, 0, 0, 0, 1, 0])
	n = s.cast_lod_levels(2)
	check(n == 4 and s.flat_skipped == 0, "min_h 0: every level 1-2 LOD unit casts as before (%d)" % n)
	s.free()
	# --- the preset's height ---
	var e = QuestEnv.new()
	Engine.set_meta("quality", "high")
	check(is_equal_approx(e.far_lod_cast_min_h(), QuestEnv.FAR_LOD_CAST_MIN_H_LOW), "low: flat casters out under %.0f m" % QuestEnv.FAR_LOD_CAST_MIN_H_LOW)
	for q in ["normal", "very_high", "ultra"]:
		Engine.set_meta("quality", q)
		check(e.far_lod_cast_min_h() == 0.0, "%s: every LOD caster kept" % q)
	# low sun: the normal bias ramps from FAR_SHADOW_NORMAL_BIAS (20 deg and up) to FAR_LOW_SUN_NORMAL_BIAS (8 and below)
	check(is_equal_approx(e.low_sun_normal_bias(56.0), e.FAR_SHADOW_NORMAL_BIAS), "noon sun: the far split's normal bias as before")
	check(is_equal_approx(e.low_sun_normal_bias(8.0), e.FAR_LOW_SUN_NORMAL_BIAS) and is_equal_approx(e.low_sun_normal_bias(2.0), e.FAR_LOW_SUN_NORMAL_BIAS), "sun at 8 deg and lower: the low-sun bias")
	check(is_equal_approx(e.low_sun_normal_bias(14.0), (e.FAR_SHADOW_NORMAL_BIAS + e.FAR_LOW_SUN_NORMAL_BIAS) * 0.5), "14 deg: halfway")
	e.FAR_LOD_CAST_MIN_H = 3.0
	check(is_equal_approx(e.far_lod_cast_min_h(), 3.0), "a QC_TUNE value wins on every preset")
	e.free()
	# --- daytime light volumes ---
	var l = QuestLights.new()
	l.extra_lights = []
	check(not l._extra_in_reach(Vector3.ZERO), "no interior light: the volumes may hide by day")
	l.extra_lights = [{"pos": [200.0, 0.0, 0.0], "falloff": 4.0}]
	check(not l._extra_in_reach(Vector3.ZERO), "an interior light 200 m away: still hidden")
	l.extra_lights = [{"pos": [60.0, 0.0, 0.0], "falloff": 4.0}]
	check(l._extra_in_reach(Vector3.ZERO), "an interior light 60 m away: the volumes stay (drawn at full strength by day)")
	check(l.VOL_DAY_OFF and l.LIGHTS_SPREAD, "day-off and the spread update are on by default")
	l.free()
	var code: String = (load("res://scripts/world/shaders/quest_light_volume.gdshader") as Shader).code
	check(code.contains("hint_depth_texture") and code.contains("hint_screen_texture"),
		"the volume shader reads the depth / screen textures (one in view splits the Mobile renderer's pass)")
	print("test_gpu_round_low: %s (%d failed)" % ["PASS" if fails == 0 else "FAIL", fails])
	quit(1 if fails > 0 else 0)
