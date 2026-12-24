extends SceneTree
## Mission assets at run time (needs converter/export_mission.py output; each
## check is skipped when its data is not exported):
##   * ScriptPed: a ped model by name, the YMT's variation counts, outfits;
##   * ClipDicts: clip length, mover at the clip start = the index's mover_start;
##   * synchronized scenes: an entity stands at scene origin x mover, in GTA terms;
##   * VehicleRecording: samples hit the stored rows, rotation matches the vectors;
##   * WaypointRoute: distance along a route, a ped following one (synthetic route; arm1_01 when exported).
## Run: Godot --headless --path . --script res://scripts/tests/test_mission_assets.gd

const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")

var failures := 0

func check(ok: bool, what: String) -> void:
	print("%s %s" % ["ok  " if ok else "FAIL", what])
	if not ok:
		failures += 1

func skip(what: String) -> void:
	print("skip %s" % what)

class FakePlayer extends Node3D:
	var body: VrBody

var _ran := false

func _process(_delta: float) -> bool:
	if not _ran:
		_ran = true
		_run()
	return false

func _run() -> void:
	_peds()
	_clips_and_scenes()
	_recordings()
	_waypoints()
	_move_tasks()
	_ped_events()
	_climb()
	_ped_lods()
	_locomotion()
	_facial()
	_player_body()
	_light_rig()
	print("%d failure(s)" % failures)
	quit(1 if failures else 0)

func _facial() -> void:
	if not ClipDicts.has_clip("missprologueig_1", "main_brad_facial"):
		skip("facial clips (missprologueig_1 not exported)")
		return
	var a := ClipDicts.facial("missprologueig_1", "main_brad", "ig_brad")
	if a == null:
		skip("facial bake (export_mission.py --only facial not run)")
		return
	check(a.get_track_count() > 0 and String(a.track_get_path(0)).contains(":FB_"), "main_brad_facial baked onto Brad's FB_ bones")
	check(ClipDicts.facial("missprologueig_1", "main_gaurd", "ig_prolsec_02") == null, "the guard (NULL expressions) has no facial bake")
	var m := ClipDicts.facial("missprologueig_1", "michael_main_player_zero", "player_zero")
	check(m != null and absf(m.length - 28.93) < 0.1, "Michael's facial clip spans the whole scene (28.9 s), past his 16.03 s body clip")

