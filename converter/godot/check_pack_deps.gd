extends SceneTree
## Pack check (pack v12): every unit's external dependencies (materials, texture arrays) exist, and every live
## single-page material's dependencies too, without loading the meshes (ResourceLoader.get_dependencies reads
## the headers only). Prints the broken ones and a summary.
##   Godot --headless --path . --script res://converter/godot/check_pack_deps.gd [-- --root=res://gamedata/quest]
## World-pack round (stability round 7's white hillsides): `--src=<intermediates>` also counts material-less surfaces.
## A single-page surface references its material file <kind>_<page>.tres (quest_bake._material); a surface baked
## with a null material (s4485d7's blend surface: Godot draws it flat white) leaves no such dependency, so a
## surface of the unit's qmesh header (<src>/m/<unit>.qmesh) whose material file is not among the .res's
## dependencies is bare. Grouped surfaces carry their material inside the .res and cannot be bare. `--bare-only`
## skips the existence checks (the audit alone: read-only, headers only); `--bare-list=<file>` writes the bare
## units' ids, one per line (build_quest_pack.godot_stage re-bakes them before the pack).

func _dep_path(d: String) -> String:
	# "uid://...::Type::res://path" (4.x) or a plain path
	var parts := d.split("::")
	return parts[parts.size() - 1]

func _init() -> void:
	var root := "res://gamedata/quest"
	var src := ""
	var bare_only := false
	var bare_list := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--root="):
			root = a.trim_prefix("--root=")
		elif a.begins_with("--src="):
			src = a.trim_prefix("--src=")
		elif a == "--bare-only":
			bare_only = true
		elif a.begins_with("--bare-list="):
			bare_list = a.trim_prefix("--bare-list=")
	var bare_ids := PackedStringArray()
	var bare_units := 0
	var bare_surfs := 0
	var bare_kinds := {}
	var no_qmesh := 0
	var man = JSON.parse_string(FileAccess.get_file_as_string(root + "/manifest.json"))
	var t0 := Time.get_ticks_msec()
	var checked := {}
	var bad_units := 0
	var missing := {}
	var n := 0
	for uid in man["units"]:
		var res: String = man["units"][uid]["res"]
		n += 1
		if not FileAccess.file_exists(res):
			bad_units += 1
			missing[res] = true
			print("[deps] MISSING unit ", res)
			continue
		var broken := false
		var deps := ResourceLoader.get_dependencies(res)
		if src != "":
			var nb := _bare(src + "/m/%s.qmesh" % uid, root, deps, bare_kinds)
			if nb < 0:
				no_qmesh += 1
			elif nb > 0:
				bare_units += 1
				bare_surfs += nb
				bare_ids.append(uid)
				if bare_units <= 50:
					print("[deps] BARE unit %s: %d surface(s) without a material" % [uid, nb])
		for d in deps:
			if bare_only:
				break
			var p := _dep_path(d)
			if not checked.has(p):
				var ok := FileAccess.file_exists(p) or ResourceLoader.exists(p)
				# a material: its own dependencies too
				if ok and p.ends_with(".tres"):
					for d2 in ResourceLoader.get_dependencies(p):
						var p2 := _dep_path(d2)
						if not (FileAccess.file_exists(p2) or ResourceLoader.exists(p2)):
							ok = false
							print("[deps] material %s -> missing %s" % [p, p2])
				checked[p] = ok
			if not checked[p]:
				broken = true
				missing[p] = true
		if broken:
			bad_units += 1
			print("[deps] BROKEN unit ", uid)
		if n % 20000 == 0:
			print("[deps] %d units (%d s)" % [n, (Time.get_ticks_msec() - t0) / 1000])
	print("[deps] %d units, %d broken, %d distinct dependencies checked, %d missing (%d s)" % [
		n, bad_units, checked.size(), missing.size(), (Time.get_ticks_msec() - t0) / 1000])
	if src != "":
		print("[deps] material-less surfaces: %d in %d units (by kind %s); %d units without a qmesh header" % [
			bare_surfs, bare_units, bare_kinds, no_qmesh])
		if bare_list != "":
			var lf := FileAccess.open(bare_list, FileAccess.WRITE)
			for uid in bare_ids:
				lf.store_line(uid)
			lf.close()
	quit(0 if bad_units == 0 and bare_units == 0 else 1)

## The surfaces of the unit's qmesh whose single-page material file is not a dependency of its .res
## (-1: no qmesh header to compare with).
func _bare(qpath: String, root: String, deps: PackedStringArray, kinds: Dictionary) -> int:
	var f := FileAccess.open(qpath, FileAccess.READ)
	if f == null or f.get_buffer(4).get_string_from_ascii() != "QMSZ":
		return -1
	var head = JSON.parse_string(f.get_buffer(f.get_32()).get_string_from_utf8())
	if not head is Dictionary:
		return -1
	var have := {}
	for d in deps:
		have[_dep_path(d)] = true
	var nb := 0
	for s in head.get("surfaces", []):
		if (s.get("pages", []) as Array).size() > 1:
			continue
		var p := root + "/t/%s_%s.tres" % [s["kind"], s["array"]]
		if not have.has(p):
			nb += 1
			kinds[s["kind"]] = int(kinds.get(s["kind"], 0)) + 1
	return nb
