class_name ShotReact
extends RefCounted
## What a shot person's body does (shot reactions round 12-24): the controller of a PedRagdoll whose ped was hit by a
## bullet. The bodies are the game's own ragdoll; the numbers are ShotTuning's (the game's shot tuning where it has one);
## the controller is ours (no NaturalMotion code or behaviour is reproduced; FORMATS.md "Shot reactions").
##
##   hit       the bullet's impulse (weapons.meta ForceHitPed x the game's multipliers) jolts the struck body and,
##             fading over the joints, its neighbours; the spine and neck snap with it and part of the way back; the
##             muscles above the hips are gone for a moment; the whole ped takes the impulse into its balance.
##   BALANCE   the hips move as a linear inverted pendulum over the feet (the textbook capture-point model): while the
##             capture point leaves the planted feet, a foot steps to where it will be. Planted feet stay where they
##             are, the legs reach from the hips to the feet (two-bone IK, followed by the leg bodies' velocities).
##             The upper body hangs loosely on its muscles; a hand goes to the wound; a shot leg gives way.
##   KNEEL     down on one knee, then up again
##   FALL      the balance is lost (out of steps, over the edge of the feet, legs gone): the hips are let go, the arms
##             reach for the ground, the muscles fade; a living ped lies a while and gets up, a dead one goes limp
##   SETTLE    steady: the muscles bring the body to its standing clip, the feet to their place
## Then the standing clip takes over (RagdollBlend).
##
## A dying ped goes the same way with its legs giving out under it; a head shot switches the muscles off at once.

enum Phase { BALANCE, KNEEL, FALL, SETTLE }

const OMEGA2 := 10.3        ## g / the hips' height (1/s2)
const OMEGA := 3.21
const NAMES := ["SKEL_ROOT", "SKEL_Spine_Root", "SKEL_Spine1", "SKEL_Spine2", "SKEL_Spine3", "SKEL_Neck_1", "SKEL_Head",
	"SKEL_L_Clavicle", "SKEL_L_UpperArm", "SKEL_L_Forearm", "SKEL_L_Hand",
	"SKEL_R_Clavicle", "SKEL_R_UpperArm", "SKEL_R_Forearm", "SKEL_R_Hand",
	"SKEL_L_Thigh", "SKEL_L_Calf", "SKEL_L_Foot", "SKEL_R_Thigh", "SKEL_R_Calf", "SKEL_R_Foot"]
enum { PELVIS, SP0, SP1, SP2, SP3, NECK, HEAD, LCLAV, LUA, LFA, LHAND, RCLAV, RUA, RFA, RHAND, LTH, LCA, LFT, RTH, RCA, RFT }
## PedCombat.body_part -> the body it is
const PART_BODY := {"BUTTOCKS": PELVIS, "SPINE0": SP0, "SPINE1": SP1, "SPINE2": SP2, "SPINE3": SP3, "NECK": NECK, "HEAD": HEAD,
	"THIGH_LEFT": LTH, "SHIN_LEFT": LCA, "FOOT_LEFT": LFT, "THIGH_RIGHT": RTH, "SHIN_RIGHT": RCA, "FOOT_RIGHT": RFT,
	"CLAVICLE_LEFT": LCLAV, "UPPER_ARM_LEFT": LUA, "LOWER_ARM_LEFT": LFA, "HAND_LEFT": LHAND,
	"CLAVICLE_RIGHT": RCLAV, "UPPER_ARM_RIGHT": RUA, "LOWER_ARM_RIGHT": RFA, "HAND_RIGHT": RHAND}
const T := preload("res://scripts/physics/shot_tuning.gd")

static var DBG := OS.get_environment("QC_SR_DBG") == "1"
static var step_us := 0          ## the controllers' time in the last physics step, all of them (perf)
static var _step_frame := -1
static var last: ShotReact       ## the newest (tests)

var r: PedRagdoll
var ped: AmbientPed
var phase := Phase.BALANCE
var set_: Dictionary = T.named_set("normal")
var set_key := "normal"
var dying := false
var headshot := false
var fighter := false             ## (a fighter goes back to its fight as soon as it is steady)
var rng := RandomNumberGenerator.new()
var t := 0.0                     ## since the reaction began
var since := 0.0                 ## since the last hit
var steady_t := 0.0
var phase_t := 0.0
var hits := 0
var steps_done := 0
var steps_max := 3
var reduce := 0.0                ## configureBullets: how much less the next round pushes
var shot_dir := Vector3.FORWARD
var part := ""

# the bodies, in NAMES' order: index into r.bodies, or -1
var b := PackedInt32Array()
var st: Array[PhysicsDirectBodyState3D] = []
var xf: Array[Transform3D] = []
var av: Array[Vector3] = []
var com_l: Array[Vector3] = []   ## a body's centre in its own frame
var par := PackedInt32Array()    ## parent in NAMES' order
var mass := PackedFloat32Array()
var total := 80.0
# the wanted poses, each body against its parent
var rel_start: Array[Quaternion] = []
var rel_clip: Array[Quaternion] = []
var rel_idle: Array[Quaternion] = []
var clip_pose: RagdollClipPose
var clip_every := 0
# limbs: per side (0 left, 1 right)
var leg_l: Array = [Vector2.ZERO, Vector2.ZERO]   ## thigh, calf lengths
var arm_l: Array = [Vector2.ZERO, Vector2.ZERO]
var frame_a := {}                ## body -> the inverse of its [towards the child, bend axis] frame
var hip_l: Array[Vector3] = [Vector3.ZERO, Vector3.ZERO]
var pel_l := Vector3.ZERO        ## the pelvis bone in the pelvis body's frame
var root_node_basis := Basis()   ## the standing root in the ped's frame
var foot_node_basis: Array[Basis] = [Basis(), Basis()]
var foot_idle: Array[Vector3] = [Vector3.ZERO, Vector3.ZERO]  ## the ankles in the standing clip, from under the hips
var h_ref := 0.95                ## the hips' height standing
var ankle_h := 0.09
var ground := 0.0
var bend_sign := 1.0             ## the turn about a spine bone's Y that bends the ped forward
# balance
var bv := Vector3.ZERO           ## the hips' wanted velocity (level)
var yaw := 0.0
var yaw_rate := 0.0
var dip := 0.0                   ## the hips under their standing height
var roll := 0.0
var legs := 1.0                  ## the legs' strength
var legs_hold := -1.0            ## dying: they hold this long
var foot_at: Array[Vector3] = [Vector3.ZERO, Vector3.ZERO]
var foot_b: Array[Basis] = [Basis(), Basis()]
var swing: Array = [null, null]  ## {from, to, fb, t, len, lift}
var last_foot := -1
var slack := [0.0, 0.0]          ## a shot leg: no strength for this long
var hurt := [0.0, 0.0]           ## ... and weak for this long
var knee_side := -1
var knee_s := 0.0
var limp_s := 1.2
var prev_leg: Array = []         ## the legs' wanted bases of the last step (their turn's speed)
# the wound
var wound_body := -1
var wound_l := Vector3.ZERO
var pole_l := [Vector3.INF, Vector3.INF]   ## the elbows' sides (chest frame), INF: not chosen yet
var reach_hand := -1             ## the hand on it (0 left, 1 right)
var reach_at := -1.0             ## since the hit: a hand goes there (-1 none)
var bend := 0.0                  ## the back's bend over it
var bend_now := 0.0
var _vol_leg := false
var qf: Array[Quaternion] = []     ## the bodies' turns and centres this step
var cw: Array[Vector3] = []
# round 2: what the shot decides (ShotTuning.DOWN: the real game's shares and times)
var fall_at := -1.0              ## the fall begins then (-1: it stays up)
var stay_until := -1.0           ## ... and has its own behaviour back about then
var brake_s := T.BRAKE_S         ## the hips brake over this (a hard stagger: T.HARD_BRAKE_S)
var kind := "light"              ## of the fall: ShotTuning.THROW_V
var thrown := false              ## falling as thrown over by the shot (_go_over)
var firm := 1.0                  ## the back's hold in it
var lie_s := 0.85                ## living: down this long before it gets up
var lie_t := 0.0
var fling_hand := 0             ## the arm that flies up higher
var clip0 := ""                  ## the clip it was hit in, and whether that is its aim (a fighter's settling pose)
var aims := false
var gut := false                 ## struck at the hips or the belly: the legs carry longer
var leg_free := [0.0, 0.0]       ## a shot leg swings freely this long
var ran0 := 0.0                  ## its own speed at the first hit
var pitch := 0.0                 ## a leg hit: the trunk goes forward over it (rad), now and wanted
var pitch_to := 0.0
var home := Vector3.ZERO         ## where it stood (a fighter steps back there)
var unsnap_at := -1.0
var unsnap_v := Vector3.ZERO
var unsnap_from := 1
var _odd := 0                    ## (round 2) falling, it is driven every second step: this ped's steps
var _late := 0.0                 ## the time since its last one
var _resting := false            ## ... and it only waits for its rest
var _rest_n := 0                 ## the times its damping has been raised since
var _down_t := 0.0               ## dead: how long it has been down
var _ground_n := 0
var _vol_frame := -1
var _vol_j := 0.0

## Takes over a ragdoll just built (not started yet). `v0`: the ped's own velocity.
static func attach(rag: PedRagdoll, v0: Vector3, is_fighter: bool) -> ShotReact:
	var s := ShotReact.new()
	s.r = rag
	s.ped = rag.ped
	s.fighter = is_fighter
	s.rng.seed = randi()   # (the game's own randomness: a test that seeds it gets the same reactions again)
	if not s._setup(v0):
		return null
	rag.brain = s
	rag.of_shot = true
	last = s
	return s

