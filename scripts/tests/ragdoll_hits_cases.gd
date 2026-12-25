extends Node
## The cases of test_ragdoll_hits.gd and the scene of capture/ragdoll_hits_visual.gd (Jolt trial 12-08): what a
## ped's ragdoll does on bullet hits, a burst that kills, a corpse shot, a blast, a fall off a ledge, measured the
## same way on either physics engine (physics/3d/physics_engine; the engine in use is printed first).
##
## Per ragdoll, every physics tick while it simulates (RagMon):
##   sep     joint separation: the child body's origin (its joint) against the point it was on its parent body at the
##           start: 0 for a rigid joint; a stretching / exploding joint grows it (m, the worst over the bodies)
##   pen     the deepest any body's shape went under the floor (m)
##   vmax    the fastest body (m/s); "blow-up": over 25 m/s that the hit never gave
##   still   at the end: the lowest point of the body over the floor (a body resting on nothing floats), the light
##           bodies' (hands, feet, head under 2.5 kg) angular speed over the last 0.3 s it simulated (jitter)
##   settle  the time to settle (PedRagdoll freezes or gets up), MAX_SIM_S when it never did
##   push    the struck part's (chest) and the feet's travel along the shot over the first 0.4 s (a shot pushes the
##           chest back; the feet stay planted)
## QC_TEST_ONLY=stagger_front,stagger_back,burst,headshot,corpse,blast,fall,knock picks cases.

const PED := "a_m_y_hipster_01"
const DT := 1.0 / 72.0
const WEAPON := "WEAPON_PISTOL"

var fails := 0
var only: PackedStringArray = PackedStringArray()
var visual := false
var cam: Camera3D
var pop: PedPopulation
var impacts: PedImpacts
var shooter: Node3D
var results: Dictionary = {}   ## case -> {metric: value}
var _anim: Node

func check(cond: bool, what: String) -> void:
	if not cond:
		fails += 1
		printerr("FAIL: ", what)
	else:
		print("ok   ", what)

func want(c: String) -> bool:
	return only.is_empty() or only.has(c)

func engine() -> String:
	return str(ProjectSettings.get_setting("physics/3d/physics_engine"))

func run() -> int:
	if OS.has_environment("QC_TEST_ONLY"):
		only = OS.get_environment("QC_TEST_ONLY").split(",")
	print("[ragdoll_hits] physics engine: %s (QC_OLD_RAGDOLL_HITS=%s)" % [engine(), OS.get_environment("QC_OLD_RAGDOLL_HITS")])
	_floor(Vector3.ZERO, Vector3(4000, 1, 4000))
	cam = Camera3D.new()
	add_child(cam)
	cam.current = true
	shooter = Node3D.new()
	shooter.name = "Shooter"
	add_child(shooter)
	if visual:
		_scenery()
	await get_tree().physics_frame
	if not DirAccess.dir_exists_absolute("res://gamedata/population/peds/%s/0" % PED) or not PedRagdoll.available():
		print("skip  ragdoll hits (ped / ragdoll data not exported)")
		return 0
	if not WeaponData.exists(WEAPON):
		print("skip  ragdoll hits (weapons not exported)")
		return 0
	_setup_pop()
	var lane := 0
	for c in ["stagger_front", "stagger_back", "stagger_side", "burst", "headshot", "corpse", "blast", "fall", "knock"]:
		if want(c):
			print("[ragdoll_hits] case %s from frame %d" % [c, Engine.get_frames_drawn()])
			await call("_case_" + c, Vector3(lane * 40.0, 0.0, -500.0))
			lane += 1
	print("[ragdoll_hits] case end from frame %d" % Engine.get_frames_drawn())
	print("[ragdoll_hits] summary %s: %s" % [engine(), JSON.stringify(results)])
	return fails

# --- the stage ---------------------------------------------------------------------------------------------------

