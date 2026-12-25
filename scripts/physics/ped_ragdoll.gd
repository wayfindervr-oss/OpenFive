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
## (Jolt round 2, INFERRED) the recover blend's extra length per radian the chest is bent from upright, and its cap
const RECOVER_BLEND_PER_RAD := 0.5
const RECOVER_BLEND_MAX_S := 0.9
static var recover_blend_last := 0.0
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

## Jolt trial 12-08 (ragdoll hit fixes; QC_OLD_RAGDOLL_HITS=1: before): a shot's push goes to the struck part and
## what is near it (radial, `start`'s `radial`), not to the legs by height as a car's bumper; a ped shot while its
## ragdoll runs takes the hit on its bodies (`push_at`); a lethal shot to a ragdolling ped turns its ragdoll into the
## dying one (`die`) instead of a death clip fighting the simulation.
static func old_hits() -> bool:
	return OS.get_environment("QC_OLD_RAGDOLL_HITS") == "1"

## (shot reactions round 2) the bodies' cost: see FORMATS.md "Deaths cheaper". QC_OLD_RAGDOLL_COST=1: before
static var lean := OS.get_environment("QC_OLD_RAGDOLL_COST") != "1"

static var _docs: Dictionary = {}
static var built_total := 0
static var build_us_last := 0
## (Jolt round 2) the last start()'s cost (us): the simulation's start, the bodies' velocities
static var start_us_last := 0
## (Jolt round 2) the last build's parts (us): bodies made, joints set, added to the tree, placed / joints re-made
static var build_parts_us: Array = []

var ped: AmbientPed
## (shot reactions 12-24) a shot ped's controller: it drives the bodies instead of _drive, until the ped is down for good
## or stands again. null: the ragdolls of car hits, falls and blasts, as before
var brain: ShotReact
var of_shot := false             ## (round 3) a bullet's, also while it gets up (`brain` is gone then)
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
var getup_rate := 1.0            ## (round 2) the get-up's pace, and the clip time its owner has it back at (0: its end)
var getup_to := 0.0
var getup_way := Vector3.ZERO    ## its root motion, m a second of the clip (ped frame)
var down_dict := ""              ## (fall_into) the clip the body blends into once down, instead of the get-up
var down_clip := ""
var _recovering := false
var stand_after := false         ## (shot reactions 12-24) handed back as soon as the blend is over (its clip is the standing one)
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

## (Jolt round 2) spare body sets, per doc ("fred" / "wilma"): the doc's bodies in its order, detached (no physics), each
## with its shape, mass, damping and joint limits. RagdollPool.prepare makes one a physics step while it is idle, so a
## hit's build only names, places and adds them (the first hit's 2-4 ms on the desktop proxy under Jolt, 1-2 under
## GodotPhysics: making the 21 nodes and setting their joints was half of it). QC_OLD_RAGDOLL_HITS=1: none.
const SPARES := 4
static var _spares := {"fred": [], "wilma": []}
static var spares_used := 0

static func _make_body(b: Dictionary, j: Dictionary) -> PhysicalBone3D:
	var pb := PhysicalBone3D.new()
	pb.mass = maxf(float(b.get("mass", 1.0)), 0.2)
	pb.friction = 0.9
	pb.bounce = 0.0
	pb.linear_damp = LINEAR_DAMP
	pb.angular_damp = ANGULAR_DAMP
	pb.can_sleep = true
	pb.collision_layer = LAYER
	pb.collision_mask = 1
	var cs := CollisionShape3D.new()
	cs.shape = _shape(b["shape"])
	pb.add_child(cs)
	if not j.is_empty():
		_setup_joint(pb, j, null, -1)
	return pb

## Makes one missing spare set; false when every doc has its SPARES (or there is no data).
static func prepare_spare() -> bool:
	if old_hits() or not available():
		return false
	for female in [false, true]:
		var k := "wilma" if female else "fred"
		if (_spares[k] as Array).size() >= SPARES:
			continue
		var d := doc_for(female)
		if d.is_empty():
			continue
		var joints := {}
		for j in d.get("joints", []):
			joints[str(j["child"])] = j
		var set_: Array = []
		for b in d.get("bodies", []):
			set_.append(_make_body(b, joints.get(str(b["bone"]), {})))
		(_spares[k] as Array).append(set_)
		return true
	return false