func _setup(v0: Vector3) -> bool:
	var sk := ped.skeleton
	var by := {}
	for i in r.bodies.size():
		by[str(r.bodies[i].name).trim_prefix("B_")] = i
	for n in NAMES:
		if not by.has(n):
			return false
		b.append(by[n])
	r.start(PedRagdoll.Mode.ACTIVE, v0, Vector3.ZERO, Vector3.ZERO, 0.0)
	r.fall_after = -1.0
	total = 0.0
	for i in NAMES.size():
		var pb := r.bodies[b[i]]
		st.append(PhysicsServer3D.body_get_direct_state(pb.get_rid()))
		xf.append(pb.global_transform)
		av.append(Vector3.ZERO)
		qf.append(pb.global_basis.get_rotation_quaternion())
		cw.append(pb.global_position)
		com_l.append((pb.get_child(0) as Node3D).position)
		mass.append(pb.mass)
		total += pb.mass
		par.append(b.find(r.body_parent[b[i]]) if r.body_parent[b[i]] >= 0 else -1)
	yaw = ped.global_rotation.y
	ground = ped.global_position.y
	var gy := _ground_at(ped.global_position)
	if absf(gy - ground) < 0.6:
		ground = gy
	bv = Vector3(v0.x, 0, v0.z)
	home = _hips()
	ran0 = bv.length()
	fling_hand = rng.randi() % 2
	clip0 = ped.clip
	aims = fighter and ran0 < 0.3 and not clip0.begins_with("loco") and ped.player.has_animation(clip0)
	# the standing clip: where the ped is to come back to
	var a := _idle_anim()
	var idle := RagdollClipPose.make(sk, a, r.body_bone)
	idle.sample(0.0)
	var root_i := r.body_bone[b[PELVIS]]
	var rest_root := sk.get_bone_global_rest(root_i)
	var pelvis := sk.find_bone("SKEL_Pelvis")
	pel_l = (rest_root.affine_inverse() * sk.get_bone_global_rest(pelvis)).origin
	var ng := sk.transform * idle.global_of(root_i)
	# (the skeleton may sit under a lifted node: the ped's own frame)
	var to_node := ped.global_transform.affine_inverse() * sk.global_transform
	ng = to_node * idle.global_of(root_i)
	root_node_basis = ng.basis.orthonormalized()
	var pel := ng * pel_l
	h_ref = clampf(pel.y, 0.7, 1.15)
	for s in 2:
		var fi := r.body_bone[b[LFT if s == 0 else RFT]]
		var fg := to_node * idle.global_of(fi)
		foot_node_basis[s] = fg.basis.orthonormalized()
		foot_idle[s] = fg.origin - Vector3(pel.x, 0, pel.z)
		ankle_h = fg.origin.y
		var th := r.body_bone[b[LTH if s == 0 else RTH]]
		var ca := r.body_bone[b[LCA if s == 0 else RCA]]
		hip_l[s] = (rest_root.affine_inverse() * sk.get_bone_global_rest(th)).origin
		leg_l[s] = _limb(sk, [LTH, LCA, LFT] if s == 0 else [RTH, RCA, RFT], -1.0)
		arm_l[s] = _limb(sk, [LUA, LFA, LHAND] if s == 0 else [RUA, RFA, RHAND], 1.0)
	for i in NAMES.size():
		var p := par[i]
		if p < 0:
			rel_start.append(Quaternion.IDENTITY)
			rel_idle.append(Quaternion.IDENTITY)
		else:
			rel_start.append((xf[p].basis.inverse() * xf[i].basis).get_rotation_quaternion())
			rel_idle.append((idle.global_of(r.body_bone[b[p]]).basis.inverse() * idle.global_of(r.body_bone[b[i]]).basis).get_rotation_quaternion())
	rel_clip = rel_idle.duplicate()
	var y_axis := (Basis(Vector3.UP, yaw) * to_node.basis.orthonormalized() * idle.global_of(r.body_bone[b[SP1]]).basis).y
	bend_sign = 1.0 if y_axis.cross(Vector3.UP).dot(_fwd()) > 0.0 else -1.0
	# the feet as the clip left them: the lower one stands, one in the air goes on into a step
	var fy := [xf[LFT].origin.y - ground, xf[RFT].origin.y - ground]
	for s in 2:
		var f := xf[LFT if s == 0 else RFT]
		foot_at[s] = Vector3(f.origin.x, ground + ankle_h, f.origin.z)
		foot_b[s] = f.basis.orthonormalized() if fy[s] < ankle_h + 0.03 and v0.length() < 0.3 else _foot_flat(s)
	steps_max = 3 + (T.RUN_STEPS if v0.length() > 2.5 else (1 if v0.length() > 0.8 else 0))
	var air := 0 if fy[0] > fy[1] else 1
	if fy[air] > ankle_h + 0.035:
		_step(air, true)
	r.anchor()
	_odd = r.get_instance_id() / 2 % 2
	return true

func _idle_anim() -> Animation:
	var lib := ped._loco_library()
	return lib.get_animation("idle") if lib != null and lib.has_animation("idle") else _any_idle()

func _any_idle() -> Animation:
	for n in ped.player.get_animation_list():
		if str(n).ends_with("/idle"):
			return ped.player.get_animation(n)
	return null

## A two-bone limb's lengths; its bones' frames against [towards the child, bend axis] are kept (frame_a). `side`: the
## sign of the bend about the lower bone's Y (the ragdoll's limits: knees -2.44 .. 0, elbows 0 .. 2.62).
func _limb(sk: Skeleton3D, ids: Array, side: float) -> Vector2:
	var up := sk.get_bone_global_rest(r.body_bone[b[ids[0]]])
	var lo := sk.get_bone_global_rest(r.body_bone[b[ids[1]]])
	var en := sk.get_bone_global_rest(r.body_bone[b[ids[2]]])
	var hinge := lo.basis.y.normalized() * side
	frame_a[ids[0]] = _frame(up.basis.inverse() * (lo.origin - up.origin), up.basis.inverse() * hinge).inverse()
	frame_a[ids[1]] = _frame(lo.basis.inverse() * (en.origin - lo.origin), lo.basis.inverse() * hinge).inverse()
	return Vector2(up.origin.distance_to(lo.origin), lo.origin.distance_to(en.origin))

static func _frame(d: Vector3, h: Vector3) -> Basis:
	var x := d.normalized()
	var z := x.cross(h).normalized()
	return Basis(x, z.cross(x), z)

func _fwd() -> Vector3:
	return Vector3(-sin(yaw), 0, -cos(yaw))

func _right() -> Vector3:
	return Vector3(cos(yaw), 0, -sin(yaw))

func _foot_flat(s: int) -> Basis:
	return Basis(Vector3.UP, yaw) * foot_node_basis[s]

func _hips() -> Vector3:
	return xf[PELVIS] * pel_l

func _ground_at(p: Vector3) -> float:
	var q := PhysicsRayQueryParameters3D.create(Vector3(p.x, ground + 0.7, p.z), Vector3(p.x, ground - 0.9, p.z), 1)
	if ped.body != null:
		q.exclude = [ped.body.get_rid()]
	var h := ped.get_world_3d().direct_space_state.intersect_ray(q)
	return (h["position"] as Vector3).y if not h.is_empty() else ground

# --- the hit -----------------------------------------------------------------------------------------------------

## A bullet of weapon `info` along `dir` through `at` into `p_part` (PedCombat.body_part); `kills`: this one is lethal.
func hit(p_part: String, dir: Vector3, at: Vector3, info: Dictionary, kills: bool) -> void:
	var i: int = PART_BODY.get(p_part, -1)
	if i < 0:
		i = maxi(b.find(r._nearest_body(at)), 0)
	set_ = T.set_of(info)
	set_key = T.GROUP_SET.get(str(info.get("group", "")), "normal")
	if _resting:
		_set_rest(false)   # (a bullet into the body: it moves again)
	dir = dir.normalized()
	var flat := Vector3(dir.x, 0, dir.z).normalized()
	var volley := Engine.get_physics_frames() == _vol_frame   # (a shotgun's pellets come in one frame)
	if not volley:
		_vol_frame = Engine.get_physics_frames()
		_vol_j = 0.0
	# the impulse
	var j := float(info.get("force_hit_ped", T.FORCE_DEFAULT))
	var hp := clampf((float(ped.get_meta("qc_health", 200.0)) - 100.0) / 100.0, 0.0, 1.0)
	j *= lerpf(T.HEALTH_MULT.x, T.HEALTH_MULT.y, hp)
	if kills:
		j *= T.KILL_MULT_RAPID if hits >= T.RAPID_COUNT else T.KILL_MULT
	if i == HEAD:
		j *= T.HEAD_MULT
	if hits == 0 and T.is_rapid(info):
		j *= T.AUTO_FIRST_MULT
	if not volley:
		j *= 1.0 - reduce
		reduce = minf(reduce + float(set_["per_shot"]), 0.7)
	var arm := i in [LUA, LFA, LHAND, RUA, RFA, RHAND]
	var run := Vector3(bv.x, 0, bv.z)
	if run.length() > 2.0 and not arm:
		j *= lerpf(T.RUN_AGAINST, T.RUN_WITH, run.normalized().dot(flat) * 0.5 + 0.5)
	if i in [LUA, RUA]:
		j = minf(j, T.UPPER_ARM_MAX)
	elif arm:
		j = minf(j, T.LOWER_ARM_MAX)
	elif i in [LCLAV, RCLAV]:
		j *= T.CLAVICLE_MULT
	j = clampf(j, 0.0, T.IMPULSE_MAX - _vol_j)
	_vol_j += j
	var scale := j / 137.5   # (a pistol round into a healthy chest)
	# (round 3) a body in the air or on the ground is pushed along, not driven up to the bullets' own pace: the less, the faster it
	# goes their way already (a minigun held on one: 6 m/s and rising)
	var room := clampf(1.0 - maxf(st[PELVIS].linear_velocity.dot(dir), 0.0) / T.PUSH_V_MAX, 0.0, 1.0) if phase == Phase.FALL and hits >= 4 and not volley else 1.0
	# the parts near the hit
	var w := _spread(i)
	var ref := bv if phase != Phase.FALL else st[PELVIS].linear_velocity
	var mw := 0.0
	for k in w:
		mw += mass[k] * float(w[k])
	for k in w:
		var dv: Vector3 = dir * (j * (T.LOCAL_SHARE if not arm else T.LOCAL_SHARE_ARM) * (T.LOCAL_HEAVY if set_key == "automatic" else 1.0) * float(w[k]) / mw)
		var v := st[k].linear_velocity + dv
		var over := v - ref
		# (a shell's pellets add up to no more than one hard hit; what it had already stays)
		var cap := T.LOCAL_V_MAX - 0.6 * minf(ref.length(), 3.0) if volley else (T.LOCAL_V_MAX if not arm else T.LOCAL_V_ARM)
		st[k].linear_velocity = ref + over.limit_length(maxf(cap, maxf((st[k].linear_velocity - ref).length() + (0.0 if volley else float(T.JERK_MIN[mini(hits, 3)]) * float(w[k])), 1.2)))
		if hits > 0 and not volley:
			# (a further round: what the real game's give the chest, whatever it is doing)
			var add := float(T.JERK_MIN[mini(hits, 3)]) * float(w[k]) * room - (st[k].linear_velocity - v + dv).dot(dir)
			if add > 0.0:
				st[k].linear_velocity += dir * add
	# the spine and the neck snap along, and part of it back (_unsnap)
	if not arm and i < LTH:
		var ax := Vector3.UP.cross(flat) * ((T.SNAP_W if i in [HEAD, NECK] else T.SNAP_W_TRUNK) * float(set_["snap"]) * minf(scale, 2.2))
		if flat.dot(_fwd()) > 0.5:
			ax *= T.BACK_SNAP
		if volley:
			ax *= 0.15
		var from := NECK if i in [HEAD, NECK] else (SP1 if i <= SP1 else SP2)
		for k in range(from, HEAD + 1):
			st[k].angular_velocity = (st[k].angular_velocity + ax).limit_length(T.SNAP_W_MAX)
		unsnap_v = (unsnap_v if volley else Vector3.ZERO) - ax * float(set_["unsnap"])
		unsnap_v = unsnap_v.limit_length(T.SNAP_W_MAX * float(set_["unsnap"]))
		unsnap_from = from
		unsnap_at = float(set_["unsnap_s"])
	# the whole ped
	var share := T.ARM_BODY_SHARE if arm else T.BODY_SHARE
	if phase in [Phase.BALANCE, Phase.SETTLE, Phase.KNEEL]:
		# (round 2: MEASURED, by part; more rounds add less)
		var kv: float = T.KICK_V["leg" if i >= LTH else ("arm" if arm else "torso")] * clampf(scale, 0.5, 1.3) * (0.3 if volley else (1.0 if hits < 2 else 0.5))
		bv = (run + flat * kv).limit_length(maxf(T.BODY_V_MAX, run.length()))
		var lever := xf[i] * com_l[i] - _hips()
		var turn := (lever.cross(dir * j)).y / T.SPIN_LEVER_I
		if absf(turn) < 0.3 and float(set_["spin"]) > 0.0 and not volley:
			turn += (0.5 if rng.randf() < 0.5 else -0.5) * float(set_["spin"]) / 100.0
		yaw_rate = clampf(yaw_rate + turn, -T.SPIN_MAX, T.SPIN_MAX)
	elif phase == Phase.FALL:
		# (in the air or down: the body as a whole takes its share)
		for k in NAMES.size():
			st[k].linear_velocity += dir * (j * (1.0 - T.LOCAL_SHARE) / total * (0.5 if volley else 1.0) * room)
		if dying and i != HEAD:
			phase_t = minf(phase_t, limp_s * 0.8)
	if DBG:
		print("HIT %s j %.0f volley %s phase %d head v %s w %s chest v %s bv %s" % [p_part, j, volley, phase, st[HEAD].linear_velocity, st[HEAD].angular_velocity, st[SP3].linear_velocity, bv])
	r.still_t = 0.0
	if not volley:
		hits += 1
		since = 0.0
		steady_t = 0.0
		if phase == Phase.SETTLE:
			_enter(Phase.BALANCE)
			steps_done = 0
	shot_dir = flat
	part = p_part
	if not volley or reach_at < 0.0:
		_wound(i, dir, at, info, volley)
	if not volley:
		_vol_leg = i >= LTH
	shot_dir = flat
	if i >= LTH and phase != Phase.FALL and _vol_leg:   # (a shell's stray pellet does not take the leg away)
		_leg_hit(0 if i <= LFT else 1, info)
	if not volley:
		steps_max = maxi(steps_max, steps_done + int(set_["steps"]))
	if kills:
		die(i == HEAD)
	if not volley and phase != Phase.FALL:
		_decide(i, flat, run, kills, str(info.get("group", "")) in T.STAYS_UP)

