extends SceneTree
## Missions round 28: mounts the missions delta packs as the headset would (ScriptHost.mount_missions_packs, the folder
## from QC_MISSIONS_PACK_DIR) and checks a few files they carry can be opened through the mounted pack.
## Run: QC_MISSIONS_PACK_DIR=<repo>/build Godot --headless --path . --script res://scripts/script_vm/tests/check_missions_packs.gd

func _init() -> void:
	ScriptHost.mount_missions_packs()
	print("[check_missions_packs] mounted: %s" % [ScriptHost.missions_packs])
	var ok := not ScriptHost.missions_packs.is_empty()
	for p in ["res://gamedata/quest_interiors/interiors.json", "res://gamedata/population/script_scenarios/index.json",
			"res://gamedata/ui/movies/heist_jewellery.json", "res://gamedata/props/prop_jewel_02a.glb"]:
		var f := FileAccess.open(p, FileAccess.READ)
		print("[check_missions_packs] %s: %s" % [p, "%d bytes" % f.get_length() if f != null else "MISSING"])
		ok = ok and f != null
	print("[check_missions_packs] %s" % ("PASS" if ok else "FAIL"))
	quit(0 if ok else 1)
