class_name PhysicalReloadRig
extends Node3D
## Physical reloading in VR (an OPTIONAL MODE, on by default at the user's word 2026-11-05; FORMATS "Optional modes
## (not 1:1)" > "Physical reloading"): the hands reload the player's gun the way the game's reload clip shows it.
## PlayerWeapons owns one and calls update() each frame after placing the gun. The state and ammo math are in
## PhysicalReload; here the hands, the game's models and sounds:
##   magazine release   the reload button on the gun hand (the right thumbstick click, the game's INPUT_RELOAD):
##                      the magazine (the attached clip component's own model, e.g. w_pi_pistol_mag1) falls out of
##                      the well with the gun's motion, out along its own length, bounces once and lies on its side
##                      (one ray down at the drop finds the ground, as ShellEject's cases); the last DROP_MAX stay,
##                      each for DROP_LIFE_S
##   fresh magazine     the free (left) hand's grip, within POUCH_M of the chest pouch (in front of the chest, a hand's
##                      width left of the centre: a chest rig's magazine pouch; SKEL_Spine3 of the body, else below the
##                      head), while the gun has no magazine and the reserve has rounds: a magazine in the fist, its top
##                      up out of the thumb side. A light pulse marks the hand reaching the pouch
##   insert             move the magazine's top into the magwell (within INSERT_M of the seated magazine's top and
##                      within ~40 deg of its line): it seats (the clip-in sound, a pulse); letting go of it anywhere
##                      else puts it back in the pouch (its rounds back to the reserve)
##   rack               the free hand's grip within GRAB_SLIDE_M of the slide / charging handle (WeaponParts'
##                      handle bone), then pull back along the action and let go (or ride it forward): the bones follow
##                      the hand (WeaponParts.rack), the cock sounds play at the rear and on the way home, a round is
##                      chambered. A slide locked back after the last round is sent home by a short pull and letting go
##   pick up            the free hand's grip within GRAB_DROPPED_M of a dropped magazine of the gun's own type: it is in
##                      the hand again with its rounds (load it, or let go: its rounds go back to the reserve)
## Round 2 (PhysicalReload.kind_of):
##   pump               the fore-end (Gun_Cock1, the bone the game's fire clip pumps; the shot no longer pumps it by
##                      itself): the left grip within GRAB_PUMP_M, pull it back (the fired case flies out: ShellEject
##                      with the weapon's own ShellFx) and push it forward (the next shell up). Shells one at a time
##                      from the chest pouch (the game's own shell model, the ShellFx case drawable, at the effect's
##                      size) into the loading port (Gun_Shell's rest, under the receiver) within SHELL_PORT_M
##   bolt               the bolt handle (Gun_Cock1; the bolt Gun_Cock2): the left grip on it, lift, draw back (the case
##                      out), push forward (a round up), press down; the bones follow the weapon's own fire clip at the
##                      hand's progress (PhysicalReload.BoltGrab). Let go part-way and the bolt stays open (no shot)
##   cover              the machine guns' feed cover (`Breach`): after a new box the cover is lifted open (the left grip
##                      within GRAB_COVER_M, the hand up COVER_LIFT_M) and pressed shut: the belt is laid; it stays open
##                      when let go past half way, and the gun does not fire while it is open
##   eject              any cycle with a live round chambered throws that round out (lost), through ShellEject: the
##                      game has no live-round model, its case model stands in (a shotgun's case is the whole shell)
##   landing            a dropped magazine's first touch of the ground plays the weapon's own RattleLandSound
##                      (WeaponSettings: the weapon dropped), DROP_LAND_DB quieter (INFERRED: a magazine, not the gun)
## The left hand: while it holds a magazine, a shell or the action the body's left hand closes on it
## (VrBody.hand_override "curl"), the support grip is off and the left grip does not sprint (Player.left_hand_busy,
## which ScriptControls reads too).
## Sounds: the weapon's own reload sounds by role (PhysicalReload.sound_roles), flat as the player's gun's reload.

## the machine guns' belt drawn round by round as the box runs out (QC_OLD_BELT=1: kept whole)
const Belt := preload("res://scripts/combat/belt_rounds.gd")
var _belt = null
const GRIP_ON := 0.6
const GRIP_OFF := 0.35
const POUCH_M := 0.2
const GRAB_SLIDE_M := 0.08
const GRAB_DROPPED_M := 0.15
const INSERT_M := 0.045
const INSERT_DOT := 0.75            ## cos of the largest angle between the magazine's line and the well's (~41 deg)
## the magazine in the fist: its base this far below the grip pose's centre (INFERRED: the hand holds its lower end)
const MAG_BASE_BELOW_M := 0.03
## the chest pouch: from SKEL_Spine3, ahead along the view's heading and to the left (INFERRED, VR placement)
const CHEST_FWD_M := 0.14
const CHEST_LEFT_M := 0.06
## without a body: below / ahead of / left of the head (INFERRED)
const HEAD_POUCH := Vector3(0.06, -0.40, 0.16)   ## (left, up, forward)
const DROP_MAX := 6
const DROP_LIFE_S := 30.0
const DROP_OUT_SPEED := 1.2         ## m/s out of the well along the magazine's own length (INFERRED)
const DROP_BOUNCE := 0.25
const DROP_REST_Y := 0.012          ## the magazine on its side: its centre line this far over the ground (INFERRED)
const GRAVITY := 9.8
const GRAB_PUMP_M := 0.10
const GRAB_BOLT_M := 0.07
const GRAB_COVER_M := 0.09
const COVER_LIFT_M := 0.10          ## the hand's lift that swings the cover fully open (INFERRED)
const SHELL_PORT_M := 0.06
const SHELL_LEN_M := 0.07           ## a shell's length when the effect gives none (a 12-gauge shell: INFERRED)
const DROP_LAND_DB := -6.0
## The 11-06 playtest: the round-1 chest pouch (0.2 m round a point) was missed again and again. The grab zone is now
## the body below the chin: a column round the torso (ZONE_R from the head's line, ZONE_BACK_M behind the eyes) from
## ZONE_TOP_M below the eyes (under the chin) down to ZONE_LOW_M (the belt, the thighs), front, sides and back alike;
## the old chest point counts too. Not while the left stick moves the player (ZONE_STILL: the left grip sprints then).
## QC_OLD_POUCH=1: round 1's chest point only.
const ZONE_R := 0.42
const ZONE_BACK_M := 0.08
const ZONE_TOP_M := 0.20
const ZONE_LOW_M := 1.05
const ZONE_STILL := 0.5
## the hold: tipped this far from the line up the fist towards the knuckles; the palm this far down the magazine
const HOLD_TILT_DEG := 35.0
const MAG_PALM_K := 0.45
## taken in within this of the seat, its line within this of the well's; eased onto it over SEAT_S (INFERRED, VR)
const SEAT_CAPTURE_M := 0.11
const SEAT_CAPTURE_DEG := 60.0
const SEAT_S := 0.12
## the ghost of what the pouch gives, in the hand while it is in the zone
const GHOST_ALPHA := 0.55

enum Hand { FREE, MAG, SLIDE, SHELL, BOLT, COVER }

## true while the left hand holds a magazine or the action (also set on the Player as left_hand_busy: the left grip
## does not sprint meanwhile)
static var left_busy_now := false