## The VR body takes the script's outfit and plays the player's scene clip at the mover;
## the player rig itself is not moved.
func _player_body() -> void:
	if not FileAccess.file_exists("res://gamedata/chars/player_zero/ped.json") or not ScriptPed.exists("player_zero") \
			or not ClipDicts.has_clip("missprologueig_1", "michael_main_player_zero"):
		skip("VR body (gamedata/chars or gamedata/peds player_zero not exported)")
		return
	var player := FakePlayer.new()
	get_root().add_child(player)
	var head := Node3D.new()
	head.position = Vector3(0, 1.65, 0)
	player.add_child(head)
	var body := VrBody.new()
	player.add_child(body)
	check(body.setup("player_zero", head, head, head), "VrBody loads Michael")
	player.body = body
	var host := ScriptHost.new(true)
	host.player = player
	var h := host.player_handle()
	var before := body.avatar.skeleton.get_child_count()
	host.set_ped_component(h, 3, 31, 0, 0)  # the prologue's upper body (exported from the run's variations)
	check(body.script_model == "player_zero" and body.avatar.skeleton.get_child_count() > before, "the script's outfit goes onto the VR body")
	var org := Vector3(5310.14, -5208.31, 82.517)
	var sid := host.create_scene(NativesWorld.to_godot(org.x, org.y, org.z), Vector3.ZERO)
	var p0 := player.global_position
	host.scene_add_ped(sid, h, "missprologueig_1", "michael_main_player_zero")
	check(body.scripted, "in the scene the body is scripted")
	var ms: Array = ClipDicts.clip_info("missprologueig_1", "michael_main_player_zero")["mover_start"]
	var me: Array = ClipDicts.clip_info("missprologueig_1", "michael_main_player_zero")["mover_end"]
	var g: Array = NativesWorld.to_gta(body.global_position)
	check(Vector2(g[0], g[1]).distance_to(Vector2(org.x + ms[0], org.y + ms[1])) < 0.02, "the body stands at the scene's mover start")
	# comfort: fade to black, place the view at the body's head, fade in; the view never moves with the clip
	body._process(0.1)
	check(body.fade_alpha > 0.3 and body.fade_alpha < 0.5 and player.global_position == p0, "fading out (0.1 s of 0.25), the rig not moved yet")
	body._process(0.2)
	var hb: Vector3 = body._head_bone_pos()
	check(Vector2(head.global_position.x - hb.x, head.global_position.z - hb.z).length() < 0.02,
		"at black the view is placed at the body's head")
	check(absf(angle_difference(body._head_yaw(), body.global_rotation.y)) < 0.01, "and faces the body's heading")
	body._process(0.3)
	check(body.fade_alpha == 0.0, "then fades in")
	# a second entity with the 28.97 s clip makes the scene longer than Michael's 16.03 s
	var brad := Node3D.new()
	host.scene_add_ped(sid, host.register_entity(brad, "ped", 0), "missprologueig_1", "main_brad")
	var p1 := player.global_position
	host.scenes[sid]["phase"] = 0.3
	host._advance_scenes(0.0)
	check(body.scripted and player.global_position == p1, "mid-scene the body plays on, the rig (the view) stays")
	player.global_position += Vector3(1.0, 0.0, 0.0)  # the body's head now 1 m from the view
	body._process(0.0)
	body._process(0.3)
	hb = body._head_bone_pos()
	check(Vector2(head.global_position.x - hb.x, head.global_position.z - hb.z).length() < 0.02, "drift over 0.75 m: re-placed behind a fade")
	body._process(0.3)
	host.scenes[sid]["phase"] = 0.6
	host._advance_scenes(0.0)
	check(body.scripted, "at the clip's end the body holds its pose while the view fades out")
	body._process(0.3)
	check(not body.scripted, "then the body returns to the player (17.4 s; the scene runs on)")
	var cg: Array = NativesWorld.to_gta(head.global_position)
	check(Vector2(cg[0], cg[1]).distance_to(Vector2(org.x + me[0], org.y + me[1])) < 0.02, "and the view stands at the clip's end pose")
	brad.free()
	host.free()
	player.queue_free()

## prologue1's light rig: CREATE_OBJECT puts its bounding-box bottom at the script's height,
## and its 5 spot lights hang 2.0 m above the PRO_IG_1 floor, pointing down.
func _light_rig() -> void:
	var t := FileAccess.get_file_as_string("res://gamedata/props/index.json")
	if t.is_empty() or not (JSON.parse_string(t) as Dictionary).get("prop_1st_prologue_scene", {}).has("lights"):
		skip("light rig (props not exported with lights)")
		return
	var host := ScriptHost.new(true)
	var stage := Node3D.new()
	get_root().add_child(stage)
	stage.add_child(host)
	var mh := YscVm.wrap32(YscVm.joaat("prop_1st_prologue_scene"))
	host._requested[mh] = -1  # requested before frame 0: loaded
	var h := host.create_object(mh, NativesWorld.to_godot(5310.6611, -5211.665, 81.575), true)
	var n := host.entity(h)
	check(n != null and absf(n.global_position.y - (81.575 + 3.0)) < 1e-3, "CREATE_OBJECT: bounding-box bottom (-3.0) at the script's z")
	var spots := n.find_children("*", "SpotLight3D", true, false)
	check(spots.size() == 5, "the rig's 5 spot lights")
	var high := 0
	var down := 0
	var shadows := false
	for s in spots:
		var l := s as SpotLight3D
		if absf(l.global_position.y - (82.517 + 2.0)) < 0.05:
			high += 1
		if (-l.global_basis.z).y < -0.05:
			down += 1
		shadows = shadows or l.shadow_enabled
	check(high == 4 and down == 4 and not shadows,
		"4 spots 2.0 m above the PRO_IG_1 floor, angled down (%d, %d); the 5th a low side fill; no shadows" % [high, down])
	host.set_clock(12, 0, 0)
	host._update_prop_lights()
	var on_noon := spots.filter(func(s): return (s as Light3D).visible).size()
	host.set_clock(22, 0, 0)
	host._update_prop_lights()
	var on_night := spots.filter(func(s): return (s as Light3D).visible).size()
	check(on_noon == 0 and on_night == 5, "their time flags (0xE0007F: 21:00-06:59) switch them by the clock (%d at 12:00, %d at 22:00)" % [on_noon, on_night])
	stage.queue_free()