func _floor(at: Vector3, size: Vector3) -> StaticBody3D:
	var b := StaticBody3D.new()
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = size
	cs.shape = box
	b.add_child(cs)
	if visual:
		var mi := MeshInstance3D.new()
		var bm := BoxMesh.new()
		bm.size = size
		mi.mesh = bm
		var mat := StandardMaterial3D.new()
		mat.albedo_color = Color(0.36, 0.36, 0.38) if size.x > 100.0 else Color(0.5, 0.45, 0.38)
		mi.material_override = mat
		b.add_child(mi)
	add_child(b)
	b.global_position = at + Vector3(0, -size.y * 0.5, 0)
	return b

func _scenery() -> void:
	var env := WorldEnvironment.new()
	var e := Environment.new()
	e.background_mode = Environment.BG_COLOR
	e.background_color = Color(0.55, 0.65, 0.8)
	e.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	e.ambient_light_color = Color(0.6, 0.6, 0.65)
	env.environment = e
	add_child(env)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-50, 30, 0)
	sun.shadow_enabled = true
	add_child(sun)
	# a 1 m grid on the floor: the travel and the bounce read against it
	var grid := MeshInstance3D.new()
	var im := ImmediateMesh.new()
	grid.mesh = im
	var gm := StandardMaterial3D.new()
	gm.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	gm.albedo_color = Color(0.2, 0.2, 0.22)
	im.surface_begin(Mesh.PRIMITIVE_LINES, gm)
	for lane in 10:
		var c := Vector3(lane * 40.0, 0.002, -500.0)
		for k in range(-6, 7):
			im.surface_add_vertex(c + Vector3(k, 0, -6))
			im.surface_add_vertex(c + Vector3(k, 0, 6))
			im.surface_add_vertex(c + Vector3(-6, 0, k))
			im.surface_add_vertex(c + Vector3(6, 0, k))
	im.surface_end()
	add_child(grid)

## The population's animation step (its update is off here): every ped but a ragdoll's (PedRagdoll steps its own)
## and a dead one's (CombatDeath's DeathDriver steps it).
class Animator extends Node:
	var pop: PedPopulation
	func _physics_process(d: float) -> void:
		if pop == null:
			return
		for p in pop.peds:
			if is_instance_valid(p) and p.state != PedImpacts.KNOCKED:
				p.advance(d)

func _setup_pop() -> void:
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
	var an := Animator.new()
	an.pop = pop
	add_child(an)
	_anim = an

func _ped(at: Vector3, yaw := 0.0) -> AmbientPed:
	var p := AmbientPed.new()
	pop.add_child(p)
	if not p.setup(PED, "peds/%s/0" % PED, false, "move_m@generic"):
		p.queue_free()
		return null
	p.set_lod(0)
	p.play("loco", "", "idle", 0.0)
	p.global_position = at
	p.rotation.y = yaw
	p.state = AmbientPed.WAIT
	pop.peds.append(p)
	return p

func _look(at: Vector3, from: Vector3) -> void:
	cam.global_position = from
	cam.look_at(at)

## Fires one bullet of WEAPON from `from` at `to` (CombatHits: the game's path for a player's shot).
func _shoot(from: Vector3, to: Vector3) -> Dictionary:
	shooter.global_position = from
	var info := WeaponData.get_info(WEAPON)
	return CombatHits.shoot(shooter, from, (to - from).normalized(), info)

func _bone_w(p: AmbientPed, bone: String) -> Vector3:
	# (while a ragdoll simulates, its body: the skeleton's pose read here is the one before the simulator's write)
	var rg := _rag(p)
	if rg != null and rg.sim != null:
		var b := rg.sim.get_node_or_null("B_" + bone) as PhysicalBone3D
		if b == null and bone == "SKEL_Pelvis":
			b = rg.sim.get_node_or_null("B_SKEL_ROOT") as PhysicalBone3D
		if b != null:
			return b.global_position
	var sk := p.skeleton
	var i := sk.find_bone(bone)
	return sk.global_transform * sk.get_bone_global_pose(i).origin if i >= 0 else p.global_position

func _rag(p: AmbientPed) -> PedRagdoll:
	return p.get_node_or_null("PedRagdoll") as PedRagdoll if is_instance_valid(p) else null

