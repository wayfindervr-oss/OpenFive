extends SceneTree
## Perf round 72 on High (FORMATS "Perf round 72 on High (10-28)"): the sun-shadow caster cull's rule on synthetic
## boxes (shadow_cull.gd capsule_visible), and the perf log's new columns.
## Run: Godot --headless --path . --script res://scripts/tests/test_perf72_high.gd

const ShadowCull := preload("res://scripts/world/shadow_cull.gd")

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

func _vis(lo: Vector3, hi: Vector3, to_sun: Vector3, cone_deg := 80.0, range_m := 250.0) -> bool:
	var s := to_sun.normalized()
	var c := deg_to_rad(cone_deg)
	# camera at the origin, 1.7 m up, looking down -z (Godot's forward)
	return ShadowCull.capsule_visible(lo, hi, -s, s.y, Vector3(0, 1.7, 0), Vector3(0, 0, -1), cos(c), c, range_m)

## Round 2: the merged LOD cell groups (streamer.gd _load_groups, member requests / frees, the group instance's masks)
## on a synthetic index: units c0 c1 c2 (cells 0..2, level 1; c1 casts), a groups file of {c0, c1} and one built for
## another pack.
func _groups() -> void:
	var Streamer := load("res://scripts/world/streamer.gd")
	var s = Streamer.new()
	s.u_id = PackedStringArray(["c0", "c1", "c2"])
	s.u_aabb = PackedFloat32Array([0, 0, 0, 1, 1, 1, 2, 0, 0, 3, 1, 1, 4, 0, 0, 5, 1, 1])
	s.u_tris = PackedInt32Array([10, 20, 30])
	s.u_gpu = PackedInt32Array([100, 200, 300])
	s.u_shadow = PackedByteArray([0, 1, 0])
	s.u_level = PackedByteArray([1, 1, 1])
	s.u_pg_off = PackedInt32Array([0, 1, 2, 2])
	s.u_pg = PackedInt32Array([0, 1])
	s.set("_pg_name", PackedStringArray(["pA", "pB"]))
	s.c_level = PackedByteArray([1, 1, 1])
	s.c_self = PackedInt32Array([0, 1, 2])
	var dir := OS.get_user_data_dir()
	var f := FileAccess.open(dir.path_join("lod_groups_test.json"), FileAccess.WRITE)
	f.store_string(JSON.stringify({"version": 1, "base_units": 3, "base_cells": 3, "groups": [
		{"uid": "cg0", "level": 1, "members": [0, 1], "units": ["c0", "c1"], "aabb": [0, 0, 0, 3, 1, 1], "tris": 30, "gpu": 280, "pages": ["pA", "pB"]}]}))
	f.close()
	Streamer.lod_groups_env = dir.path_join("lod_groups_test.json")
	s._load_groups("res://nowhere")
	check(s.n_base == 3 and s.u_id.size() == 4 and s.u_id[3] == "cg0" and s.g_members.has(3), "groups: the group appended after the pack's units")
	check(s.u_grp[0] == 3 and s.u_grp[1] == 3 and s.u_grp[2] == -1 and s.u_slot[1] == 1, "groups: members -> group and slot")
	check(s.u_pg_off.size() == 5 and s.u_pg_off[4] - s.u_pg_off[3] == 2, "groups: the group's pages")
	check(s._res(1) == s._res(3) and s._res(2).ends_with("c2.res"), "groups: a member loads its group's mesh")
	# members held: the group is freed only with the last one
	s._st[3] = {"state": 2, "node": null, "used": 0.0}
	s._g_refs[3] = {0: true, 1: true}
	s._st[0] = {"state": 2, "node": null, "grp": 3}
	s._st[1] = {"state": 2, "node": null, "grp": 3}
	s._free_unit(3)
	check(s._st.has(3), "groups: the group is not unloaded on its own")
	s._free_unit(0)
	check(s._st.has(3) and not s._st.has(0), "groups: one member gone, the group stays")
	s._free_unit(1)
	check(not s._st.has(3) and not s._g_refs.has(3), "groups: the last member gone, the group goes")
	# the instance: casts as its casting member, the other collapsed in the shadow pass, all hidden at first
	var mi := MeshInstance3D.new()
	s._setup_group_node(mi, 3)
	check(mi.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_ON and int(mi.get_instance_shader_parameter(&"qc_cell_noshadow")) == 1
		and int(mi.get_instance_shader_parameter(&"qc_cell_hide")) == 3, "groups: shadow and hide masks of a new instance")
	mi.free()
	# a groups file for another pack is not used
	var s2 = Streamer.new()
	s2.u_id = PackedStringArray(["c0", "c1"])
	s2.c_level = PackedByteArray([1, 1])
	s2._load_groups("res://nowhere")
	check(s2.g_members.is_empty() and s2.u_grp.is_empty(), "groups: a file built for another pack is ignored")
	Streamer.lod_groups_env = ""
	s.free()
	s2.free()

