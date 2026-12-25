extends SceneTree
## (12-24) A ScriptPed's LOD switch and component change never parse a glTF part on the main thread: what is drawn stays
## until the new parts and textures are in. Real data (gamedata/peds); skipped without it.
##   godot --headless --path . --script res://scripts/tests/test_script_ped_lod.gd

var _fails := 0

func check(ok: bool, what: String) -> void:
	print(("PASS " if ok else "FAIL ") + what)
	if not ok:
		_fails += 1

func _init() -> void:
	_run.call_deferred()

## A model with a real low LOD and a slot with a second exported drawable: [model, slot, drawable].
func _pick() -> Array:
	for m in ScriptPed.exported_models():
		if m.begins_with("player_"):
			continue
		var man := ScriptPed.model_manifest(m)
		var low := false
		var alt := []
		for cs in man.get("components", {}):
			var ds: Array = man["components"][cs].get("drawables", [])
			if not ds.is_empty() and (ds[0] as Dictionary).get("lods", {}).get("low", {}).has("glb"):
				low = true
			for d in range(1, ds.size()):
				if alt.is_empty() and bool(ds[d].get("exported", false)) and (ds[d] as Dictionary).has("glb"):
					alt = [int(cs), d]
		if low and not alt.is_empty():
			return [m] + alt
	return []

func _run() -> void:
	var pk := _pick()
	if pk.is_empty():
		print("SKIP: no exported ped with a low LOD and a second drawable")
		quit(0)
		return
	ScriptPed.OLD_LOD_READ = OS.get_environment("QC_OLD_SCRIPT_PED_LOD") == "1"   # (a --script run may set it before the environment is read)
	var model: String = pk[0]
	var cam := Camera3D.new()
	root.add_child(cam)
	cam.current = true
	var waited := 0
	while not ScriptPed.prefetch(model) and waited < 2000:
		waited += 1
		await process_frame
	check(waited < 2000, "%s is in after %d frames" % [model, waited])
	var ped := ScriptPed.new()
	ped.setup(model)
	ped.position = Vector3(0, 0, -5)
	root.add_child(ped)
	check(ped.built and ped.lod == "high", "built at the high LOD")
	var c: int = pk[1]
	var d: int = pk[2]
	var part := ScriptPed.outfit_parts(model, {c: [d, 0, 0]}, "high", c)
	check(part.size() == 1 and not ScriptPed._parts.has(part[0]), "drawable %d of slot %d is not in yet" % [d, c])
	ped.position = Vector3(0, 0, -120)   # (12-24: a ped made this far away is built low at once: test_small_freezes_1224)
	var parsed := ScriptPed.sync_parses
	var before: Array = ped.part_meshes.get(c, []).duplicate()
	ped.set_component(c, d, 0)
	check(not ScriptPed._parts.has(part[0]) and ped._pending_slots.has(c) and ped.part_meshes.get(c, []) == before,
		"SET_PED_COMPONENT_VARIATION parses nothing here and keeps the slot's part")
	var frames := 0
	while (ped.lod != "low" or not ped._pending_slots.is_empty()) and frames < 3000:
		frames += 1
		await process_frame
	check(ped.lod == "low", "the low LOD is drawn after %d frames" % frames)
	check(ped._pending_slots.is_empty(), "the new drawable is drawn")
	var want := ScriptPed.outfit_parts(model, ped.outfit, "low")
	var all_in := true
	for p in want:
		all_in = all_in and ScriptPed._parts.has(p)
	check(all_in and not want.is_empty(), "its %d parts are templates" % want.size())
	ped.position = Vector3(0, 0, -5)
	frames = 0
	while ped.lod != "high" and frames < 3000:
		frames += 1
		await process_frame
	check(ped.lod == "high" and not (ped.part_meshes.get(c, []) as Array).is_empty(), "back to the high LOD near the camera (%d frames)" % frames)
	check(ScriptPed.sync_parses == parsed, "no part was parsed in a frame (%d)" % (ScriptPed.sync_parses - parsed))
	print("RESULT " + ("PASS" if _fails == 0 else "FAIL (%d)" % _fails))
	quit(1 if _fails > 0 else 0)
