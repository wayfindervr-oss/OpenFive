extends Node
## Breakable props cases (test_world_physics.gd, QC_TEST_ONLY=props). A synthetic props layer (user://, the
## converter's layout: index.json, a/<name>.json, meshes.bin QLM1, t/<tx>_<tz>.bin QPR1) with four archetypes made
## like the game's: a fence (breakable root, Strength 1000), a light bin (loose, 20 kg), a lamppost (anchored: root
## -1, the pole Strength 2000, 1,200 kg) and a dumpster (loose, 900 kg: heavy, two-way). Checked: a car at 15 m/s
## breaks the fence row, knocks the bin and snaps the post without stopping; a car at 2.5 m/s is stopped by the
## post (it holds); the bodies sleep and freeze; far away everything is put back; the costs.

var cases: Node
var fails := 0
const DT := 1.0 / 72.0
const DIR := "user://qc_test_props"

func check(cond: bool, what: String) -> void:
	cases.check(cond, what)
	if not cond:
		fails += 1

func run(c: Node) -> int:
	cases = c
	var car_model: String = c.call("_car_model")
	if car_model.is_empty():
		print("skip  props (no vehicle exported)")
		return 0
	_write_layer()
	var bp := BreakableProps.new()
	bp.root = DIR
	bp.camera = c.get("cam")
	add_child(bp)
	var cam: Camera3D = c.get("cam")
	cam.global_position = Vector3(1000, 1.7, 1000 - 5)
	# streamed in (the tiles load on workers: real time, also under --fixed-fps)
	await _wait_tile(bp, Vector2i(7, 7))
	check(int(bp.stats["tiles"]) > 0, "props: the tiles stream in (%d)" % int(bp.stats["tiles"]))
	if OS.get_environment("QC_TEST_DBG") == "1":
		for k in bp._tiles:
			if not (bp._tiles[k]["rows"] as PackedFloat32Array).is_empty():
				print("     dbg tile ", k, " rows ", (bp._tiles[k]["rows"] as PackedFloat32Array).size() / 13, " cells ", (bp._tiles[k]["cells"] as Dictionary).keys())
		print("     dbg archetypes ", bp._arch.keys(), " names ", bp._names)
	# idle: a car driving where there are no props costs nothing but the cell lookups
	var car := GtaVehicle.new()
	add_child(car)
	car.spawn(car_model)
	car.wait_for_ground = false
	car.global_position = Vector3(1000, 0.6, 1000 + 20)
	for i in 20:
		await get_tree().physics_frame
	var h := _hold(car, 15.0, 990.0 + 0.3)
	var t0 := Time.get_ticks_msec()
	var v_after_fence := -1.0
	var broke_at := -1
	for i in 72 * 7:
		await get_tree().physics_frame
		if broke_at < 0 and int(bp.stats["breaks"]) > 0:
			broke_at = i
		if broke_at >= 0 and i == broke_at + 20:
			v_after_fence = car.linear_velocity.length()
	print("     props: %d prop checks; the car stopped at z %.1f, %.1f m/s" % [int(bp.stats["checks"]), car.global_position.z - 1000.0, car.linear_velocity.length()])
	print("     props: breaks %d, knocks %d, colliders %d, knocked %d, live bodies %d; a break's cost %.2f ms (worst %.2f), the props' physics step worst %.2f ms" % [
		int(bp.stats["breaks"]), int(bp.stats["knocks"]), int(bp.stats["colliders"]), bp.knocked_count(), bp.dynamic_count(),
		int(bp.stats["hit_us_last"]) / 1000.0, int(bp.stats["hit_us_max"]) / 1000.0, int(bp.stats["step_us_max"]) / 1000.0])
	check(int(bp.stats["breaks"]) >= 3, "props: 15 m/s: the fences and the post break (%d)" % int(bp.stats["breaks"]))
	check(int(bp.stats["knocks"]) >= 1, "props: 15 m/s: the bin is knocked away (%d)" % int(bp.stats["knocks"]))
	check(v_after_fence > 6.0 and v_after_fence < 14.5, "props: 15 m/s: the fences slow the car but do not stop it (%.1f m/s after)" % v_after_fence)
	print("     props: the last break's parts: " + ", ".join(["body", "meshes", "stump", "knock", "car", "effects"].map(func(k): return "%s %.2f" % [k, int(bp.stats.get("last_%s_us" % k, 0)) / 1000.0])) + " ms")
	check(bp.knocked_count() >= 4, "props: the broken ones leave the merged map (%d in the shaders' list)" % bp.knocked_count())
	var box: Variant = BreakableProps.GtaEnv._globals_added.get("gta_knock_box")
	if box is Vector4:
		check((box as Vector4).w > 0.0, "props: the shaders' knock sphere is set (r %.1f)" % (box as Vector4).w)
	h.queue_free()
	car.queue_free()
	# sleep -> freeze
	var frozen_at := -1.0
	for i in 72 * 6:
		await get_tree().physics_frame
		if bp.dynamic_count() == 0:
			frozen_at = i * DT
			break
	if frozen_at < 0.0:
		for st in bp._dynamic:
			print("     still live: ", (st as BreakableProps.PropState).key, " v ", (st as BreakableProps.PropState).body.linear_velocity, " w ", (st as BreakableProps.PropState).body.angular_velocity, " at ", (st as BreakableProps.PropState).body.global_position)
	check(frozen_at >= 0.0, "props: the bodies sleep and freeze (%.1f s)" % frozen_at)
	# a slow car: the post holds and stops it
	var car2 := GtaVehicle.new()
	add_child(car2)
	car2.spawn(car_model)
	car2.wait_for_ground = false
	car2.global_position = Vector3(1006, 0.6, 992.0)
	for i in 20:
		await get_tree().physics_frame
	var h2 := _hold(car2, 2.5, 980.0 + 0.6)
	var breaks0 := int(bp.stats["breaks"])
	for i in 72 * 5:
		await get_tree().physics_frame
	print("     props: 2.5 m/s into the second post: breaks %d, car at z %.2f, speed %.2f m/s" % [int(bp.stats["breaks"]) - breaks0,
		car2.global_position.z - 1000.0, car2.linear_velocity.length()])
	check(int(bp.stats["breaks"]) == breaks0, "props: 2.5 m/s: the post holds")
	check(car2.global_position.z + car2.hull_min.z > 980.0 - 0.3, "props: 2.5 m/s: the post stops the car (front at z %.2f)" % (car2.global_position.z + car2.hull_min.z - 1000.0))
	h2.queue_free()
	car2.queue_free()
	await _crash_perf(bp, car_model, cam)
	for k in BOOM_V.size():
		await _boom_case(bp, car_model, cam, k)
	# far away: put back
	cam.global_position = Vector3(1000, 1.7, 1000 + 400)
	for i in 20:
		await get_tree().process_frame
	check(bp.knocked_count() == 0, "props: 400 m away the knocked props are back in the map (%d)" % bp.knocked_count())
	box = BreakableProps.GtaEnv._globals_added.get("gta_knock_box")
	if box is Vector4:
		check((box as Vector4).w <= 0.0, "props: and the shaders' knock list is empty again")
	bp.queue_free()
	return fails