## Does it go down, and when (the real game's shares). A second hit counts again. `stays`: the weapon fells no living one
## (T.STAYS_UP), the share staggers harder instead.
func _decide(i: int, flat: Vector3, run: Vector3, kills: bool, stays := false) -> void:
	var cls := "head" if i in [HEAD, NECK] else ("leg" if i >= LTH else ("arm" if i in [LUA, LFA, LHAND, RUA, RFA, RHAND] else "torso"))
	var heavy := not set_key in ["normal", "smg"]
	gut = i in [PELVIS, SP0, SP1]
	var d: Array = T.DOWN["%s/%s" % [cls, "shotgun" if cls == "torso" and set_key == "shotgun" else ("heavy" if heavy else "light")]]
	kind = "head" if cls == "head" else ("shotgun" if set_key == "shotgun" else ("heavy" if heavy else "light"))
	var ran := run.length() > 2.0
	lie_s = rng.randf_range(T.LIE_S.x, T.LIE_S.y) * (T.LIE_RUN if ran else 1.0)
	var p: float = d[1] if ran else (d[2] if fighter else d[0])
	var at := rng.randf_range(float(d[3]), float(d[4]))
	if ran and cls == "torso" and not heavy:
		at = rng.randf_range(T.DOWN_RUN_S.x, T.DOWN_RUN_S.y)
	elif kills and cls == "leg":
		at = rng.randf_range(T.DOWN_LEG_KILL_S.x, T.DOWN_LEG_KILL_S.y)
	elif fighter and cls == "leg":
		at = rng.randf_range(T.DOWN_FIGHT_LEG_S.x, T.DOWN_FIGHT_LEG_S.y)
	if kills:
		p = 1.0
		at = 0.0 if cls != "leg" or ran else at
	if hits > 1:
		p = 1.0 - pow(1.0 - p, 1.5)   # (INFERRED: the second round finds it off balance)
	var goes := rng.randf() < p
	if stays and not kills:
		if fall_at < 0.0:
			var hard := goes and not ran and not fighter
			brake_s = float(T.HARD_BRAKE_S.get(cls, T.HARD_BRAKE_S["torso"])) if hard else T.BRAKE_S
			var k := T.FIGHT_BACK_S if fighter else (T.HARD_STAY_S if hard else T.STAY_S)
			stay_until = maxf(stay_until, t + rng.randf_range(k.x, k.y) - (0.0 if fighter else T.STAND_BLEND_S))
	elif goes:
		fall_at = t + at if fall_at < 0.0 else minf(fall_at, t + at)
		stay_until = -1.0
		if at <= 0.0:
			if ran:
				_go_over(run.normalized(), kills, 0.3)   # (real: a runner goes down the way it ran, its speed hardly less)
			else:
				_go_over(flat, kills)
	elif fall_at < 0.0:
		var s := T.FIGHT_BACK_S if fighter else T.STAY_S
		stay_until = t + rng.randf_range(s.x, s.y) - (0.0 if fighter else T.STAND_BLEND_S)

## Over it goes: the shot takes the hips and the chest along at once, the head, hands and feet lag; the legs let go, the
## back stays firm (real game, 12-24: nobody walks backwards from a rifle or a shotgun, dead or alive).
func _go_over(way: Vector3, kills: bool, v := -1.0) -> void:
	thrown = true
	knee_side = -1
	swing = [null, null]
	_enter(Phase.FALL)
	shot_dir = way
	if v < 0.0:
		v = float(T.THROW_V[kind]) * (T.THROW_KILL if kills else 1.0) * (0.85 if gut else 1.0) * rng.randf_range(0.92, 1.08)
	var names := ["pelvis", "spine", "spine", "spine", "chest", "neck", "head", "clav", "uarm", "farm", "hand", "clav", "uarm", "farm", "hand",
		"thigh", "calf", "foot", "thigh", "calf", "foot"]
	for k in NAMES.size():
		var share := float(T.THROW_SHARE[names[k]])
		if kind == "head" and names[k] in T.THROW_HEAD_ARMS:
			share = T.THROW_HEAD_ARMS[names[k]]   # (nothing holds the arms: they go down with it)
		st[k].linear_velocity += way * (v * share)
		if v < 0.5 and way.dot(_fwd()) > 0.3 and k <= HEAD:
			# (round 2: a slow fall onto its front goes over its knees, head first; it would sit back on them)
			st[k].linear_velocity += way * (T.FRONT_TOPPLE * clampf((xf[k].origin.y - ground - 0.8) / 0.7, 0.0, 1.0))
		if kind == "shotgun" and names[k] in ["calf", "foot"]:
			st[k].linear_velocity.y += T.THROW_FEET_UP
	limp_s = rng.randf_range(T.LIMP_S.x, T.LIMP_S.y)

func _go_over_step(dt: float, n: float) -> void:
	var hips := _hips()
	var low := hips.y - ground
	var landed := low < 0.36
	# the legs still carry some of it until it is half way down
	var hold: float = 0.0 if headshot and ran0 > 2.0 else (float(T.THROW_HOLD_G[kind]) + (T.THROW_HOLD_GUT if gut and not headshot else 0.0)) * clampf((low - 0.35) / 0.25, 0.0, 1.0)
	if hold > 0.0:
		for k in LTH:
			st[k].linear_velocity.y += 9.8 * hold * dt
	# muscles: firm until it lands, then gone (dead) or loose (living)
	# (12-25: or it hangs over something higher than that, a fence or a rail: nothing else ended that for a living one)
	var v_hips := st[PELVIS].linear_velocity.length()
	if landed or phase_t > 1.1 and low < 1.0 or phase_t > T.PROPPED_S and v_hips < T.HUNG_V or phase_t > T.HUNG_S and v_hips < 3.0:
		lie_t += dt
	var left := 1.0
	if headshot:
		left = 0.35 * clampf(1.0 - phase_t / 0.3, 0.0, 1.0)
	elif dying:
		left = clampf(1.0 - lie_t / 0.25, 0.0, 1.0)
	elif landed:
		left = maxf(1.0 - lie_t / 0.4, 0.22)
	firm = left
	var leg_left := left if not headshot else clampf(1.0 - phase_t / 0.5, 0.0, 1.0)
	if left > 0.02 or leg_left > 0.02:
		var kt := _over(T.THROW_TORSO_K * left, n)
		var curl := Quaternion(Vector3.UP, bend_sign * T.THROW_CURL)
		for k in range(SP0, HEAD + 1):
			var p := par[k]
			_turn(k, qf[p] * (rel_idle[k] * curl), av[p], kt, 0.07)
		var arms := phase_t < T.THROW_ARMS_S and kind != "head" and t < 0.6
		for s in 2:
			var ids: Array = [LUA, LFA, LHAND] if s == 0 else [RUA, RFA, RHAND]
			if arms:
				# the hands stay behind: towards the shooter, up and a little out
				var sh := xf[ids[0]].origin
				var g := sh - shot_dir * 0.42 + Vector3.UP * (0.02 + 0.25 * clampf(phase_t / 0.3, 0.0, 1.0)) + _right() * (0.12 * (1.0 if s == 1 else -1.0))
				_reach_arm(s, g, _over(T.THROW_ARMS_K * left, n), 0.12, true)
			else:
				for k: int in ids:
					_turn(k, qf[par[k]] * rel_idle[k], av[par[k]], _over(0.06 * left, n), 0.2)
		for k in range(LTH, NAMES.size()):
			var rel := rel_idle[k] * Quaternion(Vector3.UP, -T.THROW_KNEE) if k in [LCA, RCA] else rel_idle[k]
			_turn(k, qf[par[k]] * rel, av[par[k]], _over((T.THROW_LEG_K if kind != "shotgun" else T.THROW_LEG_K_BIG) * leg_left, n), 0.15)
	# (not left sitting or propped on an arm: over it goes)
	var fwd_fall := shot_dir.dot(_fwd()) > 0.3 and pitch_to == 0.0
	if phase_t > (0.2 if fwd_fall else 0.75) and phase_t < T.PROPPED_S and xf[SP3].origin.y - ground > 0.34 and (dying or lie_t < lie_s):
		for k: int in [SP2, SP3, HEAD]:
			st[k].linear_velocity += shot_dir * (T.TIP_ACC * dt)
	if not dying and lie_t > lie_s and phase_t > 0.9:
		r.t = 0.0
		r._begin_getup()

