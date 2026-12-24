extends SceneTree
## Headless checks of the optional Physical reloading mode (user-approved 2026-11-05, on by default;
## scripts/combat/physical_reload.gd + physical_reload_rig.gd):
##  * the ammo bookkeeping stays GTA V's: a reload ends at ClipSize, a fresh magazine comes out of the reserve, a dropped
##    magazine's rounds are lost unless picked up, a magazine let go of goes back to the pouch, the reserve's cap holds;
##  * the state machine: the last round locks the slide (a magazine in), a gun without a chambered round clicks, a rack
##    chambers, an empty magazine racked locks back, no magazine fires the chambered round only (and locks back);
##  * the slide grab (pull to the rear, let go / ride forward; a locked slide's short pull);
##  * the reload sounds' roles from synthetic data, and on the game's data (every covered weapon gets a clip-out, a
##    clip-in and a cock sound);
##  * with the game's data: the pistol in the scene, emptied (no automatic reload), the magazine dropped (its own model
##    falls and comes to rest), a fresh one from the pouch inserted at the well, the slide racked by the hand's pull,
##    firing again; the rack bones of each covered weapon; the mode turned off hands the gun back to the game's reload;
##  * the launch arguments (captures force it off) and the pause row (default On, Off written as --no-physical-reload).
## Run: Godot --headless --path . --script res://scripts/tests/test_physical_reload.gd

var fails := 0

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func _init() -> void:
	_run.call_deferred()

## A gun with the game's numbers only (no model): HeldWeapon's ammo fields and clip_size / reserve_max.
func _gun(clip := 12, ammo_max := 250, reserve := 100) -> HeldWeapon:
	var g := HeldWeapon.new()
	g.info = {"name": "WEAPON_TEST", "group": "GROUP_PISTOL", "clip_size": clip, "ammo_max": ammo_max}
	g.pool = {}
	g.ammo_key = "AMMO_TEST"
	g.ammo_reserve = reserve
	g.ammo_in_clip = clip
	return g

func _shoot(g: HeldWeapon, s: PhysicalReload) -> bool:
	if not s.can_fire():
		return false
	g.ammo_in_clip -= 1
	return s.after_shot()

func _run() -> void:
	_state_checks()
	_round2_state_checks()
	_slide_checks()
	_bolt_checks()
	_sound_checks()
	_args_checks()
	await _scene_checks()
	await _round2_scene_checks()
	_revolver_state_checks()
	await _revolver_scene_checks()
	await _playtest_1106_checks()
	await _mouth_real_checks()
	_flick_synthetic_checks()
	await _flick_real_checks()
	_prefs_checks()
	print("%d failure(s)" % fails)
	for i in 3:
		await process_frame
	quit(1 if fails > 0 else 0)

func _state_checks() -> void:
	PhysicalReload.forget_all()
	var g := _gun()
	var s := PhysicalReload.create(g, "WEAPON_TEST")
	check(s.mag_in and s.chambered and s.mag_rounds() == 11, "drawn full: magazine in, a round chambered, 11 in the magazine")
	var locked := false
	for i in 12:
		locked = _shoot(g, s)
	check(g.ammo_in_clip == 0 and locked and not s.chambered, "the 12th shot empties it and locks the slide back")
	check(not _shoot(g, s), "empty: no shot")
	check(s.release() == 0 and not s.mag_in and g.ammo_in_clip == 0, "the empty magazine drops (0 rounds)")
	check(s.release() == -1, "no magazine: the release does nothing")
	var n := s.take_fresh()
	check(n == 12 and g.ammo_reserve == 88, "a fresh magazine: 12 rounds out of the reserve (88 left)")
	check(s.insert(n) and g.ammo_in_clip == 12 and not s.can_fire(), "inserted: 12 in the gun, nothing chambered yet")
	var r := s.rack()
	check(bool(r["chambered"]) and not bool(r["lock"]) and s.can_fire() and g.ammo_in_clip == 12, "racked: a round chambered, the count still ClipSize")
	# a tactical reload: 4 shots, the magazine out with 7, a fresh one tops it up to ClipSize
	for i in 4:
		_shoot(g, s)
	var dropped := s.release()
	check(dropped == 7 and g.ammo_in_clip == 1 and s.chambered, "magazine out with 7 rounds, one stays chambered")
	check(_shoot(g, s) == true and g.ammo_in_clip == 0 and not s.chambered, "no magazine: the chambered round fires, the slide locks back (11-07 evening: nothing left to feed)")
	n = s.take_fresh()
	check(n == 12 and s.insert(n) and g.ammo_in_clip == 12 and not s.can_fire(), "fresh magazine in (12), needs a rack")
	s.rack()
	for i in 4:
		_shoot(g, s)
	dropped = s.release()
	n = s.take_fresh()
	check(n == 11, "with a round chambered the fresh magazine holds ClipSize - 1 (%d)" % n)
	s.insert(n)
	check(g.ammo_in_clip == 12 and s.can_fire(), "tactical reload ends at ClipSize, no rack needed")
	var reserve := g.ammo_reserve
	s.to_pouch(dropped)
	check(g.ammo_reserve == reserve + dropped, "a picked-up magazine let go of: its %d rounds back to the reserve" % dropped)
	g.ammo_reserve = 10000
	check(g.ammo_reserve == 238, "the reserve's cap is AmmoMax less the clip (238)")
	# a picked-up full magazine into a gun with a chambered round: the extra round back to the reserve
	s.release()
	g.ammo_reserve = 100
	check(s.insert(12) and g.ammo_in_clip == 12 and g.ammo_reserve == 101, "13 rounds offered: 12 in, 1 back to the reserve")
	# an empty magazine racked locks the slide
	var g2 := _gun(12, 250, 0)
	g2.ammo_in_clip = 0
	var s2 := PhysicalReload.create(g2, "WEAPON_TEST2")
	check(s2.mag_in and not s2.chambered, "drawn empty: magazine in, nothing chambered")
	check(bool(s2.rack()["lock"]), "an empty magazine racked: the slide locks back")
	s2.release()
	check(s2.take_fresh() == 0, "no reserve: no fresh magazine")
	# the state kept while the gun is away
	s2.save()
	var s3 := PhysicalReload.create(g2, "WEAPON_TEST2")
	check(not s3.mag_in and not s3.chambered, "put away without a magazine: drawn again without one")
	g2.ammo_in_clip = 12   # (a refill while away: the count wins)
	var s4 := PhysicalReload.create(g2, "WEAPON_TEST2")
	check(s4.mag_in and s4.chambered, "a refilled gun is drawn loaded")
	for x in [g, g2]:
		x.free()

func _slide_checks() -> void:
	var sg := PhysicalReload.SlideGrab.new(0.06, false)
	check(sg.update(0.03) == "" and absf(sg.k - 0.5) < 1e-4, "half way back: no event, the slide at half travel")
	check(sg.update(0.055) == "back", "at the rear: 'back'")
	check(sg.update(0.04) == "" and sg.update(0.01) == "forward" and sg.done, "ridden forward: 'forward'")
	sg = PhysicalReload.SlideGrab.new(0.06, false)
	sg.update(0.02)
	check(sg.release() == "" and sg.k == 0.0, "let go before the rear: back home, nothing chambered")
	sg = PhysicalReload.SlideGrab.new(0.06, false)
	sg.update(0.06)
	check(sg.release() == "forward", "pulled back and let go: 'forward' (slingshot)")
	sg = PhysicalReload.SlideGrab.new(0.06, true)
	check(sg.k == 1.0 and sg.update(0.004) == "" and sg.update(0.01) == "back" and sg.release() == "forward", "a locked slide: a short pull and let go sends it home")
	sg = PhysicalReload.SlideGrab.new(0.06, true)
	check(sg.release() == "" and sg.k == 1.0, "a locked slide let go without a pull stays locked")