static func _take_spare(female: bool) -> Array:
	var l: Array = _spares["wilma" if female else "fred"]
	if l.is_empty():
		return []
	spares_used += 1
	return l.pop_back()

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
	var saved := _save_pose(sk) if ShotTuning.on else []
	if ShotTuning.on:
		# (shot reactions 12-24) the skeleton at its rest BEFORE the simulator joins it: the simulator keeps its own copy of
		# the pose from that moment, and the joints are made from that copy as the bodies are added. Before, they were made
		# in the pose the ped was in, their limits counted from it: a ped hit with a knee bent could not stretch it again.
		sk.reset_bone_poses()
	sk.add_child(sim)
	if ShotTuning.on:
		# (shot reactions 12-24) before the roll bones' modifier (PedHelperBones: the thighs' and forearms' skin follows
		# them): run after it, the simulator turned the thighs away from under their skin
		sk.move_child(sim, 0)
	var root_i := sk.find_bone("SKEL_ROOT")
	var by_bone := {}
	var pelvis := sk.find_bone("SKEL_Pelvis")
	# the ped skeleton's rest pose while the joints are made: their limits are relative to the rest, as the game's
	if not ShotTuning.on:
		saved = _save_pose(sk)
		sk.reset_bone_poses()
	# (Jolt round 2) a spare set of bodies made ahead of need (prepare_spare: shapes, masses, joint limits) when there
	# is one: the hit only names them for this skeleton, places them and adds them to the space
	var spare := {}
	var spare_set: Array = _take_spare(p.female)
	if not spare_set.is_empty():
		var bl: Array = d.get("bodies", [])
		for k in mini(bl.size(), spare_set.size()):
			spare[str(bl[k]["bone"])] = k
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
		var bk := int(spare.get(bname, -1))
		var pb: PhysicalBone3D = spare_set[bk] if bk >= 0 else _make_body(b, {})
		pb.name = "B_" + sk.get_bone_name(bi)
		pb.bone_name = sk.get_bone_name(bi)
		var sd: Dictionary = b["shape"]
		(pb.get_child(0) as CollisionShape3D).transform = rel * _shape_xf(sd)
		if bk >= 0:
			pb.set_meta("qc_spare", true)
		by_bone[bname] = bodies.size()
		bodies.append(pb)
		body_bone.append(bi)
		body_parent.append(-1)
		body_strength.append(1.0)
		body_tau.append(DRIVE_TAU)
	for k in spare_set.size():
		var sb: PhysicalBone3D = spare_set[k]
		if not sb.has_meta("qc_spare"):
			sb.free()   # (a body this skeleton has no bone for)
	if bodies.is_empty():
		_restore_pose(sk, saved)
		sim.queue_free()
		sim = null
		return false
	root_body = by_bone.get("SKEL_Pelvis", 0)
	var t1 := Time.get_ticks_usec()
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
			if not pb.has_meta("qc_spare"):
				_setup_joint(pb, j, sk, body_bone[i])
			var m: Dictionary = j.get("muscle", {})
			body_strength[i] = clampf(float(m.get("strength", 100.0)) / 100.0, 0.2, 2.0)
			body_tau[i] = DRIVE_TAU / clampf(0.5 + float(m.get("stiffness", 0.5)), 0.5, 3.0) * 1.5
		else:
			pb.joint_type = PhysicalBone3D.JOINT_TYPE_NONE
	var t2 := Time.get_ticks_usec()
	for pb in bodies:
		sim.add_child(pb)
	var t3 := Time.get_ticks_usec()
	# the bodies placed at the rest pose now (the joints are made from their transforms), then the pose is back
	for i in bodies.size():
		bodies[i].global_transform = sk.global_transform * sk.get_bone_global_pose(body_bone[i])
	for pb in bodies:
		pb.joint_offset = pb.joint_offset   # (re-made at the rest pose)
	_restore_pose(sk, saved)
	_rest_built = true
	built_total += 1
	build_us_last = Time.get_ticks_usec() - t0
	build_parts_us = [t1 - t0, t2 - t1, t3 - t2, Time.get_ticks_usec() - t3]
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
## (shot reactions 12-24) MEASURED: the engine's joint angle is the parent's against the child (both physics engines; one
## joint of a built ragdoll turned by hand): the data's limits went in mirrored, so knees bent forwards, thighs swung 90
## degrees back and 21 forwards, spines folded backwards. They go in negated and swapped now. QC_OLD_SHOT_REACT=1: before.
static func _lim(a: Array) -> Array:
	return [-float(a[1]), -float(a[0])] if ShotTuning.on else a

