extends Node
## Hand pickup cases (test_hand_pickup.gd). A synthetic props layer in the converter's layout (index.json, a/<name>.json,
## meshes.bin QLM1, t/<tx>_<tz>.bin QPR1) on E: scratch: two light cones (loose, 2 kg), a third cone for the ped, a crate
## (loose, 60 kg: dragged), a dumpster (loose, 900 kg: does not move), a fence (breakable root: not taken). Checked: the
## mode off is inert; idle costs two grip reads; a grip on a cone promotes it (out of the merged map, one live body) and
## the hand carries and turns it; the other hand takes it over; a throw leaves with the hand's velocity and knocks the
## cone it meets; a cone thrown through a ped strikes it; the crate drags behind the hand without lifting; the dumpster
## does not move and the hand slips; let go, the bodies sleep, freeze and are put back far away; the pause row.

var fails := 0
const DT := 1.0 / 72.0
var DIR := OS.get_environment("QC_TEST_DIR") if OS.has_environment("QC_TEST_DIR") else ProjectSettings.globalize_path("res://_tools/tmp/hand_pickup/synth")
const CONE_A := Vector3(1000, 0, 1000)
const CONE_B := Vector3(1000, 0, 1002.5)
const CONE_C := Vector3(990, 0, 1000)
const CRATE := Vector3(1004, 0, 1000)
const DUMPSTER := Vector3(1008, 0, 1004)
const FENCE := Vector3(996, 0, 1000)
const PED := Vector3(987.0, 0, 1000)

var bp: BreakableProps
var hp: HandPickup
var lh: Node3D
var rh: Node3D
var cam: Camera3D

func check(cond: bool, what: String) -> void:
	if cond:
		print("ok   ", what)
	else:
		fails += 1
		printerr("FAIL: ", what)

func _frames(n: int) -> void:
	for i in n:
		await get_tree().physics_frame

func _hand(h: Node3D, at: Vector3, grip: float, basis := Basis()) -> void:
	h.global_transform = Transform3D(basis, at)
	h.set_meta("grip", grip)

## Moves `h` from where it is to `to` over `n` physics frames (grip kept).
func _move(h: Node3D, to: Vector3, n: int, track: Callable = Callable()) -> void:
	var from := h.global_position
	for i in n:
		h.global_position = from.lerp(to, float(i + 1) / n)
		await get_tree().physics_frame
		if track.is_valid():
			track.call(i)

func run() -> int:
	_write_layer()
	var floor_body := StaticBody3D.new()
	var fs := CollisionShape3D.new()
	var fb := BoxShape3D.new()
	fb.size = Vector3(400, 1, 400)
	fs.shape = fb
	fs.position = Vector3(1000, -0.5, 1000)
	floor_body.add_child(fs)
	add_child(floor_body)
	cam = Camera3D.new()
	add_child(cam)
	cam.global_position = Vector3(1000, 1.7, 995)
	cam.current = true
	bp = BreakableProps.new()
	bp.root = DIR
	bp.camera = cam
	add_child(bp)
	for i in 600:
		await get_tree().process_frame
		if bp._tiles.has(Vector2i(7, 7)) and not bp._tile_tasks.has(Vector2i(7, 7)):
			break
		OS.delay_msec(5)
	check(bp._tiles.has(Vector2i(7, 7)), "the synthetic tile streams in")
	lh = Node3D.new()
	lh.name = "LeftProxy"
	rh = Node3D.new()
	rh.name = "RightProxy"
	add_child(lh)
	add_child(rh)
	_hand(lh, Vector3(999, 1.2, 997), 0.0)
	_hand(rh, Vector3(1001, 1.2, 997), 0.0)
	hp = HandPickup.new()
	hp.force_active = true
	hp.left_hand = lh
	hp.right_hand = rh
	hp.props = bp
	add_child(hp)
	await _frames(4)
	await _case_off()
	await _case_idle()
	await _case_grab_carry_pass_throw()
	await _case_ped()
	await _case_heavy()
	await _case_lifecycle()
	_case_prefs()
	return fails

