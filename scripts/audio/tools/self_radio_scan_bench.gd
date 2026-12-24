extends SceneTree
## Times the Self Radio library scan on a folder (desktop proxy for the headset):
##   Godot --headless --path . --script res://scripts/audio/tools/self_radio_scan_bench.gd -- --user-music=<dir>
## First start (no stored scan): a quick scan on its thread while frames run (longest frame
## reported); next start (stored scan): the station's tracks before any scan and the quick
## scan's cost; then a full scan.

const UserMusic := preload("res://scripts/audio/user_music.gd")
const Info := preload("res://scripts/audio/mp3_info.gd")

func _initialize() -> void:
	_run.call_deferred()

func _lib() -> UserMusic:
	var l: UserMusic = UserMusic.new()
	l.candidates = UserMusic.folder_candidates()
	l.folder = l.candidates[0]
	l.load_cache()
	return l

func _run() -> void:
	UserMusic.CACHE_OVERRIDE = "user://self_radio_scan_bench.json"
	if FileAccess.file_exists(UserMusic.CACHE_OVERRIDE):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(UserMusic.CACHE_OVERRIDE))
	var lib := _lib()
	var r0 := Info.bytes_read
	var t0 := Time.get_ticks_usec()
	lib.scan(false)
	var call_ms := (Time.get_ticks_usec() - t0) / 1000.0
	var gap := 0
	var last := Time.get_ticks_msec()
	while not lib.scanning.is_empty():
		await process_frame
		gap = maxi(gap, Time.get_ticks_msec() - last)
		last = Time.get_ticks_msec()
	print("first start: scan() call %.2f ms on the main thread; quick scan %s ms on its thread, %d tracks, %s read, %.1f MB read in all, longest frame %d ms" % [
		call_ms, lib.last_scan.get("ms"), lib.tracks.size(), lib.last_scan.get("read"), (Info.bytes_read - r0) / 1048576.0, gap])
	t0 = Time.get_ticks_usec()
	var lib2 := _lib()
	var load_ms := (Time.get_ticks_usec() - t0) / 1000.0
	r0 = Info.bytes_read
	lib2.scan_now(false)
	print("next start: stored scan loaded in %.2f ms (%d tracks, station %s); quick scan %s ms, %s read, %s unchanged, %d bytes read" % [
		load_ms, lib2.tracks.size(), lib2.has_station(), lib2.last_scan.get("ms"), lib2.last_scan.get("read"), lib2.last_scan.get("cached"), Info.bytes_read - r0])
	r0 = Info.bytes_read
	lib2.scan_now(true)
	print("full scan: %s ms, %d tracks, %.1f MB read" % [lib2.last_scan.get("ms"), lib2.tracks.size(), (Info.bytes_read - r0) / 1048576.0])
	quit(0)