var weapons: Node                    ## PlayerWeapons (its player: hands, head, body)
var held: HeldWeapon
var state: PhysicalReload
var hand := Hand.FREE
var hand_mag: Node3D
var hand_rounds := 0
var slide: PhysicalReload.SlideGrab
var _slide_start := Vector3.ZERO     ## the hand where it took hold (the gun's frame)
var _slide_dir := Vector3.ZERO       ## the action's back direction (the gun's frame)
var _grip_was := false
var _need_release := false           ## the grip has to open before the next grab
var _in_pouch := false
var _roles: Dictionary = {}
var _drops: Array = []               ## [{node, rel, v, w, age, rest, rounds, floor, hits, snd}]
var _cycled: Dictionary = {}         ## the slide / pump cycle's result between its "back" and "forward"
var bolt: PhysicalReload.BoltGrab    ## the bolt's cycle (kept while the bolt is open, held or not)
var _bolt_up := Vector3.ZERO         ## the gun's up / back in its own frame at the bolt's grab
var _bolt_dir := Vector3.ZERO
var _cover_base_k := 0.0
var _cover_base_lift := 0.0
var _cover_was_open := false
## VR only (the desktop proxy has no free hand: R reloads as the game); tests set it
var force_active := false
## tests: the left hand's grip pose (Transform3D) and grip (0..1), and the pouch (Vector3), instead of the rig's
var test_pose: Variant = null
var test_grip := -1.0
var test_pouch: Variant = null
var events: Array = []               ## what happened (tests / the check scripts read it): "release", "grab", ...

func _init() -> void:
	name = "PhysicalReload"
	top_level = true

func active() -> bool:
	return state != null and held != null and is_instance_valid(held) and held.physical == state

func left_busy() -> bool:
	return hand != Hand.FREE

func _set_busy(on: bool) -> void:
	left_busy_now = on
	var p := _player()
	if p != null and "left_hand_busy" in p:
		p.set("left_hand_busy", on or _prop_in_left())   # (a prop in the left hand: Hand pickup)

## The left hand holds a map prop (Hand pickup: HandPickup sets the meta; no class dependency on it).
static func _prop_in_left() -> bool:
	return bool(Engine.get_meta(&"qc_hand_busy_left", false))

## The gun taken in hand (PlayerWeapons.select): physical reloading when the mode is on, in VR, for a weapon it covers.
func attach(h: HeldWeapon) -> void:
	if active():
		detach()
	held = h
	if h == null or not _wanted(h):
		return
	var k := PhysicalReload.kind_of(h.info)
	state = PhysicalReload.create(h, h.weapon_name, k, PhysicalReload.has_cover(h.info))
	h.physical = state
	h.set_magazine_out(not state.mag_in)
	bolt = null
	_cover_was_open = false
	if h.parts != null:
		h.parts.rack = -1.0
		h.parts.set_locked((state.mag_in or PhysicalReload.slide_lock_any()) and h.ammo_in_clip <= 0 and k == "mag")
		h.parts.suppress = {}
		h.parts.drive_t = -1.0
		h.parts.cover_k = 0.0
		h.parts.crane_k = 0.0
		# the hand works a pump's fore-end and a bolt: the shot's own clip leaves them alone
		if k == "pump":
			for bi in h.parts.rack_bones:
				h.parts.suppress[bi] = true
		elif k == "bolt":
			h.parts.drive_clip = "fire"
			h.parts.drive_bones = h.parts.bone_indices(["Gun_Cock1", "Gun_Cock2"])
			for bi in h.parts.drive_bones:
				h.parts.suppress[bi] = true
	_roles = {}
	_belt = Belt.create(h.model, h.magazine_node()) if state.cover and Belt.enabled() else null

## The gun put away / the mode turned off: the hand's magazine back in the pouch, the state kept for the next draw,
## the gun back to the game's own reload.
func detach() -> void:
	_cancel_hand()
	if _belt != null:
		_belt.restore()
		_belt = null
	if state != null:
		state.save()
	if held != null and is_instance_valid(held) and held.physical == state and state != null:
		held.physical = null
		held.set_magazine_out(false)
		if held.parts != null:
			held.parts.rack = -1.0
			held.parts.suppress = {}
			held.parts.drive_t = -1.0
			held.parts.cover_k = 0.0
			held.parts.crane_k = 0.0
			if held.ammo_in_clip > 0:
				held.parts.set_locked(false)
		held.ammo_changed.emit()
	state = null
	bolt = null

func _wanted(h: HeldWeapon) -> bool:
	return PhysicalReload.enabled and (force_active or _is_xr()) and not h.reloading and PhysicalReload.applies(h.info)

## Game.is_xr through the tree (the Game autoload is not there in headless test runs)
func _is_xr() -> bool:
	var g := get_tree().root.get_node_or_null("Game") if is_inside_tree() else null
	return g != null and bool(g.get("is_xr"))

## The magazine release (the gun hand's reload button). False when there is no magazine in the gun.
func release_button() -> bool:
	if active() and state.kind == "revolver":
		_set_crane(not state.crane_open)   # the revolver: the cylinder latch (swing out / back)
		return true
	if not active() or not state.mag_in or state.kind == "pump":
		return false
	if PhysicalReload.slide_lock_any() and state.kind == "mag" and held.parts != null and held.parts.locked \
			and state.mag_rounds() > 0 and hand != Hand.SLIDE:
		_slide_release()   # a loaded magazine in a gun locked open: the slide release (the slide home, a round up)
		return true
	var mag := held.magazine_node()
	var at := mag.global_transform if mag != null else held.global_transform
	var rounds := state.release()
	held.set_magazine_out(true)
	_drop(at, rounds)
	_play("clip_out")
	_pulse(_right(), 0.4, 0.05)
	held.ammo_changed.emit()
	events.append("release")
	return true

## The slide stop pressed: a slide locked back goes home and chambers the magazine's top round.
func _slide_release() -> void:
	_cycled = {}
	_slide_event("forward")
	events.append("slide_release")

