class_name VrWheelGrip
extends RefCounted
## Hands on the wheel (user request 2026-10-21: "make it work like GTA V's first-person driving"): while the player's
## first-person body (VrBody) sits as a vehicle's driver, its hands hold the vehicle's controls and turn with them,
## as the game's driver does; the arm IK (VrBodyIK) reaches for them instead of the controllers (VrBody.wheel_hold).
##
## * **Steering wheel** (cars, trucks, boats with a wheel: a `steeringwheel` bone, no grip bones): the hands follow
##   the seat dictionary's first-person steering clip, `pov_steer` (veh@std@ds@base and the other driver seat sets;
##   a 100-frame clip whose phase is the steering: 0 full left, 0.5 centre, 1 full right; both hands stay on the rim
##   and turn with it, the game's clip has no hand-over-hand). The clip is sampled once (ClipPose, SAMPLES phases) on
##   the body's own skeleton: the palm points (PH_x_Hand) trace the clip's wheel, fitted as a circle (plane from the
##   hands' turn, centre and radius by least squares); each sample keeps both palms' angle on that circle and their
##   hand frames relative to it, and the angle the wheel has turned (the palms' mean turn from the centre phase).
##   Each frame the wheel bone's actual turn (GtaVehicleModel.set_steering_wheel) picks the phase whose turn matches
##   it; past the clip's range (a vehicle whose maxSteeringWheelAngle exceeds it) the hands turn on with the wheel
##   rigidly. The palm lands on the vehicle's own rim (GtaVehicleModel.steering_rim: its centreline radius) at its
##   angle, the hand at the clip's frame about it, the fingers at the clip's.
## * **Grips** (bikes, quads, the jet ski, the aircraft's sticks / yokes: `hbgrip_l` / `hbgrip_r` bones, children of
##   the handlebars or the steering column, so they turn with them): the palm on its grip bone, the hand frame and
##   the fingers of the seat's sitting clip (its hands are on the grips: bagger 8 cm, maverick 8 cm, cuban800 4 cm
##   from them), turned with the grip bone's parent.
## * Neither bone (a few aircraft, the APC): the hands stay on the controllers.
##
## Released (the hand back to its controller over VrBodyIK.WHEEL_SWITCH_TIME): both hands while the pause menu
## (FrontendState) or the radio wheel is open; the phone hand (left) while the phone is up; a hand holding a weapon
## (VrBody.hand_override) keeps the weapon. Getting out: the exit clip has the arms (VrBody.pose_vehicle_clip).
## INFERRED: the phase mapping's direction (measured: phase 1 turns the palms clockwise as the driver sees it) and
## that the game's IK puts the palm (PH bone) on the hbgrip bones.

const ClipPose := preload("res://scripts/chars/clip_pose.gd")
const STEER_DICT := "veh@std@ds@base"
const STEER_CLIP := "pov_steer"
const SAMPLES := 41
const SIDES := ["L", "R"]
## The phone is in the left hand (GameUi); false: only that hand lets go of the wheel while it is up.
const PHONE_RELEASES_BOTH := false

var body: Node3D           ## VrBody
var model: GtaVehicleModel
var skel: Skeleton3D       ## the body's skeleton
var kind := ""             ## "wheel", "grips" or "" (nothing to hold)
var anim: Animation
var clip_name := ""
var rim_radius := 0.18     ## m: the vehicle's rim centreline (the clip's own when the mesh has none)
var clip_radius := 0.0     ## m: the clip's wheel (skeleton units)
var fit_error := 0.0       ## m: the palms' largest distance from the fitted circle
var turn_range := Vector2.ZERO   ## the clip's wheel turn at phase 0 / 1 (rad, + = clockwise)
var cost_us := 0           ## last update (diagnostics)
var released := {}         ## "L" / "R" -> true while let go (diagnostics)
var phase := 0.5           ## last phase used (diagnostics)

var _wb := -1
var _grip_b := {}          ## side -> vehicle bone (hbgrip_*)
var _ph_b := {}            ## side -> SKEL_x_Hand (the palm point is the hand's rest PH_x_Hand: the clips move the
                           ## PH bones to their props, not to the palm)
var _loc := {}             ## side -> PH_x_Hand in SKEL_x_Hand's frame (skeleton units)
var _fing := {}            ## side -> [[bone, track], ...]
var _tab: Dictionary = {}  ## the steering table (shared per clip and skeleton): "t", "turn", side -> phis / quats
var _grip_ph := {}         ## grips: side -> the palm's frame in skeleton space (sitting clip)
var _grip_t := 0.0
var _main: Node = null
var _ui: Node = null
var _audio: Node = null

static var _tables := {}

