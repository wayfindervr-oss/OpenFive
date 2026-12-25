class_name VrBodyHands
extends RefCounted
## "Body: Hands only" (the pause menu's Camera page, QuestPrefs.PREF_FP_BODY; user decision 2026-10-20, FORMATS
## "VR differences (allowed)"): the player's first-person body is drawn without its arms between the shoulder and
## the wrist. The arm IK still runs (the hands are placed through the arm chain exactly as before) and the hands,
## their grips and the rest of the body are unchanged; only the upper arm and forearm skin is left out, so arms that
## cannot match the player's real elbows never flail in view.
##
## Mesh level, once per component mesh (cached): a vertex belongs to an arm when at least half its skin weight is on
## that side's arm chain (SKEL_x_UpperArm and its children, the hand's subtree included); it is cut when it lies more
## than CUFF up the forearm from the wrist joint and more than SHOULDER_KEEP down the upper arm from the shoulder joint
## (both measured along the bone in the bind pose). A triangle with a cut vertex is dropped. The open rims this leaves
## (the sleeve at the wrist, the stub at the shoulder) are closed with a fan cap skinned like the rim: a short sleeve
## cuff over a closed wrist, never a hole into the hand.

## m of forearm kept above the wrist joint: the cuff. Gameplay fixes 10-25 (the user's headset capture: big dark
## cylinders round the wrists on the wheel): a sleeve (CUFF_SLEEVE) is cut shorter and drawn in to the wrist (TIGHT_GAP
## over the hands' own skin there, angle by angle), its cap shaded as the sleeve (its own normals, no darkening). Bare
## arms keep CUFF: the peds' skin is cut away under a watch / bracelet, and a cut inside one left it hollow
const CUFF := 0.035
const CUFF_SLEEVE := 0.028
## a component is sleeved when under BARE_SHARE of its forearm vertices 0.5-8 cm up from the wrist lie within SKIN_NEAR m
## of the hand's skin radius there (bare forearm skin)
const BARE_SHARE := 0.35   ## INFERRED: Michael's suit 0.29 (its shirt cuff), Franklin 0.48, Trevor 1.0, their watches 0.38 / 0.43
const SKIN_NEAR := 0.005
## the hands' own component (bare skin under the sleeve): cut closer to the wrist, so its cap sits inside the sleeve's
## (a skin disc showed inside the cuff's cap when both were cut at CUFF); 0.012 -> 0 with the tight cuff (the bent
## wrist pushed the skin out under it). QC_CUFF overrides CUFF (m)
const CUFF_HAND_SLOT := 0.012
const SHOULDER_KEEP := 0.05    ## m of upper arm kept below the shoulder joint (the shoulder's own skin, under the clip)
const SIDES := ["L", "R"]
## the tight cuff (INFERRED, the game's first-person cuffs sit close on the wrist): a sleeve vertex between the cut and
## TIGHT_END past the wrist joint is pulled towards the forearm's axis until it lies TIGHT_GAP outside the hand
## component's skin in its direction (the skin's largest radius per PROFILE_BINS sector, near the wrist)
const TIGHT_GAP := 0.006
const TIGHT_END := 0.015
const TIGHT_LAYER_K := 0.2     ## the share of a vertex's radius over the target it keeps (layers stay apart)
const TIGHT_FADE := 0.015      ## m past TIGHT_END over which the pull fades out (the sleeve's own shape beyond)
const CAP_DOME := 0.006        ## m: the cap's centre out of the rim's plane
const PROFILE_BINS := 16
const PROFILE_SPAN := Vector2(-0.012, 0.012)   ## m along the forearm from the wrist joint: where the skin is measured

## content key -> stripped ArrayMesh (false: nothing to cut); 12-24: also "profile/<hand mesh>" -> _hand_profile's answer
## and "sleeved/<mesh>/<hand mesh>" -> _sleeved's
static var _cache: Dictionary = {}
## 12-24: every outfit apply went over all the vertices of the hands and of each component again, before the cut's cache
## was asked (most of the ~0.2 s an apply cost on the headset). QC_OLD_HANDS_MEMO=1: as before.
static var OLD_MEMO := OS.get_environment("QC_OLD_HANDS_MEMO") == "1"
static var vertex_passes := 0   ## (tests) loops over a mesh's vertices so far

