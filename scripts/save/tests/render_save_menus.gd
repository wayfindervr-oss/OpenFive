extends SceneTree
## The saves' screens rendered to PNGs (a look check; needs a renderer, not --headless):
##
##     Godot --path . --position -30000,-30000 --script res://scripts/save/tests/render_save_menus.gd -- [--out=res://build]
##
## save_game_load.png (pause menu GAME > Load Game, the list focused), save_game_confirm.png (the load question),
## save_menu.png (the bed's save menu), save_menu_overwrite.png, saving_hud.png (the saving indicator). Synthetic saves.

var vp: SubViewport
var out := "res://build"

func _initialize() -> void:
	_run.call_deferred()

func _wait(s: float) -> void:
	await create_timer(s).timeout

func _shot(name: String) -> void:
	await RenderingServer.frame_post_draw
	var img := vp.get_texture().get_image()
	img.save_png(ProjectSettings.globalize_path("%s/%s.png" % [out, name]))
	print("[render_save_menus] %s/%s.png" % [out, name])

func _save(at: int, title: String) -> Dictionary:
	return {"format": SaveGame.FORMAT, "scripts": SaveGame.fingerprint(), "globals": {}, "stats": {},
		"meta": {"saved_at": at, "title": title, "character": "player_one"}}

func _run() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--out="):
			out = a.trim_prefix("--out=")
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(out))
	QuestPrefs.ARGS_OVERRIDE = "user://render_save_args.txt"
	QuestPrefs.CFG_OVERRIDE = "user://render_save_prefs.cfg"
	Engine.set_meta("pause_menu_no_quit", true)
	SaveGame.dir_override = "user://render_save_menus"
	for s in SaveGame.slots():
		SaveGame.delete(s)
	var now := int(Time.get_unix_time_from_system())
	SaveGame.write_file(SaveGame.AUTOSAVE, _save(now - 60, "Franklin and Lamar"))
	SaveGame.write_file("1", _save(now - 7200, "Prologue"))
	SaveGame.write_file("2", _save(now - 3600, "Franklin and Lamar"))
	vp = SubViewport.new()
	vp.size = Vector2i(1280, 720)
	vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	root.add_child(vp)
	var bg := ColorRect.new()
	bg.color = Color(0.18, 0.2, 0.22)
	bg.size = Vector2(1280, 720)
	vp.add_child(bg)
	# -- pause menu GAME > Load Game ------------------------------------------------------------------------------------
	var m := GfxPauseMenu.new()
	m.char_who = ["franklin", "MONDAY 08:12", "$1,320"]
	vp.add_child(m)
	await _wait(0.5)
	for i in m.tab_screens.find("MENU_UNIQUE_ID_GAME"):
		m.input("tab_right")
		await _wait(0.15)
	m.input("accept")
	await _wait(0.3)
	for i in 2:
		m.input("down")
		await _wait(0.2)
	m.input("accept")
	await _wait(0.4)
	await _shot("save_game_load")
	m.input("accept")
	await _wait(0.4)
	await _shot("save_game_confirm")
	m.queue_free()
	await _wait(0.2)
	# -- the save menu --------------------------------------------------------------------------------------------------
	var sm := GfxPauseMenu.new()
	sm.version = GfxPauseMenu.SAVEGAME
	sm.char_who = ["franklin", "MONDAY 08:12", "$1,320"]
	vp.add_child(sm)
	await _wait(1.5)
	await _shot("save_menu")
	sm.input("down")
	await _wait(0.3)
	await _shot("save_menu_down")
	sm.input("up")
	await _wait(0.3)
	sm.input("accept")
	await _wait(0.4)
	await _shot("save_menu_overwrite")
	sm.queue_free()
	await _wait(0.2)
	# -- the saving indicator -------------------------------------------------------------------------------------------
	var h := SavingHud.new()
	vp.add_child(h)
	await _wait(0.2)
	h.show_saving()
	await _wait(0.8)
	await _shot("saving_hud")
	for s in SaveGame.slots():
		SaveGame.delete(s)
	quit(0)
