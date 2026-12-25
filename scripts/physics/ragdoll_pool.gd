class_name RagdollPool
extends Node
## The live ragdolls (world physics round budget): at most MAX_LIVE simulate at once; a new one past the cap
## settles the oldest at once (a dead body's pose freezes, a live ped gets up). Peds beyond NEAR_M of the camera
## keep the game's clip falls (CombatDeath's dam_ko clips): `wants` says no. Lives under the scene's root
## (`ensure`), one per tree.
##
##   if RagdollPool.wants(ped): RagdollPool.of(node).kill(ped, vel, hit_vel, at, top)

##
## WHO HAS A PERSON (round 3, 12-24). From the hit (a bullet, a car, a blast) to the hand-back a person belongs to this pool and
## to nobody else: while it waits for its ragdoll, staggers, falls, lies and gets up. That is `holds(ped)`: its state is
## PedImpacts.KNOCKED, and only the pool (and PedImpacts / TrafficKnock for a car's hit, through `knock`) writes that state.
## Whoever drives people (PedPopulation, PedReactions, PedCombat, PoliceDispatch) leaves one alone that is held; who wants
## something of it afterwards says so with `then` (a flight) or by its own list (PedCombat's writhe and fights,
## PedReactions.active) and gets it at the one hand-back (`hand_back`). `forget` ends all of it at once, without a hand-back:
## the ped is released to a pool of peds or dies another way before its ragdoll is there.
## The record is the ped's own meta "qc_held" {prev, source, fighter, then}: it goes with the ped.

const MAX_LIVE := 4
const NEAR_M := 25.0
## a corpse stays this long after its fall (CombatDeath.LINGER), then is removed
const LINGER := 30.0

static var _inst: RagdollPool
static var enabled := OS.get_environment("QC_RAGDOLL") != "0"

var live: Array[PedRagdoll] = []
var camera: Camera3D
var stats := {"started": 0, "frozen_early": 0, "got_up": 0, "deaths": 0, "max_live": 0}

static func of(n: Node) -> RagdollPool:
	if _inst != null and is_instance_valid(_inst):
		return _inst
	_inst = RagdollPool.new()
	_inst.name = "RagdollPool"
	var root := n.get_tree().root
	root.add_child(_inst)
	return _inst

## A ragdoll for this ped at its distance (data exported, near the camera, not one already).
static func wants(ped: Node3D) -> bool:
	if not enabled or not (ped is AmbientPed) or not PedRagdoll.available():
		return false
	if (ped as AmbientPed).skeleton == null or ped.has_node("PedRagdoll"):
		return false
	if AmbientAnimals.of_ped(ped):
		return false   # (animals round: the ragdoll data is the people's skeleton's; animals use their dying clips)
	if ShotTuning.on and _inst != null and is_instance_valid(_inst) and not _inst.room():
		return false   # (round 3: all in use, none that can go without a jump: the clips. Before, the oldest froze in the air)
	var vp := ped.get_viewport() if ped.is_inside_tree() else null
	var cam := vp.get_camera_3d() if vp != null else null
	return cam == null or cam.global_position.distance_to(ped.global_position) < NEAR_M

func _live_prune() -> void:
	for i in range(live.size() - 1, -1, -1):
		if not is_instance_valid(live[i]) or not live[i].is_live():
			live.remove_at(i)

## One more can simulate: a free place, or a ragdoll that can go without a jump (_spare_one).
func room() -> bool:
	_live_prune()
	return live.size() + _shot_queue.size() + _queue.size() < MAX_LIVE or _spare_one() != null

static func holds(ped: Node) -> bool:
	return ped is AmbientPed and (ped as AmbientPed).state == PedImpacts.KNOCKED

## In a queue for its ragdoll (a step or two).
static func waits(ped: Node) -> bool:
	return _inst != null and is_instance_valid(_inst) and _inst._shot_queue.has(ped)

## The pool has it from now on. `prev`: the state it is to have back (its own now, or the one kept since the first hit).
static func _hold(ped: AmbientPed, source: Vector3, fighter: bool) -> void:
	var h: Dictionary = ped.get_meta("qc_held", {})
	if not holds(ped) or h.is_empty():
		h = {"prev": ped.state if not holds(ped) else AmbientPed.WANDER, "then": Callable()}
	h["source"] = source
	h["fighter"] = fighter or bool(h.get("fighter", false))
	ped.set_meta("qc_held", h)
	ped.state = PedImpacts.KNOCKED
	ped.set_collider(false)

