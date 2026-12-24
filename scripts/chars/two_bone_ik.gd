class_name TwoBoneIK
extends RefCounted
## Analytic two-bone IK on a Skeleton3D's current pose (skeleton space).
## Upper bone (shoulder / hip) stays where it is; the middle joint (elbow /
## knee) bends in the plane of the target and the pole; each bone is turned
## by the shortest arc from its animated direction, so the animation's twist
## is kept. The end bone (hand / foot) keeps its local pose unless an end
## basis is given.

## Returns false when a bone is missing. Positions/bases are skeleton space.
static func solve(skel: Skeleton3D, upper: int, middle: int, end: int, target: Vector3, pole: Vector3,
		end_basis: Variant = null, influence := 1.0) -> bool:
	if upper < 0 or middle < 0 or end < 0:
		return false
	var gu := skel.get_bone_global_pose(upper)
	var gm := skel.get_bone_global_pose(middle)
	var ge := skel.get_bone_global_pose(end)
	var a := gu.origin
	var b := gm.origin
	var c := ge.origin
	var l1 := a.distance_to(b)
	var l2 := b.distance_to(c)
	if l1 < 1e-4 or l2 < 1e-4:
		return false
	var t := c.lerp(target, influence)
	var d := clampf(a.distance_to(t), absf(l1 - l2) + 1e-3, (l1 + l2) * 0.9995)
	var dir := (t - a).normalized() if a.distance_to(t) > 1e-5 else (c - a).normalized()
	var cos_a := clampf((l1 * l1 + d * d - l2 * l2) / (2.0 * l1 * d), -1.0, 1.0)
	var pd := pole - a
	pd = pd - dir * pd.dot(dir)
	if pd.length_squared() < 1e-8:
		pd = (b - a) - dir * (b - a).dot(dir)  # pole on the reach line: keep the current bend plane
	if pd.length_squared() < 1e-8:
		pd = dir.cross(Vector3.RIGHT if absf(dir.x) < 0.9 else Vector3.UP)
	pd = pd.normalized()
	var b_new := a + dir * (cos_a * l1) + pd * (sqrt(maxf(0.0, 1.0 - cos_a * cos_a)) * l1)
	var c_new := a + dir * d
	var r1 := _arc((b - a).normalized(), (b_new - a).normalized())
	var gu_new := Transform3D(Basis(r1) * gu.basis, a)
	var gm_basis := Basis(r1) * gm.basis
	var cur := (Basis(r1) * (c - b)).normalized()
	var r2 := _arc(cur, (c_new - b_new).normalized())
	var gm_new := Transform3D(Basis(r2) * gm_basis, b_new)
	_set_global(skel, upper, gu_new)
	_set_global(skel, middle, gm_new)
	if end_basis != null:
		_set_global(skel, end, Transform3D(end_basis as Basis, c_new))
	return true

## Shortest rotation taking unit vector u onto v.
static func _arc(u: Vector3, v: Vector3) -> Quaternion:
	var d := u.dot(v)
	if d > 0.999999:
		return Quaternion.IDENTITY
	if d < -0.999999:
		var axis := u.cross(Vector3.RIGHT)
		if axis.length_squared() < 1e-6:
			axis = u.cross(Vector3.UP)
		return Quaternion(axis.normalized(), PI)
	return Quaternion(u, v)

## Sets a bone's skeleton-space pose through its local pose (parent's current global).
static func _set_global(skel: Skeleton3D, bone: int, g: Transform3D) -> void:
	var p := skel.get_bone_parent(bone)
	var local := g if p < 0 else skel.get_bone_global_pose(p).affine_inverse() * g
	skel.set_bone_pose_position(bone, local.origin)
	skel.set_bone_pose_rotation(bone, local.basis.get_rotation_quaternion())

## Orthonormal frame with z = fwd and x = side (made orthogonal to fwd).
static func frame(side: Vector3, fwd: Vector3) -> Basis:
	var z := fwd.normalized()
	var x := (side - z * side.dot(z)).normalized()
	var y := z.cross(x)
	return Basis(x, y, z)
