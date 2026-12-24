extends SceneTree
## Renders a saved script draw frame (run_scripted_story.gd --draw-log=1 keeps the busiest one in
## build/draw_frame.txt) on the 1280 x 720 ScriptDraw stage over a grey backdrop and saves it as a PNG: how the game's
## own menu (Los Santos Customs' in family1) looks drawn by ScriptDrawStage. Needs a window (not --headless):
##     Godot --path . --position -30000,-30000 --script res://scripts/shops/tests/render_draw_frame.gd
##         [-- --in=res://build/draw_frame.txt --out=res://captures/script_draw/frame.png]

const HOST_SRC := """extends Node
var conversation = null
"""
const CONV_SRC := """extends RefCounted
var text_blocks := {}
"""

func _arg(name: String, def: String) -> String:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--%s=" % name):
			return a.get_slice("=", 1)
	return def

func _initialize() -> void:
	_run.call_deferred()

func _run() -> void:
	var src := _arg("in", "res://build/draw_frame.txt")
	if not FileAccess.file_exists(src):
		print("[render_draw_frame] no %s" % src)
		quit(1)
		return
	var d: Variant = str_to_var(FileAccess.get_file_as_string(src))
	if not d is Dictionary:
		quit(1)
		return
	root.size = Vector2i(1280, 720)
	var hs := GDScript.new()
	hs.source_code = HOST_SRC
	hs.reload()
	var cs := GDScript.new()
	cs.source_code = CONV_SRC
	cs.reload()
	var host := Node.new()
	host.set_script(hs)
	var conv: RefCounted = cs.new()
	conv.set("text_blocks", d.get("blocks", {}))
	host.set("conversation", conv)
	root.add_child(host)
	var bg := ColorRect.new()
	bg.color = Color(0.35, 0.37, 0.4)
	bg.size = Vector2(1280, 720)
	root.add_child(bg)
	var stage := ScriptDrawStage.new()
	stage.host = host
	stage.cmds = d.get("cmds", [])
	root.add_child(stage)
	stage.queue_redraw()
	for i in 4:
		await process_frame
	var img := root.get_texture().get_image()
	var out := ProjectSettings.globalize_path(_arg("out", "res://captures/script_draw/frame.png"))
	DirAccess.make_dir_recursive_absolute(out.get_base_dir())
	img.save_png(out)
	print("[render_draw_frame] frame %s: %d commands -> %s" % [str(d.get("frame", "?")), (d.get("cmds", []) as Array).size(), out])
	quit(0)