func _case_off() -> void:
	HandPickup.set_enabled(false)
	_hand(rh, CONE_A + Vector3(0, 0.4, 0), 1.0)
	await _frames(10)
	check(not hp.holding(1) and bp.knocked_count() == 0 and int(hp.stats["lookups"]) == 0,
		"mode off: a grip on a cone does nothing (held %s, knocked %d, lookups %d)" % [hp.holding(1), bp.knocked_count(), int(hp.stats["lookups"])])
	_hand(rh, Vector3(1001, 1.2, 997), 0.0)
	await _frames(2)
	HandPickup.set_enabled(true)
	HandPickup.init_from_args(PackedStringArray(), "some_capture")
	check(not HandPickup.enabled, "a critic capture (Game.capture_name set) forces it off")
	HandPickup.init_from_args(PackedStringArray(["--hand-pickup"]), "some_capture")
	check(HandPickup.enabled, "... unless --hand-pickup asks for it")
	HandPickup.init_from_args(PackedStringArray(["--no-hand-pickup"]))
	check(not HandPickup.enabled, "--no-hand-pickup turns it off")
	HandPickup.init_from_args(PackedStringArray())
	check(HandPickup.enabled, "on by default")

func _case_idle() -> void:
	# idle: nothing held, no grip: the step reads the two grips and returns
	var n := 5000
	var t0 := Time.get_ticks_usec()
	for i in n:
		hp._physics_process(DT)
	var us := float(Time.get_ticks_usec() - t0) / n
	print("     idle step: %.2f us (nothing held, grips open)" % us)
	check(us < 20.0, "idle: the hands' step costs next to nothing (%.2f us)" % us)
	check(int(hp.stats["lookups"]) == 0, "idle: no prop lookups")

func _case_grab_carry_pass_throw() -> void:
	# grab: the right hand closes inside cone A
	_hand(rh, CONE_A + Vector3(0, 0.4, 0), 1.0)
	await _frames(2)
	check(hp.holding(1), "grab: the right grip on cone A takes it")
	check(bp.knocked_count() == 1 and bp.dynamic_count() == 1, "grab: promoted, out of the merged map (knocked %d, live %d)" % [bp.knocked_count(), bp.dynamic_count()])
	check(int(hp.stats["lookups"]) == 1, "grab: one cell lookup for the press (%d)" % int(hp.stats["lookups"]))
	check(HandPickup.busy_right and not HandPickup.busy_left, "grab: the right hand is busy")
	check(rh.get_meta("pulse", 0.0) > 0.0, "grab: a haptic pulse")
	var body := hp.held_body(1)
	var off := body.global_position - rh.global_position
	# carry: up and to the side
	var hold_us: Array = []
	await _move(rh, CONE_A + Vector3(0.6, 1.0, -0.5), 48, func(_i): hold_us.append(int(hp.stats["step_us_last"])))
	await _frames(6)
	var err := (body.global_position - (rh.global_position + off)).length()
	check(err < 0.03, "carry: the cone follows the hand (%.3f m off)" % err)
	check(body.global_position.y > 0.5, "carry: lifted (y %.2f)" % body.global_position.y)
	var mean := 0.0
	for u in hold_us:
		mean += float(u)
	mean /= maxf(hold_us.size(), 1)
	print("     holding step: %.1f us mean, %d us worst" % [mean, int(hp.stats["step_us_max"])])
	# turn: the hand turns 90 deg about up
	rh.global_basis = Basis(Vector3.UP, PI / 2.0)
	await _frames(8)
	var ang := body.global_basis.get_rotation_quaternion().angle_to(Quaternion(Vector3.UP, PI / 2.0))
	check(ang < 0.1, "carry: the cone turns with the hand (%.2f rad off)" % ang)
	# pass: the left hand closes on it
	_hand(lh, body.global_position + Vector3(0, 0.3, 0), 1.0, rh.global_basis)
	await _frames(2)
	check(hp.holding(0) and not hp.holding(1) and hp.held_body(0) == body, "pass: the left hand takes it from the right")
	check(int(hp.stats["passes"]) == 1 and HandPickup.busy_left and not HandPickup.busy_right, "pass: counted, the left hand busy")
	rh.set_meta("grip", 0.0)
	await _frames(2)
	check(hp.holding(0), "pass: the right grip opening does not drop it")
	# throw: back, then forward at 9 m/s, let go at the end
	var top := CONE_A + Vector3(0, 0.9, -0.8)
	await _move(lh, top, 24)
	await _frames(4)
	var knocks0 := int(bp.stats["knocks"])
	var spd := 9.0
	var n := 10
	await _move(lh, top + Vector3(0, 0, spd * n * DT), n)
	# (the hand still moving as the grip opens, as a real throw)
	lh.global_position += Vector3(0, 0, spd * DT)
	lh.set_meta("grip", 0.0)
	await _frames(1)
	var v := body.linear_velocity
	print("     throw: released at %s m/s (hand 9.0 along +z)" % v)
	check(not hp.holding(0) and absf(v.z - spd) < 1.0 and absf(v.x) < 0.5, "throw: it leaves with the hand's velocity (%.2f m/s along z)" % v.z)
	check(hp.events.has("throw"), "throw: counted as a throw")
	var t_us: Array = []
	for i in 72:
		await get_tree().physics_frame
		t_us.append(int(hp.stats["step_us_last"]))
	print("     after the throw: hands step worst %d us; knocks %d" % [t_us.max(), int(bp.stats["knocks"]) - knocks0])
	var parts := []
	for k in bp.stats:
		if str(k).begins_with("hand_"):
			parts.append("%s %d" % [k, int(bp.stats[k])])
	print("     props' hand parts (us): " + ", ".join(parts))
	check(int(bp.stats["knocks"]) > knocks0 and bp.knocked_count() == 2, "throw: the thrown cone knocks cone B (knocks %d, knocked %d)" % [int(bp.stats["knocks"]) - knocks0, bp.knocked_count()])

