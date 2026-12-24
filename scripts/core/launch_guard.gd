class_name LaunchGuard
extends RefCounted
## Crash-loop guard for the launch arguments file (user://questcity_args.txt, written by the
## pause menu: QuestPrefs) and defensive parsing of its values.
##
## Every launch writes a marker (user://questcity_launch.marker, the count of launches in a row
## that never finished loading). main.gd clears it once the world has loaded and
## CLEAR_AFTER_FRAMES frames have been drawn. A marker found at start-up means the previous
## launch ended before that point; when the system's exit record says it crashed or hung there
## (strike_reason; 11-01: never a low-memory, cached or unrecorded end) the menu's settings are
## dropped (the 10-14 headset report: the game would not start after the pause menu wrote
## SpaceWarp Off):
##   1st strike: every pause-menu argument except the preset (`--quality=`);
##   2nd strike: the preset too (the device default).
## The arguments file is rewritten without them (the original kept as
## user://questcity_args.crashed.txt for diagnosis), the menu's stored rows for those settings
## are cleared (the menu shows what the engine runs with), and it is logged ([launch_guard]).
## Nothing is shown to the player. Arguments the menu never writes (`--world=quest`,
## `--vehicles`, `--capture=` ...) are kept.
##
## On by default on Android only; desktop runs share one user:// folder between concurrent
## worktree runs, so there it is on with QC_LAUNCH_GUARD=1 (tests).

const MARKER := "user://questcity_launch.marker"
const ARGS_FILES := [
	"user://questcity_args.txt",
	"/sdcard/Android/data/com.questcity.game/files/questcity_args.txt",
]
const CRASHED_COPY := "user://questcity_args.crashed.txt"
const CLEAR_AFTER_FRAMES := 90
## the pause menu's arguments (QuestPrefs._write_knob); "=" suffix: a prefix
const MENU_ARGS := ["--tex-min=", "--vertex-lighting", "--pixel-lighting", "--no-normal-maps",
	"--shadow-atlas=", "--shadow-filter=", "--no-ptfx", "--no-grass", "--fxaa=", "--msaa=",
	"--no-population", "--pop-density=", "--dist-scale=", "--far=", "--render-scale=",
	"--spacewarp", "--no-spacewarp", "--fav-radio=", "--no-shadows", "--vlit-cutout", "--reflections=", "--foveation="]
const PRESET_ARG := "--quality="
## the menu rows of those arguments (QuestPrefs.ENGINE knobs) cleared with them
const MENU_KNOBS := ["tex", "shading", "atlas", "shadow_filter", "ptfx", "grass", "fxaa", "msaa",
	"density", "dist", "far", "render_scale", "spacewarp", "radio", "reflections"]

## tests point these at scratch files
static var MARKER_OVERRIDE := ""
static var ARGS_OVERRIDE := ""
static var CFG_OVERRIDE := ""

static var _started := false
static var _enabled := false
## launches in a row that did not finish loading before this one (0 = the last one did)
static var strikes := 0
static var _file_args: PackedStringArray
static var _file_args_read := false
static var _cleared := false

static func _marker_path() -> String:
	return MARKER_OVERRIDE if not MARKER_OVERRIDE.is_empty() else MARKER

static func _args_files() -> Array:
	return [ARGS_OVERRIDE] if not ARGS_OVERRIDE.is_empty() else ARGS_FILES

static func enabled() -> bool:
	return OS.has_feature("android") or OS.get_environment("QC_LAUNCH_GUARD") == "1" or not MARKER_OVERRIDE.is_empty()