var why := ""              ## why setup() found nothing to hold (the [vr_wheel] log line)

static var _reported := false
## Once at start: whether the clips the hands need are in the build (the device log's [vr_wheel] line).
static func startup_report() -> void:
	if _reported:
		return
	_reported = true
	var steer := ClipDicts.has_clip(STEER_DICT, STEER_CLIP)
	var sit := ClipDicts.has_clip(STEER_DICT, "sit")
	var bike := ClipDicts.has_clip("veh@bike@sport@front@base", "sit")
	print("[vr_wheel] startup: hands on the wheel %s (%s/%s %s, sit %s; bike grips veh@bike@sport@front@base/sit %s)" % [
		"active" if steer else "OFF", STEER_DICT, STEER_CLIP, "found" if steer else "MISSING",
		"found" if sit else "MISSING", "found" if bike else "MISSING"])

func setup(b: Node3D, m: GtaVehicleModel, seat_dict: String) -> bool:
	body = b
	model = m
	var av: PedAvatar = b.get("avatar")
	if av == null or av.skeleton == null or m == null or m.skeleton == null:
		why = "no body or vehicle skeleton"
		return false
	skel = av.skeleton
	for s in SIDES:
		var hb := skel.find_bone("SKEL_%s_Hand" % s)
		var pb := skel.find_bone("PH_%s_Hand" % s)
		if hb < 0 or pb < 0:
			why = "the body has no SKEL/PH_%s_Hand" % s
			return false
		_ph_b[s] = hb
		_loc[s] = skel.get_bone_global_rest(hb).affine_inverse() * skel.get_bone_global_rest(pb)
	var gl := m.bone_index("hbgrip_l")
	var gr := m.bone_index("hbgrip_r")
	_wb = m.bone_index("steeringwheel")
	if gl >= 0 and gr >= 0:
		kind = "grips"
		_grip_b = {"L": gl, "R": gr}
		for c in ["sit", "still", "sit_idle"]:
			anim = ClipDicts.animation(seat_dict, c) if seat_dict != "" else null
			if anim != null:
				clip_name = "%s/%s" % [seat_dict, c]
				break
		if anim == null:
			kind = ""
			why = "grips, but no sit / still / sit_idle clip in %s (gamedata/anims not in the packs?)" % seat_dict
			return false
		var cp := ClipPose.new(anim, skel)
		for s in SIDES:
			var g: Transform3D = cp.global(int(_ph_b[s]), 0.0) * (_loc[s] as Transform3D)
			_grip_ph[s] = g.basis.orthonormalized()
		_fingers_of(anim)
		return true
	if _wb < 0:
		kind = ""
		why = "no steeringwheel / hbgrip bones"
		return false
	kind = "wheel"
	var dn := seat_dict if ClipDicts.has_clip(seat_dict, STEER_CLIP) else STEER_DICT
	anim = ClipDicts.animation(dn, STEER_CLIP)
	if anim == null:
		kind = ""
		why = "no %s/%s clip (gamedata/anims not in the packs?)" % [dn, STEER_CLIP]
		return false
	clip_name = "%s/%s" % [dn, STEER_CLIP]
	var key := "%s|%s|%d" % [clip_name, b.get("avatar").ped_name, skel.get_bone_count()]
	if not _tables.has(key):
		_tables[key] = _build_table(anim)
	_tab = _tables[key]
	clip_radius = float(_tab["radius"])
	fit_error = float(_tab["fit_error"])
	var turns: PackedFloat32Array = _tab["turn"]
	turn_range = Vector2(turns[0], turns[turns.size() - 1])
	var rim := m.steering_rim()
	rim_radius = float(rim.get("radius", clip_radius))
	_fingers_of(anim)
	return true

func _fingers_of(a: Animation) -> void:
	for s in SIDES:
		var arr: Array = []
		for d in 5:
			for j in 3:
				var bn := "SKEL_%s_Finger%d%d" % [s, d, j]
				var bi := skel.find_bone(bn)
				var tr := a.find_track(NodePath("Skeleton3D:" + bn), Animation.TYPE_ROTATION_3D)
				if bi >= 0 and tr >= 0:
					arr.append([bi, tr])
		_fing[s] = arr