func _sound_checks() -> void:
	# synthetic: two rustles (EnvelopeSound over a LoopingSound), a sound played twice (the hand on the weapon), the
	# magazine leaving at 0.3 s and seated at 1.4 s, the charging handle back at 1.6 s and home at 1.9 s
	var sounds := {
		"r1": {"type": "EnvelopeSound", "children": ["loop"]}, "loop": {"type": "LoopingSound", "children": []},
		"hand": {"type": "MultitrackSound", "children": []}, "out": {"type": "MultitrackSound", "children": []},
		"in": {"type": "MultitrackSound", "children": []}, "back": {"type": "MultitrackSound", "children": []},
		"fwd": {"type": "MultitrackSound", "children": []}}
	var rec := {"duration": 2.0, "events": [[0.0, "hand"], [0.05, "r1"], [0.16, "out"], [0.6, "in"], [0.8, "back"], [0.95, "fwd"], [0.99, "hand"]]}
	var mag: Array = []
	var ck: Array = []
	for f in 61:
		var t := f / 30.0
		var away := 0.3 if (t > 0.3 and t < 1.4) else 0.0
		if t > 1.1 and t < 1.4:
			away = 0.1
		mag.append_array([0.0, -away, 0.0])
		var c := 0.08 if (t > 1.55 and t < 1.92) else 0.0
		ck.append_array([-c, 0.05, 0.0])
	var parts := {"reload": {"fps": 30.0, "duration": 2.0, "bones": {"WAPClip": {"pos": mag}, "Gun_Cock1": {"pos": ck}}}}
	var ro := PhysicalReload.sound_roles(rec, parts, sounds)
	check(ro["clip_out"] == "out" and ro["clip_in"] == "in" and ro["cock_back"] == "back" and ro["cock_fwd"] == "fwd",
		"roles from the clip's timing (handling sounds left out): %s" % str(ro))
	rec["empty"] = [[0.0, "lock"], [0.16, "out"], [0.6, "in"], [0.95, "release"]]
	sounds["lock"] = {"type": "SimpleSound"}
	sounds["release"] = {"type": "MultitrackSound", "children": []}
	ro = PhysicalReload.sound_roles(rec, parts, sounds)
	check(ro["cock_back"] == "lock" and ro["cock_fwd"] == "release", "a pistol's slide: the sounds only the empty reload plays")
	if not WeaponData.exists("WEAPON_PISTOL") or WeaponAudio.reload_record("WEAPON_PISTOL").is_empty():
		print("skip  game reload sounds (gamedata/weapons not exported)")
		return
	for w in WeaponData.firearms():
		var info := WeaponData.get_info(str(w))
		if PhysicalReload.kind_of(info) != "mag":   # (pumps and the bolt: the round 2 checks)
			continue
		var r := PhysicalReload.sound_roles(WeaponAudio.reload_record(str(w)), info.get("parts", {}), WeaponAudio.sounds())
		var ok: bool = r["clip_out"] != "" and r["clip_in"] != "" and r["cock_back"] != "" and r["clip_out"] != r["clip_in"] \
			and r["cock_back"] != r["clip_in"] and r["cock_back"] != r["clip_out"]
		if str(info.get("group", "")) == "GROUP_PISTOL":
			ok = ok and r["cock_fwd"] != ""
		check(ok, "%s: clip out / in / cock sounds from its reload clip" % w)

func _args_checks() -> void:
	PhysicalReload.init_from_args(PackedStringArray([]), "")
	check(PhysicalReload.enabled, "default: on")
	PhysicalReload.init_from_args(PackedStringArray(["--no-physical-reload"]), "")
	check(not PhysicalReload.enabled, "--no-physical-reload: off")
	PhysicalReload.init_from_args(PackedStringArray([]), "combat_bar")
	check(not PhysicalReload.enabled, "a capture (fidelity critics): off")
	PhysicalReload.init_from_args(PackedStringArray(["--physical-reload"]), "combat_bar")
	check(PhysicalReload.enabled, "a capture asking for it (--physical-reload): on")
	PhysicalReload.set_enabled(true)

## The left hand's grip pose that puts the hand's magazine on the seated one (the rig's hold, inverted).
func _seat_pose(rig: PhysicalReloadRig, h: HeldWeapon) -> Transform3D:
	return rig.pose_for(h.magazine_node().global_transform)

func _frames(h: HeldWeapon, rig: PhysicalReloadRig, n := 2) -> void:
	for i in n:
		rig.update(1.0 / 72.0)
		await process_frame

