extends SceneTree
## Packs the story data a mission run needs for the headset (build/questcity_story.pck, mounted by ScriptHost when
## res://gamedata/scripts is not in the project): the story set's scripts, and from one or more harness asset lists
## (scripts/script_vm/tests/run_scripted_story.gd writes build/story_assets_<plan>.json) the clip dictionaries,
## cutscenes (+ their props), ped models (+ the player's), prop models, vehicle models, vehicle recordings and
## waypoint routes the run loaded, plus the small shared tables (anims / props / cutscenes / waypoints indexes,
## gamedata/ai, map_objects.json). Files go in as they are: peds, props and cutscene props are glTF read at run time.
## Usage: Godot --headless --path . --script res://converter/godot/pack_story.gd -- \
##     --assets=res://build/story_assets_armenian2.json[,...] --scripts=res://build/story_scripts.txt \
##     --pack=build/questcity_story.pck [--skip=vehicles]
## --skip=vehicles (the one folder it supports): folders another pack of the same install already carries whole (the release's
## questcity_population.pck holds all of gamedata/vehicles, imports included): their models are not packed again here
## (the 12-22 release story pack carried 887 vehicles a second time, 25 GiB of files plus their imported textures).
## (story_scripts.txt: gta5.ysc_survey.story_set, one script name per line: 484 scripts, 159 MB)
## Memory round 10-31: every clip (.tres) of the clip dictionaries it packs goes in with its compressed binary and a
## Godot remap (converter/godot/anims_bin.gd: <clip>.qcb.res + <clip>.tres.remap), converted into --anims-bin=<folder>
## (default build/anims_bin, the same cache anims_bin.gd writes; clips whose binary there is newer are reused), so a
## rebuilt story pack never carries text clips without their binaries and never needs questcity_anims_bin.pck to be
## newer than it. --anims-bin=0: text only, as before.

const G := "res://gamedata"

var _pk := PCKPacker.new()
var _files := 0
var _bytes := 0
var _seen := {}
var _missing: PackedStringArray = []
var _bin_out := ""   ## the binary clips' folder on disk ("" = off)
var _bin_n := 0
var _bin_bytes := 0
const AnimsBin := preload("res://converter/godot/anims_bin.gd")

func _init() -> void:
	var assets := ""
	var scripts := ""
	var pack := ""
	var skip := {}
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--assets="):
			assets = a.trim_prefix("--assets=")
		elif a.begins_with("--scripts="):
			scripts = a.trim_prefix("--scripts=")
		elif a.begins_with("--pack="):
			pack = a.trim_prefix("--pack=")
		elif a.begins_with("--skip="):
			for k in a.trim_prefix("--skip=").split(",", false):
				skip[k.strip_edges()] = true
		elif a.begins_with("--anims-bin="):
			_bin_out = a.trim_prefix("--anims-bin=")
	if _bin_out == "":
		_bin_out = ProjectSettings.globalize_path("res://build/anims_bin")
	elif _bin_out == "0":
		_bin_out = ""
	if assets == "" or scripts == "" or pack == "" or _pk.pck_start(pack) != OK:
		push_error("[pack_story] need --assets=, --scripts= and a writable --pack=")
		quit(1)
		return
	for n in FileAccess.get_file_as_string(scripts).split("\n", false):
		_file("%s/scripts/%s.qsc" % [G, n.strip_edges()])
	var lists := {}
	for p in assets.split(",", false):
		var d = JSON.parse_string(FileAccess.get_file_as_string(p))
		if d is Dictionary:
			for k in d:
				if d[k] is Array:
					for v in d[k]:
						lists.get_or_add(k, {})[String(v)] = true
				else:
					lists.get_or_add(k, {})[String(d[k])] = true
	# + the script brains' world points (gta5.worldpoints) and the vehicle index (the model-class tests read its types)
	for k in ["anims/index.json", "props/index.json", "cutscenes/index.json", "waypoints/index.json", "map_objects.json",
			"script_brains/world_points.json", "script_brains/mission_interiors.json", "vehicles/index.json"]:
		_file("%s/%s" % [G, k])
	_dir(G + "/ai")
	_dir(G + "/cutscenes/_props")
	# the host's own clip sets: deaths and pistol aim (ScriptCombat), the seat clips (seats.gd), locomotion
	var anims: Dictionary = lists.get("anims", {})
	for d in ["dam_ko@shot", "weapons@pistol@", "move_m@generic", "move_m@gangster@generic"]:
		anims[d] = true
	_seat_dicts(JSON.parse_string(FileAccess.get_file_as_string(G + "/ai/seat_clips.json")), anims)
	for d in anims:
		_dir("%s/anims/%s" % [G, d])
	for c in lists.get("cutscenes", {}):
		_dir("%s/cutscenes/%s" % [G, c])
	var peds: Dictionary = lists.get("peds", {})
	for m in lists.get("player_model", {}):
		peds[m] = true
	for m in peds:
		_dir("%s/peds/%s" % [G, m])
	if not skip.has("vehicles"):
		for m in lists.get("vehicles", {}):
			_dir("%s/vehicles/%s" % [G, m])
	# a prop's glb and the textures named after it (props/<model>_<texture>.png); the folder is listed once (listing it
	# again for every prop was most of the step's time on the release's 3186 props)
	var prop_files := DirAccess.get_files_at(G + "/props") if not lists.get("props", {}).is_empty() else PackedStringArray()
	for m in lists.get("props", {}):
		for fn in prop_files:
			if not fn.begins_with(m):
				continue
			if fn == m + ".glb":
				_file("%s/props/%s" % [G, fn])
			elif fn.begins_with(m + "_") and fn.ends_with(".png.import"):
				_imported("%s/props/%s" % [G, fn])
			elif fn.begins_with(m + "_") and fn.ends_with(".png"):
				_file("%s/props/%s" % [G, fn])
	for r in lists.get("recordings", {}):
		_file("%s/recordings/%s.json" % [G, r])
	for w in lists.get("waypoints", {}):
		_file("%s/waypoints/%s.json" % [G, w])
	_pk.flush()
	print("[pack_story] %s: %d files, %.1f MB (binary clips %d, %.1f MB); missing %d %s" % [pack, _files, _bytes / 1048576.0,
		_bin_n, _bin_bytes / 1048576.0, _missing.size(), str(_missing).left(400)])
	quit(0)