## Each frame after the gun is placed (PlayerWeapons). blocked: the wheel, a shop or a menu has the hands; allow
## false (seated: a drive-by) hands the gun back to the game's reload.
func update(_delta: float, blocked := false, allow := true) -> void:
	var want := allow and held != null and is_instance_valid(held) and _wanted(held)
	if want and not active():
		attach(held)
	elif not want and active():
		detach()
	_set_busy(false)
	_flick_clock += _delta   # (on every frame: a sample from before a menu or a held action is never recent)
	if not active():
		return
	if _belt != null:
		_belt.set_rounds(held.ammo_in_clip if state.mag_in else 0)   # (the belt goes with the box)
	if blocked:
		_cancel_hand()
		return
	var pose: Variant = _left_pose()
	var g := _left_grip()
	if _prop_in_left() and hand == Hand.FREE:
		# (the left hand holds a prop, Hand pickup: no grab, no flick; the grip opens before the next grab)
		_grip_was = g > GRIP_OFF
		_need_release = true
		_flick.clear()
		return
	var press := g > GRIP_ON and not _grip_was
	var let_go := g < GRIP_OFF and _grip_was
	if g > GRIP_ON:
		_grip_was = true
	elif g < GRIP_OFF:
		_grip_was = false
		_need_release = false
	if not (pose is Transform3D):
		_cancel_hand()
		return
	var p: Transform3D = pose
	match hand:
		Hand.FREE:
			_pouch_hint(p)
			if press and not _need_release:
				_try_grab(p)
			if hand == Hand.FREE:
				_flick_check(p, _delta)   # (11-08: a flick of the hand down takes a fresh magazine too)
			else:
				_flick.clear()
		Hand.MAG:
			_place_hand_mag(p)
			var mouth_mode := not state.mag_in and state.kind != "revolver" and not _old_seat() and not _old_mouth() \
				and held.magazine_node() != null
			if not _seating and mouth_mode:
				_assist_orient()   # (turned towards the well's line as it nears the mouth)
			if _seating:
				if _seat_step(_delta):
					_insert()
			elif not state.mag_in and _seat_close():
				if mouth_mode:
					var w := well()
					var seat: Transform3D = w["seat"]
					_begin_seat(seat, Transform3D(seat.basis, w["mouth"]))   # to the mouth, then up the well
				else:
					_begin_seat(held.magazine_node().global_transform)
			elif let_go:
				state.to_pouch(hand_rounds)
				_free_hand_mag()
				held.ammo_changed.emit()
				events.append("pouch")
		Hand.SLIDE:
			var local := held.global_transform.affine_inverse() * p.origin
			var ev := slide.update((local - _slide_start).dot(_slide_dir))
			if let_go and ev == "":
				ev = slide.release()
			_slide_event(ev)
			if held.parts != null:
				held.parts.rack = slide.k if not slide.done else -1.0
			if slide.done:
				hand = Hand.FREE
				_need_release = g >= GRIP_OFF
		Hand.SHELL:
			_place_hand_mag(p)
			if _seating:
				if _seat_step(_delta):
					_load_shell()
			elif _port_close():
				_begin_seat(Transform3D(hand_mag.global_basis, _port_world()))
			elif let_go:
				state.to_pouch(hand_rounds)
				hand_rounds = 0
				_free_hand_mag()
				held.ammo_changed.emit()
				events.append("pouch")
		Hand.BOLT:
			var local := held.global_transform.affine_inverse() * p.origin
			_bolt_event(bolt.update(local.dot(_bolt_up), local.dot(_bolt_dir)))
			if bolt.done or let_go:
				hand = Hand.FREE
				_need_release = bolt.done and g >= GRIP_OFF
		Hand.COVER:
			var lift := (held.global_transform.affine_inverse() * p.origin).y
			var k := clampf(_cover_base_k + (lift - _cover_base_lift) / COVER_LIFT_M, 0.0, 1.0)
			if let_go:
				k = 1.0 if k >= 0.5 else 0.0
				hand = Hand.FREE
			_set_cover(k)
	if state.kind == "revolver":
		_revolver_tick(_delta)
	# the bolt where the hand left it
	if held.parts != null and bolt != null:
		held.parts.drive_t = bolt.clip_time() if not bolt.done else -1.0
	state.bolt_open = bolt != null and bolt.is_open()
	if bolt != null and bolt.done:
		bolt = null
	if hand != Hand.FREE:
		_flick.clear()
		_show_ghost(null)
		_in_pouch = false
	_set_busy(hand != Hand.FREE)

## The body's left hand closed on what it holds (after PlayerWeapons._update_grip).
func pose_left_hand(body: Object) -> void:
	if body == null or not ("hand_override" in body) or hand == Hand.FREE:
		return
	(body.hand_override as Dictionary)["L"] = {"curl": Vector2(1.0, 0.8)}

func _try_grab(p: Transform3D) -> void:
	# the action first (the hand on the gun: the feed cover, the bolt, the slide / handle / fore-end), then a dropped
	# magazine, then the pouch
	var local := held.global_transform.affine_inverse() * p.origin
	if state.kind == "revolver" and state.crane_open and held.magazine_node() != null \
			and held.magazine_node().global_position.distance_to(p.origin) < GRAB_COVER_M and not state.cylinder_empty():
		_set_crane(false)   # the left hand presses the loaded cylinder home
		_need_release = true
		events.append("crane_pushed")
		return
	if held.parts != null and held.parts.cover_bone >= 0 \
			and held.parts.bone_world(held.parts.skel.get_bone_name(held.parts.cover_bone)).distance_to(p.origin) < GRAB_COVER_M:
		_cover_base_k = held.parts.cover_k
		_cover_base_lift = local.y
		hand = Hand.COVER
		_pulse(_left(), 0.3, 0.03)
		events.append("cover")
		return
	if state.kind == "bolt" and _handle_world().distance_to(p.origin) < GRAB_BOLT_M:
		_bolt_up = (held.global_basis.inverse() * (held.model.global_basis.y if held.model != null else held.global_basis.y)).normalized()
		_bolt_dir = (held.global_basis.inverse() * _rack_dir()).normalized()
		if bolt == null:
			var travel := held.parts.handle_travel if held.parts != null and held.parts.handle_bone >= 0 else 0.08
			bolt = PhysicalReload.BoltGrab.new(PhysicalReload.bolt_times((held.info.get("parts", {}) as Dictionary).get("fire", {})), travel)
		bolt.rebase(local.dot(_bolt_up), local.dot(_bolt_dir))
		hand = Hand.BOLT
		_pulse(_left(), 0.3, 0.03)
		events.append("bolt")
		return
	if state.kind != "bolt" and _handle_world().distance_to(p.origin) < (GRAB_PUMP_M if state.kind == "pump" else GRAB_SLIDE_M):
		var locked := held.parts != null and held.parts.locked
		var travel := held.parts.handle_travel if held.parts != null and held.parts.handle_bone >= 0 else 0.05
		slide = PhysicalReload.SlideGrab.new(travel, locked)
		_slide_start = held.global_transform.affine_inverse() * p.origin
		_slide_dir = (held.global_basis.inverse() * _rack_dir()).normalized()
		hand = Hand.SLIDE
		_pulse(_left(), 0.3, 0.03)
		events.append("slide")
		return
	var rel := _mag_rel()
	for i in range(_drops.size() - 1, -1, -1):
		var d: Dictionary = _drops[i]
		if str(d["rel"]) == rel and is_instance_valid(d["node"]) and (d["node"] as Node3D).global_position.distance_to(p.origin) < GRAB_DROPPED_M:
			hand_rounds = int(d["rounds"])
			(d["node"] as Node).queue_free()
			_drops.remove_at(i)
			_new_hand_mag(p)
			events.append("pickup")
			return
	if state.kind == "pump" and in_grab_zone(p.origin):
		if state.take_shell() <= 0:
			return   # (the tube full, or no reserve)
		hand_rounds = 1
		hand_mag = _shell_model()
		if hand_mag == null:
			state.to_pouch(1)
			hand_rounds = 0
			return
		add_child(hand_mag)
		hand_mag.top_level = true
		hand = Hand.SHELL
		_place_hand_mag(p)
		_pulse(_left(), 0.3, 0.03)
		held.ammo_changed.emit()
		events.append("shell")
		return
	if not state.mag_in and in_grab_zone(p.origin):
		var n := state.take_fresh()
		if n <= 0:
			return   # (no reserve: nothing to load)
		hand_rounds = n
		_new_hand_mag(p)
		held.ammo_changed.emit()
		events.append("grab")