func _scene_checks() -> void:
	if not WeaponData.exists("WEAPON_PISTOL"):
		print("skip  scene checks (gamedata/weapons not exported)")
		return
	PhysicalReload.forget_all()
	PhysicalReload.set_enabled(true)
	for w in WeaponData.firearms():
		var info := WeaponData.get_info(str(w))
		var g := str(info.get("group", ""))
		if g in ["GROUP_HEAVY"]:   # (round 2 covers the shotguns, the MGs and the snipers)
			check(not PhysicalReload.applies(info), "%s (%s): the game's reload" % [w, g])
	var floor := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(20, 1, 20)
	cs.shape = box
	floor.add_child(cs)
	root.add_child(floor)
	floor.position = Vector3(0, -0.5, 0)
	var rig := PhysicalReloadRig.new()
	rig.force_active = true
	root.add_child(rig)
	var h := HeldWeapon.new()
	h.pool = {}
	root.add_child(h)
	check(h.setup("WEAPON_PISTOL"), "pistol set up")
	h.global_transform = Transform3D(Basis(), Vector3(0, 1.3, 0))
	rig.attach(h)
	check(rig.active() and h.physical != null, "physical reloading on the pistol")
	check(h.parts != null and h.parts.skel.get_bone_name(h.parts.handle_bone) == "Gun_Cock1" and absf(h.parts.handle_travel - 0.062) < 0.01,
		"the slide: Gun_Cock1, %.3f m of travel" % (h.parts.handle_travel if h.parts else 0.0))
	await _frames(h, rig)
	h.ammo_reserve = 200   # (under the cap: PlayerWeapons draws a gun with the clip out of the pool)
	var reserve0 := h.ammo_reserve
	for i in 12:
		h._cooldown = 0.0
		h.fire()
		await process_frame
	await create_timer(0.5).timeout
	check(h.ammo_in_clip == 0 and not h.reloading and h.ammo_reserve == reserve0, "emptied: no automatic reload, the reserve untouched")
	check(h.parts.locked, "the slide locked back")
	h._cooldown = 0.0
	check(not h.fire(), "empty trigger: no shot")
	h.start_reload()
	check(not h.reloading, "the button reload does nothing while physical")
	# the magazine release
	check(rig.release_button() and rig.drops() == 1 and not h.magazine_node().visible, "magazine released: it falls (its own model), the well empty")
	await create_timer(1.5).timeout
	var dn: Node3D = rig._drops[0]["node"]
	check(bool(rig._drops[0]["rest"]) and absf(dn.global_position.y - PhysicalReloadRig.DROP_REST_Y) < 0.01,
		"the magazine came to rest on its side on the ground (y %.3f, floor %.3f)" % [dn.global_position.y, float(rig._drops[0]["floor"])])
	# a fresh magazine from the pouch
	rig.test_pouch = Vector3(0.0, 1.0, -0.2)
	rig.test_pose = Transform3D(Basis(), Vector3(0.05, 1.0, -0.2))
	rig.test_grip = 0.0
	await _frames(h, rig)
	rig.test_grip = 1.0
	await _frames(h, rig)
	check(rig.hand == PhysicalReloadRig.Hand.MAG and rig.hand_rounds == 12 and h.ammo_reserve == reserve0 - 12, "pouch: a magazine of 12 in the left hand, out of the reserve")
	check(PhysicalReloadRig.left_busy_now, "the left hand busy (no sprint, no support grip)")
	# let go away from the gun: back in the pouch
	rig.test_grip = 0.0
	await _frames(h, rig)
	check(rig.hand == PhysicalReloadRig.Hand.FREE and h.ammo_reserve == reserve0, "let go: back in the pouch, the reserve whole again")
	rig.test_grip = 1.0
	await _frames(h, rig)
	rig.test_pose = _seat_pose(rig, h)
	await _frames(h, rig, 12)
	check(rig.hand == PhysicalReloadRig.Hand.FREE and h.physical.mag_in and h.ammo_in_clip == 12 and h.magazine_node().visible, "inserted at the well: 12 in, the magazine shown")
	h._cooldown = 0.0
	check(not h.fire(), "not racked: no shot")
	# rack: the hand on the slide, pulled back and let go
	rig.test_grip = 0.0
	await _frames(h, rig)
	var hw := h.parts.handle_world()
	var back := h.parts.rack_dir_world()
	rig.test_pose = Transform3D(Basis(), hw)
	rig.test_grip = 1.0
	await _frames(h, rig)
	check(rig.hand == PhysicalReloadRig.Hand.SLIDE, "the left hand holds the slide")
	rig.test_pose = Transform3D(Basis(), hw + back * 0.02)
	await _frames(h, rig)
	rig.test_grip = 0.0
	await _frames(h, rig)
	check(rig.events.has("back") and rig.events.has("forward") and not h.parts.locked and h.physical.chambered, "a locked slide pulled 2 cm and let go: home, a round chambered")
	h._cooldown = 0.0
	check(h.fire() and h.ammo_in_clip == 11, "fires again (11 left)")
	# an unlocked slide must go all the way back
	rig.events.clear()
	await _frames(h, rig, 30)
	hw = h.parts.handle_world()
	rig.test_pose = Transform3D(Basis(), hw)
	rig.test_grip = 1.0
	await _frames(h, rig)
	rig.test_pose = Transform3D(Basis(), hw + back * 0.03)
	await _frames(h, rig)
	var mid := h.parts.travel("Gun_Cock1")
	check(mid > 0.02 and mid < 0.045, "the slide follows the hand (%.3f m back)" % mid)
	rig.test_pose = Transform3D(Basis(), hw + back * 0.07)
	await _frames(h, rig)
	rig.test_grip = 0.0
	await _frames(h, rig)
	check(rig.events.has("back") and rig.events.has("forward") and rig.events.has("eject_live") and h.ammo_in_clip == 10 and h.physical.chambered,
		"racked with a round chambered: that round thrown out (10 left), the next one up")
	# the drop pool's cap
	for i in 8:
		rig.release_button()
		h.physical.insert(0)
		h.set_magazine_out(false)
	check(rig.drops() <= PhysicalReloadRig.DROP_MAX, "dropped magazines capped at %d (%d)" % [PhysicalReloadRig.DROP_MAX, rig.drops()])
	# the mode off: the game's reload again
	h.ammo_in_clip = 3
	PhysicalReload.set_enabled(false)
	await _frames(h, rig)
	check(not rig.active() and h.physical == null and h.magazine_node().visible, "mode off: the gun back to the game's reload")
	h.start_reload()
	check(h.reloading, "the button reload works again")
	PhysicalReload.set_enabled(true)
	await create_timer(2.0).timeout
	await _frames(h, rig)
	# the rifles' and SMGs' actions
	for w in ["WEAPON_SMG", "WEAPON_MICROSMG", "WEAPON_ASSAULTSMG", "WEAPON_ASSAULTRIFLE", "WEAPON_CARBINERIFLE", "WEAPON_ADVANCEDRIFLE",
			"WEAPON_COMBATPISTOL", "WEAPON_APPISTOL", "WEAPON_PISTOL50"]:
		if not WeaponData.exists(w):
			continue
		var x := HeldWeapon.new()
		x.pool = {}
		root.add_child(x)
		if not x.setup(w) or x.parts == null:
			check(false, "%s set up with its parts" % w)
			continue
		var names: Array = []
		for bi in x.parts.rack_bones:
			names.append(x.parts.skel.get_bone_name(bi))
		check(PhysicalReload.applies(x.info) and x.parts.handle_bone >= 0 and x.parts.handle_travel > 0.02,
			"%s: handle %s, %.3f m, rack bones %s" % [w, x.parts.skel.get_bone_name(x.parts.handle_bone) if x.parts.handle_bone >= 0 else "-", x.parts.handle_travel, names])
		x.queue_free()
	rig.detach()
	h.queue_free()

func _round2_state_checks() -> void:
	PhysicalReload.forget_all()
	# a pump: the shot leaves its case in, the fore-end throws it out and brings the next shell up
	var g := _gun(8, 250, 50)
	g.info["group"] = "GROUP_SHOTGUN"
	var s := PhysicalReload.create(g, "WEAPON_TPUMP", "pump")
	check(s.manual_action() and s.mag_in and s.chambered, "pump drawn full: a shell chambered, the tube in")
	_shoot(g, s)
	check(g.ammo_in_clip == 7 and s.spent and not s.can_fire(), "pump: after the shot the case stays in, no second shot")
	var r := s.cycle()
	check(r["ejected"] == "spent" and r["chambered"] and s.can_fire() and g.ammo_in_clip == 7, "pumped: the case out, the next shell up (7 in)")
	check(s.release() == -1, "a tube has no magazine to drop")
	check(s.take_shell() == 1 and s.load_shell() and g.ammo_in_clip == 8 and g.ammo_reserve == 49, "one shell from the pouch into the tube (8, reserve 49)")
	check(s.take_shell() == 0, "the tube full: no more shells")
	r = s.cycle()
	check(r["ejected"] == "live" and g.ammo_in_clip == 7 and s.chambered, "pumped with a live shell in: it flies out (lost), the next one up")
	for i in 7:
		_shoot(g, s)
		s.cycle()
	check(g.ammo_in_clip == 0 and not s.chambered and not s.can_fire(), "pumped dry: nothing left")
	# a bolt: the same cycle, with a magazine
	var gb := _gun(10, 250, 50)
	var b := PhysicalReload.create(gb, "WEAPON_TBOLT", "bolt")
	_shoot(gb, b)
	check(b.spent and not b.can_fire(), "bolt: the case stays in until the bolt is worked")
	b.bolt_open = true
	b.cycle()
	check(not b.can_fire(), "bolt open: no shot")
	b.bolt_open = false
	check(b.can_fire() and gb.ammo_in_clip == 9, "bolt closed: ready (9 in)")
	check(b.release() == 8, "the bolt rifle's magazine drops with 8 (one stays chambered)")
	# a machine gun: a new box needs the cover opened and closed
	var gm := _gun(54, 500, 200)
	var m := PhysicalReload.create(gm, "WEAPON_TMG", "mag", true)
	m.release()
	check(m.insert(m.take_fresh()) and not m.belt_ready and not m.can_fire(), "MG: a new box, the belt not laid: no shot")
	m.cover_open = true
	m.cover_cycled()
	check(not m.can_fire(), "the cover up: no shot")
	m.cover_open = false
	check(m.belt_ready and m.can_fire() and gm.ammo_in_clip == 54, "the cover shut: the belt laid, ready (54)")
	# a pistol racked with a round up throws it out (round 2)
	var gp := _gun()
	var p := PhysicalReload.create(gp, "WEAPON_TPISTOL")
	r = p.cycle()
	check(r["ejected"] == "live" and gp.ammo_in_clip == 11 and p.chambered, "pistol racked loaded: the round out (11), the next up")
	for x in [g, gb, gm, gp]:
		x.free()