func _run() -> void:
	var noon := Vector3(0.2, 1.0, 0.1)
	# a block 100 m ahead: casts
	check(_vis(Vector3(-10, 0, -110), Vector3(10, 20, -90), noon), "a block in view casts")
	# a block 100 m behind the camera at noon: its short shadow stays behind
	check(not _vis(Vector3(-10, 0, 90), Vector3(10, 20, 110), noon), "a block behind the camera at noon does not cast")
	# the same block with a low sun behind the camera (to the +z side): its shadow runs forward into the view
	check(_vis(Vector3(-10, 0, 40), Vector3(10, 20, 60), Vector3(0, 0.2, 1.0)), "a block behind the camera casts when its shadow reaches forward")
	# with the sun ahead the shadow runs back, away from the view
	check(not _vis(Vector3(-10, 0, 40), Vector3(10, 20, 60), Vector3(0, 0.2, -1.0)), "... and not when the sun is ahead")
	# beside the view (90 deg off) and far: out of an 80 deg cone
	check(not _vis(Vector3(190, 0, -10), Vector3(210, 10, 10), noon), "a block 200 m to the side does not cast")
	# beside the view but near enough that its sphere reaches into the cone
	check(_vis(Vector3(15, 0, -5), Vector3(45, 40, 5), noon), "a big block close beside the view casts")
	# the camera inside a unit's bounds: casts
	check(_vis(Vector3(-50, -5, -50), Vector3(50, 30, 50), noon), "a unit around the camera casts")
	# ahead but past the shadow range
	check(not _vis(Vector3(-10, 0, -420), Vector3(10, 20, -400), noon), "a block 400 m ahead (past the 250 m split) does not cast")
	# a tall tower 300 m ahead with a low sun behind it: its shadow comes toward the camera, into range
	check(_vis(Vector3(-10, 0, -310), Vector3(10, 120, -290), Vector3(0, 0.3, -1.0)), "a tower past the range whose long shadow reaches into it casts")
	# a wider cone takes more
	check(_vis(Vector3(190, 0, -10), Vector3(210, 10, 10), noon, 100.0), "a 100 deg cone takes the side block")
	# the perf log's new columns, at the end of the header
	var src := FileAccess.get_file_as_string("res://scripts/core/perf_log.gd")
	# (round 2: then the LOD groups column; round 3: then the window's section means; round 5: then the render thread's
	# and the main thread's parts, test_perf72_high5)
	check(src.contains("occluders,\" \\\n\t+ \"shadow_draws,shadow_prims,gpu_shadow_ms,gpu_main_ms,lod_groups,sections,\" \\\n"), "perf log: the shadow and pass columns after the occluders")
	# round 3: the sections column (one CSV field: no commas)
	FrameProbe.window_reset()
	FrameProbe._win_sum = {"gfx.render.minimap_main_map": 3000, "streamer": 9000}
	FrameProbe._win_frames = 3
	var wm := FrameProbe.window_means(4)
	check(wm == "streamer:3.00|gfx.render.minimap_main_map:1.00" and not wm.contains(","), "perf log: sections column '%s'" % wm)
	FrameProbe.window_reset()
	# the rule's cost (main thread): 5000 random boxes around the camera
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	var boxes: Array[Vector3] = []
	for i in 5000:
		var c := Vector3(rng.randf_range(-300, 300), rng.randf_range(0, 30), rng.randf_range(-300, 300))
		var h := Vector3(rng.randf_range(5, 60), rng.randf_range(2, 60), rng.randf_range(5, 60))
		boxes.append(c - h * 0.5)
		boxes.append(c + h * 0.5)
	var s := Vector3(0.3, 0.5, 0.8).normalized()
	var cr := deg_to_rad(80.0)
	var t0 := Time.get_ticks_usec()
	var nv := 0
	for i in 5000:
		if ShadowCull.capsule_visible(boxes[i * 2], boxes[i * 2 + 1], -s, s.y, Vector3(0, 1.7, 0), Vector3(0, 0, -1), cos(cr), cr, 250.0):
			nv += 1
	var us := float(Time.get_ticks_usec() - t0) / 5000.0
	print("cost: %.2f us a unit (desktop), %d of 5000 cast" % [us, nv])
	_groups()
	_radar()
	print("test_perf72_high: %s (%d failures)" % ["PASS" if fails == 0 else "FAIL", fails])
	quit(1 if fails > 0 else 0)

