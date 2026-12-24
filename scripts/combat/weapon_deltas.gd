class_name WeaponDeltas
extends RefCounted
## Weapon deltas (the revolver round, 11-06): weapons the main weapons pack does not have, exported on their own by
## the converter (converter/weapons.py export --delta, converter/gta5/audio_weapons.py --delta) into build/weapons_<name>/
## and packed as questcity_weapons_<name>.pck (converter/godot/pack_dir.gd --src=... --dir=res://gamedata/weapons).
## A delta's files sit beside the main pack's under res://gamedata/weapons and never replace one of them:
##   weapons_delta_<name>.json        {"weapons", "components", "shop"}: merged into WeaponData (new names only)
##   weapon_audio_delta_<name>.json   {"items", "reloads"}: merged into WeaponAudio's tables
##   weapon_sounds_delta_<name>.json  the sound graph's new sounds: merged into WeaponAudio's
##   audio/waves_delta_<name>.json    the new waves' index: merged into GtaAudioBank's weapons waves
##   models/*.glb, audio/<bank>/*.wav the delta's models and waves (raw, as the main pack's)
## Mounting: the first lookup mounts every delta pack found (the app's files folder on the headset; the checkout's
## build/ folder on the desktop) whose json is not already under res://gamedata/weapons.

const DIR := "res://gamedata/weapons"
const PACKS := ["questcity_weapons_revolver.pck", "questcity_weapons_petrolcan.pck"]   ## (missions round 31: the jerry can, WEAPON_PETROLCAN)
const PACK_DIRS := ["user://", "/sdcard/Android/data/com.questcity.game/files/", "res://build/"]

static var _mounted := false
static var mounted_packs: Array = []

## Mounts the delta packs (once; safe to call again).
static func mount() -> void:
	if _mounted:
		return
	_mounted = true
	for pk in PACKS:
		var name := str(pk).trim_prefix("questcity_weapons_").trim_suffix(".pck")
		if FileAccess.file_exists(DIR.path_join("weapons_delta_%s.json" % name)):
			continue   # (already there: the desktop's gamedata, or the main pack carries it)
		# (QC_WEAPON_DELTAS=<folder>: another folder holding the packs, e.g. the main checkout's build/ for a worktree)
		var dirs: Array = PACK_DIRS.duplicate()
		if OS.get_environment("QC_WEAPON_DELTAS") != "":
			dirs.push_front(OS.get_environment("QC_WEAPON_DELTAS").replace("\\", "/").trim_suffix("/") + "/")
		for d in dirs:
			var p := str(d) + str(pk)
			var gp := ProjectSettings.globalize_path(p) if p.begins_with("res://") else p
			if FileAccess.file_exists(gp):
				var ok := ProjectSettings.load_resource_pack(gp, false)
				print("[weapons] delta pack %s: %s" % [gp, ok])
				if ok:
					mounted_packs.append(gp)
				break

## The delta files of a kind under res://gamedata/weapons (or a sub folder): "weapons_delta_", ...
static func files(prefix: String, sub := "") -> Array:
	mount()
	var dir := DIR.path_join(sub) if sub != "" else DIR
	var out: Array = []
	for f in DirAccess.get_files_at(dir):
		if f.begins_with(prefix) and f.ends_with(".json"):
			out.append(dir.path_join(f))
	out.sort()
	return out

static func read(path: String) -> Dictionary:
	var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	return d if d is Dictionary else {}

## Adds `add`'s entries to `into` (the main data's own entries are never replaced).
static func merge_new(into: Dictionary, add: Dictionary) -> int:
	var n := 0
	for k in add:
		if not into.has(k):
			into[k] = add[k]
			n += 1
	return n
