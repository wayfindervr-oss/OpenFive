extends AmbientPed
## A mission character's body while the physics has it (shot reactions for missions, 12-24). RagdollPool, PedRagdoll and
## ShotReact work on an AmbientPed; a ScriptPed is another class, posed and moved by ScriptHost. This is the AmbientPed
## they see for one: a node under the ScriptPed (made at its first shot, never before) with the ScriptPed's own skeleton
## and an AnimationPlayer of its own on it. Where they move it, the ScriptPed goes, in the same call: the script's entity
## is under its body all the time (GET_ENTITY_COORDS). It never joins a population and draws nothing.
##
## While it is `on`, the host's state of the ped has "body" (this node): its tasks are dormant (PedEvents.reacting), no
## fight, no ground probe. The script keeps the last word: whatever places, poses, attaches, freezes or hides the ped ends
## the reaction in the next physics step (`_takeover`): a living one is in its clips again, a dead one keeps the pose it had.
## A death goes the way an ambient person's does (CombatDeath): the game's clip with its root motion (DeathDriver on this
## node) where that is the closer thing, else the ragdoll.
## WHO HAS HIM is RagdollPool's rule (see there), for a mission character as for anybody: from the hit to the hand-back the pool
## holds this node (`RagdollPool.holds`), it comes back through its one hand-back (`then`: `_handed_back`) or by `forget`. "body" is
## how the host's side asks that question of a handle, so it is set and erased here only (`_begin`, `_end`); a death by the
## dying clip, which the pool has no part in, counts too.
## Who may react at all: scripts/script_vm/script_shot.gd.

const NativesWorld := preload("res://scripts/script_vm/natives/natives_world.gd")
const MAX_ALIVE_S := 12.0      ## a living ped is its script's again after this, whatever its body does (CHOSEN)
const FADE_S := 0.22           ## from the standing clip into what the script has it do next (CHOSEN)
const FADE_DEATH_S := 0.06     ## from what it did into the dying clip (CombatDeath's blend is 0.05)
const FAR_WAY_M := 2.2         ## the open ground a dying clip far from the camera asks for (the clips' own way and the extra: 1.5 .. 2.1)
const ROUTE_BACK_M := 0.3      ## further than this from its place on a route it walks there first (CHOSEN)

var sp: ScriptPed
var host: Node
var h := 0
var on := false
var dead := false
var fall := Vector3.ZERO       ## the lethal shot's way (the death clip's, if there is no body after all)
var _mine := Transform3D()     ## where the physics put the ScriptPed last
var _t := 0.0
var _cut := false              ## ended by the script: no fade
var _still := false            ## shot again before the last reaction was over: it has no speed of its own
var _moved := false            ## the script has put the ped somewhere since the physics did

static func of(p: Node) -> Node3D:
	return p.get_node_or_null("ShotBody") as Node3D

static func make(p: ScriptPed, p_host: Node, p_h: int) -> Node3D:
	var b := new()
	b.name = "ShotBody"
	b.top_level = true
	b.sp = p
	b.host = p_host
	b.h = p_h
	b.model = p.model_name
	b.skeleton = p.skeleton
	b.movement_dict = p.movement_dict()
	b.female = b.movement_dict.begins_with("move_f")
	b.root_height = p.root_height
	b.set_physics_process(false)
	p.add_child(b)
	b.global_transform = p.global_transform
	b.player = AnimationPlayer.new()
	b.player.name = "ShotAnim"
	p.visual.add_child(b.player)
	b.player.root_node = b.player.get_path_to(p.skeleton.get_parent())
	b.player.callback_mode_process = AnimationMixer.ANIMATION_CALLBACK_MODE_PROCESS_MANUAL
	b.player.add_animation_library("loco", b._loco_library())
	b.child_entered_tree.connect(b._child_in)
	return b

func _loco_library() -> AnimationLibrary:
	return ScriptPed.loco_library(movement_dict)

## A round into the ped (RagdollPool.shot's arguments). False: the pool has no body for it.
func start(dir: Vector3, at: Vector3, part: String, info: Dictionary, kills: bool, source: Vector3, fighter: bool) -> bool:
	_end_fade()
	_still = on
	if not on:
		_take_place()
	set_meta("qc_health", float(sp.get_meta("qc_health", 200.0)))
	process_mode = Node.PROCESS_MODE_INHERIT   # (off since a corpse froze)
	if not on:
		state = PedReactions.REACT   # (RagdollPool._shot_done gives it back to whoever had it: here the host)
	_t = 0.0
	var r := _rag()
	if r == null or r.sim == null:
		_take_clip()   # (getting up too: its get-up clip was taken for a fighter's aim, and he ended in it)
	if kills:
		_dies(dir)
		if _clip_death(dir, part, info):
			return true
	if not RagdollPool.can_shot(self):
		return false
	if kills and r != null and r.sim == null and not RagdollPool.of(sp).room():
		_make_room()
	if not RagdollPool.of(sp).shot(self, dir, at, part, info, kills, source, fighter):
		return false   # (one getting up gets up all the same)
	RagdollPool.then(self, _handed_back)
	_begin()
	return true