# --- the monitor -------------------------------------------------------------------------------------------------

## Watches one ped's ragdoll(s) tick by tick (a new PedRagdoll on the same ped is picked up; the metrics accumulate).
class RagMon:
	var ped: AmbientPed
	var floor_y := 0.0
	var rag: PedRagdoll
	var anchor: Dictionary = {}   ## body index -> its origin in its parent body's frame at the start
	var sep := 0.0
	var pen := 0.0
	var vmax := 0.0
	var ticks := 0
	var starts := 0
	var light_w: Array[float] = []   ## the light bodies' mean angular speed, tick by tick
	var heavy_v: Array[float] = []
	var lowest_last := 0.0
	var pelvis_last := Vector3.ZERO
	var sim_t := 0.0
	var mode_seen: PackedStringArray = PackedStringArray()

	func tick() -> void:
		if not is_instance_valid(ped):
			return
		var r := ped.get_node_or_null("PedRagdoll") as PedRagdoll
		if r == null or r.sim == null or r.bodies.is_empty():
			rag = null
			return
		if r != rag:
			rag = r
			starts += 1
			anchor.clear()
			for i in r.bodies.size():
				var pi := r.body_parent[i]
				if pi >= 0:
					anchor[i] = r.bodies[pi].global_transform.affine_inverse() * r.bodies[i].global_position
		var m := str(PedRagdoll.Mode.keys()[r.mode])
		if not mode_seen.has(m):
			mode_seen.append(m)
		if not r.is_live():
			return
		ticks += 1
		sim_t += 1.0 / 72.0
		var lw := 0.0
		var ln := 0
		var hv := 0.0
		var lowest := INF
		for i in r.bodies.size():
			var b := r.bodies[i]
			var rid := b.get_rid()
			var v: Vector3 = PhysicsServer3D.body_get_state(rid, PhysicsServer3D.BODY_STATE_LINEAR_VELOCITY)
			var w: Vector3 = PhysicsServer3D.body_get_state(rid, PhysicsServer3D.BODY_STATE_ANGULAR_VELOCITY)
			vmax = maxf(vmax, v.length())
			if b.mass < PedRagdoll.SETTLE_MIN_KG:
				lw += w.length()
				ln += 1
			else:
				hv = maxf(hv, v.length())
			if anchor.has(i):
				var pi := r.body_parent[i]
				sep = maxf(sep, (r.bodies[pi].global_transform * (anchor[i] as Vector3)).distance_to(b.global_position))
			lowest = minf(lowest, _lowest_point(b))
		light_w.append(lw / maxi(ln, 1))
		heavy_v.append(hv)
		pen = maxf(pen, floor_y - lowest)
		lowest_last = lowest - floor_y
		pelvis_last = r.root_position()

	static func _lowest_point(b: PhysicalBone3D) -> float:
		var low := INF
		for c in b.get_children():
			var cs := c as CollisionShape3D
			if cs == null or cs.shape == null:
				continue
			var x := cs.global_transform
			var sh := cs.shape
			if sh is CapsuleShape3D:
				var cap := sh as CapsuleShape3D
				var half := maxf(cap.height * 0.5 - cap.radius, 0.0)
				var ax := x.basis.y.normalized() * half
				low = minf(low, minf((x.origin + ax).y, (x.origin - ax).y) - cap.radius)
			elif sh is SphereShape3D:
				low = minf(low, x.origin.y - (sh as SphereShape3D).radius)
			elif sh is CylinderShape3D:
				var cy := sh as CylinderShape3D
				var ax2 := x.basis.y.normalized() * cy.height * 0.5
				low = minf(low, minf((x.origin + ax2).y, (x.origin - ax2).y) - cy.radius * sqrt(maxf(1.0 - x.basis.y.normalized().y ** 2, 0.0)))
			elif sh is BoxShape3D:
				var hs := (sh as BoxShape3D).size * 0.5
				for sx in [-1.0, 1.0]:
					for sy in [-1.0, 1.0]:
						for sz in [-1.0, 1.0]:
							low = minf(low, (x * Vector3(hs.x * sx, hs.y * sy, hs.z * sz)).y)
		return low

	## The light bodies' mean angular speed over the last n ticks it simulated (rad/s).
	func jitter(n := 22) -> float:
		if light_w.is_empty():
			return 0.0
		var s := 0.0
		var k := mini(n, light_w.size())
		for i in range(light_w.size() - k, light_w.size()):
			s += light_w[i]
		return s / k

