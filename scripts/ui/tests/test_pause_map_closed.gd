extends SceneTree
## Headless: the pause menu's map is not drawn behind the closed menu, and is up to date when it opens (12-24).
##   Godot --headless --path . --script res://scripts/ui/tests/test_pause_map_closed.gd

var _bad := 0

func check(ok: bool, what: String) -> void:
	print("[pause_map_closed] %s: %s" % ["ok  " if ok else "FAIL", what])
	if not ok:
		_bad += 1

func _initialize() -> void:
	_run.call_deferred()

func _run() -> void:
	if not FileAccess.file_exists("res://gamedata/ui/movies/minimap.json") and GfxLibrary.movie("minimap") == null:
		print("[pause_map_closed] skip: no minimap movie")
		quit(0)
		return
	GfxPauseMap.OLD_CLOSED = OS.get_environment("QC_OLD_PAUSE_MAP_CLOSED") == "1"   # (static initialisers may be skipped here)
	var m := GfxPauseMap.new()
	root.add_child(m)
	for i in 4:
		await process_frame
	var n0: int = m._renderer.render_count
	check(n0 > 0, "drawn once as it is made")
	m.shown = false
	for i in 10:
		m.set_blips([["radar_clothes_store", Vector2(i * 5.0, 10.0), ""]])
		await process_frame
	var closed: int = m._renderer.render_count - n0
	if GfxPauseMap.OLD_CLOSED:
		check(closed >= 10, "(old way) drawn %d times while closed" % closed)
	else:
		check(closed == 0, "10 blip moves while closed: drawn %d times" % closed)
	m.shown = true
	await process_frame
	await process_frame
	check(m._renderer.render_count > n0, "opened: drawn")
	check(m.blip_list.size() == 1 and (m.blip_list[0][1] as Vector2).x == 45.0 and m._blip_nodes.size() == 1, "with the last blips")
	var n1: int = m._renderer.render_count
	m.set_blips([["radar_clothes_store", Vector2(3, 3), ""]])
	await process_frame
	await process_frame
	check(m._renderer.render_count > n1, "open: a blip that moves is drawn")
	m.queue_free()
	await process_frame
	print("[pause_map_closed] %s" % ("PASS" if _bad == 0 else "%d failure(s)" % _bad))
	quit(1 if _bad else 0)