## The steering table of a pov_steer clip on this skeleton (see the class notes).
func _build_table(a: Animation) -> Dictionary:
	var cp := ClipPose.new(a, skel)
	var head := skel.find_bone("SKEL_Head")
	var ts := PackedFloat32Array()
	var ph := {"L": [], "R": []}
	var pts := PackedVector3Array()
	for i in SAMPLES:
		var t := a.length * float(i) / float(SAMPLES - 1)
		ts.append(t)
		for s in SIDES:
			var g: Transform3D = cp.global(int(_ph_b[s]), t) * (_loc[s] as Transform3D)
			ph[s].append(g)
			pts.append(g.origin)
	# the wheel's axis: the palms' turn from phase 0 to 1 (a rotation about the column)
	var axis := Vector3.ZERO
	for s in SIDES:
		var q := ((ph[s][SAMPLES - 1] as Transform3D).basis.orthonormalized() * (ph[s][0] as Transform3D).basis.orthonormalized().inverse()).get_rotation_quaternion()
		axis += q.get_axis().normalized() * q.get_angle()
	var n := axis.normalized()
	var centroid := Vector3.ZERO
	for p in pts:
		centroid += p
	centroid /= float(pts.size())
	# z towards the driver (the head side of the wheel), y the skeleton's up across it, x the driver's right
	var hp := cp.global(head, ts[SAMPLES / 2]).origin
	if n.dot(hp - centroid) < 0.0:
		n = -n
	var y := Vector3.UP - n * Vector3.UP.dot(n)
	y = y.normalized()
	var x := y.cross(n).normalized()
	# circle in the plane (Kasa: x^2 + y^2 + D x + E y + F = 0, least squares)
	var sxx := 0.0; var sxy := 0.0; var syy := 0.0; var sx := 0.0; var sy := 0.0
	var sxz := 0.0; var syz := 0.0; var sz := 0.0
	var m := float(pts.size())
	for p in pts:
		var d := p - centroid
		var u := d.dot(x)
		var v := d.dot(y)
		var z := u * u + v * v
		sxx += u * u; sxy += u * v; syy += v * v; sx += u; sy += v
		sxz += u * z; syz += v * z; sz += z
	# [sxx sxy sx; sxy syy sy; sx sy m] [D E F]^T = -[sxz syz sz]^T
	var A := Basis(Vector3(sxx, sxy, sx), Vector3(sxy, syy, sy), Vector3(sx, sy, m))   # columns (symmetric)
	var sol := A.inverse() * Vector3(-sxz, -syz, -sz)
	var cu := -sol.x * 0.5
	var cv := -sol.y * 0.5
	var r := sqrt(maxf(cu * cu + cv * cv - sol.z, 1e-6))
	var c := centroid + x * cu + y * cv
	var wc := Transform3D(Basis(x, y, n), c)
	var wci := wc.affine_inverse()
	var err := 0.0
	var out := {"t": ts, "radius": r}
	var turn := PackedFloat32Array()
	turn.resize(SAMPLES)
	for s in SIDES:
		var phis := PackedFloat32Array()
		var quats: Array = []
		var prev := 0.0
		for i in SAMPLES:
			var l: Transform3D = wci * (ph[s][i] as Transform3D)
			var phi := atan2(l.origin.x, l.origin.y)   # clockwise from 12 o'clock as the driver sees it
			if i > 0:
				phi = prev + wrapf(phi - prev, -PI, PI)
			prev = phi
			phis.append(phi)
			quats.append(l.basis.orthonormalized().get_rotation_quaternion())
			err = maxf(err, absf(Vector2(l.origin.x, l.origin.y).length() - r))
		out[s] = {"phi": phis, "q": quats}
	var mid := SAMPLES / 2
	for i in SAMPLES:
		var tl := 0.0
		for s in SIDES:
			tl += (out[s]["phi"] as PackedFloat32Array)[i] - (out[s]["phi"] as PackedFloat32Array)[mid]
		turn[i] = tl / float(SIDES.size())
	out["turn"] = turn
	out["fit_error"] = err
	print("[vr_wheel] %s: clip wheel r %.3f m (fit %.3f m), turn %.0f .. %.0f deg" % [a.resource_name, r, err,
		rad_to_deg(turn[0]), rad_to_deg(turn[SAMPLES - 1])])
	return out

## The steering wheel's turn now (rad, + = clockwise as the driver sees it): its bone's pose about its column.
func wheel_angle() -> float:
	if _wb < 0:
		return 0.0
	var rest := model.skeleton.get_bone_rest(_wb).basis.get_rotation_quaternion()
	var q := rest.inverse() * model.skeleton.get_bone_pose_rotation(_wb)
	var ang := q.get_angle()
	if ang < 1e-5:
		return 0.0
	ang = wrapf(ang, -PI, PI) if ang <= PI else ang - TAU
	return ang * signf(q.get_axis().dot(Vector3.FORWARD))

