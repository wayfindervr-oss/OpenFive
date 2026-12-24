class_name HandPickup
extends Node
## Hand pickup (an OPTIONAL MODE, not in GTA V; user-approved 2026-11-17 and ON BY DEFAULT if it works: FORMATS
## "Optional modes (not 1:1)" > "Hand pickup"). In VR either hand takes a loose map prop with its grip, holds and
## turns it, passes it to the other hand, sets it down or throws it. The props are BreakableProps' (the game's loose
## fragments: their masses and bounds); a prop taken is promoted as a knocked one (one RigidBody, out of the merged map)
## and, let go, goes back into that lifecycle (sleep -> freeze, MAX_DYNAMIC, put back beyond RESTORE_M).
##   * grab: the grip closing (GRIP_ON) with the hand's grip pose within GRAB_R of a loose prop's bounds (the nearest);
##     the lookup runs once per press over the 8 m cells round that hand (BreakableProps.hand_find), never per frame.
##     The grip's first travel (GRIP_PRE) looks once too and starts the prop's texture / mesh reads;
##   * light (mass <= LIFT_KG): carried at the hand (its pose at the grab kept): each physics step its velocity is set to
##     reach the hand's pose, slower for heavier props (CARRY_GAIN_* by mass), so it collides on the way (no tunnelling
##     into walls); stuck LOSE_M from the hand for LOSE_S, it slips out;
##   * heavy (> LIFT_KG): not lifted; the grab point is pulled to the hand by a spring (DRAG_K, critically damped,
##     at most PULL_MAX_N) with gravity on: it drags, tips or does not move at all (a dumpster), lagging the hand;
##     DRAG_LOSE_M from the hand, the hand slips off;
##   * let go (GRIP_OFF): a light prop leaves with the hand's velocity over the last THROW_S (and its turn), capped at
##     THROW_MAX_MS; a heavy one keeps its own;
##   * the other hand closing on a held prop takes it over (passing between hands);
##   * a held or thrown prop moving faster than SWEEP_MS knocks the light loose props it meets (BreakableProps.
##     hand_sweep) and strikes a ped it passes through at PED_HIT_MS and PED_HIT_KGMS or more (Melee.strike, the fists'
##     result: INFERRED, the game has no held-prop strike), then bounces off; thrown bodies are followed THROWN_S at most,
##     MAX_TRACKED at once (the oldest dropped from the checks: the body itself stays in BreakableProps' lifecycle);
##   * haptics: a pulse on the grab (stronger for heavier props) and on a held prop's impacts (by speed).
## Hands: the right hand only while it holds no weapon (unarmed: the right grip is the weapon wheel / quick switch
## otherwise, and a press that takes a prop is not one); the left hand only while physical reloading does not hold it
## and it is not in the magazine pouch's zone. A hand holding a prop: no melee strike with it, no weapon wheel / quick
## switch (right), no support grip, no physical-reload grab, no sprint (left: Player.left_hand_busy).
## Never in a vehicle (seated: everything held is let go and nothing is looked up), in the pause menu or in a cutscene.
## Mode: `--no-hand-pickup` (the pause row Off) turns it off; captures for the fidelity critics force it off
## (Game.capture_name set) unless `--hand-pickup` asks for it. VR only (tests / captures: force_active).
## Cost: idle, two grip reads per physics step; holding, one body's velocities; a fast thrown body, its sweep's cells
## and the peds' capsules.

