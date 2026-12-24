extends SceneTree
## Play-session hitches (11-10 night; converter/FORMATS.md "Play-session hitches (11-10 night)").
## Run: Godot --headless --path . --script res://scripts/tests/test_hitch_1110n.gd
## * FrameProbe's hitch census: a long frame's source (the most specific section, a frame part, never a `w.` section).
## * The traffic's asking join (TrafficPopulation.join_frame), on the island's roads around Legion Square with the
##   step on the traffic's thread and the thread put to sleep in every STALL_EVERY-th step (a thread without a
##   core): the main thread never waits for it; the cars are carried on while a step is out and do not jump back
##   when it comes in; the frames' time is driven by the next step; counts() answers without a wait; a car taken
##   while a step is out leaves the traffic when it is back. With QC_OLD_TRAFFIC_JOIN_WAIT's path the same stall is
##   the main thread's.
## * The radar's blips put in order by depth (GfxRadar._blips_reorder): the same sprites, order, places and colours
##   as making them all again, with no set made whole.
## * The emitters shown at the renderer (PtfxInstance.show_emitter), the weapons' packed copies (HeldWeapon._clone),
##   a ped built in two parts (AmbientPed.setup_model / setup_anim, stage_clone on a worker).
## The traffic part skips without the tiles pck (QC_POP_TILES_PCK) / the vehicles, the radar without gamedata/ui.

const DT := 1.0 / 72.0
const STALL_EVERY := 45
const STALL_MS := 70
var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

func _run() -> void:
	_census()
	_attribute()
	_switches()
	_weapon_clone()
	await _emitters()
	await _ped_parts()
	await _ped_cost()
	await _blips()
	await _traffic()
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)

func _census() -> void:
	var s := {"population": 412000, "population.peds": 411800, "peds.new": 400000, "ped.dup": 380000, "scripts.vm": 3000,
		"w.traffic.task": 900000, "mark.Main/Population": 413000}
	check(FrameProbe.hitch_source(s, 430.0, 1.0, 1.0, 5.0) == "ped.dup", "census: the most specific section that explains the frame (ped.dup under peds.new under population.peds)")
	check(FrameProbe.hitch_source({"w.traffic.task": 300000, "scripts.vm": 2000}, 300.0, 280.0, 1.0, 5.0) == "~flush",
		"census: another thread's section is never the source; a frame spent waiting for the render thread is ~flush")
	check(FrameProbe.hitch_source({"scripts.vm": 2000}, 120.0, 3.0, 2.0, 4.0) == "~other", "census: a frame no section or part explains is ~other")
	check(FrameProbe.hitch_source({"scripts.vm": 1000}, 220.0, 0.0, 0.0, 1.0, 215.0) == "~awaits", "census: a frame spent in a resumed coroutine (a capture's own report) is ~awaits")
	check(FrameProbe.hitch_source({"radar.blips": 60000, "streamer": 25000}, 90.0, 1.0, 1.0, 4.0) == "radar.blips", "census: the largest section when no other holds half of it")
	FrameProbe.hitch_reset()
	FrameProbe._sections = {"props.break": 151000, "props.physics": 152000}
	FrameProbe._hitch_note(190.0, 1.0, 1.0, 5.0)
	FrameProbe._sections = {"scripts.vm": 30000}
	FrameProbe._hitch_note(60.0, 1.0, 1.0, 5.0)
	FrameProbe._sections = {}
	var rep := FrameProbe.hitch_report()
	check(FrameProbe.hitch_n == [2, 1] and is_equal_approx(FrameProbe.hitch_worst_ms, 190.0) and rep.contains("props.break 1/1/190") and rep.contains("scripts.vm 1/0/60"),
		"census: frames >= 50 / >= 100 ms, the worst, per source (%s)" % rep)

