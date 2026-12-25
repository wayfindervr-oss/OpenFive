extends Node
## The cases of test_shot_react.gd and the scene of capture/shot_react_visual.gd. Written before the reactions were
## changed and kept fixed: every number is read from the pose the player sees (the skeleton after its modifiers), not
## from the code's own state, so the clips of the old way and the ragdolls of the new one are measured alike.
##
## matrix  part (head, chest, gut, arm, leg) x weapon (pistol, rifle, shotgun) x moving (stand, walk, run, fight) x
##         live / dead, shot from the front at 6 m; and chest / pistol from the back and both sides
## burst   8 rifle rounds at the carbine's rate into a living chest: every one shows
## script  a mission ped (qc_on_kill): the script's hook runs once, nobody else takes or frees the body
## far     over 25 m from the camera: the game's clips, no ragdoll
## full    six peds shot in one frame: at most RagdollPool.MAX_LIVE simulate, the others still react
## idle    nobody shot: no cost
##
## Per case (units in the names):
##   snap_cm     the struck part's travel along the shot in 0.1 s, less what the ped's own movement gives
##   travel_m    the pelvis' travel along the shot until it stands again / lies
##   steps       feet lifted and put down while upright; skate_cm: a planted foot's sliding, the worse foot
##   up_s        upright (pelvis over 0.6 m) after the hit; back_s: its own behaviour has it again
##   hand_cm     the nearest a hand comes to the wound 0.2 .. 2.0 s after the hit
##   knee_deg    how much more the struck leg's knee bends; drop_cm: how far the pelvis dips
##   down_s      dead: until the pelvis is under 0.40 m; fall: cos between the body's fall and the shot
##   pop_cm      the worst jump of any bone at a hand-over (clip / ragdoll / get-up / frozen), its speed taken off
##   over_deg    the worst knee / elbow angle past its joint limit held for over 3 frames
##   rest_v      the fastest bone in the last 0.2 s before it lies still (m/s); sink_cm: the deepest bone under the floor
##   us          the ragdoll's build and its mean step
##
## 12-24, round 2: the game itself was measured (shot_react_real.gd). Group `real`: the cases it was measured in, four
## seeded repeats each, our mean within the game's limits. The first limits the game does not keep itself (a hand within
## 20 cm of the wound, a step at least, 25 cm of skating, 45 cm of snap, 0.45 s to the floor) are the game's now; what is
## not a matter of taste (joints, floor, jumps, at rest) stands as it was.

## QC_SR_PED: another model (the numbers below are the hipster's)
static var PED := OS.get_environment("QC_SR_PED") if OS.has_environment("QC_SR_PED") else "a_m_y_hipster_01"
const REAL := preload("res://scripts/tests/shot_react_real.gd")
const DT := 1.0 / 72.0
const DIST := 6.0
const WEAPONS := {"pistol": "WEAPON_PISTOL", "rifle": "WEAPON_CARBINERIFLE", "shotgun": "WEAPON_PUMPSHOTGUN"}
const PARTS := ["head", "chest", "gut", "arm", "leg"]
const MOVES := ["stand", "walk", "run", "fight"]
## part -> [the bones the shot is aimed between, the bone whose travel is the snap, the PedCombat parts that count]
const AIM := {
	"head": [["SKEL_Head", "SKEL_Head"], "SKEL_Head", ["HEAD", "NECK"]],
	"chest": [["SKEL_Spine3", "SKEL_Spine3"], "SKEL_Spine3", ["SPINE3", "SPINE2", "NECK"]],
	"gut": [["SKEL_Spine0", "SKEL_Spine1"], "SKEL_Spine1", ["SPINE0", "SPINE1", "SPINE2", "BUTTOCKS"]],
	"arm": [["SKEL_L_UpperArm", "SKEL_L_Forearm"], "SKEL_L_Forearm", ["UPPER_ARM_LEFT", "LOWER_ARM_LEFT", "CLAVICLE_LEFT"]],
	"leg": [["SKEL_R_Thigh", "SKEL_R_Calf"], "SKEL_R_Calf", ["THIGH_RIGHT", "SHIN_RIGHT"]],
}
const TRACK := ["SKEL_Pelvis", "SKEL_Spine1", "SKEL_Spine3", "SKEL_Neck_1", "SKEL_Head", "SKEL_L_UpperArm", "SKEL_L_Forearm",
	"SKEL_L_Hand", "SKEL_R_UpperArm", "SKEL_R_Forearm", "SKEL_R_Hand", "SKEL_L_Thigh", "SKEL_L_Calf", "SKEL_L_Foot",
	"SKEL_R_Thigh", "SKEL_R_Calf", "SKEL_R_Foot"]
