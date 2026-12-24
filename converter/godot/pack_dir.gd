extends SceneTree
## Packs gamedata folders for the headset: every file under it except image
## sources (their imports are packed instead: the .import remap and only the
## Quest's ETC2 variant). Used for the ambient population: peds
## (gamedata/population) and the traffic's cars (gamedata/vehicles) ->
## build/questcity_population.pck, mounted by quest_world.
## Usage: Godot --headless --path . --script res://converter/godot/pack_dir.gd -- --dir=res://gamedata/population,res://gamedata/vehicles --pack=<path>

const SOURCES := ["png", "jpg", "jpeg", "tga", "webp", "dds"]

var _pk := PCKPacker.new()
var _files := 0
var _bytes := 0
var _missing := 0
## `--raw`: every file as it is (sources too, no import substitution): data
## read with FileAccess / Image.load_png_from_buffer at run time (the UI's
## gamedata/ui -> build/questcity_ui.pck)
var _raw := false

func _init() -> void:
	var dir := ""
	var pack := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--dir=@"):
			# `--dir=@<list file>`: the comma / newline separated list read from a file (long delta lists pass
			# Windows' 32 K command-line limit)
			dir = FileAccess.get_file_as_string(a.trim_prefix("--dir=@")).replace("\r", "").replace("\n", ",")
		elif a.begins_with("--dir="):
			dir = a.trim_prefix("--dir=")
		elif a.begins_with("--pack="):
			pack = a.trim_prefix("--pack=")
		elif a == "--raw":
			_raw = true
		elif a.begins_with("--src="):
			_src = a.trim_prefix("--src=")
		elif a.begins_with("--with="):
			_with = a.trim_prefix("--with=")
	if dir == "" or pack == "" or _pk.pck_start(pack) != OK:
		push_error("[pack_dir] need --dir=res://... and a writable --pack=")
		quit(1)
		return
	# `--src=<folder on disk> --dir=res://<path>`: the folder's files packed as res://<path>/... (a delta made
	# outside the project, e.g. converter/population.py tiles --out build/pop_tiles -> res://gamedata/population)
	if _src != "":
		_walk_src(_src, dir)
		# `--with=res://...,...`: project folders packed beside the --src folder as the --dir mode packs them (imports
		# as their ETC2 variant), e.g. an exported ped in a small delta pack; no path may be in both
		for w in _with.split(",", false):
			_walk(w)
		_pk.flush()
		print("[pack_dir] %s: %d files, %.1f MB (from %s), %d imports without an ETC2 variant" % [pack, _files, _bytes / 1048576.0, _src, _missing])
		quit(0 if _missing == 0 else 1)
		return
	for d in dir.split(",", false):
		# a single file (e.g. res://gamedata/population/fuel_pumps.json) is packed as is
		if FileAccess.file_exists(d) and not DirAccess.dir_exists_absolute(d):
			_add(d)
		else:
			_walk(d)
	_pk.flush()
	print("[pack_dir] %s: %d files, %.1f MB, %d imports without an ETC2 variant" % [pack, _files, _bytes / 1048576.0, _missing])
	quit(0 if _missing == 0 else 1)

var _src := ""
var _with := ""   ## --with= (with --src only)

func _walk_src(d: String, res: String) -> void:
	for sub in DirAccess.get_directories_at(d):
		_walk_src(d.path_join(sub), res.path_join(sub))
	for fn in DirAccess.get_files_at(d):
		if _pk.add_file(res.path_join(fn), d.path_join(fn)) == OK:
			_files += 1
			var f := FileAccess.open(d.path_join(fn), FileAccess.READ)
			if f:
				_bytes += f.get_length()
		else:
			push_error("[pack_dir] cannot pack " + d.path_join(fn))

func _add(p: String) -> void:
	if _pk.add_file(p, p) == OK:
		_files += 1
		var f := FileAccess.open(p, FileAccess.READ)
		if f:
			_bytes += f.get_length()
	else:
		push_error("[pack_dir] cannot pack " + p)

func _walk(d: String) -> void:
	for sub in DirAccess.get_directories_at(d):
		_walk(d.path_join(sub))
	for fn in DirAccess.get_files_at(d):
		var p := d.path_join(fn)
		if _raw:
			if not fn.ends_with(".uid") and not fn.ends_with(".import") and fn != ".gdignore":
				_add(p)
			continue
		if fn.ends_with(".import"):
			var imp := ConfigFile.new()
			imp.load(p)
			var v: String = imp.get_value("remap", "path.etc2", imp.get_value("remap", "path", ""))
			if v == "" or not FileAccess.file_exists(v):
				_missing += 1
				push_error("[pack_dir] no imported (ETC2) file for " + p)
				continue
			_add(p)
			_add(v)
		elif fn.get_extension().to_lower() in SOURCES or fn.ends_with(".uid"):
			continue
		else:
			_add(p)