func _seat_dicts(o, out: Dictionary) -> void:
	if o is Dictionary:
		for k in o:
			if (k == "dict" or k == "dictionary") and o[k] is String:
				out[String(o[k]).to_lower()] = true
			else:
				_seat_dicts(o[k], out)
	elif o is Array:
		for v in o:
			_seat_dicts(v, out)

func _file(p: String) -> void:
	if _seen.has(p):
		return
	_seen[p] = true
	if not FileAccess.file_exists(p):
		_missing.push_back(p)
		return
	if _pk.add_file(p, p) == OK:
		_files += 1
		var f := FileAccess.open(p, FileAccess.READ)
		if f != null:
			_bytes += f.get_length()
	else:
		push_error("[pack_story] cannot pack " + p)

func _dir(d: String) -> void:
	if not DirAccess.dir_exists_absolute(d):
		_missing.push_back(d)
		return
	for sub in DirAccess.get_directories_at(d):
		_dir(d.path_join(sub))
	var files := DirAccess.get_files_at(d)
	for fn in files:
		if fn.ends_with(".glb.import"):
			continue  # glTF is read as a file at run time (GLTFDocument), not as the imported scene
		if fn.ends_with(".import"):
			_imported(d.path_join(fn))
		elif not fn.ends_with(".uid") and fn != ".gdignore":  # sources too: glTF may reference its images by file
			_file(d.path_join(fn))
			if _bin_out != "" and fn.ends_with(".tres") and d.begins_with(G + "/anims/"):
				_anim_bin(d.path_join(fn))

## A clip's compressed binary and its remap (anims_bin.gd), next to the text clip in the pack.
func _anim_bin(src: String) -> void:
	if AnimsBin.convert_one(src, _bin_out) < 0:
		return   # (not an Animation: the text stays the only copy)
	var bin_disk := AnimsBin.bin_disk_path(src, _bin_out)
	var remap_disk := AnimsBin.remap_disk_path(src, _bin_out)
	if _pk.add_file(src.get_basename() + AnimsBin.SUFFIX, bin_disk) == OK and _pk.add_file(src + ".remap", remap_disk) == OK:
		_bin_n += 1
		_bin_bytes += FileAccess.get_file_as_bytes(bin_disk).size()
	else:
		push_error("[pack_story] cannot pack the binary of " + src)

## An imported file (textures): its .import remap and the Quest's ETC2 variant, as pack_dir.gd packs them.
func _imported(imp_path: String) -> void:
	var imp := ConfigFile.new()
	if imp.load(imp_path) != OK:
		_missing.push_back(imp_path)
		return
	var v: String = imp.get_value("remap", "path.etc2", imp.get_value("remap", "path", ""))
	if v == "" or not FileAccess.file_exists(v):
		_missing.push_back(imp_path + " (no ETC2 import)")
		return
	_file(imp_path)
	_file(v)
