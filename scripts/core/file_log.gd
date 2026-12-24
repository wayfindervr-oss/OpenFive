extends Logger
## Perf round 10: the game's own log file. Release builds do not route print / push_error / push_warning to
## logcat, so the headset's sessions had no game log. Every message and error the engine logs (prints, warnings,
## errors with their script backtraces) is appended to
##   headset: /sdcard/Android/data/com.questcity.game/files/logs/session_<yyyymmdd_hhmmss>.log
##   desktop: user://qc_logs/session_<...>.log
## Pull with `adb pull /sdcard/Android/data/com.questcity.game/files/logs`. On by default; `--no-file-log` off.
## Capped at MAX_BYTES a session (a last line says so), the newest KEEP sessions kept. Lines are buffered and
## flushed every FLUSH_MS, at once for an error, and at exit; the engine calls loggers from any thread (a mutex).

const DEVICE_DIR := "/sdcard/Android/data/com.questcity.game/files/logs"
const MAX_BYTES := 8 * 1024 * 1024
const KEEP := 8
const FLUSH_MS := 1000

static var instance: Logger   ## (this script; no class_name: Game preloads it before the class cache would know it)
var path := ""
var _file: FileAccess
var _mutex := Mutex.new()
var _bytes := 0
var _capped := false
var _last_flush := 0
var _t0 := 0

## Installs the logger (once). Returns the log path, "" when off or not writable.
static func install(args: PackedStringArray) -> String:
	if instance != null:
		return instance.get("path")
	if "--no-file-log" in args:
		return ""
	var dir := DEVICE_DIR if OS.has_feature("android") else ProjectSettings.globalize_path("user://qc_logs")
	DirAccess.make_dir_recursive_absolute(dir)
	_rotate(dir)
	var d := Time.get_datetime_dict_from_system()
	var p := dir.path_join("session_%04d%02d%02d_%02d%02d%02d.log" % [d["year"], d["month"], d["day"], d["hour"], d["minute"], d["second"]])
	var f := FileAccess.open(p, FileAccess.WRITE)
	if f == null:
		return ""
	var lg = new()
	lg.path = p
	lg._file = f
	lg._t0 = Time.get_ticks_msec()
	lg._write("[file_log] %s %s, %s %s, args %s" % [ProjectSettings.get_setting("application/config/name", ""),
		Engine.get_version_info().get("string", ""), OS.get_name(), OS.get_model_name(), " ".join(args)], true)
	instance = lg
	OS.add_logger(lg)
	return p

## The oldest sessions beyond KEEP - 1 go (the new one makes KEEP).
static func _rotate(dir: String) -> void:
	var files := Array(DirAccess.get_files_at(dir)).filter(func(n: String) -> bool: return n.begins_with("session_") and n.ends_with(".log"))
	files.sort()
	while files.size() > KEEP - 1:
		DirAccess.remove_absolute(dir.path_join(files.pop_front()))

func _log_message(message: String, error: bool) -> void:
	_write(message.trim_suffix("\n"), error)

func _log_error(function: String, file: String, line: int, code: String, rationale: String, _editor_notify: bool,
		error_type: int, script_backtraces: Array[ScriptBacktrace]) -> void:
	var kind: String = ["ERROR", "WARNING", "SCRIPT ERROR", "SHADER ERROR"][clampi(error_type, 0, 3)]
	var what := rationale if not rationale.is_empty() else code
	var key := "%s|%s:%d|%s" % [function, file, line, what]
	if not _admit(key, "%s: %s at %s (%s:%d)" % [kind, what, function, file, line]):
		return
	var msg := "%s: %s" % [kind, what]
	msg += "\n   at: %s (%s:%d)" % [function, file, line]
	for bt in script_backtraces:
		if bt != null and not bt.is_empty():
			msg += "\n" + bt.format(3)
	_write(msg, error_type != 1)