const HINGES := {"SKEL_L_Calf": [-2.4435, 0.0], "SKEL_R_Calf": [-2.4435, 0.0], "SKEL_L_Forearm": [0.0, 2.618], "SKEL_R_Forearm": [0.0, 2.618]}

var fails := 0
var checks := 0
var only: PackedStringArray = PackedStringArray()
var visual := false
var cam: Camera3D
var pop: PedPopulation
var impacts: PedImpacts
var pc: PedCombat
var target: Node3D
var shooter: Node3D
var results: Dictionary = {}
var anim: Animator
var rng := RandomNumberGenerator.new()

func check(cond: bool, what: String) -> void:
	checks += 1
	if not cond:
		fails += 1
		print("FAIL: ", what)
	elif OS.get_environment("QC_SR_VERBOSE") == "1":
		print("ok   ", what)

func want(c: String) -> bool:
	return only.is_empty() or only.has(c)

func run() -> int:
	if OS.get_environment("QC_SR_ONLY") != "":
		only = OS.get_environment("QC_SR_ONLY").split(",")
	print("[shot_react] engine %s, QC_OLD_SHOT_REACT=%s" % [str(ProjectSettings.get_setting("physics/3d/physics_engine")), OS.get_environment("QC_OLD_SHOT_REACT")])
	if not await stage():
		return 0
	for c in ["idle", "matrix", "sides", "burst", "script", "far", "full", "real"]:
		if want(c):
			await call("_case_" + c)
	_table()
	print("[shot_react] %d checks, %d failed" % [checks, fails])
	return fails

# --- the stage ---------------------------------------------------------------------------------------------------

func stage() -> bool:
	rng.seed = 5
	seed(5)
	_floor(Vector3.ZERO, Vector3(4000, 1, 4000))
	cam = Camera3D.new()
	add_child(cam)
	cam.current = true
	shooter = Node3D.new()
	add_child(shooter)
	target = Node3D.new()
	add_child(target)
	await get_tree().physics_frame
	if not DirAccess.dir_exists_absolute("res://gamedata/population/peds/%s/0" % PED) or not PedRagdoll.available() \
			or not WeaponData.exists("WEAPON_PISTOL"):
		print("skip  shot reactions (peds / ragdolls / weapons not exported)")
		return false
	pop = PedPopulation.new()
	pop.name = "Peds"
	pop.data = PopData.new()
	pop.set_process(false)
	add_child(pop)
	impacts = PedImpacts.new()
	impacts.peds = pop
	impacts.camera = cam
	impacts.dodge_chance = 0.0
	add_child(impacts)
	pc = PedCombat.of(self)
	pc.rng.seed = 3
	await get_tree().process_frame
	pc.set_process(false)   # (its fighters are driven by Animator: there is no PlayerWeapons here)
	anim = Animator.new()
	anim.s = self
	add_child(anim)
	# the clips the reactions use, read before the first shot (the game warms them)
	CombatClips.warm()
	for i in 30:
		await get_tree().process_frame
	return true

func _floor(at: Vector3, size: Vector3) -> StaticBody3D:
	var b := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = size
	cs.shape = box
	b.add_child(cs)
	add_child(b)
	b.global_position = at + Vector3(0, -size.y * 0.5, 0)
	return b

## The population's step (its own update is off): the peds' clips, the walkers' and runners' movement, the fighters.
class Animator extends Node:
	var s: Node
	func _process(d: float) -> void:
		var pop: PedPopulation = s.pop
		for p in pop.peds.duplicate():
			if not is_instance_valid(p):
				continue
			var a := p as AmbientPed
			if s.pc.fighters.has(a) and not a.get_meta("qc_dead", false):
				var f: Dictionary = s.pc.fighters[a]
				if int(f["mode"]) <= PedCombat.Mode.GUN:
					s.pc._fight(a, f, s.target, null, d)
				elif int(f["mode"]) == PedCombat.Mode.WRITHE:
					s.pc._writhe(a, f, d)
			if a.state == PedImpacts.KNOCKED:
				continue
			var v := float(a.get_meta("t_move", 0.0))
			if v > 0.0 and a.clip.get_file() in ["walk", "run"]:
				a.global_position += -a.global_basis.z * v * d
			a.advance(d)