func _bolt_checks() -> void:
	var times := [0.2, 0.4, 0.6, 0.8, 1.0]
	var bg := PhysicalReload.BoltGrab.new(times, 0.08)
	bg.rebase(0.0, 0.0)
	check(bg.update(0.015, 0.0) == "" and absf(bg.clip_time() - 0.3) < 1e-4, "bolt half up: the clip half way through its lift")
	check(bg.update(0.03, 0.0) == "open" and bg.is_open(), "bolt up: 'open'")
	check(bg.update(0.03, 0.08) == "back", "bolt drawn back: 'back'")
	# let go back there, take it again elsewhere: it does not jump
	var pg := bg.progress
	bg.rebase(0.5, 0.2)
	bg.update(0.5, 0.2)
	check(absf(bg.progress - pg) < 0.02, "a new hold keeps the bolt where it was (%.2f / %.2f)" % [bg.progress, pg])
	check(bg.update(0.5, 0.12) == "forward", "bolt pushed home: 'forward'")
	check(bg.update(0.47, 0.12) == "closed" and bg.done and not bg.is_open() and bg.clip_time() == 1.0, "bolt pressed down: 'closed'")
	if WeaponData.exists("WEAPON_SNIPERRIFLE"):
		var t := PhysicalReload.bolt_times((WeaponData.get_info("WEAPON_SNIPERRIFLE").get("parts", {}) as Dictionary).get("fire", {}))
		check(t.size() == 5 and t[0] < t[1] and t[1] <= t[2] and t[2] < t[3] and t[3] <= t[4], "the sniper rifle's fire clip strokes: %s" % str(t))

