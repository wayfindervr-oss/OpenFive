extends Node
## Perf round 72 on High (FORMATS "Perf round 72 on High (10-28)"): the map units whose sun shadow cannot fall in
## the view do not cast.
## Godot culls a split's casters by the split's bounding sphere (stable PSSM). The far split (40-250 m) of a ~100 deg
## view has a sphere of ~330 m around a point ~200 m ahead, so it takes in units ~130 m behind the camera and far
## beside the view, whose shadows land where nothing is drawn. Each shown streamer unit that casts gets a capsule:
## its bounds' sphere swept away from the sun by the length its shadow can reach (bounds height + SWEEP_DROP_M over
## the sun's sine, at most SWEEP_MAX_M). A unit casts while that capsule is within the shadow range and inside a cone
## of CONE_DEG around the view direction (the eye's diagonal half angle ~59 deg plus the head turn over one sweep of
## the slices); else its instance (and its pieces) are set not to cast. Nothing that can shade a visible pixel stops
## casting, so the image is the same (measured: FORMATS). The units are visited SLICES at a time per frame.
## QC_TUNE keys (quest_environment): SHADOW_CULL (false: off), SHADOW_CULL_CONE_DEG, SHADOW_CULL_SLICES.

const SWEEP_DROP_M := 30.0
const SWEEP_MAX_M := 400.0
const MIN_SIN := 0.08

var streamer: Node
var sun: DirectionalLight3D
var range_m := 150.0   ## (quest_world sets it to FAR_SHADOW_M)
var cone_deg := 80.0
var slices := 6
## units now set not to cast (unit index -> true) and their count (perf HUD / probe)
var _off := {}
var culled := 0
var _frame := 0
var _shown_seen: Dictionary = {}
var _casters := PackedInt32Array()

static func capsule_visible(lo: Vector3, hi: Vector3, away: Vector3, sin_elev: float, cam: Vector3, fwd: Vector3,
		cos_cone: float, cone_rad: float, range_m: float) -> bool:
	var c := (lo + hi) * 0.5
	var r := (hi - lo).length() * 0.5
	var reach := minf((hi.y - lo.y + SWEEP_DROP_M) / maxf(sin_elev, MIN_SIN), SWEEP_MAX_M)
	# the whole capsule's sphere first: past the range, or wholly outside the cone, or its centre inside it
	var mc := c + away * (reach * 0.5)
	var mr := r + reach * 0.5
	var md := mc - cam
	var mdist := md.length()
	if mdist > mr:
		if mdist - mr > range_m:
			return false
		var mcos := md.dot(fwd) / mdist
		if mcos < cos_cone and acos(clampf(mcos, -1.0, 1.0)) - asin(clampf(mr / mdist, 0.0, 1.0)) > cone_rad:
			return false
	var cd := c - cam
	var cdist := cd.length()
	if cdist <= r or (cd.dot(fwd) >= cos_cone * cdist and cdist - r <= range_m):
		return true
	# the capsule c .. c + away * reach, radius r, as up to 8 spheres along it
	var n := clampi(ceili(reach / maxf(r, 1.0)), 1, 8)
	var step := reach / float(n)
	var rs := r + step * 0.5
	for i in n + 1:
		var p := c + away * (step * float(i))
		var d := p - cam
		var dist := d.length()
		if dist <= rs:
			return true
		if dist - rs > range_m:
			continue
		var cosa := d.dot(fwd) / dist
		if cosa >= cos_cone:
			return true
		# the sphere's angular radius widens the cone
		var ang := acos(clampf(cosa, -1.0, 1.0)) - asin(clampf(rs / dist, 0.0, 1.0))
		if ang <= cone_rad:
			return true
	return false

func _process(_delta: float) -> void:
	if streamer == null or sun == null or not sun.visible or not sun.shadow_enabled:
		return
	var cam3 := get_viewport().get_camera_3d()
	if cam3 == null:
		return
	_frame += 1
	var t0 := Time.get_ticks_usec()
	var cam := cam3.global_position
	var fwd := -cam3.global_basis.z
	var to_sun := sun.global_basis.z.normalized()
	var away := -to_sun
	var sin_elev := to_sun.y
	var cone_rad := deg_to_rad(cone_deg)
	var cos_cone := cos(cone_rad)
	var shown: Dictionary = streamer.get("_shown")
	var st: Dictionary = streamer.get("_st")
	var aabb: PackedFloat32Array = streamer.get("u_aabb")
	# the shown casters, listed again when the streamer's display changes (a new dictionary each update)
	if not is_same(shown, _shown_seen):
		_shown_seen = shown
		_casters.clear()
		var ushadow: PackedByteArray = streamer.get("u_shadow")
		for u in shown:
			if ushadow[u] != 0:
				_casters.append(u)
	var nsl := maxi(slices, 1)
	var k := _frame % nsl
	# (the streamer's near-cast option: shown units whose shadow a coarser variant casts are left as it set them)
	var nc_off: Dictionary = streamer.get("_nc_off") if "_nc_off" in streamer else {}
	for j in range(k, _casters.size(), nsl):
		var u: int = _casters[j]
		if nc_off.has(u):
			continue
		var b: int = u * 6
		if is_nan(aabb[b]):
			continue
		var vis := sin_elev <= 0.0 or capsule_visible(Vector3(aabb[b], aabb[b + 1], aabb[b + 2]), Vector3(aabb[b + 3], aabb[b + 4], aabb[b + 5]),
			away, sin_elev, cam, fwd, cos_cone, cone_rad, range_m)
		var mi: MeshInstance3D = st[u]["node"] if st.has(u) else null
		if mi == null:
			continue
		var is_off: bool = _off.get(u) == mi   # (a unit loaded again is a new instance, casting)
		if vis == is_off:
			_set_cast(mi, vis)
			if vis:
				_off.erase(u)
			else:
				_off[u] = mi
	# units that left the view keep their flag until shown again; drop those no longer loaded
	if _frame % 120 == 0:
		for u in _off.keys():
			if not st.has(u) or st[u]["node"] != _off[u]:
				_off.erase(u)
	culled = _off.size()
	FrameProbe.add("shadow_cull", Time.get_ticks_usec() - t0)

static func _set_cast(mi: MeshInstance3D, on: bool) -> void:
	var s := GeometryInstance3D.SHADOW_CASTING_SETTING_ON if on else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.cast_shadow = s
	for c in mi.get_children():
		if c is MeshInstance3D:
			(c as MeshInstance3D).cast_shadow = s

## every culled unit casts again (the switch turned off)
func restore() -> void:
	var st: Dictionary = streamer.get("_st")
	for u in _off:
		if st.has(u) and st[u]["node"] == _off[u]:
			_set_cast(st[u]["node"], true)
	_off.clear()
	culled = 0