## The 11-08 request ("any downward movement of the left hand controller register for getting a new mag after the
## reload button is pressed"): while the gun waits for a magazine (released, a reserve to load from; the revolver's
## emptied cylinder: its speed-loader) and the left hand is free (not holding a magazine or the action, not the support
## grip), a quick flick of the left hand down puts a fresh one in it, as a grab from the body's zone does (the same
## pulse, model and rounds out of the reserve). The flick: the hand at least FLICK_DROP_M below its highest point of the
## last FLICK_WINDOW_S and moving down at FLICK_V or more over the last FLICK_V_S, measured against the player's rig (its
## walking, falling or riding are not the hand's). Not the pump shotguns (a shell at a time at the loading port). The
## left controller is the off hand (the game has no left-handed option). QC_OLD_FLICK=1: off (the zone grab only).
const FLICK_DROP_M := 0.15
const FLICK_WINDOW_S := 0.3
const FLICK_V := 0.9
const FLICK_V_S := 0.06
var _flick: Array = []        ## [time s, the hand's height over the rig's origin]
var _flick_clock := 0.0

static func old_flick() -> bool:
	return OS.get_environment("QC_OLD_FLICK") == "1"

## A flick is armed: a magazine wanted, the left hand free and not on the gun's support grip.
func flick_armed() -> bool:
	if old_flick() or not active() or hand != Hand.FREE or state.kind == "pump" or not _pouch_offers():
		return false
	return not (weapons != null and bool(weapons.get("_support")))

## The samples ([t, y], oldest first) end in a flick down.
static func flick_down(samples: Array) -> bool:
	if samples.size() < 3:
		return false
	var last: Array = samples[-1]
	var top := -INF
	for s in samples:
		top = maxf(top, float(s[1]))
	if top - float(last[1]) < FLICK_DROP_M:
		return false
	for i in range(samples.size() - 2, -1, -1):
		var dt := float(last[0]) - float(samples[i][0])
		if dt >= FLICK_V_S:
			return (float(samples[i][1]) - float(last[1])) / dt >= FLICK_V
	return false

func _flick_check(p: Transform3D, _dt: float) -> void:
	if not flick_armed():
		_flick.clear()
		return
	var pl := _player()
	_flick.append([_flick_clock, p.origin.y - (pl.global_position.y if pl != null else 0.0)])
	while not _flick.is_empty() and _flick_clock - float(_flick[0][0]) > FLICK_WINDOW_S:
		_flick.pop_front()
	if not flick_down(_flick):
		return
	_flick.clear()
	var n := state.take_fresh()
	if n <= 0:
		return
	hand_rounds = n
	_new_hand_mag(p)
	held.ammo_changed.emit()
	events.append("grab")
	events.append("flick")

func _new_hand_mag(p: Transform3D) -> void:
	hand_mag = _mag_model()
	if hand_mag == null:
		state.to_pouch(hand_rounds)
		hand_rounds = 0
		return
	add_child(hand_mag)
	hand_mag.top_level = true
	_place_hand_mag(p)
	hand = Hand.MAG
	_pulse(_left(), 0.35, 0.04)

## The hand's hold (the 11-06 playtest: "the magazine looks odd in the hand"): a magazine in the palm the way one is
## held to reload, its top out of the index-finger side and tipped HOLD_TILT_DEG forward from the line up the fist
## (the grip pose's -Z) towards the knuckles (-Y), the palm round its middle (MAG_PALM_K of its length below the top).
## The basis is the clip model's frame in the hand (+X its front, +Y its top), as the gun's model holds it.
static func hold_basis(p: Transform3D) -> Basis:
	var t := deg_to_rad(HOLD_TILT_DEG)
	var gy := p.basis.y.normalized()
	var gz := p.basis.z.normalized()
	var up := (-gz * cos(t) - gy * sin(t)).normalized()
	var front := (-gy * cos(t) + gz * sin(t)).normalized()
	return Basis(front, up, front.cross(up)).orthonormalized()

## The grip pose that holds a magazine at `target` (its world transform: the clip model's frame), the hold inverted:
## the check scripts put the hand where the seat is.
func pose_for(target: Transform3D) -> Transform3D:
	var b := target.basis.orthonormalized() * _model_basis().inverse()
	var front := b.x.normalized()
	var up := b.y.normalized()
	var t := deg_to_rad(HOLD_TILT_DEG)
	var gz := (-up * cos(t) + front * sin(t)).normalized()
	var gy := (-up * sin(t) - front * cos(t)).normalized()
	return Transform3D(Basis(gy.cross(gz), gy, gz), target.origin - up * _hold_up())

## How far the held thing's origin sits up the hold's line from the grip pose's centre.
func _hold_up() -> float:
	return SHELL_LEN_M * 0.3 if hand == Hand.SHELL else _mag_len() * MAG_PALM_K

func _place_hand_mag(p: Transform3D) -> void:
	if hand_mag == null or _seating:
		return
	var b := hold_basis(p)
	if hand == Hand.SHELL:
		# a shell along the hold's line (the wrapper's +Y: _shell_model)
		hand_mag.global_transform = Transform3D(b, p.origin + b.y * _hold_up())
		return
	hand_mag.global_transform = Transform3D(b * _model_basis(), p.origin + b.y * _hold_up())

## The magazine (speed-loader, box) close enough to the well to be taken in: within SEAT_CAPTURE_M of its seat and
## its line within SEAT_CAPTURE_DEG of the well's (the 11-06 playtest: "hard to line up"; round 1 asked 4.5 cm / 41 deg).
## QC_OLD_SEAT=1: round 1's tolerances and no ease-in.
func _seat_close() -> bool:
	var mag := held.magazine_node()
	if mag == null or hand_mag == null:
		return false
	var want := mag.global_transform
	var have := hand_mag.global_transform
	if state.kind != "revolver" and not _old_seat() and not _old_mouth():
		var w := well()
		return mouth_capture(have.origin, have.basis.y, w["mouth"], w["up"], float(w["depth"]))
	var r := INSERT_M if _old_seat() else SEAT_CAPTURE_M
	var c := INSERT_DOT if _old_seat() else cos(deg_to_rad(SEAT_CAPTURE_DEG))
	if state.kind == "revolver":
		# a speed-loader: its rounds along the cylinder's axis (the clip model's +X), the crane out
		return state.crane_open and have.origin.distance_to(want.origin) < r \
			and have.basis.x.normalized().dot(want.basis.x.normalized()) > c
	return have.origin.distance_to(want.origin) < r and have.basis.y.normalized().dot(want.basis.y.normalized()) > c

static func _old_seat() -> bool:
	return OS.get_environment("QC_OLD_SEAT") == "1"

## The 11-07 playtest ("for pistols it's almost impossible to reload due to the positioning in the hand"): the seat a
## magazine was captured at is its top (the clip model's origin on WAPClip), which on a pistol sits inside the frame
## above the grip, the magazine's whole body inside the grip under the right palm and fingers: the left hand had to
## push the held magazine's top ~10 cm up through the gun hand to be taken. Now the capture point is the magwell's
## mouth: the seat moved down the well's line (the seated magazine's own long axis, from its top towards its box's
## centre: the pistol grips' rake) until it leaves the gun's box (weapons.json "bb": the grip's bottom on a pistol, the
## receiver's underside on a rifle, where the magazine sticks out). Taken in when the held magazine's top is within
## MOUTH_CAPTURE_M of the mouth, not above the mouth by more than MOUTH_ABOVE_M (approached from below, out of the
## gun hand), its line within MOUTH_CAPTURE_DEG of the well's. Nearing the mouth (within MOUTH_ASSIST_K x the capture
## distance) the held magazine turns towards the well's line, more the nearer it is; once taken it eases to the mouth
## then up the well onto its seat. INFERRED (VR). QC_OLD_MOUTH=1: the 11-06 capture at the seat.
const MOUTH_CAPTURE_M := 0.12
const MOUTH_ABOVE_M := 0.04
const MOUTH_CAPTURE_DEG := 70.0
const MOUTH_ASSIST_K := 2.0
const MOUTH_DEPTH_MIN := 0.01

