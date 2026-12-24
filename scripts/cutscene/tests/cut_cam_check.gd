extends SceneTree
## Our cutscene camera (runtime, headless) against the game's (bar/reference/cut_times.csv): position and
## heading per row, as CutsceneView FOLLOW would place it.
## Godot --headless --path . --script res://scripts/cutscene/tests/cut_cam_check.gd

const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")

func _init() -> void:
	var host := ScriptHost.new(true)
	host.player = Node3D.new()
	host.read_input = false
	host.install_natives()
	var rt: CutsceneRuntime = host.cutscene_runtime
	var f := FileAccess.open("res://bar/reference/cut_times.csv", FileAccess.READ)
	f.get_csv_line()
	var rows := {}
	while not f.eof_reached():
		var r := f.get_csv_line()
		if r.size() >= 11:
			rows[r[0]] = r
	var cur := ""
	for nm in rows:
		var r: Array = rows[nm]
		if cur != r[1]:
			rt.remove()
			rt.request(r[1])
			host.vm.frame += 1
			rt.start(0)
			cur = r[1]
		var t := float(r[3]) / 1000.0
		rt.seek(t)
		var d := rt.data
		var ct := t + d.clip_start
		var n := d.section_at(ct)
		var sec := d.section(n)
		var cam_id := -1
		for id in sec["clips"]:
			if d.objects[id]["kind"] == "camera":
				cam_id = id
		var cam := rt.origin * CutsceneData.camera(sec["clips"][cam_id], ct - d.section_start(n))
		var g := NativesWorld.to_gta(cam.origin)
		var fwd := -cam.basis.z
		var head := rad_to_deg(atan2(-fwd.x, -fwd.z))
		var gp := Vector3(float(r[4]), float(r[5]), float(r[6]))
		print("%-26s sec %2d pos err %.3f m heading ours %7.2f game %7.2f" % [nm, n,
			Vector3(g[0], g[1], g[2]).distance_to(gp), head, float(r[9])])
	host.free()
	quit()