func _case_ped() -> void:
	var ped := Node3D.new()
	ped.name = "FakePed"
	add_child(ped)
	ped.global_position = PED
	ped.add_to_group("qc_shootable_peds")
	_hand(rh, CONE_C + Vector3(0, 0.4, 0), 1.0)
	await _frames(2)
	check(hp.holding(1), "ped: the right hand takes cone C")
	var top := CONE_C + Vector3(0.6, 1.0, 0)
	await _move(rh, top, 24)
	await _frames(4)
	await _move(rh, top + Vector3(-8.0 * 10 * DT, 0, 0), 10)
	rh.global_position += Vector3(-8.0 * DT, 0, 0)
	rh.set_meta("grip", 0.0)
	var b := hp.held_body(1)
	for i in 50:
		await get_tree().physics_frame
	check(int(hp.stats["ped_hits"]) == 1, "ped: the thrown cone strikes the ped once (%d)" % int(hp.stats["ped_hits"]))
	if b != null:
		check(b.global_position.x > PED.x - 0.6, "ped: and bounces off it (x %.2f)" % (b.global_position.x - PED.x))
	ped.queue_free()

func _case_heavy() -> void:
	# the crate (60 kg): dragged by its +x face, lags, not lifted
	var y0 := CRATE.y
	_hand(rh, CRATE + Vector3(0.35, 0.6, 0), 1.0)
	await _frames(2)
	check(hp.holding(1), "heavy: the right hand takes the crate")
	var b := hp.held_body(1)
	var lag := [0.0]
	await _move(rh, CRATE + Vector3(1.35, 0.6, 0), 72, func(_i):
		lag[0] = maxf(lag[0], (rh.global_position.x - 0.35) - b.global_position.x))
	await _frames(72)
	var dx := b.global_position.x - CRATE.x
	print("     heavy: crate moved %.2f m (hand 1.0 m), worst lag %.2f m, y %.3f" % [dx, lag[0], b.global_position.y - y0])
	check(dx > 0.6, "heavy: the crate drags after the hand (%.2f m)" % dx)
	check(lag[0] > 0.05, "heavy: it lags the hand (%.2f m)" % lag[0])
	# lift: the hand goes up 0.6 m: it does not come off the ground
	await _move(rh, rh.global_position + Vector3(0, 0.6, 0), 36)
	await _frames(12)
	check(b.global_position.y - y0 < 0.1, "heavy: not lifted (y %.3f)" % (b.global_position.y - y0))
	rh.set_meta("grip", 0.0)
	await _frames(2)
	check(not hp.holding(1), "heavy: let go")
	# the dumpster (900 kg): does not move, the hand slips off
	_hand(rh, DUMPSTER + Vector3(1.05, 0.8, 0), 1.0)
	await _frames(2)
	check(hp.holding(1), "dumpster: the hand takes hold")
	var d := hp.held_body(1)
	var slips0 := int(hp.stats["slips"])
	await _move(rh, DUMPSTER + Vector3(2.5, 0.8, 0), 72)
	await _frames(4)
	check(d != null and d.global_position.distance_to(DUMPSTER) < 0.1, "dumpster: does not move (%.3f m)" % d.global_position.distance_to(DUMPSTER))
	check(int(hp.stats["slips"]) > slips0 and not hp.holding(1), "dumpster: the hand slips off")
	rh.set_meta("grip", 0.0)
	await _frames(2)
	# the fence (a breakable root) is not taken
	var g0 := int(hp.stats["grabs"])
	_hand(rh, FENCE + Vector3(0, 1.0, 0), 1.0)
	await _frames(3)
	check(not hp.holding(1) and int(hp.stats["grabs"]) == g0, "fence: not taken (a breakable root stays)")
	rh.set_meta("grip", 0.0)
	await _frames(2)

