class_name CutscenePtfx
extends RefCounted
## The cutscene's particle effects (.cut events 24 PLAY_PARTICLE_EFFECT / 25 STOP_PARTICLE_EFFECT on
## `particle_effect` objects: fxlist + effect name, scene.json from gta5/cutexport.py) through the
## particle runtime. Wired into CutsceneRuntime._event / _finish on
## cutscenes-round2 (218142a, loaded by path).
##
## Placement: the event's vInitialBoneOffset / vInitialBoneRotation (quaternion x, y, z, w) are in the
## cutscene's scene frame (as the lights' positions), so world = CutsceneRuntime.origin x local. With
## iAttachParentId >= 0 the effect follows that actor (its root node; the bone, iAttachBoneHash, is
## not resolved yet: a gap for effects on hands / weapons). STOP ends emission; particles already
## born live out their life, as in the game (cs_ped_foot_dusty: PLAY, STOP one frame later, a 1 s puff).

const GODOT := PtfxInstance.GODOT

static func _handles(rt) -> Dictionary:
	if not rt.has_meta("ptfx_handles"):
		rt.set_meta("ptfx_handles", {})
	return rt.get_meta("ptfx_handles")

static func play(rt, oid: int, args) -> int:
	if rt.host == null or not rt.host.is_inside_tree() or not PtfxLibrary.exists():
		return 0
	var o: Dictionary = rt.data.objects.get(oid, {})
	var fxlist := String(o.get("fxlist", ""))
	var fx := String(o.get("fx", ""))
	if fx == "":
		return 0
	var off: Array = [0, 0, 0]
	var rot: Array = [0, 0, 0, 1]
	var parent := -1
	if args is Dictionary:
		off = args.get("vInitialBoneOffset", off)
		rot = args.get("vInitialBoneRotation", rot)
		parent = int(args.get("iAttachParentId", -1))
	var q := Quaternion(float(rot[0]), float(rot[1]), float(rot[2]), float(rot[3]))
	if q.length_squared() < 1e-6:
		q = Quaternion.IDENTITY
	var local_gta := Transform3D(Basis(q.normalized()), Vector3(float(off[0]), float(off[1]), float(off[2])))
	var local := PtfxInstance.to_godot_xform(local_gta)
	var mgr := PtfxManager.of(rt.host)
	var h := 0
	var actor = rt.actors.get(parent, {}).get("node") if parent >= 0 else null
	if actor is Node3D and is_instance_valid(actor):
		# offsets of attached effects are relative to the parent object
		h = mgr.start(fxlist, fx, (actor as Node3D).global_transform * local, 1.0, false, actor, local)
	else:
		h = mgr.start(fxlist, fx, rt.origin * local, 1.0, false)
	if h != 0:
		var hs := _handles(rt)
		if hs.has(oid):
			mgr.stop(hs[oid])
		hs[oid] = h
	else:
		rt.gaps["particle effect " + fx] = rt.gaps.get("particle effect " + fx, 0) + 1
	return h

static func stop(rt, oid: int) -> void:
	var hs := _handles(rt)
	if hs.has(oid) and rt.host != null and rt.host.is_inside_tree():
		PtfxManager.of(rt.host).stop(hs[oid])
		hs.erase(oid)

## End of the cutscene: every effect it started stops emitting.
static func finish(rt) -> void:
	for oid in _handles(rt).keys():
		stop(rt, oid)