func _peds() -> void:
	if not ScriptPed.exists("ig_brad"):
		skip("ScriptPed (ig_brad not exported)")
		return
	var p := ScriptPed.new()
	check(p.setup("ig_brad"), "ScriptPed loads ig_brad by name")
	check(p.drawable_count(2) == 2 and p.texture_count(2, 0) >= 1, "hair: 2 drawables from the YMT")
	check(p.set_component(2, 1, 0), "SET_PED_COMPONENT_VARIATION hair 1")
	check(not p.set_component(2, 7, 0), "a drawable the model does not have is refused")
	check(p.outfit[2][0] == 1, "outfit keeps hair 1")
	p.free()

func _clips_and_scenes() -> void:
	var d := "missprologueig_1"
	var c := "main_brad"
	if not ClipDicts.has_clip(d, c):
		skip("ClipDicts (missprologueig_1 not exported)")
		return
	check(absf(ClipDicts.clip_length(d, c) - 28.9667) < 0.01, "main_brad lasts 28.97 s")
	check(absf(ClipDicts.clip_length(d, "michael_main_player_zero") - 16.0333) < 0.01, "Michael's body clip lasts 16.03 s")
	var ms: Array = ClipDicts.clip_info(d, c)["mover_start"]
	var m0 := ClipDicts.mover(d, c, 0.0)
	check(m0.origin.distance_to(Vector3(ms[0], ms[2], -ms[1])) < 1e-3, "mover at t=0 = index mover_start (Godot axes)")
	# a scene at a GTA position with a yaw: the ped's root lands on origin + R(yaw) * mover
	var host := ScriptHost.new(true)
	var ped := Node3D.new()
	var h := host.register_entity(ped, "ped", 0)
	var org := Vector3(5310.14, -5208.31, 82.517)
	var yaw := 30.0
	var sid := host.create_scene(NativesWorld.to_godot(org.x, org.y, org.z), Vector3(0, 0, yaw))
	host.scene_add_ped(sid, h, d, c)
	var g: Array = NativesWorld.to_gta(NativesWorld.gpos(ped))
	var r := deg_to_rad(yaw)
	var want := Vector3(org.x + cos(r) * ms[0] - sin(r) * ms[1], org.y + sin(r) * ms[0] + cos(r) * ms[1], org.z + ms[2])
	check(Vector3(g[0], g[1], g[2] + NativesWorld.PED_ROOT_HEIGHT).distance_to(want) < 1e-2,
		"scene entity root = origin + Rz(yaw) * mover (%s vs %s)" % [str(g), str(want)])
	var heading := fposmod(rad_to_deg(NativesWorld.gyaw(ped)), 360.0)
	check(absf(angle_difference(deg_to_rad(heading), deg_to_rad(ms[3] + yaw))) < 0.01, "scene entity heading = mover heading + scene yaw")
	host._advance_scenes(1.0)
	check(absf(host.scenes[sid].phase - 1.0 / 28.9667) < 1e-4, "scene clock: 1 s = 1 / 28.97 of the phase")
	host.free()
	ped.free()

func _recordings() -> void:
	var r := VehicleRecording.get_recording("alprologue", 3)
	if r == null:
		skip("VehicleRecording (alprologue003 not exported)")
		return
	var row: Array = r.rows[10]
	var s := r.sample(float(row[0]))
	check((s["pos"] as Vector3).distance_to(Vector3(row[1], row[2], row[3])) < 1e-3, "sample at a stored time = the stored position")
	var mid := r.sample((float(r.rows[10][0]) + float(r.rows[11][0])) * 0.5)
	var p10 := Vector3(r.rows[10][1], r.rows[10][2], r.rows[10][3])
	var p11 := Vector3(r.rows[11][1], r.rows[11][2], r.rows[11][3])
	check((mid["pos"] as Vector3).distance_to((p10 + p11) * 0.5) < 0.1, "between samples: near the chord midpoint (Hermite)")
	var e := VehicleRecording.gta_rotation(s)
	var f: Vector3 = s["forward"]
	check(absf(angle_difference(deg_to_rad(e.z), atan2(-f.x, f.y))) < 1e-4, "rotation z = heading of the forward vector")
	var xf := VehicleRecording.to_godot(s)
	check((-xf.basis.z).distance_to(Vector3(f.x, f.z, -f.y)) < 1e-4, "Godot transform faces -Z along the forward vector")
	check(absf(r.duration - 8.693) < 0.01, "alprologue003 lasts 8.69 s")