class MonNode extends Node:
	var mons: Array = []
	func _physics_process(_d: float) -> void:
		for m in mons:
			(m as RagMon).tick()

var _monnode: MonNode

func _mon(p: AmbientPed, floor_y := 0.0) -> RagMon:
	if _monnode == null:
		_monnode = MonNode.new()
		_monnode.process_physics_priority = 100   # (after the ragdolls' own step)
		add_child(_monnode)
	var m := RagMon.new()
	m.ped = p
	m.floor_y = floor_y
	_monnode.mons.append(m)
	return m

func _ticks(n: int) -> void:
	for i in n:
		await get_tree().physics_frame

## Ticks until the ped's ragdoll is gone or frozen (max `limit` s); the time it took.
func _until_settled(p: AmbientPed, limit: float) -> float:
	var t := 0.0
	while t < limit:
		await get_tree().physics_frame
		t += DT
		var r := _rag(p)
		if r == null or not r.is_live():
			return t
	return t

func _report(name: String, m: RagMon, extra: Dictionary = {}) -> Dictionary:
	var d := {"sep_cm": snappedf(m.sep * 100.0, 0.1), "pen_cm": snappedf(m.pen * 100.0, 0.1), "vmax": snappedf(m.vmax, 0.01),
		"sim_s": snappedf(m.sim_t, 0.01), "ragdolls": m.starts, "jitter_rad_s": snappedf(m.jitter(), 0.01),
		"lowest_cm": snappedf(m.lowest_last * 100.0, 0.1), "modes": ",".join(m.mode_seen)}
	d.merge(extra, true)
	results[name] = d
	print("     %s: %s" % [name, JSON.stringify(d)])
	return d

## The ped's state in words: dead / lying / standing, its clip.
func _pose(p: AmbientPed) -> Dictionary:
	if not is_instance_valid(p):
		return {"gone": true}
	var pel := _bone_w(p, "SKEL_Pelvis")
	var head := _bone_w(p, "SKEL_Head")
	return {"dead": bool(p.get_meta("qc_dead", false)), "pelvis_y": snappedf(pel.y, 0.01), "head_y": snappedf(head.y, 0.01),
		"clip": p.clip, "ragdoll": _rag(p) != null}

# --- the cases ---------------------------------------------------------------------------------------------------

## One pistol shot that does not kill, into the chest from 6 m in front (front) / behind (back) / the side.
func _stagger(name: String, at: Vector3, from_dir: Vector3) -> void:
	var p := _ped(at)
	if p == null:
		check(false, "%s: ped loads" % name)
		return
	await _ticks(6)
	_look(at + Vector3(0, 0.9, 0), at + Vector3.UP.cross(from_dir).normalized() * 4.5 + from_dir * 1.0 + Vector3(0, 1.6, 0))
	var m := _mon(p)
	var chest0 := _bone_w(p, "SKEL_Spine3")
	var foot0 := (_bone_w(p, "SKEL_L_Foot") + _bone_w(p, "SKEL_R_Foot")) * 0.5
	var from := at + from_dir * 6.0 + Vector3(0, 1.35, 0)
	var res := _shoot(from, chest0)
	var push := -Vector3(from_dir.x, 0, from_dir.z).normalized()
	await _ticks(29)   # 0.4 s
	var chest_push := (_bone_w(p, "SKEL_Spine3") - chest0).dot(push)
	var foot_push := ((_bone_w(p, "SKEL_L_Foot") + _bone_w(p, "SKEL_R_Foot")) * 0.5 - foot0).dot(push)
	var t := await _until_settled(p, 6.0)
	await _ticks(36)
	var d := _report(name, m, {"hit": str(res.get("kind", "")), "part": str(res.get("part", "")),
		"chest_push_cm": snappedf(chest_push * 100.0, 0.1), "feet_push_cm": snappedf(foot_push * 100.0, 0.1),
		"settle_s": snappedf(t, 0.01), "recover_blend_s": snappedf(PedRagdoll.recover_blend_last, 0.01), "after": _pose(p)})
	check(str(res.get("kind", "")) == "ped", "%s: the bullet hits the ped" % name)
	check(int(d["ragdolls"]) >= 1, "%s: the hit starts a ragdoll (an active stagger)" % name)
	check(chest_push > 0.03, "%s: the chest is pushed along the shot (%.1f cm in 0.4 s)" % [name, chest_push * 100.0])
	check(chest_push > foot_push, "%s: the chest goes back more than the feet (chest %.1f cm, feet %.1f cm)" % [name, chest_push * 100.0, foot_push * 100.0])
	check(m.sep < 0.05, "%s: no joint stretches over 5 cm (%.1f cm)" % [name, m.sep * 100.0])
	check(m.pen < 0.05, "%s: nothing sinks 5 cm into the floor (%.1f cm)" % [name, m.pen * 100.0])