## The perf gate's scene (run with --fixed-fps 72 for frame costs): a car at 15 m/s through a row of six fences
## while three peds beside it die as ragdolls. Frame wall times before / during / after.
func _crash_perf(bp: BreakableProps, car_model: String, cam: Camera3D) -> void:
	# (the car's own dent and crash sound, GtaVehicle._impact, off: the vehicle code's cost, the same for a wall)
	bp.car_damage = false
	cam.global_position = Vector3(1100, 1.7, 960)
	await _wait_tile(bp, Vector2i(8, 7))
	var car := GtaVehicle.new()
	add_child(car)
	car.spawn(car_model)
	car.wait_for_ground = false
	car.global_position = Vector3(1100, 0.6, 972)
	var peds: Array = []
	for k in 3:
		var p: AmbientPed = cases.call("_ped", Vector3(1103 + k * 0.8, 0, 951))
		if p != null:
			peds.append(p)
	for i in 30:
		await get_tree().physics_frame
	var h := _hold(car, 15.0, 940.0)
	var base: Vector2 = await cases.call("_frames", 60)
	var breaks0 := int(bp.stats["breaks"])
	var pool := RagdollPool.of(self)
	var crash := Vector2.ZERO
	var t_prev := Time.get_ticks_usec()
	var sum := 0.0
	var n := 0
	var killed := false
	var kill_ms := 0.0
	var spike_at := -1
	for i in 144:
		await get_tree().process_frame
		var t := Time.get_ticks_usec()
		var ms := (t - t_prev) / 1000.0
		t_prev = t
		if not killed and int(bp.stats["breaks"]) > breaks0:
			killed = true
			var tk := Time.get_ticks_usec()
			for p in (peds if OS.get_environment("QC_TEST_NOKILL") != "1" else []):
				pool.kill(p, Vector3.ZERO, Vector3(0, 2, -9), (p as Node3D).global_position + Vector3.UP, 1.0)
			kill_ms = (Time.get_ticks_usec() - tk) / 1000.0
		if killed:
			sum += ms
			n += 1
			if ms > crash.y:
				crash.y = ms
				spike_at = i
			if ms > 8.0 and OS.get_environment("QC_TEST_DBG") == "1":
				print("     crash: a %.1f ms frame at %d (break parts: %s)" % [ms, i, ", ".join(["body", "meshes", "stump", "knock", "car", "effects"].map(func(k): return "%s %.2f" % [k, int(bp.stats.get("last_%s_us" % k, 0)) / 1000.0]))])
	crash.x = sum / maxi(n, 1)
	print("     crash perf (--fixed-fps 72 frame wall times): before mean %.2f / max %.2f ms; fence row + 3 ragdolls mean %.2f / max %.2f ms; %d fences broken, %d ragdolls live at most; the 3 ragdoll kills %.2f ms in one frame" % [
		base.x, base.y, crash.x, crash.y, int(bp.stats["breaks"]) - breaks0, int(pool.stats["max_live"]), kill_ms])
	check(int(bp.stats["breaks"]) - breaks0 >= 2, "crash: the fence row breaks")
	check(crash.x - base.x < 2.0 and crash.y < 8.0, "crash: a fence row and 3 ragdolls within budget on the desktop proxy (+%.2f ms a frame, worst frame %.1f ms)" % [crash.x - base.x, crash.y])
	bp.car_damage = true
	h.queue_free()
	car.queue_free()
	for p in peds:
		if is_instance_valid(p):
			p.queue_free()

