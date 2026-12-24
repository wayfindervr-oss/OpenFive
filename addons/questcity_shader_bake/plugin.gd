@tool
extends EditorPlugin
## Shader baker (converter/FORMATS.md "Shader baker"): our shaders read `global uniform`s that the game
## registers at run time (RenderingServer.global_shader_parameter_add: ped / vehicle ambient, weather ...). In the
## editor they do not exist, so the bake list's shaders (res://shader_bake/bake_materials.tscn) would fail to
## compile and the baker would skip them. The export plugin registers them (res://shader_bake/globals.json,
## written by converter/godot/gen_bake_scene.gd) before the export loads any resource. Editor only.

var _export: EditorExportPlugin

func _enter_tree() -> void:
	var ex := preload("res://addons/questcity_shader_bake/bake_globals_export.gd")
	ex.register()   # (also now: anything the editor loads before an export compiles with them)
	_export = ex.new()
	add_export_plugin(_export)

func _exit_tree() -> void:
	remove_export_plugin(_export)
	_export = null
