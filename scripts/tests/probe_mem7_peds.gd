extends SceneTree
## Memory round 7 (11-02) probe (desktop, game files): Godot's static memory an ambient ped outfit's template holds
## (AmbientPed.build_template: the glb's scene, LODs merged; materials not applied) and its packed clone source.
## Run: Godot --headless --path . --script res://scripts/tests/probe_mem7_peds.gd [-- --n=10]

func _mb(b: int) -> float:
	return b / 1048576.0

func _initialize() -> void:
	var n := 10
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--n="):
			n = int(a.substr(4))
	var specs: Array = []
	for m in DirAccess.get_directories_at("res://gamedata/population/peds"):
		if not m.begins_with("a_m_") and not m.begins_with("a_f_"):
			continue
		var d := "peds/%s/0" % m
		if FileAccess.file_exists("res://gamedata/population/%s/ped.json" % d):
			specs.append([d, m])
		if specs.size() >= n:
			break
	var held: Array = []
	var s0 := OS.get_static_memory_usage()
	for s in specs:
		var a := OS.get_static_memory_usage()
		var t := AmbientPed.build_template(s[0], s[1])
		var b := OS.get_static_memory_usage()
		var meshes := 0
		var imp := 0
		var sc: Node = t.get("scene")
		if sc != null:
			for mi in sc.find_children("*", "MeshInstance3D", true, false):
				meshes += 1
				for k in mi.get_meta_list():
					if mi.get_meta(k) is ImporterMesh:
						imp += 1
		print("[probe_mem7_peds] %-24s template %5.1f MB static, %d meshes, %d ImporterMesh metas, manifest keys %d" % [s[1], _mb(b - a), meshes, imp, (t.get("man", {}) as Dictionary).size()])
		held.append(t)
	print("[probe_mem7_peds] %d templates %.1f MB static" % [held.size(), _mb(OS.get_static_memory_usage() - s0)])
	for t: Dictionary in held:
		if t.get("scene") is Node:
			(t["scene"] as Node).free()
	quit(0)