static func _old_mouth() -> bool:
	return OS.get_environment("QC_OLD_MOUTH") == "1"

## How far down the well's line (`down`, unit, the gun model's frame) the seat (`seat`, the gun model's frame) leaves
## the gun's box bottom (`bb_min_y`): the magwell's depth, between MOUTH_DEPTH_MIN and `max_len`.
static func well_depth(seat: Vector3, down: Vector3, bb_min_y: float, max_len: float) -> float:
	if down.y > -0.05:
		return MOUTH_DEPTH_MIN   # (a well that does not go down: the seat is its mouth)
	return clampf((bb_min_y - seat.y) / down.y, MOUTH_DEPTH_MIN, maxf(max_len, MOUTH_DEPTH_MIN))

## Captured at the well: the held top within MOUTH_CAPTURE_M of the well's line between the mouth and the seat
## (`depth` up from `mouth` along `up`), not past the seat by more than MOUTH_ABOVE_M (never from above the gun), its
## line (`line_up`: the held magazine's +Y) within MOUTH_CAPTURE_DEG of the well's.
static func mouth_capture(top: Vector3, line_up: Vector3, mouth: Vector3, up: Vector3, depth := 0.0) -> bool:
	var u := up.normalized()
	var t := (top - mouth).dot(u)
	if t > depth + MOUTH_ABOVE_M:
		return false
	var near := mouth + u * clampf(t, 0.0, depth)
	return top.distance_to(near) < MOUTH_CAPTURE_M and line_up.normalized().dot(u) > cos(deg_to_rad(MOUTH_CAPTURE_DEG))

## The well now (world): {"seat": the seated magazine's transform, "up": up the well, "mouth": the mouth point}.
func well() -> Dictionary:
	var mag := held.magazine_node()
	var seat := mag.global_transform
	var mb := _model_basis()
	var box := _mag_box()
	# the well's line in the gun model's frame: from the top into the magazine's body (its box's centre)
	var down_local := mb * box.get_center() if box.size.length() > 0.01 else Vector3.DOWN
	down_local = down_local.normalized() if down_local.length() > 1e-4 else Vector3.DOWN
	var bb: Array = held.info.get("bb", [])
	var bb_min_y := float(bb[0][2]) if bb.size() == 2 else -0.08   # (weapons.json bb: GTA axes, z up = the model's y)
	var seat_model := mag.position   # (the magazine node is the model's child)
	var depth := well_depth(seat_model, down_local, bb_min_y, _mag_len())
	# the gun's own mesh round the well's line: where its walls end is the mouth (a rifle's box bottom is its pistol
	# grip or stock, far below its shallow magwell; a pistol's walls are its grip, down to the bottom)
	var md := _mesh_depth(seat_model, down_local)
	if md >= 0.0:
		depth = clampf(md, MOUTH_DEPTH_MIN, maxf(_mag_len(), MOUTH_DEPTH_MIN))
	var mw := held.model.global_basis if held.model != null else seat.basis
	var down_w := (mw * down_local).normalized()
	return {"seat": seat, "up": -down_w, "mouth": seat.origin + down_w * depth, "depth": depth}

## How far down the well's line (from `seat`, along `down`, the gun model's frame) the gun's own mesh reaches within
## WELL_WALL_R of the line: the magwell's walls (the attached components' meshes, the magazine among them, left out).
## -1 when no vertex is near the line. Measured once per weapon model (the rest pose's vertices).
const WELL_WALL_R := 0.035
var _depth_cache: Dictionary = {}
func _mesh_depth(seat: Vector3, down: Vector3) -> float:
	var key := "%s/%s" % [held.weapon_name, _mag_rel()]
	if _depth_cache.has(key):
		return float(_depth_cache[key])
	var comps: Array = []
	for e in held.get("_attached").values():
		if is_instance_valid(e[1]) and e[1] is Node3D:
			comps.append(e[1])
	var inv := held.model.global_transform.affine_inverse()
	var reach := _mag_len() + 0.02
	var best := -1.0
	for mi in held.model.find_children("*", "MeshInstance3D", true, false):
		var own := true
		for c in comps:
			if (c as Node).is_ancestor_of(mi):
				own = false
		var mesh := (mi as MeshInstance3D).mesh
		if not own or mesh == null:
			continue
		var xf := inv * (mi as MeshInstance3D).global_transform
		for s in mesh.get_surface_count():
			var arr := mesh.surface_get_arrays(s)
			var verts: PackedVector3Array = arr[Mesh.ARRAY_VERTEX] if arr.size() > Mesh.ARRAY_VERTEX and arr[Mesh.ARRAY_VERTEX] != null else PackedVector3Array()
			for v in verts:
				var r := xf * v - seat
				var t := r.dot(down)
				if t < 0.0 or t > reach:
					continue
				if (r - down * t).length() < WELL_WALL_R:
					best = maxf(best, t)
	_depth_cache[key] = best
	return best

## The held magazine turned towards the well's line as it nears the mouth (before it is taken).
func _assist_orient() -> void:
	if hand_mag == null or state.kind == "revolver" or state.mag_in or _old_seat() or _old_mouth() or held.magazine_node() == null:
		return
	var w := well()
	var d := hand_mag.global_position.distance_to(w["mouth"])
	var reach := MOUTH_CAPTURE_M * MOUTH_ASSIST_K
	if d >= reach:
		return
	var k := clampf(1.0 - d / reach, 0.0, 1.0)
	var want := (w["seat"] as Transform3D).basis.get_rotation_quaternion()
	var have := hand_mag.global_basis.get_rotation_quaternion()
	# turned about the magazine's top (held in the fingers at the top's end: INFERRED, it keeps the hand's place)
	hand_mag.global_basis = Basis(have.slerp(want, k))

## Taken in: the held thing eases from where it is onto its seat over SEAT_S (position and turn), out of the hand,
## then seats (the clip-in / shell-in sound and the pulse as before).
var _seating := false
var _seat_from := Transform3D()
var _seat_to := Transform3D()
var _seat_t := 0.0
var _seat_via: Variant = null   ## the mouth (a Transform3D on the well's line) the magazine passes on its way up
func _begin_seat(to: Transform3D, via: Variant = null) -> void:
	_seat_via = via
	if _old_seat():
		_seat_from = to
		_seat_to = to
		_seat_t = SEAT_S
		_seat_via = null
	else:
		_seat_from = hand_mag.global_transform
		_seat_to = to
		_seat_t = 0.0
	_seating = true
	_pulse(_left(), 0.25, 0.02)
	events.append("capture")

## One frame of the ease; true when it is on its seat. Through a mouth: the first 40 % to the mouth (turned onto the
## well's line), the rest straight up the well.
func _seat_step(delta: float) -> bool:
	_seat_t += maxf(delta, 0.0)
	var k := clampf(_seat_t / SEAT_S, 0.0, 1.0)
	if hand_mag != null:
		if _seat_via is Transform3D:
			var v: Transform3D = _seat_via
			if k < 0.4:
				hand_mag.global_transform = _ease(_seat_from, v, k / 0.4)
			else:
				hand_mag.global_transform = _ease(v, _seat_to, (k - 0.4) / 0.6)
		else:
			hand_mag.global_transform = _ease(_seat_from, _seat_to, k)
	if _seat_t >= SEAT_S:
		_seating = false
		return true
	return false