func _case_stagger_front(at: Vector3) -> void:
	await _stagger("stagger_front", at, Vector3(0, 0, -1))

func _case_stagger_back(at: Vector3) -> void:
	await _stagger("stagger_back", at, Vector3(0, 0, 1))

func _case_stagger_side(at: Vector3) -> void:
	await _stagger("stagger_side", at, Vector3(1, 0, 0))

## Pistol shots into the chest from 6 m every 0.37 s (the pistol's cadence) until the ped dies (the 4th: 200 health,
## 26 a shot, dead under 100): how each hit lands on a ped already staggering, and the death.
func _case_burst(at: Vector3) -> void:
	var p := _ped(at)
	if p == null:
		return
	await _ticks(6)
	_look(at + Vector3(0, 0.8, 0), at + Vector3(4.5, 1.6, -1.0))
	var m := _mon(p)
	var hits: Array = []
	var from := at + Vector3(0, 1.35, -6.0)
	for k in 6:
		if bool(p.get_meta("qc_dead", false)):
			break
		var aim := _bone_w(p, "SKEL_Spine3")
		var seg0 := CombatHits._ragdoll_segment(p)
		var tch := CombatHits._ray_chain(from, (aim - from).normalized(), seg0, CombatHits.PED_RADIUS) if not seg0.is_empty() else -2.0
		var wq := PhysicsRayQueryParameters3D.create(from, from + (aim - from).normalized() * 100.0)
		wq.collision_mask &= ~PedRagdoll.LAYER
		var wh := cam.get_world_3d().direct_space_state.intersect_ray(wq)
		print("     burst pre %d: chain t %.2f, aim at %.2f, world hit %s at %.2f" % [k, tch, from.distance_to(aim),
			str(wh.get("collider")) if not wh.is_empty() else "-", from.distance_to(wh["position"]) if not wh.is_empty() else -1.0])
		var r := _shoot(from, aim)
		var rg := _rag(p)
		print("     burst shot %d: %s, aim %s, node %s, ragdoll %s sim %s, segment %s" % [k, str(r.get("kind", "")), aim - at, p.global_position - at,
			str(PedRagdoll.Mode.keys()[rg.mode]) if rg != null else "-", rg != null and rg.sim != null, str(CombatHits._ragdoll_segment(p))])
		hits.append("%s/%s%s" % [str(r.get("kind", "")), str(r.get("part", "")), "/killed" if bool(r.get("killed", false)) else ""])
		await _ticks(27)   # 0.37 s
	var dead_at := m.sim_t
	await _ticks(72 * 6)
	var d := _report("burst", m, {"hits": hits, "after": _pose(p)})
	var po: Dictionary = d["after"]
	check(bool(po.get("dead", false)), "burst: the ped dies")
	check(float(po.get("pelvis_y", 1.0)) < 0.45, "burst: the dead ped lies on the floor (pelvis %.2f m, clip %s)" % [float(po.get("pelvis_y", 1.0)), str(po.get("clip", ""))])
	check(not bool(po.get("ragdoll", false)) or (_rag(p) != null and _rag(p).mode == PedRagdoll.Mode.FROZEN), "burst: its ragdoll (if any) is frozen 6 s later")
	var missed := hits.filter(func(h: String) -> bool: return not h.begins_with("ped"))
	check(missed.is_empty(), "burst: every shot at the chest hits the ped (%d of %d missed: the hit capsule left behind by the stumbling body)" % [missed.size(), hits.size()])
	check(hits.size() >= 2 and m.starts >= 1, "burst: the hits ragdoll the ped (%d ragdolls over %d hits)" % [m.starts, hits.size()])
	print("     burst: ragdoll time before the death %.2f s" % dead_at)