## A mesh by content: its name, bounds and surface lengths.
static func _mesh_key(m: Mesh) -> String:
	var key := "%s/%s" % [m.resource_name, m.get_aabb()]
	for s in m.get_surface_count():
		key += "/%d" % (m as ArrayMesh).surface_get_array_len(s)
	return key

## `src` (the full mesh of `mi`, skinned to `skel` through mi.skin) without its arms; `src` itself when it has no
## arm skin to cut.
static func hands_only_mesh_of(mi: MeshInstance3D, src: Mesh, skel: Skeleton3D) -> Mesh:
	var is_hand := String(mi.name).get_slice("_", 0) == "hand"
	if src == null or skel == null or mi.skin == null or not (src is ArrayMesh):
		return src
	# the hands' skin at the wrist (the sleeve's cuff is drawn in to it): from the sibling hand component
	var profile := {} if is_hand else _hand_profile(mi, skel)
	var cuff := CUFF_HAND_SLOT
	if not is_hand:
		cuff = CUFF_SLEEVE if _sleeved_memo(src as ArrayMesh, mi.skin, skel, profile) else CUFF
		if OS.has_environment("QC_CUFF"):
			cuff = float(OS.get_environment("QC_CUFF"))
	# by content, not instance: a body rebuilt for the same ped (Player.rebuild_body, a story switch) reloads its glb
	# into new mesh objects; the cut (35-105 ms a body on the desktop) is reused
	var key := "%s/%.3f/%s" % [src.resource_name, cuff, str(profile.get("key", ""))]
	for s in src.get_surface_count():
		key += "/%d" % src.surface_get_array_len(s)
	if _cache.has(key):
		var c: Variant = _cache[key]
		return c if c is Mesh else src   # false: nothing to cut
	if _cache.size() > 192:   # (96 before the profile and sleeve answers lay in it too)
		_cache.clear()
	var out := _strip(src as ArrayMesh, mi.skin, skel, cuff, profile)
	_cache[key] = out if out != src else false
	return out

static func _sleeved_memo(src: ArrayMesh, skin: Skin, skel: Skeleton3D, profile: Dictionary) -> bool:
	if OLD_MEMO or profile.is_empty():
		return _sleeved(src, skin, skel, profile)
	var key := "sleeved/%s/%s" % [_mesh_key(src), profile.get("mesh", "")]
	if not _cache.has(key):
		_cache[key] = _sleeved(src, skin, skel, profile)
	return _cache[key]

## Whether the component's forearms are in sleeves (see SLEEVE_SHARE); false without the hand's skin profile.
static func _sleeved(src: ArrayMesh, skin: Skin, skel: Skeleton3D, profile: Dictionary) -> bool:
	if profile.is_empty():
		return false
	vertex_passes += 1
	var info := _arm_binds(skin, skel)
	var joints: Dictionary = info["joints"]
	var over := 0
	var all := 0
	for si in src.get_surface_count():
		var arrays := src.surface_get_arrays(si)
		var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		var bones = arrays[Mesh.ARRAY_BONES]
		var weights = arrays[Mesh.ARRAY_WEIGHTS]
		if verts.is_empty() or bones == null or weights == null:
			continue
		var stride: int = (bones as Variant).size() / verts.size()
		for v in verts.size():
			var s := _side_of_vertex(v, stride, bones, weights, info["side"])
			if s == "" or not joints.has(s) or not profile.has(s):
				continue
			var j: Array = joints[s]
			var fore := ((j[2] as Vector3) - (j[1] as Vector3)).normalized()
			var d := verts[v] - (j[2] as Vector3)
			var t := d.dot(fore)
			if t > -0.005 or t < -0.08:
				continue
			var r := d - fore * t
			all += 1
			if r.length() < (profile[s] as PackedFloat32Array)[_bin_of(r, _across(fore))] + SKIN_NEAR:
				over += 1
	if OS.has_environment("QC_CUFF_DBG"):
		print("[cuff] %s: %d of %d forearm vertices near the skin" % [src.resource_name, over, all])
	return all > 0 and float(over) / float(all) < BARE_SHARE

