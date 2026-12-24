class_name PedRagdoll
extends Node
## A ped's ragdoll (world physics round; the game's Euphoria behaviours are proprietary NaturalMotion technology and
## are not reproduced: FORMATS.md "World physics", forced difference). Built on demand on an AmbientPed's skeleton from
## the game's own ragdoll: gamedata/physics/ragdoll_fred.json / ragdoll_wilma.json (converter/physics_data.py: the
## x64a.rpf models/z_z_fred.yft / z_z_wilma.yft physics LOD: 21 bodies, their capsule / box bounds and masses;
## the NaturalMotion character files' joint limits and muscle defaults). PhysicalBoneSimulator3D + PhysicalBone3D.
##
## Modes
##   PASSIVE   limp (deaths, hard hits): the bodies fall under gravity from the hit's velocities; settled, a dead
##             ped's pose freezes and the bodies go (no cost left); an alive one gets up.
##   ACTIVE    conscious (a bump, a glancing car): every joint's velocity drive tracks the game's balance-recovery
##             clip (nm balance_recover_*) with the NM muscle strength, and the pelvis is held towards the clip's
##             (INFERRED: a stand-in for Euphoria's balancer); past `fall_after` s the support lets go and the
##             muscles weaken: the ped falls, settles and gets up with get_up@standard.
##   GETUP     the get-up clip plays while the simulator's influence blends from the ragdoll to the animation.
## The bodies are on LAYER (world collision and the vehicles in their mask; nothing has LAYER in its mask, so they
## never push the player's rig or a car, and no two ragdolls touch).

signal finished(ped: AmbientPed, alive: bool)

enum Mode { PASSIVE, ACTIVE, GETUP, FROZEN }
const LAYER := 1 << 9
const DATA := "res://gamedata/physics/ragdoll_%s.json"
## settled: every body under these speeds for SETTLE_S
const SETTLE_V := 0.25
const SETTLE_W := 1.2
const SETTLE_S := 0.35
const SETTLE_MIN_KG := 2.5
## the longest a ragdoll simulates before it is frozen / got up regardless (s)
const MAX_SIM_S := 6.0
const GETUP_BLEND_S := 0.45
## INFERRED: a falling ped's muscles let go this long after its balance is lost
const LIMP_AFTER_S := 0.9
const RECOVER_BLEND_S := 0.3
## INFERRED (Euphoria's tuning is not public): the velocity drive's time constant at the NM default stiffness 0.5,
## and the share of the gap closed per physics step at the default strength 100
const DRIVE_TAU := 0.09
const DRIVE_BLEND := 0.35
const ROOT_DRIVE := 9.0
## a cap on any body's speed (m/s): a car's 50 m/s hit flings the body, the solver never sees a step over this
const MAX_BODY_V := 40.0
## INFERRED: the bodies' damping (the game's ragdoll damping is in its physics tasks, unread): a body rolls and
## slides to a stop as GTA's do instead of tumbling on along the road
const LINEAR_DAMP := 0.3
const ANGULAR_DAMP := 3.0

static var _docs: Dictionary = {}
static var built_total := 0
static var build_us_last := 0

var ped: AmbientPed
var sim: PhysicalBoneSimulator3D
var bodies: Array[PhysicalBone3D] = []
var body_bone: PackedInt32Array = PackedInt32Array()
var body_parent: PackedInt32Array = PackedInt32Array()   ## index into bodies (-1: the root)
var body_strength: PackedFloat32Array = PackedFloat32Array()
var body_tau: PackedFloat32Array = PackedFloat32Array()
var root_body := 0
var mode := Mode.PASSIVE
var dead := false
var t := 0.0
var still_t := 0.0
var fall_after := -1.0           ## ACTIVE: seconds until the balance is lost (-1: recovers)
var muscle := 1.0                ## ACTIVE: share of the NM strength
var support := 1.0               ## ACTIVE: share of the pelvis hold
var target: RagdollClipPose
var target_dict := ""
var target_clip := ""
var target_mover := Vector3.ZERO  ## the tracked clip's root motion over its length (ped frame)
var _blend := 0.0
var _blend_len := 0.3
var _getup_clip := ""
var _recovering := false
var _rest_built := false
var max_v := 0.0                 ## the fastest body at the last settle check (diagnostics)
var max_w := 0.0

static func doc_for(female: bool) -> Dictionary:
	var k := "wilma" if female else "fred"
	if not _docs.has(k):
		var p := DATA % k
		var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(p)) if FileAccess.file_exists(p) else null
		_docs[k] = d if d is Dictionary else {}
	return _docs[k]

