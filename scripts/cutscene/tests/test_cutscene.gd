extends SceneTree
## Cutscene runtime checks on an exported cutscene (pro_mcs_1; skipped when not exported:
## python -m gta5.cutexport pro_mcs_1). Headless:
##   Godot --headless --path . --script res://scripts/cutscene/tests/test_cutscene.gd

var fails := 0

func check(ok: bool, what: String) -> void:
	print(("ok   " if ok else "FAIL ") + what)
	if not ok:
		fails += 1

func _init() -> void:
	if not CutsceneData.exists("pro_mcs_1"):
		print("skip: pro_mcs_1 not exported")
		quit(0)
		return
	var d := CutsceneData.open("pro_mcs_1")
	check(d != null and absf(d.duration - 6.6667) < 0.01, "scene.json: duration %.4f" % d.duration)
	check(d.section_count() == 1, "one section")
	var sec := d.section(0)
	check(sec.get("clips", {}).size() == 8, "8 clips (camera, 5 peds, 2 weapons): %d" % sec.get("clips", {}).size())
	var cam_id := -1
	var ped_tracks := 0
	for id in sec["clips"]:
		var o: Dictionary = d.objects[id]
		if o["kind"] == "camera":
			cam_id = id
		elif o["kind"] == "ped" and sec["clips"][id]["anim"] != null:
			ped_tracks = maxi(ped_tracks, (sec["clips"][id]["anim"] as Animation).get_track_count())
	check(cam_id >= 0, "camera clip")
	check(ped_tracks > 100, "ped clips carry body + face tracks: %d" % ped_tracks)
	var fov := CutsceneData.camera_fov(sec["clips"][cam_id], 1.0)
	check(fov > 5.0 and fov < 120.0, "camera fov at 1 s: %.2f" % fov)
	# the camera stays within the blocking bounds' neighbourhood of the scene frame
	var cam := CutsceneData.camera(sec["clips"][cam_id], 1.0)
	check(cam.origin.length() < 40.0, "camera in the scene frame: %s" % cam.origin)
	check(d.camera_cuts().size() == 4, "4 camera cuts")
	# runtime on a host without scripts
	var host := ScriptHost.new(true)
	host.player = Node3D.new()
	host.read_input = false
	host.install_natives()
	var rt: CutsceneRuntime = host.cutscene_runtime
	check(rt != null, "natives install the runtime")
	rt.request("pro_mcs_1")
	check(not rt.loaded(), "not loaded the frame it is requested")
	host.vm.frame += 1
	check(rt.loaded(), "loaded the next frame")
	rt.register_entity(0, "Trevor", 0, 0, 0)
	rt.start(0)
	check(rt.playing() and rt.actors.size() == 7, "playing with 7 actors: %d" % rt.actors.size())
	check(rt.entity_for("PRO_Male_Hostage_1") != 0, "a created hostage has a handle")
	var cuts := 0
	var steps := 0
	while rt.playing() and steps < 400:
		rt.advance(1.0 / 30.0)
		if rt.cut_this_frame:
			cuts += 1
		steps += 1
	check(rt.state == CutsceneRuntime.State.FINISHED, "finished after %d frames" % steps)
	check(steps >= 199 and steps <= 201, "6.67 s at 30 fps")
	check(cuts == 3, "3 cuts after the start: %d" % cuts)
	check(rt.subtitles_shown.size() == 3, "3 subtitles")
	check(rt.can_exit("Michael") and rt.camera_can_exit(), "exit states after the end")
	check(rt.can_exit("Michael") and rt.camera_can_exit(), "... for every poll of that frame")
	host.vm.frame += 1
	check(not rt.can_exit("Michael") and not rt.camera_can_exit(), "... and false from the next frame (one-shot)")
	rt.remove()
	host.vm.frame += 5
	check(rt.can_exit("Trevor"), "a name first polled later (after REMOVE_CUTSCENE) still gets its one true")
	host.vm.frame += 1
	check(not rt.can_exit("Trevor"), "... once")
	check(int(rt.event_counts.get("SET_LIGHT", 0)) == 21, "21 lights switched on")
	# VR: the view is placed at the start and at each cut (plus re-places on long camera moves), never moved otherwise
	CutsceneView.still_shots = 1
	rt.request("pro_mcs_1")
	host.vm.frame += 1
	rt.start(0)
	var moves := 0
	var last := (host.player as Node3D).position
	var placed := 0
	while rt.playing():
		rt.advance(1.0 / 30.0)
		var p := (host.player as Node3D).position
		if p.distance_to(last) > 1e-4:
			moves += 1
			last = p
		placed = rt.view.placements if rt.view != null else placed
	check(placed >= 4 and moves <= placed, "VR still shots: %d placements, the rig moved %d times (only when placed)" % [placed, moves])
	CutsceneView.still_shots = -1
	host.free()
	print("%d failures" % fails)
	quit(1 if fails else 0)