## The bodies a hit reaches: the struck one whole, its neighbours over the joints less and less (HOP_FADE), the legs
## under a standing body and the hips (the balance has them) not at all from above.
func _spread(i: int) -> Dictionary:
	var w := {i: 1.0}
	var edge := [i]
	var f := 1.0
	for hop in 3:
		f *= T.HOP_FADE
		var next: Array = []
		for k: int in edge:
			for m in NAMES.size():
				if (par[m] == k or par[k] == m) and not w.has(m):
					if phase != Phase.FALL and (m == PELVIS or m >= LTH and i < LTH):
						continue
					w[m] = f
					next.append(m)
		edge = next
	return w

func _wound(i: int, dir: Vector3, at: Vector3, _info: Dictionary, volley: bool) -> void:
	wound_body = i
	reach_hand = -1
	pole_l = [Vector3.INF, Vector3.INF]
	# where the bullet meets the body's own surface (`at` is on the hit capsule round the ped)
	var c := xf[i] * com_l[i]
	var q := at + dir * (c - at).dot(dir)
	var lat := q - c
	var rad := 0.06 if i in [NECK, LFA, RFA, LUA, RUA, LCA, RCA] else (0.085 if i in [LTH, RTH] else 0.125)
	lat = lat.limit_length(rad * 0.7)
	wound_l = xf[i].affine_inverse() * (c + lat - dir * sqrt(maxf(rad * rad - lat.length_squared(), 0.0)))
	var from_back := dir.dot(_fwd()) > 0.35
	if not volley:
		bend = 0.0
	reach_at = float(set_["reach_s"])
	if i in [SP0, SP1, PELVIS]:
		bend = T.GUT_BEND
	elif i in [SP2, SP3, LCLAV, RCLAV]:
		bend = T.CHEST_BEND
	elif i == NECK:
		reach_at = T.REACH_NECK_S if reach_at >= 0.0 else -1.0
	elif i == HEAD:
		reach_at = -1.0 if not T.REACH_HEAD else reach_at
	elif i in [LTH, RTH]:
		bend = T.LEG_BEND
		reach_at = T.REACH_LEG_S + 0.15 if reach_at >= 0.0 else -1.0
	elif i >= LTH:
		bend = T.LEG_BEND * 0.6
		reach_at = -1.0   # (a shin is out of a standing ped's reach)
	else:
		reach_at = reach_at if T.REACH_ARM else -1.0
	if from_back and i < LTH:
		bend = -0.2       # (arched away from it)
		if i in [SP2, SP3, NECK]:
			reach_at = -1.0   # (out of reach between the shoulders)

func _leg_hit(s: int, _info: Dictionary) -> void:
	hurt[s] = T.LEG_INJURY_S
	# (round 2, MEASURED: the leg is thrown back from under it, the trunk pitches forward over it, the hips stay up)
	if ran0 < 2.0:
		var foot := xf[LFT if s == 0 else RFT]
		var to := Vector3(foot.origin.x, ground + ankle_h, foot.origin.z) + shot_dir * T.LEG_BACK_M
		swing[s] = {"from": foot.origin, "fb": foot.basis.get_rotation_quaternion(), "t": 0.0, "len": T.LEG_BACK_S, "to": to, "lift": 0.07, "fixed": true}
		steps_done += 1
		leg_free[s] = 0.13
		var ids: Array = [LTH, LCA, LFT] if s == 0 else [RTH, RCA, RFT]
		for m in 3:
			var v0 := st[ids[m]].linear_velocity
			var want := T.LEG_BACK_V * float([0.6, 1.5, 1.1][m])
			v0 += shot_dir * maxf(want - v0.dot(shot_dir), 0.0) + Vector3.UP * (T.LEG_UP_V * float([0.0, 0.5, 1.0][m]))
			st[ids[m]].linear_velocity = v0
		var back := shot_dir.dot(_fwd()) < 0.0
		pitch_to = T.LEG_PITCH if back else -0.3 * T.LEG_PITCH
	last_foot = s

## The lethal hit: the legs hold a moment, then give; a head shot has nothing left at all.
func die(head := false) -> void:
	if dying and not head:
		return
	dying = true
	r.dead = true
	stay_until = -1.0   # (round 3: it was to stay up, and is killed by something else than a round: it stood up again, dead)
	limp_s = rng.randf_range(T.LIMP_S.x, T.LIMP_S.y)
	if head:
		headshot = true
		if phase == Phase.FALL:
			return
		legs_hold = t
		return
	if phase == Phase.FALL:
		return
	if phase == Phase.SETTLE:
		_enter(Phase.BALANCE)
	legs_hold = t + minf(rng.randf_range(T.HOLD_S.x, T.HOLD_S.y if not set_key == "shotgun" else 0.25), T.LAST_STAND_S)
	steps_max = steps_done + 2

## The balance is lost now (PedCombat: too hurt to stand on).
func collapse() -> void:
	if phase != Phase.FALL:
		_enter(Phase.FALL)

func _enter(p: int) -> void:
	phase = p as Phase
	phase_t = 0.0
	if p == Phase.FALL:
		r.t = 0.0
		r.still_t = 0.0
		if not headshot and not thrown:
			# over it goes, along the shot (or the way it was going)
			var way := bv.normalized() if bv.length() > 1.0 else shot_dir
			# (it topples about its feet: the higher a part, the faster)
			for k in NAMES.size():
				st[k].linear_velocity += way * (T.FALL_PUSH * clampf((xf[k].origin.y - ground) / 1.2, 0.0, 1.3))
			if dying and set_key == "shotgun" and t < 0.8:
				# (a shell close up takes it off its feet)
				for k in NAMES.size():
					st[k].linear_velocity += shot_dir * T.SHELL_THROW + Vector3.UP * (T.SHELL_THROW * 0.35)

# --- each physics step -------------------------------------------------------------------------------------------

func step(dt: float) -> void:
	var t0 := Time.get_ticks_usec()
	t += dt
	since += dt
	phase_t += dt
	reduce = maxf(reduce - float(set_["recover"]) * dt * 0.5, 0.0)
	if PedRagdoll.lean and phase == Phase.FALL and phase_t > 0.05:
		# (round 2) a falling body every second step, with what two steps would have done
		if _resting:
			_down_t += dt
			if _down_t > T.REST_STEP_S and _rest_n < 3:
				_rest_n += 1
				_down_t = 0.0
				_damp(T.REST_DAMP * (1.0 + _rest_n), T.REST_DAMP_W * (1.0 + _rest_n))
			r.settle_quick(st, dt)
			_count_us(t0)
			return
		_late += dt
		if (Engine.get_physics_frames() + _odd) % 2 == 0:
			return
		dt = _late
		_late = 0.0
		if dying and _lies(dt):
			_count_us(t0)
			return
	else:
		_late = 0.0
	for i in NAMES.size():
		var x: Transform3D = st[i].transform
		xf[i] = x
		qf[i] = x.basis.get_rotation_quaternion()
		cw[i] = x * com_l[i]
		av[i] = st[i].angular_velocity
	if unsnap_at >= 0.0 and since >= unsnap_at:
		for k in range(unsnap_from, HEAD + 1):
			av[k] += unsnap_v
			st[k].angular_velocity = av[k]
		unsnap_at = -1.0
	match phase:
		Phase.FALL:
			_find_ground()
			_fall(dt)
		_:
			_balance(dt)
			if r.brain != self or r.sim == null:
				_count_us(t0)
				return   # (it has handed over: stand)
			_legs(dt)
			_upper(dt)
	if DBG and wound_body >= 0 and reach_at >= 0.0 and Engine.get_physics_frames() % 6 == 0:
		var w := xf[wound_body] * wound_l
		print("REACH t %.2f since %.2f/%.2f L %.2f R %.2f shoulder %.2f goals %s" % [t, since, reach_at, w.distance_to(xf[LHAND].origin), w.distance_to(xf[RHAND].origin), w.distance_to(xf[LUA].origin), _reach_goals()])
	if DBG and Engine.get_physics_frames() % 6 == 0:
		_debug()
	if r.brain != self or r.sim == null:
		_count_us(t0)
		return   # (round 3: it gets up now, or is a corpse: its node is where that put it. Before, it was moved off again here)
	# the ped's node stays under its body (the hit tests, the LODs, the next clip; and no jump when a clip takes over)
	var hp := _hips()
	var node_y := maxf(ground, hp.y - h_ref) if phase == Phase.FALL else ground   # (off an edge it falls with the body)
	ped.global_position = Vector3(hp.x, lerpf(ped.global_position.y, node_y, 0.2 if hp.y - ground < 1.5 else 1.0), hp.z)
	if phase != Phase.FALL:
		ped.global_rotation = Vector3(0, yaw, 0)
	_count_us(t0)