func _round2_scene_checks() -> void:
	if not WeaponData.exists("WEAPON_PUMPSHOTGUN"):
		print("skip  round 2 scene checks (gamedata/weapons not exported)")
		return
	PhysicalReload.forget_all()
	PhysicalReload.set_enabled(true)
	var kinds := {}
	for w in WeaponData.firearms():
		var info := WeaponData.get_info(str(w))
		kinds[str(w)] = PhysicalReload.kind_of(info) + ("+cover" if PhysicalReload.has_cover(info) else "")
	print("     kinds: %s" % str(kinds))
	check(kinds.get("WEAPON_PUMPSHOTGUN") == "pump" and kinds.get("WEAPON_SAWNOFFSHOTGUN") == "pump" and kinds.get("WEAPON_BULLPUPSHOTGUN") == "pump"
		and kinds.get("WEAPON_ASSAULTSHOTGUN") == "mag" and kinds.get("WEAPON_SNIPERRIFLE") == "bolt" and kinds.get("WEAPON_HEAVYSNIPER") == "mag"
		and kinds.get("WEAPON_MG") == "mag+cover" and kinds.get("WEAPON_COMBATMG") == "mag+cover" and kinds.get("WEAPON_MINIGUN", "") == "",
		"kinds: pumps, the assault shotgun's drum, the bolt rifle, the heavy sniper's box, the MGs' box and cover; not the minigun")
	for w in ["WEAPON_PUMPSHOTGUN", "WEAPON_SAWNOFFSHOTGUN", "WEAPON_BULLPUPSHOTGUN", "WEAPON_ASSAULTSHOTGUN", "WEAPON_SNIPERRIFLE",
			"WEAPON_HEAVYSNIPER", "WEAPON_MG", "WEAPON_COMBATMG"]:
		var info := WeaponData.get_info(w)
		var rec := WeaponAudio.reload_record(w)
		if rec.is_empty():
			continue
		var ro := PhysicalReload.sound_roles(rec, info.get("parts", {}), WeaponAudio.sounds())
		var k := PhysicalReload.kind_of(info)
		var ok: bool = ro["cock_back"] != "" or ro["bolt_open"] != ""
		if k == "pump":
			ok = ok and ro["shell_in"] != "" and ro["shell_in"] != ro["cock_back"]
		else:
			ok = ok and ro["clip_out"] != "" and ro["clip_in"] != ""
		if k == "bolt":
			ok = ok and ro["bolt_open"] != "" and ro["bolt_close"] != ""
		if PhysicalReload.has_cover(info):
			ok = ok and ro["cover_open"] != "" and ro["cover_close"] != "" and ro["cover_open"] != ro["cover_close"]
		var named := []
		for key in ro:
			if ro[key] != "":
				named.append(key)
		check(ok, "%s (%s): its reload clip's sounds by role %s" % [w, k, named])
	var floor := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(20, 1, 20)
	cs.shape = box
	floor.add_child(cs)
	root.add_child(floor)
	floor.position = Vector3(0, -0.5, 0)
	var rig := PhysicalReloadRig.new()
	rig.force_active = true
	root.add_child(rig)
	rig.test_pouch = Vector3(0.0, 1.0, -0.2)
	# --- the pump shotgun
	var h := HeldWeapon.new()
	h.pool = {}
	root.add_child(h)
	check(h.setup("WEAPON_PUMPSHOTGUN"), "pump shotgun set up")
	h.global_transform = Transform3D(Basis(), Vector3(0, 1.3, 0))
	h.ammo_reserve = 100
	rig.attach(h)
	check(rig.active() and h.physical.kind == "pump" and h.parts.skel.get_bone_name(h.parts.handle_bone) == "Gun_Cock1" and absf(h.parts.handle_travel - 0.069) < 0.01,
		"the fore-end: Gun_Cock1, %.3f m" % h.parts.handle_travel)
	rig.test_grip = 0.0
	rig.test_pose = Transform3D(Basis(), Vector3(1, 1, 1))
	await _frames(h, rig)
	h._cooldown = 0.0
	check(h.fire() and h.ammo_in_clip == 7, "pump: a shot (7 left)")
	for i in 30:
		await process_frame
	check(h.parts.travel("Gun_Cock1") < 0.005, "the shot does not pump the fore-end by itself")
	h._cooldown = 0.0
	check(not h.fire(), "no second shot before the pump")
	var hw := h.parts.handle_world()
	var back := h.parts.rack_dir_world()
	rig.test_pose = Transform3D(Basis(), hw)
	rig.test_grip = 1.0
	await _frames(h, rig)
	rig.test_pose = Transform3D(Basis(), hw + back * 0.068)
	await _frames(h, rig)
	check(h.parts.travel("Gun_Cock1") > 0.05 and rig.events.has("eject_spent"), "the fore-end back with the hand (%.3f m): the case out" % h.parts.travel("Gun_Cock1"))
	rig.test_pose = Transform3D(Basis(), hw)
	await _frames(h, rig)
	rig.test_grip = 0.0
	await _frames(h, rig)
	h._cooldown = 0.0
	check(rig.events.has("forward") and h.physical.chambered and h.fire() and h.ammo_in_clip == 6, "pumped forward: fires again (6 left)")
	# a shell into the port
	rig.events.clear()
	rig.test_pose = Transform3D(Basis(), Vector3(0.05, 1.0, -0.2))
	await _frames(h, rig)
	rig.test_grip = 1.0
	await _frames(h, rig)
	check(rig.hand == PhysicalReloadRig.Hand.SHELL and h.ammo_reserve == 99, "pouch: a shell in the left hand (reserve 99)")
	var sh := rig.hand_mag
	var shl := 0.0
	if sh != null:
		var bb := AABB()
		var first := true
		for mi in sh.find_children("*", "MeshInstance3D", true, false):
			var a := (mi as MeshInstance3D).global_transform * (mi as MeshInstance3D).get_aabb()
			bb = a if first else bb.merge(a)
			first = false
		shl = bb.get_longest_axis_size()
	check(shl > 0.03 and shl < 0.1, "the shell: the game's case model at %.3f m" % shl)
	var port: Vector3 = rig._port_world()
	rig.test_pose = Transform3D(Basis(), port + Vector3(0, 0, PhysicalReloadRig.SHELL_LEN_M * 0.5))
	await _frames(h, rig, 12)
	check(rig.events.has("load") and h.ammo_in_clip == 7 and rig.hand == PhysicalReloadRig.Hand.FREE, "the shell pushed into the port: 7 in")
	rig.test_grip = 0.0
	await _frames(h, rig)
	rig.detach()
	h.queue_free()
	# --- the sniper rifle's bolt
	rig.events.clear()
	h = HeldWeapon.new()
	h.pool = {}
	root.add_child(h)
	check(h.setup("WEAPON_SNIPERRIFLE"), "sniper rifle set up")
	h.global_transform = Transform3D(Basis(), Vector3(0, 1.3, 0))
	rig.attach(h)
	check(rig.active() and h.physical.kind == "bolt", "the sniper rifle: a bolt")
	await _frames(h, rig)
	h._cooldown = 0.0
	check(h.fire(), "sniper: a shot")
	h._cooldown = 0.0
	check(not h.fire(), "no second shot before the bolt")
	hw = h.parts.handle_world()
	back = h.parts.rack_dir_world()
	var up := h.model.global_basis.y.normalized()
	var a0 := h.parts.angle("Gun_Cock1")
	rig.test_pose = Transform3D(Basis(), hw)
	rig.test_grip = 1.0
	await _frames(h, rig)
	check(rig.hand == PhysicalReloadRig.Hand.BOLT, "the left hand on the bolt handle")
	rig.test_pose = Transform3D(Basis(), hw + up * 0.035)
	await _frames(h, rig)
	var a1 := h.parts.angle("Gun_Cock1")
	check(rig.events.has("bolt_open") and a1 > a0 + 30.0, "lifted: the handle up (%.0f -> %.0f deg)" % [a0, a1])
	h._cooldown = 0.0
	check(not h.fire(), "bolt open: no shot")
	rig.test_pose = Transform3D(Basis(), hw + up * 0.035 + back * 0.09)
	await _frames(h, rig)
	check(rig.events.has("eject_spent") and h.parts.travel("Gun_Cock2") > 0.06, "drawn back: the bolt back %.3f m, the case out" % h.parts.travel("Gun_Cock2"))
	rig.test_pose = Transform3D(Basis(), hw + up * 0.035)
	await _frames(h, rig)
	rig.test_pose = Transform3D(Basis(), hw)
	await _frames(h, rig)
	check(rig.events.has("bolt_closed") and not h.physical.bolt_open and h.physical.chambered, "pushed home and down: closed, a round up")
	rig.test_grip = 0.0
	await _frames(h, rig)
	h._cooldown = 0.0
	check(h.fire() and h.ammo_in_clip == 8, "fires again (8 left)")
	rig.detach()
	h.queue_free()
	# --- the machine gun's box and feed cover
	rig.events.clear()
	h = HeldWeapon.new()
	h.pool = {}
	root.add_child(h)
	check(h.setup("WEAPON_MG"), "MG set up")
	h.global_transform = Transform3D(Basis(), Vector3(0, 1.3, 0))
	h.ammo_reserve = 200
	rig.attach(h)
	check(rig.active() and h.physical.cover and h.parts.cover_bone >= 0, "the MG: a box and a feed cover (%s)" % (h.parts.skel.get_bone_name(h.parts.cover_bone) if h.parts.cover_bone >= 0 else "-"))
	await _frames(h, rig)
	check(rig.release_button(), "the box released")
	rig.test_pose = Transform3D(Basis(), Vector3(0.05, 1.0, -0.2))
	rig.test_grip = 0.0
	await _frames(h, rig)
	rig.test_grip = 1.0
	await _frames(h, rig)
	rig.test_pose = _seat_pose(rig, h)
	await _frames(h, rig, 12)
	h._cooldown = 0.0
	check(rig.events.has("insert") and not h.physical.belt_ready and not h.fire(), "a new box in: the belt not laid, no shot")
	rig.test_grip = 0.0
	await _frames(h, rig)
	var cw := h.parts.bone_world("Breach")
	var gup := h.global_basis.y.normalized()
	rig.test_pose = Transform3D(Basis(), cw)
	rig.test_grip = 1.0
	await _frames(h, rig)
	rig.test_pose = Transform3D(Basis(), cw + gup * 0.11)
	await _frames(h, rig)
	check(rig.events.has("cover_open") and h.parts.angle("Breach") > 45.0, "the cover lifted open (%.0f deg)" % h.parts.angle("Breach"))
	rig.test_pose = Transform3D(Basis(), cw)
	await _frames(h, rig)
	rig.test_grip = 0.0
	await _frames(h, rig)
	h._cooldown = 0.0
	check(rig.events.has("cover_closed") and h.physical.belt_ready and h.fire(), "the cover shut: the belt laid, it fires")
	# the dropped box's landing sound
	await create_timer(1.5).timeout
	check(rig.events.has("land") and str(rig._drops[-1].get("snd", "")) != "" if not rig._drops.is_empty() else false,
		"the dropped box landed with the weapon's own RattleLandSound")
	rig.detach()
	h.queue_free()
	rig.queue_free()
	floor.queue_free()

