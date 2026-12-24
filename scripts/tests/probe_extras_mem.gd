extends SceneTree
## Memory round 4 (11-01): what the Online map extras cost while the mode is off. Builds the extras' node as
## QuestWorld does (OnlineExtras.attach) and prints Godot's static memory, objects and time it took, then the cost of
## its per-second poll. The pack index is estimated from the pack's file count (the desktop project reads
## gamedata/quest_extras from res:// and does not mount the pack). Run:
## Godot --headless --path . --script res://scripts/tests/probe_extras_mem.gd

const PckPeek := preload("res://scripts/core/pck_peek.gd")

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	var s0 := OS.get_static_memory_usage()
	var o0 := Performance.get_monitor(Performance.OBJECT_COUNT)
	var t0 := Time.get_ticks_usec()
	var holder := Node3D.new()
	root.add_child(holder)
	var n := OnlineExtras.attach(holder, null)
	var dt := (Time.get_ticks_usec() - t0) / 1000.0
	var s1 := OS.get_static_memory_usage()
	print("[probe_extras] attach (mode %s): %s, %.1f ms, static +%.2f MB, objects +%d" % ["on" if OnlineExtras.enabled else "off",
		"built" if n != null and n.get("streamer") != null else "dormant" if n != null else "none", dt,
		(s1 - s0) / 1048576.0, int(Performance.get_monitor(Performance.OBJECT_COUNT) - o0)])
	var pck := ProjectSettings.globalize_path("res://build/questcity_online_extras.pck")
	var files := PckPeek.file_count(pck)
	print("[probe_extras] pack %s: %d files (index ~%.1f MB at the gamedata pack's 316 bytes a file)" % [pck, files, files * 316.0 / 1048576.0])
	if n != null:
		var t1 := Time.get_ticks_usec()
		for i in 200:
			n._refresh()
		print("[probe_extras] poll: %.3f ms a call" % ((Time.get_ticks_usec() - t1) / 1000.0 / 200.0))
		var t2 := Time.get_ticks_usec()
		OnlineExtras.set_enabled(true)
		print("[probe_extras] switched on: %s, %.1f ms, static now +%.2f MB" % ["built" if n.get("streamer") != null else "not built",
			(Time.get_ticks_usec() - t2) / 1000.0, (OS.get_static_memory_usage() - s0) / 1048576.0])
		OnlineExtras.set_enabled(false)
	holder.queue_free()
	quit()
