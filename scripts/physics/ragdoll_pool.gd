class_name RagdollPool
extends Node
## The live ragdolls (world physics round budget): at most MAX_LIVE simulate at once; a new one past the cap
## settles the oldest at once (a dead body's pose freezes, a live ped gets up). Peds beyond NEAR_M of the camera
## keep the game's clip falls (CombatDeath's dam_ko clips): `wants` says no. Lives under the scene's root
## (`ensure`), one per tree.
##
##   if RagdollPool.wants(ped): RagdollPool.of(node).kill(ped, vel, hit_vel, at, top)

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
	var vp := ped.get_viewport() if ped.is_inside_tree() else null
	var cam := vp.get_camera_3d() if vp != null else null
	return cam == null or cam.global_position.distance_to(ped.global_position) < NEAR_M

func _live_prune() -> void:
	for i in range(live.size() - 1, -1, -1):
		if not is_instance_valid(live[i]) or not live[i].is_live():
			live.remove_at(i)

## Makes room for one more (the oldest settles at once) and builds the ped's ragdoll.
func acquire(ped: AmbientPed) -> PedRagdoll:
	_live_prune()
	while live.size() >= MAX_LIVE:
		var old: PedRagdoll = live.pop_front()
		stats["frozen_early"] += 1
		if old.dead:
			old.freeze()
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
	while not _queue.is_empty():
		var q: Array = _queue.pop_front()
		if is_instance_valid(q[0]) and not (q[0] as Node).is_queued_for_deletion():
			_start_dead_now(q[0], q[1], q[2], q[3], q[4], q[5])
			break

## The ragdoll part of a death whose bookkeeping the caller did (CombatDeath.kill for a blast).
func start_dead(ped: AmbientPed, vel: Vector3, hit_vel: Vector3, at: Vector3, top: float, spin := Vector3.ZERO) -> bool:
	var f := Engine.get_physics_frames()
	if f == _built_frame:
		ped.detach_prop()
		ped.process_mode = Node.PROCESS_MODE_INHERIT
		_queue.append([ped, vel, hit_vel, at, top, spin])
		return true
	_built_frame = f
	return _start_dead_now(ped, vel, hit_vel, at, top, spin)

func _start_dead_now(ped: AmbientPed, vel: Vector3, hit_vel: Vector3, at: Vector3, top: float, spin: Vector3) -> bool:
	var r := acquire(ped)
	if r == null:
		return false
	ped.detach_prop()
	ped.process_mode = Node.PROCESS_MODE_INHERIT
	r.dead = true
	r.start(PedRagdoll.Mode.PASSIVE, vel, hit_vel, at, top, spin)
	stats["deaths"] += 1
	var tw := ped.get_tree().create_timer(LINGER, false)
	var wped: WeakRef = weakref(ped)
	tw.timeout.connect(func() -> void:
		var q = wped.get_ref()
		if q != null:
			(q as Node).queue_free())
	return true

## A conscious hit: the ped stumbles (ACTIVE, tracking `clip` of `dict`), and falls after `fall_after` s (-1: keeps
## its balance), then gets up. `on_done(ped, alive)` when the population may have it back.
func knock(ped: AmbientPed, dict_name: String, clip: String, vel: Vector3, hit_vel: Vector3, at: Vector3, top: float,
		fall_after: float, on_done: Callable = Callable()) -> PedRagdoll:
	var r := acquire(ped)
	if r == null:
		return null
	r.fall_after = fall_after
	if not r.track(dict_name, clip):
		r.fall_after = 0.0   # (no clip to track: limp at once)
	r.start(PedRagdoll.Mode.ACTIVE, vel, hit_vel, at, top)
	if on_done.is_valid():
		r.finished.connect(on_done)
	return r

## A shot that did not kill (CombatHits): the ped staggers (ACTIVE, the balance recovery whose side matches the
## shot, the struck part pushed at SHOT_PUSH m/s INFERRED), keeps its balance and reacts once it is steady again.
const SHOT_PUSH := 1.6
func shot_stagger(ped: AmbientPed, dir: Vector3, at: Vector3, source: Vector3) -> bool:
	if ped.state == PedImpacts.KNOCKED or ped.state == PedImpacts.DODGE or ped.get_meta("qc_dead", false):
		return false
	var push := Vector3(dir.x, 0.0, dir.z).normalized()
	var clip := PedImpacts.stagger_clip_for(ped, push)
	var prev := ped.state
	ped.state = PedImpacts.KNOCKED
	var r := knock(ped, PedImpacts.STAGGER_DICT, clip, Vector3.ZERO, push * SHOT_PUSH, at, at.y - 1.0, -1.0,
		func(p: AmbientPed, alive: bool) -> void:
			if alive and is_instance_valid(p) and not p.get_meta("qc_dead", false):
				p.state = AmbientPed.WANDER
				p.play("loco", "", "idle", 0.2)
				if PedReactions.exists():
					PedReactions.of(p).ped_hit(p, source, false))
	if r == null:
		ped.state = prev
		return false
	return true

func count_live() -> int:
	_live_prune()
	return live.size()