func _waypoints() -> void:
	const NativesWaypoints := preload("res://scripts/script_vm/natives/natives_waypoints.gd")
	# synthetic: 10 m north at walk, then 10 m east at run (heading 0 = north, 270 = east)
	var rows := []
	for i in 11:
		rows.push_back([0.0, float(i), 5.0, 0.0, 64, 0])
	for i in range(1, 11):
		rows.push_back([float(i), 10.0, 5.0, 270.0, 128, 0])
	var r := WaypointRoute.from_rows("qc_test_route", rows)
	WaypointRoute.put("qc_test_route", r)
	check(absf(r.length() - 20.0) < 1e-4, "route length = sum of the point spacing")
	var s := r.at_distance(15.0)
	check((s["pos"] as Vector3).distance_to(Vector3(5, 10, 5)) < 1e-4 and s["index"] == 15, "15 m along: on the east leg, point 15")
	check(absf(s["mbr"] - 2.0) < 1e-4, "run leg: move blend ratio 2")
	check(r.closest(Vector3(9.8, 10.3, 5)) == 20, "closest point")
	var host := ScriptHost.new(false)
	var ped := Node3D.new()
	var h := host.register_entity(ped, "ped", 1)
	NativesWaypoints.start(host, h, ["waypoint", "qc_test_route", 0, 0, -1])
	check(host.entity_state(h).has("waypoint"), "follow task starts playback")
	var walk := NativesWaypoints.foot_speed(1.0)
	for f in 30:
		NativesWaypoints.advance(host, 1.0 / 30.0)
	var g: Array = NativesWorld.to_gta(ped.position + Vector3(0, NativesWorld.PED_ROOT_HEIGHT, 0))
	check(absf(g[1] - walk) < 0.05 and absf(g[0]) < 1e-3, "after 1 s at walk the ped is %.2f m up the route (%.2f)" % [walk, g[1]])
	for f in 600:
		NativesWaypoints.advance(host, 1.0 / 30.0)
	g = NativesWorld.to_gta(ped.position + Vector3(0, NativesWorld.PED_ROOT_HEIGHT, 0))
	check(not host.entity_state(h).has("waypoint") and Vector3(g[0], g[1], g[2]).distance_to(Vector3(10, 10, 5)) < 1e-3,
		"playback ends at the last point")
	var real := WaypointRoute.get_route("arm1_01")
	if real == null:
		skip("arm1_01 not exported")
	else:
		check(real.size() == 23 and not real.vehicle, "arm1_01: 23 on-foot points")
	host.free()
	ped.free()
func _move_tasks() -> void:
	const NW := preload("res://scripts/script_vm/natives/natives_waypoints.gd")
	var host := ScriptHost.new(false)
	var ped := Node3D.new()
	var h := host.register_entity(ped, "ped", 1)
	host.move_entity(h, NativesWorld.to_godot(0, 0, 5))
	var gta := func() -> Vector3:
		var g: Array = NativesWorld.to_gta(ped.position + Vector3(0, NativesWorld.PED_ROOT_HEIGHT, 0))
		return Vector3(g[0], g[1], g[2])
	# walk 10 m east, final heading 90; no warp
	NW._start_move(host, h, ["goto", Vector3(10, 0, 5), 1.0, -1, 0.35, 90.0, NW.TASK_NAV])
	check(NW.task_status(host, h, NW.TASK_NAV) == NW.ST_PERFORMING, "goto: performing while under way")
	for f in 30:
		NW.advance(host, 1.0 / 30.0)
	var walk := NW.foot_speed(1.0)
	check(absf(gta.call().x - walk) < 0.05, "goto: 1 s at walk is %.2f m (%.2f)" % [walk, gta.call().x])
	for f in 600:
		NW.advance(host, 1.0 / 30.0)
	check(NW.task_status(host, h, NW.TASK_NAV) == NW.ST_FINISHED and gta.call().distance_to(Vector3(10, 0, 5)) < 0.36, "goto: arrives and finishes")
	check(absf(fposmod(rad_to_deg(NativesWorld.gyaw(ped)), 360.0) - 90.0) < 0.5, "goto: takes the final heading")
	# a time before warp puts it there
	NW._start_move(host, h, ["goto", Vector3(10, 100, 5), 1.0, 500, 0.35, NW.NO_HEADING, NW.TASK_NAV])
	for f in 16:
		NW.advance(host, 1.0 / 30.0)
	check(gta.call().distance_to(Vector3(10, 100, 5)) < 1e-3, "goto: warps when the time before warp runs out")
	# into a vehicle (logical: no exported model), riding with it, and out
	var car := Node3D.new()
	var v := host.register_entity(car, "vehicle", 2)
	car.position = NativesWorld.to_godot(14, 100, 4.6)
	NW._start_move(host, h, ["enter", v, 0, 2.0, -1, 0])
	for f in 120:
		NW.advance(host, 1.0 / 30.0)
	check(host.ped_vehicle(h) == v and int(host.entity_state(h).get("seat", -2)) == 0, "enter: seated in the front passenger seat")
	car.position = NativesWorld.to_godot(50, 100, 4.6)
	NW.advance(host, 1.0 / 30.0)
	check(absf(gta.call().x - (50.0 + NW.SEAT_X)) < 0.05, "enter: rides with the vehicle")
	NW._start_move(host, h, ["leave", v, 0])
	check(host.ped_vehicle(h) == 0, "leave: out of the vehicle")
	host.free()
	ped.free()
	car.free()

