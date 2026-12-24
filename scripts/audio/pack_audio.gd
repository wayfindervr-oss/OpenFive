extends SceneTree
## Packs gamedata/audio (converter/gta5/audio_export.py output) into
## build/questcity_audio.pck, mounted at res:// beside questcity_gamedata.pck
## (see scripts/audio/proposals/quest_world_audio_pack.patch). Kept separate from
## the world pack so audio re-exports never force a world rebuild.
##   _tools\godot\Godot_v4.7.2-stable_win64_console.exe --headless --path . --script res://scripts/audio/pack_audio.gd

const SRC := "res://gamedata/audio"
const OUT := "build/questcity_audio.pck"
const SKIP := ["radio_testvec.json"]

func _init() -> void:
	var pk := PCKPacker.new()
	var out := ProjectSettings.globalize_path("res://" + OUT)
	DirAccess.make_dir_recursive_absolute(out.get_base_dir())
	if pk.pck_start(out) != OK:
		push_error("cannot write " + out)
		quit(1)
		return
	var n := _add_dir(pk, SRC)
	pk.flush(false)
	print("packed %d files into %s" % [n, out])
	quit(0)

func _add_dir(pk: PCKPacker, dir: String) -> int:
	var n := 0
	var d := DirAccess.open(dir)
	if d == null:
		return 0
	for f in d.get_files():
		if f in SKIP:
			continue
		var p := dir + "/" + f
		pk.add_file(p, ProjectSettings.globalize_path(p))
		n += 1
	for sub in d.get_directories():
		n += _add_dir(pk, dir + "/" + sub)
	return n