## Two unit vectors across the forearm (`fore`), the same for every component of a ped.
static func _across(fore: Vector3) -> Array:
	var e1 := fore.cross(Vector3.UP)
	if e1.length_squared() < 1e-4:
		e1 = fore.cross(Vector3.FORWARD)
	e1 = e1.normalized()
	return [e1, fore.cross(e1).normalized()]

static func _bin_of(r: Vector3, ax: Array) -> int:
	var ang := atan2(r.dot(ax[1] as Vector3), r.dot(ax[0] as Vector3))
	return posmod(int(floor((ang + PI) / TAU * PROFILE_BINS)), PROFILE_BINS)

## Per side: the hand component's skin radius round the forearm axis near the wrist, per sector (bind pose, the hand
## mesh's space: the components of a ped share it). {} without a hand component.
static func _hand_profile(mi: MeshInstance3D, skel: Skeleton3D) -> Dictionary:
	var parent := mi.get_parent()
	if parent == null:
		return {}
	var hand: MeshInstance3D = null
	for c in parent.get_children():
		if c is MeshInstance3D and String(c.name).get_slice("_", 0) == "hand" and (c as MeshInstance3D).skin != null:
			hand = c
			break
	if hand == null:
		return {}
	var hm: Mesh = hand.get_meta(&"qc_full_mesh", hand.mesh)
	if not (hm is ArrayMesh):
		return {}
	var memo := "profile/" + _mesh_key(hm)
	if not OLD_MEMO and _cache.has(memo):
		return _cache[memo]
	var out := _hand_profile_of(hm as ArrayMesh, hand.skin, skel)
	if not out.is_empty():
		out["mesh"] = memo
	if not OLD_MEMO:
		_cache[memo] = out
	return out

static func _hand_profile_of(hm: ArrayMesh, skin: Skin, skel: Skeleton3D) -> Dictionary:
	vertex_passes += 1
	var info := _arm_binds(skin, skel)
	var side_of: PackedInt32Array = info["side"]
	var joints: Dictionary = info["joints"]
	var out := {}
	for s in joints:
		var rad := PackedFloat32Array()
		rad.resize(PROFILE_BINS)
		out[s] = rad
	for si in hm.get_surface_count():
		var arrays := hm.surface_get_arrays(si)
		var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		var bones = arrays[Mesh.ARRAY_BONES]
		var weights = arrays[Mesh.ARRAY_WEIGHTS]
		if verts.is_empty() or bones == null or weights == null:
			continue
		var stride: int = (bones as Variant).size() / verts.size()
		for v in verts.size():
			var s := _side_of_vertex(v, stride, bones, weights, side_of)
			if s == "" or not out.has(s):
				continue
			var j: Array = joints[s]
			var fore := ((j[2] as Vector3) - (j[1] as Vector3)).normalized()
			var d := verts[v] - (j[2] as Vector3)
			var t := d.dot(fore)
			if t < PROFILE_SPAN.x or t > PROFILE_SPAN.y:
				continue
			var r := d - fore * t
			var b := _bin_of(r, _across(fore))
			var rad: PackedFloat32Array = out[s]
			rad[b] = maxf(rad[b], r.length())
	var key := ""
	for s in out.keys():
		var rad: PackedFloat32Array = out[s]
		# a sector with no skin vertex: the larger of its neighbours (a coarse hand mesh)
		for pass_ in 2:
			for b in PROFILE_BINS:
				if rad[b] <= 0.0:
					rad[b] = maxf(rad[(b + 1) % PROFILE_BINS], rad[(b + PROFILE_BINS - 1) % PROFILE_BINS])
		var mx := 0.0
		for b in PROFILE_BINS:
			mx = maxf(mx, rad[b])
		if mx <= 0.0:
			out.erase(s)
			continue
		key += "%s%.4f" % [s, mx]
	if out.is_empty():
		return {}
	out["key"] = key
	return out

## "L" / "R" when at least half the vertex's skin weight is on that side's arm chain, else "".
static func _side_of_vertex(v: int, stride: int, bones: Variant, weights: Variant, side_of: PackedInt32Array) -> String:
	var wl := 0.0
	var wr := 0.0
	for k in stride:
		var w: float = weights[v * stride + k]
		if w <= 0.0:
			continue
		var b: int = bones[v * stride + k]
		if b < 0 or b >= side_of.size():
			continue
		match side_of[b]:
			1: wl += w
			2: wr += w
	if wl >= 0.5:
		return "L"
	if wr >= 0.5:
		return "R"
	return ""