func _case_lifecycle() -> void:
	_hand(lh, Vector3(999, 1.2, 990), 0.0)
	_hand(rh, Vector3(1001, 1.2, 990), 0.0)
	var frozen_at := -1.0
	for i in 72 * 8:
		await get_tree().physics_frame
		if bp.dynamic_count() == 0:
			frozen_at = i * DT
			break
	check(frozen_at >= 0.0, "let go: every body sleeps and freezes (%.1f s)" % frozen_at)
	check(hp.tracked_count() == 0, "let go: no body followed any more (%d)" % hp.tracked_count())
	# a frozen knocked cone taken again
	var st: BreakableProps.PropState = null
	for k in bp._knocked:
		if (k as BreakableProps.PropState).body != null and (k as BreakableProps.PropState).body.mass < 5.0:
			st = k
			break
	if st != null:
		var at: Vector3 = st.body.global_transform * Vector3(0, 0.35, 0)
		_hand(rh, at, 1.0)
		await _frames(2)
		check(hp.holding(1) and not st.body.freeze and st.held, "a frozen knocked cone is taken again (and woken)")
		rh.set_meta("grip", 0.0)
		await _frames(2)
		check(not hp.holding(1) and not st.held and hp.events[-1] == "drop", "set down: let go without a throw")
	var knocked := bp.knocked_count()
	check(knocked >= 4, "the moved props stay out of the merged map meanwhile (%d)" % knocked)
	cam.global_position = Vector3(1000, 1.7, 1400)
	for i in 20:
		await get_tree().process_frame
	check(bp.knocked_count() == 0, "far away: every prop the hands moved is put back (%d)" % bp.knocked_count())

func _case_prefs() -> void:
	var tmp := ProjectSettings.globalize_path("res://_tools/tmp/hand_pickup/prefs")
	DirAccess.make_dir_recursive_absolute(tmp)
	QuestPrefs.CFG_OVERRIDE = tmp.path_join("prefs.cfg")
	QuestPrefs.ARGS_OVERRIDE = tmp.path_join("args.txt")
	for f in [QuestPrefs.CFG_OVERRIDE, QuestPrefs.ARGS_OVERRIDE]:
		DirAccess.remove_absolute(f)
	var prefs := QuestPrefs.get_prefs()
	check(prefs.get_value(QuestPrefs.PREF_HAND_PICKUP) == 1, "pause row: On by default")
	prefs.set_value(QuestPrefs.PREF_HAND_PICKUP, 0)
	check(not HandPickup.enabled and prefs.has_arg("--no-hand-pickup"), "row Off: written as --no-hand-pickup, live")
	prefs.set_value(QuestPrefs.PREF_HAND_PICKUP, 1)
	check(HandPickup.enabled and not prefs.has_arg("--no-hand-pickup"), "row On again")
	if PauseMenuXml.available():
		var pm := GfxPauseMenu.new()
		var row: Dictionary = {}
		for r in pm.page_rows("MENU_UNIQUE_ID_SETTINGS_DISPLAY"):
			if str(r["pref"]) == QuestPrefs.PREF_HAND_PICKUP:
				row = r
		check(not row.is_empty() and row["label"] == "Hand pickup" and (row["values"] as Array).size() == 2,
			"Display page: 'Hand pickup' Off / On (%s)" % str(row.get("values", [])))
		pm.free()
	else:
		print("skip  pause row (pausemenu.xml not exported)")