## (round 3) Falling, `ground` is what is under the hips now: a body thrown off a roof, a pier or a kerb is down when it is down
## THERE. (It was judged by the height it was shot at: it hung in the air, braked and frozen, or got up in it.) Asked every
## fourth driven step, every one while the hips are under the old ground.
func _find_ground() -> void:
	var hp := _hips()
	_ground_n += 1
	if hp.y > ground + 0.05 and _ground_n % 4 != 0:
		return
	var q := PhysicsRayQueryParameters3D.create(hp + Vector3.UP * 0.25, hp + Vector3.DOWN * T.DROP_LOOK_M, 1)
	if ped.body != null:
		q.exclude = [ped.body.get_rid()]
	var hit := ped.get_world_3d().direct_space_state.intersect_ray(q)
	var y: float = (hit["position"] as Vector3).y if not hit.is_empty() else hp.y - T.DROP_LOOK_M
	if absf(y - ground) > 0.02:
		ground = y

## (round 2) A dead body with no muscle left, down on the ground, needs no controller: its bodies' own damping takes the
## last sliding and rolling out (the engine's, set once), its rest is waited for. False while it still needs _fall.
func _lies(dt: float) -> bool:
	var hx: Transform3D = st[PELVIS].transform
	var hips := hx * pel_l
	var low := maxf(hips.y, (st[SP3].transform as Transform3D).origin.y) - ground < T.REST_H
	low = low or phase_t > T.PROPPED_S and absf(st[PELVIS].linear_velocity.y) < 0.6   # (however it came to lie)
	_down_t = _down_t + dt if low else 0.0
	if not low or phase_t < (T.HEAD_LIMP_S if headshot else limp_s * 0.6) or _down_t < T.REST_FROM_S:
		return false
	_set_rest(true)
	ped.global_position = Vector3(hips.x, ground, hips.z)
	r.settle_quick(st, dt)
	return true

func _set_rest(on: bool) -> void:
	_resting = on
	_down_t = 0.0
	_rest_n = 0
	if on:
		_damp(T.REST_DAMP, T.REST_DAMP_W)
	else:
		_damp(PedRagdoll.LINEAR_DAMP, PedRagdoll.ANGULAR_DAMP)

func _damp(v: float, w: float) -> void:
	for k in NAMES.size():
		var rid := r.bodies[b[k]].get_rid()
		PhysicsServer3D.body_set_param(rid, PhysicsServer3D.BODY_PARAM_LINEAR_DAMP, v)
		PhysicsServer3D.body_set_param(rid, PhysicsServer3D.BODY_PARAM_ANGULAR_DAMP, w)

func _count_us(t0: int) -> void:
	var us := Time.get_ticks_usec() - t0
	var f := Engine.get_physics_frames()
	step_us = us if f != _step_frame else step_us + us
	_step_frame = f

## The muscles above the hips after a hit: none for initialWeaknessZeroDuration, then back over RampDuration.
func _weak() -> float:
	var z := float(set_["weak0"])
	var w := clampf((since - z) / maxf(float(set_["weak_ramp"]), 0.01), 0.0, 1.0)
	return maxf(w, 0.0 if hits < 2 else 0.3)

func _balance(dt: float) -> void:
	var p := _hips()
	# the legs' strength: a dying ped's go after their hold
	if dying and t > legs_hold and fall_at < 0.0:
		legs = maxf(legs - dt / T.LEGS_FADE_S, 0.0)
		dip = move_toward(dip, 0.22, dt * 0.6)
	for s in 2:
		hurt[s] = maxf(hurt[s] - dt, 0.0)
		if slack[s] > 0.0:
			slack[s] = slack[s] - dt
			if slack[s] <= 0.0:
				_step(s, true)
				swing[s]["leg"] = true
	# where the feet can hold it
	var up: Array[Vector3] = []
	for s in 2:
		if swing[s] == null and slack[s] <= 0.0:
			up.append(foot_at[s] + _foot_dir(s) * 0.05)
	var xi := Vector3(p.x, 0, p.z) + bv / OMEGA
	var c := Vector3(p.x, 0, p.z)
	var near := c
	var mid := c
	if up.size() == 2:
		var u0 := Vector3(up[0].x, 0, up[0].z)
		var u1 := Vector3(up[1].x, 0, up[1].z)
		near = Geometry3D.get_closest_point_to_segment(xi, u0, u1)
		mid = (u0 + u1) * 0.5
	elif up.size() == 1:
		near = Vector3(up[0].x, 0, up[0].z)
		mid = near
	var want := xi + (xi - mid) * 0.8
	var cop := near + _cop_box(want - near)
	if phase == Phase.SETTLE:
		# (getting back into its stance: the weight goes over the feet, one foot at a time; no pendulum)
		var over := Vector3(foot_at[0].x + foot_at[1].x, 0, foot_at[0].z + foot_at[1].z) * 0.5
		if swing[0] != null or swing[1] != null:
			var sf := 1 if swing[0] != null else 0
			over = Vector3(foot_at[sf].x, 0, foot_at[sf].z) - Basis(Vector3.UP, yaw) * Vector3(foot_idle[sf].x, 0, foot_idle[sf].z) * 0.8
		var to := over - c
		if fighter and stay_until >= 0.0 and Vector2(home.x - c.x, home.z - c.z).length() > 0.08:
			to = (Vector3(home.x, 0, home.z) - c) * 0.6   # (real: a fighter steps back to where it stood)
		bv = bv.lerp((to * 4.5).limit_length(0.5), clampf(dt * 12.0, 0.0, 1.0))
	elif up.is_empty():
		bv *= 1.0 - 0.3 * dt
	else:
		# (on one leg with the other shot from under it, the ped sinks rather than topples away)
		var one := 0.4 if slack[0] > 0.0 or slack[1] > 0.0 or swing[0] != null and swing[0].has("leg") or swing[1] != null and swing[1].has("leg") else 1.0
		# (round 2: the real game's hips take the push and brake: they slide back half a metre, no pendulum tips them)
		bv *= exp(-dt / (brake_s if ran0 < 2.0 else T.BRAKE_RUN_S))
		if slack[0] > 0.0 or one < 1.0:
			pass
	# a wall: the hips stop, and so does the plan
	var real := st[PELVIS].linear_velocity
	real.y = 0.0
	if t > 0.1 and (bv - real).length() > 1.2:
		bv = bv.lerp(real, 0.2)
	yaw += yaw_rate * dt
	yaw_rate *= exp(-dt / T.SPIN_TAU)
	# steps
	for s in 2:
		# (a planted foot the hips have left behind comes off: at a run there is a moment with none on the ground)
		if phase == Phase.BALANCE and swing[s] == null and slack[s] <= 0.0 and Vector2(foot_at[s].x - p.x, foot_at[s].z - p.z).length() > (T.TRAIL_M if bv.length() < 1.6 else T.TRAIL_RUN_M) \
				and bv.dot(Vector3(p.x - foot_at[s].x, 0, p.z - foot_at[s].z)) > 0.0 \
				and (swing[1 - s] == null or float(swing[1 - s]["t"]) > 0.5 * float(swing[1 - s]["len"])) and steps_done < steps_max + 1:
			_step(s, false)
	var out := xi - (near + _cop_box(xi - near))
	var moving := swing[0] != null or swing[1] != null
	for s in 2:
		_swing(s, dt, xi, near)
	var falling := false
	if fall_at >= 0.0 and t >= fall_at and phase != Phase.FALL:
		_go_over(bv.normalized() if bv.length() > 0.8 else shot_dir, dying, 0.35)
		return
	if stay_until >= 0.0 and t >= stay_until:
		stand()
		return
	if phase == Phase.BALANCE:
		if not moving and slack[0] <= 0.0 and slack[1] <= 0.0:
			if out.length() > T.STEP_TRIGGER:
				if steps_done < steps_max:
					_step(_pick_foot(xi, near), false)
			elif _twisted() >= 0 and since > 0.2:
				_step(_twisted(), true)
		if not moving and not up.is_empty() and (c - near).length() > T.TOPPLE_M + 0.06 * bv.length():
			if fall_at >= 0.0 or dying:
				falling = true
			else:
				bv = (near - c).limit_length(1.0) * 1.5   # (it was to stay up: the hips come back over the feet)
	# (a back bent right over is past saving: down it goes)
	if phase == Phase.BALANCE and stay_until < 0.0 and pitch_to == 0.0 and t > 0.2 and (xf[HEAD].origin - p).normalized().y < T.LOST_LEAN:
		var over_way := xf[HEAD].origin - p
		if Vector3(over_way.x, 0, over_way.z).dot(_fwd()) < 0.0 or bv.length() > 1.6:
			falling = true
	if falling or p.y - ground < h_ref * float(set_["give_up_h"]) and phase == Phase.BALANCE or dying and legs < T.LEGS_GONE:
		if DBG:
			print("FALL topple %s y %.2f steps %d/%d out %.2f near %.2f up %d legs %.2f" % [falling, p.y - ground, steps_done, steps_max, out.length(), (c - near).length(), up.size(), legs])
		_go_over(bv.normalized() if bv.length() > 0.8 else shot_dir, dying, 0.25)
		return
	# what is next
	var steady: bool = out.length() <= T.STEP_TRIGGER and bv.length() < 0.25 and not moving and slack[0] <= 0.0 and slack[1] <= 0.0
	steady_t = steady_t + dt if steady else 0.0
	match phase:
		Phase.BALANCE:
			if knee_side >= 0 and since > 0.35 and not moving and fall_at < 0.0 and stay_until < 0.0:
				_kneel()
			elif stay_until >= 0.0 and (since > T.FIGHT_SETTLE_S if fighter else t > stay_until - T.STAY_CALM_S):
				_enter(Phase.SETTLE)
			elif stay_until < 0.0 and fall_at < 0.0 and not dying and since > T.MIN_REACT_S and steady_t > (0.05 if fighter else (T.REACH_HOLD_S if reach_at >= 0.0 else 0.3)):
				_enter(Phase.SETTLE)
		Phase.KNEEL:
			if phase_t > knee_s and not dying:
				knee_side = -1
				_enter(Phase.SETTLE)
		Phase.SETTLE:
			if not moving:
				var bad := _off_place()
				if bad >= 0 and (phase_t < 1.6 or stay_until >= 0.0) and (fighter or stay_until < 0.0):
					_step(bad, true)
				elif stay_until < 0.0 and steady and phase_t > T.SETTLE_POSE_S and (_calm() or phase_t > 1.6):
					stand()
	# the hips
	var hurt_k := maxf(hurt[0], hurt[1]) / T.LEG_INJURY_S
	var lean_h := T.CROUCH if phase == Phase.BALANCE else 0.0
	var want_dip := lean_h + hurt_k * T.LEG_LIMP_BEND * T.LEG_INJURY * 0.6
	if slack[0] > 0.0 or slack[1] > 0.0:
		want_dip += 0.2
	if not (dying and t > legs_hold):
		dip = lerpf(dip, want_dip, clampf(dt * (14.0 if want_dip > dip else 5.0), 0.0, 1.0))
	var want_roll := 0.0
	for s in 2:
		if slack[s] > 0.0:
			want_roll = 0.22 * (1.0 if s == 0 else -1.0)
		elif hurt[s] > 0.0:
			want_roll = 0.08 * (1.0 if s == 0 else -1.0) * hurt_k
	roll = lerpf(roll, want_roll, clampf(dt * 10.0, 0.0, 1.0))
	var h := h_ref - dip
	if phase == Phase.KNEEL:
		h = T.KNEEL_H
	for s in 2:
		if swing[s] == null and slack[s] <= 0.0:
			var fl: float = Vector2(foot_at[s].x - p.x, foot_at[s].z - p.z).length() - 0.05
			if fl > T.TRAIL_M:
				continue
			var ll: float = ((leg_l[s] as Vector2).x + (leg_l[s] as Vector2).y) * 0.985
			h = minf(h, foot_at[s].y - ground + sqrt(maxf(ll * ll - fl * fl, 0.09)) + (pel_l.y - hip_l[s].y if absf(pel_l.y - hip_l[s].y) < 0.2 else 0.0))
	var lv := st[PELVIS].linear_velocity
	var vy := clampf((ground + h - p.y) * 12.0, -2.2, 1.6)
	var k := 0.55 * legs
	st[PELVIS].linear_velocity = Vector3(lerpf(lv.x, bv.x, k), lerpf(lv.y, vy, clampf(0.75 * legs, 0.0, 1.0)), lerpf(lv.z, bv.z, k))
	# leaning into the way it goes, over a gut wound, onto a shot leg
	var fwd := _fwd()
	var acc := (c - cop) * OMEGA2
	pitch = lerpf(pitch, pitch_to * clampf(1.4 - since, 0.0, 1.0), clampf(dt * 14.0, 0.0, 1.0))
	var tilt := Vector3.UP.cross(acc.limit_length(3.0)) * 0.035 + Vector3.UP.cross(fwd) * (bend_now * 0.35 + pitch) + fwd * roll
	var bas := Basis(Vector3.UP, yaw) * root_node_basis
	if tilt.length_squared() > 1e-8:
		bas = Basis(tilt.normalized(), tilt.length()) * bas
	_turn(PELVIS, bas.get_rotation_quaternion(), Vector3(0, yaw_rate, 0), 0.4 * legs, 0.08)