static func _setup_joint(pb: PhysicalBone3D, j: Dictionary, sk: Skeleton3D, _bi: int) -> void:
	if str(j.get("kind", "")) == "1dof":
		pb.joint_type = PhysicalBone3D.JOINT_TYPE_HINGE
		# Godot's hinge turns about the joint frame's Z: Z onto the bone's Y
		pb.joint_rotation = Vector3(-PI * 0.5, 0.0, 0.0)
		var a: Array = _lim(j.get("angle", j.get("rage_limits", [-2.4, 0.0])))
		pb.set("joint_constraints/angular_limit_enabled", true)
		pb.set("joint_constraints/angular_limit_lower", rad_to_deg(float(a[0])))
		pb.set("joint_constraints/angular_limit_upper", rad_to_deg(float(a[1])))
		return
	pb.joint_type = PhysicalBone3D.JOINT_TYPE_6DOF
	pb.joint_rotation = Vector3.ZERO
	var tw: Array = _lim(j.get("twist", [-0.3, 0.3]))
	var l1: Array = _lim(j.get("lean1", [-0.5, 0.5]))
	var l2: Array = _lim(j.get("lean2", [-0.5, 0.5]))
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

## (round 2) The drawn model stays where it is in the world while its bodies move and the ped's node follows them: the
## engine takes a body's place into the skeleton's frame BEFORE the controller moves the node in the same step, so the
## whole drawn ped was ahead of its bodies by the node's last move (4 cm at 3 m/s: feet that slid with every change of
## speed), and every move went through all the model's nodes. unanchor: back under the ped, at every end of a ragdoll.
var _model: Node3D
var _model_xf := Transform3D()

func anchor() -> void:
	if not lean or _model != null or ped == null or ped.skeleton == null:
		return
	var m := ped.skeleton as Node3D
	var top: Node = ped.get("sp") if ped.has_method("script_velocity") else ped   # (a mission character's model: script_ped_body.gd)
	while m != null and m.get_parent() != top:
		m = m.get_parent() as Node3D
	if m == null:
		return
	_model = m
	_model_xf = m.transform
	m.top_level = true

func unanchor() -> void:
	if _model != null and is_instance_valid(_model):
		_model.top_level = false
		_model.transform = _model_xf
	_model = null

## Starts the simulation from the ped's current pose. `vel`: the body's velocity before the hit (world m/s);
## `hit_vel`: the velocity the struck part takes (world m/s; 0 for none) at `hit_at` (world), carried by the bodies
## below `hit_top` (world y) fully and fading over the metre above (the car's bumper and bonnet: the legs go, the
## torso pivots over); `spin`: extra angular velocity (rad/s) of every body. `radial` > 0 (a bullet): instead of the
## height rule, the bodies within `radial` m of `hit_at` take `hit_vel` fading with the distance (the struck part
## whole).
func start(p_mode: int, vel: Vector3, hit_vel: Vector3, hit_at: Vector3, hit_top: float, spin := Vector3.ZERO, radial := 0.0) -> void:
	var t0 := Time.get_ticks_usec()
	mode = p_mode
	t = 0.0
	still_t = 0.0
	sim.physical_bones_start_simulation()
	var near_i := _nearest_body(hit_at) if radial > 0.0 else -1
	# (Jolt trial 12-08) a spin turns the body as a whole: each body's velocity gets spin x its offset from the centre
	# of mass. Before (QC_OLD_RAGDOLL_HITS=1), every body took the same velocity and its own spin, so a blast or a fast
	# car threw the ped as an upright plank for its first ~0.8 s.
	var com := Vector3.ZERO
	var turn := false
	if spin != Vector3.ZERO and not old_hits():
		var m := 0.0
		for i in bodies.size():
			com += _centre(i) * bodies[i].mass
			m += bodies[i].mass
		com /= maxf(m, 0.001)
		turn = true
	# (round 2) a thrown body (a blast, a car, a fall) meets the ground on the way, not a step of 15 cm later
	var fast := lean and brain == null
	for i in bodies.size():
		var pb := bodies[i]
		var rid := pb.get_rid()
		PhysicsServer3D.body_set_enable_continuous_collision_detection(rid, fast)
		var y := pb.global_position.y
		var w := clampf(1.0 - (y - hit_top), 0.0, 1.0) if hit_vel != Vector3.ZERO else 0.0
		# the parts nearest the contact take its velocity whole
		if hit_vel != Vector3.ZERO and pb.global_position.distance_to(hit_at) < 0.45:
			w = 1.0
		if radial > 0.0:
			w = 1.0 if i == near_i else clampf(1.0 - _centre(i).distance_to(hit_at) / radial, 0.0, 1.0)
		var v := vel.lerp(hit_vel, w)
		var sw := spin * w
		if turn:
			v += sw.cross(_centre(i) - com)
		v = v.limit_length(MAX_BODY_V)
		PhysicsServer3D.body_set_state(rid, PhysicsServer3D.BODY_STATE_LINEAR_VELOCITY, v)
		PhysicsServer3D.body_set_state(rid, PhysicsServer3D.BODY_STATE_ANGULAR_VELOCITY, sw)
	set_physics_process(true)
	set_process(true)
	start_us_last = Time.get_ticks_usec() - t0

