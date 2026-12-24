extends SceneTree
## Headless checks of the perf integration (11-10; converter/FORMATS.md "Perf integration (11-10)"):
## * the defaults: what the player can see or meet stays off unless asked for (the GPU governor, the mono far field,
##   ThreadTune's priorities, the detail radii at speed, the collision corridor); the collision height rule is on;
## * `--engine-set=` / `--meta-dynres=` (scripts/core/qc_env.gd): the three engine settings by their short names,
##   clamped; anything else refused; `--meta-dynres=` only on an engine with patch 0021's marker; the GPU governor
##   takes the render region when the plugin's region is not taken;
## * project.godot ships the engine patches' settings at their authors' values (0018: 64, 0019: 8192, 0020: true);
## * with the qc18 editor (the markers present): the engine's settings exist with those values.
## Run: Godot --headless --path . --script res://scripts/core/tests/test_perf_int_1110.gd

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	await process_frame
	var QE: GDScript = load("res://scripts/core/qc_env.gd")
	var Gov: GDScript = load("res://scripts/core/gpu_governor.gd")
	var TT: GDScript = load("res://scripts/core/thread_tune.gd")
	var St: GDScript = load("res://scripts/world/streamer.gd")
	# the defaults
	check(Gov.get_script_constant_map()["DEFAULT_WITH_LOCK"] == false, "default: the GPU governor is off under Frame Pacing (--gpu-governor turns it on)")
	check(is_equal_approx(float(Gov.get_script_constant_map()["MONO_WITH_LOCK_M"]), 100.0), "default: the mono far field at 100 m under Frame Pacing (user 11-13; --mono-far=0 turns it off)")
	if OS.get_environment("QC_THREAD_PRIO") != "1":
		check(TT.get("ON") == false, "default: ThreadTune sets no priorities (QC_THREAD_PRIO=1 turns it on)")
	if OS.get_environment("QC_SPEED_RADII") != "1":
		check(St.get("speed_radii") == false, "default: the detail radii do not follow the speed (QC_SPEED_RADII=1)")
	if OS.get_environment("QC_COL_CORRIDOR") != "1":
		check(St.get("col_corridor") == false, "default: no collision corridor at speed (QC_COL_CORRIDOR=1)")
	if OS.get_environment("QC_OLD_COL_REACH") != "1":
		check(St.get("col_reach") == true, "default: the collision height rule is on (QC_OLD_COL_REACH=1 turns it off)")
	# the arguments
	var k_inline := "physics/3d/solver/qc_inline_group_max"
	var k_wake := "rendering/driver/threads/qc_wake_bytes"
	var k_binds := "rendering/limits/skeleton/qc_skip_unchanged_binds"
	var k_dr: String = QE.get_script_constant_map()["DYNRES_SETTING"]
	var k_mark: String = QE.get_script_constant_map()["DYNRES_MARK"]
	var before := {}
	for k: String in [k_inline, k_wake, k_binds, k_dr]:
		before[k] = ProjectSettings.get_setting(k, null)
	var pg := FileAccess.get_file_as_string("res://project.godot")
	check(pg.contains("3d/solver/qc_inline_group_max=64") and pg.contains("driver/threads/qc_wake_bytes=8192") and pg.contains("limits/skeleton/qc_skip_unchanged_binds=true"),
		"project.godot ships 0018 / 0019 / 0020 at their authors' values (64, 8192, true)")
	check(int(before[k_inline]) == 64 and int(before[k_wake]) == 8192 and before[k_binds] == true, "the settings read 64 / 8192 / true (%s / %s / %s)" % [str(before[k_inline]), str(before[k_wake]), str(before[k_binds])])
	check(not pg.contains("dynamic_resolution") and not pg.contains("qc_wrapper_render_region"), "project.godot leaves the dynamic resolution alone (the plugin's default)")
	(QE.get("engine_applied") as Dictionary).clear()
	QE.set("engine_refused", PackedStringArray())
	var n: int = QE.call("apply_engine", PackedStringArray(["--engine-set=inline=0,wake=0,binds=0", "--other=1"]))
	check(n == 3 and int(ProjectSettings.get_setting(k_inline)) == 0 and int(ProjectSettings.get_setting(k_wake)) == 0 and ProjectSettings.get_setting(k_binds) == false,
		"--engine-set=inline=0,wake=0,binds=0: the three settings at stock")
	n = QE.call("apply_engine", PackedStringArray(["--engine-set=inline=99999,wake=4096,binds=1"]))
	check(n == 3 and int(ProjectSettings.get_setting(k_inline)) == 4096 and int(ProjectSettings.get_setting(k_wake)) == 4096 and ProjectSettings.get_setting(k_binds) == true,
		"values clamped to their ranges; binds=1 is a bool")
	QE.set("engine_refused", PackedStringArray())
	n = QE.call("apply_engine", PackedStringArray(["--engine-set=rendering/anything=1,wake=x,inline", "--meta-dynres=2"]))
	check(n == 0 and (QE.get("engine_refused") as PackedStringArray).size() == 4, "another name, a non-number, a bare word and --meta-dynres=2 are refused (%s)" % str(QE.get("engine_refused")))
	QE.set("engine_refused", PackedStringArray())
	var has_mark := ProjectSettings.has_setting(k_mark)
	n = QE.call("apply_engine", PackedStringArray(["--meta-dynres=0"]))
	if has_mark:
		check(n == 1 and ProjectSettings.get_setting(k_dr) == false, "--meta-dynres=0 on an engine with patch 0021: the wrappers' render region is not taken")
		n = QE.call("apply_engine", PackedStringArray(["--meta-dynres=1"]))
		check(n == 1 and ProjectSettings.get_setting(k_dr) == true, "--meta-dynres=1: taken again (the plugin's behaviour)")
	else:
		check(n == 0 and (QE.get("engine_refused") as PackedStringArray).size() == 1 and not ProjectSettings.has_setting(k_dr),
			"--meta-dynres=0 on an engine without patch 0021: refused, nothing set")
		print("SKIP --meta-dynres on the patched engine: this editor has no patch 0021 (run with the qc18 editor)")
	# the governor's reading: without an OpenXR session nothing owns the region; the rule itself by source
	check(Gov.call("runtime_dr") == false, "GPU governor: no runtime dynamic resolution without an OpenXR session")
	var gsrc := FileAccess.get_file_as_string("res://scripts/core/gpu_governor.gd")
	check(gsrc.contains("bool(ProjectSettings.get_setting(RUNTIME_DR, true))") and gsrc.contains("and bool(ProjectSettings.get_setting(RUNTIME_DR_TAKEN, true))"),
		"GPU governor: the plugin owns the region only while its setting is on AND its region is taken")
	# the engine's own defaults (the qc18 editor: every marker present)
	if has_mark and ProjectSettings.has_setting("xr/openxr/qc_render_region_patch"):
		check(int(ProjectSettings.get_setting("xr/openxr/qc_wrapper_region_patch")) == 21, "engine: patch 0021's marker")
		check(before[k_dr] == true, "engine: xr/openxr/qc_wrapper_render_region defaults to true (stock)")
	else:
		print("SKIP engine markers: not the qc18 editor")
	var line: String = load("res://scripts/core/game.gd").call("engine_line")
	check(line.begins_with("[game] engine: qc_inline_group_max=") and line.contains("qc_wake_bytes=") and line.contains("qc_skip_unchanged_binds=") and line.contains("dynamic_resolution="),
		"the log's engine line names every switch (%s)" % line)
	# `--mono-far=` without the governor while SpaceWarp still reads on at launch (headset session sA: it stayed off):
	# asked for again once SpaceWarp is off. (The marker is set here when this renderer has none: headless.)
	var SW: GDScript = load("res://scripts/core/space_warp.gd")
	var mark: String = Gov.get_script_constant_map()["MONO_MARK"]
	var had_mark := ProjectSettings.has_setting(mark)
	if not had_mark:
		ProjectSettings.set_setting(mark, 15)
	var sw0: bool = SW.get("active")
	SW.set("active", true)
	Gov.call("apply_mono_rest", PackedStringArray(["--mono-far=50"]), 45)
	check(str(Gov.get("_mono_said")) == "[mono_far] off" and Gov.get("_mono_retry") == true, "mono far asked while SpaceWarp reads on: off for now, a retry waiting")
	SW.set("active", false)
	await create_timer(1.3).timeout
	check(str(Gov.get("_mono_said")) == "[mono_far] split 50 m" and Gov.get("_mono_retry") == false
		and is_equal_approx(float(ProjectSettings.get_setting("rendering/qc_mono_far_split", -1.0)), 50.0), "SpaceWarp off: the split is set (%s)" % str(Gov.get("_mono_said")))
	Gov.call("apply_mono_rest", PackedStringArray(["--mono-far=0"]), 45)
	SW.set("active", sw0)
	if not had_mark:
		ProjectSettings.set_setting(mark, null)
	for k: String in before:
		if before[k] != null:
			ProjectSettings.set_setting(k, before[k])
	print("[test_perf_int_1110] %d failure(s)" % fails)
	quit(1 if fails > 0 else 0)