## ThreadTune.attribute over made-up samples (the device's are /proc/self/task/<tid>/schedstat every 50 ms).
func _attribute() -> void:
	if ThreadTune._mtx == null:
		ThreadTune._mtx = Mutex.new()   # (a --script run: the class's static initialisers were skipped)
	ThreadTune._w_ring = []
	check(ThreadTune.attribute(270.0, 1000.0) == "", "stall samples: no line without samples")
	# 50 ms apart; from t = 700 the main thread gets 5 ms of every 50 on a core and waits 44 for one (no core);
	# the traffic thread 1 and 48; the sampler itself wakes up to 130 ms late in the stall
	var run := 0.0
	var wait := 0.0
	var trun := 0.0
	var twait := 0.0
	for i in 11:
		var t := 500.0 + i * 50.0
		var stalled := t > 700.0 and t <= 1000.0
		run += 5.0 if stalled else 40.0
		wait += 44.0 if stalled else 2.0
		trun += 1.0 if stalled else 3.0
		twait += 48.0 if stalled else 0.0
		ThreadTune.watch_note([t, run, wait, trun, twait, 130.0 if t == 900.0 else 1.0])
	var line := ThreadTune.attribute(270.0, 1000.0)
	check(line == "over 300 ms the main thread was on a core 30 ms, runnable without one 264 ms, blocked 6 ms; the traffic thread 6 / 288 / 6; the sampler woke up to 130 ms late",
		"stall samples: a long frame's threads from the sample before its start to the newest (%s)" % line)
	for i in 80:
		ThreadTune.watch_note([2000.0 + i, 0.0, 0.0, -1.0, -1.0, 0.0])
	check(ThreadTune._w_ring.size() == ThreadTune.WATCH_KEEP and not ThreadTune.attribute(20.0, 2079.0).contains("traffic"),
		"stall samples: %d kept; no traffic part without its thread's id" % ThreadTune.WATCH_KEEP)
	ThreadTune._w_ring = []
	check(not ThreadTune.WATCH or OS.get_environment("QC_STALL_ATTR") == "1", "stall samples: off unless QC_STALL_ATTR=1")

func _switches() -> void:
	var want := {"res://scripts/population/traffic_population.gd": ["QC_OLD_TRAFFIC_JOIN_WAIT", "QC_OLD_SPAWN_TRIES"], "res://scripts/population/ped_population.gd": ["QC_OLD_PED_STAGE"],
		"res://scripts/ui/gfx_radar.gd": ["QC_OLD_BLIP_ORDER"], "res://scripts/fx/ptfx_instance.gd": ["QC_OLD_PTFX_SHOW"],
		"res://scripts/combat/held_weapon.gd": ["QC_OLD_WEAPON_DUP"]}
	var missing: Array = []
	for f in want:
		var src := FileAccess.get_file_as_string(f)
		for k in want[f]:
			if not src.contains("\"%s\"" % k):
				missing.append(k)
	check(missing.is_empty(), "every switch back is read in its file (%s)" % (", ".join(missing) if not missing.is_empty() else "6 switches"))

func _tree_sig(n: Node, out: Array, depth: int = 0) -> void:
	var s := "%d %s %s" % [depth, n.name, n.get_class()]
	if n is Node3D:
		s += " %s %s" % [str((n as Node3D).transform), str((n as Node3D).visible)]
	if n is MeshInstance3D:
		var mi: MeshInstance3D = n
		s += " mesh %s ovr %s" % [str(mi.mesh), str(mi.get_surface_override_material(0)) if mi.mesh != null and mi.mesh.get_surface_count() > 0 else "-"]
	for m in n.get_meta_list():
		s += " meta %s=%s" % [m, str(n.get_meta(m))]
	out.append(s)
	for c in n.get_children():
		_tree_sig(c, out, depth + 1)

func _weapon_clone() -> void:
	var tpl := Node3D.new()
	tpl.name = "w_test"
	var mesh := BoxMesh.new()
	var mat := StandardMaterial3D.new()
	for i in 3:
		var mi := MeshInstance3D.new()
		mi.name = "part%d" % i
		mi.mesh = mesh
		mi.position = Vector3(i * 0.1, 0.02 * i, -0.3)
		mi.set_surface_override_material(0, mat)
		mi.set_meta("bone", "gun_%d" % i)
		mi.visible = i != 1
		tpl.add_child(mi)
		var mk := Node3D.new()
		mk.name = "marker"
		mk.rotation = Vector3(0.1 * i, 0.2, 0.0)
		mi.add_child(mk)
	HeldWeapon._models["test/w_test.glb"] = tpl
	HeldWeapon._models_used["test/w_test.glb"] = Time.get_ticks_msec()
	HeldWeapon.OLD_WEAPON_DUP = true
	var a := HeldWeapon._clone("test/w_test.glb")
	HeldWeapon.OLD_WEAPON_DUP = false
	var n0 := HeldWeapon.packed_clones
	var b := HeldWeapon._clone("test/w_test.glb")
	var c := HeldWeapon._clone("test/w_test.glb")
	var sa: Array = []
	var sb: Array = []
	var sc: Array = []
	_tree_sig(a, sa)
	_tree_sig(b, sb)
	_tree_sig(c, sc)
	check(sa == sb and sa == sc and sa.size() == 7 and HeldWeapon.packed_clones == n0 + 2 and HeldWeapon._packs.has("test/w_test.glb"),
		"a weapon model's copy from its pack is duplicate()'s copy: %d nodes with the same names, classes, transforms, meshes, materials, metas and visibility; one pack, two copies" % sa.size())
	for x in [a, b, c]:
		x.free()
	HeldWeapon._models.erase("test/w_test.glb")
	HeldWeapon._models_used.erase("test/w_test.glb")
	HeldWeapon._packs.erase("test/w_test.glb")
	tpl.free()