static func available() -> bool:
	return FileAccess.file_exists(DATA % "fred")

## Builds the bodies on the ped's skeleton (not simulating yet). False without data / skeleton.
func build(p: AmbientPed) -> bool:
	var t0 := Time.get_ticks_usec()
	ped = p
	var sk := p.skeleton
	var d := doc_for(p.female)
	if sk == null or d.is_empty():
		return false
	sim = PhysicalBoneSimulator3D.new()
	sim.name = "Ragdoll"
	sk.add_child(sim)
	var root_i := sk.find_bone("SKEL_ROOT")
	var by_bone := {}
	var pelvis := sk.find_bone("SKEL_Pelvis")
	# the ped skeleton's rest pose while the joints are made: their limits are relative to the rest, as the game's
	var saved := _save_pose(sk)
	sk.reset_bone_poses()
	for b in d.get("bodies", []):
		var bname := str(b["bone"])
		var bi := sk.find_bone(bname)
		if bi < 0:
			continue
		var rel := Transform3D()
		# the pelvis body carries SKEL_ROOT: the pelvis and the spine root are siblings under it in the ped skeleton
		if bi == pelvis and root_i >= 0:
			rel = sk.get_bone_rest(pelvis)
			bi = root_i
		var pb := PhysicalBone3D.new()
		pb.name = "B_" + sk.get_bone_name(bi)
		pb.bone_name = sk.get_bone_name(bi)
		pb.mass = maxf(float(b.get("mass", 1.0)), 0.2)
		pb.friction = 0.9
		pb.bounce = 0.0
		pb.linear_damp = LINEAR_DAMP
		pb.angular_damp = ANGULAR_DAMP
		pb.can_sleep = true
		pb.collision_layer = LAYER
		pb.collision_mask = 1
		var cs := CollisionShape3D.new()
		var sd: Dictionary = b["shape"]
		cs.shape = _shape(sd)
		cs.transform = rel * _shape_xf(sd)
		pb.add_child(cs)
		by_bone[bname] = bodies.size()
		bodies.append(pb)
		body_bone.append(bi)
		body_parent.append(-1)
		body_strength.append(1.0)
		body_tau.append(DRIVE_TAU)
	if bodies.is_empty():
		_restore_pose(sk, saved)
		sim.queue_free()
		sim = null
		return false
	root_body = by_bone.get("SKEL_Pelvis", 0)
	# joints: the child body's joint to its parent body (the skeleton's nearest simulated ancestor: Godot links
	# them by the bone hierarchy, which matches the fragment's joint tree with the pelvis body on SKEL_ROOT)
	var joints := {}
	for j in d.get("joints", []):
		joints[str(j["child"])] = j
	for i in bodies.size():
		var pb := bodies[i]
		var bname := sk.get_bone_name(body_bone[i]) if body_bone[i] != root_i else "SKEL_Pelvis"
		var j: Dictionary = joints.get(bname, {})
		if not j.is_empty() and by_bone.has(str(j["parent"])):
			body_parent[i] = int(by_bone[str(j["parent"])])
			_setup_joint(pb, j, sk, body_bone[i])
			var m: Dictionary = j.get("muscle", {})
			body_strength[i] = clampf(float(m.get("strength", 100.0)) / 100.0, 0.2, 2.0)
			body_tau[i] = DRIVE_TAU / clampf(0.5 + float(m.get("stiffness", 0.5)), 0.5, 3.0) * 1.5
		else:
			pb.joint_type = PhysicalBone3D.JOINT_TYPE_NONE
	for pb in bodies:
		sim.add_child(pb)
	# the bodies placed at the rest pose now (the joints are made from their transforms), then the pose is back
	for i in bodies.size():
		bodies[i].global_transform = sk.global_transform * sk.get_bone_global_pose(body_bone[i])
	for pb in bodies:
		pb.joint_offset = pb.joint_offset   # (re-made at the rest pose)
	_restore_pose(sk, saved)
	_rest_built = true
	built_total += 1
	build_us_last = Time.get_ticks_usec() - t0
	FrameProbe.add("ragdoll.build", build_us_last)
	return true

## Shapes are shared resources: every fred / wilma ragdoll uses the same few dozen (a build makes none after the first).
static var _shape_cache: Dictionary = {}
static func _shape(sd: Dictionary) -> Shape3D:
	var key := "%s|%s|%s|%s" % [sd.get("kind", ""), sd.get("radius", 0), sd.get("half", 0), sd.get("size", [])]
	var sh: Shape3D = _shape_cache.get(key)
	if sh == null:
		sh = _make_shape(sd)
		_shape_cache[key] = sh
	return sh

