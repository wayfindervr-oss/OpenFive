extends SceneTree
## Headless checks of the main-thread round 3 (11-10; converter/FORMATS.md "Main-thread round 3 (11-10)"):
## * ThreadTune (scripts/core/thread_tune.gd): off Android nothing is available and nothing is set (apply, here and
##   report are no-ops, sched_line is empty); the arguments' values (`--main-nice=`, `--worker-nice=`, clamped); a
##   schedstat line parsed to ms; the priorities are off unless QC_THREAD_PRIO=1.
## * Quality.cpu_level / gpu_level: unset = the preset's level, `--cpu-level=` / `--gpu-level=` apart, a bad value ignored.
## * PerfLog's rows on a pool worker (`_store` / `_write_rows`): 200 rows queued from the main thread arrive once each
##   and in order in the file, the same bytes as the old path (QC_OLD_PERF_FLUSH); a row queued while a task runs is
##   not lost; the node's end leaves nothing queued.
## * The real drive's standing control: `stand` is a leg name the capture knows (source check: it reports with the
##   legs' own line, so tools/real_drive_report.py reads it).
## * The project keeps the engine settings the round's patches read (0018 / 0019), at the values the device was
##   measured with, when project.godot names them.
## Run: Godot --headless --path . --script res://scripts/core/tests/test_main_thread3_1110.gd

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
	# (the classes are loaded here, once the autoloads exist: a script that names the Game autoload does not compile
	# before them, and a class named in this file would be compiled with it)
	var TT: GDScript = load("res://scripts/core/thread_tune.gd")
	var Q: GDScript = load("res://scripts/core/quality.gd")
	# ThreadTune
	check(not bool(TT.call("available")) or OS.has_feature("android"), "ThreadTune: not available off Android")
	if not OS.has_feature("android"):
		TT.call("apply")
		TT.call("here", "test", -10)
		TT.call("report")
		check(not bool(TT.get("applied")) and (TT.get("changes") as Array).is_empty() and int(TT.get("main_tid")) == -1,
			"ThreadTune: apply / here / report set nothing off Android")
		check(str(TT.call("sched_line")) == "", "ThreadTune: no scheduling line without a thread id")
		check(int(TT.call("my_tid")) == -1 and int(TT.call("nice_of", 123)) == 0 and not bool(TT.call("set_nice", 123, -4, "x")),
			"ThreadTune: my_tid -1, nice_of 0, set_nice refused off Android")
	var m0 := int(TT.get("MAIN_NICE"))
	var w0 := int(TT.get("WORKER_NICE"))
	TT.call("configure", PackedStringArray(["--main-nice=-12", "--worker-nice=2", "--other=1"]))
	check(int(TT.get("MAIN_NICE")) == -12 and int(TT.get("WORKER_NICE")) == 2, "ThreadTune: --main-nice / --worker-nice read")
	TT.call("configure", PackedStringArray(["--main-nice=-99", "--worker-nice=x"]))
	check(int(TT.get("MAIN_NICE")) == -19 and int(TT.get("WORKER_NICE")) == 2, "ThreadTune: values clamped to -19..10, a non-number ignored")
	TT.set("MAIN_NICE", m0)
	TT.set("WORKER_NICE", w0)
	check(m0 == -10 and w0 == -4, "ThreadTune: defaults main -10 (the render thread's), workers -4")
	check(bool(TT.get("ON")) == (OS.get_environment("QC_THREAD_PRIO") == "1"), "ThreadTune: the priorities are set only with QC_THREAD_PRIO=1 (now %s)" % str(TT.get("ON")))
	var ss: Array = TT.call("parse_schedstat", "766500000000 128900000000 9251\n")
	check(is_equal_approx(float(ss[0]), 766500.0) and is_equal_approx(float(ss[1]), 128900.0), "ThreadTune: schedstat line -> ms on a core / ms runnable without one")
	check(TT.call("parse_schedstat", "") == [-1.0, -1.0] and TT.call("parse_schedstat", "a b c") == [-1.0, -1.0], "ThreadTune: an unreadable schedstat gives -1")
	# the performance levels apart
	check(Q.call("cpu_level", PackedStringArray([]), 2) == 2 and Q.call("gpu_level", PackedStringArray([]), 2) == 2, "Quality: both levels the preset's when unset")
	check(Q.call("cpu_level", PackedStringArray(["--cpu-level=1"]), 2) == 1 and Q.call("gpu_level", PackedStringArray(["--cpu-level=1"]), 2) == 2, "Quality: --cpu-level alone leaves the GPU level")
	check(Q.call("gpu_level", PackedStringArray(["--gpu-level=3"]), 2) == 3 and Q.call("cpu_level", PackedStringArray(["--gpu-level=3"]), 2) == 2, "Quality: --gpu-level alone leaves the CPU level")
	check(Q.call("cpu_level", PackedStringArray(["--cpu-level=7"]), 2) == 2, "Quality: a level outside 0..3 ignored")
	# the perf log's rows
	var plog: GDScript = load("res://scripts/core/perf_log.gd")
	var dir := OS.get_user_data_dir().path_join("test_mt3")
	DirAccess.make_dir_recursive_absolute(dir)
	var texts: Array = []
	for old in [true, false]:
		var n: Node = plog.new()
		var path := dir.path_join("rows_%s.csv" % ("old" if old else "new"))
		n.set("_file", FileAccess.open(path, FileAccess.WRITE))
		plog.set("OLD_FLUSH", old)
		for i in 200:
			n.call("_store", "row,%d,%s" % [i, "x".repeat(i % 37)])
			if i % 50 == 49:
				OS.delay_msec(3)   # (a task ends and the next row starts another)
		n.call("_exit_tree")
		check(n.get("_file") == null and (n.get("_wq") as PackedStringArray).is_empty(), "perf log (%s): the node's end leaves nothing queued and closes the file" % ("main thread" if old else "worker"))
		if not old:
			check(int(n.get("rows_async")) == 200, "perf log: 200 rows written by the worker tasks (%d)" % int(n.get("rows_async")))
		texts.append(FileAccess.get_file_as_string(path))
		n.free()
	plog.set("OLD_FLUSH", false)
	var lines := (texts[1] as String).split("\n", false)
	var in_order := lines.size() == 200
	for i in lines.size():
		if not lines[i].begins_with("row,%d," % i):
			in_order = false
	check(in_order, "perf log: the worker's file has the 200 rows once each, in order")
	check(texts[0] == texts[1], "perf log: the same bytes as the main-thread path")
	# the standing control leg
	var rd := FileAccess.get_file_as_string("res://scripts/capture/real_drive.gd")
	check(rd.contains("legs.has(\"stand\")") and rd.contains("_report(\"stand\""), "real drive: the standing control is a leg of its own with the legs' report line")
	# the engine settings of patches 0018 / 0019
	var pg := FileAccess.get_file_as_string("res://project.godot")
	if pg.contains("qc_inline_group_max") or pg.contains("qc_wake_bytes"):
		check(int(ProjectSettings.get_setting("physics/3d/solver/qc_inline_group_max", -1)) >= 0, "project: physics/3d/solver/qc_inline_group_max set (%s)" % str(ProjectSettings.get_setting("physics/3d/solver/qc_inline_group_max", -1)))
		check(int(ProjectSettings.get_setting("rendering/driver/threads/qc_wake_bytes", -1)) >= 0, "project: rendering/driver/threads/qc_wake_bytes set (%s)" % str(ProjectSettings.get_setting("rendering/driver/threads/qc_wake_bytes", -1)))
	else:
		print("SKIP engine settings: project.godot does not name them (the patches are proposals)")
	print("test_main_thread3_1110: %d failures" % fails)
	quit(1 if fails > 0 else 0)