func _ped_events() -> void:
	const PE := preload("res://scripts/script_vm/ped_events.gd")
	const NW := preload("res://scripts/script_vm/natives/natives_waypoints.gd")
	if not PE.available():
		skip("ped events (gamedata/ai/event_responses.json not exported: python -m gta5.eventresponse)")
		return
	check(PE.response_task("u_m_o_tramp_01", PE.EV_KNOCKED, false, 0.25) == "RESPONSE_TASK_SHOCKING_EVENT_HURRY_AWAY",
		"events: DEFAULT peds hurry away when the player knocks into them")
	check(PE.response_task("s_m_y_cop_01", PE.EV_KNOCKED, false, 0.25) != "", "events: a cop's decision maker answers a knock too")
	var host := ScriptHost.new(false)
	var ped := Node3D.new()
	var h := host.register_entity(ped, "ped", 1)
	host.entity_state(h)["move"] = {"kind": NW.TASK_NAV, "target": Vector3(50, 0, 5), "speed": 1.0, "radius": 0.0,
		"heading": NW.NO_HEADING, "warp_ms": -1, "t": 0.0}
	check(NW.task_status(host, h, NW.TASK_NAV) == NW.ST_PERFORMING, "events: walking before the shove")
	PE.shove(host, h)
	check(NW.task_status(host, h, NW.TASK_NAV) == NW.ST_DORMANT, "events: a shoved ped's task is dormant (status 2)")
	for f in 150:  # the stumble, then DEFAULT's hurry-away response (4 s)
		PE.advance(host, 1.0 / 30.0)
	check(NW.task_status(host, h, NW.TASK_NAV) == NW.ST_PERFORMING, "events: the task resumes after the stumble and the response")
	host.entity_state(h)["SET_BLOCKING_OF_NON_TEMPORARY_EVENTS"] = true
	host.entity_state(h).erase("event_cool")
	check(PE.raise(host, h, PE.EV_KNOCKED) == "", "events: a ped blocking events takes no response")
	host.free()
	ped.free()

func _climb() -> void:
	const CL := preload("res://scripts/script_vm/climb.gd")
	const NW := preload("res://scripts/script_vm/natives/natives_waypoints.gd")
	if not CL.available():
		skip("climb (move_climb not exported)")
		return
	check(CL.plan(0.9)[0][0] == "standvault_80" and CL.plan(1.6)[0][0] == "standclimbup_180_high"
		and CL.plan(1.6)[1][0] == "clamberpose_fall", "climb: vault low, climb up and over high")
	var host := ScriptHost.new(false)
	var ped := Node3D.new()
	var h := host.register_entity(ped, "ped", 1)
	host.move_entity(h, NativesWorld.to_godot(0, 0, 5))
	check(NW.start_climb(host, h, 1.8), "climb: starts (no physics: the given height)")
	check(NW.task_status(host, h, NW.TASK_CLIMB) == NW.ST_PERFORMING, "climb: performing")
	var top := 0.0
	for f in 150:
		NW.advance(host, 1.0 / 30.0)
		var g: Array = NativesWorld.to_gta(ped.position + Vector3(0, NativesWorld.PED_ROOT_HEIGHT, 0))
		top = maxf(top, float(g[2]) - 5.0)
	var e: Array = NativesWorld.to_gta(ped.position + Vector3(0, NativesWorld.PED_ROOT_HEIGHT, 0))
	check(NW.task_status(host, h, NW.TASK_CLIMB) == NW.ST_FINISHED, "climb: finishes")
	check(absf(top - 1.8) < 0.15, "climb: the root reaches the top of a 1.8 m obstacle (%.2f)" % top)
	check(float(e[1]) > 1.0 and absf(float(e[2]) - 5.0) < 0.05, "climb: lands beyond it at the start's ground (%.2f ahead)" % e[1])
	host.free()
	ped.free()