## One headshot that kills a standing ped (its health set to 101 first): a ragdoll death or a clip?
func _case_headshot(at: Vector3) -> void:
	var p := _ped(at)
	if p == null:
		return
	await _ticks(6)
	_look(at + Vector3(0, 0.8, 0), at + Vector3(4.5, 1.6, -1.0))
	p.set_meta("qc_health", 101.0)
	var m := _mon(p)
	var r := _shoot(at + Vector3(0, 1.65, -6.0), _bone_w(p, "SKEL_Head"))
	var t := await _until_settled(p, 7.0)
	await _ticks(72 * 2)
	var d := _report("headshot", m, {"hit": "%s/%s" % [str(r.get("kind", "")), str(r.get("part", ""))], "killed": bool(r.get("killed", false)),
		"settle_s": snappedf(t, 0.01), "after": _pose(p)})
	check(bool(r.get("killed", false)), "headshot: kills")
	check(m.starts >= 1, "headshot: the death is a ragdoll (GTA V: NM shot death; ours: %s)" % ("ragdoll" if m.starts > 0 else "the dam_ko clip %s" % str((d["after"] as Dictionary).get("clip", ""))))
	check(float((d["after"] as Dictionary).get("pelvis_y", 1.0)) < 0.45, "headshot: the body lies on the floor")

## A corpse lying on the floor (killed as a ragdoll by RagdollPool.kill, as a run-over does), shot in the chest 4 s
## later: does the bullet meet it, and does the body take the hit?
func _case_corpse(at: Vector3) -> void:
	var p := _ped(at)
	if p == null:
		return
	await _ticks(6)
	_look(at + Vector3(0, 0.3, 0), at + Vector3(3.5, 1.8, 2.0))
	var m := _mon(p)
	RagdollPool.of(self).kill(p, Vector3.ZERO, Vector3(0, 0.5, 2.5), at + Vector3(0, 1.2, 0), at.y + 0.6)
	var t := await _until_settled(p, 7.0)
	await _ticks(36)
	var pel0 := _bone_w(p, "SKEL_Pelvis")
	var chest := _bone_w(p, "SKEL_Spine3")
	var r := _shoot(chest + Vector3(0, 1.6, -4.0), chest)
	await _ticks(72)
	var moved := _bone_w(p, "SKEL_Spine3").distance_to(chest)
	var d := _report("corpse", m, {"settle_s": snappedf(t, 0.01), "shot_kind": str(r.get("kind", "")), "chest_moved_cm": snappedf(moved * 100.0, 0.1),
		"pelvis_before": snappedf(pel0.y, 0.01), "after": _pose(p)})
	check(str(r.get("kind", "")) == "ped", "corpse: a bullet at the lying body hits it (hit %s)" % str(r.get("kind", "")))
	check(moved > 0.01, "corpse: the body takes the hit (chest moved %.1f cm)" % (moved * 100.0))