static func _make_shape(sd: Dictionary) -> Shape3D:
	match str(sd.get("kind", "")):
		"capsule":
			var c := CapsuleShape3D.new()
			c.radius = maxf(float(sd["radius"]), 0.02)
			c.height = 2.0 * (float(sd["half"]) + c.radius)
			return c
		"cylinder":
			var y := CylinderShape3D.new()
			y.radius = maxf(float(sd["radius"]), 0.02)
			y.height = maxf(2.0 * float(sd["half"]), 0.02)
			return y
		"sphere":
			var s := SphereShape3D.new()
			s.radius = maxf(float(sd["radius"]), 0.02)
			return s
		_:
			var b := BoxShape3D.new()
			var sz: Array = sd.get("size", [0.1, 0.1, 0.1])
			b.size = Vector3(maxf(float(sz[0]), 0.02), maxf(float(sz[1]), 0.02), maxf(float(sz[2]), 0.02))
			return b

static func xf12(a: Array) -> Transform3D:
	return Transform3D(Vector3(a[0], a[1], a[2]), Vector3(a[3], a[4], a[5]), Vector3(a[6], a[7], a[8]), Vector3(a[9], a[10], a[11]))

## A shape's transform in its body's frame: capsules / cylinders along the data's axis (Godot's are along local Y).
static func _shape_xf(sd: Dictionary) -> Transform3D:
	var x := xf12(sd["xf"])
	if sd.has("axis"):
		var ax := Vector3(sd["axis"][0], sd["axis"][1], sd["axis"][2]).normalized()
		var side := ax.cross(Vector3.UP if absf(ax.y) < 0.9 else Vector3.RIGHT).normalized()
		x.basis = Basis(side, ax, side.cross(ax).normalized())
	return x

## The joint (INFERRED axes: the twist about the child bone's own axis, local X, as GTA's skeletons point their
## bones along X; the first lean about local Y (the GTA bone's Z, the bend axis of the knees and elbows), the second
## about local Z). Limits from the NaturalMotion character (radians).
static func _setup_joint(pb: PhysicalBone3D, j: Dictionary, sk: Skeleton3D, _bi: int) -> void:
	if str(j.get("kind", "")) == "1dof":
		pb.joint_type = PhysicalBone3D.JOINT_TYPE_HINGE
		# Godot's hinge turns about the joint frame's Z: Z onto the bone's Y
		pb.joint_rotation = Vector3(-PI * 0.5, 0.0, 0.0)
		var a: Array = j.get("angle", j.get("rage_limits", [-2.4, 0.0]))
		pb.set("joint_constraints/angular_limit_enabled", true)
		pb.set("joint_constraints/angular_limit_lower", rad_to_deg(float(a[0])))
		pb.set("joint_constraints/angular_limit_upper", rad_to_deg(float(a[1])))
		return
	pb.joint_type = PhysicalBone3D.JOINT_TYPE_6DOF
	pb.joint_rotation = Vector3.ZERO
	var tw: Array = j.get("twist", [-0.3, 0.3])
	var l1: Array = j.get("lean1", [-0.5, 0.5])
	var l2: Array = j.get("lean2", [-0.5, 0.5])
	for pair in [["x", tw], ["y", l1], ["z", l2]]:
		var ax: String = pair[0]
		var lim: Array = pair[1]
		pb.set("joint_constraints/%s/angular_limit_enabled" % ax, true)
		pb.set("joint_constraints/%s/angular_limit_lower" % ax, rad_to_deg(float(lim[0])))
		pb.set("joint_constraints/%s/angular_limit_upper" % ax, rad_to_deg(float(lim[1])))
		pb.set("joint_constraints/%s/linear_limit_enabled" % ax, true)

static func _save_pose(sk: Skeleton3D) -> Array:
	var out := []
	for i in sk.get_bone_count():
		out.append([sk.get_bone_pose_position(i), sk.get_bone_pose_rotation(i), sk.get_bone_pose_scale(i)])
	return out

static func _restore_pose(sk: Skeleton3D, saved: Array) -> void:
	for i in mini(saved.size(), sk.get_bone_count()):
		sk.set_bone_pose_position(i, saved[i][0])
		sk.set_bone_pose_rotation(i, saved[i][1])
		sk.set_bone_pose_scale(i, saved[i][2])

