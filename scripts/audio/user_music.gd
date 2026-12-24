class_name GtaUserMusic
extends RefCounted
## The player's own music for Self Radio (RADIO_19_USER), found the way the PC game finds
## it (Rockstar support, "How to Play Custom Music on the Self Radio station in GTAV ... on
## PC"; see converter/FORMATS.md "Self Radio"):
##  * the folder: Documents\Rockstar Games\GTA V\User Music on the PC (Windows' Documents
##    folder, OneDrive-redirected or not); on the headset our app's own files folder,
##    /sdcard/Android/data/com.questcity.game/files/User Music (or its canonical
##    /storage/emulated/0 path, or Android/media/com.questcity.game/User Music: QUEST_DIRS,
##    the first one that lists); `--user-music=<dir>` overrides all (tests, desktop runs);
##  * files: MP3 (the formats the game lists are MP3, M4A and WMA through Windows Media
##    Foundation; Godot has no AAC / WMA decoder, so .m4a / .wma files are counted as
##    skipped and reported, see FORMATS.md);
##  * Settings > Audio: "Perform Quick Scan for Music" adds what is new and keeps what is
##    known (unchanged size and date: the stored facts), "Perform Full Scan for Music"
##    re-reads every file and walks the frames of files whose length a header does not
##    give; "Auto-Scan for Music" runs a quick scan at start-up;
##  * the station exists only once a scan found music (MIN_TRACKS, see below).
## Scans run on a Thread; `scan_finished(count)` is emitted on the main thread.
##
## The library is kept in user://questcity_user_music.json (what the last scan found), so
## the station is there at the next start without a scan, as the game keeps its own.

signal scan_finished(count: int)
## vehicles and wildlife round 10-31: a track's loudness came in (the Self Radio Volume Match re-levels what plays)
signal loudness_measured(rel: String, lufs: float)

const Info := preload("res://scripts/audio/mp3_info.gd")
const Mp3 := preload("res://scripts/audio/mp3_stream.gd")
const Loud := preload("res://scripts/audio/loudness.gd")
## Headset folders, in order: our app's files folder (where the lead copies the music) as the
## path it is known by and its canonical form (Android's DirAccess checks the storage scope on
## the canonical path), then the app's media folder (Android/media/<package>: no permission
## needed either, and not part of the app's data).
## 10-24: the app's OBB folder first (Android/obb/<package>: made for large game files, owned by the app's current uid;
## the media folder kept the uid of an old install, 10111, after a reinstall and its files became unreadable).
const QUEST_DIRS := [
	"/sdcard/Android/obb/com.questcity.game/User Music",
	"/storage/emulated/0/Android/obb/com.questcity.game/User Music",
	"/sdcard/Android/data/com.questcity.game/files/User Music",
	"/storage/emulated/0/Android/data/com.questcity.game/files/User Music",
	"/sdcard/Android/media/com.questcity.game/User Music",
	"/storage/emulated/0/Android/media/com.questcity.game/User Music",
]
const QUEST_DIR := "/sdcard/Android/data/com.questcity.game/files/User Music"
const PC_SUBDIR := "Rockstar Games/GTA V/User Music"
const CACHE := "user://questcity_user_music.json"
const AUDIO_EXT := ["mp3"]
const UNSUPPORTED_EXT := ["m4a", "wma", "aac"]
## TekRevue's test of the PC game: "You need at least three tracks. With one or two, the
## game won't create the station." (one source; INFERRED until checked in the game)
const MIN_TRACKS := 3

const Self := preload("res://scripts/audio/user_music.gd")
static var _inst: Self
## tests: a scratch library file instead of the player's
static var CACHE_OVERRIDE := ""

var folder := ""
var candidates: PackedStringArray = []   # folders to try, in order (the scan uses the first it can list)
var tracks: Array = []           # Dictionary per track (GtaMp3Info.info + "rel")
var skipped: Array = []          # files of a format we cannot decode (rel paths)
var scanning := ""               # "", "quick", "full"
var last_scan_count := -1
## the last scan, for the log: {"ms", "files", "read", "cached", "folder", "error"}
var last_scan: Dictionary = {}
var _thread: Thread = null
var _cancel := false
## the loudness pass (vehicles and wildlife round 10-31, the optional Self Radio Volume Match): each track's loudness
## ("lufs", GtaLoudness) measured once on a low-priority thread after a scan, kept in the stored library
var _mthread: Thread = null
var _mcancel := false
var measuring := 0                ## tracks still to measure in the running pass
var measured := 0                 ## tracks measured this session
var measure_ms := 0               ## their decode + loudness time (ms, the worker's)