## The Fort Zancudo gate's boom barrier (prop_sec_barrier_ld_01a: anchored, a 2.9 kg hinge root and five 10 kg arm
## chunks of Strength 500 in a chain; the real doc when the props layer is exported): a car at BOOM_V[k] m/s into
## the arm snaps it off and keeps going (GTA V: the arms break off as you drive through).
const BOOM_V := [10.0, 20.0]
const BOOM_X := [1196.0, 1226.0]   ## the hinges (the arm runs +x, 7.6 m, across the car's line at x + 4)
const BOOM_Z := 1000.0
const BOOM_Y := 0.9
const BOOM_REAL := "res://gamedata/quest/layers/props/a/prop_sec_barrier_ld_01a.json"

func _boom_case(bp: BreakableProps, car_model: String, cam: Camera3D, k: int) -> void:
	var x: float = BOOM_X[k] + 4.0
	cam.global_position = Vector3(x, 1.7, BOOM_Z + 10.0)
	await _wait_tile(bp, Vector2i(int(floor(x / 128.0)), int(floor(BOOM_Z / 128.0))))
	var car := GtaVehicle.new()
	add_child(car)
	car.spawn(car_model)
	car.wait_for_ground = false
	car.global_position = Vector3(x, 0.6, BOOM_Z + 30.0)
	for i in 20:
		await get_tree().physics_frame
	var v: float = BOOM_V[k]
	var h := _hold(car, v, BOOM_Z)
	var b0 := int(bp.stats["breaks"]) + int(bp.stats["knocks"])
	var broke_at := -1
	var v_after := -1.0
	for i in 72 * 4:
		await get_tree().physics_frame
		if broke_at < 0 and int(bp.stats["breaks"]) + int(bp.stats["knocks"]) > b0:
			broke_at = i
		if broke_at >= 0 and i == broke_at + 18:
			v_after = car.linear_velocity.length()
			break
	var v_rel: float = h.get("v_at_release")
	print("     boom barrier (%s doc): %.0f m/s: broke %s, car %.1f m/s at the arm -> %.1f m/s 0.25 s later, front at z %.1f" % [
		"the game's" if FileAccess.file_exists(BOOM_REAL) else "synthetic", v, broke_at >= 0, v_rel, v_after, car.global_position.z + car.hull_min.z - BOOM_Z])
	check(broke_at >= 0, "boom barrier: a car at %.0f m/s breaks the arm" % v)
	check(v_after > 0.85 * v, "boom barrier: %.0f m/s: the car is barely slowed (%.1f m/s after)" % [v, v_after])
	h.queue_free()
	car.queue_free()