## What is to be done with a held one once it is up (a flight): the last word counts. False: nobody has it, do it now.
static func then(ped: AmbientPed, what: Callable) -> bool:
	if not holds(ped):
		return false
	var h: Dictionary = ped.get_meta("qc_held", {"prev": AmbientPed.WANDER, "source": ped.global_position, "fighter": false})
	h["then"] = what
	ped.set_meta("qc_held", h)
	return true

## The hand-back of a living one, by whoever's hold ends (a shot's, a car's, a rider's): true when somebody has it now (a
## writhe, what was left with `then`, its own flight, its fight); false: the caller's own rule for it.
static func hand_back(ped: AmbientPed) -> bool:
	if not holds(ped):
		return true
	var h: Dictionary = ped.get_meta("qc_held", {})
	if ped.has_meta("qc_held"):
		ped.remove_meta("qc_held")
	ped.state = PedReactions.REACT
	var pc: PedCombat = PedCombat.of(ped) if PedCombat.exists() else null
	if pc != null and pc.is_writhing(ped):
		pc.writhe_on(ped)
		return true
	var what: Callable = h.get("then", Callable())
	if what.is_valid():
		what.call()
		return true
	if ped.is_in_group("qc_police") or pc != null and pc.is_fighting(ped):
		return true   # (its dispatch, its fight go on from here)
	if int(h.get("prev", -1)) == PedReactions.REACT:
		return not PedReactions.exists() or PedReactions.of(ped).resume(ped, h.get("source", ped.global_position))
	return false

## Out of the pool's hands at once, nothing called: its ragdoll gone, its place in the queues too.
static func forget(ped: Node) -> void:
	if not ped is AmbientPed:
		return
	var p := ped as AmbientPed
	if _inst != null and is_instance_valid(_inst):
		_inst._shot_queue.erase(p)
		for i in range(_inst._queue.size() - 1, -1, -1):
			if not is_instance_valid(_inst._queue[i][0]) or _inst._queue[i][0] == p:
				_inst._queue.remove_at(i)
	var r := p.get_node_or_null("PedRagdoll") as PedRagdoll
	if r != null:
		r.take_away()
	if holds(p):
		var h: Dictionary = p.get_meta("qc_held", {})
		p.state = int(h.get("prev", AmbientPed.WANDER))
	if p.has_meta("qc_held"):
		p.remove_meta("qc_held")

## Makes room for one more (the oldest settles at once) and builds the ped's ragdoll.
func acquire(ped: AmbientPed) -> PedRagdoll:
	_live_prune()
	var had := ped.get_node_or_null("PedRagdoll") as PedRagdoll
	if had != null and ShotTuning.on:
		had.take_away()   # (never two on one skeleton)
	if ShotTuning.on and live.size() >= MAX_LIVE:
		var v := _spare_one()   # (the one that is least missed goes first)
		if v != null:
			live.erase(v)
			live.push_front(v)
	while live.size() >= MAX_LIVE:
		var old: PedRagdoll = live.pop_front()
		stats["frozen_early"] += 1
		if old.dead:
			old.freeze()
		elif old.brain != null and old.brain.phase != ShotReact.Phase.FALL:
			old.brain.stand()
		else:
			old._begin_getup()
	var r := PedRagdoll.new()
	r.name = "PedRagdoll"
	r.process_mode = Node.PROCESS_MODE_ALWAYS
	ped.add_child(r)
	if not r.build(ped):
		r.queue_free()
		return null
	live.append(r)
	stats["started"] += 1
	stats["max_live"] = maxi(int(stats["max_live"]), live.size())
	r.finished.connect(_on_finished)
	return r

func _on_finished(ped: AmbientPed, alive: bool) -> void:
	_live_prune()
	if alive:
		stats["got_up"] += 1

## A death as a passive ragdoll: the ped leaves its population (as CombatDeath.kill), its bodies take the hit,
## and the corpse is removed after LINGER. False when no ragdoll could be made (the caller falls back to the clips).
func kill(ped: AmbientPed, vel: Vector3, hit_vel: Vector3, at: Vector3, top: float, spin := Vector3.ZERO) -> bool:
	if ped.get_meta("qc_dead", false):
		return false
	if not start_dead(ped, vel, hit_vel, at, top, spin):
		return false
	ped.set_meta("qc_dead", true)
	var pop := ped.get_parent()
	if pop is PedPopulation:
		(pop as PedPopulation).peds.erase(ped)
	ped.set_collider(false)
	return true