## Stability round 21 (the 10-26 18:30 headset session: 17,742 identical SelfList errors in 1.5 s, each with its script
## backtrace, filled the 8 MB cap and nothing after them was logged). The same error (function, file, line, text) is
## written REPEAT_MAX times per REPEAT_WINDOW_MS; the rest are counted and summarised in one line when the window
## ends (the writer thread writes the summary even if the thread raising them never returns).
## That session's freeze itself was an endless engine loop raising those errors (scripts/core/render_free.gd: the
## renderer's material update list corrupted), which no logger can end. When one error repeats STUCK_COUNT times
## within one process frame for STUCK_MS, the frame cannot be making progress: the log says so, is flushed, and the
## game exits with OS.crash (a crash report and the Quest home) instead of a frozen headset. QC_STUCK_EXIT=0: logs
## only.
const REPEAT_MAX := 20
const REPEAT_WINDOW_MS := 10000
const STUCK_COUNT := 5000
const STUCK_MS := 3000
var stuck_exit := OS.get_environment("QC_STUCK_EXIT") != "0"
var _repeat := {}   # key -> [window start ms, count in window, label, frame, count in frame, frame start ms]
var _stuck_said := false

func _admit(key: String, label: String) -> bool:
	var now := Time.get_ticks_msec()
	var frame := Engine.get_process_frames()
	_mutex.lock()
	var r: Array = _repeat.get(key, [])
	if r.is_empty():
		r = [now, 0, label, frame, 0, now]
		_repeat[key] = r
		if _repeat.size() > 512:
			_repeat.clear()   # (bounded: summaries of the dropped keys are lost, not the errors)
			_repeat[key] = r
	if now - int(r[0]) >= REPEAT_WINDOW_MS:
		_summary_locked(r)
		r[0] = now
		r[1] = 0
	r[1] = int(r[1]) + 1
	if int(r[3]) != frame:
		r[3] = frame
		r[4] = 0
		r[5] = now
	r[4] = int(r[4]) + 1
	var admit := int(r[1]) <= REPEAT_MAX
	var stuck := int(r[4]) >= STUCK_COUNT and now - int(r[5]) >= STUCK_MS and not _stuck_said
	if stuck:
		_stuck_said = true
	_mutex.unlock()
	if int(r[1]) == REPEAT_MAX + 1:
		_write("[file_log] %s: repeating, further copies counted (a summary every %d s)" % [label, REPEAT_WINDOW_MS / 1000], false)
	if stuck:
		_write("[file_log] STUCK: %s raised %d times in one frame over %.1f s: the engine is in an endless loop (the frame "
			% [label, int(r[4]), (now - int(r[5])) / 1000.0] + "never ends; see scripts/core/render_free.gd). %s"
			% ("Exiting." if stuck_exit else "QC_STUCK_EXIT=0: left running."), true)
		flush()
		if stuck_exit:
			OS.crash("QuestCity: main thread stuck in an engine error loop: " + label)
	return admit

## (under the mutex) the window's suppressed copies of one error, as one line.
func _summary_locked(r: Array) -> void:
	if int(r[1]) > REPEAT_MAX:
		_queue_line_locked("[file_log] %s: %d more in the last %.1f s (not written)" % [r[2], int(r[1]) - REPEAT_MAX,
			(Time.get_ticks_msec() - int(r[0])) / 1000.0])

## The writer thread's pass over the windows that ended (a thread stuck raising errors writes no summary itself).
func _summaries() -> void:
	var now := Time.get_ticks_msec()
	_mutex.lock()
	for k in _repeat:
		var r: Array = _repeat[k]
		if now - int(r[0]) >= REPEAT_WINDOW_MS and int(r[1]) > REPEAT_MAX:
			_summary_locked(r)
			r[0] = now
			r[1] = 0
	_mutex.unlock()

## Perf round 11 (10-20 headset: "other 27 (flush 25)", "flush 39": the file writes and flushes took 25-40 ms inside
## frames, and every error flushed at once): _write only queues the line (under the mutex); a writer thread stores
## the queue every WRITER_MS and flushes it every FLUSH_MS, at once (within WRITER_MS) after an error. flush() (Game at
## exit, focus loss, pause, a crash notification, a memory warning) drains and flushes on the caller's thread.
const WRITER_MS := 20
var _queue := PackedStringArray()
var _urgent := false
var _quit := false
var _thread: Thread