func _emitters() -> void:
	var holder := Node3D.new()
	root.add_child(holder)
	var p := GPUParticles3D.new()
	holder.add_child(p)
	await process_frame
	PtfxInstance.OLD_PTFX_SHOW = false
	var n0 := PtfxInstance.shows_direct
	PtfxInstance.show_emitter(p, false)
	var hidden_ok := p.visible   # (the node's own flag stays; the renderer's instance is hidden)
	PtfxInstance.show_emitter(p, true)
	check(hidden_ok and p.visible and PtfxInstance.shows_direct == n0 + 2, "an emitter is shown and hidden at the renderer: the node's visible flag is not touched (no visibility notification, no renderer question)")
	PtfxInstance.OLD_PTFX_SHOW = true
	PtfxInstance.show_emitter(p, false)
	var old_hidden := not p.visible
	PtfxInstance.show_emitter(p, true)
	PtfxInstance.OLD_PTFX_SHOW = false
	check(old_hidden and p.visible and PtfxInstance.shows_direct == n0 + 2, "QC_OLD_PTFX_SHOW: through Node3D.visible, as before")
	var q := GPUParticles3D.new()   # (outside the tree: no renderer instance to show yet)
	PtfxInstance.show_emitter(q, false)
	check(not q.visible, "an emitter outside the tree is hidden by its own flag")
	q.free()
	holder.queue_free()

## A ped template of the test's own (a skeleton, skinned LOD meshes): setup in two parts on a worker's copy against setup().
func _ped_parts() -> void:
	if not FileAccess.file_exists("res://gamedata/population/population.json"):
		print("skip  a ped built in two parts (no population data for the clip libraries)")
		return
	var tpl := Node3D.new()
	tpl.name = "tpl"
	var sk := Skeleton3D.new()
	sk.name = "Skeleton3D"
	tpl.add_child(sk)
	sk.add_bone("SKEL_ROOT")
	sk.add_bone("SKEL_Spine")
	sk.set_bone_parent(1, 0)
	sk.set_bone_rest(0, Transform3D(Basis(Vector3.UP, PI), Vector3(0, 1, 0)))
	sk.set_bone_rest(1, Transform3D(Basis(), Vector3(0, 0.3, 0)))
	var mesh := BoxMesh.new()
	for l in 3:
		for k in 2:
			var mi := MeshInstance3D.new()
			mi.name = "m%d_%d" % [l, k]
			mi.mesh = mesh
			mi.set_meta("lod", l)
			sk.add_child(mi)
			mi.skeleton = NodePath("..")
	var dir := "test_hitch/outfit0"
	AmbientPed._templates[dir] = {"scene": tpl, "root_height": 0.93}
	var holder := Node3D.new()
	root.add_child(holder)
	var a := AmbientPed.new()
	holder.add_child(a)
	var ok_a := a.setup("test_model", dir, false, "move_m@generic")
	# the copy on a worker, from a pack of its own; then the two parts on the main thread
	# (as PedPopulation._stage_want: with one thread for the renderer the pack is made on the main thread, its
	# renderer questions would wait for a main thread that waits for the worker; the copy is the worker's either way)
	var box: Array = []
	var wps: PackedScene = AmbientPed.make_pack(tpl)
	var task := WorkerThreadPool.add_task(func() -> void: box.append(AmbientPed.stage_clone(tpl, wps)))
	WorkerThreadPool.wait_for_task_completion(task)
	var b := AmbientPed.new()
	holder.add_child(b)
	var ok_b := not box.is_empty() and box[0][0] is PackedScene and box[0][1] is Node3D and b.setup_model("test_model", dir, false, "move_m@generic", box[0][1])
	var before_anim := b.player == null
	if ok_b:
		b.setup_anim()
	var sa: Array = []
	var sb: Array = []
	_tree_sig(a.get_node("Model"), sa)
	_tree_sig(b.get_node("Model"), sb)
	check(ok_a and ok_b and before_anim and sa == sb and sa.size() >= 9 and b.player != null and b.skeleton != null and b.meshes.size() == 6
		and b.mesh_lods.size() == 3 and is_equal_approx(b.root_height, 0.93) and b.player.root_node == a.player.root_node
		and b.player.has_animation_library("loco") == a.player.has_animation_library("loco"),
		"a ped built in two parts on a worker's copy is setup()'s ped: %d model nodes the same, skeleton, 6 meshes in 3 LODs, the animation player after the second part" % sa.size())
	check(AmbientPed._packs.get(tpl.get_instance_id()) != box[0][0], "the worker's pack is not the main thread's")
	holder.queue_free()
	await process_frame
	AmbientPed.evict_template(dir)