func _revolver_state_checks() -> void:
	PhysicalReload.forget_all()
	var g := _gun(6, 250, 50)
	var s := PhysicalReload.create(g, "WEAPON_TREV", "revolver")
	check(s.can_fire() and s.mag_in, "revolver drawn loaded")
	for i in 6:
		_shoot(g, s)
	check(g.ammo_in_clip == 0 and s.spent_count == 6 and not s.can_fire(), "six shots: six cases in the cylinder, no shot")
	check(s.dump().is_empty(), "crane shut: nothing falls out")
	check(s.take_fresh() == 0, "a full cylinder of cases: no speed-loader yet")
	s.crane_open = true
	var d := s.dump()
	check(int(d.get("spent", -1)) == 6 and int(d.get("live", -1)) == 0 and s.cylinder_empty(), "crane out, muzzle up: the six cases out")
	var n := s.take_fresh()
	check(n == 6 and g.ammo_reserve == 44, "a speed-loader of 6 out of the reserve (44 left)")
	check(s.insert(n) and g.ammo_in_clip == 6 and not s.can_fire(), "loaded with the crane out: 6 in, no shot yet")
	s.crane_open = false
	check(s.can_fire(), "crane shut: ready")
	_shoot(g, s)
	_shoot(g, s)
	s.crane_open = true
	d = s.dump()
	check(int(d["spent"]) == 2 and int(d["live"]) == 4 and g.ammo_in_clip == 0 and g.ammo_reserve == 44, "emptied with 4 live: they fall out too (lost)")
	g.free()

func _revolver_scene_checks() -> void:
	if not WeaponData.exists("WEAPON_REVOLVER"):
		print("skip  revolver (no weapons delta: build/questcity_weapons_revolver.pck, QC_WEAPON_DELTAS)")
		return
	var info := WeaponData.get_info("WEAPON_REVOLVER")
	check("WEAPON_REVOLVER" in WeaponData.firearms() and str(info.get("glb", "")) != "", "the delta's revolver is in the weapon data and the arsenal")
	check(AmmuNation.price("WEAPON_REVOLVER") == 3450 and AmmuNation.ammo_price("WEAPON_REVOLVER") == 10,
		"Ammu-Nation: the DLC shop item's price $%d, ammo $%d" % [AmmuNation.price("WEAPON_REVOLVER"), AmmuNation.ammo_price("WEAPON_REVOLVER")])
	check(PhysicalReload.kind_of(info) == "revolver", "the revolver's kind: %s" % PhysicalReload.kind_of(info))
	check(WeaponData.display_name("WEAPON_REVOLVER") != "", "its name from its own pack's text: '%s'" % WeaponData.display_name("WEAPON_REVOLVER"))
	var rec := WeaponAudio.reload_record("WEAPON_REVOLVER")
	check(not rec.is_empty() and str(WeaponAudio.item_sound(info, "fire")) != "", "the delta's audio: the revolver's fire sound and reload events")
	if not rec.is_empty():
		var ro := PhysicalReload.sound_roles(rec, info.get("parts", {}), WeaponAudio.sounds())
		check(ro["crane_open"] != "" and ro["crane_close"] != "" and ro["clip_out"] != "" and ro["clip_in"] != "",
			"the revolver's reload sounds by role: %s" % str(ro))
	PhysicalReload.forget_all()
	var rig := PhysicalReloadRig.new()
	rig.force_active = true
	root.add_child(rig)
	rig.test_pouch = Vector3(0.0, 1.0, -0.2)
	rig.test_grip = 0.0
	rig.test_pose = Transform3D(Basis(), Vector3(1, 1, 1))
	var h := HeldWeapon.new()
	h.pool = {}
	root.add_child(h)
	check(h.setup("WEAPON_REVOLVER") and h.parts != null and h.parts.crane_bone >= 0, "revolver set up, its crane (gun_crane) found")
	h.global_transform = Transform3D(Basis(), Vector3(0, 1.3, 0))
	h.ammo_reserve = 100
	rig.attach(h)
	check(rig.active() and h.physical.kind == "revolver", "physical reloading on the revolver")
	await _frames(h, rig)
	for i in 6:
		h._cooldown = 0.0
		h.fire()
		await process_frame
	h._cooldown = 0.0
	check(h.ammo_in_clip == 0 and h.physical.spent_count == 6 and not h.fire() and not h.reloading, "six shots, no automatic reload")
	check(rig.release_button() and h.physical.crane_open, "the reload button swings the cylinder out")
	await _frames(h, rig, 20)
	check(h.parts.angle("gun_crane") > 90.0, "the crane out (%.0f deg)" % h.parts.angle("gun_crane"))
	check(h.magazine_node().visible, "muzzle level: the cases stay in")
	h.global_transform = Transform3D(Basis(Vector3.RIGHT, PI * 0.5), Vector3(0, 1.3, 0))   # (barrel -Z turned up)
	await _frames(h, rig)
	check(rig.events.has("dump") and rig.events.count("eject_spent") == 6 and not h.magazine_node().visible, "muzzle up: the six cases fall out")
	h.global_transform = Transform3D(Basis(), Vector3(0, 1.3, 0))
	await _frames(h, rig)
	rig.test_pose = Transform3D(Basis(), Vector3(0.05, 1.0, -0.2))
	await _frames(h, rig)
	rig.test_grip = 1.0
	await _frames(h, rig)
	check(rig.hand == PhysicalReloadRig.Hand.MAG and rig.hand_rounds == 6 and h.ammo_reserve == 94, "pouch: the speed-loader (the game's rounds model) in the left hand")
	rig.test_pose = _seat_pose(rig, h)
	await _frames(h, rig, 12)
	check(rig.events.has("insert") and h.ammo_in_clip == 6 and h.magazine_node().visible, "the speed-loader into the cylinder: 6 in")
	h._cooldown = 0.0
	check(not h.fire(), "crane out: no shot")
	rig.test_grip = 0.0
	await _frames(h, rig)
	rig.release_button()
	await _frames(h, rig, 20)
	h._cooldown = 0.0
	check(not h.physical.crane_open and h.parts.angle("gun_crane") < 5.0 and h.fire() and h.ammo_in_clip == 5, "crane shut: fires again (5 left)")
	rig.detach()
	h.queue_free()
	rig.queue_free()

class FakePlayer extends Node3D:
	var head: Node3D
	var left_hand: Node3D
	var body = null

class FakeWeapons extends Node:
	var player: Node3D