const GRIP_ON := 0.6
const GRIP_OFF := 0.35
const GRIP_PRE := 0.15              ## the grip starting to close: the prop's assets are asked for
const GRAB_R := 0.10                ## m from the grip pose's centre to the prop's bounds (INFERRED: a palm's reach)
const PRE_R := 0.25
const LIFT_KG := 25.0               ## INFERRED: heavier props are dragged, not lifted
const CARRY_GAIN_LIGHT := 1.0       ## the share of the gap to the hand closed per step: <= 5 kg
const CARRY_GAIN_HEAVY := 0.35      ## at LIFT_KG (INFERRED: a heavy box lags the hand)
const CARRY_LIGHT_KG := 5.0
const CARRY_MAX_MS := 25.0
const CARRY_MAX_RADS := 30.0
const LOSE_M := 0.35
const LOSE_S := 0.15
const DRAG_K := 2500.0              ## N/m (INFERRED)
const PULL_MAX_N := 1200.0          ## INFERRED: a person's hard pull
const DRAG_LOSE_M := 0.8
const THROW_S := 0.06               ## the release velocity: the hand's over this window (~4 frames at 72 Hz)
const THROW_GAIN := 1.0
const THROW_MAX_MS := 30.0
const THROW_MAX_RADS := 25.0
const SWEEP_MS := 2.0
const PED_HIT_MS := 3.0             ## INFERRED
const PED_HIT_KGMS := 6.0           ## INFERRED: mass x speed (a 2 kg cone at 3 m/s)
const PED_BOUNCE := 0.3
const THROWN_S := 3.0
const MAX_TRACKED := 4
const IMPACT_MS := 1.5              ## a held prop's contact at this speed or more: a pulse
const HIST := 8
const STICK_STILL := 0.5            ## the left hand takes nothing while the left stick moves the player (it sprints)

static var enabled := true
## a hand holding a prop (read by Melee, PlayerWeapons, PhysicalReloadRig, Player through left_hand_busy)
static var busy_left := false
static var busy_right := false
const BUSY_META: Array[StringName] = [&"qc_hand_busy_left", &"qc_hand_busy_right"]

var props: BreakableProps
var weapons: Node                   ## PlayerWeapons (its player: hands, body, seated; its held weapon, reload rig, melee)
var player: Node3D
var left_hand: Node3D
var right_hand: Node3D
## VR only; tests and captures set it
var force_active := false
var stats := {"grabs": 0, "throws": 0, "drops": 0, "passes": 0, "lookups": 0, "ped_hits": 0, "knocks": 0, "slips": 0,
	"step_us_max": 0, "step_us_last": 0, "impacts": 0}
var events: Array = []

class Grab:
	var st: BreakableProps.PropState
	var body: RigidBody3D
	var rel := Transform3D()        ## the body in the hand's frame at the grab
	var anchor := Vector3.ZERO      ## heavy: the grab point in the body's frame
	var heavy := false
	var lose_t := 0.0
	var gain := 1.0

var _grab: Array = [null, null]     ## [left, right] Grab
var _down: Array = [false, false]
var _pre: Array = [false, false]
var _hist: Array = [[], []]         ## per hand [[t, Transform3D]], newest last
var _clock := 0.0
var _tracked: Array = []            ## [{body, st, t, prev, hits}] held or thrown bodies followed for sweeps / peds

static func attach(w: Node) -> HandPickup:
	var h := HandPickup.new()
	h.name = "HandPickup"
	h.weapons = w
	w.add_child(h)
	return h

## The mode from the launch arguments: on unless `--no-hand-pickup`; off in captures (fidelity critics) unless
## `--hand-pickup`.
static func init_from_args(args: PackedStringArray, capture_name := "") -> void:
	var on := not "--no-hand-pickup" in args
	if capture_name != "" and not "--hand-pickup" in args:
		on = false
	set_enabled(on)

## The pause row's live hook (QuestPrefs.apply_live): the hands let go on their next step.
static func set_enabled(on: bool) -> void:
	Engine.set_meta(&"qc_hand_pickup", on)
	if on == enabled:
		return
	enabled = on
	print("[props] hand pickup %s" % ("on" if on else "off"))

func _ready() -> void:
	process_physics_priority = 13   # (after BreakableProps, 12)

func _player() -> Node3D:
	if player == null and weapons != null:
		player = weapons.get("player")
	return player

func _hand(i: int) -> Node3D:
	if i == 0:
		if left_hand == null and _player() != null:
			left_hand = player.get("left_hand")
		return left_hand
	if right_hand == null and _player() != null:
		right_hand = player.get("right_hand")
	return right_hand

func _props() -> BreakableProps:
	if (props == null or not is_instance_valid(props)) and is_inside_tree():
		props = get_tree().get_first_node_in_group(BreakableProps.GROUP) as BreakableProps
	return props

func holding(i: int) -> bool:
	return _grab[i] != null

func held_body(i: int) -> RigidBody3D:
	return (_grab[i] as Grab).body if _grab[i] != null else null