## (measurement) One of the pack's own outfits: a ped made in the asking frame against the two main-thread parts of a
## staged build (the copy on a worker). Desktop times; skips without the population pack.
func _ped_cost() -> void:
	if not FileAccess.file_exists("res://gamedata/population/population.json"):
		print("skip  the ped build's cost (no population data)")
		return
	var doc: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://gamedata/population/population.json"))
	var model := ""
	var dir := ""
	var peds: Dictionary = doc.get("peds", {})
	for m in ["a_m_y_business_01", "a_f_y_business_01", "a_m_m_skater_01"] + peds.keys():
		var outs: Array = (peds.get(m, {}) as Dictionary).get("outfits", [])
		if not str(m).begins_with("a_c_") and not outs.is_empty() and FileAccess.file_exists("res://gamedata/population".path_join(str(outs[0]["dir"])).path_join("ped.json")):
			model = m
			dir = str(outs[0]["dir"])
			break
	if dir == "":
		print("skip  the ped build's cost (no exported outfit)")
		return
	AmbientPed.packed_clone = true   # (as the game: a --script run skipped the class's static initialisers)
	var t := AmbientPed._template(dir, model)
	if t.is_empty():
		print("skip  the ped build's cost (the outfit %s did not build)" % dir)
		return
	var tpl: Node3D = t["scene"]
	var female := bool((peds[model] as Dictionary).get("female", false))
	var movement := str((peds[model] as Dictionary).get("movement", "move_m@generic"))
	var holder := Node3D.new()
	root.add_child(holder)
	await process_frame
	var old_us: Array = []
	for i in 6:
		var t0 := Time.get_ticks_usec()
		var p := AmbientPed.new()
		holder.add_child(p)
		p.setup(model, dir, female, movement)
		old_us.append(Time.get_ticks_usec() - t0)
		await process_frame
	var wps: PackedScene = AmbientPed.make_pack(tpl)
	var clone_us: Array = []
	var a_us: Array = []
	var b_us: Array = []
	for i in 6:
		var box: Array = []
		var task := WorkerThreadPool.add_task(func() -> void:
			var tc := Time.get_ticks_usec()
			var r := AmbientPed.stage_clone(tpl, wps)
			box.append([r, Time.get_ticks_usec() - tc]))
		while not WorkerThreadPool.is_task_completed(task):
			await process_frame
		WorkerThreadPool.wait_for_task_completion(task)
		clone_us.append(int(box[0][1]))
		var t1 := Time.get_ticks_usec()
		var p := AmbientPed.new()
		p.visible = false
		holder.add_child(p)
		var ok := p.setup_model(model, dir, female, movement, box[0][0][1])
		a_us.append(Time.get_ticks_usec() - t1)
		await process_frame
		var t2 := Time.get_ticks_usec()
		if ok:
			p.setup_anim()
		b_us.append(Time.get_ticks_usec() - t2)
		await process_frame
	var nodes := tpl.find_children("*", "", true, false).size()
	print("[hitch-test] ped build (%s, %d nodes; desktop, ms): in the asking frame %s (the first packs the template); staged: the copy on a worker %s, the main thread's two frames %s and %s" % [
		dir, nodes, str(old_us.map(func(u): return snappedf(u / 1000.0, 0.01))), str(clone_us.map(func(u): return snappedf(u / 1000.0, 0.01))),
		str(a_us.map(func(u): return snappedf(u / 1000.0, 0.01))), str(b_us.map(func(u): return snappedf(u / 1000.0, 0.01)))])
	var old_med: int = old_us.slice(1).reduce(func(x, y): return x + y, 0) / 5
	var new_max: int = maxi(a_us.slice(1).max(), b_us.slice(1).max())
	check(new_max < old_med or old_med < 1500, "a staged ped's dearest main-thread frame (%.2f ms) is under a ped made in one frame (%.2f ms)" % [new_max / 1000.0, old_med / 1000.0])
	holder.queue_free()
	await process_frame