## The 11-06 playtest fixes: the body-wide grab zone (+ its pulse and the ghost), the looser capture with the ease
## onto the seat (QC_OLD_SEAT=1 the round-1 tolerance), the new hold's inverse, the revolver's borrowed hold.
func _playtest_1106_checks() -> void:
	var rig := PhysicalReloadRig.new()
	var fw := FakeWeapons.new()
	var fp := FakePlayer.new()
	fp.head = Node3D.new()
	fp.add_child(fp.head)
	root.add_child(fw)
	root.add_child(fp)
	fp.head.position = Vector3(0, 1.65, 0)
	fw.player = fp
	rig.weapons = fw
	root.add_child(rig)
	await process_frame
	var cases := {"the belt at the front": [Vector3(0.1, 0.95, -0.2), true], "the left hip": [Vector3(-0.3, 1.0, 0.0), true],
		"the chest": [Vector3(0.0, 1.35, -0.15), true], "behind the hip": [Vector3(0.05, 0.95, 0.25), true],
		"the face": [Vector3(0.0, 1.6, -0.3), false], "an arm's length ahead": [Vector3(0.0, 1.2, -0.6), false],
		"the knees": [Vector3(0.0, 0.4, -0.1), false]}
	for k in cases:
		check(rig.in_grab_zone(cases[k][0]) == bool(cases[k][1]), "grab zone: %s %s" % [k, "in" if cases[k][1] else "out"])
	OS.set_environment("QC_OLD_POUCH", "1")
	check(not rig.in_grab_zone(Vector3(-0.3, 1.0, 0.0)), "QC_OLD_POUCH=1: the hip is outside (round 1's chest point only)")
	OS.set_environment("QC_OLD_POUCH", "")
	rig.queue_free()
	fp.queue_free()
	fw.queue_free()
	# the hold inverted puts the magazine where asked
	var b := PhysicalReloadRig.hold_basis(Transform3D(Basis(Vector3.UP, 0.7), Vector3.ZERO))
	check(absf(b.determinant() - 1.0) < 1e-3, "the hold is a proper turn")
	if not WeaponData.exists("WEAPON_PISTOL"):
		return
	if WeaponData.exists("WEAPON_REVOLVER"):
		check(WeaponGrip.fp_fallback(WeaponData.get_info("WEAPON_REVOLVER")) == "WEAPON_PISTOL50"
			and not WeaponGrip.fp_gun_entry(WeaponData.get_info("WEAPON_REVOLVER")).is_empty(),
			"the revolver borrows the pistol .50's first-person hold (the same Gun_GripR)")
	check(WeaponGrip.fp_gun_entry(WeaponData.get_info("WEAPON_PISTOL50")) == (PedCombat.doc().get("fp_guns", {}) as Dictionary).get("WEAPON_PISTOL50", {}),
		"the pistol .50 keeps its own hold")
	# a loose insertion: 8 cm off the seat and turned 45 deg about the barrel is taken in, eased on and seated
	PhysicalReload.forget_all()
	var r2 := PhysicalReloadRig.new()
	r2.force_active = true
	root.add_child(r2)
	var h := HeldWeapon.new()
	h.pool = {}
	root.add_child(h)
	h.setup("WEAPON_PISTOL")
	h.global_transform = Transform3D(Basis(), Vector3(0, 1.3, 0))
	h.ammo_reserve = 100
	r2.attach(h)
	r2.test_pouch = Vector3(0.0, 1.0, -0.2)
	r2.test_grip = 0.0
	r2.test_pose = Transform3D(Basis(), Vector3(1, 1, 1))
	await _frames(h, r2)
	for mode in ["loose", "old"]:
		OS.set_environment("QC_OLD_SEAT", "1" if mode == "old" else "")
		r2.events.clear()
		r2.release_button()
		r2.test_pose = Transform3D(Basis(), Vector3(0.05, 1.0, -0.2))
		await _frames(h, r2)
		check(r2.ghost_visible(), "%s: in the zone with the well empty, the magazine's ghost in the hand" % mode)
		r2.test_grip = 1.0
		await _frames(h, r2)
		check(not r2.ghost_visible() and r2.hand == PhysicalReloadRig.Hand.MAG, "%s: taken: the ghost gone, the magazine in the hand" % mode)
		var seat := h.magazine_node().global_transform
		var off := Transform3D(Basis(-h.global_basis.z.normalized(), deg_to_rad(45.0)) * seat.basis, seat.origin + Vector3(0.06, -0.05, 0.02))
		r2.test_pose = r2.pose_for(off)
		await _frames(h, r2, 12)
		if mode == "loose":
			check(r2.events.has("capture") and r2.events.has("insert") and h.physical.mag_in, "8 cm off and turned 45 deg: taken in, eased on, seated")
		else:
			check(not r2.events.has("insert") and not h.physical.mag_in, "QC_OLD_SEAT=1: the same miss is not taken in (round 1's 4.5 cm / 41 deg)")
		r2.test_grip = 0.0
		await _frames(h, r2)
		if not h.physical.mag_in:
			r2.test_pose = r2.pose_for(h.magazine_node().global_transform)
			r2.test_grip = 1.0
			await _frames(h, r2, 12)
			r2.test_grip = 0.0
			await _frames(h, r2)
	OS.set_environment("QC_OLD_SEAT", "")
	r2.detach()
	h.queue_free()
	r2.queue_free()

## The 11-07 magwell mouth on the game's models: the pistol's at its grip's bottom (a deep well), the carbine's and
## the SMG's just under the receiver (shallow); a pistol magazine brought up from 6 cm under the grip is taken in.
func _mouth_real_checks() -> void:
	if not WeaponData.exists("WEAPON_PISTOL"):
		return
	PhysicalReload.forget_all()
	var rig := PhysicalReloadRig.new()
	rig.force_active = true
	root.add_child(rig)
	for w in ["WEAPON_PISTOL", "WEAPON_COMBATPISTOL", "WEAPON_SMG", "WEAPON_CARBINERIFLE", "WEAPON_ASSAULTRIFLE"]:
		var h := HeldWeapon.new()
		h.pool = {}
		root.add_child(h)
		if not h.setup(w):
			check(false, "%s set up" % w)
			continue
		h.global_transform = Transform3D(Basis(), Vector3(0, 1.3, 0))
		rig.attach(h)
		await process_frame
		var wl := rig.well()
		var mouth_m: Vector3 = h.model.global_transform.affine_inverse() * (wl["mouth"] as Vector3)
		var bb: Array = h.info.get("bb", [])
		var grip_bottom := float(bb[0][2]) if bb.size() == 2 else 0.0
		var depth := float(wl["depth"])
		if str(h.info.get("group", "")) == "GROUP_PISTOL":
			check(depth > 0.06 and absf(mouth_m.y - grip_bottom) < 0.01,
				"%s: the mouth at the grip's bottom (%.3f m down the well, y %.3f / %.3f)" % [w, depth, mouth_m.y, grip_bottom])
		else:
			check(depth < 0.08, "%s: a shallow well (%.3f m)" % [w, depth])
		rig.detach()
		h.queue_free()
	# taken from under the pistol's grip
	var hp := HeldWeapon.new()
	hp.pool = {}
	root.add_child(hp)
	hp.setup("WEAPON_PISTOL")
	hp.global_transform = Transform3D(Basis(), Vector3(0, 1.3, 0))
	hp.ammo_reserve = 100
	rig.attach(hp)
	rig.test_pouch = Vector3(0.0, 1.0, -0.2)
	rig.test_grip = 0.0
	rig.test_pose = Transform3D(Basis(), Vector3(1, 1, 1))
	await _frames(hp, rig)
	rig.release_button()
	rig.test_pose = Transform3D(Basis(), Vector3(0.05, 1.0, -0.2))
	await _frames(hp, rig)
	rig.test_grip = 1.0
	await _frames(hp, rig)
	var wl2 := rig.well()
	var seat: Transform3D = wl2["seat"]
	var below := Transform3D(seat.basis.rotated((seat.basis.x).normalized(), deg_to_rad(30.0)), (wl2["mouth"] as Vector3) - (wl2["up"] as Vector3) * 0.06)
	rig.events.clear()
	rig.test_pose = rig.pose_for(below)
	await _frames(hp, rig, 12)
	check(rig.events.has("capture") and rig.events.has("insert") and hp.physical.mag_in,
		"pistol: a magazine 6 cm under the grip, tipped 30 deg, is taken in and seated")
	rig.test_grip = 0.0
	await _frames(hp, rig)
	rig.detach()
	hp.queue_free()
	rig.queue_free()