## The upper body has come to rest in the standing pose: a clip can take over without a jump.
func _calm() -> bool:
	for i in range(PELVIS, LTH):
		var w := av[i].length()
		if w > (0.9 if i <= HEAD else 2.0):
			return false
	return true

func _cop_box(d: Vector3) -> Vector3:
	var f := _fwd()
	var s := _right()
	return f * clampf(d.dot(f), -T.COP_FWD * 0.8, T.COP_FWD) + s * clampf(d.dot(s), -T.COP_SIDE, T.COP_SIDE)

func _foot_dir(s: int) -> Vector3:
	# (where the foot points: its flat turn against the ped's)
	var q := (foot_b[s] * foot_node_basis[s].inverse())
	var f := q * Vector3(0, 0, -1)
	return Vector3(f.x, 0, f.z).normalized()

## A foot left more than 40 degrees behind the body's turn, or -1.
func _twisted() -> int:
	var f := _fwd()
	for s in 2:
		if _foot_dir(s).dot(f) < 0.76:
			return s
	return -1

## A foot away from its place under the standing ped (SETTLE), or -1: the further one first.
func _off_place() -> int:
	var worst := 0.075
	var out := -1
	for s in 2:
		var d := foot_at[s] - _place(s)
		d.y = 0.0
		if d.length() > worst or _foot_dir(s).dot(_fwd()) < 0.94 and out < 0:
			worst = maxf(d.length(), worst)
			out = s
	return out

func _place(s: int) -> Vector3:
	var c := _hips()
	var o: Vector3 = Basis(Vector3.UP, yaw) * foot_idle[s]
	return Vector3(c.x + o.x, ground + ankle_h, c.z + o.z)

## The foot that steps: to a side push the foot on that side, else the one further from where the body goes; not twice
## the same in a row.
func _pick_foot(xi: Vector3, near: Vector3) -> int:
	var d := xi - near
	var lat := d.dot(_right())
	var along := d.dot(_fwd())
	var s := 0
	if absf(lat) > absf(along) * 1.2:
		s = 1 if lat > 0.0 else 0
		if last_foot == s and foot_at[0].distance_to(foot_at[1]) > 0.42:
			s = 1 - s
	else:
		var dn := d.normalized()
		s = 0 if foot_at[0].dot(dn) < foot_at[1].dot(dn) else 1
		if absf((foot_at[0] - foot_at[1]).dot(dn)) < 0.05 and last_foot >= 0:
			s = 1 - last_foot
	if slack[s] > 0.0 or hurt[s] > T.LEG_INJURY_S - 0.3:
		s = 1 - s
	return s

func _step(s: int, free: bool) -> void:
	var v := bv.length()
	var len_ := lerpf(T.STEP_S.x, T.STEP_S.y, clampf((v - 0.3) / 1.7, 0.0, 1.0))
	swing[s] = {"from": xf[LFT if s == 0 else RFT].origin, "fb": xf[LFT if s == 0 else RFT].basis.get_rotation_quaternion(),
		"t": 0.0, "len": len_, "to": _place(s), "lift": T.STEP_LIFT * clampf(0.55 + v * 0.55, 0.55, 2.0), "free": free}
	last_foot = s
	if not free:
		steps_done += 1

func _swing(s: int, dt: float, xi: Vector3, near: Vector3) -> void:
	if swing[s] == null:
		return
	var w: Dictionary = swing[s]
	w["t"] = float(w["t"]) + dt
	var u := clampf(float(w["t"]) / float(w["len"]), 0.0, 1.0)
	if u < 0.65 and not w.has("fixed"):
		# where the capture point will be when the foot lands, on the foot's own side, within a leg's reach
		var left := float(w["len"]) - float(w["t"])
		var other := 1 - s
		# (round 2: the hips brake, so: where they will have come to)
		var brake: float = brake_s if ran0 < 2.0 else T.BRAKE_RUN_S
		var hp := _hips()
		var land := Vector3(hp.x, 0, hp.z) + bv * (brake * (1.0 - exp(-maxf(left, 0.1) / brake)))
		var d := land - near
		var goal: Vector3
		var hips_then := land
		if phase == Phase.SETTLE or d.length() < 0.06:
			goal = _place(s)
		else:
			goal = land + d.normalized() * T.STEP_OVER + _right() * (T.STANCE_HALF * (1.0 if s == 1 else -1.0)) * (0.4 if absf(d.normalized().dot(_right())) > 0.7 else 1.0)
		var reach := minf(T.STEP_REACH_0 + T.STEP_REACH_V * bv.length(), T.STEP_REACH)   # (not far ahead of the hips: it runs its speed off)
		var off := Vector3(goal.x - hips_then.x, 0, goal.z - hips_then.z).limit_length(reach)
		goal = Vector3(hips_then.x + off.x, 0, hips_then.z + off.z)
		# not across the standing foot
		var side := (goal - foot_at[other]).dot(_right()) * (1.0 if s == 1 else -1.0)
		if side < 0.09:
			goal += _right() * ((0.09 - side) * (1.0 if s == 1 else -1.0))
		if u < 0.12 or absf(goal.x - (w["to"] as Vector3).x) + absf(goal.z - (w["to"] as Vector3).z) > 0.15 and not w.has("gy"):
			w["gy"] = _ground_at(goal)
		goal.y = float(w.get("gy", ground)) + ankle_h
		w["to"] = goal
	var e := u * u * (3.0 - 2.0 * u)
	var from: Vector3 = w["from"]
	var to: Vector3 = w["to"]
	foot_at[s] = from.lerp(to, e) + Vector3.UP * (float(w["lift"]) * sin(PI * u))
	foot_b[s] = Basis((w["fb"] as Quaternion).slerp(_foot_flat(s).get_rotation_quaternion(), clampf(u * 1.4, 0.0, 1.0)))
	if u >= 1.0:
		foot_at[s] = to
		swing[s] = null
		var gy := to.y - ankle_h
		ground = lerpf(ground, gy, 0.5) if absf(gy - ground) < 0.45 else ground
		dip = minf(dip + 0.02 * bv.length(), 0.2)   # (the weight comes down on it)

func _kneel() -> void:
	_enter(Phase.KNEEL)
	knee_s = rng.randf_range(T.KNEEL_S.x, T.KNEEL_S.y)
	bv *= 0.3
	var s := knee_side
	var f := _fwd()
	var p := _hips()
	# the shot leg's knee on the ground, its foot behind; the other foot in front
	var back := Vector3(p.x, ground + 0.10, p.z) - f * 0.42 + _right() * (0.11 * (1.0 if s == 1 else -1.0))
	var front := Vector3(p.x, ground + ankle_h, p.z) + f * 0.42 + _right() * (0.13 * (-1.0 if s == 1 else 1.0))
	for q in 2:
		var w := {"from": xf[LFT if q == 0 else RFT].origin, "fb": xf[LFT if q == 0 else RFT].basis.get_rotation_quaternion(),
			"t": 0.0, "len": 0.34, "to": back if q == s else front, "lift": 0.03}
		w["fixed"] = true
		swing[q] = w

