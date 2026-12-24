extends SceneTree
## Shadow acne (11-11), FORMATS "Shadow acne (11-11)": the sun's biases on the headset presets with the far split.
##   * far_bias_filter_scale: the constant bias follows the soft filter's radius (hard x2, very low x1.33, low and
##     medium x1); QC_OLD_SHADOW_BIAS_FILTER=1: x1.
##   * _low_sun_bias: the atlas scale, the filter scale and the low-sun normal ramp hold together while the sun moves
##     and while the pause menu changes the atlas or the filter (neither overwrites the other).
##   * the user's settings (atlas 1024, filter 0) give the constant bias the 2048 / filter 2 tuning has, in texels.
## Run: Godot --headless --path . --script res://scripts/tests/test_shadow_acne_1111.gd

const QuestEnv := preload("res://scripts/world/quest_environment.gd")

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

## Godot's constant bias in texels of the split (light_storage.cpp: bias / 100 x depth range x blur x filter radius;
## the range is 2 x radius (+ the pancake, left out), the texel 2 x radius / atlas)
func _texels(bias: float, atlas: int, blur: float, filter: int) -> float:
	return bias / 100.0 * float(atlas) * blur * QuestEnv.SHADOW_FILTER_RADIUS[filter]

func _run() -> void:
	OS.set_environment("QC_OLD_SHADOW_BIAS_FILTER", "")
	OS.set_environment("QC_OLD_SHADOW_BIAS_ATLAS", "")
	var e = QuestEnv.new()
	check(is_equal_approx(e.far_bias_filter_scale(0), 2.0), "hard filter: the constant bias x2")
	check(is_equal_approx(e.far_bias_filter_scale(1), 2.0 / 1.5), "very low filter (High): x1.33")
	check(is_equal_approx(e.far_bias_filter_scale(2), 1.0) and is_equal_approx(e.far_bias_filter_scale(3), 1.0), "low and medium filters: as tuned")
	check(is_equal_approx(e.far_bias_filter_scale(-1), 1.0) and is_equal_approx(e.far_bias_filter_scale(9), 1.0), "an unknown filter: x1")
	OS.set_environment("QC_OLD_SHADOW_BIAS_FILTER", "1")
	check(is_equal_approx(e.far_bias_filter_scale(0), 1.0), "QC_OLD_SHADOW_BIAS_FILTER=1: as before")
	OS.set_environment("QC_OLD_SHADOW_BIAS_FILTER", "")
	# the user's settings against the tuned configuration, in texels
	var tuned := _texels(e.far_bias_for_atlas(2048) * e.far_bias_filter_scale(2), 2048, e.FAR_SHADOW_BLUR, 2)
	var user := _texels(e.far_bias_for_atlas(1024) * e.far_bias_filter_scale(0), 1024, e.FAR_SHADOW_BLUR, 0)
	var high := _texels(e.far_bias_for_atlas(1024) * e.far_bias_filter_scale(1), 1024, e.FAR_SHADOW_BLUR, 1)
	check(is_equal_approx(user, tuned), "atlas 1024 + filter 0: the tuned constant bias in texels (%.2f against %.2f)" % [user, tuned])
	check(is_equal_approx(high, tuned), "atlas 1024 + filter 1 (High): the same (%.2f)" % high)
	# --- the sun's biases at run time ---
	var sun := DirectionalLight3D.new()
	sun.shadow_enabled = true
	sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS
	e.sun = sun
	Engine.set_meta("quality", "normal")
	Engine.set_meta(&"qc_shadow_atlas", 1024)
	Engine.set_meta(&"qc_shadow_filter", 0)
	e.sun_bearing_elevation = [200.0, 50.0]
	sun.shadow_bias = e.FAR_SHADOW_BIAS
	sun.shadow_normal_bias = e.FAR_SHADOW_NORMAL_BIAS
	e._low_sun_bias()
	var want: float = e.FAR_SHADOW_BIAS * 2.0 * 2.0
	check(is_equal_approx(sun.shadow_bias, want), "1024 / filter 0: constant bias %.2f (got %.3f)" % [want, sun.shadow_bias])
	check(is_equal_approx(sun.shadow_normal_bias, e.low_sun_normal_bias(50.0)), "sun at 50 deg: normal bias %.2f" % sun.shadow_normal_bias)
	# the sun steps down: the normal bias follows, the constant bias stays
	for el in [30.0, 19.0, 14.0, 8.0, 3.0]:
		e.sun_bearing_elevation = [250.0, el]
		e._low_sun_bias()
		check(is_equal_approx(sun.shadow_normal_bias, e.low_sun_normal_bias(el)) and is_equal_approx(sun.shadow_bias, want),
			"sun at %.0f deg: normal %.2f, constant %.3f" % [el, sun.shadow_normal_bias, sun.shadow_bias])
	check(is_equal_approx(sun.shadow_normal_bias, e.FAR_LOW_SUN_NORMAL_BIAS), "3 deg: the low-sun normal bias")
	# the pause menu's Shadow Softness and Shadow Quality change under a low sun: each scale follows, the ramp stays
	Engine.set_meta(&"qc_shadow_filter", 2)
	e._low_sun_bias()
	check(is_equal_approx(sun.shadow_bias, e.FAR_SHADOW_BIAS * 2.0) and is_equal_approx(sun.shadow_normal_bias, e.FAR_LOW_SUN_NORMAL_BIAS),
		"filter 2 at 1024: constant %.3f, normal kept" % sun.shadow_bias)
	Engine.set_meta(&"qc_shadow_atlas", 2048)
	e._low_sun_bias()
	check(is_equal_approx(sun.shadow_bias, e.FAR_SHADOW_BIAS), "filter 2 at 2048: the tuned %.3f" % sun.shadow_bias)
	Engine.set_meta(&"qc_shadow_filter", 0)
	e._low_sun_bias()
	check(is_equal_approx(sun.shadow_bias, e.FAR_SHADOW_BIAS * 2.0), "filter 0 at 2048: %.3f" % sun.shadow_bias)
	# the desktop fidelity preset is left alone
	Engine.set_meta("quality", "ultra")
	Engine.set_meta(&"qc_shadow_atlas", 1024)
	sun.shadow_bias = 0.05
	e._low_sun_bias()
	check(is_equal_approx(sun.shadow_bias, 0.05), "ultra: untouched")
	sun.free()
	e.free()
	print("test_shadow_acne_1111: %s" % ("PASS" if fails == 0 else "FAIL (%d)" % fails))
	quit(1 if fails > 0 else 0)