func tracked_count() -> int:
	return _tracked.size()

## The hand's grip pose (world): the body's grip pose of the controller, else the node itself.
func hand_xf(i: int) -> Variant:
	var c := _hand(i)
	if c == null or not c.is_inside_tree():
		return null
	if c is XRController3D and not (c as XRController3D).get_has_tracking_data():
		return null
	var b = _player().get("body") if _player() != null else null
	if b != null and is_instance_valid(b) and b.has_method("grip_pose"):
		var g: Variant = b.grip_pose(c)
		if g is Transform3D:
			return g
	return c.global_transform

func _grip(i: int) -> float:
	var c := _hand(i)
	if c == null:
		return 0.0
	if c is XRController3D:
		return (c as XRController3D).get_float(&"grip")
	return float(c.get_meta("grip", 0.0))

var _game: Node
func _active() -> bool:
	if not enabled:
		return false
	if force_active:
		return true
	if _game == null and is_inside_tree():
		_game = get_node_or_null(^"/root/Game")   # (the autoload by path: no compile dependency on it)
	return _game != null and bool(_game.get("is_xr"))

## Nothing in a vehicle, the pause menu, a cutscene or the death camera.
func _blocked() -> bool:
	var p := _player()
	if p != null and (bool(p.get("seated")) or bool(p.get("frozen"))):
		return true
	if get_tree().paused or FrontendState.gameplay_input_blocked():
		return true
	return false

## May hand `i` take a prop now (the weapons' claims on it).
func _may_grab(i: int, at: Vector3) -> bool:
	if weapons == null:
		return true
	if i == 1:
		# (the right hand holds the weapon; the grip is the weapon wheel / quick switch while one is out or the wheel is open)
		return weapons.get("held") == null and not bool(weapons.get("wheel_open"))
	# (the left grip sprints while the left stick moves the player: a hand brushing a bin at a run does not take it)
	var lc := _hand(0)
	if lc is XRController3D and (lc as XRController3D).get_vector2(&"primary").length() > STICK_STILL:
		return false
	var rig = weapons.get("reload_rig")
	if rig != null and is_instance_valid(rig):
		if rig.left_busy():
			return false
		if rig.active() and rig.in_grab_zone(at):
			return false   # (the magazine pouch has the left grip)
	return true

## The grip of hand `i` closing (PlayerWeapons calls it on the right grip's press, so a press that takes a prop does
## not open the weapon wheel; the physics step polls both grips too). True when the hand holds a prop after it.
func press(i: int) -> bool:
	if _down[i]:
		return holding(i)
	_down[i] = true
	if not _active() or _blocked() or holding(i):
		return holding(i)
	var x: Variant = hand_xf(i)
	if not (x is Transform3D):
		return false
	var hx: Transform3D = x
	if not _may_grab(i, hx.origin):
		return false
	# the other hand's prop first (passing it over)
	var o := 1 - i
	if _grab[o] != null and _props() != null:
		var og: Grab = _grab[o]
		if is_instance_valid(og.body) and BreakableProps._dist_doc(props._arch.get(og.st.arch, {}), og.body.global_transform, hx.origin) <= GRAB_R:
			_grab[o] = null
			_set_busy(o, false)
			_take(i, og.st, hx, float(og.body.mass))
			stats["passes"] += 1
			events.append("pass")
			return true
	var bp := _props()
	if bp == null:
		return false
	stats["lookups"] += 1
	var c := bp.hand_find(hx.origin, GRAB_R)
	if c.is_empty():
		return false
	var st := bp.hand_take(c)
	if st == null or st.body == null:
		return false
	_take(i, st, hx, float(c.get("mass", st.body.mass)))
	stats["grabs"] += 1
	events.append("grab")
	return true