## (Jolt round 2) the bodies ignore `other` for `secs` (a struck bike's rider: thrown from inside the bike's hull, its
## bodies were held in it by Jolt's contacts and slid along with the bike, 0.8 m from the seat; GodotPhysics pushed them
## out). QC_OLD_RAGDOLL_HITS=1: none.
func ignore_for(other: PhysicsBody3D, secs: float) -> void:
	if other == null or old_hits():
		return
	for pb in bodies:
		pb.add_collision_exception_with(other)
	var held: Array[PhysicalBone3D] = bodies.duplicate()
	get_tree().create_timer(secs, false, true).timeout.connect(func() -> void:
		if not is_instance_valid(other):
			return
		for pb in held:
			if is_instance_valid(pb) and pb.is_inside_tree():
				pb.remove_collision_exception_with(other))

## A body's shape centre (world): the bone's head is its origin, the part's middle is its shape's.
func _centre(i: int) -> Vector3:
	var pb := bodies[i]
	for c in pb.get_children():
		if c is CollisionShape3D:
			return (c as CollisionShape3D).global_position
	return pb.global_position

func _nearest_body(at: Vector3) -> int:
	var best := -1
	var bd := INF
	for i in bodies.size():
		var d := _centre(i).distance_squared_to(at)
		if d < bd:
			bd = d
			best = i
	return best

## Where a bone is while the ragdoll simulates: its body's position (the skeleton's pose read outside the simulator's
## write is the animation's, up to a metre off for a falling body). The pelvis is the SKEL_ROOT body. INF without one.
func body_point(bone: String) -> Vector3:
	if sim == null:
		return Vector3.INF
	var b := sim.get_node_or_null("B_" + (("SKEL_ROOT") if bone == "SKEL_Pelvis" else bone)) as PhysicalBone3D
	if b == null:
		return Vector3.INF
	# (the shape's centre: the pelvis body sits on SKEL_ROOT, whose origin is at the feet)
	for c in b.get_children():
		if c is CollisionShape3D:
			return (c as CollisionShape3D).global_position
	return b.global_position

## (round 3) Where a bone's joint is while the ragdoll simulates: on its body, or on the body of the bone it hangs from (the
## pelvis bone on SKEL_ROOT's, toes and fingers). INF: none of them has a body.
func bone_point(bone: int) -> Vector3:
	var sk := ped.skeleton
	var q := bone
	while q >= 0:
		var i := body_bone.find(q)
		if i >= 0 and i < bodies.size():
			if q == bone:
				return bodies[i].global_position
			return bodies[i].global_transform * (sk.get_bone_global_rest(q).affine_inverse() * sk.get_bone_global_rest(bone)).origin
		q = sk.get_bone_parent(q)
	return Vector3.INF