func _prefs_checks() -> void:
	var tmp := OS.get_user_data_dir().path_join("test_physical_reload")
	DirAccess.make_dir_recursive_absolute(tmp)
	QuestPrefs.CFG_OVERRIDE = tmp.path_join("prefs.cfg")
	QuestPrefs.ARGS_OVERRIDE = tmp.path_join("args.txt")
	for f in [QuestPrefs.CFG_OVERRIDE, QuestPrefs.ARGS_OVERRIDE]:
		DirAccess.remove_absolute(f)
	var prefs := QuestPrefs.get_prefs()
	check(prefs.get_value(QuestPrefs.PREF_PHYSICAL_RELOAD) == 1, "pause row: On by default")
	prefs.set_value(QuestPrefs.PREF_PHYSICAL_RELOAD, 0)
	check(not PhysicalReload.enabled and prefs.has_arg("--no-physical-reload"), "row Off: written as --no-physical-reload, live")
	prefs.set_value(QuestPrefs.PREF_PHYSICAL_RELOAD, 1)
	check(PhysicalReload.enabled and not prefs.has_arg("--no-physical-reload"), "row On again")
	if PauseMenuXml.available():
		var pm := GfxPauseMenu.new()
		var row: Dictionary = {}
		for r in pm.page_rows("MENU_UNIQUE_ID_SETTINGS_DISPLAY"):
			if str(r["pref"]) == QuestPrefs.PREF_PHYSICAL_RELOAD:
				row = r
		check(not row.is_empty() and row["label"] == "Physical reloading" and (row["values"] as Array).size() == 2,
			"Display page: 'Physical reloading' Off / On (%s)" % str(row.get("values", [])))
		pm.free()
	else:
		print("skip  pause row (pausemenu.xml not exported)")

## 11-08: a flick of the left hand down takes a fresh magazine (PhysicalReloadRig.flick_down / _flick_check).
func _flick_synthetic_checks() -> void:
	var quick: Array = []
	for i in 12:   # 20 cm down in 0.15 s
		quick.append([i / 72.0, 1.0 - 0.2 * minf(1.0, i / 11.0)])
	check(PhysicalReloadRig.flick_down(quick), "flick: 20 cm down in 0.15 s")
	var slow: Array = []
	for i in 22:   # 10 cm of drift in 0.3 s
		slow.append([i / 72.0, 1.0 - 0.1 * i / 21.0])
	check(not PhysicalReloadRig.flick_down(slow), "not a flick: 10 cm of drift in 0.3 s")
	var stopped: Array = []
	for i in 22:   # 20 cm down, then held still for the last 0.1 s
		stopped.append([i / 72.0, 1.0 - 0.2 * minf(1.0, i / 14.0)])
	check(not PhysicalReloadRig.flick_down(stopped), "not a flick: the drop over, the hand still")
	var up: Array = []
	for i in 12:
		up.append([i / 72.0, 0.8 + 0.2 * i / 11.0])
	check(not PhysicalReloadRig.flick_down(up), "not a flick: a hand going up")

func _flick_real_checks() -> void:
	if not WeaponData.exists("WEAPON_PISTOL"):
		print("skip  flick (gamedata/weapons not exported)")
		return
	PhysicalReload.forget_all()
	var rig := PhysicalReloadRig.new()
	rig.force_active = true
	root.add_child(rig)
	rig.test_pouch = Vector3(5.0, 5.0, 5.0)   # (far from the hand: the zone plays no part)
	rig.test_grip = 0.0
	var h := HeldWeapon.new()
	h.pool = {}
	root.add_child(h)
	h.setup("WEAPON_PISTOL")
	h.global_transform = Transform3D(Basis(), Vector3(0, 1.3, 0))
	h.ammo_reserve = 100
	rig.attach(h)
	var at := Vector3(0.3, 1.1, -0.1)
	rig.test_pose = Transform3D(Basis(), at)
	await _frames(h, rig, 4)
	# with the magazine in: a flick does nothing
	await _flick_move(rig, at, 0.25, 0.15)
	check(rig.hand == PhysicalReloadRig.Hand.FREE and h.ammo_reserve == 100, "magazine in: a flick takes nothing")
	check(rig.release_button(), "the reload button: the magazine out")
	rig.test_pose = Transform3D(Basis(), at)
	await _frames(h, rig, 4)
	# slow drift down: nothing
	await _flick_move(rig, at, 0.15, 1.5)
	check(rig.hand == PhysicalReloadRig.Hand.FREE, "the hand drifting down 15 cm in 1.5 s: nothing")
	rig.test_pose = Transform3D(Basis(), at)
	await _frames(h, rig, 30)
	rig.events.clear()
	await _flick_move(rig, at, 0.2, 0.15)
	check(rig.hand == PhysicalReloadRig.Hand.MAG and rig.hand_rounds == 11 and h.ammo_reserve == 89 and rig.events.has("flick"),
		"a flick down 20 cm in 0.15 s: a fresh magazine in the left hand, 11 out of the reserve (a round chambered; %d rounds, reserve %d)" % [rig.hand_rounds, h.ammo_reserve])
	# holding it: no second one
	await _flick_move(rig, at, 0.2, 0.15)
	check(h.ammo_reserve == 89, "holding a magazine: a flick takes no second one")
	# seated as a grabbed one
	rig.test_pose = _seat_pose(rig, h)
	await _frames(h, rig, 14)
	check(h.physical.mag_in and h.ammo_in_clip >= 12, "the flicked magazine seats in the well (%d in)" % h.ammo_in_clip)
	# the old switch
	check(rig.release_button(), "released again")
	OS.set_environment("QC_OLD_FLICK", "1")
	rig.test_pose = Transform3D(Basis(), at)
	await _frames(h, rig, 30)
	var r0 := h.ammo_reserve
	await _flick_move(rig, at, 0.2, 0.15)
	check(rig.hand == PhysicalReloadRig.Hand.FREE and h.ammo_reserve == r0, "QC_OLD_FLICK=1: a flick takes nothing (the zone only)")
	OS.set_environment("QC_OLD_FLICK", "")
	# the support grip on the gun: nothing
	var fake := Node.new()
	fake.set_script(_support_script())
	rig.weapons = fake
	rig.test_pose = Transform3D(Basis(), at)
	await _frames(h, rig, 30)
	await _flick_move(rig, at, 0.2, 0.15)
	check(rig.hand == PhysicalReloadRig.Hand.FREE and h.ammo_reserve == r0, "the support grip held: a flick takes nothing")
	rig.weapons = null
	fake.free()
	rig.detach()
	h.queue_free()
	rig.queue_free()
	await process_frame

## The hand from `at` down `drop` m over `secs` (frames at 72 Hz), then a few frames held.
func _flick_move(rig: PhysicalReloadRig, at: Vector3, drop: float, secs: float) -> void:
	var n := maxi(2, int(secs * 72.0))
	for i in n + 1:
		rig.test_pose = Transform3D(Basis(), at + Vector3.DOWN * drop * float(i) / n)
		rig.update(1.0 / 72.0)
		await process_frame
	for i in 4:
		rig.update(1.0 / 72.0)
		await process_frame

func _support_script() -> GDScript:
	var s := GDScript.new()
	s.source_code = "extends Node\nvar _support := true\nvar player = null\n"
	s.reload()
	return s