## Starts the simulation from the ped's current pose. `vel`: the body's velocity before the hit (world m/s);
## `hit_vel`: the velocity the struck part takes (world m/s; 0 for none) at `hit_at` (world), carried by the bodies
## below `hit_top` (world y) fully and fading over the metre above (the car's bumper and bonnet: the legs go, the
## torso pivots over); `spin`: extra angular velocity (rad/s) of every body.
func start(p_mode: int, vel: Vector3, hit_vel: Vector3, hit_at: Vector3, hit_top: float, spin := Vector3.ZERO) -> void:
	mode = p_mode
	t = 0.0
	still_t = 0.0
	sim.physical_bones_start_simulation()
	for i in bodies.size():
		var pb := bodies[i]
		var rid := pb.get_rid()
		var y := pb.global_position.y
		var w := clampf(1.0 - (y - hit_top), 0.0, 1.0) if hit_vel != Vector3.ZERO else 0.0
		# the parts nearest the contact take its velocity whole
		if hit_vel != Vector3.ZERO and pb.global_position.distance_to(hit_at) < 0.45:
			w = 1.0
		var v := (vel.lerp(hit_vel, w)).limit_length(MAX_BODY_V)
		PhysicsServer3D.body_set_state(rid, PhysicsServer3D.BODY_STATE_LINEAR_VELOCITY, v)
		PhysicsServer3D.body_set_state(rid, PhysicsServer3D.BODY_STATE_ANGULAR_VELOCITY, spin * w)
	set_physics_process(true)
	set_process(true)

## ACTIVE: the clip whose pose the muscles track (CombatClips dictionary / clip), from its start.
func track(dict_name: String, clip: String) -> bool:
	var lib := CombatClips.library(dict_name) if CombatClips.ready(dict_name) else null
	if lib == null or not lib.has_animation(clip):
		return false
	target = RagdollClipPose.make(ped.skeleton, lib.get_animation(clip), body_bone)
	var a := lib.get_animation(clip)
	target_mover = a.get_meta("mover_distance") if a.has_meta("mover_distance") else Vector3.ZERO
	target_dict = dict_name
	target_clip = clip
	return true

func _physics_process(dt: float) -> void:
	if sim == null or not is_instance_valid(ped) or not ped.visible:
		_abandon()
		return
	var tu := Time.get_ticks_usec()
	t += dt
	match mode:
		Mode.ACTIVE:
			if fall_after >= 0.0 and t > fall_after:
				support = maxf(support - dt * 6.0, 0.0)
				# down: the muscles let go (INFERRED: Euphoria's ped lies still before its get-up)
				muscle = maxf(muscle - dt * 2.0, 0.25) if t < fall_after + LIMP_AFTER_S else 0.0
			_drive(dt)
			if fall_after < 0.0 and target != null and t >= target.anim.length - RECOVER_BLEND_S:
				_begin_recover()
		Mode.GETUP:
			pass
	if mode in [Mode.PASSIVE, Mode.ACTIVE] and (fall_after >= 0.0 or mode == Mode.PASSIVE):
		_settle_check(dt)
	FrameProbe.add("ragdoll.physics", Time.get_ticks_usec() - tu)

func _settle_check(dt: float) -> void:
	var moving := false
	max_v = 0.0
	max_w = 0.0
	for pb in bodies:
		var rid := pb.get_rid()
		var v: Vector3 = PhysicsServer3D.body_get_state(rid, PhysicsServer3D.BODY_STATE_LINEAR_VELOCITY)
		var w: Vector3 = PhysicsServer3D.body_get_state(rid, PhysicsServer3D.BODY_STATE_ANGULAR_VELOCITY)
		max_v = maxf(max_v, v.length())
		max_w = maxf(max_w, w.length())
		# (the hands, feet and neck, under SETTLE_MIN_KG, jitter at rest in the solver: only the heavy bodies count)
		if pb.mass >= SETTLE_MIN_KG and (v.length_squared() > SETTLE_V * SETTLE_V or w.length_squared() > SETTLE_W * SETTLE_W):
			moving = true
	still_t = 0.0 if moving else still_t + dt
	if still_t >= SETTLE_S or t > MAX_SIM_S:
		if dead:
			freeze()
		else:
			_begin_getup()