## The way a bone points up when its ped stands, as its body lies now.
func bone_up(bone: String) -> Vector3:
	var b := ped.skeleton.find_bone(bone)
	var i := body_bone.find(b)
	if i < 0 or i >= bodies.size():
		return Vector3.UP
	var up := (ped.skeleton.global_basis * ped.skeleton.get_bone_global_rest(b).basis).orthonormalized().inverse() * Vector3.UP
	return (bodies[i].global_basis.orthonormalized() * up).normalized()

## A hit on the running ragdoll (a bullet into a staggering ped or a falling body): the struck body takes `dv` (m/s,
## added), the bodies within `radial` m a share fading with the distance.
func push_at(at: Vector3, dv: Vector3, radial := 0.5) -> void:
	if not is_live():
		return
	var near_i := _nearest_body(at)
	for i in bodies.size():
		var w := 1.0 if i == near_i else clampf(1.0 - _centre(i).distance_to(at) / radial, 0.0, 1.0)
		if w <= 0.0:
			continue
		var rid := bodies[i].get_rid()
		var v: Vector3 = PhysicsServer3D.body_get_state(rid, PhysicsServer3D.BODY_STATE_LINEAR_VELOCITY)
		PhysicsServer3D.body_set_state(rid, PhysicsServer3D.BODY_STATE_LINEAR_VELOCITY, (v + dv * w).limit_length(MAX_BODY_V))
		PhysicsServer3D.body_set_state(rid, PhysicsServer3D.BODY_STATE_SLEEPING, false)
	still_t = 0.0

## Killed while the ragdoll runs: it becomes the dying one. An active stagger loses its balance now (the support and
## the muscles let go as a fall's do), then lies still and freezes as a dead body.
func die() -> void:
	dead = true
	if brain != null:
		brain.die()
		return
	_back_to_sim()
	if mode == Mode.ACTIVE:
		fall_after = t if fall_after < 0.0 else minf(fall_after, t)

## (Jolt round 2) A conscious ragdoll goes down into a clip that lies on the ground (the writhe a hit starts during a
## stagger): it loses its balance now and, once it lies still, blends into `clip` of `dict_name` where the get-up would
## play (GTA V: a ped shot down mid-stumble falls, then writhes; before, the writhe's standing to_writhe clip took the
## crouched body back up first). False when there is no conscious ragdoll (dead, frozen, none) or QC_OLD_RAGDOLL_HITS=1.
func fall_into(dict_name: String, clip: String) -> bool:
	if sim == null or dead or old_hits() or mode not in [Mode.ACTIVE, Mode.GETUP]:
		return false
	if brain != null:
		down_dict = dict_name
		down_clip = clip
		mode = Mode.ACTIVE
		sim.influence = 1.0
		brain.collapse()
		return true
	if mode == Mode.GETUP and not _recovering:
		return false   # (already getting up from the floor: the caller's clip plays as before)
	down_dict = dict_name
	down_clip = clip
	_back_to_sim()
	fall_after = t if fall_after < 0.0 else minf(fall_after, t)
	return true

## A recover blend under way (GETUP after keeping the balance): back to the simulation, the drive's tracking on.
func _back_to_sim() -> void:
	if mode != Mode.GETUP or not _recovering or sim == null:
		return
	_recovering = false
	sim.influence = 1.0
	mode = Mode.ACTIVE
	set_process(false)
	set_physics_process(true)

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
	if brain != null:
		brain.step(dt)
		FrameProbe.add("ragdoll.physics", Time.get_ticks_usec() - tu)
		return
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

## The data's limits of a bone's joint: [[twist], [lean1], [lean2]] (rad about the bone's x, y, z against its rest).
func limits_of(bone: String) -> Array:
	for j in doc_for(ped.female).get("joints", []):
		if str(j["child"]) == bone and j.has("lean1"):
			return [j["twist"], j["lean1"], j["lean2"]]
	return [[-PI, PI], [-PI, PI], [-PI, PI]]

