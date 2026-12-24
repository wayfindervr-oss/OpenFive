extends SceneTree
## Stability round 21: the file log's repeated-error limit and stuck-loop detection (scripts/core/file_log.gd). The
## 10-26 18:30 headset session logged 17,742 copies of two SelfList errors with backtraces in 1.5 s (the 8 MB cap)
## from an endless engine loop. Synthetic errors, fed straight to a logger writing a temp file.
##   Godot --headless --path . --script res://scripts/tests/test_file_log_repeat.gd

const FileLog := preload("res://scripts/core/file_log.gd")

var fails := 0

func check(ok: bool, what: String) -> void:
	print(("ok   " if ok else "FAIL ") + what)
	if not ok:
		fails += 1

func _err(lg, line: int) -> void:
	var bts: Array[ScriptBacktrace] = []
	lg._log_error("remove", "./core/templates/self_list.h", line, "p_elem->_root != this",
		"Condition \"p_elem->_root != this\" is true.", false, 0, bts)

func _initialize() -> void:
	var path := ProjectSettings.globalize_path("user://test_file_log_repeat.log")
	var lg = FileLog.new()
	lg.path = path
	lg._file = FileAccess.open(path, FileAccess.WRITE)
	lg._t0 = Time.get_ticks_msec()
	lg.stuck_exit = false
	# 1. a burst of one error: REPEAT_MAX written, the rest counted
	for i in 1000:
		_err(lg, 80)
	_err(lg, 46)   # another error is written on its own
	lg._log_message("a line after the burst", false)
	# 2. the window ends: the writer's pass writes the summary
	for k in lg._repeat:
		lg._repeat[k][0] = Time.get_ticks_msec() - FileLog.REPEAT_WINDOW_MS - 1
	lg._summaries()
	# 3. stuck: the same error STUCK_COUNT times within one frame for STUCK_MS
	var t0 := Time.get_ticks_msec()
	var n := 0
	while Time.get_ticks_msec() - t0 < FileLog.STUCK_MS + 200 or n < FileLog.STUCK_COUNT:
		_err(lg, 80)
		n += 1
	lg.stop()
	var text := FileAccess.get_file_as_string(path)
	var full := text.count("   at: remove (./core/templates/self_list.h:80)")
	check(full <= FileLog.REPEAT_MAX * 2 + 1 and full >= FileLog.REPEAT_MAX, "a repeated error is written %d..%d times, not 1000+%d (%d)" % [
		FileLog.REPEAT_MAX, FileLog.REPEAT_MAX * 2, n, full])
	check(text.contains("self_list.h:46"), "another error still written")
	check(text.contains("a line after the burst"), "lines after the burst still written")
	check(text.contains("repeating, further copies counted"), "the limit says so")
	check(text.contains("%d more in the last" % (1000 - FileLog.REPEAT_MAX)), "the window's summary counts the rest (%d)" % (1000 - FileLog.REPEAT_MAX))
	check(text.contains("STUCK:") and text.contains("left running"), "an endless error loop within one frame is called stuck")
	check(text.length() < 64 * 1024, "the log stays small (%d bytes)" % text.length())
	print("PASS" if fails == 0 else "FAILED (%d)" % fails)
	quit(1 if fails > 0 else 0)