## The oldest dead one comes to rest now (else the oldest gets up): a man killed as he gets up has no clip to die by, all of
## them begin on their feet.
func _make_room() -> void:
	var pool := RagdollPool.of(sp)
	for o in pool.live:
		if o.dead:
			o.freeze()
			pool._live_prune()
			return
	if not pool.live.is_empty():
		var o: PedRagdoll = pool.live[0]
		if o.brain != null and o.brain.phase != ShotReact.Phase.FALL:
			o.brain.stand()
		else:
			o._begin_getup()
		pool._live_prune()

## What the host has it play: a fighter's aim is where its reaction ends (ShotReact.aims), others end standing.
func _take_clip() -> void:
	clip = "loco/idle"
	var c := sp.current_clip
	if not (host._state.get(h, {}) as Dictionary).has("combat") or not c.contains("/") or not sp.anim_player.has_animation(c):
		return
	var l := c.get_slice("/", 0)
	if not player.has_animation_library(l):
		player.add_animation_library(l, sp.anim_player.get_animation_library(l))
	clip = c

## The game's dying clip moving along its own way (CombatDeath._clip_death's rules: torso and arms, open ground).
func _clip_death(dir: Vector3, part: String, info: Dictionary) -> bool:
	var flat := Vector3(dir.x, 0.0, dir.z)
	if flat.length_squared() < 1e-6 or RagdollPool.of(sp)._shot_queue.has(self):
		return false
	# (out of the ragdolls' range CombatDeath lets the clip slide whatever is there, off a roof too: on the spot then)
	if not RagdollPool.can_shot(self) and is_nan(CombatDeath.Motion.free_way(self, flat.normalized(), FAR_WAY_M)):
		return false
	var f := PoseFade.new()
	f.name = "ShotFade"
	f.span = FADE_DEATH_S
	f.take(skeleton)
	if not CombatDeath._clip_death(self, flat.normalized(), part, str((info.get("fx", {}) as Dictionary).get("EffectGroup", "")), info):
		f.free()
		return false
	process_mode = Node.PROCESS_MODE_INHERIT   # (this node watches what the script does with the body)
	skeleton.add_child(f)
	_begin()
	return true

func _drv() -> CombatDeath.DeathDriver:
	return get_node_or_null("DeathDriver") as CombatDeath.DeathDriver

## Killed by the script (SET_ENTITY_HEALTH) while its body reacts. False: no body to fall with.
func die() -> bool:
	var r := _rag()
	if r == null or not r.is_live():
		_drop()
		return false
	_dies(Vector3.ZERO)
	r.die()
	RagdollPool.of(sp)._linger(self)
	return true

func _dies(dir: Vector3) -> void:
	dead = true
	fall = dir
	set_meta("qc_dead", true)

## SET_ENTITY_HEALTH on a dead one: nothing of the fall is left but its pose, until the next clip.
func revive() -> void:
	RagdollPool.forget(self)   # (also out of the wait for its body: the round in the queue kills)
	_no_driver()
	process_mode = Node.PROCESS_MODE_INHERIT
	dead = false
	set_meta("qc_dead", false)
	if on:
		_end()
	skeleton.reset_bone_poses()   # (the bones' places: clips key turns only)

## The physics works on the body: IS_PED_RAGDOLL (also while it waits a step for its bodies).
func ragdolling() -> bool:
	if not on:
		return false
	var r := _rag()
	if r != null:
		return r.is_live()
	var d := _drv()
	return d == null or d.left > 0.0 and d.dir != Vector3.ZERO

## CLEAR_PED_TASKS_IMMEDIATELY, a player switch into it: a living ped is out of its reaction now.
func script_takes() -> void:
	if on and not dead:
		_cut = true
		_drop()

## RagdollPool.own_velocity: how the host moves it (its speed, the way it faces).
func script_velocity() -> Vector3:
	if _still:
		return Vector3.ZERO   # (staggering or getting up: the node's last step is a hand-over's, not a walk)
	var v := float((host._state.get(h, {}) as Dictionary).get("speed", 0.0))
	return -sp.global_basis.z.normalized() * v if v > 0.1 and v < 9.0 else Vector3.ZERO