## (round 2; ShotReact's dead body, down and limp) At rest as it is seen: every joint slower than REST_V for REST_S.
var _rest_at := PackedVector3Array()
func settle_quick(states: Array[PhysicsDirectBodyState3D], dt: float) -> void:
	var first := _rest_at.size() != states.size()
	if first:
		_rest_at.resize(states.size())
	var far := ShotTuning.REST_V * dt
	far *= far
	var moving := first
	for i in states.size():
		var o := states[i].transform.origin
		if not moving and o.distance_squared_to(_rest_at[i]) > far:
			moving = true
		_rest_at[i] = o
	still_t = 0.0 if moving else still_t + dt
	if still_t >= ShotTuning.REST_S or t > MAX_SIM_S:
		freeze()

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
	unanchor()
	var keep := _save_pose_global(sk)
	sim.physical_bones_stop_simulation()
	_apply_global(sk, keep)
	if lean:
		# (round 2) a corpse costs nothing: its skeleton is updated on a pose change only again (the simulator had switched it
		# to every frame: each corpse sent all its skins' binds to the renderer 72 times a second for its 30 s), and
		# the ped's own processing is off, as after a death clip
		sk.remove_child(sim)
		PedHelperBones.on_pose_change_only(sk)
	sim.queue_free()
	sim = null
	bodies.clear()
	mode = Mode.FROZEN
	set_physics_process(false)
	set_process(false)
	if lean and dead:
		ped.process_mode = Node.PROCESS_MODE_DISABLED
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
	var was_shot := lean and brain != null
	brain = null
	mode = Mode.GETUP
	var hold := RagdollBlend.take(self) if ShotTuning.on else null
	unanchor()
	var rid := bodies[root_body].get_rid()
	var rxf: Transform3D = PhysicsServer3D.body_get_state(rid, PhysicsServer3D.BODY_STATE_TRANSFORM)
	var sk := ped.skeleton
	# the torso's front in the root bone's frame (the ped faces -Z in its node; at rest)
	var root_rest := AmbientPed.bind_global_rest(sk, body_bone[root_body])
	var front_local := root_rest.basis.inverse() * (sk.transform.basis.inverse() * Vector3(0, 0, -1))
	var front := (rxf.basis * front_local).normalized()
	var clip := "back" if front.y > 0.0 else "front"
	var near := []
	if ShotTuning.on:
		near = _nearest_getup(rxf, "get_up@standard", ["back", "front"], was_shot)
		clip = near[0]
	_getup_clip = clip
	var head := sk.find_bone("SKEL_Head")
	var head_w := sk.global_transform * sk.get_bone_global_pose(head) if head >= 0 else rxf
	if ShotTuning.on:
		# (shot reactions 12-24) the head's body: the skeleton's own pose here is the clip's from before the fall, so a ped
		# could get up the other way round from how it lay, turning through the floor
		for i in bodies.size():
			if body_bone[i] == head:
				head_w = bodies[i].global_transform
	var dict := "get_up@standard"
	if down_clip != "" and CombatClips.ready(down_dict) and CombatClips.has_clip(down_dict, down_clip):
		dict = down_dict
		clip = down_clip
		_getup_clip = clip
		if ShotTuning.on:
			near = _nearest_getup(rxf, dict, [clip])
		stand_after = ShotTuning.on   # (a loop on the ground: its owner has it once the blend is over)
	if not CombatClips.ready(dict) or not CombatClips.has_clip(dict, clip):
		if hold != null:
			hold.free()
		_hand_back()
		return
	# the clip's first frame: its root and head in skeleton space; the ped turned so the clip's head-to-root runs
	# where the body's does, and placed so the clip's root lies on the body's
	# (round 2: a shot person is up again in 1.45 s, as the game's: the part of the clip that rises, at its pace)
	var cut := Vector2.ZERO
	if was_shot and dict == "get_up@standard" and near.size() > 3:
		cut = Vector2(float(near[3]), float(ShotTuning.GETUP_TO[clip]))
	var cp := RagdollClipPose.make(sk, CombatClips.library(dict).get_animation(clip), PackedInt32Array([body_bone[root_body], head]))
	cp.sample(cut.x)
	var c_root := sk.transform * cp.global_of(body_bone[root_body]).origin
	var c_head := sk.transform * cp.global_of(head).origin
	if near.is_empty():
		align_to(ped, c_root, c_head, rxf.origin, head_w.origin)
	else:
		ped.rotation.y = wrapf(ped.rotation.y + float(near[1]), -PI, PI)
		align_to(ped, c_root, c_root, rxf.origin, rxf.origin)   # (its place only)
		if ShotReact.DBG:
			print("GETUP ", near, " ", ped.global_rotation)
	CombatClips.play(ped, dict, clip, 0.0, true)
	if cut != Vector2.ZERO:
		ped.player.seek(cut.x, true)
		getup_rate = maxf((cut.y - cut.x) / ShotTuning.GETUP_S, 1.0)
		getup_to = cut.y
		var a := CombatClips.library(dict).get_animation(clip)
		if a.has_meta("mover_distance"):
			getup_way = (a.get_meta("mover_distance") as Vector3) / (cut.y - cut.x)
	ped.advance(0.0)
	_blend = 0.0
	_blend_len = GETUP_BLEND_S
	set_physics_process(false)
	set_process(true)
	if ShotTuning.on:
		_release(hold)