func _blip_sets(i: int) -> Variant:
	var wp := ["radar_waypoint", Vector2(230.0, -900.0), "HUD_COLOUR_YELLOW", false, 1.0]
	var lv := ["radar_level", Vector2(800.0, -300.0), "", false, 1.0]
	var ga := ["radar_garage", Vector2(160.0, -960.0), "", true, 0.8]
	var lv2 := ["radar_level", Vector2(-300.0, 500.0), "HUD_COLOUR_RED", false, 1.0]
	match i:
		2: return [wp, lv, ga]
		6: return [lv2, wp, lv, ga]        # one put in before the kept ones
		10: return [wp, lv2, ga, lv]       # two swapped
		14: return [ga, lv, lv2, wp]       # reversed ends
		18: return [lv, ga]                # two gone, the rest in a new order
		22: return [wp, lv, lv2, ga, wp.duplicate()]   # new ones between and after
		26: return [ga, wp.duplicate(), lv2, lv, wp]
	return null

func _blip_run(old: bool) -> Array:
	GfxRadar.OLD_BLIP_INCR = old
	var vp := SubViewport.new()
	vp.size = Vector2i(764, 544)
	root.add_child(vp)
	var rd := GfxRadar.new()
	rd.scale = Vector2(4, 4)
	vp.add_child(rd)
	await process_frame
	var out: Array = []
	if rd.fg == null or rd.fg.root_clip() == null or rd.map_clip == null:
		vp.queue_free()
		return [null]
	rd.fg.paused = true
	for i in 30:
		var l: Variant = _blip_sets(i)
		if l != null:
			rd.set_blips(l)
		rd.world_pos = Vector2(195.0 + i * 0.37, -934.0 + i * 0.21)
		rd.heading = i * 1.7
		rd._process(1.0 / 72.0)
		var fr: Array = []
		var last_d := -1
		var sorted := true
		for c in rd.fg.root_clip().children:
			if (c as GfxDisplayObject).depth < last_d:
				sorted = false
			last_d = (c as GfxDisplayObject).depth
			var k := (rd._blip_sprites as Array).find(c)
			if k >= 0:
				var b: Array = rd.blip_list[k]
				var sp: GfxSprite = c
				fr.append([b[0], b[2], sp.matrix, sp.visible, str(sp.cxform.mul) if sp.cxform != null else ""])
		fr.append(sorted)
		out.append(fr)
	out.append([rd.blip_attaches, rd.blip_full_rebuilds, rd.blip_rebuilds, rd.blip_reorders])
	vp.queue_free()
	return out

func _blips() -> void:
	if not DirAccess.dir_exists_absolute("res://gamedata/ui"):
		print("SKIP radar blips: no res://gamedata/ui")
		return
	var a: Array = await _blip_run(true)
	var b: Array = await _blip_run(false)
	GfxRadar.OLD_BLIP_ORDER = true
	var c: Array = await _blip_run(false)
	GfxRadar.OLD_BLIP_ORDER = false
	GfxRadar.OLD_BLIP_INCR = false
	if a.size() < 2 or a[0] == null or b[0] == null or c[0] == null:
		print("SKIP radar blips: the minimap movies did not load")
		return
	var bad := -1
	for i in a.size() - 1:
		if (a[i] != b[i] or a[i] != c[i]) and bad < 0:
			bad = i
	var sa: Array = a[-1]
	var sb: Array = b[-1]
	var sc: Array = c[-1]
	check(bad < 0, "radar blips put in order by depth: the same blips in the same draw order, places and colours as making them all again on each of %d frames, the display list still sorted by depth%s" % [
		a.size() - 1, "" if bad < 0 else " (frame %d: %s | %s)" % [bad, str(a[bad]), str(b[bad])]])
	check(int(sb[1]) == 0 and int(sb[3]) >= 4 and int(sb[0]) < int(sc[0]) and int(sc[1]) >= 4 and int(sa[1]) == int(sa[2]),
		"radar blips: %d changed sets: %d sprites attached, %d sets made whole, %d put in order (QC_OLD_BLIP_ORDER: %d attached, %d made whole; all made again: %d attached)" % [
			int(sb[2]), int(sb[0]), int(sb[1]), int(sb[3]), int(sc[0]), int(sc[1]), int(sa[0])])