func _ped_lods() -> void:
	if not ScriptPed.exists("a_m_y_beach_01"):
		skip("ped LODs (a_m_y_beach_01 not exported)")
		return
	var man := ScriptPed.model_manifest("a_m_y_beach_01")
	check(ScriptPed.lod_for_distance(man, 10.0) == "high" and ScriptPed.lod_for_distance(man, 30.0) == "med"
		and ScriptPed.lod_for_distance(man, 60.0) == "low", "LOD by distance: high to 25 m, med to 50 m, low beyond")
	var tris := {}
	for l in ["high", "med", "low"]:
		var sk := Skeleton3D.new()
		var n := 0
		for mi in ScriptPed.slot_meshes("a_m_y_beach_01", 0, 0, 0, sk, l):
			for s in (mi as MeshInstance3D).mesh.get_surface_count():
				n += (mi as MeshInstance3D).mesh.surface_get_array_index_len(s) / 3
		tris[l] = n
		sk.free()
	check(tris.high > tris.med and tris.med > tris.low and tris.low > 0, "head drawable triangles high %d > med %d > low %d" % [tris.high, tris.med, tris.low])
	if ScriptPed.exists("ig_lamardavis"):
		var sk := Skeleton3D.new()
		var hair_low := ScriptPed.slot_meshes("ig_lamardavis", 2, 0, 0, sk, "low")
		var hair_high := ScriptPed.slot_meshes("ig_lamardavis", 2, 0, 0, sk, "high")
		check(hair_low.size() == hair_high.size() and hair_low.size() > 0, "a drawable without lower LODs (Lamar's hair) keeps its high LOD")
		sk.free()
func _locomotion() -> void:
	var sp := ScriptPed.locomotion_speeds("move_m@generic")
	if sp.is_empty() or not ScriptPed.exists("a_m_y_beach_01"):
		skip("locomotion (move_m@generic or a_m_y_beach_01 not exported)")
		return
	check(absf(sp["walk"] - 1.74) < 0.02 and absf(sp["run"] - 4.74) < 0.05 and absf(sp["sprint"] - 7.06) < 0.05,
		"generic male clip speeds walk %.2f run %.2f sprint %.2f m/s" % [sp["walk"], sp["run"], sp["sprint"]])
	var ped := ScriptPed.new()
	ped.setup("a_m_y_beach_01")
	ped.auto_lod = false
	get_root().add_child(ped)
	ped.build()
	var foot := ped.skeleton.find_bone("SKEL_L_Foot")
	var poses := []
	for i in 8:
		check(ped.locomote(1.74, 0.13), "locomote") if i == 0 else ped.locomote(1.74, 0.13)
		poses.push_back(ped.skeleton.get_bone_global_pose(foot).origin)
	var spread := 0.0
	for p in poses:
		spread = maxf(spread, (p as Vector3).distance_to(poses[0]))
	check(spread > 0.1, "walking moves the left foot (%.2f m over a second)" % spread)
	check(ped.anim_player.get_animation_library("qc_loco").get_animation_list().size() <= 4, "a walking ped reads its walk set only")
	ClipDicts.request("move_m@generic")   # (the whole dictionary streams in, as for any script clip)
	var t0 := Time.get_ticks_msec()
	while not ClipDicts.ready("move_m@generic") and Time.get_ticks_msec() - t0 < 20000:
		ClipFeed.pump()
		OS.delay_msec(1)
	ped.pose_clip("move_m@generic", "idle", 0.0)
	check(not ped.loco_tree.active, "a clip takes over from locomotion")
	ped.queue_free()