## A grenade-like blast 2 m away (CombatDeath.kill with explosion: the passive ragdoll thrown 7 m/s out, 4 up, 4 rad/s).
func _case_blast(at: Vector3) -> void:
	var p := _ped(at)
	if p == null:
		return
	await _ticks(6)
	_look(at + Vector3(0, 0.8, -2.5), at + Vector3(6.0, 2.5, -1.0))
	var m := _mon(p)
	CombatDeath.kill(p, Vector3(0, 0, -1), "", "", true)
	var t := await _until_settled(p, 8.0)
	await _ticks(36)
	var d := _report("blast", m, {"settle_s": snappedf(t, 0.01), "after": _pose(p)})
	check(m.starts >= 1, "blast: a ragdoll")
	check(m.sep < 0.05, "blast: no joint stretches over 5 cm (%.1f cm)" % (m.sep * 100.0))
	check(m.pen < 0.05, "blast: nothing sinks 5 cm into the floor (%.1f cm)" % (m.pen * 100.0))
	check(m.lowest_last < 0.06, "blast: it comes to rest on the floor (lowest point %.1f cm up)" % (m.lowest_last * 100.0))
	check(t < PedRagdoll.MAX_SIM_S - 0.1, "blast: it settles before the %.0f s cap (%.2f s)" % [PedRagdoll.MAX_SIM_S, t])

## Dead, off a 3 m ledge: the body pushed off the edge at 2 m/s (the fall, the landing, settling on the ground).
func _case_fall(at: Vector3) -> void:
	_floor(at + Vector3(0, 3.0, 2.5), Vector3(6, 3, 6))   # a block 3 m high, its edge at z = at.z - 0.5
	var p := _ped(at + Vector3(0, 3.0, 0.2))
	if p == null:
		return
	await _ticks(6)
	_look(at + Vector3(0, 1.0, -1.5), at + Vector3(7.0, 2.8, -2.0))
	var m := _mon(p)
	RagdollPool.of(self).kill(p, Vector3(0, 0, -2.0), Vector3(0, 0.3, -3.0), p.global_position + Vector3(0, 1.2, 0), p.global_position.y + 0.6)
	var t := await _until_settled(p, 8.0)
	await _ticks(36)
	var d := _report("fall", m, {"settle_s": snappedf(t, 0.01), "after": _pose(p)})
	check(m.sep < 0.05, "fall: no joint stretches over 5 cm (%.1f cm)" % (m.sep * 100.0))
	check(m.pen < 0.05, "fall: nothing sinks 5 cm into the floor or the ledge (%.1f cm)" % (m.pen * 100.0))
	check(m.lowest_last < 0.06, "fall: it comes to rest on the floor (lowest point %.1f cm up)" % (m.lowest_last * 100.0))
	check(t < PedRagdoll.MAX_SIM_S - 0.1, "fall: it settles before the cap (%.2f s)" % t)

## Alive, knocked over (a 4 m/s side hit, the balance lost after 0.25 s: PedImpacts' fall), then gets up.
func _case_knock(at: Vector3) -> void:
	var p := _ped(at)
	if p == null:
		return
	await _ticks(6)
	_look(at + Vector3(1.0, 0.8, 0), at + Vector3(2.0, 1.8, 5.0))
	var m := _mon(p)
	p.state = PedImpacts.KNOCKED
	var clip := PedImpacts.stagger_clip_for(p, Vector3(1, 0, 0))
	var r := RagdollPool.of(self).knock(p, PedImpacts.STAGGER_DICT, clip, Vector3.ZERO, Vector3(4.0, 0.3, 0), at + Vector3(0, 0.5, 0), at.y + 0.6, 0.25)
	var made := r != null
	var t := 0.0
	var got_up := false
	while t < 12.0:
		await get_tree().physics_frame
		t += DT
		if _rag(p) == null:
			got_up = true
			break
	var d := _report("knock", m, {"clip": clip, "back_up_s": snappedf(t, 0.01), "after": _pose(p)})
	check(made, "knock: an active ragdoll")
	check(got_up, "knock: it gets up (%.1f s)" % t)
	check(m.sep < 0.05, "knock: no joint stretches over 5 cm (%.1f cm)" % (m.sep * 100.0))
	check(m.pen < 0.05, "knock: nothing sinks 5 cm into the floor (%.1f cm)" % (m.pen * 100.0))