func _take(i: int, st: BreakableProps.PropState, hx: Transform3D, mass: float) -> void:
	var g := Grab.new()
	g.st = st
	g.body = st.body
	g.heavy = mass > LIFT_KG
	g.rel = hx.affine_inverse() * st.body.global_transform
	g.anchor = st.body.global_transform.affine_inverse() * hx.origin
	g.gain = lerpf(CARRY_GAIN_LIGHT, CARRY_GAIN_HEAVY, clampf((mass - CARRY_LIGHT_KG) / (LIFT_KG - CARRY_LIGHT_KG), 0.0, 1.0))
	st.held = true
	if not g.heavy:
		g.body.gravity_scale = 0.0
	g.body.sleeping = false
	g.body.contact_monitor = true
	g.body.max_contacts_reported = 2
	var cb := _on_contact.bind(i, g)
	if not g.body.body_entered.is_connected(cb):
		g.body.body_entered.connect(cb)
	g.body.set_meta(&"qc_hand_contact", cb)
	var p := _player()
	if p is CollisionObject3D:
		g.body.add_collision_exception_with(p)
	_grab[i] = g
	_hist[i] = [[_clock, hx]]
	_set_busy(i, true)
	_track(g.body, st)
	_pulse(i, clampf(0.3 + mass / 60.0, 0.3, 0.9), 0.05)

func _set_busy(i: int, on: bool) -> void:
	# (also as Engine metas: PhysicalReloadRig and Melee read those, no class dependency on this script)
	Engine.set_meta(BUSY_META[i], on)
	if i == 0:
		busy_left = on
		var p := _player()
		if p != null and "left_hand_busy" in p:
			p.set("left_hand_busy", on or PhysicalReloadRig.left_busy_now)
	else:
		busy_right = on

## Hand `i` lets go: a light prop with the hand's velocity (a throw), a heavy one with its own.
func release(i: int, throw := true) -> void:
	var g: Grab = _grab[i]
	_grab[i] = null
	_set_busy(i, false)
	if g == null:
		return
	if is_instance_valid(g.body):
		g.body.gravity_scale = 1.0
		if g.body.has_meta(&"qc_hand_contact"):
			var cb: Callable = g.body.get_meta(&"qc_hand_contact")
			if g.body.body_entered.is_connected(cb):
				g.body.body_entered.disconnect(cb)
			g.body.remove_meta(&"qc_hand_contact")
		g.body.contact_monitor = false
		var p := _player()
		if p is CollisionObject3D:
			g.body.remove_collision_exception_with(p)
		if throw and not g.heavy:
			var v := hand_velocity(i)
			g.body.linear_velocity = (v[0] as Vector3).limit_length(THROW_MAX_MS) * THROW_GAIN
			g.body.angular_velocity = (v[1] as Vector3).limit_length(THROW_MAX_RADS)
			if (v[0] as Vector3).length() > SWEEP_MS:
				stats["throws"] += 1
				events.append("throw")
			else:
				stats["drops"] += 1
				events.append("drop")
		else:
			stats["drops"] += 1
			events.append("drop")
		for t in _tracked:
			if t["body"] == g.body:
				t["t"] = 0.0   # (followed THROWN_S from the release)
	if props != null and is_instance_valid(props):
		props.hand_release(g.st)

## The hand's [linear, angular] velocity over the last THROW_S (the grip pose's samples; smoothed over the window).
func hand_velocity(i: int) -> Array:
	var h: Array = _hist[i]
	if h.size() < 2:
		return [Vector3.ZERO, Vector3.ZERO]
	var last: Array = h[h.size() - 1]
	var first: Array = h[0]
	for k in range(h.size() - 2, -1, -1):
		first = h[k]
		if float(last[0]) - float(h[k][0]) >= THROW_S:
			break
	var dt := float(last[0]) - float(first[0])
	if dt <= 1e-5:
		return [Vector3.ZERO, Vector3.ZERO]
	var a: Transform3D = first[1]
	var b: Transform3D = last[1]
	var v := (b.origin - a.origin) / dt
	var q := (b.basis.orthonormalized().get_rotation_quaternion() * a.basis.orthonormalized().get_rotation_quaternion().inverse()).normalized()
	var w := Vector3.ZERO
	if absf(q.w) < 0.99999:
		var ang := 2.0 * acos(clampf(absf(q.w), -1.0, 1.0))
		var ax := Vector3(q.x, q.y, q.z).normalized() * (1.0 if q.w >= 0.0 else -1.0)
		w = ax * ang / dt
	return [v, w]

func release_all(throw := false) -> void:
	for i in 2:
		if _grab[i] != null:
			release(i, throw)