## A corpse a bullet may move: not one the script holds in some way.
func hit_ok() -> bool:
	visible = sp.visible
	var st: Dictionary = host._state.get(h, {})
	if not dead or not visible or _claimed(st):
		return false
	if not on:
		_take_place()
	return true

## A bone's world frame as the bodies have it (the skeleton's own pose is the clip's under a simulation).
func bone_frame(bone: int) -> Transform3D:
	var g := skeleton.global_transform * skeleton.get_bone_global_pose(bone)
	var r := _rag()
	if r == null or r.sim == null or not r.is_live():
		return g
	var b := bone
	while b >= 0:
		var i := r.body_bone.find(b)
		if i >= 0:
			return r.bodies[i].global_transform * (skeleton.global_transform * skeleton.get_bone_global_pose(b)).affine_inverse() * g
		b = skeleton.get_bone_parent(b)
	return g

# --- on and off --------------------------------------------------------------------------------------------------

func _rag() -> PedRagdoll:
	var r := get_node_or_null("PedRagdoll") as PedRagdoll
	return r if r != null and not r.is_queued_for_deletion() else null

func _take_place() -> void:
	global_transform = sp.global_transform

func _child_in(c: Node) -> void:
	if c is PedRagdoll:
		(c as PedRagdoll).finished.connect(_at_rest)
		_end_fade()
		var d := _drv()
		if d != null:
			d.set_process(false)   # (a bullet into a body that died by the clip: a ragdoll from there; it is no longer driven)
		if not on:   # (a corpse shot again)
			_take_place()
			_begin()

func _begin() -> void:
	if on:
		return
	on = true
	_t = 0.0
	_cut = false
	_moved = false
	process_mode = Node.PROCESS_MODE_INHERIT
	_mine = sp.global_transform
	visible = sp.visible
	host.entity_state(h)["body"] = self
	sp._loco_off()
	set_notify_local_transform(true)
	set_physics_process(true)

func _notification(what: int) -> void:
	if what == NOTIFICATION_LOCAL_TRANSFORM_CHANGED and on and not _moved and sp != null:
		if not sp.global_transform.is_equal_approx(_mine):
			_moved = true   # (the script has moved it since: its place stands, _takeover next)
			return
		sp.global_transform = transform
		_mine = sp.global_transform

## The reaction is over (or the fall): the host has the ped again.
func _end() -> void:
	on = false
	set_notify_local_transform(false)
	set_physics_process(false)
	var st: Dictionary = host._state.get(h, {})
	if st.get("body") == self:
		st.erase("body")
	if dead and _rag() != null:
		# it lies where the physics left it: the ground probe leaves it alone until something moves it
		st["ground_at"] = sp.global_position
		st["ground_wait"] = INF
	if dead:
		return   # (a clip death: the ground probe stands it on the floor under it, as in 0.1)
	sp.current_clip = ""
	var wp: Dictionary = st.get("waypoint", {})
	if not wp.is_empty() and not wp.route.vehicle:
		var p: Vector3 = wp.route.at_distance(wp.dist)["pos"] + (st.get("waypoint_offset", Vector3.ZERO) as Vector3)
		var a: Array = NativesWorld.to_gta(NativesWorld.gpos(sp))
		if Vector2(p.x - float(a[0]), p.y - float(a[1])).length() > ROUTE_BACK_M:
			wp["approach"] = true
			wp.erase("approach_left")
			wp.erase("approach_stuck")
	if not _cut:
		var f := PoseFade.new()
		f.name = "ShotFade"
		f.take(skeleton)
		skeleton.add_child(f)

## The pool's hand-back of a living one.
func _handed_back() -> void:
	if on:
		_end()

## A dead one froze.
func _at_rest(_p: AmbientPed, _alive: bool) -> void:
	if on and dead:
		_end()

func _exit_tree() -> void:
	if not is_instance_valid(host):
		return
	if RagdollPool._inst != null and is_instance_valid(RagdollPool._inst):
		RagdollPool._inst._shot_queue.erase(self)
	var st: Dictionary = host._state.get(h, {})
	if st.get("body") == self:
		st.erase("body")
	on = false

## The script has the ped somewhere, or in some pose.
func _held(st: Dictionary) -> bool:
	return not (st.get("anim", []) as Array).is_empty() or int(st.get("vehicle", 0)) != 0 or st.has("attach") or st.has("climb") \
		or bool(st.get("frozen", false))

func _claimed(st: Dictionary) -> bool:
	return _held(st) or host.cutscene_runtime != null and host.cutscene_runtime.playing()

