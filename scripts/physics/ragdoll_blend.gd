class_name RagdollBlend
extends SkeletonModifier3D
## The pose a ragdoll ended in, held on the skeleton while the clip that follows takes over (shot reactions 12-24): `weight`
## runs from 1 to 0, this modifier mixes its pose with the animation's by it. The simulation is
## gone from the first frame on: before, the bodies went on falling limp under the blend and the simulator wrote their
## poses against where the ped's node had been a step before: a jump of the node's move for one frame.

var weight := 1.0
var floor_y := -INF              ## (world) the ground under the ped
var _limbs: Array = []
var root := -1                   ## the bone the pelvis body carries (SKEL_ROOT), held in the world
var root_world := Transform3D()
var bones := PackedInt32Array()  ## the others: their local places and rotations
var poss := PackedVector3Array()
var rots: Array[Quaternion] = []
## (round 2) what still moved goes on moving, slower and slower (CARRY_S), instead of stopping dead: the turn of each bone and
## the root's way in one physics step
const CARRY_S := 0.09
var spins: Array[Quaternion] = []
var root_v := Vector3.ZERO
var age := -1.0 / 72.0           ## (MEASURED: the pose taken is two steps on from the last one drawn: the first frame goes one back)

## Takes the pose of `rag`'s bodies (its simulator still there).
static func take(rag: PedRagdoll) -> RagdollBlend:
	var m := RagdollBlend.new()
	m.name = "RagdollBlend"
	var sk := rag.ped.skeleton
	var inv := sk.global_transform.affine_inverse()
	var g := {}
	var g2 := {}   # (the bodies a step on)
	const STEP := 1.0 / 72.0
	for i in rag.bodies.size():
		var x := rag.bodies[i].global_transform
		g[rag.body_bone[i]] = inv * x
		var s := PhysicsServer3D.body_get_direct_state(rag.bodies[i].get_rid())
		var w := s.angular_velocity.limit_length(12.0)
		g2[rag.body_bone[i]] = inv.basis.orthonormalized() * (Basis(w.normalized(), w.length() * STEP) if w.length() > 1e-4 else Basis()) * x.basis.orthonormalized()
	var order: Array = g.keys()
	order.sort()
	m.root = rag.body_bone[rag.root_body]
	m.root_world = rag.bodies[rag.root_body].global_transform
	if PedRagdoll.lean:
		m.root_v = rag.bodies[rag.root_body].linear_velocity.limit_length(3.0)
	for b: int in order:
		if b == m.root:
			continue
		# the bones between two bodies (the neck's, the pelvis') keep the pose they have, not the next clip's
		var chain: Array = []
		var q := sk.get_bone_parent(b)
		while q >= 0 and not g.has(q):
			chain.push_front(q)
			q = sk.get_bone_parent(q)
		var pg: Transform3D = g[q] if q >= 0 else Transform3D()
		for c: int in chain:
			pg = pg * sk.get_bone_pose(c)
			if not m.bones.has(c):
				m.bones.append(c)
				m.poss.append(sk.get_bone_pose_position(c))
				m.rots.append(sk.get_bone_pose_rotation(c))
		m.bones.append(b)
		m.poss.append(pg.affine_inverse() * (g[b] as Transform3D).origin)
		var now := (pg.basis.orthonormalized().inverse() * (g[b] as Transform3D).basis.orthonormalized()).get_rotation_quaternion()
		m.rots.append(now)
		if PedRagdoll.lean:
			var pb: Basis = g2[q] if q >= 0 else Basis()
			for c: int in chain:
				pb = pb * Basis(sk.get_bone_pose_rotation(c))
			while m.spins.size() < m.rots.size() - 1:
				m.spins.append(Quaternion.IDENTITY)
			m.spins.append((now.inverse() * (pb.orthonormalized().inverse() * (g2[b] as Basis)).get_rotation_quaternion()).normalized())
	return m

func _process_modification_with_delta(_delta: float) -> void:
	var sk := get_skeleton()
	if sk == null or root < 0:
		return
	var up := sk.get_bone_parent(root)
	var on := CARRY_S * (1.0 - exp(-age / CARRY_S)) if age > 0.0 else age   # (the time it has gone on for)
	var x := sk.global_transform.affine_inverse() * root_world.translated(root_v * on)
	if up >= 0:
		x = sk.get_bone_global_pose(up).affine_inverse() * x
	sk.set_bone_pose_position(root, sk.get_bone_pose_position(root).lerp(x.origin, weight))
	sk.set_bone_pose_rotation(root, sk.get_bone_pose_rotation(root).slerp(x.basis.get_rotation_quaternion(), weight))
	for i in bones.size():
		var to := rots[i]
		if i < spins.size() and on != 0.0:
			to = to * _more(spins[i], on * 72.0)
		sk.set_bone_pose_rotation(bones[i], sk.get_bone_pose_rotation(bones[i]).slerp(to, weight))
		sk.set_bone_pose_position(bones[i], sk.get_bone_pose_position(bones[i]).lerp(poss[i], weight))
	if floor_y > -INF and weight < 1.0:
		_over_floor(sk)

## `q`, a small turn, `n` times over.
static func _more(q: Quaternion, n: float) -> Quaternion:
	if q.w < 0.0:
		q = -q
	var v := Vector3(q.x, q.y, q.z)
	var l := v.length()
	return Quaternion(v / l, 2.0 * atan2(l, q.w) * n) if l > 1e-6 else Quaternion.IDENTITY

## A limb on its way from the ragdoll's pose to the clip's goes over the floor, not through it: a bone whose end would be
## under it is turned up about its own joint.
func _over_floor(sk: Skeleton3D) -> void:
	if _limbs.is_empty():
		for s in ["L", "R"]:
			for p in [["Thigh", "Calf"], ["Calf", "Foot"], ["UpperArm", "Forearm"], ["Forearm", "Hand"]]:
				_limbs.append([sk.find_bone("SKEL_%s_%s" % [s, p[0]]), sk.find_bone("SKEL_%s_%s" % [s, p[1]])])
	var g := sk.global_transform
	for l: Array in _limbs:
		if l[0] < 0 or l[1] < 0:
			continue
		var bg := g * sk.get_bone_global_pose(l[0])
		var d := bg * sk.get_bone_pose_position(l[1]) - bg.origin
		var low := floor_y + 0.03
		if bg.origin.y + d.y >= low:
			continue
		var n := d.length()
		var dy := clampf(low - bg.origin.y, -n * 0.98, n * 0.98)
		var flat := Vector3(d.x, 0, d.z)
		if flat.length_squared() < 1e-6 or n < 1e-4:
			continue
		var to := flat.normalized() * sqrt(n * n - dy * dy) + Vector3.UP * dy
		var turned := Basis(Quaternion(d / n, to / n)) * bg.basis
		var pg := g * sk.get_bone_global_pose(sk.get_bone_parent(l[0]))
		sk.set_bone_pose_rotation(l[0], (pg.basis.orthonormalized().inverse() * turned.orthonormalized()).get_rotation_quaternion())

## The mix as it is drawn now written into the skeleton's own pose (a shot during the blend: the next ragdoll starts
## from what is seen), and the modifier gone.
func bake() -> void:
	if weight > 0.001:
		_process_modification_with_delta(0.0)
	drop()

func drop() -> void:
	var sk := get_skeleton()
	if get_parent() != null:
		get_parent().remove_child(self)
	queue_free()
	if sk != null:
		PedHelperBones.on_pose_change_only(sk)   # (back to updates on a pose change only)