# -- the synthetic layer --------------------------------------------------------------------------------------------

func _box_shape(size: Vector3, at: Vector3) -> Dictionary:
	return {"kind": "box", "size": [size.x, size.y, size.z], "xf": [1, 0, 0, 0, 1, 0, 0, 0, 1, at.x, at.y, at.z], "material": 0}

func _doc(name: String, cls: String, mass: float, size: Vector3, strength := 0.0) -> Dictionary:
	return {"name": name, "kind": "frag", "class": cls, "mass": mass,
		"groups": [{"name": name, "strength": strength, "mass": mass, "parent": 255}],
		"children": [{"mass": mass, "group": 0, "shape": _box_shape(size, Vector3(0, size.y * 0.5, 0))}],
		"meshes": {"0": "%s|0" % name}, "tex": "", "layers": 0, "fx": "", "lights": []}

func _write_layer() -> void:
	DirAccess.make_dir_recursive_absolute(DIR + "/a")
	DirAccess.make_dir_recursive_absolute(DIR + "/t")
	var docs := {
		"h_cone": _doc("h_cone", "loose", 2.0, Vector3(0.4, 0.7, 0.4)),
		"h_crate": _doc("h_crate", "loose", 60.0, Vector3(0.8, 0.8, 0.8)),
		"h_dumpster": _doc("h_dumpster", "loose", 900.0, Vector3(2.0, 1.3, 1.2)),
		"h_fence": _doc("h_fence", "breakable", 250.0, Vector3(4.0, 2.2, 0.1), 1000.0),
	}
	var names := ["h_cone", "h_crate", "h_dumpster", "h_fence"]
	for n in names:
		var f := FileAccess.open("%s/a/%s.json" % [DIR, n], FileAccess.WRITE)
		f.store_string(JSON.stringify(docs[n]))
		f.close()
	var fi := FileAccess.open(DIR + "/index.json", FileAccess.WRITE)
	fi.store_string(JSON.stringify({"version": 1, "tile": 128.0, "archetypes": names}))
	fi.close()
	var mf := FileAccess.open(DIR + "/meshes.bin", FileAccess.WRITE)
	mf.store_buffer("QLM1".to_ascii_buffer())
	mf.store_32(names.size())
	for n in names:
		var sd: Dictionary = docs[n]["children"][0]["shape"]
		var bm := BoxMesh.new()
		bm.size = Vector3(sd["size"][0], sd["size"][1], sd["size"][2])
		var at := Vector3(0, float(sd["size"][1]) * 0.5, 0)
		var arr := bm.get_mesh_arrays()
		var nb: PackedByteArray = ("%s|0" % n).to_utf8_buffer()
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
			var q: Vector3 = p + at
			mf.store_float(q.x); mf.store_float(q.y); mf.store_float(q.z)
		for p in nrm:
			mf.store_float(p.x); mf.store_float(p.y); mf.store_float(p.z)
		for p in uv:
			mf.store_float(p.x); mf.store_float(p.y)
		for i in idx:
			mf.store_32(i)
	mf.close()
	var rows := PackedFloat32Array()
	for e in [[0, CONE_A], [0, CONE_B], [0, CONE_C], [1, CRATE], [2, DUMPSTER], [3, FENCE]]:
		var p: Vector3 = e[1]
		rows.append_array(PackedFloat32Array([e[0], 1, 0, 0, 0, 1, 0, 0, 0, 1, p.x, p.y, p.z]))
	var tf := FileAccess.open(DIR + "/t/7_7.bin", FileAccess.WRITE)
	tf.store_buffer("QPR1".to_ascii_buffer())
	tf.store_32(rows.size() / 13)
	tf.store_buffer(rows.to_byte_array())
	tf.close()