func ped(at: Vector3, yaw := 0.0, move := "stand") -> AmbientPed:
	var p := AmbientPed.new()
	pop.add_child(p)
	var fem := PED.contains("_f_")
	if not p.setup(PED, "peds/%s/0" % PED, fem, "move_f@generic" if fem else "move_m@generic"):
		p.queue_free()
		return null
	p.set_lod(0)
	p.global_position = at
	p.rotation.y = yaw
	p.state = AmbientPed.WAIT
	pop.peds.append(p)
	p.play("loco", "", "idle", 0.0)
	if move in ["walk", "run"]:
		p.state = AmbientPed.WANDER
		p.play("loco", "", move, 0.0)
		var sp := p.speed_of("loco:%s/%s" % [p.movement_dict, move])
		p.set_meta("t_move", sp if sp > 0.5 else (1.5 if move == "walk" else 4.5))
	elif move == "fight":
		pc.fighters[p] = {"mode": PedCombat.Mode.GUN, "weapon": "WEAPON_PISTOL", "t": 0.0, "gap": 99.0, "gun": null}
		p.set_meta("qc_fights", true)
	return p

func bone_w(p: AmbientPed, bone: String) -> Vector3:
	var i := p.skeleton.find_bone(bone)
	return p.skeleton.global_transform * p.skeleton.get_bone_global_pose(i).origin if i >= 0 else p.global_position

func rag(p: Node) -> PedRagdoll:
	return p.get_node_or_null("PedRagdoll") as PedRagdoll if is_instance_valid(p) else null

func ticks(n: int) -> void:
	for i in n:
		await get_tree().process_frame

## One pull of the trigger from `from` at `to`: every pellet of the weapon through CombatHits (the player's path).
func fire(weapon: String, from: Vector3, to: Vector3) -> Dictionary:
	shooter.global_position = from
	var info := WeaponData.get_info(weapon)
	var d := (to - from).normalized()
	var n := maxi(1, int(info.get("bullets_in_batch", 1)))
	var first := {}
	for i in n:
		var dir := d
		if n > 1 and i > 0:
			var side := d.cross(Vector3.UP).normalized()
			var up := side.cross(d)
			var a := rng.randf() * TAU
			var r := sqrt(rng.randf()) * float(info.get("batch_spread", 0.04))
			dir = (d + side * cos(a) * r + up * sin(a) * r).normalized()
		var res := CombatHits.shoot(shooter, from, dir, info)
		if i == 0:
			first = res
	return first

# --- the watch: the drawn pose, frame by frame -------------------------------------------------------------------

class Watch extends Node:
	var ped: AmbientPed
	var idx := PackedInt32Array()
	var hinge_idx: Array = []
	var cur := PackedVector3Array()
	var cur_h := PackedFloat32Array()
	var trace: Array = []      ## [PackedVector3Array, hinge angles, phase]
	var step_us: Array = []
	var sk: Skeleton3D
	var gone := false

	func start(p: AmbientPed) -> void:
		ped = p
		sk = p.skeleton
		process_priority = -1000   # (before anything else moves: the pose the last frame ended with)
		process_mode = Node.PROCESS_MODE_ALWAYS
		for b in TRACK:
			idx.append(sk.find_bone(b))
		for b in HINGES:
			var i := sk.find_bone(b)
			hinge_idx.append([i, sk.get_bone_parent(i), HINGES[b]])
		sk.skeleton_updated.connect(_grab)
		_grab()

	func _grab() -> void:
		if not is_instance_valid(ped) or not sk.is_inside_tree():
			return
		var g := sk.global_transform
		cur = PackedVector3Array()
		for i in idx:
			cur.append(g * sk.get_bone_global_pose(i).origin)
		cur_h = PackedFloat32Array()
		for h in hinge_idx:
			# the hinge's angle about the child's own Y (the bend axis), against the rest
			var q := (sk.get_bone_rest(h[0]).basis.inverse() * sk.get_bone_pose(h[0]).basis).get_rotation_quaternion()
			var a := 2.0 * atan2(q.y, q.w)
			cur_h.append(wrapf(a, -PI, PI))

	func phase() -> String:
		var r := ped.get_node_or_null("PedRagdoll") as PedRagdoll
		if r == null:
			return "clip"
		if r.sim == null:
			return "still" if r.dead else "clip"
		return "sim" if r.is_live() else "blend"

	func _process(_d: float) -> void:
		if not is_instance_valid(ped) or ped.is_queued_for_deletion():
			gone = true
			return
		trace.append([cur, cur_h, phase()])

	func at(k: int, bone: String) -> Vector3:
		return (trace[clampi(k, 0, trace.size() - 1)][0] as PackedVector3Array)[TRACK.find(bone)]

func watch(p: AmbientPed) -> Watch:
	var w := Watch.new()
	add_child(w)
	w.start(p)
	return w

# --- one case ----------------------------------------------------------------------------------------------------

var _lane := 0