## One ragdoll build a physics step (1-1.4 ms each on the desktop proxy): further deaths of the same step start in
## the next ones (the body keeps its last pose a step or two). [ped, vel, hit_vel, at, top, spin]
var _queue: Array = []
var _built_frame := -1

func _physics_process(_dt: float) -> void:
	while not _shot_queue.is_empty():
		if _shot_step():
			return
	while not _queue.is_empty():
		var q: Array = _queue.pop_front()
		if is_instance_valid(q[0]) and not (q[0] as Node).is_queued_for_deletion():
			_start_dead_now(q[0], q[1], q[2], q[3], q[4], q[5])
			return
	# (Jolt round 2) a step with no ragdoll built: one spare body set made ahead of the next hit (PedRagdoll.prepare_spare)
	if _built_frame != Engine.get_physics_frames():
		PedRagdoll.prepare_spare()

## The ragdoll part of a death whose bookkeeping the caller did (CombatDeath.kill for a blast).
func start_dead(ped: AmbientPed, vel: Vector3, hit_vel: Vector3, at: Vector3, top: float, spin := Vector3.ZERO) -> bool:
	_shot_queue.erase(ped)
	var f := Engine.get_physics_frames()
	if f == _built_frame:
		ped.detach_prop()
		ped.process_mode = Node.PROCESS_MODE_INHERIT
		_queue.append([ped, vel, hit_vel, at, top, spin])
		return true
	_built_frame = f
	return _start_dead_now(ped, vel, hit_vel, at, top, spin)

## (Jolt round 2) each death's ragdoll cost on the main thread (us: [total, build, start]), the latest 32
static var start_costs: Array = []
func _start_dead_now(ped: AmbientPed, vel: Vector3, hit_vel: Vector3, at: Vector3, top: float, spin: Vector3) -> bool:
	var t0 := Time.get_ticks_usec()
	var r := acquire(ped)
	if r == null:
		return false
	ped.detach_prop()
	ped.process_mode = Node.PROCESS_MODE_INHERIT
	r.dead = true
	r.start(PedRagdoll.Mode.PASSIVE, vel, hit_vel, at, top, spin)
	start_costs.append([Time.get_ticks_usec() - t0, PedRagdoll.build_us_last, PedRagdoll.start_us_last, PedRagdoll.build_parts_us])
	if start_costs.size() > 32:
		start_costs.pop_front()
	stats["deaths"] += 1
	_linger(ped)
	return true

## A conscious hit: the ped stumbles (ACTIVE, tracking `clip` of `dict`), and falls after `fall_after` s (-1: keeps
## its balance), then gets up. `on_done(ped, alive)` when the population may have it back.
func knock(ped: AmbientPed, dict_name: String, clip: String, vel: Vector3, hit_vel: Vector3, at: Vector3, top: float,
		fall_after: float, on_done: Callable = Callable(), radial := 0.0) -> PedRagdoll:
	var r := acquire(ped)
	if r == null:
		return null
	r.fall_after = fall_after
	if not r.track(dict_name, clip):
		r.fall_after = 0.0   # (no clip to track: limp at once)
	r.start(PedRagdoll.Mode.ACTIVE, vel, hit_vel, at, top, Vector3.ZERO, radial)
	if on_done.is_valid():
		r.finished.connect(on_done)
	return r

## A shot that did not kill (CombatHits): the ped staggers (ACTIVE, the balance recovery whose side matches the
## shot, the struck part pushed at SHOT_PUSH m/s INFERRED), keeps its balance and reacts once it is steady again.
const SHOT_PUSH := 1.6
## (Jolt trial 12-08) the reach of a shot's push around the struck part (m, INFERRED)
const SHOT_RADIAL := 0.45
func shot_stagger(ped: AmbientPed, dir: Vector3, at: Vector3, source: Vector3) -> bool:
	if ped.state == PedImpacts.KNOCKED or ped.state == PedImpacts.DODGE or ped.get_meta("qc_dead", false):
		return false
	var push := Vector3(dir.x, 0.0, dir.z).normalized()
	var clip := PedImpacts.stagger_clip_for(ped, push)
	var prev := ped.state
	ped.state = PedImpacts.KNOCKED
	# (Jolt trial 12-08: the push on the struck part and what is near it; before, `at.y - 1.0` as a bumper's top
	# gave the legs the push in full and the chest none unless within 0.45 m: the feet swept along the shot)
	var radial := 0.0 if PedRagdoll.old_hits() else SHOT_RADIAL
	var r := knock(ped, PedImpacts.STAGGER_DICT, clip, Vector3.ZERO, push * SHOT_PUSH, at, at.y - 1.0, -1.0,
		func(p: AmbientPed, alive: bool) -> void:
			# (Jolt round 2: not a ped another state took meanwhile: the writhe, PedCombat.survived)
			if alive and is_instance_valid(p) and not p.get_meta("qc_dead", false) \
					and (p.state == PedImpacts.KNOCKED or PedRagdoll.old_hits()):
				if ShotTuning.on and hand_back(p):
					return
				p.state = AmbientPed.WANDER
				p.play("loco", "", "idle", 0.2)
				if PedReactions.exists():
					PedReactions.of(p).ped_hit(p, source, false), radial)
	if r == null:
		ped.state = prev
		return false
	return true