## The shared library: the stored result of the last scan and nothing else (no disk listing
## here: this runs on the main thread).
static func get_library() -> Self:
	if _inst == null:
		_inst = Self.new()
		_inst.candidates = folder_candidates()
		_inst.folder = _inst.candidates[0] if not _inst.candidates.is_empty() else ""
		_inst.load_cache()
	return _inst

## Drops the shared library (tests).
static func reset() -> void:
	if _inst != null:
		_inst.wait()
	_inst = null

static func cache_path() -> String:
	return CACHE_OVERRIDE if not CACHE_OVERRIDE.is_empty() else CACHE

static func folder_candidates() -> PackedStringArray:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--user-music="):
			return PackedStringArray([a.trim_prefix("--user-music=")])
	var prefs_dir := QuestPrefs.get_prefs().arg_value("--user-music=", "")
	if not prefs_dir.is_empty():
		return PackedStringArray([prefs_dir])
	if OS.has_feature("android"):
		return PackedStringArray(QUEST_DIRS)
	var docs := OS.get_system_dir(OS.SYSTEM_DIR_DOCUMENTS)
	return PackedStringArray([docs.path_join(PC_SUBDIR)]) if not docs.is_empty() else PackedStringArray()

static func default_folder() -> String:
	var c := folder_candidates()
	return c[0] if not c.is_empty() else ""

func has_station() -> bool:
	return tracks.size() >= MIN_TRACKS

## The stored scan (one small JSON read), taken when it was made for one of the folders.
func load_cache() -> void:
	var p := cache_path()
	if not FileAccess.file_exists(p):
		return
	var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(p))
	if not (d is Dictionary):
		return
	var f := str(d.get("folder", ""))
	if f != folder and not candidates.has(f):
		return
	folder = f
	tracks = d.get("tracks", [])
	skipped = d.get("skipped", [])

func save_cache() -> void:
	var f := FileAccess.open(cache_path(), FileAccess.WRITE)
	if f != null:
		f.store_string(JSON.stringify({"folder": folder, "tracks": tracks, "skipped": skipped}))
		f.close()
	else:
		push_warning("Self Radio: cannot write %s (%s)" % [cache_path(), error_string(FileAccess.get_open_error())])

## Starts a scan on a low-priority thread ("quick" or "full"); false when one is running.
## Nothing here touches the disk: the thread lists the folder and reads the headers; the
## result is applied on the main thread when it is ready (scan_finished).
func scan(full: bool) -> bool:
	if not scanning.is_empty():
		return false
	if _thread != null and not _thread.is_alive():
		_thread.wait_to_finish()
		_thread = null
	if _thread != null:
		return false
	scanning = "full" if full else "quick"
	_cancel = false
	_thread = Thread.new()
	_thread.start(_scan_thread.bind(full, tracks.duplicate()), Thread.PRIORITY_LOW)
	return true

## Stops a running scan at the next file and waits for it (exit, tests).
func wait() -> void:
	if _thread != null:
		_cancel = true
		_thread.wait_to_finish()
		_thread = null
		_cancel = false
	if _mthread != null:
		_mcancel = true
		_mthread.wait_to_finish()
		_mthread = null
		_mcancel = false
		measuring = 0

## Measures the loudness of every track that has none yet, on a low-priority thread (one pass at a time; the results
## arrive on the main thread one track at a time, the library is stored at the end). False when nothing is to do.
func measure_pending() -> bool:
	if _mthread != null:
		if _mthread.is_alive():
			return false
		_mthread.wait_to_finish()
		_mthread = null
	var todo: Array = []
	for t in tracks:
		if not t.has("lufs"):
			todo.append([path_of(t), str(t["rel"]), (t as Dictionary).duplicate()])
	if todo.is_empty():
		return false
	measuring = todo.size()
	_mcancel = false
	_mthread = Thread.new()
	_mthread.start(_measure_thread.bind(todo), Thread.PRIORITY_LOW)
	return true