## Two-bone reach: the limb's upper / lower world bases for an end at `to` from `from`, bending towards `pole`.
func _ik(ids: Array, l: Vector2, from: Vector3, to: Vector3, pole: Vector3) -> Array:
	var d := to - from
	var dist := clampf(d.length(), absf(l.x - l.y) + 0.03, (l.x + l.y) * 0.998)
	var u := d.normalized()
	var p := pole - u * pole.dot(u)
	p = p.normalized() if p.length_squared() > 1e-6 else _fwd()
	var ca := clampf((l.x * l.x + dist * dist - l.y * l.y) / (2.0 * l.x * dist), -1.0, 1.0)
	var sa := sqrt(1.0 - ca * ca)
	var d1 := u * ca + p * sa
	var mid := from + d1 * l.x
	var d2 := (from + u * dist - mid).normalized()
	var n := p.cross(u)
	return [_frame(d1, n) * (frame_a[ids[0]] as Basis), _frame(d2, n) * (frame_a[ids[1]] as Basis), mid]

func _legs(dt: float) -> void:
	var pq := xf[PELVIS]
	var pv := st[PELVIS].linear_velocity
	var pw := st[PELVIS].angular_velocity
	var pc := pq * com_l[PELVIS]
	var now: Array = []
	for s in 2:
		var ids: Array = [LTH, LCA, LFT] if s == 0 else [RTH, RCA, RFT]
		var hip := pq * hip_l[s]
		# the step ahead: where the hip will be
		var hip2 := hip + (pv + pw.cross(hip - pc)) * dt
		var to := foot_at[s]
		var pole := (_foot_dir(s) + _fwd()).normalized() + Vector3.UP * (0.0 if phase != Phase.KNEEL else 0.15)
		if phase == Phase.KNEEL and s == knee_side:
			pole = _fwd() + Vector3.DOWN * 0.8
		var ik := _ik(ids, leg_l[s], hip2, to, pole)
		var q0 := (ik[0] as Basis).get_rotation_quaternion()
		var q1 := (ik[1] as Basis).get_rotation_quaternion()
		var q2 := foot_b[s].get_rotation_quaternion()
		if phase == Phase.KNEEL and s == knee_side:
			q2 = (Basis(_right(), -1.0) * foot_b[s]).get_rotation_quaternion()
		var k := T.LEG_K * clampf(legs * 1.3, 0.0, 1.0)
		if leg_free[s] > 0.0:
			leg_free[s] -= dt
			now.append_array([qf[ids[0]], qf[ids[1]], qf[ids[2]]])
			continue
		now.append_array([q0, q1, q2])
		if slack[s] > 0.0:
			k *= 0.12
		elif hurt[s] > 0.0:
			k *= 0.8
		var hv := pv + pw.cross(hip - pc)
		var at := hip
		for m in 3:
			var i: int = ids[m]
			var w := _want_w(i, [q0, q1, q2][m], T.LEG_TAU)
			if prev_leg.size() == 6:
				w = _want_w(i, [q0, q1, q2][m], dt * 1.6)
			var nw := av[i].lerp(w.limit_length(24.0), k)
			st[i].angular_velocity = nw
			av[i] = nw
			var c := xf[i] * com_l[i]
			var lv := hv + nw.cross(c - at)
			st[i].linear_velocity = st[i].linear_velocity.lerp(lv, k)
			if m < 2:
				var end: Vector3 = xf[ids[m + 1]].origin
				hv = hv + nw.cross(end - at)
				at = end
	prev_leg = now

## The turn's speed that closes body i's gap to `want` in tau s.
func _want_w(i: int, want: Quaternion, tau: float) -> Vector3:
	var err := want * qf[i].inverse()
	if err.w < 0.0:
		err = -err
	var v := Vector3(err.x, err.y, err.z)
	var l := v.length()
	if l < 1e-6:
		return Vector3.ZERO
	return v * (2.0 * atan2(l, err.w) / (l * tau))

func _turn(i: int, want: Quaternion, base_w: Vector3, k: float, tau: float) -> void:
	if k <= 0.0:
		return
	var err := want * qf[i].inverse()
	if err.w < 0.0:
		err = -err
	var v := Vector3(err.x, err.y, err.z)
	var l := v.length()
	if l > 1e-6:
		base_w += v * (2.0 * atan2(l, err.w) / (l * tau))
	var w := av[i].lerp(base_w.limit_length(22.0), minf(k, 0.95))
	av[i] = w
	st[i].angular_velocity = w

func _sample_clip() -> void:
	if clip_every > 0:
		clip_every -= 1
		return
	clip_every = 3
	if clip_pose == null:
		var c := PedImpacts.stagger_clip_for(ped, shot_dir)
		if not CombatClips.ready(PedImpacts.STAGGER_DICT) or not CombatClips.has_clip(PedImpacts.STAGGER_DICT, c):
			clip_every = 1 << 30
			return
		clip_pose = RagdollClipPose.make(ped.skeleton, CombatClips.library(PedImpacts.STAGGER_DICT).get_animation(c), r.body_bone)
	clip_pose.sample(minf(since, clip_pose.anim.length))
	for i in range(SP0, LTH):
		var p := par[i]
		rel_clip[i] = (clip_pose.global_of(r.body_bone[b[p]]).basis.inverse() * clip_pose.global_of(r.body_bone[b[i]]).basis).get_rotation_quaternion()

func _upper(dt: float) -> void:
	var to_idle := phase == Phase.SETTLE
	if not to_idle:
		_sample_clip()
	bend_now = lerpf(bend_now, 0.0 if to_idle else bend * clampf((since - 0.1) / 0.3, 0.0, 1.0), clampf(dt * (4.0 if to_idle else 7.0), 0.0, 1.0))
	var strength := (1.0 - float(set_["loose_stagger"])) * _weak()
	if to_idle:
		strength = lerpf(strength, 1.3, clampf(phase_t / T.SETTLE_POSE_S, 0.0, 1.0))
	if dying:
		strength *= 0.45 + 0.55 * legs
	var start_w := clampf(t / 0.25, 0.0, 1.0)
	var settle_w := clampf(phase_t / T.SETTLE_POSE_S, 0.0, 1.0)
	settle_w = settle_w * settle_w * (3.0 - 2.0 * settle_w)
	var tau := 0.09 if to_idle else T.UP_TAU
	var k_arm := T.UP_K * strength * (1.0 - float(set_["arms_loose"]))
	var k_spine := T.UP_K * strength * T.SPINE_K * (1.0 if hits < T.RAPID_COUNT else 1.25)
	var bent := Quaternion(Vector3.UP, bend_sign * bend_now * 0.25)
	var reach := [Vector3.INF, Vector3.INF]
	# round 2 (real, chest / pistol): on its feet the trunk stays upright over the hips, the arms fly up towards the shooter
	var upright: bool = not to_idle and wound_body < LTH and wound_body >= 0
	if upright:
		k_spine = maxf(k_spine, T.UPRIGHT_K * (0.45 + 0.55 * legs))
	var fling: bool = upright and since < T.FLING_S and wound_body < LCLAV
	if fling:
		for s in 2:
			var sh := xf[LUA if s == 0 else RUA].origin
			var one: float = 1.0 if s == fling_hand else 0.55
			reach[s] = sh - shot_dir * (0.50 * one) + Vector3.UP * (0.34 * one * clampf(since / 0.2, 0.0, 1.0) - 0.12) + _right() * (0.10 * (1.0 if s == 1 else -1.0))
	if not fling and reach_at >= 0.0 and since >= reach_at and not to_idle and wound_body >= 0:
		reach = _reach_goals()
	for i in range(SP0, LTH):
		var p := par[i]
		var arm_s := 0 if i in [LUA, LFA, LHAND] else (1 if i in [RUA, RFA, RHAND] else -1)
		if arm_s >= 0 and (reach[arm_s] as Vector3) != Vector3.INF:
			if i == LUA or i == RUA:
				_reach_arm(arm_s, reach[arm_s], T.REACH_K * (0.5 + 0.5 * _weak()) if not fling else T.FLING_K, T.REACH_TAU, fling)
			continue
		var goal := rel_clip[i] if i > SP3 else rel_idle[i].slerp(rel_clip[i], T.CLIP_SPINE if not upright else 0.1)
		if to_idle:
			goal = goal.slerp(rel_idle[i] if not aims else rel_start[i], settle_w)
		var rel := goal if start_w >= 1.0 else rel_start[i].slerp(goal, start_w)
		if i <= SP3 and absf(bend_now) > 0.01:
			rel = rel * bent
		var k := k_spine if i <= HEAD else k_arm
		_turn(i, qf[p] * rel, av[p], k, tau)
	_carry((1.0 if to_idle else maxf(_weak(), 0.25) * (0.3 + 0.7 * legs)) * (1.25 if to_idle or _weak() > 0.8 else 1.0))

## The muscles carry the weight: each body above the hips moves as its joint and its turn say (else the drive only turns
## the bodies and gravity folds the spine up under them). `k`: the share a step.
func _carry(k: float) -> void:
	var k_spine := clampf(k * T.CARRY_SPINE, 0.0, 0.95)
	var k_arm := clampf(k * T.CARRY_ARM, 0.0, 0.95)
	var lv: Array[Vector3] = []
	lv.resize(NAMES.size())
	lv[PELVIS] = st[PELVIS].linear_velocity
	for i in range(SP0, LTH):
		var p := par[i]
		var at := xf[i].origin
		var want := lv[p] + av[p].cross(at - cw[p]) + av[i].cross(cw[i] - at)
		want = st[i].linear_velocity.lerp(want, k_spine if i <= HEAD else k_arm)
		lv[i] = want
		st[i].linear_velocity = want

## Which hands go to the wound, and where (a palm on it): the nearer hand; both to a gut wound.
func _reach_goals() -> Array:
	var out := [Vector3.INF, Vector3.INF]
	var w := xf[wound_body] * wound_l
	var side := (w - _hips()).dot(_right())
	if reach_hand >= 0:
		side = 1.0 if reach_hand == 1 else -1.0   # (the hand that has it keeps it)
	var first := 1 if side > 0.0 else 0
	if reach_hand < 0 and wound_body in [SP2, SP3, LCLAV, RCLAV, NECK]:
		first = 1 - first if absf(side) > 0.05 else first   # (across the chest)
	if wound_body in [LTH, RTH]:
		first = 0 if wound_body == LTH else 1
	if fighter and first == 1 and wound_body < LTH:
		first = 0             # (the gun stays in the right hand)
	reach_hand = first
	if wound_body < LTH or fighter:
		w -= shot_dir * T.REACH_SHORT   # (real: the hand stays a span in front of a chest or a belly wound; on a thigh it is on it)
	out[first] = w
	if wound_body in [SP0, SP1, PELVIS] and not fighter and since > reach_at + 0.18:
		out[1 - first] = w + _right() * (0.05 * (1.0 if first == 0 else -1.0)) + Vector3.DOWN * 0.03
	return out