func _exit_tree() -> void:
	release_all()
	_set_busy(0, false)
	_set_busy(1, false)

func _physics_process(dt: float) -> void:
	if dt <= 0.0:
		return
	var idle := _grab[0] == null and _grab[1] == null and _tracked.is_empty()
	if not _active() or _blocked():
		if not idle:
			release_all()
			_tracked.clear()
		_down[0] = false
		_down[1] = false
		_pre[0] = false
		_pre[1] = false
		return
	_clock += dt
	if idle:
		# (the idle cost: the two grips read)
		for i in 2:
			_poll_grip(i)
		return
	var t0 := Time.get_ticks_usec()
	for i in 2:
		_poll_grip(i)
		if _grab[i] != null:
			_carry(i, dt)
	_follow(dt)
	var us := Time.get_ticks_usec() - t0
	stats["step_us_last"] = us
	stats["step_us_max"] = maxi(int(stats["step_us_max"]), us)
	FrameProbe.add("props.hands", us)

func _poll_grip(i: int) -> void:
	var g := _grip(i)
	if _grab[i] != null or _down[i]:
		var x: Variant = hand_xf(i)
		if x is Transform3D:
			var h: Array = _hist[i]
			h.append([_clock, x])
			if h.size() > HIST:
				h.pop_front()
	if g > GRIP_ON:
		if not _down[i]:
			press(i)
	elif g < GRIP_OFF:
		if _down[i] and _grab[i] != null:
			release(i)
		_down[i] = false
		if g < GRIP_PRE * 0.5:
			_pre[i] = false
	if g > GRIP_PRE and not _pre[i] and not _down[i] and _grab[i] == null:
		_pre[i] = true
		var x: Variant = hand_xf(i)
		var bp := _props()
		if x is Transform3D and bp != null and _may_grab(i, (x as Transform3D).origin):
			stats["lookups"] += 1
			bp.hand_prefetch(bp.hand_find((x as Transform3D).origin, PRE_R))

## The held body towards the hand: light, its velocity set to reach the hand's pose; heavy, a spring at the grab point.
func _carry(i: int, dt: float) -> void:
	var g: Grab = _grab[i]
	if not is_instance_valid(g.body) or g.st.body != g.body:
		_grab[i] = null   # (put back meanwhile: BreakableProps' restore)
		_set_busy(i, false)
		return
	var x: Variant = hand_xf(i)
	if not (x is Transform3D):
		return
	var hx: Transform3D = x
	var b := g.body
	if g.heavy:
		var at := b.global_transform * g.anchor
		var gap := hx.origin - at
		if gap.length() > DRAG_LOSE_M:
			stats["slips"] += 1
			events.append("slip")
			release(i, false)
			return
		var r := at - b.global_position
		var va := b.linear_velocity + b.angular_velocity.cross(r)
		var c := 2.0 * sqrt(DRAG_K * b.mass)
		var f := (gap * DRAG_K - va * c).limit_length(PULL_MAX_N)
		f.y = minf(f.y, LIFT_KG * 9.8)   # (never lifted: at most what lifts LIFT_KG, enough to tip a light end)
		b.apply_force(f, r)
		return
	var target := hx * g.rel
	var d := target.origin - b.global_position
	if d.length() > LOSE_M:
		g.lose_t += dt
		if g.lose_t > LOSE_S:
			stats["slips"] += 1
			events.append("slip")
			release(i, false)
			return
	else:
		g.lose_t = 0.0
	b.linear_velocity = (d / dt * g.gain).limit_length(CARRY_MAX_MS)
	var q := (target.basis.orthonormalized().get_rotation_quaternion() * b.global_basis.orthonormalized().get_rotation_quaternion().inverse()).normalized()
	var w := Vector3.ZERO
	if absf(q.w) < 0.99999:
		var ang := 2.0 * acos(clampf(absf(q.w), -1.0, 1.0))
		w = Vector3(q.x, q.y, q.z).normalized() * (1.0 if q.w >= 0.0 else -1.0) * ang / dt * g.gain
	b.angular_velocity = w.limit_length(CARRY_MAX_RADS)

