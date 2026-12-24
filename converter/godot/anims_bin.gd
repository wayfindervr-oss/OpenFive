extends SceneTree
## Loader jam 10-30 (converter/FORMATS.md "Loader jam and vehicle-entry freeze (10-30)"): the animation clips the
## converter writes as text resources (.tres), re-saved as zstd-compressed binary resources for the headset, as a
## delta pack of Godot remaps: for every <clip>.tres under the given folders, <clip>.qcb.res (the same Animation,
## ResourceSaver FLAG_COMPRESS) and <clip>.tres.remap ([remap] path="res://.../<clip>.qcb.res"). ResourceLoader follows
## the remap for every load of <clip>.tres (ResourceLoader::_path_remap), so no path in the game or its JSON changes and
## the text clip stays in its own pack; without this pack everything loads the text as before.
## Why: a text clip of ~300 KB is ~150 reads of 2 KB through the pack (each a JNI call to Godot's Android file handler,
## under one lock shared by every thread) and its parse; the binary one is ~20% of the bytes in ~4 KB blocks and
## parses ~4-10x faster (desktop: veh@std@ds@base/sit 28 ms text, 7 ms compressed binary).
## Usage:
##   Godot --headless --path . --script res://converter/godot/anims_bin.gd -- --dir=res://gamedata/weapons/anims,res://gamedata/population/anims,res://gamedata/chars/anims,res://gamedata/anims --out=<folder>
## (memory round 10-31: every clip dictionary scripts can request, res://gamedata/anims, not only veh@*; the story pack
## carries its own dictionaries' binaries as well: pack_story.gd --anims-bin)
##   Godot --headless --path . --script res://converter/godot/pack_dir.gd -- --src=<folder> --dir=res://gamedata --pack=build/questcity_anims_bin.pck
## (--dir entries ending in "*" take every folder starting with that name; files whose .qcb.res in --out is newer than
## the .tres are kept; the sources manifest, MANIFEST, is written for every clip either way.)

const SUFFIX := ".qcb.res"
## Loader jam 11-01: the MD5 of every text clip the pack stands for, "<res path> <md5>" a line, packed with it as
## res://gamedata/_anims_bin/sources.txt. QuestWorld compares it with the MD5s in the directories of the text-clip
## packs pushed after this one (a repack with the same clips, e.g. every tools/build_apk.ps1 run's weapons pack, no
## longer turns the binary clips off; a re-exported clip that differs still does).
const MANIFEST := "_anims_bin/sources.txt"
const MANIFEST_RES := "res://gamedata/" + MANIFEST

var _sources := PackedStringArray()

var _out := ""
var _n := 0
var _kept := 0
var _bad := 0
var _in_bytes := 0
var _out_bytes := 0

func _init() -> void:
	var dirs := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--dir="):
			dirs = a.trim_prefix("--dir=")
		elif a.begins_with("--out="):
			_out = a.trim_prefix("--out=")
	if dirs == "" or _out == "":
		push_error("[anims_bin] need --dir=res://gamedata/... and --out=<folder>")
		quit(1)
		return
	var t0 := Time.get_ticks_msec()
	for d in dirs.split(",", false):
		if d.ends_with("*"):
			var base := d.trim_suffix("*")
			var parent := base.get_base_dir()
			var pre := base.get_file()
			for sub in DirAccess.get_directories_at(parent):
				if sub.begins_with(pre):
					_walk(parent.path_join(sub))
		else:
			_walk(d)
	DirAccess.make_dir_recursive_absolute(_out.path_join(MANIFEST).get_base_dir())
	var mf := FileAccess.open(_out.path_join(MANIFEST), FileAccess.WRITE)
	mf.store_string("\n".join(_sources) + "\n")
	mf.close()
	print("[anims_bin] %d clips re-saved, %d kept, %d not animations; %.1f MB text -> %.1f MB binary, %.0f s (out %s)" % [
		_n, _kept, _bad, _in_bytes / 1048576.0, _out_bytes / 1048576.0, (Time.get_ticks_msec() - t0) / 1000.0, _out])
	quit(0)

func _walk(d: String) -> void:
	for sub in DirAccess.get_directories_at(d):
		_walk(d.path_join(sub))
	for f in DirAccess.get_files_at(d):
		if f.ends_with(".tres"):
			_convert(d.path_join(f))

func _convert(src: String) -> void:
	var r := convert_one(src, _out)
	if r >= 0:
		_sources.append("%s %s" % [src, FileAccess.get_md5(src)])
	if r == 0:
		_kept += 1
	elif r < 0:
		_bad += 1
	else:
		_n += 1
		_in_bytes += FileAccess.get_file_as_bytes(src).size()
		_out_bytes += FileAccess.get_file_as_bytes(bin_disk_path(src, _out)).size()

## <out>/<rel>.qcb.res of res://gamedata/<rel>.tres
static func bin_disk_path(src: String, out: String) -> String:
	return out.path_join((src.get_basename() + SUFFIX).trim_prefix("res://gamedata/"))

## <out>/<rel>.tres.remap of res://gamedata/<rel>.tres
static func remap_disk_path(src: String, out: String) -> String:
	return out.path_join((src + ".remap").trim_prefix("res://gamedata/"))

## One clip: 1 re-saved, 0 kept (its binary in `out` is at least as new as the text), -1 not an animation / not saved.
## (pack_story.gd uses it too: memory round 10-31, the story pack carries the binaries of the clips it packs.)
static func convert_one(src: String, out: String) -> int:
	var bin_res := src.get_basename() + SUFFIX
	var bin_disk := bin_disk_path(src, out)
	var remap_disk := remap_disk_path(src, out)
	if FileAccess.file_exists(bin_disk) and FileAccess.file_exists(remap_disk) \
			and FileAccess.get_modified_time(bin_disk) >= FileAccess.get_modified_time(src):
		return 0
	var a := ResourceLoader.load(src, "", ResourceLoader.CACHE_MODE_IGNORE) as Animation
	if a == null:
		return -1
	DirAccess.make_dir_recursive_absolute(bin_disk.get_base_dir())
	if ResourceSaver.save(a, bin_disk, ResourceSaver.FLAG_COMPRESS) != OK:
		push_error("[anims_bin] cannot save " + bin_disk)
		return -1
	var f := FileAccess.open(remap_disk, FileAccess.WRITE)
	f.store_string("[remap]\n\npath=\"%s\"\n" % bin_res)
	f.close()
	return 1