func _write(text: String, now: bool) -> void:
	_mutex.lock()
	_queue_line_locked(text)
	if now:
		_urgent = true
	var start := _thread == null and _file != null and not _quit
	var sync := _quit
	if start:
		_thread = Thread.new()
	_mutex.unlock()
	if start:
		_thread.start(_writer, Thread.PRIORITY_LOW)
	elif sync:
		_drain(false)   # (the writer stopped: Game is going; written here)

## (under the mutex) one line queued, within the cap.
func _queue_line_locked(text: String) -> void:
	if _file == null or _capped:
		return
	var line := "%9.3f %s" % [(Time.get_ticks_msec() - _t0) / 1000.0, text]
	if _bytes + line.length() + 1 > MAX_BYTES:
		_capped = true
		_queue.append("[file_log] %d bytes: capped, nothing more is written this session" % _bytes)
		_urgent = true
	else:
		_bytes += line.length() + 1
		_queue.append(line)

func _writer() -> void:
	while true:
		OS.delay_msec(WRITER_MS)
		_mutex.lock()
		var quit := _quit
		_mutex.unlock()
		_summaries()
		_drain(false)
		if quit:
			return

## Stores the queued lines; flushes when forced, after an error, or FLUSH_MS after the last flush.
## Main-thread round (11-10): the file's writes and its flush ran under the queue's mutex, so a print on the main
## thread (every [spike] line FrameProbe's first node prints, any section's own line) waited for a flush in flight:
## the headset's "probe.self" frames of 15-69 ms in the 11-09 play log (the flush to /sdcard takes 25-40 ms, perf
## round 11, and longer under memory pressure). Now the queue is taken under its mutex and written under a second one
## (`_io`: the writer thread and flush() callers, in order); a print only ever waits for another print's append.
## QC_OLD_LOG_LOCK=1: as before.
var _io := Mutex.new()
static var OLD_LOG_LOCK := OS.get_environment("QC_OLD_LOG_LOCK") == "1"
var io_hold_us := 0   ## (tests) the longest the queue's mutex was held by a drain

func _drain(force: bool) -> void:
	if OLD_LOG_LOCK:
		_drain_old(force)
		return
	_io.lock()
	var t0 := Time.get_ticks_usec()
	_mutex.lock()
	var lines := _queue
	_queue = PackedStringArray()
	var urgent := _urgent or force
	_urgent = false
	var file := _file
	_mutex.unlock()
	io_hold_us = maxi(io_hold_us, Time.get_ticks_usec() - t0)
	if file != null:
		for ln in lines:
			file.store_line(ln)
		var ms := Time.get_ticks_msec()
		if urgent or (not lines.is_empty() or _dirty) and ms - _last_flush >= FLUSH_MS:
			_last_flush = ms
			file.flush()
			_dirty = false
		elif not lines.is_empty():
			_dirty = true
	_io.unlock()

func _drain_old(force: bool) -> void:
	_mutex.lock()
	var t0 := Time.get_ticks_usec()
	var lines := _queue
	_queue = PackedStringArray()
	var urgent := _urgent or force
	_urgent = false
	if _file != null:
		for ln in lines:
			_file.store_line(ln)
		var ms := Time.get_ticks_msec()
		if urgent or (not lines.is_empty() or _dirty) and ms - _last_flush >= FLUSH_MS:
			_last_flush = ms
			_file.flush()
			_dirty = false
		elif not lines.is_empty():
			_dirty = true
	io_hold_us = maxi(io_hold_us, Time.get_ticks_usec() - t0)
	_mutex.unlock()

var _dirty := false

## Flushes the buffered lines (Game at exit, on focus loss / pause: the headset's app may be killed after).
func flush() -> void:
	_drain(true)

## Stops the writer thread (after a last drain); the logger keeps writing synchronously from then on.
func stop() -> void:
	_mutex.lock()
	_quit = true
	var t := _thread
	_mutex.unlock()
	if t != null and t.is_started():
		t.wait_to_finish()
	_drain(true)
