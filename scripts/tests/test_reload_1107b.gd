extends SceneTree
## The 11-07 evening physical-reloading playtest:
##  * the slide locks back on the last shot with no magazine in (the magazine dropped, the chambered round fired), as with
##    an emptied magazine in; then a new magazine and the slide release (the reload button) chambers a round, or a rack;
##    QC_OLD_SLIDE_LOCK=1: the old rule (synthetic, then on the game's pistol);
##  * the machine guns' belt (the gun model's Gun_Feed surface, one island per round): fewer rounds drawn as the box runs
##    out (those nearest the receiver kept), none at empty or with the box out, the whole belt with a new box;
##    QC_OLD_BELT=1: kept whole (game data; skipped without it).
## Run: Godot --headless --path . --script res://scripts/tests/test_reload_1107b.gd

const Belt := preload("res://scripts/combat/belt_rounds.gd")

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

func _gun(clip := 12, reserve := 100) -> HeldWeapon:
	var g := HeldWeapon.new()
	g.info = {"name": "WEAPON_TEST", "group": "GROUP_PISTOL", "clip_size": clip, "ammo_max": 250}
	g.pool = {}
	g.ammo_key = "AMMO_TEST"
	g.ammo_reserve = reserve
	g.ammo_in_clip = clip
	return g

func _frames(rig: PhysicalReloadRig, n := 2) -> void:
	for i in n:
		rig.update(1.0 / 72.0)
		await process_frame

func _run() -> void:
	_state_checks()
	await _pistol_checks()
	await _belt_checks()
	print("%d failure(s)" % fails)
	quit(1 if fails > 0 else 0)

func _state_checks() -> void:
	PhysicalReload.forget_all()
	var g := _gun()
	var s := PhysicalReload.create(g, "WEAPON_TEST", "mag")
	check(s.release() == 11 and g.ammo_in_clip == 1 and s.chambered, "the magazine dropped: the chambered round left")
	g.ammo_in_clip -= 1
	check(s.after_shot() and not s.chambered and not s.can_fire(), "its shot: the slide locks back (nothing to feed)")
	var n := s.take_fresh()
	check(s.insert(n) and g.ammo_in_clip == 12 and not s.can_fire(), "a new magazine in: 12, nothing chambered yet")
	var r := s.cycle()
	check(bool(r["chambered"]) and not bool(r["lock"]) and s.can_fire() and g.ammo_in_clip == 12, "the slide home: a round up")
	# an emptied magazine in still locks (as before)
	for i in 12:
		g.ammo_in_clip -= 1
		s.after_shot()
	check(g.ammo_in_clip == 0 and s.mag_in and not s.chambered, "twelve shots: empty with the magazine in")
	# the old rule
	OS.set_environment("QC_OLD_SLIDE_LOCK", "1")
	g.ammo_in_clip = 12
	var s2 := PhysicalReload.create(g, "WEAPON_TEST2", "mag")
	s2.release()
	g.ammo_in_clip -= 1
	check(not s2.after_shot(), "QC_OLD_SLIDE_LOCK=1: no lock without a magazine (before)")
	OS.set_environment("QC_OLD_SLIDE_LOCK", "")
	# a pump / bolt never locks this way
	var gp := _gun(8)
	var sp := PhysicalReload.create(gp, "WEAPON_TESTP", "pump")
	gp.ammo_in_clip = 1
	gp.ammo_in_clip -= 1
	check(not sp.after_shot(), "a pump's last shell: no slide lock (its fore-end)")
	g.free()
	gp.free()

func _pistol_checks() -> void:
	if not WeaponData.exists("WEAPON_PISTOL"):
		print("skip  the pistol (gamedata/weapons not exported)")
		return
	PhysicalReload.forget_all()
	PhysicalReload.set_enabled(true)
	var rig := PhysicalReloadRig.new()
	rig.force_active = true
	root.add_child(rig)
	rig.test_grip = 0.0
	rig.test_pose = Transform3D(Basis(), Vector3(1, 1, 1))
	var h := HeldWeapon.new()
	h.pool = {}
	root.add_child(h)
	check(h.setup("WEAPON_PISTOL"), "pistol set up")
	h.global_transform = Transform3D(Basis(), Vector3(0, 1.3, 0))
	h.ammo_reserve = 200
	rig.attach(h)
	await _frames(rig)
	check(rig.release_button() and not h.physical.mag_in and h.ammo_in_clip == 1, "the magazine dropped, a round chambered")
	h._cooldown = 0.0
	check(h.fire(), "the chambered round fires")
	await create_timer(0.5).timeout
	check(h.parts.locked, "the slide locked back with no magazine in")
	h._cooldown = 0.0
	check(not h.fire(), "no shot")
	check(not rig.release_button(), "the reload button with no magazine: nothing")
	# a new magazine in (the rig's own insert, as at the well)
	var n := h.physical.take_fresh()
	check(h.physical.insert(n), "a new magazine in")
	h.set_magazine_out(false)
	await _frames(rig)
	check(h.parts.locked, "still locked back with the magazine in")
	check(rig.release_button() and rig.events.has("slide_release") and h.physical.mag_in, "the reload button: the slide release (the magazine stays)")
	check(not h.parts.locked and h.physical.chambered and h.ammo_in_clip == 12, "the slide home, a round up (12)")
	h._cooldown = 0.0
	check(h.fire() and h.ammo_in_clip == 11, "fires")
	# drawn again empty with no magazine: locked
	h.ammo_in_clip = 0
	h.physical.mag_in = false
	h.physical.chambered = false
	rig.detach()
	rig.attach(h)
	check(h.parts.locked, "drawn empty with no magazine: locked back")
	rig.detach()
	h.queue_free()
	rig.queue_free()
	await process_frame