## Per bind index: 0 = not an arm bone, 1 = left arm, 2 = right arm; joints in mesh space per side.
static func _arm_binds(skin: Skin, skel: Skeleton3D) -> Dictionary:
	var side_of := PackedInt32Array()
	side_of.resize(skin.get_bind_count())
	var joints := {}
	var arm_bones := {}
	for si in SIDES.size():
		var s: String = SIDES[si]
		var ua := skel.find_bone("SKEL_%s_UpperArm" % s)
		if ua < 0:
			continue
		for b in skel.get_bone_count():
			var p := b
			while p >= 0 and p != ua:
				p = skel.get_bone_parent(p)
			if p == ua:
				arm_bones[b] = si + 1
	var by_name := {}
	for i in skin.get_bind_count():
		var bn := String(skin.get_bind_name(i))
		var b := skel.find_bone(bn) if bn != "" else skin.get_bind_bone(i)
		side_of[i] = int(arm_bones.get(b, 0))
		by_name[skel.get_bone_name(b) if b >= 0 else bn] = skin.get_bind_pose(i).affine_inverse().origin
	for s in SIDES:
		var names := ["SKEL_%s_UpperArm" % s, "SKEL_%s_Forearm" % s, "SKEL_%s_Hand" % s]
		var ok := true
		for n in names:
			ok = ok and by_name.has(n)
		if ok:
			joints[s] = [by_name[names[0]], by_name[names[1]], by_name[names[2]]]
	return {"side": side_of, "joints": joints}

static func _strip(src: ArrayMesh, skin: Skin, skel: Skeleton3D, cuff: float, profile := {}) -> Mesh:
	if src.get_blend_shape_count() > 0:
		return src   # (the head: no arm skin)
	vertex_passes += 1
	var info := _arm_binds(skin, skel)
	var side_of: PackedInt32Array = info["side"]
	var joints: Dictionary = info["joints"]
	if joints.is_empty():
		return src
	# a first pass measures every surface's rims (centre, mean radius): a cap inside a larger rim of the same arm (a
	# lining, a shirt cuff under the sleeve, the skin under a watch) stays flat under the outer one's dome (level, they
	# z-fought: white shirt and skin texels through the cuff's end)
	var rims: Array = []
	for s in src.get_surface_count():
		if src.surface_get_primitive_type(s) == Mesh.PRIMITIVE_TRIANGLES:
			_strip_surface(src.surface_get_arrays(s), side_of, joints, cuff, profile, rims)
	var out := ArrayMesh.new()
	var changed := false
	for s in src.get_surface_count():
		var arrays := src.surface_get_arrays(s)
		var mat := src.surface_get_material(s)
		var fmt := src.surface_get_format(s)
		var flags := fmt & Mesh.ARRAY_FLAG_USE_8_BONE_WEIGHTS
		var prim := src.surface_get_primitive_type(s)
		var cut := _strip_surface(arrays, side_of, joints, cuff, profile, rims, false) if prim == Mesh.PRIMITIVE_TRIANGLES else []
		if not cut.is_empty():
			arrays = cut
			changed = true
		out.add_surface_from_arrays(prim, arrays, [], {}, flags)
		out.surface_set_material(s, mat)
		out.surface_set_name(s, src.surface_get_name(s))
	if not changed:
		return src
	out.resource_name = src.resource_name + "_hands"
	return out

