extends SceneTree
## Pack step of converter/environment.py (headless): every file under
## res://gamedata/env (environment.json, lights.bin, tex/*.png, interiors/)
## as raw files into build/questcity_env.pck. They are read at runtime with
## FileAccess / Image / GLTFDocument, so no import step is involved.
## Usage: Godot --headless --path . --script res://converter/godot/env_pack.gd -- --pack=<path>

const ROOT := "res://gamedata/env"

func _init() -> void:
	var pack_path := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--pack="):
			pack_path = a.trim_prefix("--pack=")
	var pk := PCKPacker.new()
	if pack_path == "" or pk.pck_start(pack_path) != OK:
		push_error("[env_pack] cannot start pack " + pack_path)
		quit(1)
		return
	var n := _add_dir(pk, ROOT)
	pk.flush()
	print("[env_pack] %s: %d files" % [pack_path, n])
	quit(0)

func _add_dir(pk: PCKPacker, dir: String) -> int:
	var n := 0
	for f in DirAccess.get_files_at(dir):
		if f == ".gdignore" or f == "report.json":
			continue
		if pk.add_file(dir + "/" + f, dir + "/" + f) == OK:
			n += 1
	for d in DirAccess.get_directories_at(dir):
		n += _add_dir(pk, dir + "/" + d)
	return n