## (Jolt trial 12-08; QC_OLD_RAGDOLL_HITS=1: none of these) bullets and ragdolls.
## A shot into a ped whose ragdoll runs (staggering, falling, a body still settling): the struck body takes the
## bullet's push (SHOT_PUSH along the shot). False when it has no live ragdoll.
func shot_live(ped: AmbientPed, dir: Vector3, at: Vector3) -> bool:
	var r := ped.get_node_or_null("PedRagdoll") as PedRagdoll
	if r == null or not r.is_live():
		return false
	r.push_at(at, dir.normalized() * SHOT_PUSH, SHOT_RADIAL)
	return true

## A lethal shot (CombatDeath.kill with the hit's point), the death clip CombatDeath picked (`dict_name` / `clip`):
## the dying ped as an active ragdoll whose muscles track the clip while its support lets go (SHOT_DEATH_HOLD s, then
## limp: PedRagdoll's fall), the struck part pushed; it lies where the physics leaves it and freezes as a corpse.
## The ped's bookkeeping (qc_dead, the population) is the caller's. False when no ragdoll could be made.
const SHOT_DEATH_HOLD := 0.2   ## INFERRED: the balance lets go this soon after a lethal hit
func shot_death(ped: AmbientPed, dir: Vector3, at: Vector3, dict_name: String, clip: String) -> bool:
	if Engine.get_physics_frames() == _built_frame:
		return false   # (one build a step: the caller's clip death instead)
	_built_frame = Engine.get_physics_frames()
	var r := acquire(ped)
	if r == null:
		return false
	ped.detach_prop()
	ped.process_mode = Node.PROCESS_MODE_INHERIT
	ped.state = PedImpacts.KNOCKED
	r.dead = true
	r.fall_after = SHOT_DEATH_HOLD
	if dict_name == "" or not r.track(dict_name, clip):
		r.fall_after = 0.0
	var push := Vector3(dir.x, 0.0, dir.z).normalized() * SHOT_PUSH * 1.5
	r.start(PedRagdoll.Mode.ACTIVE, Vector3.ZERO, push, at, at.y - 1.0, Vector3.ZERO, SHOT_RADIAL)
	stats["deaths"] += 1
	_linger(ped)
	return true

## (shot reactions 12-24; QC_OLD_SHOT_REACT=1: none of it) A bullet into a person near the camera, dead or alive: its
## ragdoll with a ShotReact on it (made at the first hit, one build a physics step: a second ped hit in the same step
## waits for the next, its bullets kept).
var _shot_queue: Dictionary = {}   ## AmbientPed -> [Array of hit() arguments, source, fighter]

## The ped a shot can make react that way (`wants`, or one whose shot ragdoll runs already).
static func can_shot(ped: Node3D) -> bool:
	if not ShotTuning.on or not enabled or not (ped is AmbientPed) or not PedRagdoll.available():
		return false
	var p := ped as AmbientPed
	if p.skeleton == null or p.state == AmbientPed.DRIVER or AmbientAnimals.of_ped(p) or p.get_parent() is VehicleBody3D:
		return false
	var up: Node = p.get_parent()
	while up != null:
		if up is GtaVehicle:
			return false   # (in a seat: the seat's own clips)
		up = up.get_parent()
	if p.has_node("PedRagdoll") or waits(p):   # (waiting: its place is counted already; room() took it for another's)
		return true
	return wants(p)