## The muscles' velocity drive towards the tracked clip's pose (and the pelvis hold while supported).
func _drive(dt: float) -> void:
	if target == null:
		return
	target.sample(t)
	var skg := ped.skeleton.global_transform
	for i in bodies.size():
		var rid := bodies[i].get_rid()
		var xf: Transform3D = PhysicsServer3D.body_get_state(rid, PhysicsServer3D.BODY_STATE_TRANSFORM)
		var w: Vector3 = PhysicsServer3D.body_get_state(rid, PhysicsServer3D.BODY_STATE_ANGULAR_VELOCITY)
		var want_basis: Basis
		var want_w := Vector3.ZERO
		var k := clampf(DRIVE_BLEND * body_strength[i] * muscle, 0.0, 0.9)
		var pi := body_parent[i]
		if pi < 0:
			# the pelvis: towards the clip's root in the world, by the support
			var tg := skg * target.global_of(body_bone[i])
			tg.origin += ped.global_basis * (target_mover * clampf(t / maxf(target.anim.length, 0.01), 0.0, 1.0))
			want_basis = tg.basis
			k = clampf(DRIVE_BLEND * support * 1.5, 0.0, 0.9)
			var v: Vector3 = PhysicsServer3D.body_get_state(rid, PhysicsServer3D.BODY_STATE_LINEAR_VELOCITY)
			var want_v := (tg.origin - xf.origin) * ROOT_DRIVE
			want_v.y = minf(want_v.y, 3.0)
			PhysicsServer3D.body_set_state(rid, PhysicsServer3D.BODY_STATE_LINEAR_VELOCITY, v.lerp(want_v, k))
		else:
			var prid := bodies[pi].get_rid()
			var pxf: Transform3D = PhysicsServer3D.body_get_state(prid, PhysicsServer3D.BODY_STATE_TRANSFORM)
			want_w = PhysicsServer3D.body_get_state(prid, PhysicsServer3D.BODY_STATE_ANGULAR_VELOCITY)
			var rel := target.global_of(body_bone[pi]).basis.inverse() * target.global_of(body_bone[i]).basis
			want_basis = pxf.basis * rel
		if k <= 0.0:
			continue
		var err := (want_basis.get_rotation_quaternion() * xf.basis.get_rotation_quaternion().inverse()).normalized()
		if err.w < 0.0:
			err = -err
		var ang := 2.0 * acos(clampf(err.w, -1.0, 1.0))
		var axis := Vector3(err.x, err.y, err.z)
		if axis.length_squared() > 1e-10:
			want_w += axis.normalized() * (ang / maxf(body_tau[i], 0.02))
		PhysicsServer3D.body_set_state(rid, PhysicsServer3D.BODY_STATE_ANGULAR_VELOCITY, w.lerp(want_w.limit_length(25.0), k))

## Dead and settled: the pose is kept on the skeleton, the bodies and the simulator go.
func freeze() -> void:
	if sim == null:
		return
	var sk := ped.skeleton
	var keep := _save_pose_global(sk)
	sim.physical_bones_stop_simulation()
	_apply_global(sk, keep)
	sim.queue_free()
	sim = null
	bodies.clear()
	mode = Mode.FROZEN
	set_physics_process(false)
	set_process(false)
	finished.emit(ped, false)

## The body bones' poses as the simulation leaves them (local poses from the bodies' transforms).
func _save_pose_global(sk: Skeleton3D) -> Dictionary:
	var inv := sk.global_transform.affine_inverse()
	var g := {}
	for i in bodies.size():
		g[body_bone[i]] = inv * bodies[i].global_transform
	return g

static func _apply_global(sk: Skeleton3D, g: Dictionary) -> void:
	var order: Array = g.keys()
	order.sort()
	var solved := {}
	for b in order:
		var p := sk.get_bone_parent(b)
		var pg: Transform3D
		if solved.has(p):
			pg = solved[p]
		elif p >= 0:
			pg = sk.get_bone_global_pose(p)
		else:
			pg = Transform3D()
		var local: Transform3D = pg.affine_inverse() * (g[b] as Transform3D)
		sk.set_bone_pose_position(b, local.origin)
		sk.set_bone_pose_rotation(b, local.basis.get_rotation_quaternion())
		solved[b] = g[b]