func _boom_doc() -> Dictionary:
	if FileAccess.file_exists(BOOM_REAL):
		var d: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(BOOM_REAL))
		d["name"] = "t_boom"
		var meshes := {}
		for i in (d["groups"] as Array).size():
			meshes[str(i)] = "t_boom|%d" % i
		d["meshes"] = meshes
		d["tex"] = ""
		d["layers"] = 0
		d["fx"] = ""
		d["lights"] = []
		return d
	var g := func(n: String, s: float, m: float, parent := 255) -> Dictionary:
		return {"name": n, "strength": s, "mass": m, "parent": parent}
	var groups := [g.call("Prop_Sec_barrier_LD_01a", -1.0, 2.93), g.call("chunk_01", 500.0, 10.0, 0), g.call("chunk_02", 500.0, 10.0, 1),
		g.call("chunk_03", 500.0, 10.0, 2), g.call("chunk_04", 500.0, 10.0, 3), g.call("chunk_05", 500.0, 10.0, 3)]
	var kids := [{"mass": 2.93, "group": 0, "shape": _box_shape(Vector3(0.47, 0.25, 0.08), Vector3(-0.08, 0.01, 0.05))}]
	var at := [0.90, 2.47, 4.32, 6.49, 3.95]
	var lens := [1.47, 1.66, 2.01, 2.32, 0.52]
	for i in 5:
		kids.append({"mass": 10.0, "group": i + 1, "shape": _box_shape(Vector3(lens[i], 0.147 if i < 4 else 0.52, 0.04), Vector3(at[i], 0.01, 0.03))})
	return _doc("t_boom", "anchored", 52.9, groups, kids)

func _wait_tile(bp: BreakableProps, k: Vector2i) -> void:
	for i in 600:
		await get_tree().process_frame
		if bp._tiles.has(k) and not bp._tile_tasks.has(k):
			return
		OS.delay_msec(5)

func _hold(car: GtaVehicle, v: float, until_z: float) -> Node:
	var holder: Node = load("res://scripts/tests/world_physics_cases.gd").SpeedHolder.new()
	holder.car = car
	holder.v = v
	holder.until_z = until_z
	add_child(holder)
	return holder

# -- the synthetic layer -----------------------------------------------------------------------------------------------

func _box_shape(size: Vector3, at: Vector3) -> Dictionary:
	return {"kind": "box", "size": [size.x, size.y, size.z], "xf": [1, 0, 0, 0, 1, 0, 0, 0, 1, at.x, at.y, at.z], "material": 0}

func _doc(name: String, cls: String, mass: float, groups: Array, children: Array) -> Dictionary:
	var meshes := {}
	for i in groups.size():
		meshes[str(i)] = "%s|%d" % [name, i]
	return {"name": name, "kind": "frag", "class": cls, "mass": mass, "groups": groups, "children": children,
		"meshes": meshes, "tex": "", "layers": 0, "fx": "", "lights": []}