## The surface's arrays with the arms cut and the rims capped; [] when nothing is cut.
## rims: every surface's rim loops as [centre, mean radius]; measure: only append this surface's to it.
static func _strip_surface(arrays: Array, side_of: PackedInt32Array, joints: Dictionary, cuff: float, profile := {},
		rims: Array = [], measure := true) -> Array:
	var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var bones = arrays[Mesh.ARRAY_BONES]
	var weights = arrays[Mesh.ARRAY_WEIGHTS]
	var n := verts.size()
	if n == 0 or bones == null or weights == null or (bones as Variant).size() == 0:
		return []
	var stride: int = (bones as Variant).size() / n
	var idx: PackedInt32Array = arrays[Mesh.ARRAY_INDEX] if arrays[Mesh.ARRAY_INDEX] != null else PackedInt32Array()
	if idx.is_empty():
		idx.resize(n)
		for i in n:
			idx[i] = i
	# which vertices are cut
	var cutv := PackedByteArray()
	cutv.resize(n)
	var any_cut := false
	var vside: Array[String] = []
	vside.resize(n)
	for v in n:
		var s := _side_of_vertex(v, stride, bones, weights, side_of)
		vside[v] = s
		if s == "" or not joints.has(s):
			continue
		var j: Array = joints[s]
		var sh: Vector3 = j[0]
		var el: Vector3 = j[1]
		var wr_j: Vector3 = j[2]
		var p := verts[v]
		var fore := (wr_j - el).normalized()
		var upper := (el - sh).normalized()
		if (p - wr_j).dot(fore) < -cuff and (p - sh).dot(upper) > SHOULDER_KEEP:
			cutv[v] = 1
			any_cut = true
	if not any_cut:
		return []
	# positions welded (UV seams duplicate vertices)
	var pid := PackedInt32Array()
	pid.resize(n)
	var ids := {}
	for v in n:
		var q := Vector3i((verts[v] * 20000.0).round())
		if not ids.has(q):
			ids[q] = ids.size()
		pid[v] = ids[q]
	var np := ids.size()
	# the tight cuff: the kept sleeve near the wrist drawn in to the hand's skin (a function of the position and the
	# skin, so a seam's duplicated vertices move together)
	if not profile.is_empty():
		for v in n:
			var s := vside[v]
			if cutv[v] == 1 or s == "" or not profile.has(s) or not joints.has(s):
				continue
			var j: Array = joints[s]
			var fore := ((j[2] as Vector3) - (j[1] as Vector3)).normalized()
			var d := verts[v] - (j[2] as Vector3)
			var t := d.dot(fore)
			if t > TIGHT_END + TIGHT_FADE or t < -cuff - 0.01:   # (the shoulder's kept skin is far up the arm)
				continue
			var r := d - fore * t
			var rl := r.length()
			var target: float = (profile[s] as PackedFloat32Array)[_bin_of(r, _across(fore))] + TIGHT_GAP
			if rl <= target or rl < 1e-5:
				continue
			var keep := clampf((t - TIGHT_END) / TIGHT_FADE, 0.0, 1.0)   # 0: fully drawn in
			# the radius over the target compressed, not clamped: the sleeve's layers (lining, shirt cuff) keep their order
			var tight := target + (rl - target) * TIGHT_LAYER_K
			verts[v] = (j[2] as Vector3) + fore * t + r / rl * lerpf(tight, rl, keep)
		arrays[Mesh.ARRAY_VERTEX] = verts
	var kept := PackedInt32Array()
	var removed_edges := {}     # edge key -> third vertex position of the removed triangle
	var kept_count := {}
	var tris := idx.size() / 3
	var keep_tri := PackedByteArray()
	keep_tri.resize(tris)
	for t in tris:
		var a := idx[t * 3]
		var b := idx[t * 3 + 1]
		var c := idx[t * 3 + 2]
		var tv := [a, b, c]
		if cutv[a] == 1 or cutv[b] == 1 or cutv[c] == 1:
			for e in 3:
				var u: int = tv[e]
				var w: int = tv[(e + 1) % 3]
				removed_edges[_ekey(pid[u], pid[w], np)] = verts[tv[(e + 2) % 3]]
		else:
			keep_tri[t] = 1
			kept.append_array(PackedInt32Array([a, b, c]))
			for e in 3:
				var k := _ekey(pid[tv[e]], pid[tv[(e + 1) % 3]], np)
				kept_count[k] = int(kept_count.get(k, 0)) + 1
	# the rims: kept triangles' edges shared only with removed ones (directed as in the kept triangle)
	var rim: Array = []   # [a, b, outward]
	for t in tris:
		if keep_tri[t] == 0:
			continue
		for e in 3:
			var a := idx[t * 3 + e]
			var b := idx[t * 3 + (e + 1) % 3]
			var k := _ekey(pid[a], pid[b], np)
			if removed_edges.has(k) and int(kept_count.get(k, 0)) == 1:
				var mid := (verts[a] + verts[b]) * 0.5
				rim.append([a, b, (removed_edges[k] as Vector3) - mid])
	# rim loops: connected components of the rim edges (by welded position)
	var parent := {}
	for r in rim:
		_union(parent, pid[r[0]], pid[r[1]])
	var comps := {}   # root -> {"sum": Vector3, "n": int, "out": Vector3, "pts": {}, "first": vertex}
	for r in rim:
		var root := _find(parent, pid[r[0]])
		if not comps.has(root):
			comps[root] = {"sum": Vector3.ZERO, "n": 0, "out": Vector3.ZERO, "pts": {}, "first": r[0], "w": {}, "vs": []}
		var cc: Dictionary = comps[root]
		cc["out"] = (cc["out"] as Vector3) + (r[2] as Vector3)
		for v in [r[0], r[1]]:
			if not (cc["pts"] as Dictionary).has(pid[v]):
				(cc["pts"] as Dictionary)[pid[v]] = true
				cc["sum"] = (cc["sum"] as Vector3) + verts[v]
				cc["n"] = int(cc["n"]) + 1
				(cc["vs"] as Array).append(v)
				var wd: Dictionary = cc["w"]
				for k in stride:
					var w: float = weights[v * stride + k]
					if w > 0.0:
						var bi: int = bones[v * stride + k]
						wd[bi] = float(wd.get(bi, 0.0)) + w
	for root in comps:
		var cc: Dictionary = comps[root]
		var c: Vector3 = (cc["sum"] as Vector3) / float(maxi(int(cc["n"]), 1))
		var rr := 0.0
		for v in cc["vs"]:
			rr += verts[v].distance_to(c)
		rr /= float(maxi((cc["vs"] as Array).size(), 1))
		cc["rr"] = rr
		if measure:
			rims.append([c, rr])
		else:
			cc["inner"] = false
			for o in rims:
				if (o[0] as Vector3).distance_to(c) < 0.025 and float(o[1]) > rr + 0.0003:
					cc["inner"] = true
					break
	if measure:
		return []
	# the cap's texel: the rim vertex whose UV is nearest the rim's mean UV (the medoid: a rim vertex on the far side
	# of an atlas seam, or at the sleeve island's edge, gave the cap a skin / lining texel)
	var src_uv = arrays[Mesh.ARRAY_TEX_UV]
	if src_uv != null:
		for root in comps:
			var cc: Dictionary = comps[root]
			var vs: Array = cc["vs"]
			var mean := Vector2.ZERO
			for v in vs:
				mean += (src_uv as PackedVector2Array)[v]
			mean /= float(maxi(vs.size(), 1))
			var best := int(cc["first"])
			var bd := INF
			for v in vs:
				var dd := ((src_uv as PackedVector2Array)[v] - mean).length_squared()
				if dd < bd:
					bd = dd
					best = v
			cc["first"] = best
	# new arrays: the source's plus the caps' vertices
	var out: Array = []
	out.resize(Mesh.ARRAY_MAX)
	for i in Mesh.ARRAY_MAX:
		out[i] = arrays[i]
	var add_src := PackedInt32Array()     # source vertex each new vertex copies
	var add_pos := PackedVector3Array()
	var add_nrm := PackedVector3Array()
	var add_w: Array = []                 # per new vertex: null (copy) or [bones, weights] for a centre
	var center_of := {}
	var src_n = arrays[Mesh.ARRAY_NORMAL]
	for root in comps:
		var cc: Dictionary = comps[root]
		var o: Vector3 = (cc["out"] as Vector3).normalized()
		center_of[root] = n + add_src.size()
		add_src.append(int(cc["first"]))
		# a low dome, not a flat disc: the closed cuff reads as the sleeve's rounded end
		add_pos.append((cc["sum"] as Vector3) / float(maxi(int(cc["n"]), 1)) + o * (0.0 if bool(cc["inner"]) else CAP_DOME))
		add_nrm.append(o)
		# the centre's skin: the rim's weights summed, the largest `stride` kept
		var wd: Dictionary = cc["w"]
		var pairs: Array = []
		for bi in wd:
			pairs.append([float(wd[bi]), int(bi)])
		pairs.sort_custom(func(x: Array, y: Array) -> bool: return x[0] > y[0])
		var bb := PackedInt32Array()
		var ww := PackedFloat32Array()
		var tot := 0.0
		for i in stride:
			if i < pairs.size():
				bb.append(pairs[i][1])
				ww.append(pairs[i][0])
				tot += pairs[i][0]
			else:
				bb.append(0)
				ww.append(0.0)
		for i in stride:
			ww[i] = ww[i] / maxf(tot, 1e-6)
		add_w.append([bb, ww])
	for r in rim:
		var root := _find(parent, pid[r[0]])
		var o: Vector3 = (comps[root]["out"] as Vector3).normalized()
		var na := n + add_src.size()
		add_src.append(r[0])
		add_pos.append(verts[r[0]])
		add_nrm.append(_cap_rim_normal(src_n, r[0], o))
		add_w.append(null)
		var nb := n + add_src.size()
		add_src.append(r[1])
		add_pos.append(verts[r[1]])
		add_nrm.append(_cap_rim_normal(src_n, r[1], o))
		add_w.append(null)
		# the kept triangle runs a -> b: the cap runs b -> a (the same facing as the surface it closes)
		kept.append_array(PackedInt32Array([nb, na, int(center_of[root])]))
	# every vertex attribute of the caps copies its source vertex, then position / normal / skin / UV
	var uv_of := {}
	for i in Mesh.ARRAY_MAX:
		if i == Mesh.ARRAY_INDEX or out[i] == null:
			continue
		var arr = out[i]
		var per: int = (arr as Variant).size() / n
		if per <= 0:
			continue
		arr = arr.duplicate()
		for a in add_src.size():
			var sv := add_src[a]
			for k in per:
				arr.append(arr[sv * per + k])
		out[i] = arr
	var V: PackedVector3Array = out[Mesh.ARRAY_VERTEX]
	var N = out[Mesh.ARRAY_NORMAL]
	for a in add_src.size():
		V[n + a] = add_pos[a]
		if N != null:
			N[n + a] = add_nrm[a]
		if add_w[a] != null:
			var bw: Array = add_w[a]
			for k in stride:
				out[Mesh.ARRAY_BONES][(n + a) * stride + k] = (bw[0] as PackedInt32Array)[k]
				out[Mesh.ARRAY_WEIGHTS][(n + a) * stride + k] = (bw[1] as PackedFloat32Array)[k]
	out[Mesh.ARRAY_VERTEX] = V
	if N != null:
		out[Mesh.ARRAY_NORMAL] = N
	# one texel of the cuff over each whole cap (the rim's own UVs can straddle the atlas's seams); its vertex colours
	# (the ambient occlusion in red) the rim's own: the cap is the sleeve's material, not a dark inside (gameplay fixes
	# 10-25; before, red x 0.75)
	var UV = out[Mesh.ARRAY_TEX_UV]
	for a in add_src.size():
		var root := _find(parent, pid[add_src[a]])
		var first: int = comps[root]["first"]
		if UV != null:
			UV[n + a] = (arrays[Mesh.ARRAY_TEX_UV] as PackedVector2Array)[first]
	if UV != null:
		out[Mesh.ARRAY_TEX_UV] = UV
	out[Mesh.ARRAY_INDEX] = kept
	return out

## A cap's rim vertex normal: the sleeve's own there, tipped towards the cap's facing (the edge reads rounded).
static func _cap_rim_normal(src_n: Variant, v: int, o: Vector3) -> Vector3:
	if src_n == null:
		return o
	var nv: Vector3 = (src_n as PackedVector3Array)[v]
	var m := (nv + o).normalized()
	return m if m.length_squared() > 0.5 else o

static func _ekey(a: int, b: int, np: int) -> int:
	return mini(a, b) * np + maxi(a, b)

static func _find(parent: Dictionary, x: int) -> int:
	var r := x
	while parent.has(r) and int(parent[r]) != r:
		r = int(parent[r])
	# path compression
	var y := x
	while parent.has(y) and int(parent[y]) != r:
		var nx := int(parent[y])
		parent[y] = r
		y = nx
	return r

static func _union(parent: Dictionary, a: int, b: int) -> void:
	if not parent.has(a):
		parent[a] = a
	if not parent.has(b):
		parent[b] = b
	var ra := _find(parent, a)
	var rb := _find(parent, b)
	if ra != rb:
		parent[ra] = rb