static func _ease(a: Transform3D, b: Transform3D, t: float) -> Transform3D:
	var k := clampf(t, 0.0, 1.0)
	k = k * k * (3.0 - 2.0 * k)
	var q := a.basis.get_rotation_quaternion().slerp(b.basis.get_rotation_quaternion(), k)
	return Transform3D(Basis(q), a.origin.lerp(b.origin, k))

func _insert() -> void:
	if not state.insert(hand_rounds):
		return
	hand_rounds = 0
	_free_hand_mag()
	held.set_magazine_out(false)
	_play("clip_in")
	_pulse(_left(), 0.6, 0.05)
	_pulse(_right(), 0.3, 0.04)
	_need_release = true
	held.ammo_changed.emit()
	events.append("insert")

## The slide / charging handle / fore-end: at the rear what was chambered comes out (a fired case from a pump, a live
## round from anything: ShellEject), on the way home the next round goes up.
func _slide_event(ev: String) -> void:
	match ev:
		"back":
			_play("cock_back")
			_pulse(_left(), 0.4, 0.03)
			_cycled = state.cycle()
			_eject(str(_cycled["ejected"]))
			held.ammo_changed.emit()
			events.append("back")
		"forward":
			if not str(_roles_get().get("cock_fwd", "")).is_empty():
				_play("cock_fwd")
			if _cycled.is_empty():
				_cycled = state.cycle()   # (a locked slide sent home: nothing came out at its rear)
				_eject(str(_cycled["ejected"]))
			if held.parts != null:
				held.parts.set_locked(bool(_cycled.get("lock", false)) and state.kind == "mag")
			_cycled = {}
			_pulse(_left(), 0.6, 0.05)
			_pulse(_right(), 0.5, 0.05)
			held.ammo_changed.emit()
			events.append("forward")

## What a cycle threw out of the port: the weapon's own case effect (a live round's too: no round model exists).
func _eject(what: String) -> void:
	if what == "":
		return
	events.append("eject_" + what)
	if held.has_method("_eject"):
		held._eject()

## The bolt's strokes: its sound up and down, the case out at the rear, a round up on the way home.
func _bolt_event(ev: String) -> void:
	match ev:
		"open":
			_play("bolt_open")
			_pulse(_left(), 0.3, 0.03)
			events.append("bolt_open")
		"back":
			_cycled = state.cycle()
			_eject(str(_cycled["ejected"]))
			_pulse(_left(), 0.4, 0.03)
			held.ammo_changed.emit()
			events.append("back")
		"forward":
			_pulse(_left(), 0.4, 0.03)
			events.append("forward")
		"closed":
			_play("bolt_close")
			_cycled = {}
			_pulse(_left(), 0.6, 0.05)
			_pulse(_right(), 0.4, 0.04)
			events.append("bolt_closed")

## The feed cover at k (0 shut .. 1 open): open past 0.9 then shut below 0.05 lays the belt.
func _set_cover(k: float) -> void:
	if held.parts != null:
		held.parts.cover_k = k
	if k >= 0.9 and not _cover_was_open:
		_cover_was_open = true
		state.cover_open = true
		_play("cover_open")
		_play("belt")
		_pulse(_left(), 0.4, 0.04)
		events.append("cover_open")
	elif k <= 0.05 and _cover_was_open:
		_cover_was_open = false
		state.cover_open = false
		state.cover_cycled()
		_play("cover_close")
		_pulse(_left(), 0.6, 0.05)
		events.append("cover_closed")
	elif k > 0.05 and not _cover_was_open:
		state.cover_open = true   # (part-way up: no shot either)
	elif k <= 0.05:
		state.cover_open = false

## The revolver's crane swung out / back (the reload button, or the left hand pressing the cylinder home).
func _set_crane(open_: bool) -> void:
	if state.crane_open == open_:
		return
	state.crane_open = open_
	_play("crane_open" if open_ else "crane_close")
	_pulse(_right(), 0.4 if open_ else 0.6, 0.04)
	events.append("crane_open" if open_ else "crane_closed")

## Each frame for a revolver: the crane eases to where it is set (CRANE_SPEED of its swing a second); with the crane
## out and the muzzle up (DUMP_UP of the barrel's line upward) the cylinder empties: one case effect per case or round
## (ShellEject: the weapon's own eject_revolver), the rounds' model leaves the cylinder.
const CRANE_SPEED := 8.0
const DUMP_UP := 0.6
func _revolver_tick(delta: float) -> void:
	if held.parts != null:
		held.parts.crane_k = move_toward(held.parts.crane_k, 1.0 if state.crane_open else 0.0, CRANE_SPEED * maxf(delta, 1.0 / 72.0))
	var open_k := held.parts.crane_k if held.parts != null else (1.0 if state.crane_open else 0.0)
	if state.crane_open and open_k >= 0.9 and not state.cylinder_empty() and (-held.global_basis.z).normalized().dot(Vector3.UP) > DUMP_UP:
		var d := state.dump()
		for i in mini(6, int(d.get("spent", 0)) + int(d.get("live", 0))):
			_eject("spent" if i < int(d.get("spent", 0)) else "live")
		held.set_magazine_out(true)
		_play("clip_out")
		_pulse(_right(), 0.5, 0.06)
		held.ammo_changed.emit()
		events.append("dump")

## The shell's tip at the loading port (Gun_Shell's rest, under the receiver).
func _port_close() -> bool:
	if hand_mag == null:
		return false
	return hand_mag.global_position.distance_to(_port_world()) < (SHELL_PORT_M if _old_seat() else SEAT_CAPTURE_M)

func _port_world() -> Vector3:
	var b := WeaponData.bone(held.info, "Gun_Shell")
	if b.is_empty() or held.model == null:
		return Vector3.INF
	return held.model.global_transform * (b["pos"] as Vector3)

func _load_shell() -> void:
	if not state.load_shell():
		return
	hand_rounds = 0
	_free_hand_mag()
	_play("shell_in")
	_pulse(_left(), 0.5, 0.04)
	_need_release = true
	held.ammo_changed.emit()
	events.append("load")

## A shell for the hand: the weapon's own case drawable (its ShellFx's model, shells.json), its length along the
## wrapper's +Y at the effect's own size (ShellEject: the Size behaviour's width), else SHELL_LEN_M.
func _shell_model() -> Node3D:
	var fx: Dictionary = held.info.get("fx", {})
	var e := str(fx.get("ShellFxFP", ""))
	if e == "":
		e = str(fx.get("ShellFx", ""))
	var drawables: Dictionary = ShellEject._shells().get("drawables", {}) if ShellEject.exists() else {}
	var model := ""
	var length := SHELL_LEN_M
	if e != "":
		var d := ShellEject.case_def(e)
		if not d.is_empty():
			model = str(d.get("model", ""))
			var whd: Array = d.get("whd", [])
			if whd.size() == 2:
				var w := ((whd[0] as Vector3).x + (whd[1] as Vector3).x) * 0.5 * float(d.get("size_scalar", 1.0))
				if w > 0.01:
					length = w
	if model == "" or not drawables.has(model):
		model = "ptfx_model_shotgun_casing_hi" if drawables.has("ptfx_model_shotgun_casing_hi") else ""
	if model == "":
		return null
	var n := HeldWeapon.load_glb(str((drawables[model] as Dictionary).get("glb", "")))
	if n == null:
		return null
	var box := AABB()
	var first := true
	for mi in n.find_children("*", "MeshInstance3D", true, false):
		var a := (mi as MeshInstance3D).get_aabb()
		box = a if first else box.merge(a)
		first = false
	var ax := 0
	if box.size.y > box.size[ax]:
		ax = 1
	if box.size.z > box.size[ax]:
		ax = 2
	var s := length / maxf(box.size[ax], 1e-4)
	# the long axis onto +Y, centred on the wrapper
	var turn := Basis()
	if ax == 0:
		turn = Basis(Vector3.BACK, PI * 0.5)
	elif ax == 2:
		turn = Basis(Vector3.RIGHT, -PI * 0.5)
	var wrap := Node3D.new()
	wrap.name = "Shell"
	wrap.add_child(n)
	n.transform = Transform3D(turn.scaled(Vector3.ONE * s), turn.scaled(Vector3.ONE * s) * -box.get_center())
	return wrap