## Alive and settled: on the back or the front, the get-up clip (get_up@standard back / front) from where the body
## lies, the simulator's influence blending out over GETUP_BLEND_S.
func _begin_getup() -> void:
	mode = Mode.GETUP
	var rid := bodies[root_body].get_rid()
	var rxf: Transform3D = PhysicsServer3D.body_get_state(rid, PhysicsServer3D.BODY_STATE_TRANSFORM)
	var sk := ped.skeleton
	# the torso's front in the root bone's frame (the ped faces -Z in its node; at rest)
	var root_rest := AmbientPed.bind_global_rest(sk, body_bone[root_body])
	var front_local := root_rest.basis.inverse() * (sk.transform.basis.inverse() * Vector3(0, 0, -1))
	var front := (rxf.basis * front_local).normalized()
	var clip := "back" if front.y > 0.0 else "front"
	_getup_clip = clip
	var head := sk.find_bone("SKEL_Head")
	var head_w := sk.global_transform * sk.get_bone_global_pose(head) if head >= 0 else rxf
	var dict := "get_up@standard"
	if not CombatClips.ready(dict) or not CombatClips.has_clip(dict, clip):
		_hand_back()
		return
	# the clip's first frame: its root and head in skeleton space; the ped turned so the clip's head-to-root runs
	# where the body's does, and placed so the clip's root lies on the body's
	var cp := RagdollClipPose.make(sk, CombatClips.library(dict).get_animation(clip), PackedInt32Array([body_bone[root_body], head]))
	cp.sample(0.0)
	var c_root := sk.transform * cp.global_of(body_bone[root_body]).origin
	var c_head := sk.transform * cp.global_of(head).origin
	align_to(ped, c_root, c_head, rxf.origin, head_w.origin)
	CombatClips.play(ped, dict, clip, 0.0, true)
	ped.advance(0.0)
	_blend = 0.0
	_blend_len = GETUP_BLEND_S
	set_physics_process(false)
	set_process(true)

## Turns and places the ped node (yaw only) so a clip's root and head (node-local, `c_root` / `c_head`) land on
## the world points `w_root` / `w_head` (horizontally; the height from the floor under the root).
static func align_to(p: AmbientPed, c_root: Vector3, c_head: Vector3, w_root: Vector3, w_head: Vector3) -> void:
	var want := Vector2(w_head.x - w_root.x, w_head.z - w_root.z)
	var have := Vector2(c_head.x - c_root.x, c_head.z - c_root.z)
	if want.length() > 0.05 and have.length() > 0.05:
		# a yaw of psi about +Y adds psi to atan2(x, z)
		p.rotation.y = wrapf(atan2(want.x, want.y) - atan2(have.x, have.y), -PI, PI)
	var off := p.global_basis * c_root
	p.global_position = Vector3(w_root.x - off.x, p.global_position.y, w_root.z - off.z)
	p.snap_to_ground(w_root.y)

## ACTIVE and kept its balance: the simulator blends out over the clip's last RECOVER_BLEND_S while the clip plays.
func _begin_recover() -> void:
	if _recovering:
		return
	_recovering = true
	mode = Mode.GETUP
	CombatClips.play(ped, target_dict, target_clip, 0.0, true)
	ped.player.seek(t, true)
	ped.advance(0.0)
	_blend = 0.0
	_blend_len = RECOVER_BLEND_S
	set_physics_process(false)
	set_process(true)

func _process(dt: float) -> void:
	if mode != Mode.GETUP:
		return
	if sim == null or not is_instance_valid(ped):
		_abandon()
		return
	# the population only advances the ped's clip at its LOD rate: here every frame while it blends / gets up
	ped.advance(dt)
	_blend += dt
	sim.influence = clampf(1.0 - _blend / _blend_len, 0.0, 1.0)
	if _blend >= _blend_len and sim != null:
		sim.physical_bones_stop_simulation()
		sim.queue_free()
		sim = null
		bodies.clear()
	if sim == null and (ped.player.current_animation_position >= ped.clip_length() - 0.1 or not ped.player.is_playing()):
		_hand_back()

func _hand_back() -> void:
	if sim != null:
		sim.physical_bones_stop_simulation()
		sim.queue_free()
		sim = null
	bodies.clear()
	set_process(false)
	set_physics_process(false)
	mode = Mode.FROZEN
	finished.emit(ped, true)
	queue_free()

## The ped went away (released by its population, freed): everything stops.
func _abandon() -> void:
	if sim != null and is_instance_valid(sim):
		sim.queue_free()
	sim = null
	bodies.clear()
	set_process(false)
	set_physics_process(false)
	mode = Mode.FROZEN
	finished.emit(ped, not dead)
	queue_free()

func is_live() -> bool:
	return sim != null and mode in [Mode.PASSIVE, Mode.ACTIVE]

## A body's world position (the root's by default): the ragdoll's location.
func root_position() -> Vector3:
	return bodies[root_body].global_position if not bodies.is_empty() else ped.global_position