# -- the traffic's asking join ------------------------------------------------------------------------------------------

var tr: TrafficPopulation
var cam: Camera3D
var data: PopData

func _traffic_make() -> bool:
	var pck := OS.get_environment("QC_POP_TILES_PCK") if OS.has_environment("QC_POP_TILES_PCK") \
		else ProjectSettings.globalize_path("res://build/questcity_population_tiles.pck")
	for p in pck.split("|", false):
		if FileAccess.file_exists(p):
			ProjectSettings.load_resource_pack(p, true)
	if not PopData.tiles_exist() or not FileAccess.file_exists("res://gamedata/vehicles/index.json"):
		return false
	var at := PopData.gta(195.0, -934.0, 0.0)
	var base := PopData.new()
	base.pop = PopData.population_doc()
	data = base.with_tiles(PopData.tiles_near(at, 500.0))
	tr = TrafficPopulation.new()
	root.add_child(tr)
	tr.data = data
	tr.lights = TrafficLights.new().setup(data)
	tr.rng.seed = 5
	tr.hour = 14.0
	tr.async_on = true
	var nearest := -1
	var best := INF
	for l in data.lane_from.size():
		var dd := Vector2(data.lane_a[l].x - at.x, data.lane_a[l].z - at.z).length()
		if dd < best:
			best = dd
			nearest = l
	cam = Camera3D.new()
	root.add_child(cam)
	cam.global_position = Vector3(at.x, (data.lane_a[nearest].y if nearest >= 0 else 0.0) + 2.0, at.z)
	tr.camera = cam
	var models: Array = []
	for m in ["tailgater", "speedo", "asea"]:
		if FileAccess.file_exists("res://gamedata/vehicles/%s/vehicle.json" % m):
			models.append(m)
	if models.is_empty():
		return false
	OS.set_environment("QC_TRAFFIC_ONLY", ",".join(models))
	for m in models:
		tr._pool[m] = []
		for i in 10:
			var car := tr._make(m)
			if car:
				tr._pool[m].append(car)
	return true

## One tick as TrafficPopulation.update makes it: nothing of the traffic touched while a step is out.
## Returns the main thread's time in the traffic's calls (us).
func _tick(n_cars: int, spawn: Array) -> int:
	tr.lights.advance(DT)
	var t0 := Time.get_ticks_usec()
	if not tr.step_out() or tr.join_frame(0, true):
		for i in range(tr.agents.size() - 1, -1, -1):
			var ag: TrafficPopulation.Agent = tr.agents[i]
			ag.seen = true
			if ag.car.global_position.distance_to(cam.global_position) > TrafficPopulation.DESPAWN or ag.stuck_t > 30.0:
				tr._release(ag)
				tr.agents.remove_at(i)
		spawn[0] -= DT
		if spawn[0] <= 0.0:
			spawn[0] = 0.15
			if tr.agents.size() < n_cars:
				tr._spawn(cam.global_position, data.slot(14.0), tr.agents.size() < n_cars / 2)
	tr.drive_step_ask(DT, cam.global_position, 300)
	return Time.get_ticks_usec() - t0

