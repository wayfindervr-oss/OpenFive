extends SceneTree
## Packs an explicit list of project files into a .pck, each at its own res:// path (missions round 28: the missions
## delta pack, converter/missions_delta.py writes the list). One path per line, with or without res:// (blank lines and
## lines starting with # are skipped); a listed file that is missing fails the pack.
## Usage: Godot --headless --path . --script res://converter/godot/pack_files.gd -- --list=<file> --pack=<out.pck>

func _init() -> void:
	var list := ""
	var pack := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--list="):
			list = a.trim_prefix("--list=")
		elif a.begins_with("--pack="):
			pack = a.trim_prefix("--pack=")
	var pk := PCKPacker.new()
	if list == "" or pack == "" or pk.pck_start(pack) != OK:
		push_error("[pack_files] need --list= and a writable --pack=")
		quit(1)
		return
	var n := 0
	var bytes := 0
	var missing: PackedStringArray = []
	for line in FileAccess.get_file_as_string(list).split("\n", false):
		var p := line.strip_edges()
		if p == "" or p.begins_with("#"):
			continue
		if not p.begins_with("res://"):
			p = "res://" + p
		var src := ProjectSettings.globalize_path(p)
		# (missions round 30: a clip's binary and its remap that pack_story converted into its --anims-bin cache,
		# build/anims_bin/anims/<dict>/<clip>.qcb.res / .tres.remap, packed at their gamedata/anims path)
		if not FileAccess.file_exists(src) and p.begins_with("res://gamedata/anims/") and (p.ends_with(".qcb.res") or p.ends_with(".tres.remap")):
			var alt := ProjectSettings.globalize_path("res://build/anims_bin/anims/" + p.trim_prefix("res://gamedata/anims/"))
			if FileAccess.file_exists(alt):
				src = alt
		if not FileAccess.file_exists(src):
			missing.push_back(p)
			continue
		if pk.add_file(p, src) != OK:
			missing.push_back(p + " (add failed)")
			continue
		n += 1
		bytes += _size(src)
	if not missing.is_empty():
		push_error("[pack_files] %d listed files missing: %s" % [missing.size(), ", ".join(missing.slice(0, 20))])
		quit(1)
		return
	pk.flush()
	print("[pack_files] %s: %d files, %.1f MB" % [pack, n, bytes / 1048576.0])
	quit(0)

static func _size(path: String) -> int:
	var f := FileAccess.open(path, FileAccess.READ)
	return f.get_length() if f != null else 0