func _measure_thread(todo: Array) -> void:
	for job in todo:
		if _mcancel:
			return
		var t0 := Time.get_ticks_msec()
		var l := measure_file(str(job[0]), job[2])
		_set_lufs.call_deferred(str(job[1]), l, Time.get_ticks_msec() - t0)
	_measure_done.call_deferred()

func _set_lufs(rel: String, lufs: float, ms: int) -> void:
	measuring = maxi(measuring - 1, 0)
	measured += 1
	measure_ms += ms
	for t in tracks:
		if str(t["rel"]) == rel:
			# (-100: nothing passed the gates, silence: no gain; JSON keeps no -INF)
			t["lufs"] = snappedf(lufs, 0.01) if is_finite(lufs) else -100.0
			break
	loudness_measured.emit(rel, lufs)

func _measure_done() -> void:
	if _mthread != null:
		_mthread.wait_to_finish()
		_mthread = null
	measuring = 0
	save_cache()
	print("[audio] Self Radio: loudness of %d tracks measured (%.1f s on the worker, %.0f ms a track)" % [measured,
		measure_ms / 1000.0, float(measure_ms) / maxf(float(measured), 1.0)])

## One MP3's loudness (LUFS, GtaLoudness: its windows decoded by Godot's MP3 decoder, as GtaMp3Stream plays it);
## -INF when nothing decodes. Any thread.
static func measure_file(path: String, info: Dictionary) -> float:
	if info.is_empty() or not FileAccess.file_exists(path):
		return -INF
	var rate := int(info.get("rate", 44100))
	var spf := int(info.get("spf", 1152))
	var dur := float(info.get("duration_ms", 0)) / 1000.0
	if dur <= 0.0:
		return -INF
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return -INF
	var starts := Loud.window_starts(dur)
	var blocks := PackedFloat64Array()
	var pre := Mp3.OVERLAP_FRAMES   # frames decoded ahead of each window and dropped (the bit reservoir, the IMDCT overlap)
	for st in starts:
		var win := dur if starts.size() == 1 else Loud.WINDOW_S
		var a := int(info["first"]) if st <= 0.0 else Info.byte_for_ms(info, maxi(int(st * 1000.0) - int(pre * spf * 1000.0 / rate), 0))
		var b := Info.byte_for_ms(info, int((st + win) * 1000.0)) + 4 * 1441
		b = mini(b, int(info.get("end", f.get_length())))
		if b <= a:
			continue
		f.seek(a)
		var bytes := f.get_buffer(b - a)
		var s0 := Info.sync(bytes, 0)
		if s0 < 0:
			continue
		var pcm := Mp3.decode_frames(bytes.slice(s0), rate)
		var drop := 0 if st <= 0.0 else pre * spf
		var n := mini(int(win * rate), pcm.size() - drop)
		if n <= int(Loud.BLOCK_S * rate):
			continue
		blocks.append_array(Loud.blocks(pcm.slice(drop, drop + n), float(rate)))
	f.close()
	return Loud.integrated(blocks)

## The same scan on the calling thread (tests).
func scan_now(full: bool) -> int:
	scanning = "full" if full else "quick"
	_apply(_scan_files(full, tracks.duplicate()))
	return tracks.size()

func _scan_thread(full: bool, known_tracks: Array) -> void:
	var r := _scan_files(full, known_tracks)
	_apply.call_deferred(r)

func _apply(r: Dictionary) -> void:
	scanning = ""
	if _thread != null:
		_thread.wait_to_finish()   # its function has returned or is returning now
		_thread = null
	last_scan = r["stats"]
	if bool(r["listed"]):
		folder = str(r["folder"])
		tracks = r["tracks"]
		skipped = r["skipped"]
		save_cache()
	# a folder that could not be listed (missing, storage busy, cancelled) keeps the stored library
	last_scan_count = tracks.size()
	scan_finished.emit(tracks.size())