func one(part: String, weapon: String, move: String, dead: bool, from_dir := Vector3(0, 0, -1), tag := "", rounds := 1) -> Dictionary:
	var name := "%s/%s/%s/%s%s" % [part, weapon, move, "dead" if dead else "live", tag]
	if OS.get_environment("QC_SR_CASE") != "" and not name.begins_with(OS.get_environment("QC_SR_CASE")):
		return {}
	_lane += 1
	var base := Vector3((_lane % 40) * 30.0 - 600.0, 0.0, (_lane / 40) * 60.0 - 300.0)
	seed(100 + _lane)
	rng.seed = 100 + _lane
	target.global_position = base + Vector3(0, 0, -11)
	var p := ped(base, 0.0, move)
	if p == null:
		check(false, name + ": ped loads")
		return {}
	cam.global_position = base + Vector3(5.0, 1.6, -2.0)
	cam.look_at(base + Vector3(0, 1, 0))
	await ticks(24 if move != "fight" else 40)
	p.set_meta("qc_health", 101.0 if dead else 100000.0)
	var w := watch(p)
	await ticks(6)
	var a: Array = AIM[part]
	var aim := (bone_w(p, a[0][0]) + bone_w(p, a[0][1])) * 0.5
	if part == "head":
		aim += Vector3(0, 0.07, 0)
	var from := Vector3(aim.x, aim.y, aim.z) + from_dir * DIST
	var dir := (aim - from).normalized()
	var v0 := -p.global_basis.z * float(p.get_meta("t_move", 0.0))
	var n0 := w.trace.size()
	var built0 := PedRagdoll.built_total
	var res := fire(WEAPONS[weapon], from, aim)
	p.remove_meta("t_move")
	var f0 := Engine.get_process_frames()
	var limit := 72 * 8
	var shot_at := [n0]
	var back := -1.0
	var calm := 0
	while Engine.get_process_frames() - f0 < limit:
		await get_tree().process_frame
		if w.gone:
			break
		if shot_at.size() < rounds and Engine.get_process_frames() - f0 >= roundi(shot_at.size() * REAL.BURST_GAP_S / DT):
			shot_at.append(w.trace.size())
			fire(WEAPONS[weapon], from, w.at(w.trace.size() - 1, "SKEL_Spine3"))
		var r := rag(p)
		if dead:
			calm = calm + 1 if (r == null or r.sim == null) and not p.player.is_playing() or r != null and r.sim == null else 0
		else:
			var own := r == null and p.state != PedImpacts.KNOCKED
			if own and back < 0.0:
				back = (Engine.get_process_frames() - f0) * DT
			calm = calm + 1 if own else 0
		if calm > 36:
			break
	var d := measure(w, n0, dir, part, dead, v0, aim, int(back / DT) if back > 0.0 else -1)
	d["name"] = name
	if rounds > 1:
		var js := []
		for k: int in shot_at:
			js.append(snappedf(_jerk(w, k), 0.01))
		d["jerks"] = js
	d["hit"] = str(res.get("part", res.get("kind", "")))
	d["back_s"] = snappedf(back, 0.01)
	d["rag"] = PedRagdoll.built_total - built0
	d["build_us"] = PedRagdoll.build_us_last if int(d["rag"]) > 0 else 0
	d["killed"] = bool(p.get_meta("qc_dead", false)) if is_instance_valid(p) else dead
	results[name] = d
	print("  ", JSON.stringify(d))
	w.queue_free()
	if is_instance_valid(p):
		pc.fighters.erase(p)
		pop.peds.erase(p)
		p.queue_free()
	await ticks(3)
	judge(d, part, weapon, move, dead)
	return d