func _traffic() -> void:
	# (a --script run compiles these classes before the Game autoload exists: their static initialisers are skipped,
	# so what the run needs is set here, as test_traffic_overlap does)
	TrafficPopulation.ROAD_JOINS = true
	TrafficPopulation.PHYS_PLAN_DT = true
	TrafficPopulation.BATCH_SECTIONS = true
	TrafficPopulation.EXTEND_CACHED = true
	TrafficPopulation.SPAWN_ASK_SKIP = true
	TrafficPopulation.rule_us = PackedInt64Array([0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
	TrafficPopulation.OLD_JOIN_WAIT = false
	TrafficPopulation.TEST_STALL_EVERY = 0
	TrafficPopulation.TEST_STALL_MS = 0
	if not _traffic_make():
		print("skip  the traffic's asking join (no population tiles / vehicles)")
		return
	var spawn := [0.0]
	# 6 s to fill the roads, every step back in its tick (a long grace)
	for i in 430:
		tr.lights.advance(DT)
		if tr.agents.size() < 24:
			spawn[0] -= DT
			if spawn[0] <= 0.0:
				spawn[0] = 0.15
				tr._spawn(cam.global_position, data.slot(14.0), true)
		for ag in tr.agents:
			ag.seen = true
		tr.drive_step_ask(DT, cam.global_position, 60000000)
		await physics_frame
	check(tr.async_steps >= 400 and tr.async_late_frames == 0 and tr.agents.size() >= 8,
		"the roads filled with the step on the traffic's thread: %d steps, %d cars, none late with a long grace" % [tr.async_steps, tr.agents.size()])
	# -- the thread stalls: the asking join
	TrafficPopulation.TEST_STALL_EVERY = STALL_EVERY
	TrafficPopulation.TEST_STALL_MS = STALL_MS
	var worst_us := 0
	var late_ticks := 0
	var coast_ok := 0
	var coast_bad := 0
	var back_jumps := 0
	var fwd_jumps := 0
	var worst_back := 0.0
	var prev := {}
	var was_out := false
	var counts_us := 0
	var counts_same := true
	var counts_out := 0
	var took_car: GtaVehicle = null
	var took_answer := false
	var took_in_lists_while_out := false
	var stepped0 := tr.stepped_s
	var lost0 := tr.late_lost_s
	var ticks := 0
	var last_counts := tr.counts()
	for i in 720:
		for ag in tr.agents:
			prev[ag] = ag.car.position
		var us := _tick(24, spawn)
		ticks += 1
		worst_us = maxi(worst_us, us)
		var out := tr.step_out()
		for ag in tr.agents:
			if not prev.has(ag) or ag.took:
				continue
			var mv: Vector3 = ag.car.position - prev[ag]
			var fwd := -ag.car.basis.z
			var along := mv.dot(fwd)
			if out and ag.co_on and ag.co_vel.length() > 3.0:
				# a frame without its step: the car is where its last place and its speed put it by now
				# (bouncing rigs 11-11: along its path, the places TrafficPopulation._pose_ahead gave it; QC_OLD_COAST_LINE=1 and
				# cars past COAST_PATH_M: the straight line)
				var want: Vector3 = ag.co_pos + ag.co_vel * (tr._vis_t - ag.co_t)
				if int(ag.co_n) == 2:
					want = TrafficPopulation._coast_pose(ag.co_x0, ag.co_x1, ag.co_x2, tr._vis_t - ag.co_t).origin
				if ag.car.position.distance_to(want) < 0.001 and along > 0.01:
					coast_ok += 1
				else:
					coast_bad += 1
			if ag.co_on and ag.co_vel.length() > 3.0:
				# with a step out or in: no car put back along its heading, none thrown ahead
				worst_back = minf(worst_back, along)
				if along < -0.08:
					back_jumps += 1
				if along > ag.co_vel.length() * DT * 4.0 + 0.5:
					fwd_jumps += 1
		if out:
			late_ticks += 1
			# calls into the traffic while the step is out
			var tc := Time.get_ticks_usec()
			var c := tr.counts()
			counts_us = maxi(counts_us, Time.get_ticks_usec() - tc)
			if tr.step_out():   # (else the step had just ended and counts() took it back: fresh counts)
				counts_same = counts_same and c == last_counts
				counts_out += 1
			if took_car == null and tr.step_out():
				for ag in tr.agents:
					if not ag.physics and ag.v > 2.0:
						took_car = ag.car
						break
				if took_car != null:
					var tt := Time.get_ticks_usec()
					took_answer = tr.player_took(took_car)
					worst_us = maxi(worst_us, Time.get_ticks_usec() - tt)
					took_in_lists_while_out = tr._agent_of(took_car) != null and tr.step_out()
			OS.delay_usec(4000)   # (the frame goes on: a late step is out over several real frames)
		else:
			last_counts = tr.counts()
		was_out = out
		await physics_frame
	tr.finish_frame()
	var stepped := tr.stepped_s - stepped0
	var lost := tr.late_lost_s - lost0
	print("[hitch-test] asking join: %d ticks, %d steps late (%d frames without their step, out for %.0f ms at most), the main thread's longest time in the traffic %.2f ms, coast ok/bad %d/%d, back jumps %d (worst %.3f m), stepped %.3f s + lost %.3f s of %.3f s, put off %d" % [
		ticks, tr.async_late, tr.async_late_frames, tr.async_late_max_us / 1000.0, worst_us / 1000.0, coast_ok, coast_bad, back_jumps, worst_back,
		stepped, lost, ticks * DT, tr.async_deferred])
	check(tr.async_late >= 8 and tr.async_late_max_us >= (STALL_MS - 15) * 1000, "the thread stalled %d ms in every %dth step: %d steps were not back at their join (out for up to %.0f ms)" % [
		STALL_MS, STALL_EVERY, tr.async_late, tr.async_late_max_us / 1000.0])
	check(worst_us < 25000, "the main thread never waited for a stalled step: its longest time in the traffic's calls %.2f ms (the stall: %d ms)" % [worst_us / 1000.0, STALL_MS])
	check(coast_ok > 50 and coast_bad * 200 <= coast_ok, "the cars of a step that is out are carried on from their last place at their speed (%d car-frames, %d not moving on)" % [coast_ok, coast_bad])
	check(back_jumps == 0 and fwd_jumps == 0, "no car is put back or thrown ahead, with a step out or coming in late (worst move back along the heading %.3f m; %d back, %d ahead)" % [worst_back, back_jumps, fwd_jumps])
	check(absf(stepped + lost + tr._late_dt - ticks * DT) < 0.0005 and lost == 0.0, "the frames' time is all driven: %.3f s stepped of %.3f s (none dropped: no step out over %.1f s)" % [
		stepped, ticks * DT, TrafficPopulation.COAST_MAX_S])
	check(counts_us < 5000 and counts_same and counts_out > 20, "counts() while a step is out answers from the last step without a wait (%d asks, %.2f ms at most)" % [counts_out, counts_us / 1000.0])
	check(took_car != null and took_answer and took_in_lists_while_out and tr._agent_of(took_car) == null and tr.taken.has(took_car) and not took_car.freeze,
		"a car taken while a step is out: answered at once, left alone, out of the traffic when the step is back")
	# -- the same stall with the waiting join
	TrafficPopulation.OLD_JOIN_WAIT = true
	var worst_old := 0
	var late0 := tr.async_late_frames
	for i in 140:
		worst_old = maxi(worst_old, _tick(24, spawn))
		await physics_frame
	tr.finish_frame()
	TrafficPopulation.OLD_JOIN_WAIT = false
	TrafficPopulation.TEST_STALL_EVERY = 0
	TrafficPopulation.TEST_STALL_MS = 0
	check(worst_old >= (STALL_MS - 15) * 1000 and tr.async_late_frames == late0, "QC_OLD_TRAFFIC_JOIN_WAIT: the same stall is the main thread's (%.1f ms in one tick), no frame without its step" % (worst_old / 1000.0))
	# -- a spawn pass's tries under a frame budget
	var b_en: bool = FrameBudget.enabled
	var b_us: int = FrameBudget.budget_us
	FrameBudget.enabled = true
	FrameBudget.budget_us = 14500
	TrafficPopulation.OLD_BUDGET = false
	TrafficPopulation.SPAWN_TRY_US = -1   # (any time at all: a pass stops after its first try)
	TrafficPopulation.OLD_SPAWN_TRIES = false
	var cuts0 := tr.spawn_try_cuts
	for i in 60:
		tr._spawn(cam.global_position, data.slot(14.0), false)
	var cuts_new := tr.spawn_try_cuts - cuts0
	TrafficPopulation.OLD_SPAWN_TRIES = true
	for i in 60:
		tr._spawn(cam.global_position, data.slot(14.0), false)
	var cuts_old := tr.spawn_try_cuts - cuts0 - cuts_new
	FrameBudget.enabled = false
	TrafficPopulation.OLD_SPAWN_TRIES = false
	for i in 60:
		tr._spawn(cam.global_position, data.slot(14.0), false)
	var cuts_nobudget := tr.spawn_try_cuts - cuts0 - cuts_new
	FrameBudget.enabled = b_en
	FrameBudget.budget_us = b_us
	TrafficPopulation.SPAWN_TRY_US = 2500
	check(cuts_new > 10 and cuts_old == 0 and cuts_nobudget == 0, "a spawn pass over its time stops trying under a frame budget (%d of 60 passes cut after a refused first try); never with QC_OLD_SPAWN_TRIES or without a budget" % cuts_new)
	tr._stop_worker()