func _track(body: RigidBody3D, st: BreakableProps.PropState) -> void:
	for t in _tracked:
		if t["body"] == body:
			return
	_tracked.append({"body": body, "st": st, "t": 0.0, "prev": body.global_position, "hits": {}})
	while _tracked.size() > MAX_TRACKED:
		var drop := -1
		for k in _tracked.size():
			if not (_tracked[k]["st"] as BreakableProps.PropState).held:
				drop = k
				break
		if drop < 0:
			break
		_tracked.remove_at(drop)

## Held and thrown bodies: the props they knock, the peds they strike. A thrown one is followed THROWN_S, or until slow.
func _follow(dt: float) -> void:
	for k in range(_tracked.size() - 1, -1, -1):
		var t: Dictionary = _tracked[k]
		var st: BreakableProps.PropState = t["st"]
		if not is_instance_valid(t["body"]) or st.body != t["body"]:
			_tracked.remove_at(k)   # (put back meanwhile: BreakableProps' restore)
			continue
		var b: RigidBody3D = t["body"]
		var held := st.held
		if not held:
			t["t"] = float(t["t"]) + dt
			if float(t["t"]) > THROWN_S or (float(t["t"]) > 0.3 and b.linear_velocity.length() < 0.5):
				_tracked.remove_at(k)
				continue
		var prev: Vector3 = t["prev"]
		var now := b.global_position
		t["prev"] = now
		var spd := b.linear_velocity.length()
		if spd < SWEEP_MS or props == null or not is_instance_valid(props):
			continue
		var n := props.hand_sweep(b, st, dt)
		if n > 0:
			stats["knocks"] += n
			events.append("knock")
			_impact_pulse(b, spd)
		if spd >= PED_HIT_MS and b.mass * spd >= PED_HIT_KGMS:
			_ped_check(t, b, prev, now)

func _ped_check(t: Dictionary, b: RigidBody3D, a: Vector3, c: Vector3) -> void:
	var seg := c - a
	var len := seg.length()
	if len < 1e-4:
		return
	var dir := seg / len
	var tree := get_tree()
	var r := CombatHits.PED_RADIUS + 0.15
	var hits: Dictionary = t["hits"]
	for p in CombatHits._peds(tree):
		if not is_instance_valid(p) or not (p as Node3D).visible or (p as Node).get_meta("qc_dead", false):
			continue
		var pid := (p as Node).get_instance_id()
		if hits.has(pid):
			continue
		var feet := (p as Node3D).global_position
		if feet.distance_squared_to(c) > 9.0:
			continue
		var th := CombatHits._ray_capsule(a, dir, feet, r, CombatHits.PED_HEIGHT)
		if th < 0.0 or th > len + 0.05:
			continue
		hits[pid] = true
		stats["ped_hits"] += 1
		events.append("ped")
		var at := a + dir * th
		var m = weapons.get("melee") if weapons != null else null
		if m != null and is_instance_valid(m) and m.has_method("strike"):
			m.strike(WeaponData.UNARMED, p, at, dir)
		# (it bounces off the ped: the ped carries no body for it)
		var v := b.linear_velocity
		b.linear_velocity = Vector3(-v.x, v.y, -v.z) * PED_BOUNCE
		_impact_pulse(b, v.length())
		return

func _on_contact(other: Node, i: int, g: Grab) -> void:
	if _grab[i] != g or not is_instance_valid(g.body):
		return
	var spd := g.body.linear_velocity.length()
	if spd >= IMPACT_MS:
		stats["impacts"] += 1
		_pulse(i, clampf(spd / 8.0, 0.2, 1.0), 0.04)
		if props != null and is_instance_valid(props):
			props.impact_sound(props._arch.get(g.st.arch, {}), g.body.global_position, -6.0)

func _impact_pulse(b: RigidBody3D, spd: float) -> void:
	for i in 2:
		if _grab[i] != null and (_grab[i] as Grab).body == b:
			_pulse(i, clampf(spd / 8.0, 0.2, 1.0), 0.05)

func _pulse(i: int, amp: float, secs: float) -> void:
	var c := _hand(i)
	if c is XRController3D:
		(c as XRController3D).trigger_haptic_pulse("haptic", 0.0, amp, secs, 0.0)
	elif c != null:
		c.set_meta("pulse", amp)   # (tests)