func measure(w: Watch, n0: int, dir: Vector3, part: String, dead: bool, v0: Vector3, wound: Vector3, own_at := -1) -> Dictionary:
	if OS.get_environment("QC_SR_TRACE") == "1":
		_dump(w, n0)
	var flat := Vector3(dir.x, 0, dir.z).normalized()
	var n := w.trace.size()
	var bone: String = AIM[part][1]
	var k1 := n0 + 8   # (7.2 frames = 0.1 s after the shot's frame)
	var d := {}
	d["snap_cm"] = snappedf(((w.at(k1, bone) - w.at(n0, bone)) - v0 * (k1 - n0) * DT).dot(dir) * 100.0, 0.1)
	# upright, travel, steps
	var up := 0
	var k_down := -1
	for k in range(n0, n):
		if w.at(k, "SKEL_Pelvis").y < 0.6:
			break
		up += 1
	for k in range(n0, n):
		if w.at(k, "SKEL_Pelvis").y < 0.4:
			k_down = k
			break
	d["up_s"] = snappedf(up * DT, 0.01)
	d["down_s"] = snappedf((k_down - n0) * DT, 0.01) if k_down >= 0 else -1.0
	var k_end := n - 1
	d["travel_m"] = snappedf((w.at(n0 + up - 1, "SKEL_Pelvis") - w.at(n0, "SKEL_Pelvis")).dot(flat), 0.01)
	var steps := 0
	var skate := 0.0
	for foot in ["SKEL_L_Foot", "SKEL_R_Foot"]:
		var rest := INF
		for k in range(n0, n0 + up):
			rest = minf(rest, w.at(k, foot).y)
		var lifted := false
		var sk := 0.0
		# (to the moment its own behaviour has it back: the walk after it is not the reaction's)
		for k in range(n0 + 1, n0 + (up if own_at < 0 else mini(up, own_at))):
			var y := w.at(k, foot).y - rest
			if y > 0.05:
				lifted = true
			elif y < 0.02:
				if lifted:
					steps += 1
					lifted = false
				var s := w.at(k, foot) - w.at(k - 1, foot)
				sk += Vector2(s.x, s.z).length()
		skate = maxf(skate, sk)
	d["steps"] = steps
	d["skate_cm"] = snappedf(skate * 100.0, 0.1)
	# the hand to the wound: the wound rides on the struck bone
	var hand := INF
	var off := wound - w.at(n0, bone)
	for k in range(n0 + 14, mini(n0 + 144, n)):
		var q := w.at(k, bone) + off
		hand = minf(hand, minf(w.at(k, "SKEL_L_Hand").distance_to(q) if part != "arm" else INF, w.at(k, "SKEL_R_Hand").distance_to(q)))
	d["hand_cm"] = snappedf(hand * 100.0, 0.1) if hand < INF else -1.0
	# the knee and the pelvis' dip
	var knee0 := _knee(w, n0)
	var knee := 0.0
	var low := INF
	for k in range(n0, mini(n0 + 108, n)):
		knee = maxf(knee, _knee(w, k) - knee0)
		low = minf(low, w.at(k, "SKEL_Pelvis").y)
	d["knee_deg"] = snappedf(rad_to_deg(knee), 1.0)
	d["drop_cm"] = snappedf((w.at(n0, "SKEL_Pelvis").y - low) * 100.0, 1.0)
	# the fall's direction: the chest's travel to where it lies, less the ped's own movement in the first half second
	var fall := w.at(k_end, "SKEL_Spine3") - w.at(n0, "SKEL_Spine3")
	fall.y = 0.0
	d["fall"] = snappedf(fall.normalized().dot(flat), 0.01) if fall.length() > 0.1 else 0.0
	d["fall_m"] = snappedf(fall.dot(flat), 0.01)
	# hand-overs
	var pop_cm := 0.0
	var where := ""
	var seq := PackedStringArray()
	for k in range(n0 + 1, n):
		var a: String = w.trace[k - 1][2]
		var b: String = w.trace[k][2]
		if seq.is_empty():
			seq.append(a)
		if a != b:
			seq.append(b)
			for j in range(maxi(k - 1, n0 + 2), mini(k + 3, n)):
				if j - n0 < 4:
					continue   # (the hit's own jolt)
				for i in TRACK.size():
					var x: Vector3 = w.trace[j][0][i]
					var y: Vector3 = w.trace[j - 1][0][i]
					var z: Vector3 = w.trace[j - 2][0][i]
					var jump := (x - 2.0 * y + z).length() * 100.0
					if jump > pop_cm:
						pop_cm = jump
						where = "%s>%s %s" % [a, b, TRACK[i]]
	d["pop_cm"] = snappedf(pop_cm, 0.1)
	d["pop_at"] = where
	d["seq"] = ">".join(seq)
	# joints
	var over := 0.0
	for h in w.hinge_idx.size():
		var lim: Array = w.hinge_idx[h][2]
		var run := 0
		var held := INF
		for k in range(n0, n):
			var a2: float = w.trace[k][1][h]
			var o := maxf(float(lim[0]) - a2, a2 - float(lim[1]))
			if o > 0.0:
				run += 1
				held = minf(held, o)
				if run > 3:
					over = maxf(over, held)
			else:
				run = 0
				held = INF
	d["over_deg"] = snappedf(rad_to_deg(over), 0.1)
	# at rest, and the floor
	var last_sim := -1
	for k in range(n0, n):
		if w.trace[k][2] == "sim":
			last_sim = k
	var rv := 0.0
	if dead and last_sim > n0 + 20:
		for k in range(last_sim - 14, last_sim):
			for i in TRACK.size():
				rv = maxf(rv, (w.trace[k][0][i] as Vector3).distance_to(w.trace[k - 1][0][i]) / DT)
	d["rest_v"] = snappedf(rv, 0.01)
	var sink := 0.0
	for k in range(n0, n):
		for i in TRACK.size():
			sink = maxf(sink, -(w.trace[k][0][i] as Vector3).y)
	d["sink_cm"] = snappedf(sink * 100.0, 0.1)
	return d