## Round 3: the radar's kept map (GfxRadar.kept) and its hold behind the opaque loading screen. Skips without
## gamedata/ui (the game's movies).
func _radar() -> void:
	if not GfxLibrary.has_movie("minimap_main_map"):
		print("skip radar: no gamedata/ui")
		return
	var vp := SubViewport.new()
	vp.size = Vector2i(764, 544)
	root.add_child(vp)
	var rd := GfxRadar.new()
	rd.kept = true
	rd.scale = Vector2(4, 4)
	vp.add_child(rd)
	rd.world_pos = Vector2(195.0, -934.0)
	rd.heading = 30.0
	rd._process(1.0 / 72.0)
	check(not rd._ret_vis, "radar: the kept map waits for the movie's first render")
	var r0 := rd.main.renderer.render_count
	rd.main.renderer.render(rd.main)
	check(rd._ret_seen == r0 + 1, "radar: the movie's render reached the map layer")
	rd.heading = 31.0
	var renders := rd.main.renderer.render_count
	rd.main.dirty = false
	rd._process(1.0 / 72.0)
	check(rd._ret_vis and rd.ret_items > 0, "radar: the kept map shows (%d items)" % rd.ret_items)
	check(not rd.main.dirty and rd.main.renderer.render_count == renders, "radar: a turn moves the kept map without a movie render")
	var w2l := Transform2D(Vector2(GfxRadar.MAP_UNITS_PER_M, 0), Vector2(0, -GfxRadar.MAP_UNITS_PER_M), Vector2.ZERO)
	check(rd._ret_xform.is_equal_approx(rd._layer_sprite.world_matrix() * w2l), "radar: the kept map's transform is the map layer's")
	var ch := rd.ret_changes
	rd._process(1.0 / 72.0)
	check(rd.ret_changes == ch, "radar: nothing changes when nothing moved")
	# behind the opaque loading screen the movies hold; they go on when it fades
	Engine.set_meta(&"qc_loading_opaque", true)
	rd._process(1.0 / 72.0)
	check(rd.main.paused and rd.fg.paused, "radar: held behind the opaque loading screen")
	Engine.set_meta(&"qc_loading_opaque", false)
	rd._process(1.0 / 72.0)
	check(not rd.main.paused and not rd.fg.paused, "radar: runs again when the loading screen fades")
	vp.queue_free()