## A live ragdoll that can go without a jump: a body lying nearly still, or a ped steady on its feet. null: none.
func _spare_one() -> PedRagdoll:
	for r in live:
		if r.brain != null and r.brain.phase == ShotReact.Phase.SETTLE:
			return r
	for r in live:
		if (r.brain == null or r.brain.phase == ShotReact.Phase.FALL) and r.t > 0.6 and r.root_centre().y - r.ped.global_position.y < 0.3:
			return r
	return null

## `fighter`: it goes back to its fight / its beat when it is steady (PedCombat's fighters, the officers); others flee
## (PedReactions' EVENT_DAMAGE). `now`: built in this step even if another was. False when there is no ragdoll for it.
func shot(ped: AmbientPed, dir: Vector3, at: Vector3, part: String, info: Dictionary, kills: bool, source: Vector3,
		fighter := false, now := false) -> bool:
	if _shot_queue.has(ped):
		var q: Array = _shot_queue[ped]
		(q[0] as Array).append([part, dir, at, info, kills])
		if now:
			# (round 3: what follows in this step needs its ragdoll: the writhe it falls into. A death waits its step or two in the queue)
			_shot_queue.erase(ped)
			return _shot_start(ped, q[0], q[1], q[2])
		return true
	var r := ped.get_node_or_null("PedRagdoll") as PedRagdoll
	if r != null and r.sim != null and (r.brain != null or r.is_live()):
		if r.brain != null:
			r.brain.hit(part, dir, at, info, kills)
		else:
			# a ragdoll of another kind (a car's hit, a blast): the bullet's push on its bodies
			if kills:
				r.die()
			r.push_at(at, dir.normalized() * clampf(float(info.get("force_hit_ped", 100.0)) / 60.0, 0.5, 4.0), SHOT_RADIAL)
		if kills:
			_linger(ped)
		return true
	if r != null and r.dead:
		return false
	if not room():
		return false   # (four bodies in the air already: the game's clips for this one; one getting up gets up)
	if r != null:
		# getting up, or a car's stumble blending back: a new ragdoll from the pose as it is drawn. (Round 3: it stays the
		# pool's. Before, it was handed back first: it took flight, and the new ragdoll began at the run's speed)
		r.take_away(true)
	_hold(ped, source, fighter)
	if Engine.get_physics_frames() == _built_frame and not now:
		_shot_queue[ped] = [[[part, dir, at, info, kills]], source, fighter]
		return true
	return _shot_start(ped, [[part, dir, at, info, kills]], source, fighter)

func _shot_step() -> bool:
	var ped = _shot_queue.keys()[0]
	var q: Array = _shot_queue[ped]
	_shot_queue.erase(ped)
	if not is_instance_valid(ped) or (ped as Node).is_queued_for_deletion() or (ped as Node).has_node("PedRagdoll") \
			or (ped as Node).has_node("DeathDriver"):
		return false
	if (ped as Node).get_meta("qc_dead", false) and not (q[0] as Array).any(func(h: Array) -> bool: return bool(h[4])):
		return false   # (dead by something else meanwhile)
	return _shot_start(ped, q[0], q[1], q[2])

static var shot_costs: Array = []   ## the last 32 starts (us: [total, build])

func _shot_start(ped: AmbientPed, hits: Array, source: Vector3, fighter: bool) -> bool:
	_built_frame = Engine.get_physics_frames()
	var t0 := Time.get_ticks_usec()
	var v0 := own_velocity(ped)
	_hold(ped, source, fighter)
	var r := acquire(ped)
	var s := ShotReact.attach(r, v0, fighter) if r != null else null
	if s == null:
		forget(ped)   # (no ragdoll for this skeleton: it is as it was)
		_live_prune()
		return false
	ped.detach_prop()
	ped.process_mode = Node.PROCESS_MODE_INHERIT
	r.finished.connect(_shot_done.bind(source))
	var kills := false
	for h: Array in hits:
		s.hit(h[0], h[1], h[2], h[3], h[4])
		kills = kills or bool(h[4])
	if kills:
		stats["deaths"] += 1
		_linger(ped)
	shot_costs.append([Time.get_ticks_usec() - t0, PedRagdoll.build_us_last])
	if shot_costs.size() > 32:
		shot_costs.pop_front()
	return true

func _shot_done(ped: AmbientPed, alive: bool, source: Vector3) -> void:
	if not alive or not is_instance_valid(ped) or ped.get_meta("qc_dead", false) or hand_back(ped):
		return
	# (nobody's: it takes the damage as the ped it was, PedReactions' EVENT_DAMAGE)
	ped.state = AmbientPed.WANDER
	ped.play("loco", "", "idle", 0.2)
	if PedReactions.exists():
		PedReactions.of(ped).ped_hit(ped, source, false)