## QC_SR_TRACE=1: every frame of a case, for looking into one.
func _dump(w: Watch, n0: int) -> void:
	for k in range(n0, w.trace.size()):
		var o := "TR %d %.2f %s" % [k - n0, (k - n0) * DT, w.trace[k][2]]
		for b in ["SKEL_Pelvis", "SKEL_Spine3", "SKEL_Head", "SKEL_L_Hand", "SKEL_R_Hand", "SKEL_L_Foot", "SKEL_R_Foot"]:
			o += " %s%s" % [b.substr(5), w.at(k, b).snapped(Vector3.ONE * 0.001)]
		print(o)

func _knee(w: Watch, k: int) -> float:
	var a := w.at(k, "SKEL_R_Thigh")
	var b := w.at(k, "SKEL_R_Calf")
	var c := w.at(k, "SKEL_R_Foot")
	return (b - a).angle_to(c - b)

## What a reaction must be (the round's bar; the numbers fixed before the work).
func judge(d: Dictionary, part: String, weapon: String, move: String, dead: bool) -> void:
	var n: String = d["name"]
	var snap: float = d["snap_cm"]
	check(d["hit"] in AIM[part][2], "%s: the bullet strikes the part aimed at (%s)" % [n, d["hit"]])
	check(snap >= 2.0, "%s: the struck part goes with the bullet within 0.1 s (%.1f cm, 2 at least)" % [n, snap])
	check(snap <= REAL.ANY_SNAP_CM, "%s: ... and is not flung (%.1f cm, %.0f at most)" % [n, snap, REAL.ANY_SNAP_CM])
	check(float(d["over_deg"]) <= 12.0, "%s: knees and elbows hold their limits (%.1f deg over)" % [n, d["over_deg"]])
	check(float(d["sink_cm"]) <= 4.0, "%s: nothing sinks into the floor (%.1f cm)" % [n, d["sink_cm"]])
	check(float(d["pop_cm"]) <= 4.0, "%s: no jump at a hand-over (%.1f cm, %s)" % [n, d["pop_cm"], d["pop_at"]])
	if dead:
		check(bool(d["killed"]), n + ": dies")
		check(float(d["down_s"]) > 0.0, n + ": lies at the end")
		if part == "head":
			check(float(d["down_s"]) <= 1.1, "%s: a head shot drops at once (%.2f s)" % [n, d["down_s"]])
		else:
			check(float(d["down_s"]) >= REAL.ANY_DOWN_S[0] and float(d["down_s"]) <= REAL.ANY_DOWN_S[1], "%s: it does not switch off, nor stand on (%.2f s to the floor)" % [n, d["down_s"]])
			if move in ["stand", "fight"] and part != "arm" and part != "leg":
				check(float(d["fall_m"]) >= 0.15, "%s: it falls away from the shot (%.2f m along it)" % [n, d["fall_m"]])
		check(float(d["rest_v"]) <= 0.35, "%s: it lies still (%.2f m/s at the end)" % [n, d["rest_v"]])
		return
	check(not bool(d["killed"]), n + ": lives")
	check(float(d["back_s"]) > 0.0, "%s: its own behaviour has it back (%.2f s)" % [n, d["back_s"]])
	check(float(d["skate_cm"]) <= REAL.ANY_SKATE_CM, "%s: planted feet stay put (%.0f cm)" % [n, d["skate_cm"]])
	if part == "leg":
		check(float(d["knee_deg"]) >= 35.0 or float(d["drop_cm"]) >= 20.0, "%s: the leg buckles (knee %d deg, pelvis %d cm)" % [n, d["knee_deg"], d["drop_cm"]])

# --- the groups --------------------------------------------------------------------------------------------------

func _case_matrix() -> void:
	for dead in [false, true]:
		for part in PARTS:
			for weapon in WEAPONS:
				for move in MOVES:
					await one(part, weapon, move, dead)
	# a shotgun close up throws harder than a pistol; a rifle no less than a pistol
	for dead in [false, true]:
		for part in ["chest", "gut"]:
			var a: Dictionary = results.get("%s/pistol/stand/%s" % [part, "dead" if dead else "live"], {})
			var b: Dictionary = results.get("%s/shotgun/stand/%s" % [part, "dead" if dead else "live"], {})
			if not a.is_empty() and not b.is_empty():
				check(float(b["fall_m"]) >= float(a["fall_m"]) + 0.2, "%s %s: the shotgun throws further than the pistol (%.2f m, %.2f m)" % [part, "dead" if dead else "live", b["fall_m"], a["fall_m"]])

func _case_sides() -> void:
	for dead in [false, true]:
		for s in [["back", Vector3(0, 0, 1)], ["left", Vector3(-1, 0, 0)], ["right", Vector3(1, 0, 0)]]:
			await one("chest", "pistol", "stand", dead, s[1], "/" + s[0])