## Every file of the folder and its sub-folders in the order Windows lists them (names
## compared without case, folders and files in one list: NTFS order, INFERRED for the
## game's own scan), MP3 facts read for each. The quick scan reads only each file's first
## 64 KB and last 128 bytes, and only for files that are new or changed (size or date);
## frame walks (VBR files without a Xing / VBRI frame) are left to the full scan.
func _scan_files(full: bool, known_tracks: Array) -> Dictionary:
	var t0 := Time.get_ticks_msec()
	var known := {}
	var prev_lufs := {}   # rel -> [size, mtime, lufs]: a full scan keeps an unchanged file's loudness
	for t in known_tracks:
		if not full:
			known[str(t["rel"])] = t
		if t.has("lufs"):
			prev_lufs[str(t["rel"])] = [int(t.get("size", -1)), int(t.get("mtime", -1)), t["lufs"]]
	var out: Array = []
	var skip: Array = []
	var files: Array = []
	var root := ""
	var errors: Array = []
	for c in (candidates if not candidates.is_empty() else PackedStringArray([folder])):
		var e := _list(c, "", files, 0)
		if e == OK:
			root = c
			break
		errors.append("%s: %s" % [c, error_string(e)])
		files.clear()
	var stats := {"folder": root, "files": files.size(), "read": 0, "cached": 0, "error": "; ".join(errors)}
	if root.is_empty():
		stats["ms"] = Time.get_ticks_msec() - t0
		return {"listed": false, "folder": folder, "tracks": [], "skipped": [], "stats": stats}
	for rel in files:
		if _cancel:
			stats["ms"] = Time.get_ticks_msec() - t0
			stats["error"] = "cancelled"
			return {"listed": false, "folder": root, "tracks": [], "skipped": [], "stats": stats}
		var ext := str(rel).get_extension().to_lower()
		if ext in UNSUPPORTED_EXT:
			skip.append(rel)
			continue
		if not ext in AUDIO_EXT:
			continue
		var path := root.path_join(rel)
		var k: Dictionary = known.get(rel, {})
		if not k.is_empty() and int(k.get("size", -1)) == FileAccess.get_size(path) \
				and int(k.get("mtime", -1)) == FileAccess.get_modified_time(path):
			out.append(k)
			stats["cached"] = int(stats["cached"]) + 1
			continue
		var inf := Info.info(path, full)
		stats["read"] = int(stats["read"]) + 1
		if inf.is_empty() or int(inf.get("duration_ms", 0)) <= 0:
			skip.append(rel)
			continue
		inf["rel"] = rel
		var pl: Array = prev_lufs.get(rel, [])
		if not pl.is_empty() and int(pl[0]) == int(inf.get("size", -2)) and int(pl[1]) == int(inf.get("mtime", -2)):
			inf["lufs"] = pl[2]
		out.append(inf)
	stats["ms"] = Time.get_ticks_msec() - t0
	return {"listed": true, "folder": root, "tracks": out, "skipped": skip, "stats": stats}

## Lists a folder tree into `out` (relative paths); returns the top folder's listing error.
static func _list(root: String, rel: String, out: Array, depth: int) -> Error:
	if depth > 8:
		return OK
	var d := DirAccess.open(root.path_join(rel) if not rel.is_empty() else root)
	if d == null:
		var oe := DirAccess.get_open_error()
		return oe if oe != OK else ERR_CANT_OPEN
	d.include_hidden = false
	var err := d.list_dir_begin()
	if err != OK:
		return err
	var names: Array = []
	var n := d.get_next()
	while not n.is_empty():
		if n != "." and n != "..":
			names.append([n, d.current_is_dir()])
		n = d.get_next()
	d.list_dir_end()
	names.sort_custom(func(a: Array, b: Array) -> bool: return str(a[0]).to_upper() < str(b[0]).to_upper())
	for e in names:
		var r := str(e[0]) if rel.is_empty() else rel.path_join(str(e[0]))
		if bool(e[1]):
			_list(root, r, out, depth + 1)
		else:
			out.append(r)
	return OK

## Absolute path of a track.
func path_of(t: Dictionary) -> String:
	return folder.path_join(str(t["rel"]))

## The now-playing lines for a track: ID3 artist / title, else the file name (INFERRED: what
## the game shows for user tracks is not documented).
static func display(t: Dictionary) -> Array:
	var title := str(t.get("title", ""))
	if title.is_empty():
		title = str(t.get("rel", "")).get_file().get_basename()
	return [str(t.get("artist", "")), title]