## Start of a launch (Game autoload, before anything reads the arguments file).
## 11-01 evening (the first launch, killed LOW_MEMORY while cached before the world was in, struck and cut the user's
## pop density / shadow atlas / SpaceWarp from the file; the next launch ran pop 1.0 and was killed at 6.1 GB): a
## launch that did not finish loading strikes only when the system's exit record shows a crash or a hang at launch
## (strike_reason). Everything the guard decides is said through _say, kept and written again to the session log
## once the file log is open (replay_log): the file log opens after the arguments are read (it takes them), so the
## guard's first lines were never in a headset log.
static func start() -> void:
	if _started:
		return
	_started = true
	_enabled = enabled()
	if not _enabled:
		return
	var mp := _marker_path()
	if FileAccess.file_exists(mp):
		var m := FileAccess.get_file_as_string(mp).strip_edges().split("
", false)
		var unfinished := maxi(int(m[0]) if m.size() > 0 else 1, 1)
		var beat_s := int(m[1]) if m.size() > 1 else 0
		previous_exit = _read_previous_exit(FileAccess.get_modified_time(mp))
		var why := strike_reason(previous_exit, beat_s)
		if previous_exit.is_empty():
			_say("the previous launch did not finish loading; no exit record (%s)" % _exit_note)
		else:
			_say("the previous launch did not finish loading; the system's exit record: %s" % _exit_text(previous_exit))
		if why.is_empty():
			strikes = 0
			_say("decision: no strike (%s): the menu's settings kept" % no_strike_reason(previous_exit, beat_s))
		else:
			# the marker's count is the previous launch's strikes + 1: a crash after a crash strikes twice (the preset)
			strikes = unfinished
			_say("decision: strike %d (%s)" % [strikes, why])
	else:
		if OS.has_feature("android"):
			previous_exit = _read_previous_exit(0)
		_say("decision: no strike (the previous launch finished loading)%s" % (
			("; its exit record: " + _exit_text(previous_exit)) if not previous_exit.is_empty() else ""))
	_write_marker()
	if strikes > 0:
		_sanitize()
	_beat_start()

## Why the previous unfinished launch is a strike ("" = not one). Only the system's word that it crashed or hung at
## launch counts:
##   * no record (desktop, a refused Java call, Android < 11, a record older than the marker): no strike. A marker
##     alone cannot tell a crash from a low-memory or cached kill, a user leaving during the load or a force-stop;
##     dropping the settings costs the user (11-01: pop 1.0 then ran out of memory), a missed crash costs one more
##     crash, after which the record (Quest 3: Android 12+) is there.
##   * a record of a process that was cached / in the background (importance >= IMPORTANCE_CACHED): no strike (the
##     user had left; whatever ended it did not stop a launch in front of them).
##   * crash (4), native crash (5), ANR (6), initialization failure (7), a crash signal (2 with SIGILL / SIGTRAP /
##     SIGABRT / SIGBUS / SIGFPE / SIGSEGV / SIGSYS): a strike.
##   * a user's force-stop (10 user requested, 11 user stopped, 2 with SIGKILL / SIGTERM): a strike only after a hang:
##     the launch's heartbeat (the marker's time, written every BEAT_S while loading) had stopped HANG_S before the
##     kill (the 10-31 08:52 stall: no frames for ~1 min, then the user's kill).
##   * low memory (3), excessive resources (9), exit self, permission, dependency, other, freezer: no strike.
static func strike_reason(rec: Dictionary, beat_s: int) -> String:
	if rec.is_empty():
		return ""
	if int(rec.get("importance", 0)) >= IMPORTANCE_CACHED:
		return ""
	var r := int(rec.get("reason", 0))
	var st := int(rec.get("status", 0))
	if r in CRASH_REASONS:
		return "%s at launch" % REASON_NAMES.get(r, "?")
	if r == 2 and st in CRASH_SIGNALS:
		return "signal %d at launch" % st
	if r in STOP_REASONS or (r == 2 and st in STOP_SIGNALS):
		var dead_s := int(rec.get("time_ms", 0)) / 1000
		if beat_s > 0 and dead_s - beat_s >= HANG_S:
			return "%s after the load stopped drawing for %d s (a hang)" % [REASON_NAMES.get(r, "?") if r != 2 else "killed (signal %d)" % st, dead_s - beat_s]
	return ""

static func no_strike_reason(rec: Dictionary, beat_s: int) -> String:
	if rec.is_empty():
		return "no exit record: no evidence of a crash"
	if int(rec.get("importance", 0)) >= IMPORTANCE_CACHED:
		return "it was cached / in the background (importance %d) when it ended" % int(rec.get("importance", 0))
	var r := int(rec.get("reason", 0))
	if r in STOP_REASONS or (r == 2 and int(rec.get("status", 0)) in STOP_SIGNALS):
		return "stopped while still drawing (last heartbeat %s s before the kill)" % (
			str(int(rec.get("time_ms", 0)) / 1000 - beat_s) if beat_s > 0 else "?")
	return "%s is not a crash at launch" % REASON_NAMES.get(r, "?")

const IMPORTANCE_CACHED := 400
const CRASH_REASONS := [4, 5, 6, 7]
const CRASH_SIGNALS := [4, 5, 6, 7, 8, 11, 31]
const STOP_REASONS := [10, 11]
const STOP_SIGNALS := [9, 15]
const BEAT_S := 2
const HANG_S := 30
## tests: the time the heartbeat writes (0: the clock)
static var BEAT_NOW_OVERRIDE := 0
static var _beat_last := 0
static var _beat_on := false
static var _lines := PackedStringArray()
static var _replayed := false
static var _exit_note := "not read"

## Marker: this launch's strikes + 1 (a crash after a strike counts up to the preset's), and the heartbeat's unix
## time.
static func _write_marker() -> void:
	var f := FileAccess.open(_marker_path(), FileAccess.WRITE)
	if f:
		var now := BEAT_NOW_OVERRIDE if BEAT_NOW_OVERRIDE > 0 else int(Time.get_unix_time_from_system())
		f.store_string("%d
%d" % [strikes + 1, now])
		f.close()

static func _beat_start() -> void:
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null or _beat_on:
		return
	_beat_on = true
	tree.process_frame.connect(_beat)

## Every BEAT_S while the launch is loading (frames drawn): the marker's time moves on.
static func _beat() -> void:
	if _cleared:
		return
	var now := int(Time.get_unix_time_from_system())
	if now - _beat_last < BEAT_S:
		return
	_beat_last = now
	_write_marker()

## A guard line: printed, and kept for the session log (replay_log).
static func _say(msg: String) -> void:
	var line := "[launch_guard] " + msg
	print(line)
	if not _replayed:
		_lines.append(line)

## Game, once the file log is open: the guard's start-up lines again, into it.
static func replay_log() -> void:
	if _replayed:
		return
	_replayed = true
	for l in _lines:
		print(l + " (at start-up)")
	_lines = PackedStringArray()

## Memory round 3 (10-31): the previous process's end as the system recorded it (Android 11+:
## ActivityManager.getHistoricalProcessExitReasons, the newest ApplicationExitInfo of this package), read through
## the AndroidRuntime singleton and JavaClassWrapper's objects; {} when not available (desktop, older platform, any
## call refused). `since_s`: the marker's time (s); an older record is not that launch's (the launch that left the
## marker ended without one) and is left out. Keys: reason (ApplicationExitInfo.REASON_*), status (the signal for
## REASON_SIGNALED), time_ms, description.
## ApplicationExitInfo reasons: 1 exit self, 2 signaled, 3 low memory, 4 crash (Java), 5 native crash, 6 ANR,
## 7 initialization failure, 8 permission change, 9 excessive resources, 10 user requested, 11 user stopped,
## 12 dependency died, 13 other, 14 freezer.
const REASON_NAMES := {0: "unknown", 1: "exit self", 2: "signaled", 3: "low memory", 4: "crash", 5: "native crash",
	6: "ANR", 7: "initialization failure", 8: "permission change", 9: "excessive resources", 10: "user requested",
	11: "user stopped", 12: "dependency died", 13: "other", 14: "freezer"}
static var previous_exit := {}
## tests: the record _read_previous_exit returns instead of asking the platform (empty: ask)
static var EXIT_OVERRIDE := {}

static func _read_previous_exit(since_s: int) -> Dictionary:
	if not EXIT_OVERRIDE.is_empty():
		_exit_note = "test record"
		return EXIT_OVERRIDE
	if not OS.has_feature("android"):
		_exit_note = "not Android"
		return {}
	if not Engine.has_singleton("AndroidRuntime"):
		_exit_note = "no AndroidRuntime singleton"
		return {}
	var rt: Object = Engine.get_singleton("AndroidRuntime")
	var ctx: Variant = rt.call("getApplicationContext") if rt != null else null
	if not ctx is Object or ctx == null:
		_exit_note = "getApplicationContext gave %s" % type_string(typeof(ctx))
		return {}
	var am: Variant = (ctx as Object).call("getSystemService", "activity")
	var pkg: Variant = (ctx as Object).call("getPackageName")
	if not am is Object or am == null or not pkg is String:
		_exit_note = "getSystemService(activity) gave %s, getPackageName %s" % [type_string(typeof(am)), type_string(typeof(pkg))]
		return {}
	var lst: Variant = (am as Object).call("getHistoricalProcessExitReasons", pkg, 0, 1)
	var info: Variant = null
	if lst is Array:
		info = (lst as Array)[0] if not (lst as Array).is_empty() else null
	elif lst is Object and lst != null and int((lst as Object).call("size")) > 0:
		info = (lst as Object).call("get", 0)
	if not info is Object or info == null:
		_exit_note = "getHistoricalProcessExitReasons gave %s with no record" % type_string(typeof(lst))
		return {}
	var o := info as Object
	var rec := {"reason": int(o.call("getReason")), "status": int(o.call("getStatus")),
		"importance": int(o.call("getImportance")), "pss_kb": int(o.call("getPss")),
		"time_ms": int(o.call("getTimestamp")), "description": str(o.call("getDescription"))}
	if since_s > 0 and int(rec["time_ms"]) / 1000 < since_s - 2:
		_exit_note = "the newest record is older than the marker: %s" % _exit_text(rec)
		return {}
	_exit_note = "read"
	return rec

static func _exit_text(rec: Dictionary) -> String:
	var r := int(rec.get("reason", 0))
	var t := Time.get_datetime_string_from_unix_time(int(rec.get("time_ms", 0)) / 1000, true)
	return "reason %d (%s), status %d, importance %d, pss %d MB, at %s UTC%s" % [r, REASON_NAMES.get(r, "?"),
		int(rec.get("status", 0)), int(rec.get("importance", 0)), int(rec.get("pss_kb", 0)) / 1024, t,
		(", " + str(rec["description"])) if str(rec.get("description", "")) not in ["", "null", "<null>"] else ""]

## The arguments file's line (the first non-empty of user://, then /sdcard), split, with the
## guard's filter applied. Read once per launch.
static func file_args() -> PackedStringArray:
	start()
	if _file_args_read:
		return _file_args
	_file_args_read = true
	_file_args = PackedStringArray()
	for p in _args_files():
		if FileAccess.file_exists(p):
			var line := FileAccess.get_file_as_string(p).strip_edges()
			if not line.is_empty():
				_say("arguments from %s: %s" % [p, line])
				_file_args = Quality.migrate_args(filter(line.split(" ", false), strikes))   # (old preset names: Quality.preset_from)
				break
			if p == ARGS_FILES[0]:
				# the pause menu's own file, emptied by it (Restore Defaults): no arguments, not the
				# /sdcard copy's (which brought the restored settings back at the next launch)
				break
	# extra arguments always appended (not replaced by the menu's user:// file): lets the lead switch a
	# feature on (e.g. --scripts for the story) on a release build without touching the player's settings
	if FileAccess.file_exists(EXTRA_ARGS):
		var extra := FileAccess.get_file_as_string(EXTRA_ARGS).strip_edges()
		if not extra.is_empty():
			_say("extra arguments from %s: %s" % [EXTRA_ARGS, extra])
			for a in Quality.migrate_args(filter(extra.split(" ", false), strikes)):
				if not a in _file_args:
					_file_args.append(a)
	return _file_args

const EXTRA_ARGS := "/sdcard/Android/data/com.questcity.game/files/questcity_extra_args.txt"

## The arguments without the pause menu's ones (strikes >= 1) and the preset (strikes >= 2).
static func filter(args: PackedStringArray, n_strikes: int) -> PackedStringArray:
	if n_strikes <= 0:
		return args
	var out := PackedStringArray()
	for a in args:
		if _is_menu_arg(a) or (n_strikes >= 2 and a.begins_with(PRESET_ARG)):
			continue
		out.append(a)
	return out

static func _is_menu_arg(a: String) -> bool:
	for p in MENU_ARGS:
		if a == p or (str(p).ends_with("=") and a.begins_with(p)):
			return true
	return false

## The previous launch did not finish: the menu's arguments go from the file, the menu's rows
## for them from its prefs file.
static func _sanitize() -> void:
	_say("the previous %d launch(es) crashed or hung before the world was in: starting without the pause menu's graphics settings%s" % [
		strikes, " and preset" if strikes >= 2 else ""])
	var p: String = _args_files()[0]
	if FileAccess.file_exists(p):
		var line := FileAccess.get_file_as_string(p).strip_edges()
		var kept := filter(line.split(" ", false), strikes)
		if " ".join(kept) != line:
			var c := FileAccess.open(CRASHED_COPY if ARGS_OVERRIDE.is_empty() else ARGS_OVERRIDE + ".crashed", FileAccess.WRITE)
			if c:
				c.store_string(line)
				c.close()
			var f := FileAccess.open(p, FileAccess.WRITE)
			if f:
				f.store_string(" ".join(kept))
				f.close()
			_say("%s: '%s' -> '%s'" % [p, line, " ".join(kept)])
	var cfg_path := CFG_OVERRIDE if not CFG_OVERRIDE.is_empty() else QuestPrefs.CFG_FILE
	var cfg := ConfigFile.new()
	if cfg.load(cfg_path) == OK and cfg.has_section("prefs"):
		var knobs := MENU_KNOBS.duplicate()
		if strikes >= 2:
			knobs.append_array(["preset", "post_fx"])
		var changed := false
		for pref in QuestPrefs.ENGINE:
			if QuestPrefs.ENGINE[pref] in knobs and cfg.has_section_key("prefs", pref):
				cfg.erase_section_key("prefs", pref)
				changed = true
		if changed:
			cfg.save(cfg_path)

## The world is in and drawing: this launch counts as good.
static func clear() -> void:
	if _cleared or not _enabled:
		return
	_cleared = true
	strikes = 0
	var mp := _marker_path()
	if FileAccess.file_exists(mp):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(mp) if mp.begins_with("user://") else mp)
	print("[launch_guard] launch finished: marker cleared")

## Test hook: forget the per-launch state.
static func reset_for_test() -> void:
	_started = false
	_enabled = false
	strikes = 0
	_file_args = PackedStringArray()
	_file_args_read = false
	_cleared = false
	previous_exit = {}
	_lines = PackedStringArray()
	_replayed = false
	_exit_note = "not read"

# -- defensive values -----------------------------------------------------------

## The first `<prefix><value>` in args, or "".
static func raw(args: PackedStringArray, prefix: String) -> String:
	for a in args:
		if a.begins_with(prefix):
			return a.trim_prefix(prefix)
	return ""

## A number argument: `fallback` when missing or not a finite number, else clamped to [lo, hi].
static func num(args: PackedStringArray, prefix: String, fallback: float, lo: float, hi: float) -> float:
	var s := raw(args, prefix).strip_edges()
	if s.is_empty() or not (s.is_valid_float() or s.is_valid_int()):
		if not s.is_empty():
			push_warning("[launch_guard] ignoring %s%s (not a number)" % [prefix, s])
		return fallback
	var v := float(s)
	if not is_finite(v):
		return fallback
	return clampf(v, lo, hi)

## An integer argument from a fixed set: `fallback` when missing or not one of `allowed`.
static func choice(args: PackedStringArray, prefix: String, allowed: Array, fallback: int) -> int:
	var s := raw(args, prefix).strip_edges()
	if s.is_empty():
		return fallback
	if s.is_valid_int() and int(s) in allowed:
		return int(s)
	push_warning("[launch_guard] ignoring %s%s (not one of %s)" % [prefix, s, allowed])
	return fallback