func _case_burst() -> void:
	var base := Vector3(-700, 0, 400)
	target.global_position = base + Vector3(0, 0, -11)
	var p := ped(base)
	cam.global_position = base + Vector3(5, 1.6, -2)
	await ticks(24)
	p.set_meta("qc_health", 5000.0)
	var w := watch(p)
	await ticks(6)
	var info := WeaponData.get_info(WEAPONS["rifle"])
	var gap := maxi(1, roundi(float(info.get("time_between_shots", 0.13)) / DT))
	var from := base + Vector3(0, 1.35, -DIST)
	var at: Array = []
	var hits := 0
	for i in 8:
		at.append(w.trace.size())
		var aim: Vector3 = w.at(w.trace.size() - 1, "SKEL_Spine3")
		if str(fire(WEAPONS["rifle"], from, aim).get("kind", "")) == "ped":
			hits += 1
		await ticks(gap)
	await ticks(20)
	var shown := 0
	var js := []
	for k: int in at:
		# the chest's speed along the shot, just before and at its most in the 4 frames after
		var b := (w.at(k, "SKEL_Spine3") - w.at(k - 1, "SKEL_Spine3")).dot(Vector3(0, 0, 1)) / DT
		var m := -INF
		for j in range(k + 1, k + 6):
			m = maxf(m, (w.at(j, "SKEL_Spine3") - w.at(j - 1, "SKEL_Spine3")).dot(Vector3(0, 0, 1)) / DT)
		js.append(snappedf(m - b, 0.01))
		if m - b >= 0.25:
			shown += 1
	results["burst"] = {"name": "burst", "jerks_m_s": js, "hits": hits}
	print("  ", JSON.stringify(results["burst"]))
	check(hits >= 7, "burst: the rounds hit (%d of 8)" % hits)
	check(shown >= 3, "burst: the rounds jerk the chest (%d of 8 by 0.25 m/s or more, the game's first four of five: %s)" % [shown, js])
	await ticks(72 * 5)
	w.queue_free()
	pop.peds.erase(p)
	p.queue_free()

func _jerk(w: Watch, k: int) -> float:
	var b := (w.at(k, "SKEL_Spine3") - w.at(k - 1, "SKEL_Spine3")).dot(Vector3(0, 0, 1)) / DT
	var m := -INF
	for j in range(k + 1, k + 6):
		m = maxf(m, (w.at(j, "SKEL_Spine3") - w.at(j - 1, "SKEL_Spine3")).dot(Vector3(0, 0, 1)) / DT)
	return m - b

## Our mean against the game's, a case and measure at a time.
func _case_real() -> void:
	for k: String in REAL.CASES:
		if OS.get_environment("QC_SR_REAL") != "" and not k.begins_with(OS.get_environment("QC_SR_REAL")):
			continue
		var c: Dictionary = REAL.CASES[k]
		var q := k.split("/") if k != "burst" else PackedStringArray(["chest", "rifle", "stand", "live"])
		var ds: Array = []
		for i in REAL.REPS:
			ds.append(await one(q[0], q[1], q[2], q[3] == "dead", Vector3(0, 0, -1), "/%s%d" % ["burst" if k == "burst" else "real", i + 1], 5 if k == "burst" else 1))
		var out := {}
		for m: String in c:
			if m == "n":
				continue
			var s := 0.0
			var n := 0
			for d: Dictionary in ds:
				var v := float(d.get(m, -1.0))
				if v != -1.0 or m in ["travel_m", "fall_m"]:
					s += v
					n += 1
			var l: Array = c[m]
			out[m] = snappedf(s / n, 0.01) if n > 0 else NAN
			check(n > 0 and s / n >= float(l[2]) and s / n <= float(l[3]), "real %s: %s %.2f, the game's %.2f +- %.2f (%.2f .. %.2f)" % [k, m, s / n if n > 0 else NAN, l[0], l[1], l[2], l[3]])
		if k == "burst":
			for i in REAL.BURST_JERK.size():
				var s := 0.0
				for d: Dictionary in ds:
					s += float(d["jerks"][i]) / ds.size()
				var l: Array = REAL.BURST_JERK[i]
				check(s >= float(l[2]) and s <= float(l[3]), "real burst: round %d's jerk %.2f, the game's %.2f +- %.2f (%.2f .. %.2f)" % [i + 1, s, l[0], l[1], l[2], l[3]])
		print("REAL %s %s" % [k, JSON.stringify(out)])