func _belt_checks() -> void:
	for w in ["WEAPON_MG", "WEAPON_COMBATMG"]:
		if not WeaponData.exists(w):
			print("skip  %s's belt (not exported)" % w)
			continue
		PhysicalReload.forget_all()
		var rig := PhysicalReloadRig.new()
		rig.force_active = true
		root.add_child(rig)
		rig.test_grip = 0.0
		rig.test_pose = Transform3D(Basis(), Vector3(1, 1, 1))
		var h := HeldWeapon.new()
		h.pool = {}
		root.add_child(h)
		check(h.setup(w), "%s set up" % w)
		h.global_transform = Transform3D(Basis(), Vector3(0, 1.3, 0))
		h.ammo_reserve = 300
		rig.attach(h)
		var b = rig._belt
		check(b != null and b.rounds.size() >= 8, "%s: its belt found on Gun_Feed (%d rounds)" % [w, b.rounds.size() if b != null else 0])
		if b == null:
			rig.detach()
			h.queue_free()
			rig.queue_free()
			continue
		var full: Mesh = b.mi.mesh
		var k: int = b.rounds.size()
		await _frames(rig)
		check(b.mi.mesh == full and b.shown == -1, "a full box: the gun's own mesh, the whole belt")
		# the receiver's end is the one kept: the last round is farther from the box than the first
		var box := h.magazine_node()
		var verts: PackedVector3Array = b._arrays[Mesh.ARRAY_VERTEX]
		var bc: Variant = b._box_centre(box)
		if bc is Vector3:
			var d0 := verts[(b.rounds[0] as PackedInt32Array)[0]].distance_to(bc)
			var d1 := verts[(b.rounds[-1] as PackedInt32Array)[0]].distance_to(bc)
			check(d1 > d0, "%s: the chain runs from the box (%.3f m) to the receiver (%.3f m)" % [w, d0, d1])
		h.ammo_in_clip = 5
		await _frames(rig)
		var bm: MeshInstance3D = b._belt_mi
		var want_tris := 0
		for i in range(k - 5, k):
			want_tris += (b.rounds[i] as PackedInt32Array).size()
		want_tris += b.keep.size()
		check(b.shown == 5 and bm != null and bm.visible and bm.mesh.surface_get_array_index_len(0) == want_tris,
			"5 left: 5 rounds drawn (%d indices)" % (bm.mesh.surface_get_array_index_len(0) if bm != null and bm.mesh != null else -1))
		check(b.mi.mesh != full and b.mi.mesh.get_surface_count() == full.get_surface_count() - 1, "the gun's mesh without its belt surface")
		check(bm != null and bm.skin == b.mi.skin and bm.get_node_or_null(bm.skeleton) == b.mi.get_node(b.mi.skeleton), "the rounds on the gun's own skeleton and skin")
		h.ammo_in_clip = 0
		await _frames(rig)
		check(b.shown == 0 and (b.keep.size() > 0 or not bm.visible), "empty: no rounds drawn")
		# the box out, a new box in: the whole belt again
		h.ammo_in_clip = 20
		check(rig.release_button() and not h.physical.mag_in, "the box released")
		await _frames(rig)
		check(b.shown == 0, "no box: no belt")
		var n: int = h.physical.take_fresh()
		h.physical.insert(n)
		h.set_magazine_out(false)
		await _frames(rig)
		check(b.mi.mesh == full and b.shown == -1 and not is_instance_valid(bm), "a new box: the gun's own mesh again, the whole belt")
		# a long burst down to the belt's length
		h.ammo_in_clip = k + 2
		await _frames(rig)
		check(b.shown == -1, "%d left: the whole belt still" % (k + 2))
		rig.detach()
		check(rig._belt == null and b.mi.mesh == full, "put away: the gun's own mesh")
		# the old switch
		OS.set_environment("QC_OLD_BELT", "1")
		rig.attach(h)
		check(rig._belt == null, "QC_OLD_BELT=1: no belt handling")
		OS.set_environment("QC_OLD_BELT", "")
		rig.detach()
		h.queue_free()
		rig.queue_free()
		await process_frame