## Fills `hold` ("L" / "R" -> {"ph", "loc", "fingers"}) for this frame; released hands are left out.
func update(hold: Dictionary) -> void:
	var t0 := Time.get_ticks_usec()
	hold.clear()
	if kind == "" or not is_instance_valid(model) or not model.is_inside_tree():
		return
	_release_state()
	if kind == "grips":
		_update_grips(hold)
	else:
		_update_wheel(hold)
	cost_us = Time.get_ticks_usec() - t0

func _update_grips(hold: Dictionary) -> void:
	var vs := model.skeleton
	var vxf := vs.global_transform
	var sb := skel.global_basis.orthonormalized()
	for s in SIDES:
		if released.get(s, false):
			continue
		var gb: int = _grip_b[s]
		var pose := vs.get_bone_global_pose(gb)
		var rest := vs.get_bone_global_rest(gb)
		var turn := pose.basis.orthonormalized() * rest.basis.orthonormalized().inverse()   # the bars' / stick's turn
		var basis := vxf.basis.orthonormalized() * turn * vxf.basis.orthonormalized().inverse() * sb * (_grip_ph[s] as Basis)
		hold[s] = {"ph": Transform3D(basis, vxf * pose.origin), "loc": _loc[s], "fingers": _fingers_at(s, _grip_t)}

func _update_wheel(hold: Dictionary) -> void:
	var a := wheel_angle()
	var turns: PackedFloat32Array = _tab["turn"]
	var ts: PackedFloat32Array = _tab["t"]
	var n := turns.size()
	# the sample interval whose turn holds `a` (the table's turn rises with the phase); past the ends: the end, and
	# the rest of the turn applied rigidly
	var i := 0
	var f := 0.0
	var extra := 0.0
	if a <= turns[0]:
		extra = a - turns[0]
	elif a >= turns[n - 1]:
		i = n - 2
		f = 1.0
		extra = a - turns[n - 1]
	else:
		var lo := 0
		var hi := n - 1
		while hi - lo > 1:
			var mid := (lo + hi) / 2
			if turns[mid] <= a:
				lo = mid
			else:
				hi = mid
		i = lo
		f = (a - turns[lo]) / maxf(turns[hi] - turns[lo], 1e-6)
	var t := lerpf(ts[i], ts[i + 1], f)
	phase = t / maxf(anim.length, 1e-6)
	var wxf := model.skeleton.global_transform * model.skeleton.get_bone_global_rest(_wb)
	var z := wxf.basis.z.normalized()                          # the column, towards the driver
	var up := model.global_basis.y.normalized()
	var y := (up - z * up.dot(z)).normalized()
	var x := y.cross(z).normalized()
	var wb := Basis(x, y, z)
	var spin := Basis(z, -extra)   # clockwise as the driver sees it
	for s in SIDES:
		if released.get(s, false):
			continue
		var d: Dictionary = _tab[s]
		var phis: PackedFloat32Array = d["phi"]
		var qs: Array = d["q"]
		var phi := lerpf(phis[i], phis[i + 1], f) + extra
		var q: Quaternion = (qs[i] as Quaternion).slerp(qs[i + 1], f)
		var pos := wxf.origin + x * (rim_radius * sin(phi)) + y * (rim_radius * cos(phi))
		hold[s] = {"ph": Transform3D(spin * wb * Basis(q), pos), "loc": _loc[s], "fingers": _fingers_at(s, t)}

func _fingers_at(s: String, t: float) -> Dictionary:
	var out := {}
	for e in _fing[s]:
		out[int(e[0])] = anim.rotation_track_interpolate(int(e[1]), t)
	return out

## Which hands let go this frame (see the class notes).
func _release_state() -> void:
	released = {}
	if FrontendState.gameplay_input_blocked():
		released = {"L": true, "R": true}
		return
	if _main == null or not is_instance_valid(_main):
		var p := body.get_parent()
		_main = p.get_parent() if p != null else null
		_ui = _main.get_node_or_null("GameUi") if _main != null else null
		_audio = _main.get_node_or_null("Audio") if _main != null else null
	if _audio != null and is_instance_valid(_audio):
		var w = _audio.get("wheel")
		if w != null and bool(w.get("shown")):
			released = {"L": true, "R": true}
			return
	if _ui != null and is_instance_valid(_ui) and bool(_ui.get("phone_up")):
		released["L"] = true
		if PHONE_RELEASES_BOTH:
			released["R"] = true

## The palm's distance (m) from the rim's centreline circle for a world point (tests).
func rim_distance(p: Vector3) -> float:
	var wxf := model.skeleton.global_transform * model.skeleton.get_bone_global_rest(_wb)
	var z := wxf.basis.z.normalized()
	var d := p - wxf.origin
	var ax := d.dot(z)
	var radial := (d - z * ax).length()
	return Vector2(radial - rim_radius, ax).length()