func _case_script() -> void:
	var base := Vector3(-660, 0, 400)
	var p := ped(base)
	cam.global_position = base + Vector3(5, 1.6, -2)
	await ticks(24)
	var calls: Array = []
	p.set_meta("qc_on_kill", func(dir: Vector3) -> void: calls.append(dir))
	p.set_meta("qc_health", 101.0)
	fire(WEAPONS["pistol"], base + Vector3(0, 1.35, -DIST), bone_w(p, "SKEL_Spine3"))
	await ticks(72 * 4)
	fire(WEAPONS["pistol"], base + Vector3(0, 1.35, -DIST), base + Vector3(0, 0.15, 0))
	await ticks(10)
	check(calls.size() == 1, "script: the mission's death hook runs once (%d)" % calls.size())
	check(is_instance_valid(p) and not p.is_queued_for_deletion() and bool(p.get_meta("qc_dead", false)), "script: the body stays the script's")
	results["script"] = {"name": "script", "calls": calls.size()}
	if is_instance_valid(p):
		pop.peds.erase(p)
		p.queue_free()

func _case_far() -> void:
	for dead in [false, true]:
		var base := Vector3(-620, 0, 400 + (40 if dead else 0))
		var p := ped(base)
		cam.global_position = base + Vector3(0, 1.6, -40)
		await ticks(24)
		p.set_meta("qc_health", 101.0 if dead else 100000.0)
		var b0 := PedRagdoll.built_total
		var clip0 := p.clip
		fire(WEAPONS["rifle"], base + Vector3(0, 1.35, -39), bone_w(p, "SKEL_Spine3"))
		await ticks(6)
		var clip1 := p.clip
		await ticks(72 * 4)
		var y := bone_w(p, "SKEL_Pelvis").y if is_instance_valid(p) else -1.0
		check(PedRagdoll.built_total == b0, "far %s: no ragdoll" % ("dead" if dead else "live"))
		if dead:
			check(y < 0.4, "far dead: it lies (%.2f m)" % y)
		else:
			check(clip1 != clip0, "far live: it reacts (%s)" % clip1)
		results["far/%s" % ("dead" if dead else "live")] = {"name": "far", "clip": clip1, "pelvis": snappedf(y, 0.01)}
		if is_instance_valid(p):
			pop.peds.erase(p)
			p.queue_free()

func _case_full() -> void:
	var base := Vector3(-560, 0, 400)
	var ps: Array = []
	for i in 6:
		ps.append(ped(base + Vector3(i * 1.5, 0, 0)))
	cam.global_position = base + Vector3(3.5, 1.8, -7)
	await ticks(24)
	var worst := 0
	var t0 := Time.get_ticks_usec()
	for p: AmbientPed in ps:
		p.set_meta("qc_health", 101.0)
		fire(WEAPONS["pistol"], p.global_position + Vector3(0, 1.35, -DIST), bone_w(p, "SKEL_Spine3"))
	var us := Time.get_ticks_usec() - t0
	for i in 72 * 5:
		await get_tree().process_frame
		worst = maxi(worst, RagdollPool.of(self).count_live())
	var down := 0
	for p in ps:
		if is_instance_valid(p) and bone_w(p, "SKEL_Pelvis").y < 0.45:
			down += 1
	results["full"] = {"name": "full", "live_max": worst, "down": down, "six_shots_us": us}
	print("  ", JSON.stringify(results["full"]))
	check(worst <= RagdollPool.MAX_LIVE, "full: at most %d simulate (%d)" % [RagdollPool.MAX_LIVE, worst])
	check(down == 6, "full: all six fall (%d)" % down)
	for p in ps:
		if is_instance_valid(p):
			pop.peds.erase(p)
			p.queue_free()

func _case_idle() -> void:
	var b0 := PedRagdoll.built_total
	for i in 4:
		ped(Vector3(-500 + i * 2.0, 0, 400), 0.0, "walk")
	await ticks(72)
	check(PedRagdoll.built_total == b0 and (RagdollPool._inst == null or RagdollPool._inst.count_live() == 0), "idle: nobody shot, no ragdoll")
	for p in pop.peds.duplicate():
		pop.peds.erase(p)
		p.queue_free()

func _table() -> void:
	print("[shot_react] table")
	var cols := ["snap_cm", "travel_m", "steps", "skate_cm", "up_s", "back_s", "hand_cm", "knee_deg", "down_s", "fall_m", "pop_cm", "over_deg", "rest_v", "sink_cm", "build_us"]
	print("  case | hit | seq | ", " | ".join(cols))
	for k in results:
		var d: Dictionary = results[k]
		if not d.has("snap_cm"):
			continue
		var row := PackedStringArray()
		for c in cols:
			row.append(str(d.get(c, "")))
		print("  %s | %s | %s | %s" % [k, d.get("hit", ""), d.get("seq", ""), " | ".join(row)])
