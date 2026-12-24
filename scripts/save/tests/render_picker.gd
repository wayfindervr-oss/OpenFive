extends SceneTree
## The start picker's panel with saves, rendered to PNGs (a look check, needs a renderer: not --headless):
##
##     Godot --path . --script res://scripts/save/tests/render_picker.gd -- [--out=res://build]
##
## Writes picker_rows.png (Continue highlighted) and picker_load.png (the Load Game list) from two synthetic saves in a
## scratch folder.

func _initialize() -> void:
	_run.call_deferred()

func _run() -> void:
	SaveGame.dir_override = "user://render_picker_saves"
	for s in SaveGame.slots():
		SaveGame.delete(s)
	var now := int(Time.get_unix_time_from_system())
	for x in [[SaveGame.AUTOSAVE, now - 60, "Franklin and Lamar"], ["1", now - 7200, "Prologue"]]:
		SaveGame.write_file(x[0], {"format": SaveGame.FORMAT, "scripts": SaveGame.fingerprint(), "globals": {},
			"meta": {"saved_at": x[1], "title": x[2], "character": "player_one", "clock": "12:10"}})
	StartPicker.timeout_override = 0.0
	StartPicker.CFG_OVERRIDE = "user://render_picker.cfg"
	var p := StartPicker.new()
	root.add_child(p)
	var out := "res://build"
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--out="):
			out = a.trim_prefix("--out=")
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(out))
	for shot in ["rows", "load"]:
		if shot == "load":
			p.choose(StartPicker.LOAD)
		for i in 4:
			await process_frame
		var panel: GfxPanel3D = p.get_node("StartPanel")
		panel.refresh()
		await RenderingServer.frame_post_draw
		await process_frame
		var img := panel.viewport.get_texture().get_image()
		img.save_png(ProjectSettings.globalize_path("%s/picker_%s.png" % [out, shot]))
		print("[render_picker] %s/picker_%s.png" % [out, shot])
	for s in SaveGame.slots():
		SaveGame.delete(s)
	quit(0)