## (shot reactions 12-24) The get-up whose first pose has the hips turned as they lie, over every turn of the ped about the
## vertical, and that turn: [clip, turn (rad), the angle left between them]. (Before: by the bones' axes and by the line
## from the hips to the head, which a folded body does not have: some peds rolled over through the floor in the blend.)
func _nearest_getup(rxf: Transform3D, dict: String, clips: Array, shot := false) -> Array:
	var best := [clips[0], 0.0, INF, 0.0]
	var sk := ped.skeleton
	if shot:
		# (round 2: by the hips' height too, so who is on his knees comes up from there, not from a seat)
		var pel := sk.find_bone("SKEL_Pelvis")
		for s: Array in ShotTuning.GETUP_FROM:
			if not CombatClips.ready(dict) or not CombatClips.has_clip(dict, s[0]):
				continue
			var cp := RagdollClipPose.make(sk, CombatClips.library(dict).get_animation(s[0]), PackedInt32Array([body_bone[root_body], pel]))
			cp.sample(s[1])
			var g := sk.global_basis.orthonormalized() * cp.global_of(body_bone[root_body]).basis.orthonormalized()
			var d := rxf.basis.orthonormalized() * g.inverse()
			var yaw := atan2(d.z.x - d.x.z, d.x.x + d.z.z)
			var left := (Basis(Vector3.UP, yaw).inverse() * d).get_rotation_quaternion().get_angle()
			left += 2.0 * absf((sk.global_transform * cp.global_of(pel)).origin.y - root_centre().y)
			if left < float(best[2]):
				best = [s[0], yaw, left, s[1]]
		return best
	for c: String in clips:
		if not CombatClips.ready(dict) or not CombatClips.has_clip(dict, c):
			continue
		var cp := RagdollClipPose.make(sk, CombatClips.library(dict).get_animation(c), PackedInt32Array([body_bone[root_body]]))
		cp.sample(0.0)
		var g := sk.global_basis.orthonormalized() * cp.global_of(body_bone[root_body]).basis.orthonormalized()
		var d := rxf.basis.orthonormalized() * g.inverse()
		var yaw := atan2(d.z.x - d.x.z, d.x.x + d.z.z)
		var left := (Basis(Vector3.UP, yaw).inverse() * d).get_rotation_quaternion().get_angle()
		if left < float(best[2]):
			best = [c, yaw, left]
	return best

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
	# (Jolt round 2) the blend's length grows with how far the body is bent from the clip's upright pose: a stagger
	# doubled over snapped upright in the fixed 0.3 s (both engines). QC_OLD_RAGDOLL_HITS=1: 0.3 s.
	# (the chest body against the clip's chest at this time: the bones' own axes are not upright)
	if not old_hits() and sim != null and target != null:
		var ci := -1
		for i in bodies.size():
			if bodies[i].name == "B_SKEL_Spine3":
				ci = i
		if ci >= 0:
			target.sample(t)
			var want := (ped.skeleton.global_transform * target.global_of(body_bone[ci])).basis.get_rotation_quaternion()
			var have := bodies[ci].global_basis.get_rotation_quaternion()
			var bend := have.angle_to(want)
			_blend_len = clampf(RECOVER_BLEND_S + bend * RECOVER_BLEND_PER_RAD, RECOVER_BLEND_S, RECOVER_BLEND_MAX_S)
	recover_blend_last = _blend_len
	set_physics_process(false)
	set_process(true)

