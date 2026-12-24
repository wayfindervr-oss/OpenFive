extends SceneTree
## Memory round 7 (11-02) probe (desktop, game files): Godot's static memory a vehicle template holds (the parsed glb's
## scene, GtaVehicleModel._parse_template on the main thread) and how much of it is the unmerged ImporterMeshes the
## template keeps as "unmerged" metas (CPU vertex arrays). Run:
##   Godot --headless --path . --script res://scripts/tests/probe_mem7_vehicles.gd [-- --models=tailgater,bus,...]

const MODELS := ["tailgater", "asea", "bus", "sultan", "buffalo", "emperor", "pounder", "phantom", "taxi", "police"]

func _mb(b: int) -> float:
	return b / 1048576.0

func _unmerged_bytes(n: Node) -> PackedInt64Array:
	var b := 0
	var c := 0
	var seen := {}
	for mi in n.find_children("*", "MeshInstance3D", true, false):
		var gm: Variant = mi.get_meta("unmerged", null)
		if gm is ImporterMesh and not seen.has(gm):
			seen[gm] = true
			c += 1
			for s in (gm as ImporterMesh).get_surface_count():
				for a in (gm as ImporterMesh).get_surface_arrays(s):
					if a is PackedVector3Array:
						b += (a as PackedVector3Array).size() * 12
					elif a is PackedVector2Array:
						b += (a as PackedVector2Array).size() * 8
					elif a is PackedFloat32Array:
						b += (a as PackedFloat32Array).size() * 4
					elif a is PackedInt32Array:
						b += (a as PackedInt32Array).size() * 4
					elif a is PackedColorArray:
						b += (a as PackedColorArray).size() * 16
					elif a is PackedByteArray:
						b += (a as PackedByteArray).size()
	return PackedInt64Array([c, b])

func _initialize() -> void:
	var models: Array = MODELS
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--models="):
			models = Array(a.substr(9).split(",", false))
	# (a --script run may compile these classes before the Game autoload: their static initialisers can be skipped)
	if GtaVehicleModel._tpl_mutex == null:
		GtaVehicleModel._tpl_mutex = Mutex.new()
	if LoaderWatch._mtx == null:
		LoaderWatch._mtx = Mutex.new()
	var total_un := 0
	var s0 := OS.get_static_memory_usage()
	var held: Array = []
	for m: String in models:
		if not GtaVehicleModel.exists(m):
			continue
		var a := OS.get_static_memory_usage()
		var t0 := Time.get_ticks_usec()
		GtaVehicleModel._parse_template(m)
		var parse_ms := (Time.get_ticks_usec() - t0) / 1000.0
		var out: Dictionary = GtaVehicleModel._tpl_done.get(m, {})
		var sc: Node = out.get("scene")
		# (the template's texture requests: finished, taken and dropped, so only the template is measured)
		for p: String in out.get("tex_paths", []):
			while ResourceLoader.load_threaded_get_status(p) == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
				OS.delay_msec(2)
			ResourceLoader.load_threaded_get(p)
		var b := OS.get_static_memory_usage()
		var u := _unmerged_bytes(sc) if sc != null else PackedInt64Array([0, 0])
		total_un += u[1]
		var un_static := 0
		if sc != null:
			# what dropping the metas frees
			var c0 := OS.get_static_memory_usage()
			var keep := {}
			for mi in sc.find_children("*", "MeshInstance3D", true, false):
				if mi.has_meta("unmerged"):
					keep[mi] = mi.get_meta("unmerged")
			held.append(sc)
			print("[probe_mem7_veh] %-10s template %6.1f MB static, %d unmerged ImporterMeshes (%.1f MB of arrays), parsed in %.0f ms; glass %d boxes, rim %s" % [m, _mb(b - a), u[0], _mb(u[1]), parse_ms, (out.get("glass", {}) as Dictionary).size(), out.get("rim", "-")])
	var s1 := OS.get_static_memory_usage()
	print("[probe_mem7_veh] %d templates %.1f MB static; unmerged arrays %.1f MB" % [held.size(), _mb(s1 - s0), _mb(total_un)])
	var c0 := OS.get_static_memory_usage()
	for sc: Node in held:
		for mi in sc.find_children("*", "MeshInstance3D", true, false):
			if mi.has_meta("unmerged") and str(mi.name) != "body_hd" :
				mi.remove_meta("unmerged")
	var c1 := OS.get_static_memory_usage()
	print("[probe_mem7_veh] metas dropped except the hd body's: %+.1f MB static" % _mb(c1 - c0))
	for sc: Node in held:
		for mi in sc.find_children("*", "MeshInstance3D", true, false):
			if mi.has_meta("unmerged"):
				print("   kept on %s/%s" % [sc.name, mi.name])
				mi.remove_meta("unmerged")
	var c2 := OS.get_static_memory_usage()
	print("[probe_mem7_veh] every meta dropped: %+.1f MB static" % _mb(c2 - c0))
	for sc: Node in held:
		sc.free()
	quit(0)