func _write_layer() -> void:
	DirAccess.make_dir_recursive_absolute(DIR + "/a")
	DirAccess.make_dir_recursive_absolute(DIR + "/t")
	var g := func(n: String, s: float, m: float, parent := 255) -> Dictionary:
		return {"name": n, "strength": s, "mass": m, "parent": parent}
	var docs := {
		"t_fence": _doc("t_fence", "breakable", 250.0, [g.call("fence", 1000.0, 250.0)],
			[{"mass": 250.0, "group": 0, "shape": _box_shape(Vector3(4.0, 2.2, 0.1), Vector3(0, 1.1, 0))}]),
		"t_bin": _doc("t_bin", "loose", 20.0, [g.call("bin", 0.0, 20.0)],
			[{"mass": 20.0, "group": 0, "shape": _box_shape(Vector3(0.6, 1.0, 0.6), Vector3(0, 0.5, 0))}]),
		"t_post": _doc("t_post", "anchored", 1300.0, [g.call("base", -1.0, 100.0), g.call("pole", 2000.0, 1200.0, 0)],
			[{"mass": 100.0, "group": 0, "shape": _box_shape(Vector3(0.6, 0.15, 0.6), Vector3(0, 0.075, 0))},
			 {"mass": 1200.0, "group": 1, "shape": _box_shape(Vector3(0.35, 9.0, 0.35), Vector3(0, 4.65, 0))}]),
		"t_dumpster": _doc("t_dumpster", "loose", 900.0, [g.call("dumpster", 0.0, 900.0)],
			[{"mass": 900.0, "group": 0, "shape": _box_shape(Vector3(2.0, 1.3, 1.2), Vector3(0, 0.65, 0))}]),
		"t_boom": _boom_doc(),
	}
	var names := ["t_fence", "t_bin", "t_post", "t_dumpster", "t_boom"]
	for n in names:
		var f := FileAccess.open("%s/a/%s.json" % [DIR, n], FileAccess.WRITE)
		f.store_string(JSON.stringify(docs[n]))
		f.close()
	var f := FileAccess.open(DIR + "/index.json", FileAccess.WRITE)
	f.store_string(JSON.stringify({"version": 1, "tile": 128.0, "archetypes": names}))
	f.close()
	# meshes: a box per group (the shapes' own boxes)
	var recs := []
	for n in names:
		var d: Dictionary = docs[n]
		for ch in d["children"]:
			var sd: Dictionary = ch["shape"]
			var sz := Vector3(sd["size"][0], sd["size"][1], sd["size"][2])
			var at := Vector3(sd["xf"][9], sd["xf"][10], sd["xf"][11])
			recs.append(["%s|%d" % [n, int(ch["group"])], sz, at])
	var mf := FileAccess.open(DIR + "/meshes.bin", FileAccess.WRITE)
	mf.store_buffer("QLM1".to_ascii_buffer())
	mf.store_32(recs.size())
	for r in recs:
		var bm := BoxMesh.new()
		bm.size = r[1]
		var arr := bm.get_mesh_arrays()
		var nb: PackedByteArray = (r[0] as String).to_utf8_buffer()
		mf.store_32(nb.size())
		mf.store_buffer(nb)
		for k in (4 - nb.size() % 4) % 4:
			mf.store_8(0)
		var pos: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
		var nrm: PackedVector3Array = arr[Mesh.ARRAY_NORMAL]
		var uv: PackedVector2Array = arr[Mesh.ARRAY_TEX_UV]
		var idx: PackedInt32Array = arr[Mesh.ARRAY_INDEX]
		mf.store_32(pos.size())
		mf.store_32(idx.size())
		mf.store_32(0)
		for p in pos:
			var q: Vector3 = p + (r[2] as Vector3)
			mf.store_float(q.x); mf.store_float(q.y); mf.store_float(q.z)
		for p in nrm:
			mf.store_float(p.x); mf.store_float(p.y); mf.store_float(p.z)
		for p in uv:
			mf.store_float(p.x); mf.store_float(p.y)
		for i in idx:
			mf.store_32(i)
	mf.close()
	# placements: a fence row across the road at z = 990 (x 994 / 998 / 1002), the bin at z 986, a post at z 980
	# (on the car's line) and another beside it at x 1006 for the slow car, the dumpster off the road
	var rows := PackedFloat32Array()
	var place := func(ai: int, x: float, z: float) -> void:
		rows.append_array(PackedFloat32Array([ai, 1, 0, 0, 0, 1, 0, 0, 0, 1, x, 0.0, z]))
	place.call(0, 994.0, 990.0)
	place.call(0, 998.0, 990.0)
	place.call(0, 1002.0, 990.0)
	place.call(1, 1000.0, 986.0)
	place.call(2, 1000.0, 980.0)
	place.call(2, 1006.0, 980.0)
	place.call(3, 1012.0, 975.0)
	_write_tile(DIR + "/t/%d_%d.bin" % [int(floor(1000.0 / 128.0)), int(floor(980.0 / 128.0))], rows)
	# the crash scene: six fences across the road at z 950 (x 1090 .. 1110)
	var row2 := PackedFloat32Array()
	for k in 6:
		row2.append_array(PackedFloat32Array([0, 1, 0, 0, 0, 1, 0, 0, 0, 1, 1090.0 + k * 4.0, 0.0, 950.0]))
	_write_tile(DIR + "/t/%d_%d.bin" % [int(floor(1090.0 / 128.0)), int(floor(950.0 / 128.0))], row2)
	# the boom barriers: two arms across the road at z BOOM_Z, BOOM_Y up (the gate's hinge height)
	var row3 := PackedFloat32Array()
	for bx in BOOM_X:
		row3.append_array(PackedFloat32Array([4, 1, 0, 0, 0, 1, 0, 0, 0, 1, bx, BOOM_Y, BOOM_Z]))
	_write_tile(DIR + "/t/%d_%d.bin" % [int(floor(1196.0 / 128.0)), int(floor(BOOM_Z / 128.0))], row3)

func _write_tile(path: String, rows: PackedFloat32Array) -> void:
	var tf := FileAccess.open(path, FileAccess.WRITE)
	tf.store_buffer("QPR1".to_ascii_buffer())
	tf.store_32(rows.size() / 13)
	tf.store_buffer(rows.to_byte_array())
	tf.close()