func _cancel_hand() -> void:
	_show_ghost(null)
	_in_pouch = false
	if hand == Hand.COVER and held != null and is_instance_valid(held) and held.parts != null and state != null:
		_set_cover(1.0 if held.parts.cover_k >= 0.5 else 0.0)
	if (hand == Hand.MAG or hand == Hand.SHELL) and state != null:
		state.to_pouch(hand_rounds)
		if held != null and is_instance_valid(held):
			held.ammo_changed.emit()
	hand_rounds = 0
	_free_hand_mag()
	if hand == Hand.SLIDE and held != null and is_instance_valid(held) and held.parts != null:
		held.parts.rack = -1.0
	hand = Hand.FREE
	slide = null
	_set_busy(false)

func _free_hand_mag() -> void:
	_seating = false
	if hand_mag != null and is_instance_valid(hand_mag):
		hand_mag.queue_free()
	hand_mag = null
	if hand == Hand.MAG or hand == Hand.SHELL:
		hand = Hand.FREE

# -- where things are -------------------------------------------------------------------------------------------

func _player() -> Node3D:
	return weapons.get("player") as Node3D if weapons != null else null

func _left() -> Node3D:
	var p := _player()
	return p.get("left_hand") as Node3D if p != null else null

func _right() -> Node3D:
	var p := _player()
	return p.get("right_hand") as Node3D if p != null else null

func _left_pose() -> Variant:
	if test_pose != null:
		return test_pose
	var lh := _left()
	if lh == null:
		return null
	if lh is XRController3D and not (lh as XRController3D).get_has_tracking_data():
		return null
	var body = _player().get("body")
	var g: Variant = body.grip_pose(lh) if body != null and body.has_method("grip_pose") else null
	return g if g is Transform3D else lh.global_transform

func _left_grip() -> float:
	if test_grip >= 0.0:
		return test_grip
	var lh := _left()
	if lh is XRController3D:
		return (lh as XRController3D).get_float("grip")
	return float(lh.get_meta("grip", 0.0)) if lh != null else 0.0

## The chest pouch (world).
func pouch_world() -> Vector3:
	if test_pouch is Vector3:
		return test_pouch
	var p := _player()
	if p == null:
		return Vector3.INF
	var fwd: Vector3 = p.call("look_forward") if p.has_method("look_forward") else -p.global_basis.z
	var left := Vector3.UP.cross(fwd).normalized()
	var body = p.get("body")
	var av = body.get("avatar") if body != null else null
	var skel: Skeleton3D = av.get("skeleton") if av != null else null
	if skel != null:
		var bi := skel.find_bone("SKEL_Spine3")
		if bi >= 0:
			return skel.global_transform * skel.get_bone_global_pose(bi).origin + fwd * CHEST_FWD_M + left * CHEST_LEFT_M
	var head := p.get("head") as Node3D
	if head == null:
		return Vector3.INF
	return head.global_position + left * HEAD_POUCH.x + Vector3.UP * HEAD_POUCH.y + fwd * HEAD_POUCH.z

## The hand can take from the pouch here: anywhere on the body below the chin (see ZONE_*), or the old chest point.
func in_grab_zone(at: Vector3) -> bool:
	if _moving():
		return false
	if at.distance_to(pouch_world()) < POUCH_M:
		return true
	if OS.get_environment("QC_OLD_POUCH") == "1":
		return false
	var head: Node3D = _player().get("head") as Node3D if _player() != null else null
	if head == null:
		return false
	var p := _player()
	var fwd: Vector3 = p.call("look_forward") if p.has_method("look_forward") else -p.global_basis.z
	var axis := head.global_position - fwd * ZONE_BACK_M
	var flat := Vector2(at.x - axis.x, at.z - axis.z)
	var below := head.global_position.y - at.y
	return flat.length() < ZONE_R and below > ZONE_TOP_M and below < ZONE_LOW_M

## The left stick moving the player (its grip sprints then: no grab from the pouch).
func _moving() -> bool:
	var lh := _left()
	return lh is XRController3D and (lh as XRController3D).get_vector2("primary").length() > ZONE_STILL

## What the pouch would give now (the reserve has rounds and the gun takes them): a magazine / speed-loader / shell.
func _pouch_offers() -> bool:
	var wants := (held.ammo_in_clip < held.clip_size()) if state.kind == "pump" else not state.mag_in
	if state.kind == "revolver":
		wants = state.cylinder_empty()
	return wants and held.ammo_reserve > 0

## Entering the zone with something to take: a pulse, and its ghost in the hand while the hand stays in it.
func _pouch_hint(p: Transform3D) -> void:
	var inside := _pouch_offers() and in_grab_zone(p.origin)
	if inside and not _in_pouch:
		_pulse(_left(), 0.25, 0.03)
		events.append("zone")
	_in_pouch = inside
	_show_ghost(p if inside else null)

var _ghost: Node3D
var _ghost_rel := ""
func _show_ghost(p: Variant) -> void:
	if not (p is Transform3D):
		if _ghost != null:
			_ghost.visible = false
		return
	var shell := state.kind == "pump"
	var rel := "shell" if shell else _mag_rel()
	if _ghost == null or _ghost_rel != rel or not is_instance_valid(_ghost):
		if _ghost != null and is_instance_valid(_ghost):
			_ghost.queue_free()
		_ghost = _shell_model() if shell else _mag_model()
		_ghost_rel = rel
		if _ghost == null:
			return
		for gi in _ghost.find_children("*", "GeometryInstance3D", true, false):
			(gi as GeometryInstance3D).transparency = GHOST_ALPHA
			(gi as GeometryInstance3D).cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(_ghost)
		_ghost.top_level = true
	var b := hold_basis(p)
	var up := SHELL_LEN_M * 0.3 if shell else _mag_len() * MAG_PALM_K
	_ghost.global_transform = Transform3D(b if shell else b * _model_basis(), (p as Transform3D).origin + b.y * up)
	_ghost.visible = true

func ghost_visible() -> bool:
	return _ghost != null and is_instance_valid(_ghost) and _ghost.visible

func _handle_near(at: Vector3) -> bool:
	return _handle_world().distance_to(at) < GRAB_SLIDE_M

func _handle_world() -> Vector3:
	if held.parts != null and held.parts.handle_bone >= 0:
		return held.parts.handle_world()
	var b := WeaponData.bone(held.info, "Gun_Cock1")
	if b.is_empty() or held.model == null:
		return Vector3.INF
	return held.model.global_transform * (b["pos"] as Vector3)