func _physics_process(dt: float) -> void:
	_t += dt
	var st: Dictionary = host._state.get(h, {})
	if not on or st.get("body") != self:
		set_physics_process(false)
		return
	var moved := _moved or not sp.global_transform.is_equal_approx(_mine)
	# (a dying one falls on through a cutscene that does not use him: held where he was he hung in the air after it)
	if moved or not sp.visible or (_held(st) if dead else _claimed(st)) or not dead and _t > MAX_ALIVE_S:
		_takeover(st)
		return
	if _rag() != null:
		return
	var d := _drv()
	if d != null:
		if d.left <= 0.0:
			d.set_process(false)   # (it would free this node after its 30 s: the body is the script's)
			_end()
	elif not RagdollPool.of(sp)._shot_queue.has(self):
		_no_body()

## The script has done something with the ped: the physics lets go, the script's place and pose stand.
func _takeover(st: Dictionary) -> void:
	_cut = true
	if not dead:
		_drop()
		return
	var r := _rag()
	var d := _drv()
	if r == null and d != null:
		if (st.get("anim", []) as Array).is_empty():
			d.dir = Vector3.ZERO     # (it goes on dying where the script has put it, and no further)
			_end()
			_let_play(d)
		else:
			_no_driver()
			_end()
		st.erase("ground_at")
		return
	if r == null:
		_no_body()
		return
	if not sp.visible and not _moved and not _held(st):
		# (hidden in the middle of the fall: nobody sees it, he lies there when he is shown again)
		RagdollPool.forget(self)
		_end()
		host.combat.death_clip(h, fall)
		st["anim_t"] = float(st.get("anim_len", 0.0))
		return
	var to := sp.global_transform
	on = false                    # (its place is the script's: _notification)
	sp.global_transform = _mine
	if r.sim != null:
		r.freeze()
	sp.global_transform = to
	_end()
	st.erase("ground_at")         # (put somewhere: the ground probe looks once)
	if not (st.get("anim", []) as Array).is_empty():
		RagdollPool.forget(self)
		skeleton.reset_bone_poses()   # (a clip on a corpse: the clip's pose)

## No body came of it (the pool was full by its turn): the clips of 0.1.
func _no_body() -> void:
	RagdollPool.forget(self)
	_cut = true
	_end()
	if dead and (host._state.get(h, {}).get("anim", []) as Array).is_empty():
		host.combat.death_clip(h, fall)

## A living ped's ragdoll gone in this call, without its get-up.
func _drop() -> void:
	RagdollPool.forget(self)
	if on:
		_end()

## A dying clip that plays to its end by itself.
func _let_play(d: CombatDeath.DeathDriver) -> void:
	get_tree().create_timer(maxf(d.left / maxf(d.rate, 0.1), 0.0) + 0.1, false).timeout.connect(func() -> void:
		if is_instance_valid(d):
			d.set_process(false))

func _no_driver() -> void:
	var d := _drv()
	if d != null:
		remove_child(d)
		d.queue_free()

func _end_fade() -> void:
	var f := skeleton.get_node_or_null("ShotFade")
	if f != null:
		(f as PoseFade).drop()

## The standing pose a reaction ended in, fading into the clip the host poses next (ScriptPed.pose_clip has no blend).
class PoseFade extends SkeletonModifier3D:
	var t := 0.0
	var span := FADE_S
	var bones := PackedInt32Array()
	var rots: Array[Quaternion] = []
	var poss := PackedVector3Array()

	func take(sk: Skeleton3D) -> void:
		for i in sk.get_bone_count():
			if sk.get_bone_name(i).begins_with("SKEL_"):
				bones.append(i)
				rots.append(sk.get_bone_pose_rotation(i))
				poss.append(sk.get_bone_pose_position(i))

	func _process_modification_with_delta(delta: float) -> void:
		var sk := get_skeleton()
		t += delta
		if sk == null or t >= span:
			return
		var u := t / span
		var w := 1.0 - u * u * (3.0 - 2.0 * u)
		for i in bones.size():
			sk.set_bone_pose_rotation(bones[i], sk.get_bone_pose_rotation(bones[i]).slerp(rots[i], w))
			sk.set_bone_pose_position(bones[i], sk.get_bone_pose_position(bones[i]).lerp(poss[i], w))

	func _process(_delta: float) -> void:
		if t >= span:
			drop()

	func drop() -> void:
		var sk := get_skeleton()
		if get_parent() != null:
			get_parent().remove_child(self)
		queue_free()
		if sk != null:
			PedHelperBones.on_pose_change_only(sk)