## The elbow's side (in the chest's frame) that keeps the shoulder within its limits best on the way to `to`, near
## `like`: tried once when a hand sets out.
func _best_pole(s: int, ids: Array, l: Vector2, from: Vector3, to: Vector3, like: Vector3) -> Vector3:
	var u := (to - from).normalized()
	var a := like - u * like.dot(u)
	a = a.normalized() if a.length_squared() > 1e-5 else _fwd()
	var c := u.cross(a)
	var sk := ped.skeleton
	var i: int = ids[0]
	var rest := (sk.get_bone_global_rest(r.body_bone[b[par[i]]]).basis.inverse() * sk.get_bone_global_rest(r.body_bone[b[i]]).basis).inverse()
	var lim: Array = r.limits_of(NAMES[i])
	var best := a
	var bc := INF
	for n in 16:
		var ang := TAU * n / 16.0
		var p := a * cos(ang) + c * sin(ang)
		var ik := _ik(ids, l, from, to, p)
		var q := (rest * xf[par[i]].basis.inverse() * (ik[0] as Basis)).get_rotation_quaternion()
		q = -q if q.w < 0.0 else q
		var v := Vector3(q.x, q.y, q.z)
		v = v.normalized() * (2.0 * atan2(v.length(), q.w)) if v.length_squared() > 1e-10 else Vector3.ZERO
		var cost := 0.12 * (1.0 - cos(ang))
		for k in 3:
			cost += maxf(maxf(float(lim[k][0]) - v[k], v[k] - float(lim[k][1])), 0.0)
		if cost < bc:
			bc = cost
			best = p
	if DBG:
		print("POLE side %d cost %.2f" % [s, bc])
	return xf[SP3].basis.inverse() * best

func _reach_arm(s: int, to: Vector3, k: float, tau: float, brace := false) -> void:
	var ids: Array = [LUA, LFA, LHAND] if s == 0 else [RUA, RFA, RHAND]
	var l: Vector2 = arm_l[s]
	var from := xf[ids[0]].origin
	var out := _right() * (1.0 if s == 1 else -1.0)
	if brace:
		pole_l[s] = Vector3.INF
	elif (pole_l[s] as Vector3) == Vector3.INF:
		pole_l[s] = _best_pole(s, ids, Vector2(l.x, l.y + T.HAND_LEN), from, to, Vector3.DOWN * 0.8 + out * 0.8 - _fwd() * 0.35)
	var pole: Vector3 = xf[SP3].basis * (pole_l[s] as Vector3) if not brace else Vector3.DOWN * 0.5 + out * 0.8 - _fwd() * 0.35
	var ik := _ik(ids, Vector2(l.x, l.y + T.HAND_LEN), from, to, pole)
	var base := av[par[ids[0]]]
	_turn(ids[0], (ik[0] as Basis).get_rotation_quaternion(), base, k, tau)
	_turn(ids[1], (ik[1] as Basis).get_rotation_quaternion(), base, k, tau)
	_turn(ids[2], qf[ids[1]] * rel_idle[ids[2]], av[ids[1]], k, tau)

## A share a step over n steps.
static func _over(k: float, n: float) -> float:
	return k if n < 1.5 else 1.0 - pow(1.0 - clampf(k, 0.0, 0.95), n)

func _fall(dt: float) -> void:
	var n := dt * 72.0   # (steps in one: 1, or 2 when it is driven every second one)
	if thrown:
		_go_over_step(dt, n)
		return
	var m := 0.0
	if headshot:
		m = 0.25 * clampf(1.0 - phase_t / T.HEAD_LIMP_S, 0.0, 1.0)
	elif dying:
		m = T.FALL_MUSCLE * (1.3 - float(set_["loose_fall"])) * 1.4 * clampf(1.0 - phase_t / limp_s, 0.0, 1.0)
	else:
		m = T.FALL_MUSCLE * (1.3 - float(set_["loose_fall"])) * 1.4 * clampf((1.7 - phase_t) / 0.9, 0.0, 1.0)
	if m > 0.004:
		var chest := xf[SP3].origin
		var cv := st[SP3].linear_velocity
		var way := Vector3(cv.x, 0, cv.z)
		way = way.normalized() if way.length() > 0.4 else shot_dir
		var stiff := phase_t < T.FALL_LEGS_S   # (the legs still hold out as it goes over: it topples, it does not squat)
		var brace := not headshot and chest.y - ground > 0.32 and phase_t > 0.08 and phase_t < 0.9
		for i in range(SP0, NAMES.size()):
			if brace and i in [LUA, LFA, LHAND, RUA, RFA, RHAND]:
				if i == LUA or i == RUA:
					var s := 0 if i == LUA else 1
					var g := chest + way * 0.42 + way.cross(Vector3.UP) * (0.2 * (1.0 if s == 1 else -1.0) * (1.0 if way.dot(_fwd()) > 0.0 else -1.0))
					g.y = maxf(ground + 0.04, chest.y - 0.5)
					_reach_arm(s, g, _over(T.BRACE_K * (m / T.FALL_MUSCLE), n), 0.1, true)
				continue
			var p := par[i]
			var rel := rel_clip[i] if i < LTH and i > HEAD and not dying else rel_idle[i]
			if i in [LCA, RCA]:
				rel = rel * Quaternion(Vector3.UP, -0.4 if not stiff else -0.1)
			_turn(i, qf[p] * rel, av[p], _over(m * ((T.FALL_LEGS if stiff else 0.7) if i >= LTH else 1.0), n), 0.14)
	# (not left kneeling, sitting or bridged on its own joints: the chest goes on over, the hips to a side)
	if phase_t > 0.06 and phase_t < 5.0 and maxf(_hips().y, xf[SP3].origin.y) - ground > 0.3:
		var cv2 := st[SP3].linear_velocity
		var way2 := Vector3(cv2.x, 0, cv2.z)
		var slow := clampf(1.2 - way2.length(), 0.0, 1.0)
		if phase_t < 0.45:
			slow = 1.0
			way2 = bv.normalized() if bv.length() > 1.5 else shot_dir   # (over it goes, the way it was pushed)
		else:
			way2 = way2.normalized() if way2.length() > 0.25 else shot_dir
		for k: int in [SP1, SP2, SP3, HEAD]:
			st[k].linear_velocity += way2 * (T.TIP_ACC * dt * slow)
		if phase_t > 0.35 and _hips().y - ground > 0.28:
			var lat := way2.cross(Vector3.UP) * (1.0 if last_foot == 0 else -1.0)
			for k: int in [PELVIS, SP0, LTH, RTH]:
				st[k].linear_velocity += lat * (T.TIP_ACC * dt * slow)
	# (the light bodies rattle on their limits once down)
	if phase_t > 1.0:
		for k: int in [LFA, LHAND, RFA, RHAND, LFT, RFT, NECK, HEAD]:
			st[k].angular_velocity *= pow(0.8, n)
	if dying and phase_t > 1.6 and _hips().y - ground < 0.35:
		for k in NAMES.size():
			st[k].angular_velocity *= pow(0.9, n)
			st[k].linear_velocity *= pow(0.94, n)
	if (dying or phase_t > T.MIN_DOWN_S) and (_hips().y - ground < 0.36 or phase_t > 5.0):
		r._settle_check(dt)

# --- back to the clips -------------------------------------------------------------------------------------------

## Steady in the standing pose: the ped node comes under the body, the standing clip plays, the simulation fades.
func stand() -> void:
	if dying:
		collapse()   # (round 3: the dead do not stand)
		return
	var hold := RagdollBlend.take(r)
	r.unanchor()
	var p := _hips()
	var o: Vector3 = Basis(Vector3.UP, yaw) * Vector3.ZERO
	ped.global_rotation = Vector3(0, yaw, 0)
	ped.global_position = Vector3(p.x + o.x, ground, p.z + o.z)
	ped.snap_to_ground(ground)
	# the standing clip's hips over the node's origin are where the body's are
	if aims:
		ped.clip = clip0
		ped.player.play(clip0, 0.0)   # (back in its aim, as the game's fighter is)
	else:
		ped.play("loco", "", "idle", 0.0, true)
	ped.advance(0.0)
	var sk := ped.skeleton
	var c := sk.global_transform * sk.get_bone_global_pose(sk.find_bone("SKEL_Pelvis")).origin
	ped.global_position += Vector3(p.x - c.x, 0, p.z - c.z)
	r.mode = PedRagdoll.Mode.GETUP
	r.brain = null
	r.stand_after = true
	r._blend = 0.0
	r._blend_len = T.STAND_BLEND_S
	r.set_physics_process(false)
	r.set_process(true)
	r._release(hold)

## QC_SR_DBG=1: each joint's angles against its rest (deg about the bone's x, y, z; the legs' wanted ones after them).
func _debug() -> void:
	var o := "t %.2f ph %d y %.2f bv %.2f legs %.2f steps %d weak %.2f |" % [t, phase, _hips().y - ground, bv.length(), legs, steps_done, _weak()]
	var sk := ped.skeleton
	for i in range(SP0, NAMES.size()):
		var pr := sk.get_bone_global_rest(r.body_bone[b[par[i]]]).basis.inverse() * sk.get_bone_global_rest(r.body_bone[b[i]]).basis
		o += " %s%s" % [NAMES[i].substr(5, 7), _expd(pr.inverse() * xf[par[i]].basis.inverse() * xf[i].basis)]
		if i >= LTH and prev_leg.size() == 6:
			var q: Quaternion = prev_leg[i - LTH]
			var pb := xf[PELVIS].basis if i in [LTH, RTH] else Basis(prev_leg[i - LTH - 1] as Quaternion)
			o += "->%s" % _expd(pr.inverse() * pb.inverse() * Basis(q))
	print(o)

static func _expd(m: Basis) -> String:
	var q := m.get_rotation_quaternion()
	if q.w < 0.0:
		q = -q
	var v := Vector3(q.x, q.y, q.z)
	v = v.normalized() * rad_to_deg(2.0 * atan2(v.length(), q.w)) if v.length() > 1e-6 else Vector3.ZERO
	return "(%.0f %.0f %.0f)" % [v.x, v.y, v.z]