## (shot reactions 12-24) The bodies go now, the pose they ended in is held on the skeleton and fades (RagdollBlend).
var held: RagdollBlend
func _release(m: RagdollBlend) -> void:
	var sk := ped.skeleton
	sim.physical_bones_stop_simulation()
	sk.remove_child(sim)
	sim.queue_free()
	sim = null
	bodies.clear()
	held = m
	held.floor_y = ped.global_position.y
	sk.add_child(held)
	sk.move_child(held, 0)

func _process(dt: float) -> void:
	if mode != Mode.GETUP:
		return
	# (shot reactions 12-24: the simulator is gone once its share has faded, and that counted as "the ped went away" in the
	# next frame: every get-up was cut off 0.45 s in, the ped popping from the floor to its feet)
	if not is_instance_valid(ped) or sim == null and not ShotTuning.on:
		_abandon()
		return
	# the population only advances the ped's clip at its LOD rate: here every frame while it blends / gets up
	ped.advance(dt * getup_rate)
	if getup_way != Vector3.ZERO and sim == null:
		ped.global_position += ped.global_basis * (getup_way * (dt * getup_rate))   # (the clip's own way: forward off its back)
	_blend += dt
	if held != null:
		var u := clampf(_blend / _blend_len, 0.0, 1.0)
		held.weight = 1.0 - u * u * (3.0 - 2.0 * u)
		held.age = _blend - 1.0 / 72.0
		if u >= 1.0:
			held.drop()
			held = null
	if sim != null:
		sim.influence = clampf(1.0 - _blend / _blend_len, 0.0, 1.0)
	if _blend >= _blend_len and sim != null:
		_drop_sim()
	if sim == null and held == null and (stand_after or getup_to > 0.0 and ped.player.current_animation_position >= getup_to or ped.player.current_animation_position >= ped.clip_length() - 0.1 or not ped.player.is_playing()):
		_hand_back()

func _hand_back() -> void:
	unanchor()
	if held != null:
		held.drop()
		held = null
	_drop_sim()
	set_process(false)
	set_physics_process(false)
	mode = Mode.FROZEN
	finished.emit(ped, true)
	queue_free()

## The simulator off the skeleton and gone, the skeleton updated on a pose change only again (round 3: every end of a ragdoll
## that has one comes through here; the recover blend's end, a hand-back and _abandon had left it updating every frame).
func _drop_sim() -> void:
	bodies.clear()
	if sim == null or not is_instance_valid(sim):
		sim = null
		return
	sim.physical_bones_stop_simulation()
	var sk: Skeleton3D = ped.skeleton if ped != null and is_instance_valid(ped) else null
	if sk != null and is_instance_valid(sk) and sim.get_parent() == sk:
		sk.remove_child(sim)
		if lean:
			PedHelperBones.on_pose_change_only(sk)
	sim.queue_free()
	sim = null

## (round 3) Gone at once, nobody told: the ped is released, or a new ragdoll takes over (`keep`: from the pose as drawn).
func take_away(keep := false) -> void:
	set_process(false)
	set_physics_process(false)
	brain = null
	if keep and sim != null and not bodies.is_empty():
		var w := sim.influence
		var m := RagdollBlend.take(self)
		_release(m)
		m.weight = w
	unanchor()
	if held != null:
		if keep:
			held.bake()
		else:
			held.drop()
		held = null
	_drop_sim()
	mode = Mode.FROZEN
	if get_parent() != null:
		get_parent().remove_child(self)
	queue_free()

## The ped went away (released by its population, freed): everything stops.
func _abandon() -> void:
	if ped != null and is_instance_valid(ped):
		unanchor()
	if held != null and is_instance_valid(held):
		held.drop()
	held = null
	_drop_sim()
	set_process(false)
	set_physics_process(false)
	mode = Mode.FROZEN
	finished.emit(ped, not dead)
	queue_free()

## The hips (the pelvis body's own middle).
func root_centre() -> Vector3:
	return _centre(root_body) if not bodies.is_empty() else ped.global_position

func is_live() -> bool:
	return sim != null and mode in [Mode.PASSIVE, Mode.ACTIVE]

## A body's world position (the root's by default): the ragdoll's location.
func root_position() -> Vector3:
	return bodies[root_body].global_position if not bodies.is_empty() else ped.global_position