func _rack_dir() -> Vector3:
	if held.parts != null and held.parts.handle_bone >= 0:
		return held.parts.rack_dir_world()
	return held.global_basis.z.normalized()   # (the barrel is -Z: back is +Z)

# -- the magazine model -----------------------------------------------------------------------------------------

func _mag_rel() -> String:
	var cn := held.magazine_name() if held != null else ""
	if cn == "":
		return str(PhysicalReload.magazine_component(held.info).get("glb", "")) if held != null else ""
	return str(WeaponData.component(cn).get("glb", ""))

## The clip model's own basis in the gun's model (identity in the files checked): the hand frame is the gun model's
## (+X front, +Y up), so the magazine in the hand lines up with the one in the well the same way.
func _model_basis() -> Basis:
	var m := held.magazine_node()
	return m.basis.orthonormalized() if m != null else Basis()

var _box_cache: Dictionary = {}
## The seated magazine's box in its own frame (its top, AAPClip, at the origin; the body hangs below), AABB() if none.
func _mag_box() -> AABB:
	var rel := _mag_rel()
	if _box_cache.has(rel):
		return _box_cache[rel]
	var box := AABB()
	var m := held.magazine_node()
	if m != null:
		var first := true
		for mi in m.find_children("*", "MeshInstance3D", true, false):
			var a := (m.global_transform.affine_inverse() * (mi as MeshInstance3D).global_transform) * (mi as MeshInstance3D).get_aabb()
			box = a if first else box.merge(a)
			first = false
	_box_cache[rel] = box
	return box

var _len_cache: Dictionary = {}
func _mag_len() -> float:
	var rel := _mag_rel()
	if _len_cache.has(rel):
		return float(_len_cache[rel])
	var l := 0.11
	var m := held.magazine_node()
	if m != null:
		var box := AABB()
		var first := true
		for mi in m.find_children("*", "MeshInstance3D", true, false):
			var a := (mi as MeshInstance3D).get_aabb()
			var t := m.global_transform.affine_inverse() * (mi as MeshInstance3D).global_transform
			a = t * a
			box = a if first else box.merge(a)
			first = false
		if not first:
			l = clampf(-box.position.y, 0.05, 0.4)   # the clip model hangs below its top (AAPClip at the origin)
	_len_cache[rel] = l
	return l

func _mag_model() -> Node3D:
	var rel := _mag_rel()
	if rel == "":
		return null
	var n := HeldWeapon.load_glb(rel)
	if n == null:
		return null
	for mi in n.find_children("*", "MeshInstance3D", true, false):
		var mesh := (mi as MeshInstance3D).mesh
		if mesh != null and mesh.get_surface_count() > 0 and mesh.surface_get_material(0) is ShaderMaterial:
			(mi as MeshInstance3D).set_instance_shader_parameter(&"pal_row", float(held.tint))   # the gun's tint
	return n

# -- dropped magazines ------------------------------------------------------------------------------------------

func _drop(at: Transform3D, rounds: int) -> void:
	var rel := _mag_rel()
	var node: Node3D = null
	if _drops.size() >= DROP_MAX:
		var old: Dictionary = _drops.pop_front()
		if str(old["rel"]) == rel and is_instance_valid(old["node"]):
			node = old["node"]   # (pooled: the oldest of the same model reused)
		elif is_instance_valid(old["node"]):
			(old["node"] as Node).queue_free()
	if node == null:
		node = _mag_model()
		if node == null:
			return
		for gi in node.find_children("*", "GeometryInstance3D", true, false):
			(gi as GeometryInstance3D).cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(node)
		node.top_level = true
	node.global_transform = at
	var down := -at.basis.y.normalized()
	var v: Vector3 = held.get("_vel") if held.get("_vel") is Vector3 else Vector3.ZERO
	var floor_y := at.origin.y - 4.0
	if is_inside_tree():
		var q := PhysicsRayQueryParameters3D.create(at.origin, at.origin + Vector3.DOWN * 4.0)
		var pl := _player()
		if pl is CollisionObject3D:
			q.exclude = [(pl as CollisionObject3D).get_rid()]
		var hit := get_world_3d().direct_space_state.intersect_ray(q)
		if not hit.is_empty():
			floor_y = (hit["position"] as Vector3).y
	var rng := RandomNumberGenerator.new()
	rng.randomize()
	_drops.append({"node": node, "rel": rel, "v": v * 0.8 + down * DROP_OUT_SPEED, "age": 0.0, "rest": false,
		"rounds": rounds, "floor": floor_y + DROP_REST_Y, "hits": 0, "snd": WeaponAudio.item_sound(held.info, "rattle_land"),
		"w": Vector3(rng.randf_range(-6, 6), rng.randf_range(-3, 3), rng.randf_range(-6, 6))})

func _process(delta: float) -> void:
	if _drops.is_empty():
		return
	for i in range(_drops.size() - 1, -1, -1):
		var d: Dictionary = _drops[i]
		var n: Node3D = d["node"] if is_instance_valid(d["node"]) else null
		d["age"] = float(d["age"]) + delta
		if not is_instance_valid(n) or float(d["age"]) > DROP_LIFE_S:
			if is_instance_valid(n):
				n.queue_free()
			_drops.remove_at(i)
			continue
		if bool(d["rest"]):
			continue
		var v: Vector3 = d["v"] + Vector3.DOWN * GRAVITY * delta
		var pos := n.global_position + v * delta
		var w: Vector3 = d["w"]
		if w.length() > 0.01:
			n.global_basis = (Basis(w.normalized(), w.length() * delta) * n.global_basis).orthonormalized()
		if pos.y <= float(d["floor"]):
			pos.y = float(d["floor"])
			if int(d["hits"]) == 0 and not bool(d.get("landed", false)):
				d["landed"] = true
				events.append("land")
				if str(d.get("snd", "")) != "":
					WeaponAudio.play(self, str(d["snd"]), pos, DROP_LAND_DB)
			if int(d["hits"]) == 0 and absf(v.y) > 1.0:
				v = Vector3(v.x * 0.4, -v.y * DROP_BOUNCE, v.z * 0.4)
				d["w"] = w * 0.5
				d["hits"] = 1
			else:
				d["rest"] = true
				v = Vector3.ZERO
				var x := n.global_basis.x
				x.y = 0.0
				x = x.normalized() if x.length() > 0.01 else Vector3.RIGHT
				n.global_basis = Basis(x, Vector3.UP.cross(x), Vector3.UP)   # on its side (its +Z up)
		d["v"] = v
		n.global_position = pos

func drops() -> int:
	return _drops.size()

func drop_rounds(i: int) -> int:
	return int(_drops[i]["rounds"]) if i >= 0 and i < _drops.size() else -1

# -- sounds, haptics --------------------------------------------------------------------------------------------

func _roles_get() -> Dictionary:
	if _roles.is_empty() and held != null:
		var rec := WeaponAudio.reload_record(held.weapon_name)
		if not rec.is_empty():
			_roles = PhysicalReload.sound_roles(rec, held.info.get("parts", {}), WeaponAudio.sounds())
	return _roles

func _play(role: String) -> void:
	var h := str(_roles_get().get(role, ""))
	if h != "" and held != null and is_instance_valid(held) and held.is_inside_tree():
		WeaponAudio.play(held, h, null)

func _pulse(ctrl: Node3D, amp: float, secs: float) -> void:
	if ctrl is XRController3D:
		(ctrl as XRController3D).trigger_haptic_pulse("haptic", 0.0, amp, secs, 0.0)