## A ped's own velocity as its clip moves it (nobody keeps one): the movement clip it plays, along its facing.
static func own_velocity(p: AmbientPed) -> Vector3:
	if p.has_method("script_velocity"):
		return p.call("script_velocity")   # (a mission character: script_ped_body.gd)
	var c := p.clip
	if not c.begins_with("loco") and not "injured" in c or not p.player.is_playing():
		return Vector3.ZERO
	var n := c.get_file()
	if not n in ["walk", "run", "sprint"]:
		return Vector3.ZERO
	var v := PedCombat.injured_speed(n != "walk") if "injured" in c else p.speed_of("loco:%s/%s" % [p.movement_dict, n])
	if v <= 0.1 or v > 9.0:
		v = p.walk_speed if n == "walk" else 4.0
	return -p.global_basis.z.normalized() * v

func _linger(ped: AmbientPed) -> void:
	if ped.has_method("script_velocity"):   # (a mission character's body is its script's to remove)
		if not corpses.any(func(w: WeakRef) -> bool: return w.get_ref() == ped):
			corpses.append(weakref(ped))
		return
	var tw := ped.get_tree().create_timer(LINGER, false)
	var wped: WeakRef = weakref(ped)
	tw.timeout.connect(func() -> void:
		var q = wped.get_ref()
		if q != null:
			(q as Node).queue_free())
	corpses.append(wped)

## The bodies a bullet can still hit (dead peds with a ragdoll, live or frozen): CombatHits meets them by a capsule
## along the skeleton (pelvis to head).
var corpses: Array[WeakRef] = []
func corpse_list() -> Array:
	var out: Array = []
	for i in range(corpses.size() - 1, -1, -1):
		var p = corpses[i].get_ref()
		if p == null or not is_instance_valid(p) or (p as Node).is_queued_for_deletion():
			corpses.remove_at(i)
		elif (p as Node).has_node("PedRagdoll") or (p as Node).has_node("DeathDriver"):
			out.append(p)
	return out

## A bullet into a corpse: a body still simulating takes the push; a frozen one is made a ragdoll again from its
## pose (one build a physics step; the corpse within NEAR_M of the camera) and takes it: the body jerks and settles
## again, as the game's corpses do under fire. False when nothing moved.
func corpse_hit(ped: AmbientPed, dir: Vector3, at: Vector3, part := "", info := {}) -> bool:
	# (shot reactions 12-24: a dying body is still ShotReact's: the same shotgun shell's other pellets land here)
	var live_r := ped.get_node_or_null("PedRagdoll") as PedRagdoll
	if live_r != null and live_r.brain != null and live_r.is_live():
		live_r.brain.hit(part, dir, at, info, false)
		return true
	if shot_live(ped, dir, at):
		return true
	var old := ped.get_node_or_null("PedRagdoll") as PedRagdoll
	# (round 2: a body whose death was the game's clip, falling or lying: it goes on as a ragdoll from there. Not for the same
	# shell's other pellets)
	var drv := ped.get_node_or_null("DeathDriver") as CombatDeath.DeathDriver if old == null else null
	if drv != null and drv.t < 0.1:
		return false
	if drv == null and (old == null or old.mode != PedRagdoll.Mode.FROZEN) or Engine.get_physics_frames() == _built_frame:
		return false
	var vp := ped.get_viewport() if ped.is_inside_tree() else null
	var cam := vp.get_camera_3d() if vp != null else null
	if cam != null and cam.global_position.distance_to(ped.global_position) >= NEAR_M:
		return false
	if not room():
		return false   # (round 3: not at the cost of one still falling)
	_built_frame = Engine.get_physics_frames()
	var v := Vector3.ZERO
	if drv != null:
		v = drv.velocity()
		drv.left = 0.0   # (only its 30 s run on)
	else:
		ped.remove_child(old)
		old.queue_free()
	ped.process_mode = Node.PROCESS_MODE_INHERIT   # (off since it froze)
	var r := acquire(ped)
	if r == null:
		return false
	r.dead = true
	r.start(PedRagdoll.Mode.PASSIVE, v, v + dir.normalized() * SHOT_PUSH * 1.5, at, at.y - 1.0, Vector3.ZERO, SHOT_RADIAL)
	return true

func count_live() -> int:
	_live_prune()
	return live.size()
